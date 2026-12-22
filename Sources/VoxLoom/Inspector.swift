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
    var step: Float { unit == "st" ? 1 : 0.01 }
    var fraction: CGFloat { CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound)) }
    var readout: String {
        let scaled = Int((value * (unit == "st" ? 1 : 100)).rounded())
        return (range.lowerBound < 0 && scaled > 0 ? "+" : "") + String(scaled) + (unit == "st" ? " st" : "%")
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
    @State private var advanced = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Portrait(index: s.voice.art).frame(width: 52, height: 52).clipShape(Circle())
                    .overlay(Circle().stroke(.white.opacity(0.28), lineWidth: 1.5))
                VStack(alignment: .leading, spacing: 3) {
                    Text(s.voice.subtitle).face(10, .bold).tracking(1.6).foregroundStyle(Color.lavender)
                    Text(s.voice.name).face(21, .bold).lineLimit(1).minimumScaleFactor(0.7)
                }
                Spacer(minLength: 0)
                if s.active {
                    Label("实时", systemImage: "waveform")
                        .face(12, .bold).foregroundStyle(Color.mintGlow)
                        .padding(.horizontal, 11).frame(height: 32).tile(.white.opacity(0.12), 18)
                } else {
                    Button { s.preview(.demo) } label: {
                        Label(s.playback == .demo ? "停止" : "试听", systemImage: s.playback == .demo ? "stop.fill" : "play.fill")
                            .face(13, .semibold).padding(.horizontal, 14).frame(height: 34)
                            .tile(.white.opacity(0.15), 18)
                    }.help("使用本机合成语音试听，无需麦克风")
                }
            }
            Contour(level: s.outputMeter, active: s.active || s.playback != nil, seed: s.voice.art)
                .frame(minHeight: 40, idealHeight: 81, maxHeight: 116)
            HStack(spacing: 19) {
                ForEach([false, true], id: \.self) { mode in
                    Button { advanced = mode } label: {
                        Text(mode ? "进阶效果" : "基础调音").face(14, .semibold)
                            .foregroundColor(advanced == mode ? .white : .white.opacity(0.52))
                            .padding(.bottom, 11).overlay(alignment: .bottom) {
                                if mode == advanced { Capsule().fill(Color.lavender).frame(height: 2) }
                            }
                    }
                }
                Spacer()
                Button {
                    s.patch = s.voice.patch; s.gain = 1; s.enabled = true
                } label: {
                    Label("重置", systemImage: "arrow.counterclockwise")
                        .face(12).foregroundColor(.white.opacity(0.72)).padding(.bottom, 11)
                }
            }.overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.12)).frame(height: 1) }
            VStack(spacing: 6) {
                if advanced {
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
                    Fader(title: "音高", value: $s.patch.pitch, range: -12...12, unit: "st")
                    Spacer(minLength: 0)
                    Fader(title: "明亮度", value: $s.patch.tone, range: -1...1)
                    Spacer(minLength: 0)
                    Fader(title: "混响", value: $s.patch.reverb)
                    Spacer(minLength: 0)
                    Fader(title: "变声比例", value: $s.patch.mix)
                    Spacer(minLength: 0)
                    Fader(title: "输出音量", value: $s.gain, range: 0...2, accent: Color.mintGlow)
                }
            }.padding(.vertical, 17)
            HStack(spacing: 12) {
                Button { s.enabled.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "power").face(14, .bold)
                        Text(s.enabled ? "效果已开" : "效果已关").face(13, .semibold)
                    }.foregroundColor(s.enabled ? .mintGlow : .white.opacity(0.6))
                        .frame(maxWidth: .infinity, minHeight: 38).tile(.white.opacity(0.08), 11)
                }.help("开关声音效果，麦克风状态不变")
                Button { s.panel = .save } label: {
                    Label("另存音色", systemImage: "plus").face(13, .semibold)
                        .frame(maxWidth: .infinity, minHeight: 38).tile(Color(0x6d4de5), 11)
                }
            }
        }
        .foregroundColor(.white)
        .padding(.horizontal, 23).padding(.vertical, 22)
        .background {
            RoundedRectangle(cornerRadius: 24, style: .continuous).fill(
                RadialGradient(colors: [Color(0x46386c), Color(0x27243f), Color(0x202031)],
                               center: .topLeading, startRadius: 0, endRadius: 360))
        }
    }
}
