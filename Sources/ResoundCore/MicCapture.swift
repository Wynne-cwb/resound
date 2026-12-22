import Foundation
import AVFoundation
import CoreAudio
import CoreMedia

/// The microphone track file. Its format stays the same for the whole recording: buffers in another
/// format (another device) are converted to it, and time without a microphone is filled with silence,
/// so a frame's position in the file stays its time in the recording (`StreamingMix` aligns
/// the two tracks by their start only).
final class MicTrack: @unchecked Sendable {
    private let lock = NSLock()
    private var file: AVAudioFile?
    private let format: AVAudioFormat
    private var written: AVAudioFramePosition = 0
    /// Host-clock seconds where the last buffer ended.
    private var lastEnd: Double?
    private var converter: LiveResampler?
    private var firstHost: Double?

    init(url: URL, format: AVAudioFormat) throws {
        self.format = format
        file = try AVAudioFile(forWriting: url, settings: format.settings)
    }

    /// Host-clock seconds of the first buffer.
    var startHost: Double? { lock.withLock { firstHost } }

    /// `host`: host-clock seconds of the buffer's first frame (nil: unknown).
    func append(_ buf: AVAudioPCMBuffer, host: Double?) {
        lock.lock(); defer { lock.unlock() }
        guard let file else { return }
        if firstHost == nil { firstHost = host }
        // Only real gaps (a device change): small timing jitter must not cut silence into the words.
        if let host, let firstHost, let lastEnd, host - lastEnd > 0.25 {
            fillSilence(upTo: AVAudioFramePosition((host - firstHost) * format.sampleRate), in: file)
        }
        if let host { lastEnd = host + Double(buf.frameLength) / buf.format.sampleRate }
        if buf.format == format {
            if (try? file.write(from: buf)) != nil { written += AVAudioFramePosition(buf.frameLength) }
            return
        }
        if converter == nil || converter?.format != buf.format {
            converter = LiveResampler(inputFormat: buf.format, outputRate: format.sampleRate)
        }
        guard let mono = converter?.process(buf), !mono.isEmpty,
              let out = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(mono.count)),
              let dst = out.floatChannelData else { return }
        out.frameLength = AVAudioFrameCount(mono.count)
        for c in 0..<Int(out.format.channelCount) { dst[c].update(from: mono, count: mono.count) }
        if (try? file.write(from: out)) != nil { written += AVAudioFramePosition(mono.count) }
    }

    /// Later buffers are ignored.
    func close() { lock.withLock { file = nil } }

    private func fillSilence(upTo target: AVAudioFramePosition, in file: AVAudioFile) {
        let chunk: AVAudioFrameCount = 65536
        guard target > written, let zeros = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk),
              let p = zeros.floatChannelData else { return }
        for c in 0..<Int(zeros.format.channelCount) { p[c].update(repeating: 0, count: Int(chunk)) }
        while written < target {
            zeros.frameLength = AVAudioFrameCount(min(AVAudioFramePosition(chunk), target - written))
            guard (try? file.write(from: zeros)) != nil else { return }
            written += AVAudioFramePosition(zeros.frameLength)
        }
    }
}

