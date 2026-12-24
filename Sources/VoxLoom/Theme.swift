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

    static let portraits: [NSImage?] = ["Portraits", "Toons", "Actors"].flatMap { name -> [NSImage?] in
        guard let url = url(name, ext: "png"), let atlas = NSImage(contentsOf: url),
              let pic = atlas.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return Array(repeating: nil, count: 12)
        }
        let w = pic.width/4, h = pic.height/3
        return (0..<12).map { i in
            let rect = CGRect(x: i%4*w+1, y: i/4*h+1, width: w-2, height: h-2)
            return pic.cropping(to: rect).map { NSImage(cgImage: $0, size: .zero) }
        }
    }
}

struct Portrait: View {
    let index: Int
    var body: some View {
        if Resources.portraits.indices.contains(index), let picture = Resources.portraits[index] {
            Image(nsImage: picture).resizable().scaledToFill()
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
                            if let profile = s.ai(for: item) {
                                Text(profile.badge).face(10, .heavy).lineLimit(1).minimumScaleFactor(0.8).foregroundColor(Color(0x153638))
                                    .padding(.horizontal, 5).frame(height: 16).tile(.mintGlow, 5)
                                    .accessibilityLabel("已启用 AI，" + profile.source)
                            }
                            Spacer(minLength: 0)
                            if selected && s.ai(for: item) == nil {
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
                    if hover && !s.active && !s.pending {
                        let playing = selected && s.playback == .demo
                        Button {
                            if !selected { s.select(item) }
                            s.preview(.demo)
                        } label: {
                            Image(systemName: playing ? "stop.fill" : "play.fill").face(12, .bold)
                                .frame(width: 28, height: 28).background(Color.violet, in: Circle())
                                .overlay(Circle().stroke(.white, lineWidth: 1.5))
                        }.help(playing ? "停止试听" : "试听「\(item.name)」")
                    } else if selected {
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
            if let url = item.performance.reference {
                Button((12..<24).contains(item.art) ? "打开动画播出页…" : "打开网络参考…") { NSWorkspace.shared.open(url) }
            }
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
    @FocusState private var editing: Bool

    var body: some View {
        let pool = s.listed
        let size = Studio.pageSize
        let total = max(1, (pool.count + size - 1) / size)
        let page = min(total - 1, s.page)
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Text("音色库").face(24, .bold)
                Text("\(pool.count)").face(13, .bold).foregroundColor(.soft)
                    .padding(.horizontal, 8).padding(.vertical, 3).tile(Color(0xeaeaf0), 7)
                Spacer()
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").face(13, .semibold).foregroundColor(.soft)
                    TextField("搜角色、拼音或风格", text: $s.search)
                        .textFieldStyle(.plain).face(13).focused($editing)
                        .onExitCommand { s.search = ""; editing = false }
                    if !s.search.isEmpty {
                        Button { s.search = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundColor(.soft)
                        }.help("清除搜索")
                    }
                }.padding(.horizontal, 11).frame(maxWidth: 206, minHeight: 33).tile(.white, 11)
                    .overlay(RoundedRectangle(cornerRadius: 11).stroke(editing ? Color.lavender : Color.stroke))
                Button {
                    s.stopPlayback()
                    s.panel = .neural
                } label: {
                    Label("AI 变声", systemImage: "sparkles")
                        .face(13, .semibold).foregroundColor(.white)
                        .padding(.horizontal, 12).frame(height: 33).tile(Color.violet, 11)
                }.disabled(s.active || s.pending).help("为当前角色导入或管理 AI 声线")
                Button {
                    s.stopPlayback()
                    s.panel = .match
                } label: {
                    Label(s.adjustment == nil ? "参考调音" : "固定补偿", systemImage: "waveform.badge.plus")
                        .face(13, .semibold).foregroundColor(.violet)
                        .padding(.horizontal, 12).frame(height: 33).tile(Color(0xece7ff), 11)
                }.disabled(s.pending || s.active).help("从参考音频估算调音台参数，不替换 AI 声线")
            }.padding(.horizontal, 5)
            HStack(spacing: 3) {
                ForEach(Filter.allCases, id: \.self) { filter in
                    Button { s.filter = filter } label: {
                        Text(filter.rawValue).face(13, .semibold).lineLimit(1)
                            .padding(.horizontal, 10).frame(height: 28)
                            .foregroundColor(s.filter == filter ? .violet : .soft)
                            .tile(s.filter == filter ? Color(0xe6e0ff) : .clear, 9)
                    }
                }
                Spacer(minLength: 0)
                Button {
                    if let next = pool.filter({ $0 != s.voice }).randomElement() { s.select(next) }
                } label: {
                    Image(systemName: "shuffle").face(15, .semibold).frame(width: 26, height: 28)
                }.help("随机切换").disabled(pool.count < 2)
                Rectangle().fill(Color.stroke).frame(width: 1, height: 17).padding(.horizontal, 5)
                Button { s.page = max(page - 1, 0) } label: { arrow("left", page > 0) }
                    .disabled(page == 0).help("上一页").keyboardShortcut("[")
                Text("\(page + 1) / \(total)").face(12, .bold).monospacedDigit()
                    .foregroundStyle(Color.soft).frame(minWidth: 38)
                Button { s.page = min(page + 1, total - 1) } label: { arrow("right", page < total - 1) }
                    .disabled(page + 1 == total).help("下一页").keyboardShortcut("]")
            }.padding(.horizontal, 5)
            GeometryReader { geo in
                let width = (geo.size.width - 10 - 3 * 14) / 4
                let height = (geo.size.height - 10 - 2 * 14) / 3
                if pool.isEmpty {
                    if !s.search.isEmpty {
                        ContentUnavailableView {
                            Label("当前分类中没有匹配音色", systemImage: "magnifyingglass")
                        } actions: {
                            Button("查看全部音色") { s.search = ""; s.filter = .all }.foregroundColor(.violet)
                        }
                    } else {
                        ContentUnavailableView(s.filter == .liked ? "还没有收藏" : "还没有自定义音色",
                            systemImage: s.filter == .liked ? "heart" : "slider.horizontal.3",
                            description: Text(s.filter == .liked ? "把鼠标移到封面上，点爱心收藏。" : "在右边调好声音，点击「另存音色」。"))
                    }
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: 14), count: 4), spacing: 14) {
                        ForEach(pool.dropFirst(page * size).prefix(size)) { item in
                            VoiceTile(item: item).frame(width: width, height: min(width * 1.25, height))
                        }
                    }.padding(5)
                }
            }
        }.onChange(of: total) { _, new in s.page = min(s.page, new - 1) }
    }

    func arrow(_ direction: String, _ active: Bool) -> some View {
        Image(systemName: "chevron." + direction).face(12, .bold)
            .frame(width: 26, height: 26).foregroundStyle(active ? Color.ink : Color.soft.opacity(0.38))
            .tile(.white, 8).overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.stroke))
    }
}
