import AVFoundation
import AudioKitCore
import StudioCore
import SwiftUI

/// A separate mic-only route. Neither the cable nor monitoring is connected.
struct SampleSheet: View {
    @EnvironmentObject private var s: Studio
    @State private var mic = LiveAudio()
    @State private var job: Task<Void, Never>?
    @State private var pendingURL: URL?
    @State private var elapsed = 0.0
    @State private var level: Float = 0
    @State private var failure = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("试说一句", systemImage: "mic.fill").face(20, .bold)
                Spacer()
                Text(s.voice.name).face(14, .bold).foregroundColor(.violet)
            }
            VStack(alignment: .leading, spacing: 9) {
                Text("「\(s.voice.performance.line)」").face(16, .semibold).foregroundColor(.violet)
                Text(s.voice.performance.cue).face(13).fixedSize(horizontal: false, vertical: true)
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading).tile(Color(0xece7ff))
            HStack {
                Text(s.input?.name ?? "请先在音频设置中选择麦克风").lineLimit(1).face(13, .medium)
                Spacer()
                if pendingURL != nil {
                    Circle().fill(Color.coral).frame(width: 8, height: 8)
                    Text(String(format: "%.1f / 8 秒", elapsed)).monospacedDigit()
                }
            }
            if pendingURL != nil {
                ProgressView(value: min(1, Double(level) * 2)).tint(Color.violet)
            }
            Text("最多录 8 秒，结束后自动试听。换个角色再点「试听」，就能比较同一句话。原声只临时保存在本机，关闭窗口后删除，不送入虚拟声卡。")
                .face(13).foregroundColor(.soft).fixedSize(horizontal: false, vertical: true)
            if !failure.isEmpty {
                Text(failure).face(12).foregroundColor(.coral).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if s.take != nil && job == nil {
                    Button("删除上次试说", role: .destructive) { s.replaceTake(nil) }
                }
                Spacer()
                Button("取消") { cancel(); s.panel = nil }.keyboardShortcut(.cancelAction)
                if pendingURL != nil {
                    Button("结束并试听") { finish() }.disabled(elapsed < 0.5).buttonStyle(.borderedProminent)
                } else {
                    Button(job == nil ? "开始录音" : "等待授权…") { start() }
                        .disabled(job != nil || s.input == nil || s.pending || s.active)
                        .buttonStyle(.borderedProminent)
                }
            }
        }.padding(24).frame(width: 430).foregroundColor(.ink).onDisappear { cancel() }
    }

    private func start() {
        guard let device = s.input, !s.active, !s.pending, job == nil else { return }
        failure = ""
        job = Task { @MainActor in
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard !Task.isCancelled else { return }
            guard allowed else {
                failure = "请在系统设置的「隐私与安全性 → 麦克风」中允许织声访问麦克风。"
                job = nil
                return
            }
            guard !s.pending, !s.active, s.panel == .sample else { cancel(); return }
            do {
                try mic.start(input: device, output: nil, monitor: nil, params: Voice.bank[0].patch.parameters())
                let url = try s.makeTakeURL()
                pendingURL = url
                try mic.beginRecording(to: url)
                let began = ContinuousClock.now
                var nextCheck = 1.0
                while elapsed < 8 {
                    try await Task.sleep(for: .milliseconds(50))
                    try Task.checkCancellation()
                    let time = began.duration(to: .now).components
                    elapsed = min(8, Double(time.seconds) + Double(time.attoseconds) * 1e-18)
                    level = mic.levels().input
                    if elapsed >= nextCheck {
                        try mic.checkHealth()
                        nextCheck += 1
                    }
                }
                finish()
            } catch is CancellationError {
                // The button or sheet dismissal already stopped capture.
            } catch { cancel(); failure = error.localizedDescription }
        }
    }

    private func finish() {
        guard let url = pendingURL else { return }
        do {
            job?.cancel()
            try mic.endRecording()
            mic.stop()
            pendingURL = nil
            s.replaceTake(url)
            s.panel = nil
            s.preview(.demo)
        } catch { cancel(); failure = error.localizedDescription }
    }

    private func cancel() {
        job?.cancel()
        job = nil
        mic.stop()
        if let pendingURL { try? FileManager.default.removeItem(at: pendingURL) }
        pendingURL = nil
        elapsed = 0
        level = 0
    }
}
