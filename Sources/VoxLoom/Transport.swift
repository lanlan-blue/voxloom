import SwiftUI
import AudioKitCore
import StudioCore

struct Meter: View {
    var value: Float
    var body: some View {
        GeometryReader { geo in
            let width = CGFloat(max(0, min(1, 1 + log10(max(0.00001, value)) / 3)))
            ZStack(alignment: .leading) {
                Capsule().fill(Color(0xededf4))
                Capsule().fill(LinearGradient(colors: [Color(0x7d5cff), Color(0x45cab3)],
                                              startPoint: .leading, endPoint: .trailing))
                    .frame(width: geo.size.width * width)
            }
        }.frame(height: 4)
    }
}

struct RouteLabel: View {
    var icon: String, title: String, value: String
    var meter: Float
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).face(17, .medium).foregroundStyle(Color.violet)
                .frame(width: 39, height: 39).tile(Color(0xf1edff), 12)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).face(11).foregroundStyle(Color.soft)
                HStack(spacing: 5) {
                    Text(value).face(13, .semibold).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down").face(10, .bold).foregroundStyle(Color.soft)
                }
                Meter(value: meter)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct Transport: View {
    @EnvironmentObject private var s: Studio

    var body: some View {
        HStack(spacing: 21) {
            Button { s.refresh(); s.panel = .routing } label: {
                RouteLabel(icon: "mic.fill", title: "麦克风输入",
                           value: s.input?.name ?? "选择麦克风", meter: s.inputMeter)
            }
            Image(systemName: "chevron.right.2").face(12, .bold).foregroundStyle(Color(0xb4b3c3))
            Button { s.refresh(); s.panel = .routing } label: {
                RouteLabel(icon: "cable.connector", title: "虚拟声卡输出",
                           value: s.cable?.name ?? "未连接 · 点击设置", meter: s.cable == nil ? 0 : s.outputMeter)
            }
            Divider().frame(height: 38)
            Button { s.toggleMonitor() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "headphones").face(16, .semibold)
                    Text("耳返").face(13, .semibold)
                    Capsule().fill(s.monitoring ? Color.violet : Color(0xd2d2de)).frame(width: 34, height: 20)
                        .overlay(alignment: s.monitoring ? .trailing : .leading) {
                            Circle().fill(.white).padding(2)
                        }
                }
            }.disabled(s.pending || s.recording != nil).opacity(s.recording == nil ? 1 : 0.6)
                .help("把变声后的声音送到监听设备。请先戴好耳机。")
            Button { s.toggleRecording() } label: {
                HStack(spacing: 6) {
                    Image(systemName: s.recording == nil ? "record.circle" : "stop.circle.fill")
                        .face(19, .semibold).foregroundColor(.coral)
                    if let start = s.recording {
                        Text(start, style: .timer).monospacedDigit().frame(width: 55)
                    } else { Text("录音").face(13, .semibold) }
                }
            }.opacity(s.active ? 1 : 0.5).disabled(!s.active || s.exporting)
                .help(!s.active ? "请先启动麦克风" : (s.neural == nil ? "保存变声后的 WAV 录音" : "录制 AI 变声后的 WAV。说完请等半秒再停止录音，避免截掉句尾。"))
            Button { s.toggleLive() } label: {
                Label(s.active ? "停止变声" : (s.pending ? "正在准备" : (s.neural != nil ? "启动 AI 变声" : "启动变声")),
                      systemImage: s.active ? "stop.fill" : "mic.fill")
                    .face(16, .bold).foregroundStyle(.white)
                    .frame(width: 156, height: 48).tile(s.active ? .coral : .violet, 15)
                    .shadow(color: (s.active ? Color.coral : Color.violet).opacity(0.21), radius: 7, y: 3)
            }.disabled(s.pending && !s.active).keyboardShortcut(.return, modifiers: .command)
                .help(s.active && s.neural != nil ? "立即停麦。显示的延迟包含 AI 模型、缓冲和移调，不含设备和通话软件延迟。" : "⌘ ↩ 启动或停止变声")
        }.padding(.horizontal, 26).frame(height: 88)
            .background(.white).overlay(alignment: .top) { Divider() }
    }
}

struct Routing: View {
    @EnvironmentObject private var s: Studio
    @Environment(\.dismiss) var dismiss
    @State private var install = false
    @State private var missing = false

