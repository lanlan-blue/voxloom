import Darwin
import Testing
import VoxDSP

private var neutral: VLParams {
    var p = VLParams()
    p.gain = 1
    p.mix = 1
    return p
}

private func sine(_ hz: Double, rate: Int = 48_000, seconds: Double = 1) -> [Float] {
    let angle = 2 * Double.pi * hz / Double(rate)
    return (0..<Int(seconds * Double(rate))).map { Float(0.2 * sin(angle * Double($0))) }
}

private func render(_ samples: [Float], _ params: VLParams, rate: Int = 48_000,
                    block: Int = 256) throws -> [Float] {
    let dsp = try #require(vl_create(Double(rate)))
    defer { vl_destroy(dsp) }
    var result = samples
    result.withUnsafeMutableBufferPointer { buffer in
        for offset in stride(from: 0, to: buffer.count, by: block) {
            let ptr = buffer.baseAddress! + offset
            vl_process(dsp, ptr, ptr, Int32(min(buffer.count - offset, block)), params)
        }
    }
    return result
}

private func rms(_ samples: ArraySlice<Float>) -> Double {
    let sum = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
    return sqrt(sum / Double(samples.count))
}

@Test func neutralAndBypassAreTransparent() throws {
    let x = sine(203.2, seconds: 0.25)
    let y = try render(x, neutral)
    #expect(y == x)
    var dry = neutral
    dry.mix = 0
    dry.pitch = 5
    dry.reverb = 0.6
    dry.robot = 1
    dry.tail = 1
    let bypassed = try render(x, dry)
    #expect(bypassed == x)
}

@Test(arguments: [8_000, 44_100, 48_000, 96_000])
func shiftedPitchAndLevel(rate: Int) throws {
    let x = sine(220, rate: rate, seconds: 1.25)
    for pitch: Float in [-12, -3.5, 7, 12] {
        var p = neutral
        p.pitch = pitch
        let y = try render(x, p, rate: rate, block: 149)
        let steady = y.suffix(rate)
        let crossings = zip(steady, steady.dropFirst()).filter { $0 <= 0 && $1 > 0 }
        let expected = 220 * exp2(Double(pitch) / 12)
        #expect(abs(Double(crossings.count) - expected) <= 1.5)
        #expect(abs(rms(steady) - rms(x.suffix(rate))) < 0.005)
        #expect(y.prefix(rate / 100).allSatisfy { $0 == 0 })
    }
}

@Test(arguments: [128, 4736])
func livePitchChangesAvoidClicks(interval: Int) throws {
    let dsp = try #require(vl_create(48_000))
    defer { vl_destroy(dsp) }
    var y = sine(170)
    y.withUnsafeMutableBufferPointer { buffer in
        var p = neutral
        for offset in stride(from: 0, to: buffer.count, by: 128) {
            p.pitch = (offset / interval).isMultiple(of: 2) ? -12 : 12
            let ptr = buffer.baseAddress! + offset
            vl_process(dsp, ptr, ptr, 128, p)
        }
    }
    // A 0.2-amplitude sine at the fastest rate (340 Hz) moves by at most
    // 0.00891 per sample. Allow for overlap and anti-alias filter motion.
    let step = zip(y, y.dropFirst()).map { abs($0 - $1) }.max()!
    #expect(step < 0.02)
    #expect(rms(y.suffix(24_000)) > 0.08)
}

@Test func effectStateIsIndependentOfBufferSize() throws {
    let x = sine(295.6, seconds: 0.75)
    let p = VLParams(pitch: 3, tone: -0.4, robot: 0.6, radio: 0.3, reverb: 0.8,
                     echo: 0.65, drive: 0.2, mix: 0.85, gain: 1.2, gate: 0.3,
                     formant: -1.8, nasal: 0.44, breath: 0.32, growl: 0.31, wobble: 0.7, tail: -0.5,
                     referenceHz: 0, adapt: 0)
    let single = try render(x, p, block: x.count)
    let streamed = try render(x, p, block: 127)
    #expect(single == streamed)
    #expect(single != x)
}

@Test func gateClosesOnNoiseAndOpensForSpeech() throws {
    var p = neutral
    p.gate = 0.7
    let noise = sine(50, seconds: 0.5).map { $0 * 0.01 }
    let speech = sine(148, seconds: 0.25)
    let y = try render(noise + speech, p)
    #expect(rms(y.prefix(noise.count).suffix(4800)) < 0.00001)
    #expect(rms(y.suffix(4800)) > 0.13)
}

