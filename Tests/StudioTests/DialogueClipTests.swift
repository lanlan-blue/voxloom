import AVFoundation
@testable import StudioCore
import Testing

private func withDialogue(_ ext: String, _ body: (URL, URL) async throws -> Void) async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let source = root.appendingPathComponent("source." + ext)
    try autoreleasepool {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        var settings = format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        if ext == "m4a" {
            settings = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2,
                        AVSampleRateKey: 44_100.0, AVEncoderBitRateKey: 128_000]
        }
        let file = try AVAudioFile(forWriting: source, settings: settings)
        // Four seconds of synthetic test data. Only the middle two seconds
        // contain a periodic signal, in one channel, to check seek and downmix.
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100 * 4))
        pcm.frameLength = pcm.frameCapacity
        let data = try #require(pcm.floatChannelData)
        for i in 0..<Int(pcm.frameLength) {
            data[0][i] = 0
            data[1][i] = (44_100..<132_300).contains(i) ? Float(0.15 * sin(0.032 * Double(i))) : 0
        }
        try file.write(from: pcm)
    }
    try await body(source, root.appendingPathComponent("clip.wav"))
}

@Test(arguments: ["wav", "m4a"])
func dialogueExtractsSelectedRegion(_ ext: String) async throws {
    try await withDialogue(ext) { source, target in
        let duration = try await DialogueClip.duration(of: source)
        #expect(abs(duration - 4) < 0.05)
        try await DialogueClip.extract(from: source, start: 1, length: 2, to: target)
        let file = try AVAudioFile(forReading: target)
        #expect(file.length == 32_000)
        #expect(file.fileFormat.channelCount == 1)
        #expect(file.fileFormat.sampleRate == 16_000)
        let samples = try VoiceMatch.decode(target, label: "测试", rate: 16_000, seconds: 8, highpass: false)
        #expect(samples.count == 32_000)
        #expect(samples.prefix(1600).contains { abs($0) > 0.03 })
        #expect(samples.suffix(1600).contains { abs($0) > 0.03 })
        let hz = try VoiceMatch.registrationPitch(target)
        #expect(abs(hz - 224.6) < 2)
    }
}

@Test func dialogueRejectsInvalidFilesAndTimes() async throws {
    let remote = try #require(URL(string: "https://example.invalid/media.mov"))
    await #expect(throws: (any Error).self) { try await DialogueClip.duration(of: remote) }
    try await withDialogue("wav") { source, target in
        for (start, length) in [(-1.0, 2.0), (0, 1.99), (0, 8.01), (2.1, 2), (.nan, 2), (0, .infinity)] {
            await #expect(throws: (any Error).self) {
                try await DialogueClip.extract(from: source, start: start, length: length, to: target)
            }
        }
        let work = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await DialogueClip.extract(from: source, start: 1, length: 2, to: target)
        }
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(!FileManager.default.fileExists(atPath: target.path))
        let original = try Data(contentsOf: source)
        await #expect(throws: (any Error).self) {
            try await DialogueClip.extract(from: source, start: 1, length: 2, to: source)
        }
        #expect(try Data(contentsOf: source) == original)
        let names = try FileManager.default.contentsOfDirectory(atPath: source.deletingLastPathComponent().path)
        #expect(names == [source.lastPathComponent])
    }
}

@Test(arguments: ["mov", "mp4"])
func dialogueReadsMovieAudioTrack(_ ext: String) async throws {
    try await withDialogue("m4a") { original, target in
        let asset = AVURLAsset(url: original)
        let export = try #require(AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough))
        let movie = original.deletingPathExtension().appendingPathExtension(ext)
        export.outputURL = movie
        export.outputFileType = ext == "mov" ? .mov : .mp4
        await export.export()
        try #require(export.status == .completed)
        let duration = try await DialogueClip.duration(of: movie)
        #expect(abs(duration - 4) < 0.05)
        try await DialogueClip.extract(from: movie, start: 0.375, length: 3.375, to: target)
        let file = try AVAudioFile(forReading: target)
        #expect(file.length == 54_000)
        let hz = try VoiceMatch.registrationPitch(target)
        #expect(abs(hz - 224.6) < 2)
    }
}
