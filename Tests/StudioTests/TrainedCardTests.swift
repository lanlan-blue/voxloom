import AVFoundation
@testable import StudioCore
import Testing

struct TrainedCardTests {
    private static func memory(_ seed: Int, invalid: Float? = nil) -> String {
        var words = [UInt32]()
        for i in 0..<16_384 {
            let value = Float(i * i * seed % 65_521) / 32_768 - 1
            words.append(value.bitPattern.littleEndian)
        }
        if let invalid { words[8192] = invalid.bitPattern.littleEndian }
        return words.withUnsafeBytes { Data($0).base64EncodedString() }
    }

    private static let call = memory(3)
    private static let quality = memory(7)

    private func withCard(_ body: (URL, NeuralFiles) throws -> Void) throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        try body(dir.appendingPathComponent("test.voxvoice"),
                 NeuralFiles(runtime: dir, models: dir, directory: dir))
    }

    private func card(_ fields: [String: Any] = [:], stats: [String: Any] = [:]) throws -> Data {
        var training: [String: Any] = ["train": 8, "validation": 2, "test": 2, "seconds": 34.5,
                                       "steps": 1, "baseline": 0.2, "loss": 0.18,
                                       "qualitySteps": 2, "qualityBaseline": 0.17, "qualityLoss": 0.16]
        training.merge(stats) { _, new in new }
        var card: [String: Any] = ["format": "voxloom.meanvc2.v1", "role": "xiongda",
                                   "referenceHz": 162.5, "vector": Array(repeating: 0.1, count: 256),
                                   "training": training, "memory40": Self.call, "memory120": Self.quality]
        card.merge(fields) { _, new in new }
        return try JSONSerialization.data(withJSONObject: card)
    }

    @Test func previewAndSaveAlongsideLegacyProfile() throws {
        try withCard { url, files in
            let old: [String: Any] = ["vector": Array(repeating: 0.12, count: 256), "referenceHz": 230,
                                      "source": "本机对白选段", "style": "xionger"]
            try JSONSerialization.data(withJSONObject: ["xionger": old])
                .write(to: files.directory.appendingPathComponent("voices.json"))
            var profiles = try files.read()
            #expect(profiles["xionger"]?.style == .xionger)
            #expect(profiles["xionger"]?.training == nil)
            #expect(profiles["xionger"]?.badge == "AI")

            // Card-supplied style and source must not silently enable post-processing.
            try card(["source": "熊二 · 公开合成试听", "style": "xiongda"]).write(to: url)
            let profile = try NeuralVoice.trainedCard(at: url, for: "xiongda")
            #expect(try files.read() == profiles)
            #expect(!files.hasEncoder)
            #expect(profile.badge == "AI·微调")
            #expect(profile.source == "本机微调 · 12 段对白")
            #expect(profile.referenceHz == 162.5)
            #expect(profile.style == nil)
            #expect(profile.training?.seconds == 34.5)
            #expect(profile.training?.loss == 0.18)
            #expect(profile.training?.qualityLoss == 0.16)
            #expect(profile.memory(for: .conversation)?[1] == Float(3) / 32_768 - 1)
            #expect(profile.memory(for: .quality)?[1] == Float(7) / 32_768 - 1)
            for mode in NeuralMode.allCases {
                #expect(profile.tuning(for: mode) == Patch())
            }
            try FileManager.default.removeItem(at: url)
            profiles["xiongda"] = profile
            try files.write(profiles)
            #expect(try files.read() == profiles)
        }
    }

    @Test func rejectInvalidTrainingRuns() throws {
        try withCard { url, _ in
            let bad: [[String: Any]] = [
                ["train": 7], ["validation": 1], ["test": 1], ["steps": 0], ["seconds": 0],
                ["train": Int.max], ["loss": 0], ["loss": -0.1], ["baseline": 0],
                ["loss": 0.2], ["loss": 0.201], ["loss": "NaN"], ["baseline": "Infinity"],
                ["qualitySteps": 0], ["qualityLoss": 0.17], ["qualityLoss": -0.01],
                ["qualityBaseline": 0], ["qualityLoss": "NaN"], ["qualitySteps": NSNull()]
            ]
            for stat in bad {
                try card(stats: stat).write(to: url)
                #expect(throws: NeuralError.self) { try NeuralVoice.trainedCard(at: url, for: "xiongda") }
            }
        }
    }

    @Test func rejectMissingOrCorruptMemory() throws {
        try withCard { url, _ in
            let bad: [[String: Any]] = [
                ["memory40": NSNull()], ["memory120": NSNull()], ["memory40": "??"],
                ["memory40": Data(count: 65_535).base64EncodedString()],
                ["memory120": Data(count: 65_537).base64EncodedString()],
                ["memory40": Self.memory(0)], ["memory120": Self.memory(3, invalid: .nan)],
                ["memory40": Self.memory(7, invalid: .infinity)], ["memory120": Self.memory(7, invalid: 99)]
            ]
            for field in bad {
                try card(field).write(to: url)
                #expect(throws: NeuralError.self) { try NeuralVoice.trainedCard(at: url, for: "xiongda") }
            }
        }
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: NeuralFiles.current.runtime.path)))
    func tunedMemoryFollowsModeAndRetargeting() throws {
        try withCard { url, _ in
            try card().write(to: url)
            let profile = try NeuralVoice.trainedCard(at: url, for: "xiongda")
            let stock = try NeuralVoice(vector: profile.vector, referenceHz: profile.referenceHz, source: "test")
            let input = (0..<640).map { 0.2 * sin(Float($0) * .pi / 40) }
            for mode in NeuralMode.allCases {
                func render(_ voice: NeuralVoice, switchTo next: NeuralVoice? = nil) throws -> [Float] {
                    let engine = try NeuralEngine(voice: voice, rate: 16_000, mode: mode)
                    if let next { try engine.retarget(next) }
                    var samples = [Float]()
                    for _ in 0..<18 { samples += try engine.process(input) }
                    return samples
                }
                // The same speaker vector drives every run. Only the active
                // checkpoint's K/V should influence the deterministic output.
                let tuned = try render(profile)
                let reference = try render(stock)
                var off = profile
                off.bypassTuning = true
                let bypassed = try render(off)
                #expect(bypassed.elementsEqual(reference))
                off.bypassTuning = false
                let restored = try render(off)
                #expect(restored.elementsEqual(tuned))
                try card([mode == .conversation ? "memory120" : "memory40": Self.memory(11)]).write(to: url)
                let otherMode = try NeuralVoice.trainedCard(at: url, for: "xiongda")
                try card([mode == .conversation ? "memory40" : "memory120": Self.memory(11)]).write(to: url)
                let changed = try NeuralVoice.trainedCard(at: url, for: "xiongda")
                let alt = try render(changed)
                let switched = try render(stock, switchTo: otherMode)
                let reset = try render(profile, switchTo: stock)
                #expect(zip(tuned, alt).reduce(0) { $0 + abs($1.0 - $1.1) } > 0.01)
                #expect(zip(tuned, reference).reduce(0) { $0 + abs($1.0 - $1.1) } > 0.01)
                #expect(tuned.elementsEqual(switched))
                #expect(reference.elementsEqual(reset))
            }
        }
    }

    @Test func rejectWrongRoleFormatOrFeatures() throws {
        try withCard { url, _ in
            let bad: [[String: Any]] = [
                ["role": "xionger"], ["role": "Xiongda"], ["format": "voxloom.meanvc2.v2"],
                ["training": NSNull()], ["referenceHz": 0], ["referenceHz": 5_000],
                ["vector": [1]], ["vector": Array(repeating: 0.001, count: 256)],
                ["vector": Array(repeating: 1, count: 256)]
            ]
            for field in bad {
                try card(field).write(to: url)
                #expect(throws: NeuralError.self) { try NeuralVoice.trainedCard(at: url, for: "xiongda") }
            }
        }
    }

    @Test func readOnlyBoundedLocalUTF8Cards() throws {
        try withCard { url, _ in
            let data = try card()
            let other = url.appendingPathExtension("json")
            try data.write(to: other)
            #expect(throws: NeuralError.self) { try NeuralVoice.trainedCard(at: other, for: "xiongda") }
            let utf16 = try #require(String(decoding: data, as: UTF8.self).data(using: .utf16LittleEndian))
            for invalid in [Data(), utf16, data + Data(repeating: 32, count: 262_145 - data.count)] {
                try invalid.write(to: url)
                #expect(throws: NeuralError.self) { try NeuralVoice.trainedCard(at: url, for: "xiongda") }
            }
        }
    }
}
