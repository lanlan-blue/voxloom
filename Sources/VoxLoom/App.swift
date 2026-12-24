import SwiftUI
import StudioCore
import Combine

@main
struct VoxLoomApp: App {
    @StateObject private var studio = Studio()

    var body: some Scene {
        Window("织声 VoxLoom", id: "main") {
            MainView().environmentObject(studio).preferredColorScheme(.light)
                .onAppear { studio.prepare() }
                .onDisappear { studio.close() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in studio.close() }
        }
        .defaultSize(width: 1110, height: 775)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开音频文件…") { studio.chooseFile() }.keyboardShortcut("o")
                    .disabled(studio.exporting || studio.panel != nil)
            }
            CommandMenu("音色") {
                ForEach(0..<9) { i in
                    Button(Voice.featured[i].name) { studio.select(Voice.featured[i]) }
                        .keyboardShortcut(KeyEquivalent(Character(String(i + 1))))
                        .disabled(studio.panel != nil)
                }
            }
            CommandMenu("音效") {
                ForEach(0..<6) { i in
                    Button(Pad.names[i]) { studio.trigger(i) }
                        .keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: .option)
                        .disabled(studio.panel != nil)
                }
            }
        }
    }
}

struct MainView: View {
    @EnvironmentObject private var s: Studio
    private let clock = Timer.publish(every: 1/24, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            TopBar().frame(height: 62).padding(.horizontal, 29)
            HStack(alignment: .top, spacing: 25) {
                Group {
                    switch s.tab {
                    case .voices: Library()
                    case .pads: Soundboard()
                    case .files: FileStudio()
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                GeometryReader { area in
                    Inspector(availableHeight: area.size.height)
                        .frame(width: area.size.width, height: area.size.height)
                }.frame(width: 337)
            }.padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 21)
            Transport()
        }
        .frame(minWidth: 976, maxWidth: 1340, minHeight: 685, maxHeight: 928)
        .foregroundColor(.ink).background(Color.paper.ignoresSafeArea())
        .overlay(alignment: .bottom) { status.padding(.bottom, 96) }
        .buttonStyle(Tap()).tint(Color.violet)
        .onReceive(clock) { _ in if s.active || s.playback != nil { s.tick() } }
        .sheet(item: $s.panel) { panel in
            Group {
                switch panel {
                case .routing: Routing()
                case .save: PresetEditor()
                case .shortcuts: Shortcuts()
                case .match: MatchSheet()
                case .neural: NeuralSheet()
                case .sample: SampleSheet()
                }
            }.environmentObject(s).tint(Color.violet).preferredColorScheme(.light)
        }
        .alert(item: $s.notice) { notice in
            if notice.permission {
                return Alert(title: Text(notice.title), message: Text(notice.message),
                      primaryButton: .default(Text("打开系统设置")) {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                      }, secondaryButton: .cancel(Text("取消")))
            }
            return Alert(title: Text(notice.title), message: Text(notice.message), dismissButton: .default(Text("好")))
        }
        .alert("已佩戴耳机？", isPresented: $s.monitorWarning) {
            Button("取消", role: .cancel) {}
            Button("开启耳返") { s.setMonitor(true) }
        } message: {
            Text("耳返将播放到「\(s.monitor?.name ?? "监听设备")」。请先接好耳机并降低音量，扬声器外放可能产生啸叫。")
        }
    }

    @ViewBuilder var status: some View {
        if let url = s.saved {
            HStack(spacing: 14) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.mintGlow)
                Text("已保存 \(url.lastPathComponent)").lineLimit(1)
                Button("在 Finder 显示") { NSWorkspace.shared.activateFileViewerSelecting([url]); s.saved = nil }
                    .foregroundStyle(Color.lavender)
                Button { s.saved = nil } label: { Image(systemName: "xmark") }
            }.face(13, .semibold).foregroundColor(.white).padding(14).tile(.ink, 14).shadow(radius: 7)
        } else if s.active && s.cable == nil && !s.monitoring && s.recording == nil {
            Text("麦克风已启动。可开启耳返或录音，当前没有声音发送到其他应用。")
                .face(12).foregroundStyle(.white).padding(10).tile(.ink)
        }
    }
}
