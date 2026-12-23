import AVFoundation
import StudioCore
import Testing

/// Deterministic synthetic clips. Use the right channel only to exercise
/// downmixing. The first and last tenth of a second are silent.
private func matchClip(_ url: URL, rate: Double = 44_100, seconds: Double = 0.8,
                       tone: (Double) -> Double) throws {
    try autoreleasepool {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        var settings = format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        let writer = try AVAudioFile(forWriting: url, settings: settings)
        let count = Int(seconds * rate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(count)))
        buffer.frameLength = UInt32(count)
        let planes = try #require(buffer.floatChannelData)
        for i in 0..<count {
            let t = Double(i) / rate
            planes[0][i] = 0
            planes[1][i] = t < 0.1 || t > seconds - 0.1 ? 0 : Float(tone(t))
        }
        try writer.write(from: buffer)
    }
}

private func withMatchSamples(_ body: (URL, URL) throws -> Void) throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    try body(dir.appendingPathComponent("参考.aiff"), dir.appendingPathComponent("自己.aiff"))
}

@Test func voiceMatchDifferentRatesAndLevels() throws {
    try withMatchSamples { target, source in
        try matchClip(target, rate: 22_050) { t in
            let x = t * 2 * Double.pi * 240
            return 0.035 * (sin(x) + 1.4 * sin(2 * x) + 0.52 * sin(3 * x))
        }
        try matchClip(source, rate: 48_000) { t in 0.5 * sin(t * 2 * Double.pi * 160) }
        let match = try VoiceMatch.analyze(target: target, source: source)
        #expect(abs(match.referenceHz - 240) < 2)
        #expect(abs(match.sourceHz - 160) < 2)
        #expect(abs(match.pitch - 7.02) < 0.2)
        #expect((-6...6).contains(match.formant))
        #expect((-1...1).contains(match.tone))
        #expect((0...1).contains(match.nasal))
        #expect((0...1).contains(match.breath))
    }
}

@Test func voiceMatchBaselineAndSaturation() throws {
    try withMatchSamples { target, source in
        try matchClip(target, rate: 12_000) { t in 0.3 * sin(t * 2 * Double.pi * 440) }
        try matchClip(source, rate: 8_000) { t in 0.3 * sin(t * 2 * Double.pi * 90) }
        let solo = try VoiceMatch.analyze(target: target, source: nil)
        #expect(solo.sourceHz == 165)
        #expect(abs(solo.referenceHz - 440) < 3)
        #expect(solo.pitch == 12)
        let lowered = try VoiceMatch.analyze(target: source, source: target)
        #expect(lowered.pitch == -12)
    }
}

@Test func voiceMatchColorAtEqualPitch() throws {
    try withMatchSamples { target, source in
        try matchClip(source) { t in 0.28 * sin(t * 2 * Double.pi * 180) }
        try matchClip(target) { t in
            let x = t * 2 * Double.pi * 180
            return 0.28 * sin(x) + 0.23 * sin(6 * x) + 0.20 * sin(15 * x)
        }
        let neutral = try VoiceMatch.analyze(target: source, source: source)
        #expect(neutral.pitch == 0 && neutral.tone == 0 && neutral.formant == 0)
        #expect(neutral.nasal == 0 && neutral.breath == 0)
        let bright = try VoiceMatch.analyze(target: target, source: source)
        #expect(abs(bright.pitch) < 0.15)
        #expect(bright.tone > 0.2)
        #expect(bright.nasal > 0.1)
    }
}

@Test func voiceMatchRejectsInvalidClips() throws {
    try withMatchSamples { target, source in
        try matchClip(target) { t in 0.16 * sin(t * 2 * Double.pi * 170) }
        try matchClip(source) { _ in 0 }
        do {
            _ = try VoiceMatch.analyze(target: target, source: source)
            Issue.record("Silence should fail")
        } catch { #expect(error.localizedDescription.contains("原声音频")) }
        var state: UInt32 = 23
        try matchClip(target) { _ in
            state = state &* 1_664_525 &+ 1_013_904_223
            return Double(state) / Double(UInt32.max) - 0.5
        }
        #expect(throws: (any Error).self) {
            try VoiceMatch.analyze(target: target, source: nil)
        }
        try matchClip(target, seconds: 0.2) { _ in 0.2 }
        #expect(throws: (any Error).self) {
            try VoiceMatch.analyze(target: target, source: nil)
        }
        try FileManager.default.removeItem(at: target)
        #expect(throws: (any Error).self) {
            try VoiceMatch.analyze(target: target, source: nil)
        }
    }
}

@Test func voiceMatchCancelsBeforeOpening() async {
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        let url = URL(fileURLWithPath: "/missing-\(UUID()).wav")
        return try VoiceMatch.analyze(target: url, source: nil)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}
