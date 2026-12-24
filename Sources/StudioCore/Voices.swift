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

    public var formant: Float = 0
    public var nasal: Float = 0
    public var breath: Float = 0
    public var growl: Float = 0
    public var wobble: Float = 0
    public var tail: Float = 0
    public var referenceHz: Float = 0
    public var adapt: Float = 0

    /// Anchor once, so a later slider change is an intentional transposition.
    func following(_ goal: Float, strength: Float) -> Patch {
        guard (65...580).contains(goal) else { return self }
        var p = self
        p.referenceHz = goal * exp2(-pitch / 12)
        p.adapt = strength
        return p
    }

    public func parameters(gain: Float = 1, enabled: Bool = true) -> VLParams {
        VLParams(pitch: pitch, tone: tone, robot: robot, radio: radio,
                 reverb: reverb, echo: echo, drive: drive, mix: enabled ? mix : 0,
                 gain: gain, gate: enabled ? gate : 0,
                 formant: formant, nasal: nasal, breath: breath, growl: growl, wobble: wobble, tail: tail,
                 referenceHz: referenceHz, adapt: enabled ? adapt : 0)
    }
}

extension Patch {
    /// Presets saved by 1.x have no character controls. Keep their original sound.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        pitch = try container.decode(Float.self, forKey: .pitch)
        tone = try container.decode(Float.self, forKey: .tone)
        robot = try container.decode(Float.self, forKey: .robot)
        radio = try container.decode(Float.self, forKey: .radio)
        reverb = try container.decode(Float.self, forKey: .reverb)
        echo = try container.decode(Float.self, forKey: .echo)
        drive = try container.decode(Float.self, forKey: .drive)
        mix = try container.decode(Float.self, forKey: .mix)
        gate = try container.decode(Float.self, forKey: .gate)
        formant = try container.decodeIfPresent(Float.self, forKey: .formant) ?? 0
        nasal = try container.decodeIfPresent(Float.self, forKey: .nasal) ?? 0
        breath = try container.decodeIfPresent(Float.self, forKey: .breath) ?? 0
        growl = try container.decodeIfPresent(Float.self, forKey: .growl) ?? 0
        wobble = try container.decodeIfPresent(Float.self, forKey: .wobble) ?? 0
        tail = try container.decodeIfPresent(Float.self, forKey: .tail) ?? 0
        referenceHz = try container.decodeIfPresent(Float.self, forKey: .referenceHz) ?? 0
        adapt = try container.decodeIfPresent(Float.self, forKey: .adapt) ?? 0
    }

    public init(match: MatchReport) {
        self.init()
        pitch = (match.pitch * 10).rounded() / 10
        tone = match.tone
        formant = (match.formant * 10).rounded() / 10
        nasal = match.nasal
        breath = match.breath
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
              patch: Patch(pitch: 1, tone: 0.28, reverb: 0.08, drive: 0.11, gate: 0.24)),

        // Cartoon impressions. Art indices also identify the base artwork of custom presets.
        Voice(id: "xionger", name: "熊二", subtitle: "憨厚鼻音", art: 12,
              patch: Patch(pitch: 3.6, tone: -0.23, drive: 0.08, formant: -4.3, nasal: 0.68, breath: 0.03, growl: 0.17, wobble: 0.31, tail: 0.82)),
        Voice(id: "nailong", name: "奶龙", subtitle: "圆润弹跳", art: 13,
              patch: Patch(pitch: 8.7, tone: -0.32, formant: -5.1, nasal: 0.45, breath: 0.12, wobble: 0.82)),
        Voice(id: "naiwa", name: "奶娃", subtitle: "软糯童声", art: 14,
              patch: Patch(pitch: 7.3, tone: -0.13, formant: 0.8, nasal: 0.10, breath: 0.32, wobble: 0.43)),
        Voice(id: "naiwa-frog", name: "奶蛙", subtitle: "挤嗓颤音", art: 15,
              patch: Patch(pitch: 5.2, tone: 0.18, drive: 0.09, formant: -2.6, nasal: 0.90, growl: 0.36, wobble: 0.95)),
        Voice(id: "xiongda", name: "熊大", subtitle: "厚实胸腔", art: 16,
              patch: Patch(pitch: -3.2, tone: -0.27, drive: 0.14, formant: -1.8, nasal: 0.17, growl: 0.31, wobble: 0.08, tail: -0.36)),
        Voice(id: "guangtouqiang", name: "光头强", subtitle: "急促沙嗓", art: 17,
              patch: Patch(pitch: 0.6, tone: 0.32, drive: 0.21, formant: 1.4, nasal: 0.55, breath: 0.12, growl: 0.42, wobble: 0.42)),
        Voice(id: "lanyangyang", name: "懒羊羊", subtitle: "慵懒绵音", art: 18,
              patch: Patch(pitch: 4.9, tone: -0.35, formant: -1.8, nasal: 0.33, breath: 0.44, wobble: 0.27)),
        Voice(id: "huitailang", name: "灰太狼", subtitle: "狡黠狼腔", art: 19,
              patch: Patch(pitch: 1.3, tone: 0.09, drive: 0.085, formant: -1.3, nasal: 0.32, growl: 0.19, wobble: 0.26, tail: 0.17)),
        Voice(id: "labixiaoxin", name: "蜡笔小新", subtitle: "低鼻拖腔", art: 20,
              patch: Patch(pitch: -0.7, tone: -0.36, formant: -3.7, nasal: 0.94, breath: 0.05, wobble: 0.32)),
        Voice(id: "paidaxing", name: "派大星", subtitle: "呆萌低腔", art: 21,
              patch: Patch(pitch: -5.4, tone: -0.32, formant: -2.4, nasal: 0.32, breath: 0.19, growl: 0.14, wobble: 0.45)),
        Voice(id: "haimianbaobao", name: "海绵宝宝", subtitle: "明亮高腔", art: 22,
              patch: Patch(pitch: 5.6, tone: 0.21, formant: -1.7, nasal: 0.43, breath: 0.06, wobble: 0.29, tail: 0.53)),
        Voice(id: "sunwukong", name: "孙悟空", subtitle: "清脆猴腔", art: 23,
              patch: Patch(pitch: 5.6, tone: 0.2, reverb: 0.06, drive: 0.14, formant: -1.2, nasal: 0.60, growl: 0.26, wobble: 0.57)),

        Voice(id: "taoqishaonv", name: "桃气少女", subtitle: "清甜明亮", art: 24,
              patch: Patch(pitch: 4.3, tone: 0.26, formant: -0.7, nasal: 0.15, breath: 0.14, wobble: 0.34)),
        Voice(id: "yuanqizhengtai", name: "元气正太", subtitle: "活泼少年", art: 25,
              patch: Patch(pitch: 3.8, tone: 0.29, formant: 1.5, nasal: 0.26, wobble: 0.42)),
        Voice(id: "wenrouxuejie", name: "温柔学姐", subtitle: "轻柔耳语", art: 26,
              patch: Patch(pitch: 2.6, tone: -0.2, reverb: 0.04, formant: 0.7, breath: 0.48, wobble: 0.12)),
        Voice(id: "qinglengyujie", name: "清冷御姐", subtitle: "冷静利落", art: 27,
              patch: Patch(pitch: 0.2, tone: 0.17, formant: 0.9, nasal: 0.08, breath: 0.24)),
        Voice(id: "yangguangxuezhang", name: "阳光学长", subtitle: "清朗少年", art: 28,
              patch: Patch(pitch: -2.7, tone: 0.2, formant: 2.2, nasal: 0.11, breath: 0.08, wobble: 0.24)),
        Voice(id: "aojiaobazong", name: "傲娇霸总", subtitle: "冷淡低音", art: 29,
              patch: Patch(pitch: -6.3, tone: -0.14, drive: 0.07, formant: 2.3, growl: 0.15)),
        Voice(id: "cixingdashu", name: "磁性大叔", subtitle: "温暖浑厚", art: 30,
              patch: Patch(pitch: -4.7, tone: -0.31, drive: 0.11, formant: 0.8, breath: 0.18, growl: 0.30)),
        Voice(id: "dichenqipao", name: "低沉气泡", subtitle: "颗粒低音", art: 31,
              patch: Patch(pitch: -6.8, tone: -0.23, drive: 0.16, formant: 1.7, breath: 0.33, growl: 0.76, wobble: 0.08)),
        Voice(id: "gushiyeye", name: "故事爷爷", subtitle: "沉缓微颤", art: 32,
              patch: Patch(pitch: -3.9, tone: -0.17, formant: 1.3, nasal: 0.26, breath: 0.54, growl: 0.36, wobble: 0.37)),
        Voice(id: "laokenainai", name: "唠嗑奶奶", subtitle: "亲切沙音", art: 33,
              patch: Patch(pitch: 1.8, tone: -0.12, formant: 0.6, nasal: 0.46, breath: 0.38, growl: 0.19, wobble: 0.47)),
        Voice(id: "jingqiangzhanggui", name: "京腔掌柜", subtitle: "响亮俏皮", art: 34,
              patch: Patch(pitch: -1.8, tone: 0.27, drive: 0.12, formant: 1.6, nasal: 0.44, growl: 0.15, wobble: 0.58)),
        Voice(id: "wulinxiake", name: "武林侠客", subtitle: "清越回响", art: 35,
              patch: Patch(pitch: -3.5, tone: 0.09, reverb: 0.2, echo: 0.04, formant: 2.1, breath: 0.11, growl: 0.11, wobble: 0.13))
    ].map { voice in
        guard let goal = voice.performance.targetHz else { return voice }
        return Voice(id: voice.id, name: voice.name, subtitle: voice.subtitle, art: voice.art,
                     patch: voice.patch.following(goal, strength: 0.88))
    }

    public static let featured: [Voice] = Array(bank.dropFirst(12)) + Array(bank.prefix(12))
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
