import SwiftUI
import AVFoundation
import AudioKitCore
import StudioCore
import UniformTypeIdentifiers
import VoxDSP

enum SectionTab: String, CaseIterable {
    case voices = "变声器", pads = "音效板", files = "文件变声"
    var icon: String {
        switch self { case .voices: "waveform"; case .pads: "square.grid.2x2.fill"; case .files: "doc.badge.arrow.up" }
    }
}

enum Filter: String, CaseIterable { case all = "全部", cartoon = "动漫", people = "人声", effects = "经典", liked = "收藏", mine = "自定义" }
enum Panel: String, Identifiable { case routing, shortcuts, save, match, neural, sample; var id: String { rawValue } }
enum Audition: String, CaseIterable { case line = "系统朗读", compare = "同句对比", local = "我的音频" }
enum Listen: Equatable { case demo, file(Bool), pad(Int), excerpt(URL, Double, Double) }

struct Notice: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    var permission = false
}

@MainActor
final class Studio: ObservableObject {
    @Published var tab = SectionTab.voices
    @Published var filter = Filter.all { didSet { page = 0 } }
    @Published var search = "" { didSet { page = 0 } }
    @Published var page = 0
    @Published var audition = Audition.line { didSet { if playback == .demo { stopPlayback() } } }
    @Published var auditionFile: URL?
    @Published var adjustment: Float?

    static func correction(_ hz: Float) -> Float {
        min(5, max(-5, (120 * log2(190 / hz)).rounded() / 10))
    }
    func preset(_ item: Voice) -> Patch {
        if let ai = ai(for: item), item.subtitle != "CUSTOM" { return ai.tuning(for: aiMode) }
        var current = item.patch
        if let adjustment, item.art >= 12, item.subtitle != "CUSTOM" {
            let pitch = min(12, max(-12, current.pitch + adjustment))
            current.formant = min(6, max(-6, current.formant - (pitch - current.pitch) * 0.5))
            current.pitch = pitch
            // Explicit user calibration replaces automatic adaptation.
            current.adapt = 0
            current.referenceHz = 0
        }
        return current
    }
    @Published private(set) var profiles: [String: NeuralVoice] = [:]
    @Published private var disabledAI = Set(UserDefaults.standard.stringArray(forKey: "disabledAI") ?? []) {
        didSet { UserDefaults.standard.set(Array(disabledAI), forKey: "disabledAI") }
    }
    @Published private(set) var latencyMS = 0
    private var neuralSession: NeuralSession?
    @Published private(set) var aiMode = NeuralMode(rawValue: UserDefaults.standard.integer(forKey: "neuralMode"))
        ?? .conversation

    func setAIMode(_ next: NeuralMode) {
        guard !pending, !active, next != aiMode else { return }
        stopPlayback()
        let followsPreset = patch == preset(voice)
        aiMode = next
        if followsPreset { patch = preset(voice) }
        UserDefaults.standard.set(next.rawValue, forKey: "neuralMode")
    }

    var neural: NeuralVoice? { ai(for: voice) }
    // Installed models live outside voices.json. Explicit user bindings
    // take precedence until the user explicitly selects another source.
    @Published private var installedModels = [String: NeuralVoice]()
    private var candidates = [String: NeuralVoice]()
    @Published private var useAlternative = Set(UserDefaults.standard.stringArray(forKey: "alternativeVoices") ?? []) {
        didSet { UserDefaults.standard.set(Array(useAlternative), forKey: "alternativeVoices") }
    }

    var alternative: NeuralVoice? {
        if profiles[voice.id] != nil, let model = installedModels[voice.id] { return model }
        return candidates[voice.id]
    }
    var alternativeSelected: Bool { alternative != nil && useAlternative.contains(voice.id) }

    func binding(for item: Voice) -> NeuralVoice? {
        if useAlternative.contains(item.id) {
            if profiles[item.id] != nil, let model = installedModels[item.id] { return model }
            if let candidate = candidates[item.id] { return candidate }
        }
        return profiles[item.id] ?? installedModels[item.id]
    }

    func chooseAlternative(_ on: Bool) {
        guard !active && !pending, alternative != nil else { return }
        stopPlayback()
        if on { useAlternative.insert(voice.id) } else { useAlternative.remove(voice.id) }
        useAI(true)
    }
    func ai(for item: Voice) -> NeuralVoice? { disabledAI.contains(item.id) ? nil : binding(for: item) }

