import AVFoundation
@testable import StudioCore
import Testing

private func withAudioPair(_ body: (URL, URL) throws -> Void) throws {
    let fm = FileManager.default
    let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: directory) }
    let source = directory.appendingPathComponent("原声.aiff")
    let destination = directory.appendingPathComponent("导出.wav")
    try autoreleasepool {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        var settings = format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        let writer = try AVAudioFile(forWriting: source, settings: settings)
        // Partial last block covers the read loop's end-of-file behavior.
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 12345))
        buffer.frameLength = buffer.frameCapacity
        let planes = try #require(buffer.floatChannelData)
        for i in 0..<Int(buffer.frameLength) {
            planes[0][i] = 0.4 * sin(2 * Float.pi * 441 * Float(i) / 44_100)
            planes[1][i] = 0
        }
        try writer.write(from: buffer)
    }
    try body(source, destination)
}

@Test func renderAndPreview() throws {
    try withAudioPair { source, destination in
        let params = Patch().parameters()
        try Offline.render(from: source, to: destination, params: params, limit: 0.1)
        try autoreleasepool {
            let preview = try AVAudioFile(forReading: destination)
            #expect(preview.length == 4410)
            #expect(preview.fileFormat.sampleRate == 44_100)
            #expect(preview.fileFormat.channelCount == 1)
            #expect(preview.fileFormat.streamDescription.pointee.mBitsPerChannel == 16)
            let rendered = try #require(AVAudioPCMBuffer(pcmFormat: preview.processingFormat,
                                                        frameCapacity: 4410))
            try preview.read(into: rendered)
            let samples = try #require(rendered.floatChannelData?[0])
            #expect(abs(samples[25] - 0.2) < 0.0001)
        }
        try Offline.render(from: source, to: destination, params: params)
        let full = try AVAudioFile(forReading: destination)
        #expect(full.length == 12345)
    }
}

@Test func renderEchoTail() throws {
    try withAudioPair { source, destination in
        var patch = Patch()
        patch.echo = 0.8
        try Offline.render(from: source, to: destination, params: patch.parameters(), limit: 0.1)
        let file = try AVAudioFile(forReading: destination)
        #expect(file.length > 16000 && file.length < 44_100 * 7)
        file.framePosition = 13_230
        let tail = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2048))
        try file.read(into: tail)
        let samples = try #require(tail.floatChannelData?[0])
        let peak = UnsafeBufferPointer(start: samples, count: Int(tail.frameLength)).max() ?? 0
        #expect(peak > 0.05)
    }
}

@Test func renderSafeguards() throws {
    try withAudioPair { source, destination in
        let original = try Data(contentsOf: source)
        let params = Patch().parameters()
        #expect(throws: (any Error).self) {
            try Offline.render(from: source, to: source, params: params)
        }
        try FileManager.default.linkItem(at: source, to: destination)
        #expect(throws: (any Error).self) {
            try Offline.render(from: source, to: destination, params: params)
        }
        try FileManager.default.removeItem(at: destination)
        try Data("existing".utf8).write(to: destination)
        #expect(throws: (any Error).self) {
            try Offline.render(from: source, to: destination, params: params, limit: 1e-10)
        }
        let after = try Data(contentsOf: destination)
        let retained = try Data(contentsOf: source)
        #expect(after == Data("existing".utf8))
        #expect(retained == original)
        let files = try FileManager.default.contentsOfDirectory(atPath: source.deletingLastPathComponent().path)
        #expect(files.count == 2)
    }
}

@Test func cancelledRender() async throws {
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        let path = URL(fileURLWithPath: "/no-such-file-\(UUID()).wav")
        try Offline.render(from: path, to: path, params: Patch().parameters())
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}
