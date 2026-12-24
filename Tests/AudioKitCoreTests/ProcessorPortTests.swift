import AVFoundation
import CAudioBridge
import Testing
import VoxDSP
@testable import AudioKitCore

private var bypass: VLParams {
    var patch = VLParams()
    patch.gain = 1
    patch.mix = 0
    return patch
}

// Simulate 10 ms hardware callbacks and 40 ms model blocks. Each response
// arrives 20–40 ms after its input. A positive mic must never be heard,
// including on DSP bypass, during warm-up, or when the worker stops.
@Test(arguments: [44_100, 48_000, 96_000])
func fixedBlocksAcrossDeviceClocks(_ rate: Int) throws {
    let stream = try #require(vl_stream_create(Double(rate), 48_000, 44_100, bypass))
    defer { vl_stream_destroy(stream) }
    let n = rate / 100, frames = UInt32(n * 4)
    let port = try #require(vl_stream_attach_processor(stream, frames, 3))
    defer { vl_port_release(port) }
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
    defer { try? FileManager.default.removeItem(at: path) }
    try #require(vl_stream_record(stream, path as CFURL) == noErr)

    let mic = [Float](repeating: 0.625, count: n)
    let voice = [Float](repeating: -0.25, count: 4 * n)
    var dry = [Float](repeating: 0, count: 4 * n)
    var cable = [Float](repeating: 0, count: 480)
    var monitor = [Float](repeating: 0, count: 441)
    var due = -1, correct = true
    for tick in 0..<128 {
        vl_stream_push(stream, mic, UInt32(n))
        if tick + 1 == due { try #require(vl_port_submit(port, voice, frames)) }
        if tick % 4 == 3 {
            try #require(vl_port_receive(port, &dry, frames))
            correct = correct && dry.allSatisfy { $0 == 0.625 }
            if tick == 3 {
                // A cheap first response must not set the timing budget for
                // later, more expensive inference at the edge of real time.
                try #require(vl_port_submit(port, voice, frames))
            } else {
                due = tick + 1 + [3, 2, 4, 3][(tick / 4) % 4]
            }
        }
        vl_stream_pull(stream, 0, &cable, 480)
        vl_stream_pull(stream, 1, &monitor, 441)
        if tick < 8 {
            correct = correct && cable.allSatisfy { $0 == 0 } && monitor.allSatisfy { $0 == 0 }
        } else if tick >= 12 {
            correct = correct && cable.allSatisfy { abs($0 + 0.25) < 0.002 }
                && monitor.allSatisfy { abs($0 + 0.25) < 0.002 }
        }
    }
    #expect(correct)
    #expect(abs(vl_port_latency(port) - 0.080) < 0.0001)
    var input: Float = 0, output: Float = 0
    vl_stream_levels(stream, &input, &output)
    #expect(input == 0.625 && output == 0.25)
    vl_port_cancel(port)
    for _ in 0..<8 {
        vl_stream_push(stream, mic, UInt32(n))
        vl_stream_pull(stream, 0, &cable, 480)
        vl_stream_pull(stream, 1, &monitor, 441)
    }
    #expect(cable.allSatisfy { $0 == 0 })
    #expect(monitor.allSatisfy { $0 == 0 })
    try #require(vl_stream_finish(stream) == noErr)
    let wav = try AVAudioFile(forReading: path)
    try #require(wav.length == 136 * n)
    let audio = try #require(AVAudioPCMBuffer(pcmFormat: wav.processingFormat, frameCapacity: AVAudioFrameCount(wav.length)))
    try wav.read(into: audio)
    let plane = try #require(audio.floatChannelData?[0])
    let samples = UnsafeBufferPointer(start: plane, count: Int(audio.frameLength))
    #expect(samples.prefix(8 * n).allSatisfy { abs($0) < 0.0001 })
    #expect(samples[9 * n ..< 128 * n].allSatisfy { abs($0 + 0.25) < 0.0001 })
    #expect(samples.suffix(8 * n).allSatisfy { abs($0) < 0.0001 })
}

@Test func stalledWorkerDropsExpiredAudioAndRecovers() throws {
    let stream = try #require(vl_stream_create(48_000, 0, 0, bypass))
    defer { vl_stream_destroy(stream) }
    #expect(vl_stream_attach_processor(stream, 0, 2) == nil)
    #expect(vl_stream_attach_processor(stream, 1920, .nan) == nil)
    let port = try #require(vl_stream_attach_processor(stream, 1920, 2))
    defer { vl_port_release(port) }
    #expect(vl_stream_attach_processor(stream, 1920, 2) == nil)
    let mic = [Float](repeating: 0.7, count: 1920)
    let voice = [Float](repeating: 0.31, count: 1920)
    var block = [Float](repeating: 0, count: 1920)
    vl_stream_push(stream, mic, 1920)
    try #require(vl_port_receive(port, &block, 1920))
    for _ in 0..<20 { vl_stream_push(stream, mic, 1920) }
    #expect(vl_port_submit(port, voice, 1920))
    #expect(!vl_port_receive(port, &block, 1920))
    vl_stream_push(stream, voice, 1920)
    var input: Float = 0, output: Float = 0
    vl_stream_levels(stream, &input, &output)
    #expect(output == 0)
    try #require(vl_port_receive(port, &block, 1920))
    #expect(block == voice)
    try #require(vl_port_submit(port, voice, 1920))
    vl_stream_push(stream, mic, 1920)
    vl_stream_push(stream, mic, 1920)
    vl_stream_levels(stream, &input, &output)
    #expect(output == 0.31)
}

@Test func mutedSpeechCannotReappearAfterAI() throws {
    let stream = try #require(vl_stream_create(48_000, 0, 0, bypass))
    defer { vl_stream_destroy(stream) }
    let port = try #require(vl_stream_attach_processor(stream, 1920, 2))
    defer { vl_port_release(port) }
    let mic = [Float](repeating: 0.68, count: 1920)
    var block = [Float](repeating: 0, count: 1920)
    vl_stream_push(stream, mic, 1920)
    try #require(vl_port_receive(port, &block, 1920))
    var muted = bypass
    muted.gain = 0
    vl_stream_update(stream, muted)
    vl_stream_push(stream, mic, 1920)
    // A delayed reply to the pre-mute request must be discarded too.
    try #require(vl_port_submit(port, mic, 1920))
    try #require(vl_port_receive(port, &block, 1920))
    #expect(block.allSatisfy { $0 == 0 })
    try #require(vl_port_submit(port, mic, 1920))
    vl_stream_update(stream, bypass)
    vl_stream_push(stream, mic, 1920)
    var input: Float = 0, output: Float = 0
    vl_stream_levels(stream, &input, &output)
    #expect(input == 0.68 && output == 0)
    vl_stream_trigger(stream, 0)
    vl_stream_push(stream, mic, 1920)
    vl_stream_levels(stream, &input, &output)
    #expect(output > 0.02)
}

@Test func workerTimeoutStopsWithoutWaitingForInference() throws {
    let stream = try #require(vl_stream_create(48_000, 0, 0, bypass))
    let entered = DispatchSemaphore(value: 0), unblock = DispatchSemaphore(value: 0)
    let finished = DispatchSemaphore(value: 0)
    let processor = LiveProcessor(blockFrames: 1920, timeout: 0.2, process: { block in
        entered.signal()
        _ = unblock.wait(timeout: .now() + 5)
        finished.signal()
        return block
    }, cancel: { unblock.signal() })
    let worker = try ProcessorWorker(stream: stream, processor: processor)
    worker.start()
    let mic = [Float](repeating: 0.5, count: 1920)
    vl_stream_push(stream, mic, 1920)
    #expect(entered.wait(timeout: .now() + 2) == .success)
    for _ in 0..<6 { vl_stream_push(stream, mic, 1920) }
    #expect(throws: AudioError.self) { try worker.checkHealth() }
    var input: Float = 0, output: Float = 0
    vl_stream_levels(stream, &input, &output)
    #expect(output == 0)
    // Intentionally tear down HAL first. An in-flight result only retains
    // its detached port, so returning later cannot write into a new stream.
    vl_stream_destroy(stream)
    worker.cancel()
    #expect(finished.wait(timeout: .now() + 2) == .success)
}

@Test(arguments: [0, 1, 2])
func invalidModelRepliesAreReported(_ mode: Int) throws {
    let stream = try #require(vl_stream_create(48_000, 0, 0, bypass))
    defer { vl_stream_destroy(stream) }
    let processor = LiveProcessor(blockFrames: 1920, process: { block in
        switch mode {
        case 0: return []
        case 1: return [Float](repeating: .nan, count: block.count)
        default: throw CocoaError(.fileReadCorruptFile)
        }
    })
    let worker = try ProcessorWorker(stream: stream, processor: processor)
    worker.start()
    defer { worker.cancel() }
    let mic = [Float](repeating: 0.8, count: 1920)
    vl_stream_push(stream, mic, 1920)
    let until = Date().addingTimeInterval(2)
    while (try? worker.checkHealth()) != nil && Date() < until { Thread.sleep(forTimeInterval: 0.001) }
    #expect(throws: AudioError.self) { try worker.checkHealth() }
    vl_stream_push(stream, mic, 1920)
    var input: Float = 0, output: Float = 0
    vl_stream_levels(stream, &input, &output)
    #expect(input == 0.8 && output == 0)
}

@Test func processorFailureSilencesEffectTails() throws {
    var patch = bypass
    patch.mix = 1
    patch.pitch = 3
    patch.reverb = 0.8
    patch.echo = 0.7
    let stream = try #require(vl_stream_create(48_000, 48_000, 0, patch))
    defer { vl_stream_destroy(stream) }
    let port = try #require(vl_stream_attach_processor(stream, 1920, 2))
    defer { vl_port_release(port) }
    let input = [Float](repeating: 0.2, count: 1920)
    var block = [Float](repeating: 0, count: 1920)
    var output = [Float](repeating: 0, count: 480)
    for _ in 0..<12 {
        vl_stream_push(stream, input, 1920)
        try #require(vl_port_receive(port, &block, 1920))
        try #require(vl_port_submit(port, block, 1920))
        for _ in 0..<4 { vl_stream_pull(stream, 0, &output, 480) }
    }
    #expect(output.contains { abs($0) > 0.02 })
    vl_port_cancel(port)
    for i in 0..<12 {
        vl_stream_push(stream, input, 1920)
        for _ in 0..<4 { vl_stream_pull(stream, 0, &output, 480) }
        // Allow the device FIFO to drain its pre-cancellation block.
        if i > 0 { #expect(output.allSatisfy { $0 == 0 }) }
    }
}

// The AI path must estimate pitch on converted samples. A constant input
// has no pitch to lock onto. Only the worker returns a periodic block.
// Both device clocks must follow a live retune without restarting the port.
@Test func registerTracksModelOutputAtBothDestinations() throws {
    var patch = bypass
    patch.mix = 1
    patch.referenceHz = 180
    patch.adapt = 1
    let stream = try #require(vl_stream_create(48_000, 48_000, 44_100, patch))
    defer { vl_stream_destroy(stream) }
    let port = try #require(vl_stream_attach_processor(stream, 1920, 3))
    defer { vl_port_release(port) }
    let input = [Float](repeating: 0.4, count: 480)
    // Five periods per 40 ms block at 125 Hz.
    let converted = (0..<1920).map { Float(0.2 * sin(2 * Double.pi * Double($0) / 384)) }
    var modelInput = [Float](repeating: 0, count: 1920)
    var cable = [Float](repeating: 0, count: 480)
    var monitor = [Float](repeating: 0, count: 441)
    for center: Float in [180, 103] {
        patch.referenceHz = center
        vl_stream_update(stream, patch)
        var previous: Float = 0, monitored: Float = 0
        var rises = 0, heard = 0
        for tick in 0..<160 {
            vl_stream_push(stream, input, 480)
            if tick % 4 == 3 {
                try #require(vl_port_receive(port, &modelInput, 1920))
                try #require(vl_port_submit(port, converted, 1920))
            }
            vl_stream_pull(stream, 0, &cable, 480)
            vl_stream_pull(stream, 1, &monitor, 441)
            if tick < 60 { continue }
            for x in cable {
                if previous <= 0 && x > 0 { rises += 1 }
                previous = x
            }
            for x in monitor {
                if monitored <= 0 && x > 0 { heard += 1 }
                monitored = x
            }
        }
        #expect(abs(rises - Int(center)) <= 2)
        #expect(abs(heard - Int(center)) <= 2)
    }
}
