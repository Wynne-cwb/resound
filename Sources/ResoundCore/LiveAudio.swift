import Foundation
import AVFoundation
import CoreMedia

/// Real-time 16 kHz mono audio for the live transcript, taken from the capture callbacks next to the
/// file writing (which stays as it is). Both tracks are resampled to 16 kHz mono and mixed, driven by
/// the microphone: every mic chunk takes the same number of buffered system samples (zeros when there
/// are none). System backlog beyond ~1 s is dropped so the two never drift apart. While the microphone
/// delivers nothing (device change, no microphone), the system audio goes out on its own.

/// Streaming resampler: any PCM format → mono Float32 at 16 kHz (or `outputRate`). Channels are averaged by hand (like
/// `StreamResampler16k`: AVAudioConverter outputs silence for discrete multichannel layouts), the
/// converter only changes the rate and keeps its state across chunks.
public final class LiveResampler {
    public static let rate: Double = 16000
    private let inFormat: AVAudioFormat
    private let monoFormat: AVAudioFormat
    private let outFormat: AVAudioFormat
    private let converter: AVAudioConverter?

    public init?(inputFormat: AVAudioFormat, outputRate: Double = LiveResampler.rate) {
        guard inputFormat.sampleRate > 0,
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inputFormat.sampleRate, channels: 1, interleaved: false),
              let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: outputRate, channels: 1, interleaved: false)
        else { return nil }
        inFormat = inputFormat; monoFormat = mono; outFormat = out
        if inputFormat.sampleRate == outputRate { converter = nil }
        else {
            guard let c = AVAudioConverter(from: mono, to: out) else { return nil }
            converter = c
        }
    }

    /// The format this resampler was made for (a format change needs a new one).
    public var format: AVAudioFormat { inFormat }

    /// Resamples one chunk; returns the mono samples it produced (may be a few fewer or more
    /// than the exact ratio: the converter keeps some frames for the next chunk).
    public func process(_ buffer: AVAudioPCMBuffer) -> [Float] {
        let frames = Int(buffer.frameLength)
        guard frames > 0, let mono = Self.downmix(buffer, into: monoFormat) else { return [] }
        guard let converter else {
            return Array(UnsafeBufferPointer(start: mono.floatChannelData![0], count: frames))
        }
        let cap = AVAudioFrameCount(Double(frames) * outFormat.sampleRate / inFormat.sampleRate + 64)
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: cap) else { return [] }
        var given = false
        var err: NSError?
        _ = converter.convert(to: out, error: &err) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return mono
        }
        guard err == nil, out.frameLength > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
    }

    /// Averages every channel into one Float32 channel at the same rate (Float32 / Int16 / Int32 input).
    static func downmix(_ b: AVAudioPCMBuffer, into mono: AVAudioFormat) -> AVAudioPCMBuffer? {
        let n = Int(b.frameLength)
        let ch = Int(b.format.channelCount)
        guard ch > 0, let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(n)) else { return nil }
        out.frameLength = AVAudioFrameCount(n)
        let dst = out.floatChannelData![0]
        for i in 0..<n { dst[i] = 0 }
        let interleaved = b.format.isInterleaved
        let scale = 1 / Float(ch)
        switch b.format.commonFormat {
        case .pcmFormatFloat32:
            guard let src = b.floatChannelData else { return nil }
            for c in 0..<ch {
                for i in 0..<n { dst[i] += (interleaved ? src[0][i * ch + c] : src[c][i]) * scale }
            }
        case .pcmFormatInt16:
            guard let src = b.int16ChannelData else { return nil }
            for c in 0..<ch {
                for i in 0..<n { dst[i] += Float(interleaved ? src[0][i * ch + c] : src[c][i]) / 32768 * scale }
            }
        case .pcmFormatInt32:
            guard let src = b.int32ChannelData else { return nil }
            for c in 0..<ch {
                for i in 0..<n { dst[i] += Float(interleaved ? src[0][i * ch + c] : src[c][i]) / 2_147_483_648 * scale }
            }
        default:
            return nil
        }
        return out
    }

    /// Copies a capture sample buffer (system audio or microphone) into an AVAudioPCMBuffer: its own format,
    /// or Float32 at the same rate and channels when `downmix` cannot read that one (e.g. 24-bit).
    public static func pcmBuffer(from sb: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let desc = CMSampleBufferGetFormatDescription(sb),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc),
              let fmt = pcmFormat(asbd.pointee) else { return nil }
        let frames = CMSampleBufferGetNumSamples(sb)
        guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        buf.frameLength = AVAudioFrameCount(frames)
        let st = CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(frames), into: buf.mutableAudioBufferList)
        guard st == noErr else { return nil }
        switch fmt.commonFormat {
        case .pcmFormatFloat32, .pcmFormatInt16, .pcmFormatInt32: return buf
        default: return float32(buf)
        }
    }

    /// AVAudioFormat needs a channel layout above 2 channels (audio interfaces, microphone arrays) and is
    /// nil without one, which would drop every buffer. The channels are averaged anyway: discrete is enough.
    private static func pcmFormat(_ asbd: AudioStreamBasicDescription) -> AVAudioFormat? {
        var d = asbd
        guard d.mChannelsPerFrame > 2 else { return AVAudioFormat(streamDescription: &d) }
        guard let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | d.mChannelsPerFrame) else { return nil }
        return AVAudioFormat(streamDescription: &d, channelLayout: layout)
    }

    /// Same rate and channels, only the sample type changes.
    private static func float32(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let f = b.format
        let out = f.channelLayout.map { AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: f.sampleRate, interleaved: false, channelLayout: $0) }
            ?? AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: f.sampleRate, channels: f.channelCount, interleaved: false)
        guard let out, let conv = AVAudioConverter(from: f, to: out),
              let buf = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: b.frameLength),
              (try? conv.convert(to: buf, from: b)) != nil else { return nil }
        return buf
    }
}

