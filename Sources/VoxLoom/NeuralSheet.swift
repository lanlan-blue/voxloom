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
    @State private var previewCard: CardPreview?

    private struct CardPreview: Identifiable {
        let item: Voice
        let voice: NeuralVoice
        let stats: VoiceTraining
        var id: String { item.id }
    }

    var link: NeuralVoice? { s.binding(for: s.voice) }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 13) {
                Portrait(index: s.voice.art).frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 4) {
                    Text(s.voice.name + " · AI 变声").face(20, .bold).lineLimit(1)
                    Text((link?.engineName ?? "MeanVC2") + "   /   本机推理").face(12, .semibold).foregroundColor(.violet)
                }
                Spacer()
                Toggle("启用", isOn: Binding(get: { s.neural != nil }, set: { s.useAI($0) }))
                    .toggleStyle(.switch).fixedSize().disabled(link == nil || working != nil)
            }
            if let other = s.alternative, reference == nil {
                Picker("声线", selection: Binding(get: { s.alternativeSelected }, set: { s.chooseAlternative($0) })) {
                    Text(s.profiles[s.voice.id] == nil ? "原预设" : "原绑定").tag(false)
                    Text(other.workerRole == nil ? other.source : other.engineName).tag(true)
                }.pickerStyle(.segmented).disabled(working != nil)
                if other.workerRole == nil {
                    Text("候选对白的片源与配音方式尚未核实，仅供比较。").face(12).foregroundColor(.soft)
                }
            }
            if let link, link.workerRole != nil && reference == nil {
                VStack(alignment: .leading, spacing: 5) {
                    Label(link.source, systemImage: "waveform").face(14, .semibold)
                    if link.bypassTuning != nil {
                        Picker("实时输入", selection: Binding(get: { link.bypassTuning == false },
                                                            set: { s.useStreamTuning($0) })) {
                            Text("原模型").tag(false)
                            Text("分块微调").tag(true)
                        }.pickerStyle(.segmented).disabled(working != nil || s.neural == nil)
                        Text("分块微调改善实时输入的一致性。模型保留你的口音。")
                            .face(12).foregroundColor(.soft).fixedSize(horizontal: false, vertical: true)
                    }
                    Text("每块 200 毫秒。首次载入需要预热，换角色前请停麦。")
                        .face(12).foregroundColor(.soft).fixedSize(horizontal: false, vertical: true)
                }.padding(11).frame(maxWidth: .infinity, alignment: .leading).tile(Color(0xece7ff))
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("AI 模式", selection: Binding(get: { s.aiMode }, set: { s.setAIMode($0) })) {
                        ForEach(NeuralMode.allCases, id: \.rawValue) { mode in Text(mode.name).tag(mode) }
                    }.pickerStyle(.segmented).disabled(working != nil)
                    Text(s.aiMode == .conversation ? "40 毫秒分块，适合连麦。所有 MeanVC2 角色共用这项设置。" :
                            "120 毫秒分块，声音更连贯，适合录音。所有 MeanVC2 角色共用这项设置。")
                        .face(12).foregroundColor(.soft).fixedSize(horizontal: false, vertical: true)
                }
                if let link, reference == nil {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(link.source, systemImage: "waveform")
                            Spacer()
                            Text("参考约 \(Int(link.referenceHz.rounded())) Hz").foregroundColor(.soft)
                        }
                        if let t = link.training {
                            Picker("音色层", selection: Binding(get: { link.bypassTuning != true }, set: { on in
                                var next = link
                                next.bypassTuning = !on
                                do { try s.switchTuning(next, for: s.voice) }
                                catch { self.error = error.localizedDescription }
                            })) {
                                Text("微调前").tag(false)
                                Text("微调后").tag(true)
                            }.pickerStyle(.segmented).disabled(working != nil || s.neural == nil)
                            Text(trainingSummary(t)).face(12).foregroundColor(.soft)
                                .help("当前模式微调前后的测试集梅尔频谱平均绝对误差，越小越好。")
                        }
                    }.face(13, .medium).padding(11).tile(Color(0xece7ff))
                }
            }
            if !s.alternativeSelected, let style = NeuralVoice.Style(rawValue: s.voice.id), let link, link.workerRole == nil, reference == nil {
                Toggle("早期动画调音", isOn: Binding(get: { link.style == style }, set: { on in
                    var next = link
                    next.style = on ? style : nil
                    do { try s.linkAI(next, to: s.voice) }
                    catch { self.error = error.localizedDescription }
                })).toggleStyle(.switch).face(13, .medium).disabled(working != nil || s.neural == nil)
                    .help("根据参考音高微调音域、共鸣和尾音。只改变后期，不改变咬字或口音。")
            }
            HStack {
                Button {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [UTType(filenameExtension: "voxvoice") ?? .data]
                    panel.message = "选择「\(s.voice.name)」的 .voxvoice 音卡，确认微调记录后绑定。"
                    if panel.runModal() == .OK, let url = panel.url { openCard(url) }
                } label: {
                    Label("导入微调音卡…", systemImage: "tray.and.arrow.down")
                }.disabled(working != nil)
                Spacer()
                Text(".voxvoice · 无需提取模型").face(12).foregroundColor(.soft)
            }
            Text("也可以导入有权使用的单人对白，避开音乐和重叠人声。视频只读取第一条音轨。")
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
                    if url.pathExtension.lowercased() == "voxvoice" { openCard(url) }
                    else { choose(url) }
                    return true
                }
            if let reference {
                controls(reference).disabled(working != nil)
            }
            if !ready {
                Text("首次从音视频提取声线会从 Hugging Face 下载约 387 MB 的模型（WavLM + ECAPA，CC BY-SA 3.0）。音频不会上传。")
                    .foregroundColor(.soft).face(12).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("音卡和微调记录只保存在本机。替换声线会重置后期参数。")
                    .foregroundColor(.soft).face(12).fixedSize(horizontal: false, vertical: true)
            }
            if working == nil && (!ready || (reference != nil && !error.isEmpty)) {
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
                if !s.alternativeSelected && s.profiles[s.voice.id] != nil {
                    Button("移除声线", role: .destructive) { deleting = true }.disabled(working != nil)
                        .confirmationDialog("移除后需重新导入音卡或参考录音。", isPresented: $deleting) {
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
            .alert(item: $previewCard) { card in
                let t = card.stats
                let replace = link != nil
                let details = "共 \(t.total) 段对白，训练 \(t.train) 段、验证 \(t.validation) 段、测试 \(t.test) 段。\n"
                    + trainingSummary(t) + "\n\n" + (replace ? "将替换当前声线并重置后期参数。" : "绑定后将启用 AI 变声。")
                return Alert(title: Text("导入「\(card.item.name)」的微调音卡？"), message: Text(details),
                             primaryButton: replace ? .destructive(Text("替换声线")) { bind(card) } :
                                                      .default(Text("绑定声线")) { bind(card) },
                             secondaryButton: .cancel(Text("取消")))
            }
            .onAppear { s.stopPlayback() }
            .onDisappear { working?.cancel(); s.stopPlayback() }
    }

    private func trainingSummary(_ t: VoiceTraining) -> String {
        let call = s.aiMode == .conversation
        let steps = call ? t.steps : t.qualitySteps
        let seconds = String(format: "%.6g", t.seconds)
        let errors = String(format: "%.5g → %.5g", call ? t.baseline : t.qualityBaseline,
                            call ? t.loss : t.qualityLoss)
        return "\(seconds) 秒 · \(s.aiMode.name) \(steps) 步 · 测试集频谱误差 \(errors)"
    }

    private func openCard(_ url: URL) {
        let item = s.voice
        s.stopPlayback()
        error = ""
        status = "正在检查微调音卡…"
        working = Task {
            defer { working = nil }
            do {
                let profile = try await Task.detached(priority: .userInitiated) {
                    try NeuralVoice.trainedCard(at: url, for: item.id)
                }.value
                try Task.checkCancellation()
                if let stats = profile.training {
                    previewCard = CardPreview(item: item, voice: profile, stats: stats)
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func bind(_ card: CardPreview) {
        guard card.id == s.voice.id else { error = "角色已改变，请重新选择音卡。"; return }
        do {
            try s.linkAI(card.voice, to: card.item)
            s.panel = nil
        } catch { self.error = error.localizedDescription }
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
