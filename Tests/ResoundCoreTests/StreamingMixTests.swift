import XCTest
import AVFoundation
@testable import ResoundCore

final class StreamingMixTests: XCTestCase {
    private func tone(seconds: Double) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mix-test-\(UUID().uuidString).caf")
        let fmt = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(16000 * seconds)))
        b.frameLength = b.frameCapacity
        for i in 0..<Int(b.frameLength) { b.floatChannelData![0][i] = 0.5 * sin(Float(i) * 0.2) }
        try AVAudioFile(forWriting: url, settings: fmt.settings).write(from: b)
        return url
    }

    /// Seconds before the first sound.
    private func firstSound(_ url: URL?) throws -> Double {
        let f = try AVAudioFile(forReading: try XCTUnwrap(url))
        let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)))
        try f.read(into: b)
        let i = try XCTUnwrap((0..<Int(b.frameLength)).first { abs(b.floatChannelData![0][$0]) > 0.1 })
        return Double(i) / 16000
    }

    /// The microphone may deliver only after a reconnect: its track still lands where it was spoken.
    func testLateTrackKeepsItsTime() throws {
        let long = try tone(seconds: 12), short = try tone(seconds: 1)
        defer { for u in [long, short] { try? FileManager.default.removeItem(at: u) } }
        // (offset, expected lead): real while the other track runs; beyond its end the clocks do not match.
        for (off, lead) in [(0, 0), (2, 2), (4.9, 4.9), (6, 6), (11, 11), (500, 0)] as [(Double, Double)] {
            let micLate = try StreamingMix.mixTo16k(mic: short, sys: long, micStartHost: 1000 + off, sysStartHost: 1000)
            XCTAssertEqual(try firstSound(micLate.mic), lead, accuracy: 0.05, "mic \(off) s late")
            XCTAssertEqual(try firstSound(micLate.sys), 0, accuracy: 0.05)
            let sysLate = try StreamingMix.mixTo16k(mic: long, sys: short, micStartHost: 1000, sysStartHost: 1000 + off)
            XCTAssertEqual(try firstSound(sysLate.sys), lead, accuracy: 0.05, "system \(off) s late")
            XCTAssertEqual(try firstSound(sysLate.mic), 0, accuracy: 0.05)
            for u in [micLate.mixed, micLate.mic, micLate.sys, sysLate.mixed, sysLate.mic, sysLate.sys].compactMap({ $0 }) { try? FileManager.default.removeItem(at: u) }
        }
    }
}
