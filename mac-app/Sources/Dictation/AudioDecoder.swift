import AVFoundation
import DictationCore

enum AudioDecoderError: Error, CustomStringConvertible {
    case noAudio, cantRead(String)
    var description: String {
        switch self {
        case .noAudio: return "no audio track in the file"
        case .cantRead(let why): return "couldn't read the audio: \(why)"
        }
    }
}

/// Reads a recording (m4a, qta, mp3, wav…) into 16 kHz mono 16-bit
/// samples, the format Whisper wants, mixing any layers into one.
enum AudioDecoder {
    static func samples(from url: URL) async throws -> [Int16] {
        let asset = AVURLAsset(url: url)
        if let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty {
            return try read(asset: asset, tracks: tracks)
        }
        // AVFoundation goes by the file's extension. Voice Memos' newer .qta
        // files are QuickTime movies, so try them under a name it knows.
        for ext in ["mov", "m4a"] {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("dictation-memo-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let link = dir.appendingPathComponent("memo").appendingPathExtension(ext)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
            let linked = AVURLAsset(url: link)
            if let tracks = try? await linked.loadTracks(withMediaType: .audio), !tracks.isEmpty {
                return try read(asset: linked, tracks: tracks)
            }
        }
        throw AudioDecoderError.noAudio
    }

    private static func read(asset: AVAsset, tracks: [AVAssetTrack]) throws -> [Int16] {
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw AudioDecoderError.cantRead(error.localizedDescription)
        }
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Mono
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: WAV.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVChannelLayoutKey: Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size),
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw AudioDecoderError.cantRead("unsupported format") }
        reader.add(output)
        guard reader.startReading() else {
            throw AudioDecoderError.cantRead(reader.error?.localizedDescription ?? "unknown error")
        }
        var samples: [Int16] = []
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            guard length > 0 else { continue }
            var chunk = [Int16](repeating: 0, count: length / 2)
            let status = chunk.withUnsafeMutableBytes { raw in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
            }
            if status == kCMBlockBufferNoErr { samples.append(contentsOf: chunk) }
        }
        guard reader.status == .completed else {
            throw AudioDecoderError.cantRead(reader.error?.localizedDescription ?? "stopped early")
        }
        return samples
    }
}
