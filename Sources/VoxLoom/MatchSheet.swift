import SwiftUI
import StudioCore
import UniformTypeIdentifiers

struct MatchSheet: View {
    @EnvironmentObject private var s: Studio
    @State private var target: URL?
    @State private var source: URL?
    @State private var result: MatchReport?
    @State private var failure: String?
    @State private var job: Task<Void, Never>?
    @State private var personalize = false

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack {
                Label("参考调音", systemImage: "waveform.badge.plus").face(21, .bold)
                Spacer()
                Label("本机分析", systemImage: "lock.fill").face(12, .semibold).foregroundColor(.violet)
            }
            Picker("模式", selection: $personalize) {
                Text("跟随参考录音").tag(false)
                Text("让角色适配我的声音").tag(true)
            }.pickerStyle(.segmented).labelsHidden().disabled(job != nil)
                .onChange(of: personalize) { reset() }
            Text(personalize
                 ? "选一段自己的正常说话声。织声会根据你的音高，为普通动漫和人声预设调整升降调幅度，AI 声线不受影响。本次打开应用期间有效。"
                 : "选择喜欢的声音，估算音高、共振峰、明亮度、鼻音和气声。可加一段自己的原声作比较，留空时按 165 Hz 估算。")
                .face(13).foregroundColor(.soft).fixedSize(horizontal: false, vertical: true)
            if !personalize { fileSlot("参考录音", "waveform", $target) }
            fileSlot(personalize ? "我的原声" : "我的原声（可选）", "person.wave.2", $source)
            if let result {
                VStack(alignment: .leading, spacing: 7) {
                    if personalize {
                        Text("你的中位基频约 \(Int(result.referenceHz.rounded())) Hz  ·  补偿 \(signed(Studio.correction(result.referenceHz))) 半音")
                    } else {
                        Text("\(Int(result.sourceHz.rounded())) Hz  →  \(Int(result.referenceHz.rounded())) Hz")
                        Text("音高 \(signed(result.pitch))   ·   共振峰 \(signed(result.formant))   ·   明亮度 \(Int((result.tone * 100).rounded()))%")
                    }
                    Text(personalize ? "以 190 Hz 为基准，最多补偿 5 个半音。替代普通角色的实时音域适配。" : "应用后会替换当前调音。可继续微调，再点「另存音色」。")
                        .foregroundColor(.soft).face(12)
                }.face(14, .semibold).foregroundColor(.violet)
            } else if let failure {
                Text(failure).foregroundColor(.coral).face(13)
            } else {
                Text("选 3–10 秒清晰的单人说话声，尽量读同一句。仅分析前 15 秒，模拟音色风格，不克隆说话人。")
                    .face(12).foregroundColor(.soft).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if s.adjustment != nil {
                    Button("恢复自动适配") {
                        s.adjustment = nil
                        s.select(s.voice)
                        s.panel = nil
                    }
                }
                Spacer()
                if job != nil { ProgressView().controlSize(.small) }
                Button("取消") { s.panel = nil }.keyboardShortcut(.cancelAction)
                Button(result == nil ? "分析" : "应用调音") {
                    if let result { apply(result) } else { analyze() }
                }.keyboardShortcut(.defaultAction)
                    .disabled(job != nil || (personalize ? source : target) == nil)
            }
        }.padding(26).frame(width: 472).foregroundColor(.ink)
            .onAppear { source = s.auditionFile ?? s.file }
            .onDisappear { job?.cancel() }
    }

    func signed(_ value: Float) -> String { String(format: "%+.1f", value) }
    func reset() { result = nil; failure = nil }

    func fileSlot(_ title: String, _ icon: String, _ file: Binding<URL?>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).face(19, .semibold).frame(width: 26).foregroundColor(.violet)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).face(13, .semibold)
                Text(file.wrappedValue?.lastPathComponent ?? "拖入音频，或点击选择")
                    .face(12).foregroundColor(.soft).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if file.wrappedValue != nil {
                Button { file.wrappedValue = nil; reset() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(Color.soft).help("移除")
            }
            Button("选择…") {
                let picker = NSOpenPanel()
                picker.allowedContentTypes = [.audio]
                if picker.runModal() == .OK, let url = picker.url { file.wrappedValue = url; reset() }
            }
        }.padding(13).tile(.white, 12).disabled(job != nil)
            .dropDestination(for: URL.self) { urls, _ in
                guard job == nil, let url = urls.first, url.isFileURL else { return false }
                file.wrappedValue = url; reset()
                return true
            }
    }

    func analyze() {
        guard let reference = personalize ? source : target else { return }
        let original = personalize ? nil : source
        reset()
        job = Task {
            defer { job = nil }
            let work = Task.detached(priority: .userInitiated) {
                try VoiceMatch.analyze(target: reference, source: original)
            }
            do {
                let report = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                try Task.checkCancellation()
                result = report
            } catch is CancellationError {} catch { failure = error.localizedDescription }
        }
    }

    func apply(_ result: MatchReport) {
        if personalize {
            s.adjustment = Studio.correction(result.referenceHz)
            s.select(s.voice)
        } else {
            s.patch = Patch(match: result)
            s.enabled = true
        }
        if let source { s.useRecording(source) } else { s.audition = .compare }
        s.panel = nil
    }
}
