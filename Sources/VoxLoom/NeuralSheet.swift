import SwiftUI
import StudioCore
import UniformTypeIdentifiers

struct NeuralSheet: View {
    @EnvironmentObject private var s: Studio
    @State private var reference: URL?
    @State private var working: Task<Void, Never>?
    @State private var status = ""
    @State private var error = ""
    @State private var deleting = false
    @State private var ready = NeuralFiles.current.hasEncoder

    var link: NeuralVoice? { s.profiles[s.voice.id] }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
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
                }.pickerStyle(.segmented)
                Text(s.aiMode == .conversation ? "40 毫秒分块，适合连麦。所有 AI 角色共用这项设置。" :
                        "120 毫秒分块，声音更连贯，适合录音。所有 AI 角色共用这项设置。")
                    .face(12).foregroundColor(.soft).fixedSize(horizontal: false, vertical: true)
            }
            if let link {
                HStack {
                    Label(link.source, systemImage: "waveform")
                    Spacer()
                    Text("参考约 \(Int(link.referenceHz.rounded())) Hz").foregroundColor(.soft)
                }.face(13, .medium).padding(14).tile(Color(0xece7ff))
            }
            if let style = NeuralVoice.Style(rawValue: s.voice.id), let link {
                Toggle("早期动画调音", isOn: Binding(get: { link.style == style }, set: { on in
                    var next = link
                    next.style = on ? style : nil
                    do { try s.linkAI(next, to: s.voice) }
                    catch { self.error = error.localizedDescription }
                })).toggleStyle(.switch).face(13, .medium).disabled(working != nil || s.neural == nil)
                    .help("套用该角色的音高、共振和尾音。只改变后期，不改变咬字或口音。")
            }
            Text("给当前角色绑定一段有权使用的单人说话声。开麦后，AI 会把你说的话转换成参考声线，再送到虚拟声卡、耳返和录音。")
                .face(13).fixedSize(horizontal: false, vertical: true)
            Button {
                let picker = NSOpenPanel()
                picker.allowedContentTypes = [.audio]
                if picker.runModal() == .OK, let url = picker.url { reference = url; error = "" }
            } label: {
                VStack(spacing: 9) {
                    Image(systemName: "waveform.badge.plus").face(24, .medium)
                    Text(reference?.lastPathComponent ?? "选择或拖入参考音频")
                        .face(15, .semibold).lineLimit(1).truncationMode(.middle)
                    Text("建议 5–8 秒无配乐语音，最多分析前 8 秒").face(12).foregroundColor(.soft)
                }.padding(18).frame(maxWidth: .infinity).foregroundColor(.violet)
                    .tile(.white).overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.lavender, style: StrokeStyle(dash: [5,4])))
            }.buttonStyle(.plain).disabled(working != nil)
                .dropDestination(for: URL.self) { urls, _ in
                    guard working == nil, let url = urls.first, url.isFileURL else { return false }
                    reference = url; error = ""; return true
                }
            if !ready {
                Text("首次导入会从 Hugging Face 下载约 387 MB 的声线提取模型（WavLM + ECAPA，CC BY-SA 3.0）。音频不会上传。")
                    .foregroundColor(.soft).face(12).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("只保存本机音色特征，不保存参考音频。建议戴耳机测试，以免扬声器回授。")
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
            .onDisappear { working?.cancel() }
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
                let task = Task.detached(priority: .userInitiated) { try files.register(audio: reference) }
                var voice = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                try Task.checkCancellation()
                voice.style = link?.style
                try s.linkAI(voice, to: item)
                s.panel = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
