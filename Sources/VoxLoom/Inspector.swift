import SwiftUI
import StudioCore

struct Contour: View {
    var level: Float
    var active: Bool
    var seed: Int

    var body: some View {
        TimelineView(.animation(minimumInterval: 1/24, paused: !active)) { timeline in
            Canvas { canvas, size in
                draw(canvas: &canvas, size: size, date: timeline.date)
            }
        }.accessibilityHidden(true)
    }

    private func draw(canvas: inout GraphicsContext, size: CGSize, date: Date) {
        let t: Double = active ? date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 500) * 4 : 0
        let amplitude: Double = active ? 0.06 + min(1.05, sqrt(Double(level)) * 1.8) : 0.86
        let mid = Double(size.height)/2
        for row in 0..<31 {
            var path = Path()
            let q = Double(row)/30
            for i in 0...160 {
                let x = Double(i)/160
                let peak = exp(-pow((x - 0.48) * 3.7, 2))
                let wave = sin(x * (10 + Double(seed) * 0.5) + 4.8 * q + t) * 0.67
                    + sin(x * 20 - q * 3 + t * 0.37) * 0.35
                let y = mid * (1 + amplitude * (wave + (q - 0.5)*0.5) * peak)
                let pt = CGPoint(x: x * Double(size.width), y: y)
                if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
            let shade = Gradient(colors: [
                Color(0x7450ff).opacity(0.06), Color(0xd89cff),
                Color(0x9194ff), Color(0x6bf2ed), Color(0x45a7ff).opacity(0.04)
            ])
            canvas.opacity = row == 0 || row == 30 ? 0.96 : 0.26 + q * 0.29
            canvas.stroke(path, with: .linearGradient(shade, startPoint: .zero,
                endPoint: CGPoint(x: size.width, y: 0)), lineWidth: 0.95)
        }
    }
}

struct Fader: View {
    var title: String
    @Binding var value: Float
    var range: ClosedRange<Float> = 0...1
    var unit = "%"
    var accent = Color.lavender
    var step: Float { unit == "st" ? 0.1 : 0.01 }
    var fraction: CGFloat { CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound)) }
    var readout: String {
        if unit == "st" { return String(format: "%+.1f st", value) }
        let scaled = Int((value * 100).rounded())
        return (range.lowerBound < 0 && scaled > 0 ? "+" : "") + String(scaled) + "%"
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(title).face(13, .medium)
                Spacer()
                Text(readout).face(12, .semibold).monospacedDigit().foregroundColor(accent)
            }
            GeometryReader { geo in
                let w = max(1, geo.size.width - 12)
                let center = range.lowerBound < 0 ? w/2 : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.16)).frame(height: 4)
                    Capsule().fill(accent).frame(width: abs(fraction*w - center), height: 4)
                        .offset(x: min(center, fraction*w) + 6)
                    Circle().fill(.white).frame(width: 12, height: 12)
                        .shadow(color: .black.opacity(0.3), radius: 2, y: 1).offset(x: fraction*w)
                }
                .frame(height: 16).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                    let ratio = Float(max(0, min(1, (event.location.x - 6) / w)))
                    let v = range.lowerBound + ratio * (range.upperBound - range.lowerBound)
                    value = max(range.lowerBound, min(range.upperBound, (v/step).rounded() * step))
                })
            }.frame(height: 16)
        }.accessibilityElement(children: .ignore).accessibilityLabel(title)
            .accessibilityValue(readout).accessibilityAdjustableAction { direction in
                value = min(range.upperBound, max(range.lowerBound, value + (direction == .increment ? step : -step)))
            }
    }
}