/// Records the default microphone and keeps doing so when it changes (headphones put on or taken off).
///
/// Not AVAudioEngine: its input node also opens the default output. With Bluetooth headphones every start
/// switches them to call mode, which the engine takes for a configuration change and stops; starting it
/// again repeats that forever and records nothing (2026-12-22, 1.5 s loop). A capture session opens the
/// microphone only. Voice processing stays off: it gave silent microphone tracks (2026-07-02).
final class MicCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// No buffer for this long: reopen. Bluetooth headphones need a second or two before the first one.
    /// Doubled (up to `maxStallSeconds`) while reopening does not help.
    private static let stallSeconds = 4.0
    private static let maxStallSeconds = 16.0

    private let queue = DispatchQueue(label: "resound.meeting.mic")
    private let sampleQueue = DispatchQueue(label: "resound.meeting.mic.samples")
    private let url: URL
    private let onBuffer: (AVAudioPCMBuffer) -> Void
    // On `queue`.
    private var session: AVCaptureSession?
    private var deviceUID: String?
    private var timer: DispatchSourceTimer?
    private var defaultListener: AudioObjectPropertyListenerBlock?
    private var lastOpen = 0.0
    private var stallLimit = MicCapture.stallSeconds
    private var changeScheduled = false
    private var failing = false
    // Under `lock` (used by the sample queue).
    private let lock = NSLock()
    private var lastBuffer = 0.0
    private var track: MicTrack?
    private var current: AVCaptureSession?

    /// `onBuffer` runs on the sample queue, after the buffer went to the file; keep it cheap.
    init(url: URL, onBuffer: @escaping (AVAudioPCMBuffer) -> Void) {
        self.url = url; self.onBuffer = onBuffer
    }

    var startHost: Double? { lock.withLock { track }?.startHost }

    func start() throws {
        try queue.sync {
            try open()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 1, repeating: 1)
            t.setEventHandler { [weak self] in self?.checkStalled() }
            t.resume()
            timer = t
            let l: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.scheduleDeviceCheck() }
            var a = Self.defaultInput
            if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, queue, l) == noErr { defaultListener = l }
        }
    }

    func stop() {
        queue.sync {
            timer?.cancel(); timer = nil
            if let l = defaultListener {
                var a = Self.defaultInput
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, queue, l)
                defaultListener = nil
            }
            close()
        }
        sampleQueue.sync {}   // the buffers already handed over are written first
        lock.withLock { track }?.close()
    }

    // MARK: Device

    private static let defaultInput = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                                 mElement: kAudioObjectPropertyElementMain)

    /// The microphone selected in System Settings (its UID is also the capture device's unique ID).
    private static func defaultInputUID() -> String? {
        var a = defaultInput, id = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        var u = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID, mScope: kAudioObjectPropertyScopeGlobal,
                                           mElement: kAudioObjectPropertyElementMain)
        var uid: Unmanaged<CFString>?
        var n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &u, 0, nil, &n, &uid) == noErr else { return nil }
        return uid?.takeRetainedValue() as String?
    }

    private static func now() -> Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }

    private func open() throws {
        lastOpen = Self.now()
        let uid = Self.defaultInputUID()
        guard let device = uid.flatMap({ AVCaptureDevice(uniqueID: $0) }) ?? AVCaptureDevice.default(for: .audio) else {
            throw MeetingRecorderError.startFailed("没有可用的麦克风")
        }
        let input: AVCaptureDeviceInput
        do { input = try AVCaptureDeviceInput(device: device) }
        catch { throw MeetingRecorderError.startFailed("麦克风打不开：\(error.localizedDescription)") }
        try makeTrack(rate: CMAudioFormatDescriptionGetStreamBasicDescription(device.activeFormat.formatDescription)?.pointee.mSampleRate)
        let s = AVCaptureSession(), out = AVCaptureAudioDataOutput()
        guard s.canAddInput(input), s.canAddOutput(out) else { throw MeetingRecorderError.startFailed("麦克风接不上：\(device.localizedName)") }
        s.addInput(input)
        s.addOutput(out)
        out.setSampleBufferDelegate(self, queue: sampleQueue)
        lock.withLock { current = s }
        s.startRunning()
        guard s.isRunning else {
            out.setSampleBufferDelegate(nil, queue: nil)
            throw MeetingRecorderError.startFailed("麦克风启动失败：\(device.localizedName)")
        }
        session = s
        deviceUID = uid ?? device.uniqueID
    }

    private func makeTrack(rate: Double?) throws {
        guard lock.withLock({ track }) == nil else { return }
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: (rate ?? 0) >= 8000 ? rate! : 48000, channels: 1) else { return }
        do {
            let t = try MicTrack(url: url, format: fmt)
            lock.withLock { track = t }
        } catch { throw MeetingRecorderError.startFailed("麦克风文件创建失败：\(error.localizedDescription)") }
    }

    private func close() {
        lock.withLock { current = nil }
        session?.stopRunning()
        session = nil
        deviceUID = nil
    }

    // MARK: Samples

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        let (t, s) = lock.withLock { (track, current) }
        guard let t, let s, let buf = LiveResampler.pcmBuffer(from: sb) else { return }
        lock.withLock { lastBuffer = Self.now() }
        // Same axis as the system audio: seconds on the host clock.
        var pts = CMSampleBufferGetPresentationTimeStamp(sb)
        if let clock = s.synchronizationClock { pts = CMSyncConvertTime(pts, from: clock, to: CMClockGetHostTimeClock()) }
        t.append(buf, host: pts.isNumeric ? CMTimeGetSeconds(pts) : nil)
        onBuffer(buf)
    }

    // MARK: Changes

    /// Headphones change the default device several times in a row: wait for it to settle.
    private func scheduleDeviceCheck() {
        guard timer != nil, !changeScheduled else { return }
        changeScheduled = true
        queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            self.changeScheduled = false
            guard self.timer != nil, let uid = Self.defaultInputUID(), uid != self.deviceUID else { return }
            self.stallLimit = Self.stallSeconds
            self.reopen("换了麦克风")
        }
    }

    private func checkStalled() {
        let now = Self.now(), last = lock.withLock { lastBuffer }
        if last > lastOpen { stallLimit = Self.stallSeconds }
        guard timer != nil, !changeScheduled, now - max(last, lastOpen) > stallLimit else { return }
        if last <= lastOpen { stallLimit = min(stallLimit * 2, Self.maxStallSeconds) }
        reopen("麦克风没有声音数据")
    }

    private func reopen(_ why: String) {
        close()
        do {
            try open()
            failing = false
            AppLog.log("mic: reopened (\(why))")
        } catch {   // checkStalled tries again
            if !failing { AppLog.error("mic: reopen failed (\(why)), retrying", error) }
            failing = true
        }
    }
}
