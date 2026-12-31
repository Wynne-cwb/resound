import Foundation
import AppKit
import CoreAudio
import ScriptingBridge
import CObjCSafe

/// A browser whose tabs can be read for meeting detection.
/// Firefox and other browsers without a scripting interface are not `isScriptable`: detection is
/// unavailable there, manual recording still works.
public struct DefaultBrowser: Sendable, Equatable {
    public let bundleID: String
    public let name: String      // display name (permission card / settings page)
    public let isScriptable: Bool

    /// Browsers known to expose windows → tabs → URL to scripting, release channels included.
    /// Exact ids, not prefixes: Chrome web-app shims are `com.google.Chrome.app.<id>`, and asking them
    /// would raise a pointless Automation prompt for each one.
    static let knownBundleIDs: [String] = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary",
        "com.citrolabs.ego.lite",
        "com.apple.Safari",
        "com.microsoft.edgemac", "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Dev", "com.microsoft.edgemac.Canary",
        "com.brave.Browser", "com.brave.Browser.beta", "com.brave.Browser.nightly",
        "company.thebrowser.Browser",   // Arc
        "company.thebrowser.dia",
        "com.vivaldi.Vivaldi", "org.chromium.Chromium",
    ]

    /// 以「https 链接默认由谁打开」为准；探测不到时回退 Chrome（老行为）。
    public static func detect() -> DefaultBrowser {
        let fallback = DefaultBrowser(bundleID: "com.google.Chrome", name: "Google Chrome", isScriptable: true)
        guard let appURL = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://meet.google.com")!),
              let bundle = Bundle(url: appURL), let id = bundle.bundleIdentifier else { return fallback }
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? appURL.deletingPathExtension().lastPathComponent
        return DefaultBrowser(bundleID: id, name: name,
                              isScriptable: isScriptable(bundleID: id, info: bundle.infoDictionary ?? [:]))
    }

    /// An unknown browser counts when it ships a scripting dictionary, so a new Chromium fork works
    /// without being added to the list. `browserTabs(of:)` checks every key before reading it.
    static func isScriptable(bundleID: String, info: [String: Any]) -> Bool {
        knownBundleIDs.contains { $0.caseInsensitiveCompare(bundleID) == .orderedSame }
            || info["OSAScriptingDefinition"] != nil
    }
}

/// Automation permission (System Settings › Privacy & Security › Automation) for one target app.
///
/// Reading a browser that has not been approved yet makes macOS show its prompt, but the prompt closes
/// as soon as the Apple Event times out. With the 5 s timeout below it flashed on every poll and could
/// hardly be answered (seen with ego lite, 2026-12-31). So the permission is asked for separately, on
/// its own thread, where the prompt stays until it is answered; the poll loop skips that browser meanwhile.
enum AutomationAccess {
    enum Status: Equatable { case granted, needsConsent, unavailable }

    static func status(for code: OSStatus) -> Status {
        switch code {
        case noErr: return .granted
        case OSStatus(errAEEventWouldRequireUserConsent): return .needsConsent
        default: return .unavailable   // denied by the user, or the app is gone
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var asking: Set<String> = []

    /// True when the app may be read now. If consent is missing, asks the user, one prompt per app at a time.
    ///
    /// Even the non-asking check runs on its own thread with a bounded wait: while any Automation prompt
    /// for the target is open, the target handles no other Apple Event and that check blocks as well.
    /// Without the bound, an unanswered prompt for one browser stopped detection in all of them.
    static func isGranted(pid: pid_t, bundleID: String, maxWait: TimeInterval = 2,
                          check: @escaping (_ pid: pid_t, _ ask: Bool) -> OSStatus = determine) -> Bool {
        guard lock.withLock({ asking.insert(bundleID).inserted }) else { return false }
        let done = DispatchSemaphore(value: 0)
        let result = Box(OSStatus(errAEEventWouldRequireUserConsent))
        Thread.detachNewThread {
            result.value = check(pid, false)
            let mustAsk = status(for: result.value) == .needsConsent
            if !mustAsk { _ = lock.withLock { asking.remove(bundleID) } }
            done.signal()
            guard mustAsk else { return }
            _ = check(pid, true)   // blocks until the user answers
            _ = lock.withLock { asking.remove(bundleID) }
        }
        // Read `result` only after the signal: on a timeout the thread may still be writing it.
        return done.wait(timeout: .now() + maxWait) == .success && status(for: result.value) == .granted
    }

    private final class Box: @unchecked Sendable {
        var value: OSStatus
        init(_ value: OSStatus) { self.value = value }
    }

    static func determine(pid: pid_t, ask: Bool) -> OSStatus {
        let target = NSAppleEventDescriptor(processIdentifier: pid)
        // `aeDesc` points into `target`, which must outlive the call.
        return withExtendedLifetime(target) {
            guard let desc = target.aeDesc else { return OSStatus(procNotFound) }
            return AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask)
        }
    }
}

/// Google Meet 检测：轮询浏览器标签 URL(找会议室链接) + 麦克风占用确认在通话。
/// The default browser is always checked; other known browsers are checked too while the mic is in use,
/// because people do not always hold meetings in their default browser.
/// 不需浏览器扩展，只需自动化权限(首次弹 TCC：Resound 想控制 <浏览器>)。
/// Tabs are read via ScriptingBridge, per browser instance by pid (see `browserTabs(of:)`).
public final class MeetWatcher: @unchecked Sendable {

