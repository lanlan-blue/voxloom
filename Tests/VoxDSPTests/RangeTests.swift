import Darwin
import Testing
import VoxDSP

private var adaptive: VLParams {
    var p = VLParams()
    p.gain = 1
    p.mix = 1
    p.referenceHz = 180
    p.adapt = 1
    return p
}

private func voiced(_ hz: Double, rate: Int = 16_000) -> [Float] {
    let step = 2 * Double.pi * hz / Double(rate)
    return (0..<(2 * rate)).map { i in
        let t = step * Double(i)
        return Float(0.16 * sin(t) + 0.02 * sin(2 * t) + 0.01 * sin(3 * t))
    }
}

private func process(_ dsp: OpaquePointer, _ input: [Float], _ p: VLParams, block: Int = 127) -> [Float] {
    var y = input
    y.withUnsafeMutableBufferPointer { buffer in
        for i in stride(from: 0, to: buffer.count, by: block) {
            let ptr = buffer.baseAddress! + i
            vl_process(dsp, ptr, ptr, Int32(min(block, buffer.count - i)), p)
        }
    }
    return y
}

// Ignore tracker acquisition. Estimate Hz over complete cycles in the final half second.
private func settledHz(_ y: [Float], rate: Int = 16_000) -> Double {
    let rises = ((y.count - rate / 2)..<y.count).filter { y[$0 - 1] <= 0 && y[$0] > 0 }
    guard let first = rises.first, let last = rises.last, first < last else { return 0 }
    return Double((rises.count - 1) * rate) / Double(last - first)
}

// 8999 Hz exercises the largest analysis window immediately before decimation doubles.
@Test(arguments: [8_000, 8_999, 16_000, 44_100, 48_000])
func voiceRangeAdaptsBothDirectionsAcrossBufferSizes(rate: Int) throws {
    for hz in [125.0, 240.0] {
        let a = try #require(vl_create(Double(rate)))
        defer { vl_destroy(a) }
        let b = try #require(vl_create(Double(rate)))
        defer { vl_destroy(b) }
        let x = voiced(hz, rate: rate)
        let y = process(a, x, adaptive)
        let whole = process(b, x, adaptive, block: x.count)
        #expect(y == whole)
        #expect(abs(settledHz(y, rate: rate) - 180) < 4)
    }
}

@Test func changingVoiceKeepsManualTransposeAndBoundsCorrection() throws {
    let dsp = try #require(vl_create(16_000))
    defer { vl_destroy(dsp) }
    let x = voiced(125)
    var p = adaptive
    p.pitch = 3
    #expect(abs(settledHz(process(dsp, x, p)) - 180 * exp2(3.0 / 12)) < 5)
    p.referenceHz = 155
    p.pitch = -2
    #expect(abs(settledHz(process(dsp, x, p)) - 155 * exp2(-2.0 / 12)) < 4)
    p.referenceHz = 240
    p.pitch = 0
    #expect(abs(settledHz(process(dsp, x, p)) - 125 * exp2(8.0 / 12)) < 4)
    p.pitch = 7
    #expect(abs(settledHz(process(dsp, x, p)) - 250) < 4)
}

@Test func voiceRangeBypassSilenceAndInvalidInputs() throws {
    let dsp = try #require(vl_create(16_000))
    defer { vl_destroy(dsp) }
    let x = voiced(240)
    var p = adaptive
    let silence = [Float](repeating: 0, count: 16_000)
    #expect(process(dsp, silence, p) == silence)
    p.mix = 0
    _ = process(dsp, silence, p) // Allow the live wet/dry crossfade to finish.
    #expect(process(dsp, x, p) == x)
    p.referenceHz = .infinity
    p.adapt = .nan
    p.mix = 1
    let y = process(dsp, [.nan, .infinity, -.infinity, 1e30] + silence, p)
    #expect(y.allSatisfy { $0.isFinite && abs($0) <= 1 })
    #expect(y.suffix(8_000).allSatisfy { abs($0) < 0.00001 })
    p = adaptive
    p.referenceHz = 0
    #expect(process(dsp, x, p) == x)
    p = adaptive
    p.adapt = 0
    #expect(process(dsp, x, p) == x)
}