struct Inspector: View {
    @EnvironmentObject private var s: Studio
    let availableHeight: CGFloat
    @State private var pane = "声线"
    @State private var showNotes = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Portrait(index: s.voice.art).frame(width: 52, height: 52).clipShape(Circle())
                    .overlay(Circle().stroke(.white.opacity(0.28), lineWidth: 1.5))
                VStack(alignment: .leading, spacing: 3) {
                    if let model = s.neural, model.workerRole != nil {
                        Text(model.engineName + (model.rvcRole == "labixiaoxin" ? " · 日版候选" : " · 版本待核")).face(12, .bold).foregroundColor(.mintGlow)
                            .help("已加载本机角色权重。配音版本未经核实，切换角色前请停麦。")
                    } else if s.neural != nil {
                        Menu {
                            Text("已绑定 · " + (s.neural?.source ?? ""))
                            Divider()
                            ForEach(NeuralMode.allCases, id: \.rawValue) { mode in
                                Button {
                                    s.setAIMode(mode)
                                } label: {
                                    if mode == s.aiMode { Label(mode.name, systemImage: "checkmark") }
                                    else { Text(mode.name) }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text("AI · " + s.aiMode.name).lineLimit(1)
                                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                            }.face(12, .bold).foregroundStyle(Color.mintGlow)
                        }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(Color.mintGlow).accentColor(Color.mintGlow)
                        .disabled(s.active || s.pending)
                        .help(s.active ? "请停麦后切换 AI 模式" : "MeanVC2 · 切换通话与音质模式")
                    } else {
                        Text((s.voice.art >= 12 && s.voice.subtitle != "CUSTOM" ? "拟声 · " : "") + s.voice.subtitle)
                            .face(11, .semibold).tracking(0.6).foregroundStyle(Color.lavender).lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        Text(s.voice.name).face(21, .bold).lineLimit(1).minimumScaleFactor(0.7)
                        Button { showNotes = true } label: {
                            Image(systemName: "info.circle").face(13).foregroundColor(.lavender)
                        }.help("表演提示与网络参考").popover(isPresented: $showNotes) {
                            PerformanceNotes(item: s.voice, profile: s.neural)
                        }
                    }
                }
                Spacer(minLength: 0)
                if s.active {
                    Label(s.pending ? "切换中" : (s.latencyMS > 0 ? "约 \(s.latencyMS) ms" : "实时"), systemImage: "waveform")
                        .face(12, .bold).foregroundStyle(Color.mintGlow)
                        .padding(.horizontal, 11).frame(height: 32).tile(.white.opacity(0.12), 18)
                        .help("估算模型、缓冲与后期耗时，不含设备和通话软件延迟。")
                } else {
                    Button { s.preview(.demo) } label: {
                        Label(s.playback == .demo ? (s.preparing ? "准备中" : "停止") : "试听",
                              systemImage: s.playback == .demo ? "stop.fill" : "play.fill")
                            .face(13, .semibold).padding(.horizontal, 14).frame(height: 34)
                            .tile(.white.opacity(0.15), 18)
                    }.help("使用下方选择的素材试听，无需麦克风")
                }
            }
            if !s.active {
                HStack(spacing: 4) {
                    ForEach(Audition.allCases, id: \.self) { option in
                        Button {
                            if option == .local {
                                if let url = s.auditionFile, s.audition != .local { s.useRecording(url) }
                                else { s.chooseAudition() }
                            } else { s.audition = option }
                        } label: {
                            HStack(spacing: 4) {
                                Text(option.rawValue).lineLimit(1).minimumScaleFactor(0.85)
                            }.face(12, .semibold).frame(maxWidth: .infinity, minHeight: 25)
                                .foregroundColor(s.audition == option ? .white : .white.opacity(0.62))
                                .tile(s.audition == option ? Color.white.opacity(0.17) : .clear, 7)
                        }.help(option == .local ? (s.auditionFile?.lastPathComponent ?? "选择本机音频") + " · 再点可更换" :
                            option == .line ? s.voice.performance.line : Performance.comparison.line)
                    }
                    Button {
                        s.stopPlayback()
                        s.refresh()
                        s.panel = .sample
                    } label: {
                        Label("试说", systemImage: "mic.fill")
                            .face(12, .semibold).foregroundColor(.mintGlow)
                            .frame(width: 58, height: 25).tile(.white.opacity(0.08), 7)
                    }.disabled(s.pending)
                        .help("录一句自己的声音，换角色听效果。仅在本机临时保存。")
                }.padding(3).tile(.black.opacity(0.13), 10).padding(.top, 12)
            }
            Contour(level: s.outputMeter, active: s.active || s.playback != nil, seed: s.voice.art)
                .frame(height: max(22, min(116, availableHeight - (s.active ? 438 : 481))))
            HStack(spacing: 10) {
                ForEach(["声线", "基础", "效果"], id: \.self) { mode in
                    Button { pane = mode } label: {
                        Text(mode).face(14, .semibold)
                            .foregroundColor(pane == mode ? .white : .white.opacity(0.52))
                            .padding(.bottom, 11).overlay(alignment: .bottom) {
                                if mode == pane { Capsule().fill(Color.lavender).frame(height: 2) }
                            }
                    }
                }
                Spacer()
                if (12..<24).contains(s.voice.art), let url = s.voice.performance.reference {
                    Button { NSWorkspace.shared.open(url) } label: {
                        Label("原片", systemImage: "arrow.up.right.square").fixedSize()
                            .face(12, .semibold).foregroundColor(.mintGlow).padding(.bottom, 11)
                    }.help("在浏览器打开正版播出页。应用不会截录网页音频。")
                }
                Button {
                    s.patch = s.preset(s.voice); s.gain = 1; s.enabled = true
                } label: {
                    Label("重置", systemImage: "arrow.counterclockwise").fixedSize()
                        .face(12).foregroundColor(.white.opacity(0.72)).padding(.bottom, 11)
                }
            }.overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.12)).frame(height: 1) }
            VStack(spacing: pane == "声线" ? 3 : 6) {
                if pane == "声线" {
                    Fader(title: "音高", value: $s.patch.pitch, range: -12...12, unit: "st")
                    Spacer(minLength: 0)
                    Fader(title: "共振峰", value: $s.patch.formant, range: -6...6, unit: "st")
                        .help("向左更圆厚，向右更细亮，保留当前音高")
                    Spacer(minLength: 0)
                    Fader(title: "鼻音", value: $s.patch.nasal)
                    Spacer(minLength: 0)
                    Fader(title: "气声", value: $s.patch.breath)
                    Spacer(minLength: 0)
                    Fader(title: "语调起伏", value: $s.patch.wobble)
                    Spacer(minLength: 0)
                    Fader(title: "尾音走向", value: $s.patch.tail, range: -1...1, accent: Color.mintGlow)
                        .help("声音变轻时，向左压低尾音，向右上挑。咬字和方言仍由你控制。")
                } else if pane == "效果" {
                    Fader(title: "机械感", value: $s.patch.robot)
                    Spacer(minLength: 0)
                    Fader(title: "无线电", value: $s.patch.radio)
                    Spacer(minLength: 0)
                    Fader(title: "失真", value: $s.patch.drive)
                    Spacer(minLength: 0)
                    Fader(title: "回声", value: $s.patch.echo)
                    Spacer(minLength: 0)
                    Fader(title: "噪声门", value: $s.patch.gate)
                } else {
                    if s.patch.referenceHz > 0 {
                        Fader(title: "音域适配", value: $s.patch.adapt, accent: Color.mintGlow)
                            .help("根据连续说话的音高自动补偿，保留声调起伏。向左拉到底可关闭。")
                        Spacer(minLength: 0)
                    }
                    Fader(title: "低吼", value: $s.patch.growl)
                    Spacer(minLength: 0)
                    Fader(title: "明亮度", value: $s.patch.tone, range: -1...1)
                    Spacer(minLength: 0)
                    Fader(title: "混响", value: $s.patch.reverb)
                    Spacer(minLength: 0)
                    Fader(title: "变声比例", value: $s.patch.mix)
                    Spacer(minLength: 0)
                    Fader(title: "输出音量", value: $s.gain, range: 0...2, accent: Color.mintGlow)
                }
            }.padding(.vertical, 12)
            HStack(spacing: 12) {
                Button { s.enabled.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "power").face(14, .bold)
                        Text(s.neural == nil ? (s.enabled ? "效果已开" : "效果已关") : (s.enabled ? "后期已开" : "后期已关")).face(13, .semibold)
                    }.foregroundColor(s.enabled ? .mintGlow : .white.opacity(0.6))
                        .frame(maxWidth: .infinity, minHeight: 38).tile(.white.opacity(0.08), 11)
                }.help(s.neural == nil ? "开关声音效果，麦克风状态不变" : "只开关调音台后期，AI 保持运行。可停麦后在「AI 变声」中关闭。")
                Button { s.panel = .save } label: {
                    Label("另存音色", systemImage: "plus").face(13, .semibold)
                        .frame(maxWidth: .infinity, minHeight: 38).tile(Color(0x6d4de5), 11)
                }
            }
        }
        .foregroundColor(.white)
        .padding(.horizontal, 23).padding(.vertical, 19)
        .background {
            RoundedRectangle(cornerRadius: 24, style: .continuous).fill(
                RadialGradient(colors: [Color(0x46386c), Color(0x27243f), Color(0x202031)],
                               center: .topLeading, startRadius: 0, endRadius: 360))
        }
    }
}

