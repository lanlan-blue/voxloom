import Foundation
import VoxDSP

public struct Patch: Codable, Equatable, Sendable {
    public var pitch: Float = 0
    public var tone: Float = 0
    public var robot: Float = 0
    public var radio: Float = 0
    public var reverb: Float = 0
    public var echo: Float = 0
    public var drive: Float = 0
    public var mix: Float = 1
    public var gate: Float = 0

    public func parameters(gain: Float = 1, enabled: Bool = true) -> VLParams {
        VLParams(pitch: pitch, tone: tone, robot: robot, radio: radio,
                 reverb: reverb, echo: echo, drive: drive, mix: enabled ? mix : 0,
                 gain: gain, gate: enabled ? gate : 0)
    }
}

public struct Voice: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let subtitle: String
    public let art: Int
    public let patch: Patch

    public func customized(_ title: String, patch: Patch) -> Voice {
        Voice(id: UUID().uuidString, name: title, subtitle: "CUSTOM", art: art, patch: patch)
    }

    public static let bank: [Voice] = [
        Voice(id: "clean", name: "原声", subtitle: "CLEAN", art: 0, patch: Patch()),
        Voice(id: "orbit", name: "星际旅人", subtitle: "ORBIT", art: 1,
              patch: Patch(pitch: -3, tone: 0.22, robot: 0.19, radio: 0.24, reverb: 0.34, echo: 0.22)),
        Voice(id: "bass", name: "低音炮", subtitle: "LOW RIDER", art: 2,
              patch: Patch(pitch: -4, tone: -0.37, drive: 0.09)),
        Voice(id: "chip", name: "小黄叽", subtitle: "PEEP", art: 3,
              patch: Patch(pitch: 8, tone: 0.38, drive: 0.04)),
        Voice(id: "byte", name: "机械纪元", subtitle: "BYTE", art: 4,
              patch: Patch(tone: 0.26, robot: 0.91, reverb: 0.12, drive: 0.13)),
        Voice(id: "trick", name: "小恶魔", subtitle: "MISCHIEF", art: 5,
              patch: Patch(pitch: 4, tone: -0.13, robot: 0.12, reverb: 0.09, drive: 0.32)),
        Voice(id: "wisp", name: "幽灵回声", subtitle: "WISP", art: 6,
              patch: Patch(pitch: 2, tone: -0.23, reverb: 0.78, echo: 0.57, mix: 0.81)),
        Voice(id: "am", name: "复古电台", subtitle: "AM RADIO", art: 7,
              patch: Patch(tone: 0.12, radio: 1, drive: 0.06, gate: 0.15)),
        Voice(id: "ufo", name: "外星来客", subtitle: "UFO", art: 8,
              patch: Patch(pitch: 6, tone: 0.51, robot: 0.61, radio: 0.2, echo: 0.33)),
        Voice(id: "luna", name: "月光精灵", subtitle: "LUNA", art: 9,
              patch: Patch(pitch: 3, tone: 0.34, reverb: 0.43, echo: 0.08)),
        Voice(id: "wolf", name: "暗夜领主", subtitle: "MIDNIGHT", art: 10,
              patch: Patch(pitch: -8, tone: -0.17, robot: 0.23, reverb: 0.47, drive: 0.25)),
        Voice(id: "host", name: "元气主播", subtitle: "ON AIR", art: 11,
              patch: Patch(pitch: 1, tone: 0.28, reverb: 0.08, drive: 0.11, gate: 0.24))
    ]
}

public enum Pad {
    public static let names = ["星光", "过关", "激光", "鼓点", "气泡", "失误"]

    public static func sound(_ index: Int, gain: Float) throws -> Data {
        let rate = 48000
        guard names.indices.contains(index), let processor = vl_create(Double(rate)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        defer { vl_destroy(processor) }
        var samples = [Float](repeating: 0, count: rate * 2)
        vl_trigger(processor, Int32(index))
        vl_process(processor, nil, &samples, Int32(samples.count), Patch().parameters(gain: gain))
        // A short PCM preview held in memory. No audio device is opened here.
        var data = Data()
        func marker(_ text: String) { data.append(contentsOf: text.utf8) }
        func put<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        marker("RIFF"); put(UInt32(36 + samples.count * 2)); marker("WAVEfmt ")
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate * 2))
        put(UInt16(2)); put(UInt16(16)); marker("data"); put(UInt32(samples.count * 2))
        let pcm = samples.map { Int16(clamping: Int($0 * 32767)).littleEndian }
        pcm.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}
