import SwiftUI
import StudioCore

struct Soundboard: View {
    @EnvironmentObject private var s: Studio
    let icons = ["sparkles", "trophy.fill", "bolt.fill", "music.quarternote.3", "bubbles.and.sparkles.fill", "exclamationmark.triangle.fill"]
    let colors = [0x704ae9, 0xc07221, 0x2771d6, 0xad4284, 0x008881, 0xce4742]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("音效板").face(24, .bold)
            Text(s.active ? "音效将混入已启用的输出与录音，使用 ⌥ 1–6 随时触发。" : "点击试听。启动变声后，音效将和人声一起输出。")
                .face(14).foregroundColor(.soft)
            GeometryReader { geo in
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3), spacing: 14) {
                    ForEach(0..<6) { i in
                        let color = Color(colors[i])
                        let playing = s.pulse == i
                        Button { s.trigger(i) } label: {
                            VStack(spacing: 14) {
                                Image(systemName: icons[i]).face(36, .medium).frame(height: 48)
                                Text(Pad.names[i]).face(18, .bold)
                                Text("⌥ \(i+1)").face(12, .bold)
                                    .padding(.horizontal, 9).padding(.vertical, 4).tile(.white.opacity(0.44), 7)
                            }.frame(maxWidth: .infinity).frame(height: (geo.size.height - 14)/2)
                                .foregroundStyle(playing ? .white : color)
                                .tile(playing ? color : color.opacity(0.11), 21)
                        }
                    }
                }
            }
        }.padding(5)
    }
}

struct FileStudio: View {
    @EnvironmentObject private var s: Studio
    @State private var over = false
    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack {
                Text("文件变声").face(24, .bold)
                Spacer()
                Menu {
                    ForEach(Voice.featured + s.custom) { item in
                        Button(item.name) { s.select(item) }
                    }
                } label: { Text("音色 · " + s.voice.name) }.fixedSize()
            }
            Text("所有处理在本机完成。导出为单声道 WAV，保留源采样率。")
                .face(14).foregroundColor(.soft)
            Button { s.chooseFile() } label: {
                VStack(spacing: 15) {
                    Image(systemName: s.file == nil ? "square.and.arrow.down" : "waveform")
                        .face(39, .medium).foregroundStyle(Color.violet)
                    Text(s.file?.lastPathComponent ?? "拖入音频，或点击选择文件")
                        .face(18, .semibold).lineLimit(2).truncationMode(.middle).padding(.horizontal, 16)
                    Text(s.file == nil ? "WAV   /   MP3   /   M4A   /   AIFF   /   FLAC" :
                            "\(String(format: "%.1f", s.duration)) 秒   ·   点击更换文件")
                        .face(13).foregroundStyle(Color.soft)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .tile(over ? Color(0xeee8ff) : .white, 18)
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.lavender, style: StrokeStyle(lineWidth: 1.5, dash: [6,5])))
            }.disabled(s.exporting)
                .dropDestination(for: URL.self) { urls, _ in
                    guard let first = urls.first, first.isFileURL, !s.exporting else { return false }
                    s.load(first); return true
                } isTargeted: { over = $0 }
            ProgressView(value: s.progress).tint(Color.violet)
            HStack(spacing: 13) {
                ForEach([false, true], id: \.self) { wet in
                    let playing = s.playback == .file(wet)
                    Button { s.preview(.file(wet)) } label: {
                        Label(playing ? "停止" : (wet ? "听效果" : "听原声"), systemImage: playing ? "stop.fill" : "play.fill")
                            .face(14, .semibold).frame(maxWidth: .infinity, minHeight: 43)
                            .foregroundColor(Color.violet).tile(Color(0xece7ff))
                    }
                }
            }.disabled(s.file == nil || s.active || s.pending).opacity(s.file == nil || s.active ? 0.5 : 1)
            Text(s.active ? "请停止实时变声后试听文件。" : "每次最多试听前 15 秒，导出时处理完整文件。")
                .face(12).foregroundColor(.soft)
            Button { s.export() } label: {
                Label(s.exporting ? "取消导出" : "导出 WAV", systemImage: s.exporting ? "stop.fill" : "square.and.arrow.up")
                    .face(15, .bold).foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 46)
                    .tile(.violet)
            }.disabled(s.file == nil || s.recording != nil).opacity(s.file == nil || s.recording != nil ? 0.5 : 1)
        }.padding(5)
    }
}
