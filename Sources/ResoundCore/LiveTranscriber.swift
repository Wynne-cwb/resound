import Foundation

// Live transcript while recording (2026-12-22, ported from GuGu's engine): a Python sidecar
// (Resources/live_asr.py, Qwen3-ASR via mlx-audio) reads the 16 kHz mix on stdin and prints drafts and
// settled lines; `LiveTranscriber` turns them into `LiveUpdate`s for the app (RecBadgePanel's second
// row and the transcript list). Nothing is saved: the full transcript still comes from the normal
// pipeline after the recording. The recording never depends on the sidecar: if it dies, a `failed`
// update goes out and the capture carries on.
//
// Live translation (liveTranslate): a second sidecar (Resources/live_mt.py, HY-MT1.5 via mlx-lm) runs
// next to it. Every settled line that is mostly English (`LiveText.englishShare` >= 0.5) goes out with
// `translate: true` and is sent to it; the Chinese streams back as `LiveUpdate.translation`. If the
// translator dies, pending lines get 「（翻译中断）」 and the recording goes on untranslated.

// MARK: - Updates

/// off · loading (model starting) · listening · failed (the sidecar died; recording goes on).
public enum LiveState: String, Sendable { case off, loading, listening, failed }

/// A settled sentence of the current recording (`seq` from 1; times in seconds of the recording).
public struct LiveLine: Equatable, Sendable {
    public var seq: Int
    public var start: Double
    public var end: Double
    public var text: String
    /// liveTranslate on and the line is mostly English: a Chinese translation follows as
    /// `LiveUpdate.translation`. nil when translation is off or the line is not English-dominant.
    public var translate: Bool?
    /// The Chinese translation so far (filled in by `LiveTranscript`).
    public var zh: String?
    public init(seq: Int, start: Double, end: Double, text: String, translate: Bool? = nil, zh: String? = nil) {
        self.seq = seq; self.start = start; self.end = end; self.text = text; self.translate = translate; self.zh = zh
    }
}

/// The Chinese translation of line `seq` so far (repeated as it grows; the last one is the full text).
public struct LiveTranslation: Equatable, Sendable {
    public var seq: Int
    public var zh: String
    public init(seq: Int, zh: String) { self.seq = seq; self.zh = zh }
}

/// The sentence still being spoken (replaced on every update).
public struct LiveDraft: Equatable, Sendable {
    public var start: Double
    public var text: String
    public init(start: Double, text: String) { self.start = start; self.text = text }
}

/// One incremental change of the live transcript. `draft`: keep it, clear it, or replace it.
public struct LiveUpdate: Equatable, Sendable {
    public enum DraftChange: Equatable, Sendable {
        case keep
        case clear
        case set(LiveDraft)
    }
    public var startedAt: String?
    public var state: LiveState
    public var line: LiveLine?
    public var draft: DraftChange
    public var translation: LiveTranslation?
    public var error: String?
    /// Something to tell the user that stays (translation is off to save memory); "" takes it back.
    public var notice: String?

    public init(startedAt: String?, state: LiveState, line: LiveLine? = nil, draft: DraftChange = .keep,
                translation: LiveTranslation? = nil, error: String? = nil, notice: String? = nil) {
        self.startedAt = startedAt; self.state = state; self.line = line; self.draft = draft
        self.translation = translation; self.error = error; self.notice = notice
    }
}

/// What the recorder is doing, as the live transcript follows it.
public enum LiveRecorderPhase: Equatable, Sendable {
    case idle
    case meetingDetected
    /// `startedAt` identifies the recording (updates carry it).
    case recording(startedAt: String)
    case finishing
}

// MARK: - Sidecar messages

/// One stdout line of the sidecar.
enum LiveSidecarMessage: Equatable {
    case ready
    case draft(start: Double, text: String)
    case line(start: Double, end: Double, text: String)

    /// nil for anything that is not a well-formed protocol line (ignored).
    static func parse(_ data: Data) -> LiveSidecarMessage? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = o["type"] as? String else { return nil }
        func num(_ k: String) -> Double? { (o[k] as? NSNumber)?.doubleValue }
        switch type {
        case "ready": return .ready
        case "draft":
            guard let s = num("start"), let t = o["text"] as? String else { return nil }
            return .draft(start: s, text: t)
        case "line":
            guard let s = num("start"), let e = num("end"), let t = o["text"] as? String else { return nil }
            return .line(start: s, end: e, text: t)
        default: return nil
        }
    }
}