struct PerformanceNotes: View {
    var item: Voice
    var profile: NeuralVoice?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(item.name + " · 试着这样说").face(16, .bold)
            Text("「\(item.performance.line)」").face(14, .semibold).foregroundColor(.violet)
            Text(item.performance.cue).face(13)
            if let link = item.performance.reference {
                Link(destination: link) {
                    Label((12..<24).contains(item.art) ? "打开动画播出页" : "浏览器中听参考", systemImage: "arrow.up.right.square")
                        .foregroundColor(.violet).face(13, .semibold)
                }
            }
            if let profile {
                Text("当前绑定 · \(profile.source)").face(13, .semibold).foregroundColor(.violet)
            } else {
                Text("当前使用普通拟声参数").face(13, .semibold).foregroundColor(.violet)
            }
            if ["xionger", "xiongda"].contains(item.id) {
                Link("央视《甜蜜的战斗》· 熊二报信，熊大回应", destination: URL(string: "https://tv.cctv.com/2014/12/23/VIDE1419341591963141.shtml")!)
                    .face(12).foregroundColor(.violet)
            } else if (12..<24).contains(item.art) && item.performance.reference == nil {
                Text("未确认对应的原动画版本。").face(12).foregroundColor(.soft)
            }
            Text("「系统朗读」和「同句对比」会处理电脑朗读声。选「试说」听自己的声音。打开播出页不会更改当前声线。")
                .face(12).foregroundColor(.soft)
        }.fixedSize(horizontal: false, vertical: true).frame(width: 266, alignment: .leading)
            .padding(19).foregroundColor(.ink)
    }
}
