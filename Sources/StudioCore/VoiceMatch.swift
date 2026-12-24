import Accelerate
import AVFoundation

/// Starting settings, relative to an optional recording of the person using the
/// effect. Only the two median pitches are direct measurements in physical units.
public struct MatchReport: Sendable {
    public let pitch: Float
    public let tone: Float
    public let formant: Float
    public let nasal: Float
    public let breath: Float
    public let referenceHz: Float
    public let sourceHz: Float
}

/// Compare short solo speech recordings, without storing clips or training a
/// voice model. Run off the main thread. Both inputs are limited to 15 seconds.
public enum VoiceMatch {
    private struct Profile {
        var pitch: Float = 165
        var brightness: Float = -18
        var center: Float = 1650
        var nasal: Float = -8
        var air: Float = 0.055
    }

    public static func analyze(target: URL, source: URL?) throws -> MatchReport {
        let reference = try profile(of: target, label: "参考音频")
        let own = try source.map { try profile(of: $0, label: "原声音频") } ?? Profile()
        try Task.checkCancellation()

        let pitch = clamp(12 * log2(reference.pitch / own.pitch), -12, 12)
        // Pitch resampling already moves the spectral envelope. Compensate
        // part of that movement, rather than shifting resonances twice.
        let color = 12 * log2(reference.center / own.center)
        let weight: Float = source == nil ? 0.30 : 0.55
        return MatchReport(
            pitch: pitch,
            tone: clamp((reference.brightness - own.brightness) * weight / 17, -0.60, 0.60),
            formant: clamp(weight * color - 0.42 * pitch, -5, 5),
            nasal: clamp((reference.nasal - own.nasal) * weight / 12, 0, 0.45),
            breath: clamp((reference.air - own.air) * weight * 3, 0, 0.40),
            referenceHz: reference.pitch, sourceHz: own.pitch
        )
    }

    private static func clamp(_ x: Float, _ minValue: Float, _ maxValue: Float) -> Float {
        min(max(x, minValue), maxValue)
    }

    private struct MatchFailure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    private static let sampleRate = 12_000
    private static let window = 512
    private static let hop = 192

    // The converter invokes the input block synchronously. Each Source belongs
    // to a single conversion, so no buffer escapes or is consumed concurrently.
    private final class Source: @unchecked Sendable {
        let file: AVAudioFile
        let buffer: AVAudioPCMBuffer
        var failed = false

