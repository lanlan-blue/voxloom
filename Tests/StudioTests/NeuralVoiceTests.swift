import AVFoundation
@testable import StudioCore
import Testing

private func target(_ vector: [Float] = Array(repeating: 0.1, count: 256)) throws -> NeuralVoice {
    try NeuralVoice(vector: vector, referenceHz: 156, source: "test")
}

@Test func profileStorage() throws {
    for invalid: [Float] in [[1], Array(repeating: 0, count: 256),
                             Array(repeating: Float.nan, count: 256)] {
        #expect(throws: NeuralError.self) { try target(invalid) }
    }
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: dir) }
    let files = NeuralFiles(runtime: dir, models: dir, directory: dir)
    #expect(try files.read().isEmpty)
    let voices = ["test": try target()]
    try files.write(voices)
    #expect(try files.read() == voices)
    let url = dir.appendingPathComponent("voices.json")
    #expect(try fm.contentsOfDirectory(atPath: dir.path) == ["voices.json"])
    let permissions = try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
    #expect(permissions?.intValue == 0o600)
    #expect(throws: NeuralError.self) { try files.installEncoder(from: url) }
    #expect(!files.hasEncoder)
    try Data(#"{"test":{"vector":[1],"referenceHz":100,"source":"test"}}"#.utf8).write(to: url)
    #expect(throws: NeuralError.self) { try files.read() }
}

// The release build and CI prepare these assets with Scripts/prepare-ai.sh.
// Test the actual graphs with a dummy target, without reading a personal voice.
private let prepared = FileManager.default.fileExists(atPath: NeuralFiles.current.runtime.path)
@Test(.enabled(if: prepared)) func streamSilenceAndTiming() throws {
    for mode in NeuralMode.allCases {
        for rate: Double in [44_100, 48_000] {
            let stream = try NeuralEngine(voice: target(), rate: rate, mode: mode)
            #expect(stream.blockFrames == Int(rate * 0.04))
            #expect(abs(Double(stream.delayFrames) / rate - (mode == .conversation ? 0.1565 : 0.3165)) < 0.001)
            #expect(throws: NeuralError.self) { try stream.process([0]) }
            let block = [Float](repeating: 0, count: stream.blockFrames)
            for _ in 0..<30 {
                let out = try stream.process(block)
                #expect(out == block)
            }
        }
    }
}

@Test(.enabled(if: prepared)) func offlineConversionDrainsLastBlock() throws {
    try withAudioPair { source, destination in
        let voice = try target()
        for mode in NeuralMode.allCases {
            for cap: Double? in [0.02, nil] {
                try Offline.render(from: source, to: destination, params: Patch().parameters(),
                                   limit: cap, neural: voice, mode: mode)
                let file = try AVAudioFile(forReading: destination)
                #expect(file.length == (cap == nil ? 12345 : 882))
            }
        }
    }
}

// Replacing a speaker between blocks must not restart model pre-roll. The
// uninterrupted reference has exactly the same input and target until the cut.
@Test(.enabled(if: prepared)) func changeVoiceWithoutRestart() throws {
    for mode in NeuralMode.allCases {
        let a = try target((0..<256).map { 0.15 * sin(Float($0)) })
        let b = try target((0..<256).map { 0.15 * cos(Float($0)) })
        let reference = try NeuralEngine(voice: a, rate: 16000, mode: mode)
        let switching = try NeuralEngine(voice: a, rate: 16000, mode: mode)
        let input = (0..<640).map { i -> Float in
            let phase = Float(i) * .pi / 40
            return 0.25 * sin(phase) + 0.03 * sin(3 * phase)
        }
        var difference: Float = 0
        for tick in 0..<50 {
            if tick == 25 { try switching.retarget(b) }
            let baseline = try reference.process(input)
            let out = try switching.process(input)
            if tick >= 25 {
                #expect(out.contains { abs($0) > 1e-7 })
                difference += zip(out, baseline).reduce(0) { $0 + abs($1.0 - $1.1) }
            }
        }
        #expect(difference > 0.01)
    }
}


@Test func calibratedProfilesFollowReferenceAcrossModes() throws {
    let old = try target()
    #expect(old.style == nil)
    var neutral = Voice.bank[0].patch
    neutral.referenceHz = old.referenceHz
    #expect(old.tuning(for: .conversation) == neutral)
    for style in [NeuralVoice.Style.xiongda, .xionger] {
        var profile = old
        profile.style = style
        let restored = try JSONDecoder().decode(NeuralVoice.self, from: JSONEncoder().encode(profile))
        #expect(restored == profile)
        #expect(restored.vector == old.vector)
        let conversation = restored.tuning(for: .conversation)
        let quality = restored.tuning(for: .quality)
        #expect(conversation != quality)
        #expect(conversation.pitch == quality.pitch)
        for patch in [conversation, quality] {
            #expect(patch.referenceHz == restored.referenceHz)
            #expect(patch.adapt > 0 && patch.adapt < 1)
            if style == .xionger {
                #expect(patch.nasal > 0 && patch.nasal < 0.5 && patch.tail > 0)
            } else {
                #expect(patch.growl > 0 && patch.growl < 0.15 && patch.tail < 0)
            }
        }
    }
}
