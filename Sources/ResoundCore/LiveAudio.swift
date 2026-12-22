import Foundation
import AVFoundation
import CoreMedia

/// Real-time 16 kHz mono audio for the live transcript, taken from the capture callbacks next to the
/// file writing (which stays as it is). Both tracks are resampled to 16 kHz mono and mixed, driven by
/// the microphone: every mic chunk takes the same number of buffered system samples (zeros when there
/// are none). System backlog beyond ~1 s is dropped so the two never drift apart.

/// Streaming resampler: any PCM format → 16 kHz mono Float32. Channels are averaged by hand (like
/// `StreamResampler16k`: AVAudioConverter outputs silence for discrete multichannel layouts), the
/// converter only changes the rate and keeps its state across chunks.
public final class LiveResampler {
    public static let rate: Double = 16000
    private let inFormat: AVAudioFormat
    private let monoFormat: AVAudioFormat
    private let outFormat: AVAudioFormat
    private let converter: AVAudioConverter?

    public init?(inputFormat: AVAudioFormat) {
        guard inputFormat.sampleRate > 0,
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inputFormat.sampleRate, channels: 1, interleaved: false),
              let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.rate, channels: 1, interleaved: false)
        else { return nil }
        inFormat = inputFormat; monoFormat = mono; outFormat = out
        if inputFormat.sampleRate == Self.rate { converter = nil }
        else {
            guard let c = AVAudioConverter(from: mono, to: out) else { return nil }
            converter = c
        }
    }

    /// The format this resampler was made for (a format change needs a new one).
    public var format: AVAudioFormat { inFormat }

    /// Resamples one chunk; returns the 16 kHz mono samples it produced (may be a few fewer or more
    /// than the exact ratio: the converter keeps some frames for the next chunk).
    public func process(_ buffer: AVAudioPCMBuffer) -> [Float] {
        let frames = Int(buffer.frameLength)
        guard frames > 0, let mono = Self.downmix(buffer, into: monoFormat) else { return [] }
        guard let converter else {
            return Array(UnsafeBufferPointer(start: mono.floatChannelData![0], count: frames))
        }
        let cap = AVAudioFrameCount(Double(frames) * Self.rate / inFormat.sampleRate + 64)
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

    /// Copies a ScreenCaptureKit audio sample buffer into an AVAudioPCMBuffer (its own format).
    public static func pcmBuffer(from sb: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let desc = CMSampleBufferGetFormatDescription(sb),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc) else { return nil }
        var streamDesc = asbd.pointee
        guard let fmt = AVAudioFormat(streamDescription: &streamDesc) else { return nil }
        let frames = CMSampleBufferGetNumSamples(sb)
        guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        buf.frameLength = AVAudioFrameCount(frames)
        let st = CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(frames), into: buf.mutableAudioBufferList)
        return st == noErr ? buf : nil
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

    public var systemBacklog: Int { lock.lock(); defer { lock.unlock() }; return system.count }
}

/// What `MeetingRecorder` calls from its capture callbacks: resamples both tracks, mixes them and
/// hands 16 kHz mono chunks to `sink`. Keep `sink` cheap (it runs on the mic tap thread).
final class LiveTap: @unchecked Sendable {
    private let sink: @Sendable ([Float]) -> Void
    private let mixer = LiveMixer()
    private let lock = NSLock()
    private var micResampler: LiveResampler?
    private var sysResampler: LiveResampler?

    init(sink: @escaping @Sendable ([Float]) -> Void) { self.sink = sink }

    func mic(_ buffer: AVAudioPCMBuffer) {
        let r: LiveResampler? = lock.withLock {
            if micResampler == nil || micResampler?.format != buffer.format { micResampler = LiveResampler(inputFormat: buffer.format) }
            return micResampler
        }
        guard let r else { return }
        let mixed = mixer.pushMic(r.process(buffer))
        if !mixed.isEmpty { sink(mixed) }
    }

    func system(_ sb: CMSampleBuffer) {
        guard let buf = LiveResampler.pcmBuffer(from: sb) else { return }
        let r: LiveResampler? = lock.withLock {
            if sysResampler == nil || sysResampler?.format != buf.format { sysResampler = LiveResampler(inputFormat: buf.format) }
            return sysResampler
        }
        guard let r else { return }
        mixer.pushSystem(r.process(buf))
    }
}
