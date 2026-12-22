import SwiftUI
import StudioCore

extension Color {
    init(_ hex: Int) {
        self.init(.sRGB, red: Double(hex >> 16 & 255)/255, green: Double(hex >> 8 & 255)/255,
                  blue: Double(hex & 255)/255, opacity: 1)
    }
    static let ink = Color(0x1c1c2c)
    static let soft = Color(0x727387)
    static let violet = Color(0x6942eb)
    static let lavender = Color(0xbcabff)
    static let paper = Color(0xf6f6fa)
    static let stroke = Color(0xe4e4ec)
    static let mintGlow = Color(0x79f5c4)
    static let coral = Color(0xec475d)
}

extension View {
    func face(_ size: CGFloat, _ weight: Font.Weight = .medium) -> some View {
        font(.system(size: size, weight: weight, design: .rounded))
    }
    func tile(_ color: Color, _ radius: CGFloat = 12) -> some View {
        background(color, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct Tap: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.77 : 1)
            .scaleEffect(configuration.isPressed ? 0.975 : 1)
    }
}

struct Mark: View {
    var body: some View {
        HStack(spacing: 3) {
            ForEach([12, 25, 18, 31, 14].indices, id: \.self) { index in
                Capsule().frame(width: 4.8, height: CGFloat([12, 25, 18, 31, 14][index]))
            }
        }
        .foregroundStyle(LinearGradient(colors: [Color(0x9d6fff), .violet], startPoint: .top, endPoint: .bottom))
    }
}

enum Resources {
    static func url(_ name: String, ext: String) -> URL? {
        if let resource = Bundle.main.url(forResource: name, withExtension: ext) { return resource }
        let dir = ext == "pkg" ? "dist" : "Assets"
        let path = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(dir).appendingPathComponent(name).appendingPathExtension(ext)
        return FileManager.default.fileExists(atPath: path.path) ? path : nil
    }

    static let portraits: [NSImage] = {
        guard let url = url("Portraits", ext: "png"), let atlas = NSImage(contentsOf: url),
              let pic = atlas.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
        let w = pic.width/4, h = pic.height/3
        return (0..<12).compactMap { i in
            let rect = CGRect(x: i%4*w+1, y: i/4*h+1, width: w-2, height: h-2)
            return pic.cropping(to: rect).map { NSImage(cgImage: $0, size: .zero) }
        }
    }()
}

struct Portrait: View {
    let index: Int
    var body: some View {
        if Resources.portraits.indices.contains(index) {
            Image(nsImage: Resources.portraits[index]).resizable().scaledToFill()
        } else {
            Color.violet.overlay { Image(systemName: "waveform").font(.title).foregroundStyle(.white) }
        }
    }
}

struct TopBar: View {
    @EnvironmentObject private var s: Studio
    var body: some View {
        ZStack {
            HStack(spacing: 10) {
                Mark()
                Text("VoxLoom").face(24, .heavy).tracking(-0.8)
                Spacer()
                Button { s.panel = .shortcuts } label: {
                    Image(systemName: "keyboard").face(17).frame(width: 32, height: 30)
                }.help("快捷键")
                Button { s.refresh(); s.panel = .routing } label: {
                    Label("音频设置", systemImage: "slider.horizontal.3")
                        .face(13, .semibold).padding(.horizontal, 12).frame(height: 34)
                        .tile(.white, 11).overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.stroke))
                }.keyboardShortcut(",")
            }
            HStack(spacing: 4) {
                ForEach(SectionTab.allCases, id: \.self) { tab in
                    let active = s.tab == tab
                    Button {
                        if !s.active { s.stopPlayback() }
                        s.tab = tab
                    } label: {
                        Label(tab.rawValue, systemImage: tab.icon)
                            .face(14, .semibold).padding(.horizontal, 18).frame(height: 34)
                            .foregroundColor(active ? .violet : .soft)
                            .tile(active ? .white : .clear, 10)
                            .shadow(color: .black.opacity(active ? 0.06 : 0), radius: 2, y: 1)
                    }
                }
            }.padding(4).tile(Color(0xececf3), 14)
        }
    }
}

struct VoiceTile: View {
    @EnvironmentObject private var s: Studio
    @State private var hover = false
    @State private var deleting = false
    let item: Voice
    var selected: Bool { s.voice.id == item.id }
    var favorite: Bool { s.favorites.contains(item.id) }

