import AVFoundation
import Darwin
import Foundation
import VoxDSP

/// Streaming conversion using the same processor as the microphone path.
public enum Offline {
    private enum Failure: LocalizedError {
        case sameFile, invalidLimit, unsupported, empty, tooLong
        var errorDescription: String? {
            switch self {
            case .sameFile: return "请选择另一个文件名，避免覆盖原始音频。"
            case .invalidLimit: return "试听时长必须大于零。"
            case .unsupported: return "无法读取此音频格式或采样率。"
            case .empty: return "音频文件没有可转换的内容。"
            case .tooLong: return "转换结果超过 WAV 的 4 GB 限制，请分段导出。"
            }
        }
    }

    /// The optional limit applies to input audio, in seconds. Effects can
    /// ring out after that point. Run this synchronous method off the UI thread.
    public static func render(from source: URL, to destination: URL,
                              params: VLParams, limit: Double? = nil, neural: NeuralVoice? = nil,
                              mode: NeuralMode = .quality) throws {
        try Task.checkCancellation()
        guard source.isFileURL && destination.isFileURL else { throw Failure.unsupported }
        guard !sameFile(source, destination) else { throw Failure.sameFile }
        if let limit, !limit.isFinite || limit <= 0 { throw Failure.invalidLimit }

        // A sibling file permits a single atomic rename on the same volume.
        // Scope the writer so its WAV header is finalized before publication.
        let temp = destination.deletingLastPathComponent()
            .appendingPathComponent(".voxloom-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: temp) }
        try autoreleasepool {
            try convert(source: source, temp: temp, params: params, limit: limit, neural: neural, mode: mode)
        }
        try Task.checkCancellation()
        guard !sameFile(source, destination) else { throw Failure.sameFile }
        if rename(temp.path, destination.path) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    // stat follows symlinks and also catches hard links and case aliases.
    private static func sameFile(_ a: URL, _ b: URL) -> Bool {
        var first = stat(), second = stat()
        return stat(a.path, &first) == 0 && stat(b.path, &second) == 0 &&
            first.st_dev == second.st_dev && first.st_ino == second.st_ino
    }

    private static func convert(source: URL, temp: URL, params: VLParams, limit: Double?,
                                neural: NeuralVoice?, mode: NeuralMode) throws {
        let reader = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32,
                                     interleaved: false)
        let format = reader.processingFormat
        let rate = format.sampleRate
        let channels = Int(format.channelCount)
        let engine = try neural.map { try NeuralEngine(voice: $0, rate: rate, mode: mode) }
        let chunk = AVAudioFrameCount(engine?.blockFrames ?? 4096)
        guard channels > 0, let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk),
              let processor = vl_create(rate) else { throw Failure.unsupported }
        defer { vl_destroy(processor) }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ]
        let writer = try AVAudioFile(forWriting: temp, settings: settings,
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let output = AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: chunk),
              let mono = output.floatChannelData?[0] else { throw Failure.unsupported }
        let maxFrames = Int64(UInt32.max) / 2 - 4096
        let requested = limit.map { Int64(min(Double(maxFrames + 1), $0 * rate)) } ?? Int64.max
        let cap = min(reader.length, requested)
        guard cap <= maxFrames else { throw Failure.tooLong }
        var written: Int64 = 0
        func write(_ count: AVAudioFrameCount) throws {
            written += Int64(count)
            guard written <= maxFrames else { throw Failure.tooLong }
            output.frameLength = count
            try writer.write(from: output)
        }

        // Process exactly the same 40 ms blocks as live capture. Discard
        // startup padding and drain the retained context at EOF.
        var skip = engine?.delayFrames ?? 0
        var consumed: Int64 = 0
        var ended = false
        while written < cap {
            try Task.checkCancellation()
            var n = 0
            if !ended && consumed < cap {
                let request = AVAudioFrameCount(min(Int64(chunk), cap - consumed))
                try reader.read(into: input, frameCount: request)
                n = Int(input.frameLength)
                guard let planes = input.floatChannelData else { throw Failure.unsupported }
                if channels == 1 {
                    mono.update(from: planes[0], count: n)
                } else {
                    for i in 0..<n {
                        var sample: Float = 0
                        for c in 0..<channels { sample += planes[c][i] }
                        mono[i] = sample / Float(channels)
                    }
                }
                consumed += Int64(n)
                ended = n == 0
            }
            if n == 0 && written >= consumed { break }
            if let engine {
                for i in n..<Int(chunk) { mono[i] = 0 }
                let converted = try engine.process(Array(UnsafeBufferPointer(start: mono, count: Int(chunk))))
                let start = min(skip, converted.count)
                skip -= start
                n = min(converted.count - start, Int(consumed - written))
                if n == 0 { continue }
                converted.withUnsafeBufferPointer { mono.update(from: $0.baseAddress! + start, count: n) }
            }
            vl_process(processor, mono, mono, Int32(n), params)
            try write(AVAudioFrameCount(n))
        }
        guard written > 0 else { throw Failure.empty }
        guard params.mix > 0 && params.gain > 0 else { return }

        // Flush delayed pitch grains and stop once a complete echo period
        // stays below -80 dBFS. A hard bound also limits pathological tails.
        let character = params.formant != 0 || params.nasal > 0 || params.breath > 0 ||
            params.growl > 0 || params.wobble > 0 || params.tail != 0 || params.adapt > 0
        var seconds = params.pitch != 0 || params.robot > 0 || character ? 0.1 : 0
        if params.echo > 0 { seconds += 6 }
        if params.reverb > 0 { seconds += 3 }
        var remaining = Int(rate * seconds)
        var quietFrames = 0
        let silence = Int(rate * (params.echo > 0 ? 0.31 : 0.1))
        while remaining > 0 && quietFrames < silence {
            try Task.checkCancellation()
            let n = min(remaining, Int(chunk))
            vl_process(processor, nil, mono, Int32(n), params)
            for i in 0..<n {
                quietFrames = abs(mono[i]) < 0.0001 ? quietFrames + 1 : 0
            }
            try write(AVAudioFrameCount(n))
            remaining -= n
        }
    }
}