/// One stdout line of the translation sidecar.
enum LiveMtMessage: Equatable {
    case ready
    case zh(seq: Int, zh: String, done: Bool)

    static func parse(_ data: Data) -> LiveMtMessage? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = o["type"] as? String else { return nil }
        switch type {
        case "ready": return .ready
        case "zh":
            guard let seq = (o["seq"] as? NSNumber)?.intValue, let zh = o["zh"] as? String else { return nil }
            return .zh(seq: seq, zh: zh, done: (o["done"] as? Bool) ?? false)
        default: return nil
        }
    }

    /// The request line for line `seq` (JSON + newline).
    static func request(seq: Int, text: String) -> Data {
        var d = (try? JSONSerialization.data(withJSONObject: ["seq": seq, "text": text])) ?? Data("{}".utf8)
        d.append(0x0A)
        return d
    }
}

/// Which lines are worth translating.
enum LiveText {
    /// English words / (English words + CJK characters / 1.5): ≥ 0.5 means English-dominant. Words are
    /// `[A-Za-z]+(?:'[A-Za-z]+)?`, CJK characters U+4E00–U+9FFF (same as live_asr.py).
    static func englishShare(_ text: String) -> Double {
        let u = Array(text.unicodeScalars)
        func letter(_ i: Int) -> Bool {
            guard i < u.count else { return false }
            let v = u[i].value
            return (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
        }
        var en = 0, cjk = 0, i = 0
        while i < u.count {
            let v = u[i].value
            if v >= 0x4E00 && v <= 0x9FFF { cjk += 1; i += 1; continue }
            guard letter(i) else { i += 1; continue }
            en += 1
            while letter(i) { i += 1 }
            while i < u.count && u[i] == "'" && letter(i + 1) {
                i += 1
                while letter(i) { i += 1 }
            }
        }
        return Double(en) / max(1e-9, Double(en) + Double(cjk) / 1.5)
    }

    static func shouldTranslate(_ text: String) -> Bool { englishShare(text) >= 0.5 }
}

/// One recording's live transcript: turns sidecar messages into `LiveUpdate`s (numbering the lines).
struct LiveSession: Equatable {
    static let failedText = "实时转录中断"
    static let startFailedText = "实时转录没能启动"
    static let mtFailedText = "（翻译中断）"
    static let mtPausedText = "内存紧张，先只转录，不翻译"
    static let mtStoppedText = "（翻译已关）"

    let startedAt: String
    var seq = 0
    var ready = false
    var failed = false

    init(startedAt: String, ready: Bool = false) { self.startedAt = startedAt; self.ready = ready }

    /// The first update of the session.
    var opening: LiveUpdate { LiveUpdate(startedAt: startedAt, state: ready ? .listening : .loading) }

    mutating func apply(_ m: LiveSidecarMessage) -> LiveUpdate? {
        guard !failed else { return nil }
        switch m {
        case .ready:
            guard !ready else { return nil }
            ready = true
            return LiveUpdate(startedAt: startedAt, state: .listening)
        case .draft(let start, let text):
            ready = true
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return LiveUpdate(startedAt: startedAt, state: .listening,
                              draft: t.isEmpty ? .clear : .set(LiveDraft(start: start, text: t)))
        case .line(let start, let end, let text):
            ready = true
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return nil }
            seq += 1
            return LiveUpdate(startedAt: startedAt, state: .listening,
                              line: LiveLine(seq: seq, start: start, end: end, text: t), draft: .clear)
        }
    }

    /// The sidecar died while the recording goes on. nil when already reported.
    mutating func fail(_ text: String = LiveSession.failedText) -> LiveUpdate? {
        guard !failed else { return nil }
        failed = true
        return LiveUpdate(startedAt: startedAt, state: .failed, draft: .clear, error: text)
    }

    var closing: LiveUpdate { LiveUpdate(startedAt: startedAt, state: .off, draft: .clear) }

    /// The translator is off to save memory (until the user turns it on).
    var paused: LiveUpdate { notice(Self.mtPausedText) }
    /// The user turned translation on or off: that notice no longer holds.
    var unpaused: LiveUpdate { notice("") }
    private func notice(_ text: String) -> LiveUpdate {
        LiveUpdate(startedAt: startedAt, state: failed ? .failed : ready ? .listening : .loading, notice: text)
    }

    /// The translation of line `seq` so far.
    func translation(seq: Int, zh: String) -> LiveUpdate {
        LiveUpdate(startedAt: startedAt, state: failed ? .failed : .listening, translation: LiveTranslation(seq: seq, zh: zh))
    }
}