    private func menu(_ title: String, devices: [SoundDevice], selection: Binding<String>, optional: Bool = false) -> some View {
        HStack {
            Text(title).face(14, .semibold).frame(width: 90, alignment: .leading)
            Picker(title, selection: selection) {
                if optional || devices.isEmpty { Text(optional ? "不发送 · 仅本地" : "未找到设备").tag("") }
                ForEach(devices) { d in
                    Text("\(d.name)  ·  \(String(format: "%g", d.sampleRate/1000)) kHz").tag(d.uid)
                }
            }.labelsHidden().frame(maxWidth: .infinity).disabled(s.active || s.pending)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 19) {
            HStack {
                Text("音频设置").face(23, .bold)
                Spacer()
                Button("刷新设备", systemImage: "arrow.clockwise") { s.refresh() }.disabled(s.active || s.pending)
            }
            if s.active {
                Text("请先停止变声，再切换设备。").foregroundStyle(Color.violet)
            }
            menu("麦克风输入", devices: s.inputs, selection: $s.micID)
            menu("虚拟声卡", devices: s.outputs, selection: $s.cableID, optional: true)
            menu("耳返设备", devices: s.monitors, selection: $s.monitorID)
            VStack(alignment: .leading, spacing: 10) {
                Label("把声音送到通话或直播", systemImage: "cable.connector").face(15, .bold)
                Text("1. 安装 VoxLoom Cable 并重启 Mac。已有 BlackHole 可直接选用。")
                Text("2. 上方选择虚拟声卡，点击「完成」，然后启动变声。")
                Text("3. 在通话软件或 OBS 中，把麦克风设为「\(s.cable?.name ?? "VoxLoom Cable")」。扬声器选耳机，避免回声。")
                Text("虚拟声卡是共享通道，接收软件会听到所有写入该声卡的声音。").foregroundStyle(Color.soft)
                HStack {
                    Button("安装 VoxLoom Cable…") { install = true }.disabled(s.active || s.pending)
                    Link("BlackHole 官网", destination: URL(string: "https://github.com/ExistentialAudio/BlackHole")!)
                }.padding(.top, 4)
                if missing { Text("找不到安装包，请在项目 dist 目录打开 VoxLoomCable.pkg。").foregroundStyle(Color.coral) }
            }
            .face(13).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            .padding(18).frame(maxWidth: .infinity, alignment: .leading).tile(Color.paper, 14)
            HStack {
                Text("应用不会更改系统默认音频设备。").face(12).foregroundStyle(Color.soft)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(28).frame(width: 510).background(.white)
        .alert("打开系统安装器？", isPresented: $install) {
            Button("取消", role: .cancel) {}
            Button("打开安装器") {
                if let file = Resources.url("VoxLoomCable", ext: "pkg") { missing = !NSWorkspace.shared.open(file) }
                else { missing = true }
            }
        } message: {
            Text("此可选驱动需要管理员授权，安装后请重启 Mac。当前安装包未经过 Apple 公证。仅使用来自可信来源的构建。")
        }
    }
}

struct PresetEditor: View {
    @EnvironmentObject private var s: Studio
    @State private var name = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("另存音色").face(21, .bold)
            HStack(spacing: 14) {
                Portrait(index: s.voice.art).frame(width: 58, height: 58).clipShape(RoundedRectangle(cornerRadius: 14))
                TextField("取个名字，最多 16 个字", text: $name).textFieldStyle(.roundedBorder)
            }
            Text("音色和调音参数保存在这台 Mac 上。输出音量为全局设置。").face(12).foregroundStyle(Color.soft)
            HStack {
                Spacer()
                Button("取消") { s.panel = nil }.keyboardShortcut(.cancelAction)
                Button("保存") { s.save(name) }.keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 16)
            }
        }.padding(26).frame(width: 410)
    }
}

struct Shortcuts: View {
    @EnvironmentObject private var s: Studio
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("键盘快捷键").face(22, .bold)
            Text("在织声窗口中使用，⌘ 1–3 对应熊二、奶龙、奶娃").foregroundStyle(Color.soft)
            ForEach([("启动或停止变声", "⌘ ↩"), ("熊二至蜡笔小新", "⌘ 1 – 9"),
                     ("音色库翻页", "⌘ [ / ]"), ("触发音效", "⌥ 1 – 6"), ("选择音频文件", "⌘ O"),
                     ("音频设置", "⌘ ,")], id: \.0) { item in
                HStack {
                    Text(item.0)
                    Spacer()
                    Text(item.1).face(14, .bold).foregroundStyle(Color.violet)
                        .padding(.horizontal, 10).padding(.vertical, 5).tile(Color.paper, 8)
                }
            }
            HStack { Spacer(); Button("完成") { s.panel = nil }.keyboardShortcut(.defaultAction) }
        }.padding(26).frame(width: 360)
    }
}
