import XCTest
import AVFoundation
@testable import ResoundCore

/// Resampling and mixing for the live transcript (synthetic buffers, no audio devices).
final class LiveAudioTests: XCTestCase {
    private func zeroCrossingHz(_ x: [Float], rate: Double) -> Double {
        var n = 0
        for i in 1..<x.count where (x[i - 1] < 0) != (x[i] < 0) { n += 1 }
        return Double(n) / 2 / (Double(x.count) / rate)
    }

    func testResamples48kStereoFloatTo16kMono() throws {
        let fmt = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: false))
        let r = try XCTUnwrap(LiveResampler(inputFormat: fmt))
        var out: [Float] = []
        var t = 0
        for _ in 0..<20 {   // 20 × 4800 frames = 2 s
            let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 4800))
            b.frameLength = 4800
            for i in 0..<4800 {
                let v = Float(0.5 * sin(2 * Double.pi * 440 * Double(t + i) / 48000))
                b.floatChannelData![0][i] = v
                b.floatChannelData![1][i] = v
            }
            t += 4800
            out += r.process(b)
        }
        // The converter holds back a few hundred frames at most (latency, not loss).
        XCTAssertEqual(Double(out.count), 32000, accuracy: 400)
        XCTAssertEqual(zeroCrossingHz(Array(out.dropFirst(1000)), rate: 16000), 440, accuracy: 10)
        XCTAssertEqual(Double(out.dropFirst(1000).map(abs).max() ?? 0), 0.5, accuracy: 0.05)

        // No drift over many chunks: 200 × 0.1 s in → 20 s out (within the held-back frames).
        for _ in 0..<180 {
            let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 4800))
            b.frameLength = 4800
            out += r.process(b)
        }
        XCTAssertEqual(Double(out.count), 320_000, accuracy: 400)
    }

    func testDownmixesInterleavedInt16() throws {
        let fmt = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 2, interleaved: true))
        let r = try XCTUnwrap(LiveResampler(inputFormat: fmt))
        let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 4))
        b.frameLength = 4
        let p = b.int16ChannelData![0]
        for i in 0..<4 { p[2 * i] = 16384; p[2 * i + 1] = 0 }   // left 0.5, right 0
        XCTAssertEqual(r.process(b), [0.25, 0.25, 0.25, 0.25])
    }

    func testMixerIsDrivenByMicAndCapsSystemBacklog() {
        let m = LiveMixer(maxSystemBacklog: 10)
        m.pushSystem([Float](repeating: 0.1, count: 25))
        XCTAssertEqual(m.systemBacklog, 10, "older system audio is dropped")
        let a = m.pushMic([Float](repeating: 0.2, count: 4))
        XCTAssertEqual(a.count, 4)
        a.forEach { XCTAssertEqual($0, 0.3, accuracy: 1e-6) }
        XCTAssertEqual(m.systemBacklog, 6)
        // Mic chunk longer than the system backlog: the rest is mic only.
        let b = m.pushMic([Float](repeating: 0.2, count: 8))
        XCTAssertEqual(b.count, 8)
        XCTAssertEqual(b[5], 0.3, accuracy: 1e-6)
        XCTAssertEqual(b[6], 0.2, accuracy: 1e-6)
        XCTAssertEqual(m.systemBacklog, 0)
        // No system audio at all → mic as is; the sum is clipped.
        XCTAssertEqual(m.pushMic([0.5]), [0.5])
        m.pushSystem([0.9])
        XCTAssertEqual(m.pushMic([0.9]), [1])
    }

    private func sine(_ hz: Double, rate: Double, channels: AVAudioChannelCount = 1, seconds: Double) throws -> AVAudioPCMBuffer {
        let fmt = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false))
        let n = Int(rate * seconds)
        let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)))
        b.frameLength = AVAudioFrameCount(n)
        for c in 0..<Int(channels) { for i in 0..<n { b.floatChannelData![c][i] = Float(0.5 * sin(2 * Double.pi * hz * Double(i) / rate)) } }
        return b
    }

    /// Headphones put on mid-recording: the mic stops, the other side's words still reach the live transcript.
    func testSystemAudioGoesOutAloneWhileMicIsSilent() throws {
        var t = 100.0
        var out: [Float] = []
        let tap = LiveTap(now: { t }, sink: { out += $0 })
        tap.mic(try sine(440, rate: 16000, seconds: 0.1))
        XCTAssertEqual(out.count, 1600)
        for _ in 0..<30 { t += 0.1; tap.system(try sine(300, rate: 16000, seconds: 0.1)) }   // 3 s without the mic
        XCTAssertEqual(out.count, 1600 + 48000, "nothing of the system audio is lost")
        // The mic is back (another format): it drives the mix again.
        t += 0.1
        tap.mic(try sine(440, rate: 48000, seconds: 0.1))
        let n = out.count
        t += 0.1
        tap.system(try sine(300, rate: 16000, seconds: 0.1))
        XCTAssertEqual(out.count, n, "waits for the mic")
    }

    /// Device change: other formats are converted to the file's, the time without a mic is silence.
    func testMicTrackKeepsTimeAcrossDeviceChange() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mic-track-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = try sine(440, rate: 48000, channels: 2, seconds: 0.1)
        let track = try MicTrack(url: url, format: first.format)
        for i in 0..<10 { track.append(first, host: 50 + Double(i) * 0.1) }           // 0–1 s
        let second = try sine(440, rate: 16000, seconds: 0.1)
        for i in 0..<10 { track.append(second, host: 54 + Double(i) * 0.1) }          // 4–5 s
        for i in 0..<10 { track.append(first, host: 56 + Double(i) * 0.1) }           // 6–7 s
        for i in 0..<10 { track.append(first, host: 57 + Double(i) * 0.1 + (i % 2 == 0 ? 0.02 : 0)) }   // 7–8 s, jitter: no silence
        track.close()
        track.append(first, host: 60)
        XCTAssertEqual(track.startHost, 50)

        let f = try AVAudioFile(forReading: url)
        XCTAssertEqual(Double(f.length) / 48000, 8, accuracy: 0.02)
        let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)))
        try f.read(into: b)
        func peak(_ a: Double, _ z: Double) -> Float { (Int(a * 48000)..<Int(z * 48000)).map { abs(b.floatChannelData![1][$0]) }.max() ?? 0 }
        XCTAssertEqual(peak(0.1, 0.9), 0.5, accuracy: 0.05)
        XCTAssertEqual(peak(1.05, 3.95), 0)
        XCTAssertEqual(peak(4.1, 4.9), 0.5, accuracy: 0.05)
        XCTAssertEqual(peak(5.05, 5.95), 0)
        XCTAssertEqual(peak(6.1, 6.9), 0.5, accuracy: 0.05)
        let back = (Int(4.1 * 48000)..<Int(4.9 * 48000)).map { b.floatChannelData![0][$0] }
        XCTAssertEqual(zeroCrossingHz(back, rate: 48000), 440, accuracy: 10)
    }

    /// A capture sample buffer as a device delivers it: interleaved, without a channel layout.
    private func captureSample(channels: UInt32, bits: UInt32, data: Data, frames: Int) throws -> CMSampleBuffer {
        let frameBytes = channels * bits / 8
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: (bits == 32 ? kAudioFormatFlagIsFloat : kAudioFormatFlagIsSignedInteger) | kAudioFormatFlagIsPacked,
            mBytesPerPacket: frameBytes, mFramesPerPacket: 1, mBytesPerFrame: frameBytes,
            mChannelsPerFrame: channels, mBitsPerChannel: bits, mReserved: 0)
        var fd: CMAudioFormatDescription?
        XCTAssertEqual(CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                                      magicCookie: nil, extensions: nil, formatDescriptionOut: &fd), noErr)
        var bb: CMBlockBuffer?
        XCTAssertEqual(CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil,
                                                          customBlockSource: nil, offsetToData: 0, dataLength: data.count,
                                                          flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &bb), noErr)
        let block = try XCTUnwrap(bb)
        data.withUnsafeBytes { p in
            XCTAssertEqual(CMBlockBufferReplaceDataBytes(with: p.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count), noErr)
        }
        var sb: CMSampleBuffer?
        XCTAssertEqual(CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: try XCTUnwrap(fd),
                                                                            sampleCount: frames, presentationTimeStamp: .zero,
                                                                            packetDescriptions: nil, sampleBufferOut: &sb), noErr)
        return try XCTUnwrap(sb)
    }

    /// Audio interfaces and microphone arrays: more than 2 channels must reach the mic track, not be dropped.
    func testMultichannelMicrophoneIsRecorded() throws {
        for ch in [1, 2, 3, 4, 8] as [Int] {
            let n = 4800
            // Every channel carries its own level, so the average shows that all of them were read.
            let samples = (0..<n * ch).map { Float($0 % ch + 1) / 10 }
            let sb = try captureSample(channels: UInt32(ch), bits: 32, data: samples.withUnsafeBytes { Data($0) }, frames: n)
            let buf = try XCTUnwrap(LiveResampler.pcmBuffer(from: sb), "\(ch) channels")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("mic-multi-\(UUID().uuidString).caf")
            defer { try? FileManager.default.removeItem(at: url) }
            let track = try MicTrack(url: url, format: try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)))
            track.append(buf, host: 1)
            track.close()
            let f = try AVAudioFile(forReading: url)
            XCTAssertEqual(f.length, AVAudioFramePosition(n), "\(ch) channels")
            let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(n)))
            try f.read(into: b)
            XCTAssertEqual(b.floatChannelData![0][n / 2], Float(ch + 1) / 20, accuracy: 0.001, "\(ch) channels")
        }
    }

    /// 24-bit devices: `downmix` has no case for it, the buffer comes as Float32.
    func test24BitMicrophoneIsRead() throws {
        for ch in [1, 2, 4] as [Int] {
            let n = 480
            let half = Data([0x00, 0x00, 0x40])   // 0.5, little endian
            let data = (0..<n * ch).reduce(into: Data()) { d, _ in d.append(half) }
            let buf = try XCTUnwrap(LiveResampler.pcmBuffer(from: captureSample(channels: UInt32(ch), bits: 24, data: data, frames: n)), "\(ch) channels")
            let r = try XCTUnwrap(LiveResampler(inputFormat: buf.format, outputRate: 48000))
            let out = r.process(buf)
            XCTAssertEqual(out.count, n)
            XCTAssertEqual(out[n / 2], 0.5, accuracy: 0.001, "\(ch) channels")
        }
    }
}