    public enum Event {
        case started(url: String, title: String?, micActive: Bool)
        case ended
    }

    public let browser: DefaultBrowser

    public init(browser: DefaultBrowser = .detect()) { self.browser = browser }

    // MARK: 浏览器标签轮询（ScriptingBridge / Apple Events）

    /// 返回当前打开的某个 Meet 会议室的 (URL, 会议名)。会议名取自浏览器标签标题
    /// (日历预订的会议标题通常会出现在标签页标题里)；无会议/浏览器不支持返回 nil。
    /// - includeOthers: also ask the other known browsers that are running. macOS asks for Automation
    ///   permission once per browser, so callers pass false until something is using the mic.
    public func browserMeeting(includeOthers: Bool = true) -> (url: String, title: String?)? {
        for id in Self.bundleIDsToCheck(default: browser, includeOthers: includeOthers) {
            if let hit = Self.firstMeeting(in: browserTabs(of: id)) { return hit }
        }
        return nil
    }

    /// The default browser first (when it can be read), then the other known ones.
    static func bundleIDsToCheck(default browser: DefaultBrowser, includeOthers: Bool) -> [String] {
        let first = browser.isScriptable ? [browser.bundleID] : []
        guard includeOthers else { return first }
        return first + DefaultBrowser.knownBundleIDs.filter {
            $0.caseInsensitiveCompare(browser.bundleID) != .orderedSame
        }
    }

    /// Picks the first meeting-room tab from a list of (URL, title) pairs.
    static func firstMeeting(in tabs: [(url: String, title: String)]) -> (url: String, title: String?)? {
        guard let hit = tabs.first(where: { isMeetingRoom($0.url) }) else { return nil }
        return (hit.url, cleanMeetingTitle(hit.title))
    }

    /// All tabs (URL, title) across **every running instance** of one browser; empty when it is not running.
    ///
    /// Do not use AppleScript `tell application id "<bundle id>"`: several instances can share one
    /// bundle id (e.g. a scraper/automation Chrome started with `--user-data-dir`), and `application id`
    /// resolves to only one of them (observed: the most recently launched, with zero windows). The
    /// Chrome actually hosting the meeting is never asked, so the whole meeting goes undetected
    /// silently. ScriptingBridge addresses each instance by pid instead, and only targets processes
    /// that are already running, so it never launches the browser.
    func browserTabs(of bundleID: String) -> [(url: String, title: String)] {
        var out: [(url: String, title: String)] = []
        for instance in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        where !instance.isTerminated {
            guard AutomationAccess.isGranted(pid: instance.processIdentifier, bundleID: bundleID),
                  let app = SBApplication(processIdentifier: instance.processIdentifier) else { continue }
            app.timeout = 300   // ticks (1/60s) = 5s; a hung instance must not stall the poll loop
            // ScriptingBridge raises ObjC exceptions that Swift cannot catch, and they abort the app.
            // responds(to:) below covers keys missing from the scripting dictionary, but not the
            // browser changing mid-read: enumerating `windows` throws NSRangeException when a window
            // or tab closes between the count and the fetch (crashed a meeting recording, 2026-12-18).
            // Read each instance inside RSCatchObjCException; on an exception, skip it for this poll.
            var found: [(url: String, title: String)] = []
            let exception = RSCatchObjCException {
                guard app.responds(to: NSSelectorFromString("windows")),
                      let windows = app.value(forKey: "windows") as? SBElementArray else { return }
                for case let window as SBObject in windows {
                    guard window.responds(to: NSSelectorFromString("tabs")),
                          let tabs = window.value(forKey: "tabs") as? SBElementArray,
                          let first = tabs.firstObject as? SBObject,
                          first.responds(to: NSSelectorFromString("URL")) else { continue }
                    // Chrome calls the tab title `title`; Safari and ego lite call it `name`. A missing
                    // title only costs the meeting name, so it must not hide the meeting itself.
                    let titleKey = ["title", "name"].first { first.responds(to: NSSelectorFromString($0)) }
                    // Bulk getters: one Apple event per property per window instead of one per tab.
                    // URL/title can be missing value (about:blank etc.) → NSNull → empty string.
                    let urls = (tabs.value(forKey: "URL") as? [Any]) ?? []
                    let titles = titleKey.flatMap { tabs.value(forKey: $0) as? [Any] } ?? []
                    for (i, u) in urls.enumerated() {
                        let title = i < titles.count ? (titles[i] as? String ?? "") : ""
                        found.append((u as? String ?? "", title))
                    }
                }
            }
            if exception == nil { out += found }
        }
        return out
    }