/// Mixes the two 16 kHz mono streams, driven by the microphone. Thread-safe (the system and mic
/// callbacks run on different threads).
public final class LiveMixer: @unchecked Sendable {
    /// System samples kept waiting for the mic (≈1 s); older ones are dropped.
    public let maxSystemBacklog: Int
    private let lock = NSLock()
    private var system: [Float] = []

    public init(maxSystemBacklog: Int = 16000) { self.maxSystemBacklog = maxSystemBacklog }

    public func pushSystem(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        system.append(contentsOf: samples)
        if system.count > maxSystemBacklog { system.removeFirst(system.count - maxSystemBacklog) }
    }

    /// Mixes one mic chunk with as many buffered system samples (zeros when short); returns the mix.
    public func pushMic(_ mic: [Float]) -> [Float] {
        guard !mic.isEmpty else { return [] }
        lock.lock()
        let take = min(mic.count, system.count)
        let sys = Array(system.prefix(take))
        system.removeFirst(take)
        lock.unlock()
        var out = mic
        for i in 0..<take { out[i] = max(-1, min(1, out[i] + sys[i])) }
        return out
    }

    /// Takes all buffered system samples (the microphone is not delivering).
    public func takeSystem() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        defer { system.removeAll(keepingCapacity: true) }
        return system
    }

    public var systemBacklog: Int { lock.lock(); defer { lock.unlock() }; return system.count }
}

/// What `MeetingRecorder` calls from its capture callbacks: resamples both tracks, mixes them and
/// hands 16 kHz mono chunks to `sink`. Keep `sink` cheap and thread-safe (it runs on the mic tap thread,
/// or on the system audio queue while the microphone delivers nothing).
final class LiveTap: @unchecked Sendable {
    private let sink: @Sendable ([Float]) -> Void
    private let mixer = LiveMixer()
    private let lock = NSLock()
    private var micResampler: LiveResampler?
    private var sysResampler: LiveResampler?
    /// Without a mic chunk for this long the system audio no longer waits for it (below the mixer's backlog).
    static let micStall = 0.8
    private let now: () -> Double
    private var lastMic: Double

    init(now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }, sink: @escaping @Sendable ([Float]) -> Void) {
        self.now = now; self.sink = sink; lastMic = now()
    }

    func mic(_ buffer: AVAudioPCMBuffer) {
        let r: LiveResampler? = lock.withLock {
            lastMic = now()
            if micResampler == nil || micResampler?.format != buffer.format { micResampler = LiveResampler(inputFormat: buffer.format) }
            return micResampler
        }
        guard let r else { return }
        let mixed = mixer.pushMic(r.process(buffer))
        if !mixed.isEmpty { sink(mixed) }
    }

    func system(_ sb: CMSampleBuffer) {
        if let buf = LiveResampler.pcmBuffer(from: sb) { system(buf) }
    }

    func system(_ buf: AVAudioPCMBuffer) {
        let r: LiveResampler? = lock.withLock {
            if sysResampler == nil || sysResampler?.format != buf.format { sysResampler = LiveResampler(inputFormat: buf.format) }
            return sysResampler
        }
        guard let r else { return }
        mixer.pushSystem(r.process(buf))
        guard lock.withLock({ now() - lastMic > Self.micStall }) else { return }
        let alone = mixer.takeSystem()
        if !alone.isEmpty { sink(alone) }
    }
}
