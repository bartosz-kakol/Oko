import AVFoundation
import Foundation

/// Short non-verbal sounds. Never used alone: every earcon has on-screen text.
nonisolated enum Earcon: String, CaseIterable, Sendable {
    case listenStart = "listen_start"
    case listenStop = "listen_stop"
    case success
    case failure
    case cancelled
    case attention
    case sessionEnd = "session_end"
}

/// Loads `Earcons/<name>.caf` from the bundle when the developer supplied them, otherwise
/// synthesizes short, soft placeholder tones.
nonisolated final class Earcons: @unchecked Sendable {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 1, interleaved: false)!

    private var buffers: [Earcon: AVAudioPCMBuffer] = [:]

    init() {
        for earcon in Earcon.allCases {
            buffers[earcon] = Self.loadBundled(earcon) ?? Self.synthesize(earcon)
        }
    }

    func buffer(for earcon: Earcon) -> AVAudioPCMBuffer? {
        buffers[earcon]
    }

    private static func loadBundled(_ earcon: Earcon) -> AVAudioPCMBuffer? {
        let url = Bundle.main.url(forResource: earcon.rawValue, withExtension: "caf", subdirectory: "Earcons")
            ?? Bundle.main.url(forResource: earcon.rawValue, withExtension: "caf")
        guard let url, let file = try? AVAudioFile(forReading: url) else { return nil }
        guard let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: source)) != nil
        else { return nil }
        if source.format == format { return source }
        // Convert to the earcon player's format.
        guard let converter = AVAudioConverter(from: source.format, to: format),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(source.frameLength) * format.sampleRate / source.format.sampleRate) + 512)
        else { return nil }
        var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if consumed {
                status.pointee = .endOfStream
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return source
        }
        return error == nil ? output : nil
    }

    /// (frequency Hz, duration s) segments per earcon.
    private static func notes(for earcon: Earcon) -> [(Double, Double)] {
        switch earcon {
        case .listenStart: [(660, 0.09), (880, 0.12)]
        case .listenStop: [(880, 0.09), (660, 0.12)]
        case .success: [(784, 0.08), (1047, 0.16)]
        case .failure: [(330, 0.14), (247, 0.2)]
        case .cancelled: [(587, 0.1), (440, 0.16)]
        case .attention: [(988, 0.07), (0, 0.05), (988, 0.07)]
        case .sessionEnd: [(523, 0.1), (392, 0.18)]
        }
    }

    private static func synthesize(_ earcon: Earcon) -> AVAudioPCMBuffer? {
        let sampleRate = format.sampleRate
        let segments = notes(for: earcon)
        let totalFrames = segments.reduce(0) { $0 + Int($1.1 * sampleRate) }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(totalFrames)),
              let channel = buffer.floatChannelData?[0]
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(totalFrames)
        var offset = 0
        for (frequency, duration) in segments {
            let frames = Int(duration * sampleRate)
            let attack = min(frames / 4, Int(0.01 * sampleRate))
            for index in 0..<frames {
                let t = Double(index) / sampleRate
                // Soft envelope: short attack, exponential decay.
                let envelope = (index < attack ? Double(index) / Double(max(attack, 1)) : 1.0) * exp(-3.0 * Double(index) / Double(frames))
                let sample = frequency > 0 ? sin(2 * .pi * frequency * t) * 0.22 * envelope : 0
                channel[offset + index] = Float(sample)
            }
            offset += frames
        }
        return buffer
    }
}