@Test func delayAndReverbTails() throws {
    var impulse = [Float](repeating: 0, count: 48_000)
    impulse[0] = 0.5
    var p = neutral
    p.echo = 1
    let delay = try render(impulse, p)
    #expect(delay[1..<12_864].allSatisfy { $0 == 0 })
    #expect(delay[12_864] > 0.3)
    p.echo = 0
    p.reverb = 0.6
    let room = try render(impulse, p)
    let early = rms(room[1400..<8000])
    let late = rms(room.suffix(8000))
    #expect(early > 0.001)
    #expect(late < early / 10)
}

@Test func padsAreAudibleDistinctAndFinite() throws {
    var signatures = Set<[Float]>()
    for index: Int32 in -1...6 {
        let dsp = try #require(vl_create(44_100))
        defer { vl_destroy(dsp) }
        var samples = [Float](repeating: 0, count: 88_200)
        vl_trigger(dsp, index)
        vl_process(dsp, nil, &samples, 88_200, neutral)
        if (0..<6).contains(index) {
            #expect(rms(samples.prefix(22_050)) > 0.02)
            #expect(samples.suffix(22_050).allSatisfy { $0 == 0 })
            signatures.insert(Array(samples.prefix(128)))
        } else {
            #expect(samples.allSatisfy { $0 == 0 })
        }
    }
    #expect(signatures.count == 6)
}

@Test func invalidInputLimitingAndMute() throws {
    #expect(vl_create(.nan) == nil)
    #expect(vl_create(0) == nil)
    #expect(vl_create(.infinity) == nil)
    let dsp = try #require(vl_create(48_000))
    defer { vl_destroy(dsp) }
    for i: Int32 in 0..<6 { vl_trigger(dsp, i) }
    let input: [Float] = [.nan, -.infinity, .infinity, 0, 0.5, -2, 30, 1e30]
    var output = [Float](repeating: 0, count: 8)
    var p = neutral
    p.pitch = .nan
    p.tail = .nan
    p.gain = 5
    vl_process(dsp, input, &output, 8, p)
    #expect(output.allSatisfy { $0.isFinite && abs($0) <= 1 })
    p.gain = 0
    vl_process(dsp, input, &output, 8, p)
    #expect(output.allSatisfy { $0 == 0 })
}

@Test(arguments: [16_000, 44_100, 48_000])
func tailBendsReleasesOnly(rate: Int) throws {
    // Rise for 100 ms, hold for 200 ms, then decay over 200 ms.
    // A much quieter second vowel after a short pause checks recovery.
    var x = sine(220, rate: rate, seconds: 0.8)
    for i in x.indices {
        let t = Double(i) / Double(rate)
        if t < 0.1 { x[i] *= Float(t / 0.1) }
        if t >= 0.3 && t < 0.5 { x[i] *= Float(exp((0.3 - t) / 0.06)) }
        if t >= 0.5 && t < 0.55 { x[i] = 0 }
        if t >= 0.55 { x[i] *= 0.03 }
    }
    for direction: Float in [-1, 1] {
        var p = neutral
        p.tail = direction
        let y = try render(x, p, rate: rate, block: 127)
        let whole = try render(x, p, rate: rate, block: x.count)
        #expect(y == whole)
        let delay = Int((0.027 * Double(rate)).rounded())
        let first = try #require(y.firstIndex { abs($0) > 0.0001 })
        #expect(abs(first - delay) < rate / 500)
        func frequency(_ ms: Int, _ length: Int) -> Double {
            let start = delay + rate * ms / 1000
            let end = start + rate * length / 1000
            let crossings = (start..<end).filter { y[$0] <= 0 && y[$0 + 1] > 0 }
            guard let a = crossings.first, let b = crossings.last, a < b else { return 0 }
            return Double((crossings.count - 1) * rate) / Double(b - a)
        }
        #expect(abs(frequency(10, 80) - 220) < 1)
        #expect(abs(frequency(120, 150) - 220) < 1)
        let bend = 12 * log2(frequency(370, 110) / 220) * Double(direction)
        #expect(bend > 1.5 && bend <= 3.65)
        #expect(abs(frequency(560, 120) - 220) < 1)
    }
}