    var body: some View {
        ZStack {
            Button { s.select(item) } label: {
                GeometryReader { geo in
                    ZStack(alignment: .bottomLeading) {
                        Portrait(index: item.art)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .scaleEffect(hover ? 1.04 : 1)
                        LinearGradient(stops: [
                            .init(color: .clear, location: 0.47),
                            .init(color: Color(0x100c21).opacity(0.73), location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                        HStack(spacing: 4) {
                            Text(item.name).lineLimit(1).face(15, .bold)
                            Spacer(minLength: 0)
                            if selected {
                                Image(systemName: "waveform").face(14, .bold)
                            }
                        }.padding(.horizontal, 13).padding(.bottom, 11)
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius: 21, style: .continuous).stroke(Color.violet, lineWidth: 3).padding(-3)
                        }
                    }
                }
            }.accessibilityLabel(item.name).accessibilityValue(selected ? "已选中" : "")
            VStack {
                HStack {
                    if selected {
                        Image(systemName: "checkmark").face(11, .heavy).frame(width: 23, height: 23)
                            .background(Color.violet, in: Circle()).overlay(Circle().stroke(.white, lineWidth: 1.5))
                    }
                    Spacer()
                    Button { s.toggleFavorite(item) } label: {
                        Image(systemName: favorite ? "heart.fill" : "heart").face(13, .bold)
                            .foregroundColor(favorite ? Color(0xff8299) : .white)
                            .frame(width: 26, height: 26).background(.black.opacity(0.26), in: Circle())
                    }.help(favorite ? "取消收藏" : "收藏音色").opacity(hover || favorite ? 1 : 0)
                }
                Spacer()
            }.padding(9)
        }
        .foregroundColor(.white)
        .onHover { over in withAnimation(.easeOut(duration: 0.16)) { hover = over } }
        .contextMenu {
            Button(favorite ? "取消收藏" : "收藏音色") { s.toggleFavorite(item) }
            if s.custom.contains(item) { Button("删除此音色", role: .destructive) { deleting = true } }
        }
        .confirmationDialog("删除「\(item.name)」？", isPresented: $deleting) {
            Button("删除", role: .destructive) { s.remove(item) }
        }
    }
}

struct Library: View {
    @EnvironmentObject private var s: Studio
    var body: some View {
        VStack(spacing: 15) {
            HStack(alignment: .center, spacing: 10) {
                Text("音色库").face(24, .bold)
                Text("\(s.listed.count)").face(13, .bold).foregroundColor(.soft)
                    .padding(.horizontal, 8).padding(.vertical, 3).tile(Color(0xeaeaf0), 7)
                Spacer()
                ForEach(Filter.allCases, id: \.self) { filter in
                    Button { s.filter = filter } label: {
                        Text(filter.rawValue).face(13, .semibold)
                            .padding(.horizontal, 11).frame(height: 29)
                            .foregroundColor(s.filter == filter ? .violet : .soft)
                            .tile(s.filter == filter ? Color(0xe9e4ff) : .clear, 9)
                    }
                }
                Rectangle().fill(Color.stroke).frame(width: 1, height: 17)
                Button {
                    if let next = s.listed.filter({ $0 != s.voice }).randomElement() { s.select(next) }
                } label: {
                    Image(systemName: "shuffle").face(16, .semibold).frame(width: 28, height: 28)
                }.help("随机切换").disabled(s.listed.count < 2)
            }.padding(.horizontal, 5)
            GeometryReader { geo in
                let width = (geo.size.width - 10 - 3 * 16) / 4
                let height = max(112, (geo.size.height - 10 - 2 * 16) / 3)
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: 16), count: 4), spacing: 16) {
                        ForEach(s.listed) { item in
                            VoiceTile(item: item).frame(width: width, height: min(width * 1.13, height))
                        }
                    }.padding(5)
                }.scrollIndicators(.never)
                .id(s.filter)
                .overlay {
                    if s.listed.isEmpty {
                        ContentUnavailableView(s.filter == .liked ? "还没有收藏" : "还没有自定义音色",
                            systemImage: s.filter == .liked ? "heart" : "slider.horizontal.3",
                            description: Text(s.filter == .liked ? "把鼠标移到封面上，点爱心收藏。" : "在右边调好声音，点击「另存音色」。"))
                    }
                }
            }
        }
    }
}
