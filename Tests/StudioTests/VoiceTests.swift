import AVFoundation
import StudioCore
import Testing
import VoxDSP

@Test func distinctVoices() throws {
    #expect(Voice.bank.count == 36)
    #expect(Set(Voice.bank.map(\.id)).count == Voice.bank.count)
    #expect(Set(Voice.bank.map(\.art)) == Set(0..<36))
    let input = (0..<24000).map { Float(0.16 * sin(Double($0) * 0.039)) }
    var outputs = Set<[Float]>()
    for voice in Voice.bank {
        let processor = try #require(vl_create(48000))
        defer { vl_destroy(processor) }
        var output = Array(repeating: Float(0), count: input.count)
        vl_process(processor, input, &output, Int32(output.count), voice.patch.parameters())
        #expect(output.allSatisfy { $0.isFinite && abs($0) <= 1 })
        #expect(output.contains { abs($0) > 0.01 })
        if voice.art == 0 { #expect(output == input) }
        outputs.insert(output)
    }
    #expect(outputs.count == Voice.bank.count)
}

@Test func verifyPadDecoding() throws {
    for i in Pad.names.indices {
        let data = try Pad.sound(i, gain: 0.7)
        let player = try AVAudioPlayer(data: data)
        #expect(player.duration == 2)
        #expect(player.numberOfChannels == 1)
    }
}
@Test func customVoicePersistsAndBypasses() throws {
    let custom = Voice.bank[1].customized("宇宙漫游", patch: Voice.bank[2].patch)
    let bytes = try JSONEncoder().encode(custom)
    #expect(try JSONDecoder().decode(Voice.self, from: bytes) == custom)
    #expect(custom.patch.parameters(enabled: false).mix == 0)
}

@Test func legacyVoiceLibraryMigratesWithoutChangingSound() throws {
    // Frozen 1.x data, independent of the current encoder and default values.
    let json = """
    [{"id":"old","name":"我的电台","subtitle":"CUSTOM","art":7,"patch":{
        "pitch":-3,"tone":0.21,"robot":0.12,"radio":0.85,"reverb":0.1,
        "echo":0.14,"drive":0.17,"mix":0.93,"gate":0.22
    }}]
    """
    let decoded = try JSONDecoder().decode([Voice].self, from: Data(json.utf8))
    let voice = try #require(decoded.first)
    #expect(voice.id == "old" && voice.name == "我的电台" && voice.art == 7)
    let p = voice.patch.parameters()
    #expect(p.referenceHz == 0 && p.adapt == 0)
    #expect(p.pitch == -3 && p.tone == 0.21 && p.robot == 0.12)
    #expect(p.radio == 0.85 && p.reverb == 0.1 && p.echo == 0.14)
    #expect(p.drive == 0.17 && p.mix == 0.93 && p.gate == 0.22)
    #expect([p.formant, p.nasal, p.breath, p.growl, p.wobble, p.tail] == [0, 0, 0, 0, 0, 0])
}

@Test func characterControlsSurviveSaveAndReachDSP() throws {
    let base = try #require(Voice.featured.first)
    var patch = base.patch
    patch.formant = -3.4
    patch.nasal = 0.67
    patch.breath = 0.16
    patch.growl = 0.32
    patch.wobble = 0.51
    patch.tail = -0.39
    patch.mix = 0.94
    patch.gate = 0.12
    let custom = base.customized("会唱歌的小熊", patch: patch)
    #expect(custom.id != base.id && custom.art == base.art)
    let bytes = try JSONEncoder().encode([custom])
    let restored = try JSONDecoder().decode([Voice].self, from: bytes)
    #expect(restored == [custom])
    let saved = try #require(restored.first)
    let p = saved.patch.parameters(gain: 1.25)
    #expect(p.formant == -3.4 && p.nasal == 0.67 && p.breath == 0.16)
    #expect(p.growl == 0.32 && p.wobble == 0.51 && p.tail == -0.39)
    #expect(p.mix == 0.94 && p.gate == 0.12 && p.gain == 1.25)
    let bypass = saved.patch.parameters(gain: 0.75, enabled: false)
    #expect(bypass.mix == 0 && bypass.gate == 0 && bypass.gain == 0.75)
}

@Test func featuredCharactersKeepLegacyArtworkAndDistinctPatches() {
    let legacy = ["clean", "orbit", "bass", "chip", "byte", "trick", "wisp", "am",
                  "ufo", "luna", "wolf", "host"]
    #expect(Voice.bank.prefix(12).map(\.id) == legacy)
    #expect(Voice.bank.prefix(12).map(\.art) == Array(0..<12))
    #expect(Voice.featured.prefix(3).map(\.name) == ["熊二", "奶龙", "奶娃"])
    #expect(Voice.featured.map(\.art) == Array(12..<36) + Array(0..<12))
    #expect(Voice.featured.suffix(12).map(\.id) == legacy)
    for (index, voice) in Voice.bank.enumerated() {
        #expect(!Voice.bank.prefix(index).contains { $0.patch == voice.patch })
    }
}

@Test(arguments: [true, false])
func pitchContoursFlushDelayedVoiceWithoutExtendingBypass(useTail: Bool) throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = dir.appendingPathComponent("chime.wav")
    let output = dir.appendingPathComponent("tail.wav")
    try Pad.sound(0, gain: 0.8).write(to: source)
    let clean = try #require(Voice.bank.first { $0.id == "clean" })
    var patch = clean.patch
    if useTail { patch.tail = -0.75 } else { patch.wobble = 0.75 }
    // End the 48 kHz input while the chime is still ringing. With either contour,
    // the pitch shifter has pending audio even though pitch itself is zero.
    try Offline.render(from: source, to: output, params: patch.parameters(), limit: 0.1)
    try autoreleasepool {
        let file = try AVAudioFile(forReading: output)
        try #require(file.length > 4800 && file.length <= 9600)
        file.framePosition = 4800
        let tail = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 960))
        try file.read(into: tail)
        let data = try #require(tail.floatChannelData?[0])
        let audible = UnsafeBufferPointer(start: data, count: Int(tail.frameLength)).contains { abs($0) > 0.01 }
        #expect(audible)
    }
    try Offline.render(from: source, to: output, params: patch.parameters(enabled: false), limit: 0.1)
    let dry = try AVAudioFile(forReading: output)
    #expect(dry.length == 4800)
}