@Test func mutedSpeechCannotEnterDelayBuffers() throws {
    let dsp = try #require(vl_create(48_000))
    defer { vl_destroy(dsp) }
    var p = neutral
    p.gain = 0
    p.pitch = -4
    p.echo = 1
    p.reverb = 0.7
    let phrase = sine(180, seconds: 0.25)
    var output = [Float](repeating: 0, count: 48_000)
    vl_process(dsp, phrase, &output, Int32(phrase.count), p)
    p.gain = 1
    vl_process(dsp, nil, &output, 48_000, p)
    #expect(output.allSatisfy { $0 == 0 })
}

private func component(_ x: ArraySlice<Float>, at hz: Double) -> Double {
    var real = 0.0, imaginary = 0.0
    for (i, sample) in x.enumerated() {
        let w = 2 * Double.pi * Double(i) * hz / 48_000
        real += cos(w) * Double(sample)
        imaginary += sin(w) * Double(sample)
    }
    return 2 * hypot(real, imaginary) / Double(x.count)
}

@Test func formantsMoveWithoutTransposingTheSource() throws {
    // An artificial vowel with a 100 Hz fundamental and three resonances.
    var vowel = [Float](repeating: 0, count: 12_000)
    for harmonic in 1...44 {
        let hz = Double(harmonic) * 100
        func peak(_ frequency: Double) -> Double {
            let d = (hz - frequency) / 90
            return 1 / sqrt(1 + d * d)
        }
        let shape = 0.017 + peak(600) + 0.57 * peak(1600) + 0.28 * peak(2600)
        let gain = 0.04 * shape * pow(Double(harmonic), -0.08)
        for i in vowel.indices {
            let phase = 2 * Double.pi * Double(i) * hz / 48_000
            vowel[i] += Float(gain * sin(phase + Double(harmonic * harmonic)))
        }
    }
    var p = neutral
    p.formant = -6
    let down = try render(vowel, p).suffix(4800)
    p.formant = 6
    let up = try render(vowel, p).suffix(4800)
    #expect(component(down, at: 500) > component(up, at: 500) * 1.6)
    #expect(component(up, at: 900) > component(down, at: 900) * 1.2)

    for rate in [8000, 44_100, 48_000, 96_000] {
        let x = sine(220, rate: rate, seconds: 0.75)
        for shift: Float in [-6, 6] {
            p.formant = shift
            let steady = try render(x, p, rate: rate).suffix(rate / 2)
            let count = zip(steady, steady.dropFirst()).filter { $0 <= 0 && $1 > 0 }.count
            #expect(abs(count - 110) <= 1)
        }
    }
}

@Test func nasalNotchAndGravelOctave() throws {
    var p = neutral
    p.nasal = 1
    let notch = try render(sine(750, seconds: 0.2), p).suffix(4800)
    let peak = try render(sine(1260, seconds: 0.2), p).suffix(4800)
    #expect(rms(peak) > 2 * rms(notch))

    p.nasal = 0
    p.growl = 1
    let octave = try render(sine(180, seconds: 0.25), p).suffix(4800)
    #expect(component(octave, at: 90) > 0.06)
    #expect(component(octave, at: 180) > 0.1)
}

@Test func airNeedsAnExcitationAndWobbleAnimatesNeutralPitch() throws {
    var p = neutral
    p.breath = 1
    let silence = Array(repeating: Float(0), count: 12_000)
    let phrase = sine(220, seconds: 0.5)
    let air = try render(silence + phrase + silence, p)
    #expect(air.prefix(silence.count).allSatisfy { $0 == 0 })
    #expect(rms(air.suffix(2400)) < 0.00001)
    #expect(air[12_000..<36_000].map { abs($0) }.max()! > 0.21)

    p.breath = 0
    p.wobble = 1
    let animated = try render(phrase, p)
    let windows = stride(from: 4800, through: 19_200, by: 2400).map { offset in
        animated[offset..<(offset + 2400)]
    }
    let counts = windows.map { slice in
        zip(slice, slice.dropFirst()).filter { $0 <= 0 && $1 > 0 }.count
    }
    #expect(counts.max()! > counts.min()!)
    #expect(animated.prefix(480).allSatisfy { $0 == 0 })
    #expect(rms(animated.suffix(4800)) > 0.08)
}