    func linkAI(_ profile: NeuralVoice?, to item: Voice) throws {
        guard !active, !pending else { throw AudioError.recordingActive }
        var next = profiles
        next[item.id] = profile
        try NeuralFiles.current.write(next)
        profiles = next
        useAlternative.remove(item.id)
        if profile == nil && installedModels[item.id] != nil { disabledAI.insert(item.id) }
        else { disabledAI.remove(item.id) }
        if item.id == voice.id { patch = preset(voice); enabled = true }
    }

    func switchTuning(_ profile: NeuralVoice, for item: Voice) throws {
        guard !active, !pending else { throw AudioError.recordingActive }
        guard profile.training != nil, profiles[item.id]?.training != nil else { return }
        stopPlayback()
        var next = profiles
        next[item.id] = profile
        try NeuralFiles.current.write(next)
        profiles = next
    }

    func useStreamTuning(_ on: Bool) {
        let role = voice.id
        guard !active && !pending, neural?.workerRole == role, installedModels[role]?.bypassTuning != nil else { return }
        stopPlayback()
        installedModels[role]?.bypassTuning = !on
        UserDefaults.standard.set(!on, forKey: "streamBypass." + role)
    }

    func useAI(_ on: Bool) {
        guard !active && !pending else { return }
        if on { disabledAI.remove(voice.id) } else { disabledAI.insert(voice.id) }
        patch = preset(voice)
        enabled = true
    }

