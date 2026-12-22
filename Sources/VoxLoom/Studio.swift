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

enum Filter: String, CaseIterable { case all = "全部", liked = "收藏", mine = "自定义" }
enum Panel: String, Identifiable { case routing, shortcuts, save; var id: String { rawValue } }
enum Listen: Equatable { case demo, file(Bool), pad(Int) }

struct Notice: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    var permission = false
}

@MainActor
final class Studio: ObservableObject {
    @Published var tab = SectionTab.voices
    @Published var filter = Filter.all
    @Published var panel: Panel?
    @Published var notice: Notice?
    @Published var voice = Voice.bank[1]
    @Published var patch = Voice.bank[1].patch { didSet { changed() } }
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
    @Published var progress: Double = 0
    @Published var file: URL?
    @Published var duration = 0.0
    @Published var exporting = false
    @Published var saved: URL?
    @Published var pulse: Int?
    @Published var monitorWarning = false

    var listed: [Voice] {
        switch filter {
        case .all: return Voice.bank + custom
        case .liked: return (Voice.bank + custom).filter { favorites.contains($0.id) }
        case .mine: return custom
        }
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
    private var ticks = 0
    private var launchID = UUID()
    private var previewTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var sequence = 0
    private var releasePad: Task<Void, Never>?
    private var recorded: URL?
    private var scratch: URL { FileManager.default.temporaryDirectory.appendingPathComponent("voxloom-\(session)") }
    private let session = UUID().uuidString

    init() { refresh() }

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
        voice = next
        enabled = true
        patch = next.patch
    }

    func save(_ title: String) {
        let next = voice.customized(String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(16)), patch: patch)
        custom.insert(next, at: 0)
        select(next)
        filter = .mine
        tab = .voices
        panel = nil
    }

    func remove(_ item: Voice) {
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
                try live.start(input: input, output: cable, monitor: monitoring ? monitor : nil, params: params)
                active = true
            } catch { report(error) }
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
        if active, let input {
            do { try live.start(input: input, output: cable, monitor: enable ? monitor : nil, params: params) }
            catch { stop(); monitoring = false; report(error) }
        }
    }

    func stop() {
        if recording != nil { finishRecording() }
        live.stop()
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
        playback = nil
        progress = 0
        if !active { outputMeter = 0 }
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
        if toggle && (mode == .demo || mode == .file(true) || mode == .file(false)) { return }
        let outputID = LiveAudio.defaultOutputID
        guard LiveAudio.devices().contains(where: { $0.id == outputID && !$0.isVirtual }) else {
            notice = Notice(title: "请切换系统输出", message: "试听使用系统扬声器。请先将系统声音输出切换到耳机或内建扬声器，以免把试听发送到虚拟声卡。")
            return
        }
        playback = mode
        let request = sequence
        let source = file
        let settings = params
        let directory = scratch
        previewTask = Task {
            let work = Task.detached(priority: .userInitiated) {
                try Self.previewData(mode, source: source, settings: settings, directory: directory)
            }
            do {
                let data = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                guard request == sequence else { return }
                let clip = try AVAudioPlayer(data: data)
                clip.isMeteringEnabled = true
                guard clip.play() else { throw CocoaError(.fileReadUnknown) }
                player = clip
            } catch {
                guard request == sequence else { return }
                stopPlayback()
                report(error)
            }
        }
    }

    nonisolated private static func previewData(_ mode: Listen, source: URL?, settings: VLParams, directory: URL) throws -> Data {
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
        case .demo:
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            process.arguments = ["-v", "Tingting", "-r", "188", "-o", demo.path,
                                 "你好，这里是织声电台。猜猜看，我来自哪颗星球？"]
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw NSError(domain: "VoxLoom", code: 1, userInfo: [NSLocalizedDescriptionKey: "请先在系统的朗读设置中安装中文语音 Tingting，或在「文件变声」中试听自己的音频。"])
            }
            sourceURL = demo
        case .file(let wet):
            guard let source else { throw CocoaError(.fileNoSuchFile) }
            sourceURL = source
            if !wet { config = Voice.bank[0].patch.parameters(gain: settings.gain) }
        }
        try Task.checkCancellation()
        try Offline.render(from: sourceURL, to: target, params: config, limit: 15)
        return try Data(contentsOf: target)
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
        exporting = true
        exportTask = Task {
            defer { exporting = false }
            let job = Task.detached(priority: .userInitiated) {
                try Offline.render(from: file, to: url, params: config)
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
        try? FileManager.default.removeItem(at: scratch)
    }
}
