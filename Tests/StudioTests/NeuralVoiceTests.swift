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
    for rate: Double in [44_100, 48_000] {
        let stream = try NeuralEngine(voice: target(), rate: rate)
        #expect(stream.blockFrames == Int(rate * 0.04))
        #expect(abs(Double(stream.delayFrames) / rate - 0.3365) < 0.001)
        #expect(throws: NeuralError.self) { try stream.process([0]) }
        let block = [Float](repeating: 0, count: stream.blockFrames)
        for _ in 0..<30 {
            let out = try stream.process(block)
            #expect(out == block)
        }
    }
}

@Test(.enabled(if: prepared)) func offlineConversionDrainsLastBlock() throws {
    try withAudioPair { source, destination in
        let voice = try target()
        for cap: Double? in [0.02, nil] {
            try Offline.render(from: source, to: destination, params: Patch().parameters(),
                               limit: cap, neural: voice)
            let file = try AVAudioFile(forReading: destination)
            #expect(file.length == (cap == nil ? 12345 : 882))
        }
    }
}