    @Published var panel: Panel?
    @Published var notice: Notice?
    @Published var voice = Voice.featured[0]
    @Published var patch = Voice.featured[0].patch { didSet { changed() } }
    @Published var enabled = true { didSet { changed() } }
    @Published var gain: Float = 1 { didSet { changed() } }
    @Published var favorites = Set(UserDefaults.standard.stringArray(forKey: "likes") ?? []) {
        didSet { UserDefaults.standard.set(Array(favorites), forKey: "likes") }
    }
    @Published var custom: [Voice] = {
        guard let data = UserDefaults.standard.data(forKey: "voices"),
              let voices = try? JSONDecoder().decode([Voice].self, from: data) else { return [] }
        return voices
    }() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(custom), forKey: "voices") }
    }
    @Published var devices = [SoundDevice]()
    @Published var micID = ""
    @Published var cableID = ""
    @Published var monitorID = ""
    @Published var monitoring = false
    @Published var active = false
    @Published var pending = false
    @Published var recording: Date?
    @Published var inputMeter: Float = 0
    @Published var outputMeter: Float = 0
    @Published var playback: Listen?
    @Published var preparing = false
    @Published var progress: Double = 0
    @Published var file: URL?
    @Published var duration = 0.0
    @Published var exporting = false
    @Published var saved: URL?
    @Published var pulse: Int?
    @Published var monitorWarning = false

    var listed: [Voice] {
        let pool: [Voice]
        switch filter {
        case .all: pool = Voice.featured + custom
        case .cartoon: pool = Voice.bank.filter { (12..<24).contains($0.art) }
        case .people: pool = Voice.bank.filter { $0.art >= 24 }
        case .effects: pool = Array(Voice.bank.prefix(12))
        case .liked: pool = (Voice.featured + custom).filter { favorites.contains($0.id) }
        case .mine: pool = custom
        }
        return search.isEmpty ? pool : pool.filter { $0.matches(search) }
    }
    static let pageSize = 12
    func reveal(_ item: Voice) {
        if !listed.contains(item) { search = ""; filter = .all }
        page = (listed.firstIndex(of: item) ?? 0) / Studio.pageSize
    }
    var params: VLParams { patch.parameters(gain: gain, enabled: enabled) }
    var inputs: [SoundDevice] { devices.filter { $0.hasInput && !$0.isVirtual } }
    var outputs: [SoundDevice] { devices.filter { $0.hasOutput && $0.isVirtual && $0.hasInput } }
    var monitors: [SoundDevice] { devices.filter { $0.hasOutput && !$0.isVirtual } }
    var input: SoundDevice? { inputs.first { $0.uid == micID } }
    var cable: SoundDevice? { outputs.first { $0.uid == cableID } }
    var monitor: SoundDevice? { monitors.first { $0.uid == monitorID } }

    private let live = LiveAudio()
    private var player: AVAudioPlayer?
    private var previewDevice: SoundDevice?
    private var ticks = 0
    private var launchID = UUID()
    private var previewTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var sequence = 0
    private var releasePad: Task<Void, Never>?
    private var recorded: URL?
    private var scratch: URL { FileManager.default.temporaryDirectory.appendingPathComponent("voxloom-\(session)") }
    private let session = UUID().uuidString

    init() {
        refresh()
        do {
            profiles = try NeuralFiles.current.read()
            for role in RVCWorker.roles {
                var profile = NeuralVoice.localRVC(for: role) ?? NeuralVoice.localCodec(for: role)
                if profile?.bypassTuning != nil {
                    profile?.bypassTuning = UserDefaults.standard.bool(forKey: "streamBypass." + role)
                }
                installedModels[role] = profile
                if profile == nil { candidates[role] = NeuralFiles.current.candidate(for: role) }
            }
            patch = preset(voice)
        } catch { report(error) }
    }

    func prepare() {
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    func refresh() {
        guard !active, !pending else { return }
        let initial = devices.isEmpty
        devices = LiveAudio.devices()
        if input == nil { micID = (inputs.first { $0.id == LiveAudio.defaultInputID } ?? inputs.first)?.uid ?? "" }
        if monitor == nil {
            monitoring = false
            monitorID = (monitors.first { $0.id == LiveAudio.defaultOutputID } ?? monitors.first)?.uid ?? ""
        }
        if cable == nil {
            cableID = initial ? outputs.first { $0.uid == "io.github.lanlan-blue.voxloom.cable" }?.uid ?? "" : ""
        }
    }

    func select(_ next: Voice) {
        guard !pending else { return }
        if active && next.id != voice.id {
            if let session = neuralSession, let target = ai(for: next) {
                guard neural?.workerRole == nil && target.workerRole == nil else {
                    notice = Notice(title: "请先停止变声", message: "独立角色模型需要停麦后才能切换。")
                    return
                }
                session.replace(target)
                activate(next)
                return
            }
            if (neuralSession != nil) != (ai(for: next) != nil) {
                notice = Notice(title: "请先停止变声", message: "开麦时可以在 MeanVC2 声线之间切换。切换独立模型或普通音色前请先停麦。")
                return
            }
        }
        activate(next)
    }

    private func activate(_ next: Voice) {
        voice = next
        patch = preset(next)
        if !enabled { enabled = true }
        reveal(next)
    }

    func save(_ title: String) {
        let next = voice.customized(String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(16)), patch: patch)
        if let profile = neural {
            var all = profiles
            all[next.id] = profile
            do { try NeuralFiles.current.write(all) } catch { panel = nil; report(error); return }
            profiles = all
        }
        custom.insert(next, at: 0)
        activate(next)
        search = ""
        filter = .mine
        tab = .voices
        panel = nil
    }

    func remove(_ item: Voice) {
        guard !active && !pending else {
            notice = Notice(title: "请先停止变声", message: "停止变声后再删除音色。")
            return
        }
        if profiles[item.id] != nil {
            do { try linkAI(nil, to: item) } catch { report(error); return }
        }
        custom.removeAll { $0.id == item.id }
        favorites.remove(item.id)
        if item.id == voice.id { select(Voice.bank[0]) }
    }

    func toggleFavorite(_ item: Voice) {
        if !favorites.insert(item.id).inserted { favorites.remove(item.id) }
    }

    private func changed() {
        if active { live.update(params) }
        if playback != nil { stopPlayback() }
    }

    func tick() {
        ticks += 1
        if let player, let playback {
            if !player.isPlaying { stopPlayback() }
            else if previewDevice?.id != LiveAudio.defaultOutputID || player.currentDevice != previewDevice?.uid {
                stopForOutputChange()
            }
            else {
                player.updateMeters()
                outputMeter = pow(10, player.peakPower(forChannel: 0) / 20)
                progress = player.currentTime / max(0.01, player.duration)
                if case .pad = playback { progress = 0 }
            }
        }
        if active {
            let levels = live.levels()
            inputMeter = max(levels.input, inputMeter * 0.82)
            outputMeter = max(levels.output, outputMeter * 0.82)
            if ticks % 24 == 0 {
                if let session = neuralSession {
                    let effect = params
                    let shifted = effect.mix > 0 && (effect.pitch != 0 || effect.wobble > 0 || effect.tail != 0 || effect.adapt > 0 || effect.robot > 0)
                    latencyMS = Int(((session.delay + live.processorLatency) * 1000).rounded()) + (shifted ? 27 : 0)
                }
                do { try live.checkHealth() }
                catch { stop(); refresh(); report(error) }
            }
        }
    }

    func toggleLive() {
        if active { stop(); return }
        guard !pending else { return }
        guard let input else { panel = .routing; return }
        guard !monitoring || monitor != nil else { panel = .routing; return }
        stopPlayback()
        pending = true
        let id = UUID()
        launchID = id
        Task {
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard launchID == id else { return }
            defer { pending = false }
            guard allowed else {
                notice = Notice(title: "需要麦克风权限", message: "请在「隐私与安全性 → 麦克风」中允许 VoxLoom 访问麦克风，然后重新启动应用。", permission: true)
                return
            }
            do {
                let profile = neural, processing = aiMode
                let session = try await Task.detached(priority: .userInitiated) {
                    try profile.map { try NeuralSession($0, rate: input.sampleRate, mode: processing) }
                }.value
                guard launchID == id else { return }
                try live.start(input: input, output: cable, monitor: monitoring ? monitor : nil,
                               params: params, processor: session?.processor)
                neuralSession = session
                active = true
            } catch { if launchID == id { report(error) } }
        }
    }

    func toggleMonitor() {
        if !active { refresh() }
        if monitoring { setMonitor(false) }
        else if monitor == nil { panel = .routing }
        else { monitorWarning = true }
    }

    func setMonitor(_ enable: Bool) {
        guard recording == nil, !pending else { return }
        monitoring = enable
        if active {
            stop()
            toggleLive()
        }
    }

    func stop() {
        launchID = UUID()
        pending = false
        if recording != nil { finishRecording() }
        live.stop()
        neuralSession = nil
        latencyMS = 0
        active = false
        inputMeter = 0
        outputMeter = 0
    }

    func toggleRecording() {
        guard active && !exporting else { return }
        if recording != nil { finishRecording(); return }
        guard let url = destination("VoxLoom-\(Int(Date().timeIntervalSince1970))") else { return }
        do {
            try live.beginRecording(to: url)
            recorded = url
            recording = Date()
        } catch { report(error) }
    }

    private func finishRecording() {
        do {
            try live.endRecording()
            saved = recorded
        } catch { report(error) }
        recording = nil
        recorded = nil
    }

    func stopPlayback() {
        sequence += 1
        previewTask?.cancel()
        previewTask = nil
        player?.stop()
        player = nil
        previewDevice = nil
        playback = nil
        preparing = false
        progress = 0
        if !active { outputMeter = 0 }
    }

    private func stopForOutputChange() {
        stopPlayback()
        notice = Notice(title: "试听已停止", message: "系统输出设备已改变。请确认耳机或扬声器后重新试听。")
    }

    func trigger(_ index: Int) {
        guard Pad.names.indices.contains(index), !pending else { return }
        pulse = index
        releasePad?.cancel()
        releasePad = Task {
            try? await Task.sleep(for: .milliseconds(240))
            if !Task.isCancelled { pulse = nil }
        }
        if active { live.trigger(index) }
        else { preview(.pad(index)) }
    }

    func preview(_ mode: Listen) {
        guard !active, !pending else { return }
        let toggle = playback == mode
        stopPlayback()
        if toggle, case .excerpt = mode { return }
        if toggle && (mode == .demo || mode == .file(true) || mode == .file(false)) { return }
        let outputID = LiveAudio.defaultOutputID
        guard let output = LiveAudio.devices().first(where: { $0.id == outputID && $0.hasOutput && !$0.isVirtual }) else {
            notice = Notice(title: "请切换系统输出", message: "试听使用系统扬声器。请先将系统声音输出切换到耳机或内建扬声器，以免把试听发送到虚拟声卡。")
            return
        }
        playback = mode
        preparing = true
        let request = sequence
        let source = mode == .demo ? (audition == .local ? auditionFile : nil) : file
        let script = audition == .line ? voice.performance : Performance.comparison
        let settings = params
        let profile = neural, processing = aiMode
        let directory = scratch
        previewTask = Task {
            let work = Task.detached(priority: .userInitiated) {
                try await Self.previewData(mode, source: source, settings: settings, directory: directory, script: script, neural: profile, modeAI: processing)
            }
            do {
                let data = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                guard request == sequence else { return }
                let clip = try AVAudioPlayer(data: data)
                // Pin playback to the physical UID so a default-device switch
                // cannot redirect a dry preview between UI ticks.
                guard LiveAudio.devices().contains(output), LiveAudio.defaultOutputID == output.id else {
                    stopForOutputChange()
                    return
                }
                clip.currentDevice = output.uid
                guard clip.currentDevice == output.uid else { stopForOutputChange(); return }
                clip.isMeteringEnabled = true
                guard clip.play() else { throw CocoaError(.fileReadUnknown) }
                preparing = false
                previewDevice = output
                player = clip
            } catch {
                guard request == sequence else { return }
                stopPlayback()
                report(error)
            }
        }
    }

    nonisolated static func previewData(_ mode: Listen, source: URL?, settings: VLParams, directory: URL,
                                        script: Performance, neural: NeuralVoice? = nil,
                                        modeAI: NeuralMode = .quality) async throws -> Data {
        try Task.checkCancellation()
        var sourceURL: URL
        var config = settings
        let stem = directory.appendingPathComponent(UUID().uuidString)
        let demo = stem.appendingPathExtension("aiff")
        let target = stem.appendingPathExtension("wav")
        defer {
            try? FileManager.default.removeItem(at: demo)
            try? FileManager.default.removeItem(at: target)
        }
        switch mode {
        case .pad(let index): return try Pad.sound(index, gain: config.gain)
        case .excerpt(let url, let start, let length):
            try await DialogueClip.extract(from: url, start: start, length: length, to: target)
            try Task.checkCancellation()
            return try Data(contentsOf: target)
        case .demo:
            if let source { sourceURL = source; break }
            let cached = directory.appendingPathComponent("line-\(script.line.hashValue).aiff")
            if !FileManager.default.fileExists(atPath: cached.path) {
                try synthesize(script, to: demo)
                try Task.checkCancellation()
                // Publish a complete AIFF. Concurrent previews can share the first result.
                do { try FileManager.default.moveItem(at: demo, to: cached) }
                catch { if !FileManager.default.fileExists(atPath: cached.path) { throw error } }
            }
            sourceURL = cached
        case .file(let wet):
            guard let source else { throw CocoaError(.fileNoSuchFile) }
            sourceURL = source
            if !wet { config = Voice.bank[0].patch.parameters(gain: settings.gain) }
        }
        try Task.checkCancellation()
        try Offline.render(from: sourceURL, to: target, params: config, limit: 15,
                           neural: mode == .file(false) ? nil : neural, mode: modeAI)
        return try Data(contentsOf: target)
    }

    nonisolated private static func synthesize(_ script: Performance, to demo: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-v", "Tingting",
                             "-r", String(script.rate), "-o", demo.path, script.line]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "VoxLoom", code: 1, userInfo: [NSLocalizedDescriptionKey: "请先在系统的朗读设置中安装中文语音 Tingting，或在「文件变声」中试听自己的音频。"])
        }
    }

    // A user-initiated dry take is scoped to this window. Its path is never
    // persisted, published on the cable or used to register a voice.
    private(set) var take: URL?
    func makeTakeURL() throws -> URL {
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let directory = scratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return directory.appendingPathComponent("试说.wav")
    }

    func replaceTake(_ url: URL?) {
        if let old = take, old != url {
            if auditionFile == old { audition = .line; auditionFile = nil }
            try? FileManager.default.removeItem(at: old)
        }
        take = url
        if let url { useRecording(url) }
    }

    func useRecording(_ url: URL) {
        auditionFile = url
        audition = .local
    }

    func chooseAudition() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.audio]
        picker.message = "选择一段原声，用它逐个试听音色。最多播放前 15 秒。"
        if picker.runModal() == .OK, let url = picker.url { useRecording(url) }
    }

    func chooseFile() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.audio]
        picker.allowsMultipleSelection = false
        guard picker.runModal() == .OK, let url = picker.url else { return }
        load(url)
    }

    func load(_ url: URL) {
        guard !exporting else { return }
        stopPlayback()
        do {
            let audio = try AVAudioFile(forReading: url)
            duration = Double(audio.length) / audio.processingFormat.sampleRate
            file = url
            tab = .files
        } catch { report(error) }
    }

    private func destination(_ stem: String) -> URL? {
        let picker = NSSavePanel()
        picker.allowedContentTypes = [.wav]
        picker.nameFieldStringValue = stem + ".wav"
        return picker.runModal() == .OK ? picker.url : nil
    }

    func export() {
        guard recording == nil else { return }
        if exporting { exportTask?.cancel(); return }
        guard let file, let url = destination(file.deletingPathExtension().lastPathComponent + "-" + voice.name) else { return }
        let config = params
        let profile = neural, processing = aiMode
        exporting = true
        exportTask = Task {
            defer { exporting = false }
            let job = Task.detached(priority: .userInitiated) {
                try Offline.render(from: file, to: url, params: config, neural: profile, mode: processing)
            }
            do {
                try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                saved = url
            } catch is CancellationError {} catch { report(error) }
        }
    }

    func report(_ error: Error) {
        notice = Notice(title: "操作未完成", message: error.localizedDescription)
    }

    func close() {
        launchID = UUID()
        pending = false
        stop()
        stopPlayback()
        exportTask?.cancel()
        replaceTake(nil)
        try? FileManager.default.removeItem(at: scratch)
    }
}
