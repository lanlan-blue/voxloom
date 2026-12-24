import Foundation
import CVoiceAI

/// The trainer reports held-out mel MAE before and after optimization.
public struct VoiceTraining: Codable, Equatable, Sendable {
    public let train, validation, test, steps: Int
    public let seconds, baseline, loss: Double
    public let qualitySteps: Int
    public let qualityBaseline, qualityLoss: Double

    var valid: Bool {
        train >= 8 && validation >= 2 && test >= 2 && steps > 0 &&
        max(train, validation, test) <= Int.max / 3 &&
        seconds.isFinite && seconds > 0 &&
        baseline.isFinite && loss.isFinite && loss > 0 && loss < baseline &&
        qualitySteps > 0 && qualityBaseline.isFinite && qualityLoss.isFinite &&
        qualityLoss > 0 && qualityLoss < qualityBaseline
    }

    public var total: Int { valid ? train + validation + test : 0 }
}

/// A frozen speaker's fine-tuned GTM output. The wire format is base64
/// little-endian float32. Keep an aligned native copy for the inference worker.
struct GTMMemory: Codable, Equatable, Sendable {
    let values: [Float]

    init(from decoder: Decoder) throws {
        let data = try decoder.singleValueContainer().decode(Data.self)
        guard data.count == 65_536 else { throw NeuralError("微调音卡的音色记忆长度有误。") }
        values = data.withUnsafeBytes { bytes in
            stride(from: 0, to: data.count, by: 4).map { offset in
                let bits = bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                return Float(bitPattern: UInt32(littleEndian: bits))
            }
        }
        guard vlai_valid_memory(values, Int32(values.count)) != 0 else {
            throw NeuralError("微调音卡的音色记忆无效。")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        let data = values.map { $0.bitPattern.littleEndian }.withUnsafeBytes { Data($0) }
        try container.encode(data)
    }
}

private struct TrainedCard: Decodable {
    let format, role: String
    let vector: [Float]
    let referenceHz: Float
    let training: VoiceTraining
    let memory40, memory120: GTMMemory
}

extension NeuralVoice {
    /// Parse once for preview. Binding the returned profile never reopens the file.
    public static func trainedCard(at url: URL, for role: String) throws -> NeuralVoice {
        guard url.isFileURL, url.pathExtension.lowercased() == "voxvoice",
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw NeuralError("请选择本机的 .voxvoice 音卡文件。") }

        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = 256 * 1024
        let data = try file.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw NeuralError("音卡不能超过 256 KB。") }
        guard !data.contains(0), String(data: data, encoding: .utf8) != nil,
              let card = try? JSONDecoder().decode(TrainedCard.self, from: data),
              card.format == "voxloom.meanvc2.v1"
        else { throw NeuralError("音卡内容无效。请选择包含通话和音质两档微调参数的织声 MeanVC2 v1 音卡。") }
        guard !role.isEmpty, card.role == role else {
            throw NeuralError("音卡与当前角色不匹配，请先切换到对应角色。")
        }
        guard card.training.valid else {
            throw NeuralError("请检查微调记录。至少需要 8 段训练、2 段验证和 2 段测试对白，两档测试误差均须降低。")
        }
        return try NeuralVoice(vector: card.vector, referenceHz: card.referenceHz,
                               source: "本机微调 · \(card.training.total) 段对白", training: card.training,
                               memory40: card.memory40, memory120: card.memory120)
    }
}