        init?(url: URL) {
            guard url.isFileURL,
                  let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32,
                                              interleaved: false),
                  (8000...192000).contains(file.processingFormat.sampleRate),
                  (1...32).contains(file.processingFormat.channelCount),
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192)
            else { return nil }
            self.file = file
            self.buffer = buffer
        }

        func read(_ count: AVAudioPacketCount, _ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
            // AVAudioFile may throw instead of returning zero frames at EOF.
            let remaining = file.length - file.framePosition
            guard remaining > 0 else {
                status.pointee = .endOfStream
                return nil
            }
            do {
                let request = min(count, buffer.frameCapacity, UInt32(clamping: remaining))
                try file.read(into: buffer, frameCount: request)
                if buffer.frameLength > 0 {
                    status.pointee = .haveData
                    return buffer
                }
            } catch { failed = true }
            status.pointee = .endOfStream
            return nil
        }
    }

    static func decode(_ url: URL, label: String, rate: Int = sampleRate, seconds: Int = 15,
                       highpass: Bool = true) throws -> [Float] {
        let failure = MatchFailure(message: "无法读取\(label)，请使用本机可播放的 WAV、M4A、MP3 或 AIFF 文件。")
        guard let source = Source(url: url),
              let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1),
              let converter = AVAudioConverter(from: source.file.processingFormat, to: format),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate)),
              let data = output.floatChannelData?[0] else { throw failure }
        converter.downmix = true
        var samples: [Float] = []
        // A one-pole high-pass removes DC and reduces rumble before pitch estimation.
        var previous: Float = 0, filtered: Float = 0
        for _ in 0..<seconds {
            try Task.checkCancellation()
            let status = converter.convert(to: output, error: nil) { count, state in
                source.read(count, state)
            }
            if status == .error || source.failed { throw failure }
            if status == .endOfStream || output.frameLength == 0 { break }
            for i in 0..<Int(output.frameLength) {
                guard data[i].isFinite else { throw failure }
                let x = clamp(data[i], -4, 4)
                filtered = x - previous + 0.978 * filtered
                previous = x
                samples.append(highpass ? filtered : x)
            }
        }
        return samples
    }

    static func registrationPitch(_ url: URL) throws -> Float {
        try profile(of: url, label: "参考音频", seconds: 8).pitch
    }

    private static func profile(of url: URL, label: String, seconds: Int = 15) throws -> Profile {
        try Task.checkCancellation()
        let samples = try decode(url, label: label, seconds: seconds)
        let noSpeech = MatchFailure(message: "\(label)中没有足够清晰的有声片段。请截取 3–10 秒单人说话，避开配乐、长静音和环境噪声。")
        guard samples.count >= sampleRate / 4 else { throw noSpeech }
        let frames = stride(from: 0, through: samples.count - window, by: hop)
        guard let setup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(window), .FORWARD)
        else { throw MatchFailure(message: "无法启动频谱分析，请稍后再试。") }
        defer { vDSP_DFT_DestroySetup(setup) }
        var hann = [Float](repeating: 0, count: window)
        vDSP_hann_window(&hann, vDSP_Length(window), Int32(vDSP_HANN_NORM))

        var voiced: [Profile] = []
        try samples.withUnsafeBufferPointer { samples in
            guard let start = samples.baseAddress else { throw noSpeech }
            let levels = frames.map { offset -> Float in
                var rms: Float = 0
                vDSP_rmsqv(start + offset, 1, &rms, vDSP_Length(window))
                return rms
            }
            let threshold = max(0.0003, levels.sorted()[levels.count * 9 / 10] * 0.09)
            for (offset, level) in zip(frames, levels) where level >= threshold {
                try Task.checkCancellation()
                let slice = start + offset
                guard let (pitch, irregularity) = periodicity(slice) else { continue }
                var descriptor = spectrum(slice, setup: setup, hann: hann)
                descriptor.pitch = pitch
                descriptor.air = irregularity
                voiced.append(descriptor)
            }
        }
        guard voiced.count >= 10 else { throw noSpeech }
        // Medians limit the influence of octave slips and individual vowels.
        func median(_ key: KeyPath<Profile, Float>) -> Float {
            voiced.map { $0[keyPath: key] }.sorted()[voiced.count / 2]
        }
        return Profile(pitch: median(\.pitch), brightness: median(\.brightness),
                       center: median(\.center), nasal: median(\.nasal), air: median(\.air))
    }

    // YIN cumulative mean normalized difference on a fixed-size overlap.
    // Use the first confident minimum and a sub-sample parabolic refinement.
    private static func periodicity(_ samples: UnsafePointer<Float>) -> (Float, Float)? {
        let last = 190
        var d = [Float](repeating: 1, count: last + 1)
        var sum: Float = 0
        for lag in 1...last {
            var error: Float = 0
            vDSP_distancesq(samples, 1, samples + lag, 1, &error, vDSP_Length(window - last))
            sum += error
            if sum > 1e-12 { d[lag] = error * Float(lag) / sum }
            let k = lag - 1
            if k >= 18 && d[k] < 0.22 && d[k] < d[k - 1] && d[k] <= d[k + 1] {
                let curvature = d[k - 1] + d[k + 1] - 2 * d[k]
                let fraction = (d[k - 1] - d[k + 1]) / max(1e-9, 2 * curvature)
                return (Float(sampleRate) / (Float(k) + fraction), d[k])
            }
        }
        return nil
    }

    // Broad spectral measurements are deliberately conservative. Vowels,
    // microphones and rooms all change the same bands as vocal timbre.
    private static func spectrum(_ x: UnsafePointer<Float>, setup: vDSP_DFT_Setup,
                                 hann: [Float]) -> Profile {
        let zero = [Float](repeating: 0, count: window)
        var tapered = zero, real = zero, imag = zero
        vDSP_vmul(x, 1, hann, 1, &tapered, 1, vDSP_Length(window))
        vDSP_DFT_Execute(setup, tapered, zero, &real, &imag)
        var low: Float = 0, high: Float = 0, middle: Float = 0, sides: Float = 0
        var weighted: Float = 0, total: Float = 0
        for i in 5...160 {
            let hz = Float(i * sampleRate) / Float(window)
            let power = real[i] * real[i] + imag[i] * imag[i]
            if hz < 900 { low += power }
            if hz >= 1400 { high += power }
            if hz >= 800 && hz < 1200 { middle += power }
            else if hz >= 400 && hz < 1600 { sides += power }
            // A compressed magnitude centroid emphasizes higher resonances
            // without making the strongest individual harmonic dominant.
            if hz >= 400 && hz <= 3400 {
                let weight = sqrt(sqrt(power))
                weighted += weight * hz
                total += weight
            }
        }
        let floor = max((low + high + middle) * 0.0001, 1e-12)
        return Profile(brightness: 10 * log10((high + floor) / (low + floor)),
                       center: total > 0 ? weighted / total : 1650,
                       nasal: 10 * log10((middle + floor) / (sides * 0.5 + floor)))
    }
}
