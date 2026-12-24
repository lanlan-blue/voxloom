import Foundation
import CVoiceAI
import CryptoKit

public struct NeuralError: LocalizedError {
    public let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// A local profile has no source audio, URL or file path attached.
public struct NeuralVoice: Codable, Sendable, Equatable {
    public let vector: [Float]
    public let referenceHz: Float
    public let source: String
    public let training: VoiceTraining?
    public let rvcRole: String?
    public let codecRole: String?
    public var workerRole: String? { rvcRole ?? codecRole }
    public var engineName: String {
        if codecRole != nil { return "BiCodec" }
        return rvcRole == nil ? "MeanVC2" : "RVC v2"
    }
    // An optional flag keeps older bindings and card data intact during A/B.
    public var bypassTuning: Bool?

    /// A locally installed RVC model supplies its own identity, with no
    /// synthetic prompt or placeholder MeanVC2 speaker embedding.
    public static func localRVC(for role: String) -> NeuralVoice? {
        guard RVCWorker.installed(role: role) else { return nil }
        let label = role == "labixiaoxin" ? "RVC v2 · 日版候选，演员待核" : "RVC v2 · 配音版本待核"
        var voice = try? NeuralVoice(vector: [], referenceHz: 0, source: label,
                                     training: nil, rvcRole: role)
        if RVCWorker.hasProjection(role: role) { voice?.bypassTuning = false }
        return voice
    }
    public static func localCodec(for role: String) -> NeuralVoice? {
        guard RVCWorker.installed(role: role, backend: .codec) else { return nil }
        var voice = try? NeuralVoice(vector: [], referenceHz: 0, source: "Spark 音色 · 配音版本待核",
                                     training: nil, codecRole: role)
        if RVCWorker.hasProjection(role: role, backend: .codec) { voice?.bypassTuning = false }
        return voice
    }
    private let memory40, memory120: GTMMemory?

    func memory(for mode: NeuralMode) -> [Float]? {
        guard bypassTuning != true else { return nil }
        return (mode == .conversation ? memory40 : memory120)?.values
    }

    /// Optional post-processing, stored separately from the embedding. An
    /// existing binding or an ordinary import keeps its original sound.
    public enum Style: String, Codable, Sendable {
        case xiongda, xionger
    }
    public var style: Style?
    /// A model badge describes the processing path, never the provenance
    /// of the sample. Make the older demo profiles explicit on their cards.
    public var badge: String {
        if codecRole != nil { return "VC·待核" }
        if rvcRole != nil { return rvcRole == "labixiaoxin" ? "RVC·日版" : "RVC·待核" }
        if training != nil { return bypassTuning == true ? "AI·原模" : "AI·微调" }
        if source.contains("合成") { return "AI·合成" }
        if source.contains("待核") || source == "奶龙 · 公开参考片段" { return "AI·待核" }
        return "AI"
    }

    public var valid: Bool {
        if let workerRole {
            guard rvcRole == nil || codecRole == nil else { return false }
            let backend: RVCWorker.Backend = codecRole == nil ? .rvc : .codec
            return backend.accepts(workerRole) &&
                vector.isEmpty && referenceHz == 0 && training == nil &&
                memory40 == nil && memory120 == nil && style == nil
        }
        guard vector.count == 256, referenceHz.isFinite else { return false }
        let power = vector.reduce(Float(0)) { $0 + $1 * $1 }
        if let training {
            let norm = power.squareRoot()
            return training.valid && memory40 != nil && memory120 != nil &&
                (50...750).contains(referenceHz) && norm > 0.1 && norm < 16
        }
        return memory40 == nil && memory120 == nil && power > 0.0001 && power < 10000
    }

    public init(vector: [Float], referenceHz: Float, source: String) throws {
        try self.init(vector: vector, referenceHz: referenceHz, source: source, training: nil)
    }

    init(vector: [Float], referenceHz: Float, source: String, training: VoiceTraining?,
         memory40: GTMMemory? = nil, memory120: GTMMemory? = nil, rvcRole: String? = nil,
         codecRole: String? = nil) throws {
        self.codecRole = codecRole
        self.rvcRole = rvcRole
        self.vector = vector
        self.referenceHz = referenceHz
        self.source = source
        self.training = training
        self.memory40 = memory40
        self.memory120 = memory120
        if !valid { throw NeuralError("音色特征损坏，请重新导入。") }
    }

