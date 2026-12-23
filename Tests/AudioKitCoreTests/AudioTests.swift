import AVFoundation
import CAudioBridge
import Testing
import VoxDSP
@testable import AudioKitCore

private var dry: VLParams {
    var p = VLParams()
    p.gain = 1
    return p
}

@Test func dualClockOutput() throws {
    let stream = try #require(vl_stream_create(48_000, 44_100, 48_000, dry))
    defer { vl_stream_destroy(stream) }
    let sine = (0..<480).map { Float(sin(Double($0) * 2 * .pi * 500 / 48_000) * 0.25) }
    var main = [Float](repeating: 0, count: 441)
    var monitor = [Float](repeating: 0, count: 481)
    var mainCrossings = 0, monitorCrossings = 0
    var mainPrevious: Float = 0, monitorPrevious: Float = 0

    // Four seconds, two destinations, and deliberate 208 ppm drift on
    // the monitor. Both FIFOs wrap multiple times during this test.
    for block in 0..<400 {
        vl_stream_push(stream, sine, 480)
        vl_stream_pull(stream, 0, &main, 441)
        let monitorCount = block % 10 == 0 ? 481 : 480
        vl_stream_pull(stream, 1, &monitor, UInt32(monitorCount))
        if block < 100 { continue }
        for sample in main {
            if mainPrevious <= 0 && sample > 0 { mainCrossings += 1 }
            mainPrevious = sample
        }
        for sample in monitor.prefix(monitorCount) {
            if monitorPrevious <= 0 && sample > 0 { monitorCrossings += 1 }
            monitorPrevious = sample
        }
    }
    #expect(abs(mainCrossings - 1500) < 4)
    #expect(abs(monitorCrossings - 1500) < 4)
    #expect(abs((main.max() ?? 0) - 0.25) < 0.005)
    #expect(abs((monitor.max() ?? 0) - 0.25) < 0.005)

    // If an input stalls, the consumers must stop returning stale audio.
    for _ in 0..<10 { vl_stream_pull(stream, 0, &main, 441) }
    #expect(main.allSatisfy { $0 == 0 })
}

@Test func resampledTransientsStayWithinFullScale() throws {
    let stream = try #require(vl_stream_create(48_000, 44_100, 48_000, dry))
    defer { vl_stream_destroy(stream) }
    // A square wave makes the sinc interpolator overshoot the DSP limiter.
    let square: [Float] = (0..<480).map { ($0 / 24).isMultiple(of: 2) ? 1.5 : -1.5 }
    var main = [Float](repeating: 0, count: 441)
    var monitor = [Float](repeating: 0, count: 480)
    for _ in 0..<12 {
        vl_stream_push(stream, square, 480)
        vl_stream_pull(stream, 0, &main, 441)
        vl_stream_pull(stream, 1, &monitor, 480)
    }
    for output in [main, monitor] {
        #expect(output.allSatisfy { $0.isFinite && abs($0) <= 1 })
        #expect(output.contains { abs($0) > 0.9 })
    }
}

@Test func recordingAndPads() throws {
    let stream = try #require(vl_stream_create(48_000, 0, 0, dry))
    defer { vl_stream_destroy(stream) }
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
    defer { try? FileManager.default.removeItem(at: path) }
    #expect(vl_stream_record(stream, path as CFURL) == noErr)
    vl_stream_trigger(stream, 0)
    vl_stream_push(stream, nil, 4096)
    var inLevel: Float = 0, outLevel: Float = 0
    vl_stream_levels(stream, &inLevel, &outLevel)
    #expect(inLevel == 0)
    #expect(outLevel > 0.02)

    var muted = dry
    muted.gain = 0
    for _ in 0..<100 { vl_stream_update(stream, dry) }
    vl_stream_update(stream, muted)
    vl_stream_push(stream, nil, 4096)
    #expect(vl_stream_finish(stream) == noErr)
    let file = try AVAudioFile(forReading: path)
    #expect(file.length == 8192)
    #expect(file.fileFormat.sampleRate == 48_000)
    #expect(file.fileFormat.channelCount == 1)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192))
    try file.read(into: buffer)
    let data = try #require(buffer.floatChannelData?[0])
    let frames = UnsafeBufferPointer(start: data, count: Int(buffer.frameLength))
    #expect(frames.prefix(4096).contains { abs($0) > 0.02 })
    #expect(frames.suffix(4096).allSatisfy { abs($0) < 0.0001 })
}

@Test func feedbackProtection() throws {
    let mic = SoundDevice(id: 1, uid: "mic", name: "Headset", hasInput: true, hasOutput: true,
                          isVirtual: false, sampleRate: 44_100)
    let cable = SoundDevice(id: 2, uid: "loop", name: "Cable", hasInput: true, hasOutput: true,
                            isVirtual: true, sampleRate: 48_000)
    try LiveAudio.validate(input: mic, output: cable, monitor: mic)
    try LiveAudio.validate(input: mic, output: nil, monitor: nil)
    #expect(throws: AudioError.self) { try LiveAudio.validate(input: cable, output: cable, monitor: nil) }
    #expect(throws: AudioError.self) { try LiveAudio.validate(input: mic, output: mic, monitor: nil) }
    #expect(throws: AudioError.self) { try LiveAudio.validate(input: mic, output: cable, monitor: cable) }
    let live = LiveAudio()
    #expect(live.levels().input == 0)
    live.stop()
    live.stop()
    #expect(live.levels().output == 0)
    #expect(vl_stream_create(0, 0, 0, dry) == nil)
}

@Test func deviceSnapshot() {
    // This is a read-only HAL query. Empty device lists are valid on CI.
    let devices = LiveAudio.devices()
    #expect(Set(devices.map(\.id)).count == devices.count)
    #expect(devices.allSatisfy { !$0.uid.isEmpty && $0.sampleRate > 0 && ($0.hasInput || $0.hasOutput) })
}

@Test func stalledDestinationDropsStaleAudio() throws {
    let stream = try #require(vl_stream_create(48_000, 48_000, 48_000, dry))
    defer { vl_stream_destroy(stream) }
    let input = [Float](repeating: 0.25, count: 512)
    var main = [Float](repeating: 0, count: 512)
    var monitor = main
    // Stop reading the monitor until its private queue is full.
    for _ in 0..<150 {
        vl_stream_push(stream, input, 512)
        vl_stream_pull(stream, 0, &main, 512)
    }
    #expect(main.allSatisfy { abs($0 - 0.25) < 0.0001 })
    vl_stream_pull(stream, 1, &monitor, 512)
    #expect(monitor.allSatisfy { $0 == 0 })
    let fresh = [Float](repeating: -0.1, count: 512)
    for _ in 0..<5 {
        vl_stream_push(stream, fresh, 512)
        vl_stream_pull(stream, 1, &monitor, 512)
    }
    #expect(monitor.allSatisfy { abs($0 + 0.1) < 0.0001 })
}
