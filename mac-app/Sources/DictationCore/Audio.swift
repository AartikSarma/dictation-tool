import Foundation

/// 16 kHz mono 16-bit PCM, the format Whisper wants.
public enum WAV {
    public static let sampleRate = 16_000

    /// A complete WAV file holding the samples.
    public static func encode(samples: [Int16], sampleRate: Int = sampleRate) -> Data {
        let dataBytes = samples.count * 2
        var d = Data(capacity: 44 + dataBytes)
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + dataBytes))
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16)
        u16(1)                          // PCM
        u16(1)                          // mono
        u32(UInt32(sampleRate))
        u32(UInt32(sampleRate * 2))     // bytes per second
        u16(2)                          // bytes per frame
        u16(16)                         // bits per sample
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(dataBytes))
        // Apple silicon is little-endian, like WAV, so the bytes go in as is.
        samples.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }

    /// Seconds of audio in the samples.
    public static func duration(of samples: [Int16]) -> Double {
        Double(samples.count) / Double(sampleRate)
    }
}

/// Maps a buffer's RMS amplitude (0...1) to a meter level (0...1) on a
/// 50 dB scale, so quiet speech still moves the bars.
public func meterLevel(rms: Float) -> Float {
    guard rms > 0 else { return 0 }
    let db = 20 * log10(rms)
    return min(max((db + 50) / 50, 0), 1)
}