    /// 标签标题清洗成会议名：去掉「Google Meet」装饰、未读数前缀；只剩 "Meet"/空 → nil。
    static func cleanMeetingTitle(_ raw: String) -> String? {
        var t = raw.trimmingCharacters(in: .whitespaces)
        // 去掉未读数前缀，如 "(3) "
        if let r = t.range(of: #"^\(\d+\)\s*"#, options: .regularExpression) { t.removeSubrange(r) }
        for suffix in [" - Google Meet", " – Google Meet", " | Google Meet", " - Meet", " – Meet"] {
            if t.hasSuffix(suffix) { t = String(t.dropLast(suffix.count)) }
        }
        for prefix in ["Meet - ", "Meet – ", "Google Meet - ", "Google Meet – "] {
            if t.hasPrefix(prefix) { t = String(t.dropFirst(prefix.count)) }
        }
        t = t.trimmingCharacters(in: .whitespaces)
        return (t.isEmpty || t == "Meet" || t == "Google Meet") ? nil : t
    }

    /// 会议室 URL 模式：meet.google.com/[可选路径段/]三-四-三 小写字母（排除落地页 meet.google.com/、/landing 等）。
    /// Google 会给会议码前加路径段，如 meet.google.com/meet/qzq-ityb-ztv，必须容忍，否则整场会静默检测不到。
    static func isMeetingRoom(_ url: String) -> Bool {
        guard let re = try? NSRegularExpression(pattern: "meet\\.google\\.com/(?:[A-Za-z0-9_-]+/)*[a-z]{3}-[a-z]{4}-[a-z]{3}(?![a-z])") else { return false }
        return re.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil
    }

    /// 从会议室 URL 取会议码（`abc-defg-hij`）；非会议室 URL 返回 nil。
    public static func meetingCode(from url: String) -> String? {
        isMeetingRoom(url) ? CalendarText.meetCode(in: url) : nil
    }

    // MARK: 麦克风占用（CoreAudio）

    /// 默认输入设备是否正被某进程使用（在通话/录音）。
    public func micInUse() -> Bool {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var devAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
            &devAddr, 0, nil, &size, &deviceID) == noErr, deviceID != 0 else { return false }

        var running = UInt32(0)
        var rsize = UInt32(MemoryLayout<UInt32>.size)
        var runAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(deviceID, &runAddr, 0, nil, &rsize, &running) == noErr else { return false }
        return running != 0
    }

    // MARK: 轮询循环（状态机：进入会议触发一次 started，离开触发 ended）

    /// 持续轮询，进入/离开会议时回调。requireMic=true 时需"会议室 URL + 麦克风占用"才算在通话。
    /// 一直跑到 Task 被取消。
    /// - endConfirmations: 连续多少次「非会议」才判定为结束（防抖）。浏览器标签轮询偶发读不到 /
    ///   麦克风瞬时释放会误判结束——自动停录依赖 `.ended`，误触发会把录音中途掐掉，故需连续确认。
    public func watch(intervalSec: Double = 4, requireMic: Bool = true, endConfirmations: Int = 1,
                      onEvent: @escaping (Event) -> Void) async {
        var inMeeting = false
        var inactiveStreak = 0
        while !Task.isCancelled {
            let micReady = !requireMic || micInUse()
            let meeting = browserMeeting(includeOthers: micReady)
            let active = meeting != nil && micReady
            if active {
                inactiveStreak = 0
                if !inMeeting {
                    inMeeting = true
                    onEvent(.started(url: meeting!.url, title: meeting!.title, micActive: micInUse()))
                }
            } else if inMeeting {
                inactiveStreak += 1
                if inactiveStreak >= max(1, endConfirmations) {
                    inMeeting = false; inactiveStreak = 0
                    onEvent(.ended)
                }
            }
            try? await Task.sleep(nanoseconds: UInt64(intervalSec * 1_000_000_000))
        }
    }
}
