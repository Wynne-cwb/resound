import Foundation

/// The live transcript as the app shows it (2026-12-22, ported from GuGu's ui/src/lib/liveTranscript.ts):
/// the lines heard so far in the current recording plus the sentence still being spoken, built from
/// `LiveTranscriber`'s incremental updates. Nothing here is saved.
/// With 「英文译成中文」 on, English-dominant lines carry `translate` and their Chinese (`zh`) streams in
/// afterwards as `translation` updates (same seq, growing text). The list shows it under the English;
/// the recording pill shows only Chinese-readable text (see `tail` / `draftText`).
public struct LiveTranscript: Equatable, Sendable {
    /// At most this many settled lines are kept (oldest dropped): hours of meeting.
    public static let maxLines = 2000

    public var startedAt: String?
    public var state: LiveState = .off
    public var lines: [LiveLine] = []
    public var draft: LiveDraft?
    public var error: String?
    /// Told once and kept for the recording; `afterSeq`: the newest line when it came.
    public struct Notice: Equatable, Sendable { public var text: String; public var afterSeq: Int }
    public var notice: Notice?
    /// The pill shows the notice until this many more lines are settled (the list keeps it).
    static let noticeLines = 2

    public init(startedAt: String? = nil, state: LiveState = .off, lines: [LiveLine] = [], draft: LiveDraft? = nil, error: String? = nil) {
        self.startedAt = startedAt; self.state = state; self.lines = lines; self.draft = draft; self.error = error
    }

    /// Applies one update. A new `startedAt` is a new recording (old lines go); a line already held
    /// (same or older seq) is not added twice; `off` empties it (keeping `startedAt`).
    public mutating func apply(_ u: LiveUpdate, keep: Int = LiveTranscript.maxLines) {
        if let at = u.startedAt, at != startedAt {
            self = LiveTranscript(startedAt: at, state: u.state)
        } else {
            state = u.state
        }
        if let line = u.line, !lines.contains(where: { $0.seq >= line.seq }) {
            lines.append(line)
            if lines.count > keep { lines.removeFirst(lines.count - keep) }
        }
        // A translation (streamed: the same seq again with more text) for a line held here.
        if let t = u.translation, let i = lines.firstIndex(where: { $0.seq == t.seq }), lines[i].zh != t.zh {
            lines[i].translate = true
            lines[i].zh = t.zh
        }
        switch u.draft {
        case .keep: break
        case .clear: draft = nil
        case .set(let d): draft = d
        }
        if let n = u.notice { notice = n.isEmpty ? nil : Notice(text: n, afterSeq: lines.last?.seq ?? 0) }
        if let e = u.error { error = e } else if u.state != .failed { error = nil }
        if u.state == .off { self = LiveTranscript(startedAt: startedAt) }
    }

    /// A line as the pill shows it. With translation on, an English line (`translate`) gives its
    /// Chinese, or nothing while that has not started (the pill keeps showing the earlier text).
    public static func readableLine(_ l: LiveLine, translate: Bool) -> String {
        guard translate, l.translate == true else { return l.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return l.zh?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// The end of the settled text (the last few lines joined), for the pill's second row. With
    /// `translate` it is Chinese-readable: translations instead of English lines.
    public func tail(maxChars: Int = 200, translate: Bool = false) -> String {
        if let n = notice, (lines.last?.seq ?? 0) < n.afterSeq + Self.noticeLines { return n.text }
        let parts: [String]
        if translate {
            // From the end: this runs on every update, and a long meeting has hundreds of lines.
            parts = Array(lines.reversed().lazy.map { Self.readableLine($0, translate: true) }.filter { !$0.isEmpty }.prefix(4)).reversed()
        } else {
            parts = lines.suffix(4).map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        let text = parts.joined(separator: " ")
        return text.count > maxChars ? String(text.suffix(maxChars)) : text
    }

    /// The sentence being spoken, as the pill shows it: with `translate` an English one is left out
    /// (its Chinese comes once it settles; not after translation stopped), a Chinese one shows as it is.
    public func draftText(translate: Bool = false) -> String {
        let d = draft?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return translate && notice == nil && LiveText.shouldTranslate(d) ? "" : d
    }

    /// 「03:07」 under an hour, 「1:02:03」 from then on (seconds from the start of the recording).
    public static func clock(_ sec: Double) -> String {
        let s = max(0, Int(sec.isFinite ? sec.rounded(.down) : 0))
        let h = s / 3600, m = (s / 60) % 60, r = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, r) : String(format: "%02d:%02d", m, r)
    }
}

/// The recording pill's second row (nil: the pill stays as it is without the live transcript).
public enum LiveBarRow: Equatable, Sendable {
    public static let loadingText = "实时转录准备中…"
    public static let waitingText = "正在听…"
    public static let failedText = "实时转录中断"

    case loading
    case waiting
    case failed
    /// Settled text (newest at the end) and the sentence still being spoken (shown lighter).
    case words(text: String, draft: String)

    /// `recording`: a recording is on; `setting`: 「录音时实时转录」 is on; `asr`: the runtime's state;
    /// `translate`: 「英文译成中文」 is on (Chinese-readable text only).
    public static func make(recording: Bool, setting: Bool, live: LiveTranscript, asr: LiveAsrStore.State,
                            translate: Bool) -> LiveBarRow? {
        guard recording, setting else { return nil }
        switch live.state {
        case .off:
            // Nothing heard from the sidecar yet: the model is starting, if it can.
            return asr == .ready || asr == .preparing ? .loading : nil
        case .loading: return .loading
        case .failed: return .failed
        case .listening:
            let text = live.tail(translate: translate), draft = live.draftText(translate: translate)
            return text.isEmpty && draft.isEmpty ? .waiting : .words(text: text, draft: draft)
        }
    }
}