@Test func browseAndAuditionScripts() {
    #expect(Voice.bank.filter { $0.matches("Nai Long") }.map(\.name) == ["奶龙"])
    #expect(Voice.bank.filter { $0.matches("熊出没") }.map(\.name) == ["熊二", "熊大", "光头强"])
    #expect(Voice.bank.filter { $0.matches("萌娃") }.map(\.name) == ["奶娃"])
    #expect(Voice.bank.filter { $0.matches("xiong er") }.map(\.name) == ["熊二"])
    #expect(Voice.bank.filter { $0.matches("xingji lu ren") }.map(\.name) == ["星际旅人"])
    #expect(Voice.bank.filter { $0.matches("    ") }.count == Voice.bank.count)
    #expect(Set(Voice.bank.map { $0.performance.line }).count == Voice.bank.count)
    for voice in Voice.bank {
        #expect(voice.performance.line != Performance.comparison.line)
        #expect((135...230).contains(voice.performance.rate))
        #expect(!voice.performance.cue.isEmpty)
        if let ref = voice.performance.reference { #expect(ref.scheme == "https") }
    }
}


@Test func cartoonLinksLeadToEpisodePages() throws {
    let cartoon = Array(Voice.featured.prefix(12))
    for item in cartoon {
        if item.id == "naiwa" || item.id == "naiwa-frog" {
            #expect(item.performance.reference == nil)
            continue
        }
        let url = try #require(item.performance.reference)
        #expect(["tv.cctv.com", "www.bilibili.com", "hamivideo.hinet.net"].contains(url.host))
        if item.id == "xionger" || item.id == "xiongda" {
            #expect(url.path.contains("/2012/01/20/"))
        }
    }
    let wolf = try #require(cartoon.first(where: { $0.id == "huitailang" }))
    #expect(wolf.patch.pitch > 0 && wolf.patch.growl < 0.3)
    let sponge = try #require(cartoon.first(where: { $0.id == "haimianbaobao" }))
    #expect(sponge.patch.tail > 0 && sponge.patch.drive == 0)
    for (label, badge) in [("熊二 · 百度合成参考", "AI·合成"), ("奶龙 · 公开参考片段", "AI·待核"), ("本机对白选段", "AI")] {
        let v = try NeuralVoice(vector: Array(repeating: 0.1, count: 256), referenceHz: 165, source: label)
        #expect(v.badge == badge)
    }
}

@Test func adaptiveCharacterSettingsPreserveOffsetsAndOlderVoices() throws {
    for voice in Voice.bank {
        let base = voice.patch
        if voice.art < 12 {
            #expect(base.referenceHz == 0 && base.adapt == 0)
            continue
        }
        let hz = try #require(voice.performance.targetHz)
        #expect(abs(base.referenceHz * exp2(base.pitch / 12) - hz) < 0.01)
        #expect(base.adapt > 0 && base.adapt <= 1)
        var adjusted = base
        adjusted.pitch += 1
        let params = adjusted.parameters()
        #expect(params.referenceHz == base.referenceHz && params.pitch == base.pitch + 1)
        #expect(adjusted.parameters(enabled: false).adapt == 0)
        let saved = try JSONEncoder().encode(adjusted)
        #expect(try JSONDecoder().decode(Patch.self, from: saved) == adjusted)
    }
}