// MARK: - Process

/// How to start a sidecar.
public struct LiveLaunch: Sendable, Equatable {
    public var executable: URL
    public var arguments: [String]
    public var environment: [String: String]
    public init(executable: URL, arguments: [String], environment: [String: String]) {
        self.executable = executable; self.arguments = arguments; self.environment = environment
    }
}

/// A sidecar process: input on stdin (PCM as int16 LE, or request lines; written on a serial queue so
/// the capture callbacks never block), protocol lines out on stdout (read on a thread until EOF, so
/// every line is delivered before `onExit`), stderr kept as a tail for the log.
final class LiveSidecar: @unchecked Sendable {
    /// Audio waiting to be written beyond this (5 s) is dropped.
    static let maxBacklogSamples = 5 * 16000

    private let process = Process()
    private let stdin: FileHandle
    private let writeQueue = DispatchQueue(label: "resound.live.stdin", qos: .utility)
    private let lock = NSLock()
    private var pending = 0
    private var inputClosed = false
    private var dropped = 0
    private let errTail = TailBuffer(limit: 2000)

    private let name: String

    /// The live-transcript sidecar (stdout parsed as `LiveSidecarMessage`).
    convenience init(_ launch: LiveLaunch, onMessage: @escaping @Sendable (LiveSidecarMessage) -> Void,
                     onExit: @escaping @Sendable (_ status: Int32, _ stderr: String) -> Void) throws {
        try self.init(launch, name: "live-asr", onLine: { if let m = LiveSidecarMessage.parse($0) { onMessage(m) } }, onExit: onExit)
    }

    init(_ launch: LiveLaunch, name: String, onLine: @escaping @Sendable (Data) -> Void,
         onExit: @escaping @Sendable (_ status: Int32, _ stderr: String) -> Void) throws {
        self.name = name
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        process.executableURL = launch.executable
        process.arguments = launch.arguments
        process.environment = launch.environment
        process.qualityOfService = .utility
        process.standardInput = inPipe
        process.standardOutput = outPipe
        process.standardError = errPipe
        stdin = inPipe.fileHandleForWriting
        let tail = errTail
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { tail.append(d) }
        }
        // Exit time of the process: stdout is read until EOF, or until 1 s after the exit (a child
        // it left behind could keep the pipe open).
        let exitedAt = LockedDate()
        process.terminationHandler = { _ in exitedAt.set(Date()) }
        try process.run()
        // A dead sidecar must not kill the app with SIGPIPE.
        _ = fcntl(stdin.fileDescriptor, F_SETNOSIGPIPE, 1)
        let proc = process
        let reader = Thread {
            let fd = outPipe.fileHandleForReading.fileDescriptor
            var partial = Data()
            var buf = [UInt8](repeating: 0, count: 1 << 14)
            while true {
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let r = poll(&pfd, 1, 200)
                if r < 0 && errno == EINTR { continue }
                if r == 0 {
                    if let t = exitedAt.get(), Date().timeIntervalSince(t) > 1 { break }
                    continue
                }
                let n = read(fd, &buf, buf.count)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                partial.append(contentsOf: buf[0..<n])
                while let nl = partial.firstIndex(of: 0x0A) {
                    let line = partial[partial.startIndex..<nl]
                    partial = Data(partial[partial.index(after: nl)...])
                    onLine(Data(line))
                }
            }
            proc.waitUntilExit()
            try? outPipe.fileHandleForReading.close()
            errPipe.fileHandleForReading.readabilityHandler = nil
            try? errPipe.fileHandleForReading.close()
            onExit(proc.terminationStatus, tail.text)
        }
        reader.name = "\(name) stdout"
        reader.start()
    }

    var pid: Int32 { process.processIdentifier }

    /// Queues 16 kHz mono samples for the sidecar. Cheap: conversion and writing happen on the queue.
    func feed(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        lock.lock()
        if inputClosed { lock.unlock(); return }
        if pending + samples.count > Self.maxBacklogSamples {
            dropped += samples.count
            let first = dropped == samples.count
            lock.unlock()
            if first { AppLog.log("\(name): more than 5 s of audio waiting, dropping audio") }
            return
        }
        pending += samples.count
        lock.unlock()
        writeQueue.async { [self] in
            let data = Self.int16LE(samples)
            let ok = Self.writeAll(stdin.fileDescriptor, data)
            lock.lock()
            pending -= samples.count
            if !ok { inputClosed = true }
            lock.unlock()
        }
    }

    /// Queues raw bytes for stdin (request lines of the translation sidecar).
    func send(_ data: Data) {
        lock.lock()
        if inputClosed { lock.unlock(); return }
        lock.unlock()
        writeQueue.async { [self] in
            if !Self.writeAll(stdin.fileDescriptor, data) { lock.lock(); inputClosed = true; lock.unlock() }
        }
    }

    /// No more input: stdin closes after what is queued (the sidecar then commits and exits).
    func closeInput() {
        lock.lock()
        let was = inputClosed
        inputClosed = true
        lock.unlock()
        guard !was else { return }
        writeQueue.async { [stdin] in try? stdin.close() }
    }

    func terminate() {
        closeInput()
        if process.isRunning { process.terminate() }
    }

    static func int16LE(_ samples: [Float]) -> Data {
        var d = Data(count: samples.count * 2)
        d.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: Int16.self)
            for (i, s) in samples.enumerated() {
                let v = Int16(max(-32768, min(32767, (s * 32767).rounded())))
                p[i] = v.littleEndian
            }
        }
        return d
    }

    private static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard var p = raw.baseAddress else { return true }
            var left = raw.count
            while left > 0 {
                let n = write(fd, p, left)
                if n < 0 { if errno == EINTR { continue }; return false }
                left -= n; p += n
            }
            return true
        }
    }
}