    public func tuning(for mode: NeuralMode) -> Patch {
        // Follow the converted voice conservatively. Large fixed resampling
        // and throat filters can erase the identity the model just produced.
        let call = mode == .conversation
        switch style {
        case .xionger:
            return Patch(tone: -0.04, nasal: call ? 0.35 : 0.30, growl: 0.045, tail: 0.45)
                .following(referenceHz, strength: 0.58)
        case .xiongda:
            return Patch(tone: 0.04, drive: 0.025, growl: call ? 0.12 : 0.09, tail: -0.20)
                .following(referenceHz, strength: 0.48)
        case nil: break
        }
        if training != nil || workerRole != nil { return Patch() }
        // Pre-3.1 bindings don't carry a separate style field.
        switch source {
        case "熊二 · 公开合成试听":
            return Patch(tone: -0.05, nasal: 0.22, growl: 0.065).following(referenceHz, strength: 0.50)
        case "奶龙 · 公开参考片段":
            return Patch(pitch: 2, tone: -0.07, formant: -0.8, nasal: 0.18, wobble: 0.20)
                .following(referenceHz, strength: 0.72)
        case "奶娃 · 公开合成试听":
            return Patch(pitch: 1, tone: -0.04, formant: -0.3, breath: 0.06)
                .following(referenceHz, strength: 0.68)
        default: return Patch().following(referenceHz, strength: 0)
        }
    }
}

public struct NeuralFiles: Sendable {
    public let runtime, models, directory: URL
    public var encoder: URL { directory.appendingPathComponent("speaker.int8.onnx") }
    private var profiles: URL { directory.appendingPathComponent("voices.json") }
    public static let encoderAddress = URL(string: "https://huggingface.co/kiarina/MeanVC2-ONNX/resolve/2db97430c6e315a819daa30e255e14615205a3d1/speaker/speaker.int8.onnx")!
    public static let encoderBytes = 387106790

    public init(runtime: URL, models: URL, directory: URL) {
        self.runtime = runtime
        self.models = models
        self.directory = directory
    }

    public static var current: NeuralFiles {
        let home = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VoxLoom/VoiceAI", isDirectory: true)
        #if DEBUG
        if Bundle.main.bundleURL.pathExtension != "app" {
            let cache = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent(".build/ai", isDirectory: true)
            return NeuralFiles(runtime: cache.appendingPathComponent("onnxruntime-osx-universal2-1.23.2/lib/libonnxruntime.1.23.2.dylib"),
                               models: cache.appendingPathComponent("onnx"), directory: home)
        }
        #endif
        let contents = Bundle.main.bundleURL.appendingPathComponent("Contents")
        return NeuralFiles(runtime: contents.appendingPathComponent("Frameworks/libonnxruntime.dylib"),
                           models: contents.appendingPathComponent("Resources/MeanVC2"), directory: home)
    }

    public func read() throws -> [String: NeuralVoice] {
        guard FileManager.default.fileExists(atPath: profiles.path) else { return [:] }
        let result = try JSONDecoder().decode([String: NeuralVoice].self, from: Data(contentsOf: profiles))
        if !result.values.allSatisfy(\.valid) { throw NeuralError("已存音色损坏，请检查 voices.json。") }
        return result
    }

    /// Unverified local references are opt-in. They never override the
    /// user's saved voice, enable a worker or include any trained layers.
    public func candidate(for role: String) -> NeuralVoice? {
        guard Voice.bank.contains(where: { $0.id == role }) else { return nil }
        let path = directory.appendingPathComponent("Candidates/\(role).json")
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? NSNumber, (1...16384).contains(size.intValue),
              let data = try? Data(contentsOf: path),
              let v = try? JSONDecoder().decode(NeuralVoice.self, from: data),
              v.valid, v.workerRole == nil, v.training == nil, v.style == nil,
              v.bypassTuning == nil, v.source.count <= 20, v.source.hasSuffix("来源待核"),
              (50...750).contains(v.referenceHz) else { return nil }
        return v
    }

    private func prepare() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    public func write(_ voices: [String: NeuralVoice]) throws {
        try prepare()
        guard voices.values.allSatisfy(\.valid) else { throw NeuralError("无法保存损坏的音色。") }
        try JSONEncoder().encode(voices).write(to: profiles, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: profiles.path)
    }

    public var hasEncoder: Bool {
        (try? encoder.resourceValues(forKeys: [.fileSizeKey]).fileSize) == Self.encoderBytes
    }

    private func verify(_ url: URL) throws {
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        guard bytes.count == Self.encoderBytes,
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() ==
              "ccd31b45eb2162937b94921d6e64fdd2cf5bf77193ad6f738e85f06a914a95ca"
        else { throw NeuralError("声线提取模型校验失败，请重新下载。") }
    }

