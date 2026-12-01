import AVFoundation
import DictationCore

enum RecorderError: Error, CustomStringConvertible {
    case noInput, noConverter
    var description: String {
        switch self {
        case .noInput: return "no microphone input"
        case .noConverter: return "can't convert the microphone's audio to 16 kHz"
        }
    }
}

/// Records the default microphone into memory as 16 kHz mono 16-bit
/// samples, the format Whisper wants. A fresh engine per recording picks up
/// whichever microphone is the default at that moment.
final class Recorder {
    /// Called on the main thread several times a second with a 0...1 level.
    var onLevel: ((Float) -> Void)?

    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(WAV.sampleRate),
                                          channels: 1, interleaved: true)!
    private var samples: [Int16] = []
    private let lock = NSLock()

    func start() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        // The microphone opens at its own rate (often 48 kHz); the converter
        // resamples to 16 kHz and keeps the first channel.
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else { throw RecorderError.noInput }
        guard let converter = AVAudioConverter(from: inFormat, to: outFormat) else { throw RecorderError.noConverter }
        self.converter = converter
        lock.lock(); samples.removeAll(keepingCapacity: true); lock.unlock()
        input.installTap(onBus: 0, bufferSize: 2048, format: inFormat) { [weak self] buffer, _ in
            self?.process(buffer)
        }
        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    /// Stops recording and returns everything recorded.
    func stop() -> [Int16] {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        lock.lock(); defer { lock.unlock() }
        let out = samples
        samples = []
        return out
    }

    // Runs on the audio thread.
    private func process(_ buffer: AVAudioPCMBuffer) {
        if let ch = buffer.floatChannelData?[0], buffer.frameLength > 0 {
            var sum: Float = 0
            let n = Int(buffer.frameLength)
            for i in 0..<n { sum += ch[i] * ch[i] }
            let level = meterLevel(rms: (sum / Float(n)).squareRoot())
            DispatchQueue.main.async { [weak self] in self?.onLevel?(level) }
        }
        guard let converter else { return }
        let ratio = outFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
        var fed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if fed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, let data = out.int16ChannelData?[0], out.frameLength > 0 else { return }
        let chunk = UnsafeBufferPointer(start: data, count: Int(out.frameLength))
        lock.lock()
        samples.append(contentsOf: chunk)
        lock.unlock()
    }
}