/// A date set from another thread.
final class LockedDate: @unchecked Sendable {
    private let lock = NSLock()
    private var d: Date?
    func set(_ v: Date) { lock.lock(); d = v; lock.unlock() }
    func get() -> Date? { lock.lock(); defer { lock.unlock() }; return d }
}

// MARK: - Memory

/// Whether the Mac has memory to spare for the translation model (2026-12-23). The two live models take
/// about 2.8 GB; on a Mac that is already short of it, macOS starts swapping and everything freezes.
/// kern.memorystatus_level is not used: it said 31 % free (4.9 GB) with 9.6 GB swapped out.
public enum LiveMemory {
    /// Both models are started together: 2.8 GB, and some room for the meeting itself.
    static let neededToStart: UInt64 = 3_584 << 20
    /// Running with less than this available: give the model's memory back.
    static let neededToRun: UInt64 = 1 << 30
    /// Running and swapping this much per second: the Mac is about to freeze (an estimate).
    static let heavySwapping: Double = 100 * 1_048_576

    /// What one look at the system gives.
    struct Reading: Sendable {
        /// kern.memorystatus_vm_pressure_level: 1 normal, 2 warning, 4 critical.
        var pressure: Int
        /// Bytes that can be used without compressing or swapping: free, purgeable and file cache.
        var available: UInt64
        /// Bytes read from and written to swap since the Mac started.
        var swapped: UInt64
        /// Seconds, monotonic.
        var at: TimeInterval
    }

    /// Starting: both models must fit, and a warning is enough to wait; the user can still turn
    /// translation on.
    static func isTight(starting r: Reading) -> Bool { r.pressure > 1 || r.available < neededToStart }

    /// Running: give the model's memory back when the system calls it critical, when little is really
    /// available, or when it keeps swapping. A warning alone does not count, nor do 2 GB available or one
    /// burst of swapping: a 16 GB M3 showed all three with both models running well (2026-12-23), so the
    /// caller waits for two checks in a row.
    static func isTight(running r: Reading, swapPerSecond: Double) -> Bool {
        r.pressure >= 4 || r.available < neededToRun || (r.pressure > 1 && swapPerSecond >= heavySwapping)
    }

    /// Bytes per second swapped between two readings (0 when they are too far apart to tell).
    static func swapPerSecond(_ a: Reading?, _ b: Reading) -> Double {
        guard let a, b.at > a.at, b.at - a.at <= 30, b.swapped >= a.swapped else { return 0 }
        return Double(b.swapped - a.swapped) / (b.at - a.at)
    }

    /// Now, on this Mac (nil when the system does not say).
    static func read() -> Reading? {
        var s = vm_statistics64()
        var n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let ok = withUnsafeMutablePointer(to: &s) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(host, HOST_VM_INFO64, $0, &n) }
        }
        guard ok == KERN_SUCCESS, let pressure = sysctl("kern.memorystatus_vm_pressure_level") else { return nil }
        let page = UInt64(getpagesize())
        return Reading(pressure: pressure,
                       available: (UInt64(s.free_count) + UInt64(s.purgeable_count) + UInt64(s.external_page_count)) * page,
                       swapped: (s.swapins + s.swapouts) * page, at: ProcessInfo.processInfo.systemUptime)
    }

    /// For the log, to tune the limits: 「3.4 GB available, pressure 1」.
    public static var summary: String {
        guard let r = read() else { return "memory unknown" }
        return String(format: "%.1f GB available, pressure %d", Double(r.available) / 1_073_741_824, r.pressure)
    }

    private static func sysctl(_ name: String) -> Int? {
        var v: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname(name, &v, &size, nil, 0) == 0 ? Int(v) : nil
    }
}