    public func installEncoder(from url: URL) throws {
        try prepare()
        try verify(url)
        try Task.checkCancellation()
        let stage = directory.appendingPathComponent(".speaker-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: stage) }
        try FileManager.default.copyItem(at: url, to: stage)
        if rename(stage.path, encoder.path) != 0 { throw CocoaError(.fileWriteUnknown) }
    }

    public func downloadEncoder() async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (tmp, response) = try await session.download(from: Self.encoderAddress)
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw NeuralError("无法下载声线提取模型。") }
        try installEncoder(from: tmp)
    }

    /// Decode locally and use only the first eight seconds. This model is not
    /// present in a microphone session, only while registering a reference.
    public func register(audio: URL, label: String = "本机录音") throws -> NeuralVoice {
        let hz = try VoiceMatch.registrationPitch(audio)
        let x = try VoiceMatch.decode(audio, label: "参考音频", rate: 16000, seconds: 8, highpass: false)
        guard x.count >= 32000 else { throw NeuralError("至少需要 2 秒清晰说话声，推荐 5–8 秒。") }
        try verify(encoder)
        try Task.checkCancellation()
        var values = [Float](repeating: 0, count: 256)
        var error = [CChar](repeating: 0, count: 512)
        guard vlai_embed(runtime.path, encoder.path, x, Int32(x.count), &values, &error) != 0
        else { throw NeuralError(String(cString: error)) }
        return try NeuralVoice(vector: values, referenceHz: hz, source: label)
    }
}

/// The two checkpoints share the speaker encoder and the 40 ms IO clock.
public enum NeuralMode: Int, CaseIterable, Sendable {
    case conversation = 40
    case quality = 120

    public var name: String { self == .conversation ? "通话优先" : "音质优先" }
}

/// One consumer per stream. All mutable neural context stays on its worker.
public final class NeuralEngine {
    private let native: OpaquePointer?
    private let localWorker: RVCWorker?
    private let mode: NeuralMode
    public let blockFrames: Int
    public var delayFrames: Int { localWorker?.delayFrames ?? Int(vlai_delay(native)) }

    public func cancel() { localWorker?.cancel() }

    public init(voice: NeuralVoice, rate: Double, mode: NeuralMode = .quality, files: NeuralFiles = .current) throws {
        guard voice.valid, (8000...192000).contains(rate) else { throw NeuralError("音色或设备采样率无效。") }
        self.mode = mode
        if let role = voice.workerRole {
            let worker = try RVCWorker(role: role, rate: rate, tuned: voice.bypassTuning == false,
                                       backend: voice.codecRole == nil ? .rvc : .codec)
            native = nil
            localWorker = worker
            blockFrames = worker.blockFrames
            return
        }
        localWorker = nil
        blockFrames = Int((rate*0.04).rounded())
        var error = [CChar](repeating: 0, count: 512)
        let ptr: OpaquePointer?
        if let memory = voice.memory(for: mode) {
            ptr = vlai_open_with_memory(files.runtime.path, files.models.path, Int32(blockFrames),
                                        voice.vector, Int32(mode.rawValue), memory, &error)
        } else {
            ptr = vlai_open_mode(files.runtime.path, files.models.path, Int32(blockFrames),
                                 voice.vector, Int32(mode.rawValue), &error)
        }
        guard let ptr else { throw NeuralError(String(cString: error)) }
        native = ptr
    }

    deinit { if let native { vlai_close(native) } }

    /// Must run on the same worker as process, never the main/audio threads.
    public func retarget(_ voice: NeuralVoice) throws {
        guard let native, voice.workerRole == nil else { throw NeuralError("切换独立模型前请先停麦。") }
        guard voice.valid else { throw NeuralError("音色特征无效，请重新导入。") }
        var error = [CChar](repeating: 0, count: 512)
        let result: Int32
        if let memory = voice.memory(for: mode) {
            result = vlai_retarget_tuned(native, voice.vector, memory, &error)
        } else {
            result = vlai_retarget(native, voice.vector, &error)
        }
        guard result != 0 else { throw NeuralError(String(cString: error)) }
    }

    public func process(_ input: [Float]) throws -> [Float] {
        guard input.count == blockFrames else { throw NeuralError("麦克风采样率发生变化，请重新启动变声。") }
        if let localWorker { return try localWorker.process(input) }
        var output = [Float](repeating: 0, count: blockFrames)
        var error = [CChar](repeating: 0, count: 512)
        guard vlai_process(native, input, &output, &error) != 0 else { throw NeuralError(String(cString: error)) }
        return output
    }
}
