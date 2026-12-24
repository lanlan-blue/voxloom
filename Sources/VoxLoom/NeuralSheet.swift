import SwiftUI
import StudioCore
import UniformTypeIdentifiers

struct NeuralSheet: View {
    @EnvironmentObject private var s: Studio
    @State private var reference: URL?
    @State private var seconds = 0.0
    @State private var start = 0.0
    @State private var length = 0.0
    @State private var working: Task<Void, Never>?
    @State private var status = ""
    @State private var error = ""
    @State private var deleting = false
    @State private var ready = NeuralFiles.current.hasEncoder

    var link: NeuralVoice? { s.profiles[s.voice.id] }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 13) {
                Portrait(index: s.voice.art).frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 4) {
                    Text(s.voice.name + " · AI 变声").face(20, .bold).lineLimit(1)
                    Text("MeanVC2   /   本机推理").face(12, .semibold).foregroundColor(.violet)
                }
                Spacer()
                Toggle("启用", isOn: Binding(get: { s.neural != nil }, set: { s.useAI($0) }))
                    .toggleStyle(.switch).fixedSize().disabled(link == nil || working != nil)
            }
            VStack(alignment: .leading, spacing: 6) {
                Picker("AI 模式", selection: Binding(get: { s.aiMode }, set: { s.setAIMode($0) })) {
                    ForEach(NeuralMode.allCases, id: \.rawValue) { mode in Text(mode.name).tag(mode) }
                }.pickerStyle(.segmented).disabled(working != nil)
                Text(s.aiMode == .conversation ? "40 毫秒分块，适合连麦。所有 AI 角色共用这项设置。" :
                        "120 毫秒分块，声音更连贯，适合录音。所有 AI 角色共用这项设置。")
                    .face(12).foregroundColor(.soft).fixedSize(horizontal: false, vertical: true)
            }
            if let link, reference == nil {
                HStack {
                    Label(link.source, systemImage: "waveform")
                    Spacer()
                    Text("参考约 \(Int(link.referenceHz.rounded())) Hz").foregroundColor(.soft)
                }.face(13, .medium).padding(11).tile(Color(0xece7ff))
            }
            if let style = NeuralVoice.Style(rawValue: s.voice.id), let link, reference == nil {
                Toggle("早期动画调音", isOn: Binding(get: { link.style == style }, set: { on in
                    var next = link
                    next.style = on ? style : nil
                    do { try s.linkAI(next, to: s.voice) }
                    catch { self.error = error.localizedDescription }
                })).toggleStyle(.switch).face(13, .medium).disabled(working != nil || s.neural == nil)
                    .help("根据参考音高微调音域、共鸣和尾音。只改变后期，不改变咬字或口音。")
            }
            Text("请使用有权使用的单人对白，避开音乐和重叠人声。视频只读取第一条音轨。")
                .face(13).fixedSize(horizontal: false, vertical: true)
            Button {
                let picker = NSOpenPanel()
                picker.allowedContentTypes = [.audio, .movie]
                if picker.runModal() == .OK, let url = picker.url { choose(url) }
            } label: {
                VStack(spacing: 9) {
                    if reference == nil { Image(systemName: "waveform.badge.plus").face(24, .medium) }
                    Text(reference?.lastPathComponent ?? "选择或拖入原片或录音")
                        .face(15, .semibold).lineLimit(1).truncationMode(.middle)
                    if reference == nil { Text("MOV、MP4 或音频文件 · 选择 2–8 秒对白").face(12).foregroundColor(.soft) }
                }.padding(reference == nil ? 18 : 11).frame(maxWidth: .infinity).foregroundColor(.violet)
                    .tile(.white).overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.lavender, style: StrokeStyle(dash: [5,4])))
            }.buttonStyle(.plain).disabled(working != nil)
                .dropDestination(for: URL.self) { urls, _ in
                    guard working == nil, let url = urls.first, url.isFileURL else { return false }
                    choose(url); return true
                }
            if let reference {
                controls(reference).disabled(working != nil)
            }
            if !ready {
                Text("首次导入会从 Hugging Face 下载约 387 MB 的声线提取模型（WavLM + ECAPA，CC BY-SA 3.0）。音频不会上传。")
                    .foregroundColor(.soft).face(12).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("只保存本机音色特征。替换声线会重置后期参数。")
                    .foregroundColor(.soft).face(12).fixedSize(horizontal: false, vertical: true)
            }
            if working == nil && (!ready || !error.isEmpty) {
                HStack {
                    Link("模型来源", destination: URL(string: "https://huggingface.co/kiarina/MeanVC2-ONNX")!)
                    Spacer()
                    Button("从文件安装提取模型…") {
                        let panel = NSOpenPanel()
                        panel.message = "选择原版 speaker.int8.onnx。织声会先验证 SHA-256。"
                        if panel.runModal() == .OK, let url = panel.url { install(url) }
                    }
                }.face(12)
            }
            if working != nil {
                HStack { ProgressView().controlSize(.small); Text(status).face(13) }
            } else if !error.isEmpty {
                Text(error).face(12).foregroundColor(.coral).lineLimit(4)
            }
            HStack {
                if link != nil {
                    Button("移除声线", role: .destructive) { deleting = true }.disabled(working != nil)
                        .confirmationDialog("移除后要重新提供参考录音才能恢复。", isPresented: $deleting) {
                            Button("从本机移除", role: .destructive) {
                                do { try s.linkAI(nil, to: s.voice) } catch { self.error = error.localizedDescription }
                            }
                        }
                }
                Spacer()
                Button(working == nil ? "完成" : "取消") { working?.cancel(); s.panel = nil }
                    .keyboardShortcut(.cancelAction)
                Button(ready ? (link == nil ? "绑定声线" : "替换声线") : "下载模型并绑定") { register() }
                    .disabled(working != nil || reference == nil).keyboardShortcut(.defaultAction)
            }
        }.padding(25).frame(width: 468).foregroundColor(.ink)
            .onAppear { s.stopPlayback() }
            .onDisappear { working?.cancel(); s.stopPlayback() }
    }

    private func time(_ value: Double) -> String {
        let ticks = Int((value * 10).rounded())
        return String(format: "%02d:%02d.%d", ticks / 600, ticks / 10 % 60, ticks % 10)
    }

    private func controls(_ url: URL) -> some View {
        let preview = Listen.excerpt(url, start, length)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(time(start) + " – " + time(start + length)).monospacedDigit().face(13, .semibold)
                Spacer()
                Button(s.playback == preview ? "停止" : "听选段") { s.preview(preview) }
                    .help("直接听选中的原始对白，不经过 AI 或调音台")
            }
            HStack {
                Text("起点").face(13)
                Slider(value: $start, in: 0...max(0.1, seconds - length))
                    .disabled(seconds - length < 0.1)
                Stepper("起点微调", value: $start, in: 0...max(0, seconds - length), step: 0.1)
                    .labelsHidden()
            }
            HStack {
                Text("长度").face(13)
                Slider(value: $length, in: 2...max(2.1, min(8, seconds - start)))
                    .disabled(seconds - start < 2.1)
                Text(String(format: "%.1f 秒", length)).monospacedDigit().face(12)
            }
        }
        .onChange(of: start) { s.stopPlayback() }
        .onChange(of: length) { s.stopPlayback() }
    }

    private func choose(_ url: URL) {
        guard working == nil else { return }
        s.stopPlayback()
        error = ""
        reference = nil
        status = "正在检查音轨…"
        working = Task {
            defer { working = nil }
            do {
                let duration = try await DialogueClip.duration(of: url)
                try Task.checkCancellation()
                seconds = duration
                start = 0
                length = min(8, duration)
                reference = url
            } catch { self.error = error.localizedDescription }
        }
    }

    func install(_ url: URL) {
        error = ""
        status = "正在校验提取模型…"
        working = Task {
            defer { working = nil }
            let task = Task.detached { try NeuralFiles.current.installEncoder(from: url) }
            do {
                try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                ready = true
            } catch { self.error = error.localizedDescription }
        }
    }

    func register() {
        guard let reference else { return }
        let item = s.voice
        let from = start, duration = length
        s.stopPlayback()
        error = ""
        working = Task {
            defer { working = nil }
            let files = NeuralFiles.current
            do {
                if !ready {
                    status = "正在下载并校验模型…"
                    try await files.downloadEncoder()
                    ready = true
                }
                try Task.checkCancellation()
                status = "正在本机提取音色…"
                let task = Task.detached(priority: .userInitiated) {
                    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                            attributes: [.posixPermissions: 0o700])
                    defer { try? FileManager.default.removeItem(at: directory) }
                    let clip = directory.appendingPathComponent("speech.wav")
                    try await DialogueClip.extract(from: reference, start: from, length: duration, to: clip)
                    try Task.checkCancellation()
                    return try files.register(audio: clip, label: "本机对白选段")
                }
                let voice = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                try Task.checkCancellation()
                try s.linkAI(voice, to: item)
                s.panel = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