/// Asks `LiveMemory` about this Mac; keeps the last reading, to see how much is swapped in between.
public final class LiveMemoryCheck: @unchecked Sendable {
    private let lock = NSLock()
    private var last: LiveMemory.Reading?

    public init() {}

    /// False when the system does not say.
    public func isTight(starting: Bool) -> Bool {
        guard let now = LiveMemory.read() else { return false }
        lock.lock(); let swap = LiveMemory.swapPerSecond(last, now); last = now; lock.unlock()
        if starting { return LiveMemory.isTight(starting: now) }
        let tight = LiveMemory.isTight(running: now, swapPerSecond: swap)
        if tight { AppLog.log("live-mt: short of memory: \(LiveMemory.summary), swapping \(Int(swap / 1_048_576)) MB/s") }
        return tight
    }
}

// MARK: - Lifecycle

/// Starts, feeds and stops the sidecar following the recorder: spawned at `meetingDetected` (preload)
/// or at the start of a recording, stdin closed when the recording ends (the last sentence is committed,
/// then `off`), killed when the phase returns to idle without a recording. The translation sidecar
/// (when `mtLaunch` gives one) follows the same lifecycle; at the end it gets the last lines, its stdin
/// closes after the ASR sidecar exits, and `off` goes out once both are done.
public final class LiveTranscriber: @unchecked Sendable {
    /// A sidecar process (and its translator) and the recording it serves (none while preloaded).
    final class Run: @unchecked Sendable {
        var sidecar: LiveSidecar?
        var session: LiveSession?
        var ready = false
        var ending = false
        var exited = false
        /// `off` was sent.
        var closed = false
        // Translation
        var mt: LiveSidecar?
        var mtExited = false
        /// The translator died (or did not start) during this recording: no more translations.
        var mtFailed = false
        /// The translator was not started, or was stopped, because the Mac is short of memory.
        var mtPaused = false
        /// Counts the translators of this run (it can be turned off and on): messages and the exit of an
        /// earlier one are ignored.
        var mtID = 0
        /// Lines sent for translation whose final text has not arrived, and the last text sent per line.
        var pending: [Int] = []
        var lastZh: [Int: String] = [:]

        var translating: Bool { mt != nil && !mtExited && !mtFailed }
        var mtDone: Bool { mt == nil || mtExited }
    }

    private let lock = NSLock()
    private let emit: @Sendable (LiveUpdate) -> Void
    private let launch: @Sendable () -> LiveLaunch?
    private let mtLaunch: @Sendable () -> LiveLaunch?
    private let memoryTight: @Sendable (_ starting: Bool) -> Bool
    /// While translating, how often memory is checked; short of it twice in a row stops the translator.
    var memoryPoll: TimeInterval = 5
    private var current: Run?
    /// Every run with a process still alive (keeps it until both its sidecars are gone).
    private var runs: [ObjectIdentifier: Run] = [:]
    /// After stdin closes, how long a sidecar gets to finish and exit before it is killed.
    public var exitTimeout: TimeInterval = 15

    /// `emit` is called on background threads (keep it cheap; hop to the main thread for the UI).
    /// `launch` / `mtLaunch` say how to start the sidecars now (nil: off or not ready).
    public init(emit: @escaping @Sendable (LiveUpdate) -> Void, launch: @escaping @Sendable () -> LiveLaunch?,
                mtLaunch: @escaping @Sendable () -> LiveLaunch? = { nil },
                memoryTight: @escaping @Sendable (_ starting: Bool) -> Bool = { _ in false }) {
        self.emit = emit
        self.launch = launch
        self.mtLaunch = mtLaunch
        self.memoryTight = memoryTight
    }

    /// Follows the recorder: preload at meetingDetected, start (or adopt the preload) at recording,
    /// end at finishing, end + drop a preload at idle.
    public func recorderChanged(_ phase: LiveRecorderPhase) {
        switch phase {
        case .meetingDetected: preload()
        case .recording(let at): begin(startedAt: at)
        case .finishing: end()
        case .idle: end(); dropPreload()
        }
    }

