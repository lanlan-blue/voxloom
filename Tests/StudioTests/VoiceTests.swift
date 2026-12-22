import AVFoundation
import Foundation
import StudioCore
import Testing
import VoxDSP

@Test func distinctVoices() throws {
    #expect(Voice.bank.count == 12)
    #expect(Set(Voice.bank.map(\.id)).count == Voice.bank.count)
    #expect(Set(Voice.bank.map(\.art)) == Set(0..<12))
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