    /// Where the capture sends the 16 kHz mix (nil: no live transcript for this recording).
    public func sink() -> (@Sendable ([Float]) -> Void)? {
        lock.lock(); defer { lock.unlock() }
        guard let run = current, let s = run.session, !s.failed, let sc = run.sidecar else { return nil }
        return { [weak sc] samples in sc?.feed(samples) }
    }

    public var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return current?.sidecar != nil && current?.exited == false }
    /// The current sidecar said it is ready (tests: no fixed sleeps).
    var isReady: Bool { lock.lock(); defer { lock.unlock() }; return current?.ready == true }
    /// The translator of the current run is alive (tests).
    public var isTranslating: Bool { lock.lock(); defer { lock.unlock() }; return current?.translating == true }

    // MARK: Transitions

    private func preload() {
        lock.lock(); let has = current != nil; lock.unlock()
        guard !has, let l = launch() else { return }
        let run = Run()
        spawnMt(run)   // first, so the first lines already find it
        do { try spawn(run, l) } catch {
            AppLog.error("live-asr preload failed", error)
            run.mt?.terminate()
            return
        }
        lock.lock()
        if current == nil { current = run; lock.unlock() }
        else { lock.unlock(); run.sidecar?.terminate(); run.mt?.terminate() }   // lost a race: keep the other one
    }

    private func begin(startedAt: String) {
        lock.lock()
        if let run = current, let s = run.session {
            if s.startedAt == startedAt { lock.unlock(); return }
            lock.unlock(); end(); lock.lock()      // a different recording still attached: close it
        }
        var run = current
        if let r = run, r.exited { current = nil; run = nil; r.mt?.terminate() }
        lock.unlock()

        if run == nil {
            guard let l = launch() else { return }   // off, or the runtime is not ready
            let r = Run()
            r.session = LiveSession(startedAt: startedAt)
            spawnMt(r)   // first, so the first lines already find it
            do { try spawn(r, l) } catch {
                AppLog.error("live-asr did not start", error)
                r.mt?.terminate()
                var s = LiveSession(startedAt: startedAt)
                emit(s.opening)
                if let u = s.fail(LiveSession.startFailedText) { emit(u) }
                emit(s.closing)
                return
            }
            lock.lock(); current = r; let opening = r.session!.opening, paused = r.mtPaused ? r.session!.paused : nil; lock.unlock()
            emit(opening)
            if let paused { emit(paused) }
            return
        }
        let r = run!
        // A preloaded translator that died meanwhile is started again for the recording.
        lock.lock(); let respawn = r.mt == nil || r.mtExited; lock.unlock()
        if respawn { spawnMt(r) }
        lock.lock()
        r.session = LiveSession(startedAt: startedAt, ready: r.ready)
        r.mtFailed = false; r.pending = []; r.lastZh = [:]
        let opening = r.session!.opening, paused = r.mtPaused ? r.session!.paused : nil
        lock.unlock()
        emit(opening)
        if let paused { emit(paused) }
    }

    /// The recording ended: close stdin, let the sidecar commit, then `off` (once it and the translator
    /// are done, or after the timeouts).
    private func end() {
        lock.lock()
        guard let run = current, run.session != nil else { lock.unlock(); return }
        current = nil
        run.ending = true
        let exited = run.exited
        lock.unlock()
        if exited { finishIfDone(run); return }
        run.sidecar?.closeInput()
        let timeout = exitTimeout
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { [weak run] in
            guard let run, let sc = run.sidecar else { return }
            self.lock.lock(); let still = !run.exited; self.lock.unlock()
            if still { AppLog.log("live-asr did not exit in \(Int(timeout)) s after the recording: killing it"); sc.terminate() }
        }
    }

    /// Ending and the ASR sidecar is gone: close the translator's stdin (it finishes what it has), and
    /// send `off` once it is gone too.
    private func finishIfDone(_ run: Run) {
        lock.lock()
        guard run.ending, run.exited, !run.closed, let s = run.session else { lock.unlock(); return }
        let mt = run.mt
        if !run.mtDone {
            lock.unlock()
            mt?.closeInput()
            let timeout = exitTimeout
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { [weak run] in
                guard let run, let mt = run.mt else { return }
                self.lock.lock(); let still = !run.mtExited; self.lock.unlock()
                if still { AppLog.log("live-mt did not exit in \(Int(timeout)) s after the recording: killing it"); mt.terminate() }
            }
            return
        }
        run.closed = true
        let interrupted = run.pending.map { s.translation(seq: $0, zh: LiveSession.mtFailedText) }
        run.pending = []
        lock.unlock()
        for u in interrupted { emit(u) }
        emit(s.closing)
    }

    /// Back to idle without a recording: the preloaded sidecars go.
    private func dropPreload() {
        lock.lock()
        guard let run = current, run.session == nil else { lock.unlock(); return }
        current = nil
        lock.unlock()
        run.sidecar?.terminate()
        run.mt?.terminate()
    }

    /// Turns translation on for the recording that is running, whatever the memory (still watched while
    /// it runs); lines from now on are translated. False when there is no such recording or the
    /// translator did not start.
    @discardableResult
    public func startTranslating(_ l: LiveLaunch) -> Bool {
        lock.lock()
        guard let run = current, run.session != nil, !run.exited else { lock.unlock(); return false }
        if run.translating { lock.unlock(); return true }
        run.mtFailed = false; run.mtPaused = false; run.pending = []; run.lastZh = [:]
        lock.unlock()
        AppLog.log("live-mt turned on: \(LiveMemory.summary)")
        spawnMt(run, l)
        lock.lock(); let on = run.translating, update = run.session?.unpaused; lock.unlock()
        if on, let update { emit(update) }
        return on
    }

    /// Turns translation off for the recording that is running and frees its memory at once. The
    /// transcript goes on; lines still waiting say so.
    public func stopTranslating() {
        lock.lock()
        guard let run = current, let s = run.session, let mt = run.mt else { lock.unlock(); return }
        run.mt = nil
        run.mtID += 1
        let updates = run.pending.map { s.translation(seq: $0, zh: LiveSession.mtStoppedText) }
        run.pending = []; run.lastZh = [:]
        lock.unlock()
        AppLog.log("live-mt turned off: \(LiveMemory.summary)")
        mt.terminate()
        for u in updates { emit(u) }
    }

    /// The setting was turned off: end a running live transcript, drop a preload.
    public func disable() {
        end()
        dropPreload()
    }

    /// App exit: kill every sidecar.
    public func shutdown() {
        lock.lock()
        let all = Array(runs.values)
        lock.unlock()
        for r in all { r.sidecar?.terminate(); r.mt?.terminate() }
    }

    // MARK: Process events

    private func spawn(_ run: Run, _ l: LiveLaunch) throws {
        let sc = try LiveSidecar(l, onMessage: { [weak self, weak run] m in
            guard let self, let run else { return }
            self.message(m, run)
        }, onExit: { [weak self, weak run] status, stderr in
            guard let self, let run else { return }
            self.exited(run, status: status, stderr: stderr)
        })
        lock.lock()
        run.sidecar = sc
        runs[ObjectIdentifier(run)] = run
        lock.unlock()
        AppLog.log("live-asr started (pid \(sc.pid))")
    }

    /// Starts the translator for `run` when translation is on and ready. A failed start leaves the run
    /// without one (lines then go out untranslated).
    private func spawnMt(_ run: Run) {
        guard let l = mtLaunch() else { return }
        let tight = memoryTight(true)
        lock.lock(); run.mtPaused = tight; lock.unlock()
        AppLog.log("live-mt \(tight ? "not started, the Mac is short of memory" : "starting"): \(LiveMemory.summary)")
        if !tight { spawnMt(run, l) }
    }

    private func spawnMt(_ run: Run, _ l: LiveLaunch) {
        lock.lock(); run.mtID += 1; let id = run.mtID; lock.unlock()
        do {
            let mt = try LiveSidecar(l, name: "live-mt", onLine: { [weak self, weak run] d in
                guard let self, let run, let m = LiveMtMessage.parse(d) else { return }
                self.mtMessage(m, run, id)
            }, onExit: { [weak self, weak run] status, stderr in
                guard let self, let run else { return }
                self.mtExited(run, id, status: status, stderr: stderr)
            })
            lock.lock()
            // Turned on just as the recording ended: nobody would stop it.
            if run.ending { lock.unlock(); mt.terminate(); return }
            run.mt = mt; run.mtExited = false; runs[ObjectIdentifier(run)] = run
            lock.unlock()
            AppLog.log("live-mt started (pid \(mt.pid))")
            watchMemory(run, id, tightBefore: false)
        } catch {
            AppLog.error("live-mt did not start", error)
            lock.lock(); run.mtFailed = true; lock.unlock()
        }
    }

    /// Checks memory every `memoryPoll` seconds while the translator of a recording runs.
    private func watchMemory(_ run: Run, _ id: Int, tightBefore: Bool) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + memoryPoll) { [weak self, weak run] in
            guard let self, let run else { return }
            self.lock.lock()
            let on = id == run.mtID && run.translating && !run.ending, recording = run.session != nil
            self.lock.unlock()
            guard on else { return }
            let tight = recording && self.memoryTight(false)
            if tight && tightBefore { self.pauseTranslation(run, id) } else { self.watchMemory(run, id, tightBefore: tight) }
        }
    }

    /// Short of memory mid-recording: the translator goes (its memory is free at once), the transcript
    /// goes on untranslated.
    private func pauseTranslation(_ run: Run, _ id: Int) {
        lock.lock()
        guard id == run.mtID, run.translating, !run.ending, let s = run.session else { lock.unlock(); return }
        run.mtFailed = true
        run.mtPaused = true
        let updates = run.pending.map { s.translation(seq: $0, zh: LiveSession.mtFailedText) } + [s.paused]
        run.pending = []
        run.lastZh = [:]
        let mt = run.mt
        lock.unlock()
        AppLog.log("live-mt stopped, the Mac is short of memory: \(LiveMemory.summary)")
        mt?.terminate()
        for u in updates { emit(u) }
    }

    private func message(_ m: LiveSidecarMessage, _ run: Run) {
        lock.lock()
        if m == .ready { run.ready = true }
        var update: LiveUpdate?
        if var s = run.session { update = s.apply(m); run.session = s }
        var request: (LiveSidecar, Data)?
        if var u = update, var line = u.line, run.translating, let mt = run.mt, LiveText.shouldTranslate(line.text) {
            line.translate = true
            u.line = line
            update = u
            run.pending.append(line.seq)
            request = (mt, LiveMtMessage.request(seq: line.seq, text: line.text))
        }
        lock.unlock()
        if let update { emit(update) }
        if let (mt, data) = request { mt.send(data) }
    }

    private func mtMessage(_ m: LiveMtMessage, _ run: Run, _ id: Int) {
        guard case .zh(let seq, let zh, let done) = m else { return }
        lock.lock()
        guard id == run.mtID, let s = run.session, !run.mtFailed, run.pending.contains(seq) else { lock.unlock(); return }
        var update: LiveUpdate?
        if run.lastZh[seq] != zh {
            run.lastZh[seq] = zh
            update = s.translation(seq: seq, zh: zh)
        }
        if done { run.pending.removeAll { $0 == seq }; run.lastZh[seq] = nil }
        lock.unlock()
        if let update { emit(update) }
    }

    private func mtExited(_ run: Run, _ id: Int, status: Int32, stderr: String) {
        lock.lock()
        guard id == run.mtID else { lock.unlock(); return }   // turned off
        run.mtExited = true
        if run.exited { runs[ObjectIdentifier(run)] = nil }
        let ending = run.ending
        var updates: [LiveUpdate] = []
        if !ending, let s = run.session, !run.mtFailed {
            // Died mid-recording: pending lines are cut off, the rest of the recording goes untranslated.
            run.mtFailed = true
            updates = run.pending.map { s.translation(seq: $0, zh: LiveSession.mtFailedText) }
            run.pending = []
            run.lastZh = [:]
        }
        lock.unlock()
        if status != 0 || (!ending && run.session != nil) {
            AppLog.log("live-mt exited with \(status)\(stderr.isEmpty ? "" : ": " + String(stderr.suffix(600)))")
        }
        for u in updates { emit(u) }
        if ending { finishIfDone(run) }
    }

    private func exited(_ run: Run, status: Int32, stderr: String) {
        lock.lock()
        run.exited = true
        if run.mtDone { runs[ObjectIdentifier(run)] = nil }
        let ending = run.ending
        var updates: [LiveUpdate] = []
        var dropMt: LiveSidecar?
        if ending {
            // `off` is sent by finishIfDone (after the translator).
        } else if var s = run.session {
            if let u = s.fail() { updates.append(u) }
            run.session = s
        } else if current === run {
            current = nil   // a preload died: the next recording starts a fresh one
            dropMt = run.mt
        }
        lock.unlock()
        if status != 0 || (!ending && run.session != nil) {
            AppLog.log("live-asr exited with \(status)\(stderr.isEmpty ? "" : ": " + String(stderr.suffix(600)))")
        }
        for u in updates { emit(u) }
        dropMt?.terminate()
        if ending { finishIfDone(run) }
    }
}
