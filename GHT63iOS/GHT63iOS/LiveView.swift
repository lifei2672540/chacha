import SwiftUI
import MobileVLCKit

// MARK: - 直播数据模型（UserDefaults 存多个直播源）

/// 一个频道：名字 + http(s) 直播地址。
struct LiveChannel: Identifiable, Codable, Hashable {
    var id: String { name + "|" + url }
    var name: String
    var url: String
}

/// 一个分组：组名 + 该组频道（m3u 的 group-title / txt 的 #genre# 行）。
struct LiveGroup: Identifiable, Codable, Hashable {
    var id: String { name }
    var name: String
    var channels: [LiveChannel]
}

/// 一个直播源：播放列表链接 + 解析出的分组频道 + 上次拉取时间。
struct LiveSource: Identifiable, Codable, Hashable {
    var id: String { url }
    var url: String
    var groups: [LiveGroup]
    var updatedAt: Date

    var channelCount: Int { groups.flatMap { $0.channels }.count }

    /// 源名字：链接 host + 路径尾，取不到就用链接本身。
    var displayName: String {
        guard let u = URL(string: url), let host = u.host, !host.isEmpty else { return url }
        let tail = u.pathComponents.filter { $0 != "/" }.last ?? ""
        return tail.isEmpty ? host : host + "/" + tail
    }
}

/// 直播源导入失败的原因（显示给用户看的中文）。
enum LiveError: LocalizedError {
    case badURL
    case httpStatus(Int)
    case empty
    var errorDescription: String? {
        switch self {
        case .badURL: return "链接不对：只支持 http/https 开头的播放列表链接"
        case .httpStatus(let code): return "拉取失败：服务器返回 \(code)"
        case .empty: return "链接拉到了，但里面没有能播的频道（只要 http/https 地址）"
        }
    }
}

// MARK: - 播放列表解析（m3u / txt）

/// 解析规则（按 media_source_ingestion_hardening 的做法）：
/// 坏行跳过不中断整批、重复频道去重（同名同地址只留第一条）、字段不合规不崩。
/// 只收 http/https 地址：tvbus、rtmp 等其他协议直接跳过。
enum LivePlaylistParser {
    /// 入口：先去 BOM，按内容判格式（#EXTM3U 开头走 m3u，其余走 txt）。
    static func parse(_ rawText: String) -> [LiveGroup] {
        var text = rawText
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.prefix(7).uppercased() == "#EXTM3U" {
            return parseM3U(text)
        }
        return parseTXT(text)
    }

    static func isHTTPURL(_ s: String) -> Bool {
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    /// 地址行没名字时，从地址里取个名字（路径尾去扩展名，取不到用 host）。
    static func nameFromURL(_ urlString: String) -> String {
        guard let url = URL(string: urlString) else { return urlString }
        let last = url.pathComponents.filter { $0 != "/" }.last ?? ""
        if !last.isEmpty {
            if let dot = last.lastIndex(of: ".") {
                let base = String(last[..<dot])
                if !base.isEmpty { return base }
            }
            return last
        }
        return url.host ?? urlString
    }

    /// 解析 #EXTINF 行：返回（频道名，group-title）。
    /// 名字取第一个不在双引号里的逗号之后的部分；group-title 取 group-title="..."。
    static func parseExtinf(_ line: String) -> (String, String?) {
        var group: String? = nil
        if let r = line.range(of: "group-title=\"") {
            let rest = line[r.upperBound...]
            if let end = rest.firstIndex(of: "\"") {
                group = String(rest[..<end])
            }
        }
        var inQuotes = false
        var idx = line.startIndex
        var sep: String.Index? = nil
        while idx < line.endIndex {
            let c = line[idx]
            if c == "\"" { inQuotes.toggle() }
            if c == "," && !inQuotes { sep = idx; break }
            idx = line.index(after: idx)
        }
        guard let s = sep else { return ("", group) }
        let name = String(line[line.index(after: s)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (name, group)
    }

    /// m3u：#EXTINF 行取频道名与 group-title，下一行是地址；
    /// 没有 group-title 的放“全部”；缺 #EXTINF 的裸地址行也收（名字从地址取）。
    static func parseM3U(_ text: String) -> [LiveGroup] {
        var order: [String] = []
        var map: [String: [LiveChannel]] = [:]
        var seen: Set<String> = []
        var pendingName: String? = nil
        var pendingGroup: String? = nil
        func addChannel(name: String, url: String, group: String?) {
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanName.isEmpty, isHTTPURL(cleanURL) else { return }
            let key = cleanName + "\n" + cleanURL
            guard !seen.contains(key) else { return }
            seen.insert(key)
            let g = (group ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let groupName = g.isEmpty ? "全部" : g
            if map[groupName] == nil { order.append(groupName); map[groupName] = [] }
            map[groupName]?.append(LiveChannel(name: cleanName, url: cleanURL))
        }
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("#EXTINF") {
                let (name, group) = parseExtinf(line)
                pendingName = name
                pendingGroup = group
                continue
            }
            if line.hasPrefix("#") {
                pendingName = nil
                pendingGroup = nil
                continue
            }
            if isHTTPURL(line) {
                if let name = pendingName, !name.isEmpty {
                    addChannel(name: name, url: line, group: pendingGroup)
                } else {
                    addChannel(name: nameFromURL(line), url: line, group: pendingGroup)
                }
            }
            pendingName = nil
            pendingGroup = nil
        }
        return order.map { LiveGroup(name: $0, channels: map[$0] ?? []) }
    }

    /// txt：每行“频道名,地址”；“分组名,#genre#”行开一个新分组；
    /// 没逗号的裸地址行也收（名字从地址取）；其他行跳过。
    static func parseTXT(_ text: String) -> [LiveGroup] {
        var order: [String] = []
        var map: [String: [LiveChannel]] = [:]
        var seen: Set<String> = []
        var currentGroup = "全部"
        func addChannel(name: String, url: String) {
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanName.isEmpty, isHTTPURL(cleanURL) else { return }
            let key = cleanName + "\n" + cleanURL
            guard !seen.contains(key) else { return }
            seen.insert(key)
            if map[currentGroup] == nil { order.append(currentGroup); map[currentGroup] = [] }
            map[currentGroup]?.append(LiveChannel(name: cleanName, url: cleanURL))
        }
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("#") { continue }
            if line.contains(",") {
                let comma = line.firstIndex(of: ",")!
                let left = String(line[..<comma]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(line[line.index(after: comma)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if right.lowercased() == "#genre#" {
                    if !left.isEmpty { currentGroup = left }
                    continue
                }
                addChannel(name: left, url: right)
            } else if isHTTPURL(line) {
                addChannel(name: nameFromURL(line), url: line)
            }
        }
        return order.map { LiveGroup(name: $0, channels: map[$0] ?? []) }
    }
}

// MARK: - 直播源仓库

/// 直播源仓库：UserDefaults 存 [LiveSource] 的 JSON，键 liveSources。
final class LiveStore: ObservableObject {
    static let shared = LiveStore()
    @Published private(set) var sources: [LiveSource] = []
    private let key = "liveSources"

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let list = try? JSONDecoder().decode([LiveSource].self, from: data) {
            sources = list
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(sources) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    /// 同链接的源先删再插到最前（重复导入 = 覆盖刷新）。
    func addSource(url: String, groups: [LiveGroup]) {
        sources.removeAll { $0.url == url }
        sources.insert(LiveSource(url: url, groups: groups, updatedAt: Date()), at: 0)
        save()
    }

    func removeSources(at offsets: IndexSet) {
        sources.remove(atOffsets: offsets)
        save()
    }

    func updateSource(_ source: LiveSource, groups: [LiveGroup]) {
        guard let i = sources.firstIndex(where: { $0.id == source.id }) else { return }
        sources[i].groups = groups
        sources[i].updatedAt = Date()
        save()
    }

    /// 拉播放列表文本：只接受 http/https，30 秒超时；失败抛 LiveError。
    static func fetchPlaylist(urlString: String) async throws -> String {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw LiveError.badURL
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode < 200 || http.statusCode >= 300 {
            throw LiveError.httpStatus(http.statusCode)
        }
        return decodePlaylistData(data)
    }

    /// 先 UTF-8，再 GB18030（不少中文 txt 列表是 GBK 编码），最后按 UTF-8 容错解。
    static func decodePlaylistData(_ data: Data) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        if let s = String(data: data, encoding: String.Encoding(rawValue: 0x80000632)) { return s }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - 直播页（原磁力 Tab 的位置，tag 6）

struct LiveView: View {
    @StateObject private var store = LiveStore.shared
    @State private var urlText = ""
    @State private var importing = false
    @State private var importError = ""
    @State private var refreshingId: String? = nil

    private func timeText(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: date)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("导入播放列表") {
                    TextField("https://…/直播.m3u", text: $urlText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button(importing ? "导入中…" : "导入") { importSource() }
                        .disabled(importing || urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Text("支持 m3u / txt 格式的播放列表链接，只收 http/https 地址")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    if !importError.isEmpty {
                        Text(importError)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }
                if store.sources.isEmpty {
                    Section {
                        Text("还没导入直播源，在上面粘贴播放列表链接导入。")
                            .foregroundColor(.secondary)
                    }
                } else {
                    Section("直播源") {
                        ForEach(store.sources) { source in
                            HStack {
                                NavigationLink(destination: LiveSourceView(source: source)) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(source.displayName)
                                            .lineLimit(1)
                                        Text("\(source.channelCount) 个频道 · \(timeText(source.updatedAt)) 更新")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                }
                                Spacer()
                                if refreshingId == source.id {
                                    ProgressView()
                                } else {
                                    Button("刷新") { refreshSource(source) }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                }
                            }
                        }
                        .onDelete { store.removeSources(at: $0) }
                    }
                }
                // 底部留空（1.4.7 教训：滚动页的留空必须写在滚动内容里，玻璃底栏才不盖内容）。
                Color.clear.frame(height: 76)
            }
            .navigationTitle("直播")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func importSource() {
        let urlString = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !urlString.isEmpty else { return }
        importing = true
        importError = ""
        Task {
            do {
                let text = try await LiveStore.fetchPlaylist(urlString: urlString)
                let groups = LivePlaylistParser.parse(text)
                guard !groups.isEmpty, groups.contains(where: { !$0.channels.isEmpty }) else {
                    throw LiveError.empty
                }
                await MainActor.run {
                    store.addSource(url: urlString, groups: groups)
                    urlText = ""
                    importing = false
                }
            } catch {
                await MainActor.run {
                    importError = (error as? LocalizedError)?.errorDescription ?? "导入失败：\(error)"
                    importing = false
                }
            }
        }
    }

    private func refreshSource(_ source: LiveSource) {
        refreshingId = source.id
        Task {
            do {
                let text = try await LiveStore.fetchPlaylist(urlString: source.url)
                let groups = LivePlaylistParser.parse(text)
                guard !groups.isEmpty, groups.contains(where: { !$0.channels.isEmpty }) else {
                    throw LiveError.empty
                }
                await MainActor.run {
                    store.updateSource(source, groups: groups)
                    refreshingId = nil
                }
            } catch {
                await MainActor.run {
                    importError = "刷新失败：\((error as? LocalizedError)?.errorDescription ?? "\(error)")"
                    refreshingId = nil
                }
            }
        }
    }
}

// MARK: - 某个直播源的分组频道列表

/// 点播目标：用集本身驱动打开（DetailView 同款写法），集不到位 cover 就打不开，
/// 杜绝 bool + if let 开了个空壳黑屏这一类问题。
struct LivePlayTarget: Identifiable, Hashable {
    var id: String { group.id + "|" + episode.id }
    var group: VodGroup
    var episode: Episode
}

struct LiveSourceView: View {
    var source: LiveSource
    @State private var playTarget: LivePlayTarget? = nil

    var body: some View {
        List {
            ForEach(source.groups) { group in
                Section(group.name) {
                    ForEach(group.channels) { channel in
                        Button {
                            let (g, ep) = vodGroup(for: channel)
                            ErrorLog.append("直播点播 \(channel.name) \(channel.url)")
                            playTarget = LivePlayTarget(group: g, episode: ep)
                        } label: {
                            HStack {
                                Text(channel.name)
                                    .foregroundColor(.primary)
                                Spacer()
                                Image(systemName: "play.circle")
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
            // 底部留空（同 LiveView，玻璃底栏不盖最后一行）。
            Color.clear.frame(height: 76)
        }
        .navigationTitle(source.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $playTarget) { t in
            LiveVLCPlayerView(episode: t.episode)
                .id(t.episode.id)
        }
    }

    /// 直播频道拼成一个单集 VodGroup，只当点播目标的身份用（LivePlayTarget 的 group）。
    /// 播放不走 AVPlayer：流是 TS 里的 HEVC，AVPlayer 不解，走下面的 VLC 软解页。
    private func vodGroup(for channel: LiveChannel) -> (VodGroup, Episode) {
        let ep = Episode(title: channel.name, url: channel.url)
        let line = PlayLine(lineIndex: 0, episodes: [ep], label: "直播")
        let src = VodSource(sourceLabel: "直播", remarks: "", actor: "", director: "", lines: [line])
        let group = VodGroup(name: channel.name, pic: "", typeName: "直播", year: "", content: "", sources: [src])
        return (group, ep)
    }
}

// MARK: - 直播软解播放（VLCKit）

/// VLC 播放器模型：只给直播页用。AVPlayer 不解 TS 里的 HEVC，
/// 直播流（HEVC + AAC 装在 TS 分片里）走这里播。
/// 状态回调可能不在主线程到，用 DispatchQueue.main 转一下再改 @Published。
final class LiveVLCPlayerModel: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    @Published var isPlaying = false
    @Published var stateText = "正在打开…"
    @Published var resolutionText = "—"
    @Published var errorText: String? = nil

    let player = VLCMediaPlayer()
    private var sizeTimer: Timer?
    private var watchdog: Task<Void, Never>?

    init(urlString: String) {
        super.init()
        if let url = URL(string: urlString) {
            player.delegate = self
            player.media = VLCMedia(url: url)
        } else {
            errorText = "播放地址不对：换个频道试试"
        }
    }

    /// 把画面挂到给定的 UIView 上（UIViewRepresentable 里调）。
    func attachDrawable(_ view: UIView) {
        player.drawable = view
    }

    func start() {
        if errorText != nil { return }
        player.play()
        sizeTimer?.invalidate()
        sizeTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let s = self.player.videoSize
            if s.width > 0 && s.height > 0 {
                self.resolutionText = "\(Int(s.width))×\(Int(s.height))"
            }
        }
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard let self = self else { return }
            if Task.isCancelled { return }
            if self.player.state == .opening || self.player.state == .buffering {
                DispatchQueue.main.async {
                    self.errorText = "加载超时：该频道打不开，换个频道试试"
                    self.player.stop()
                }
            }
        }
    }

    func togglePlay() {
        if player.isPlaying {
            player.pause()
        } else {
            player.play()
        }
    }

    func stop() {
        watchdog?.cancel()
        watchdog = nil
        sizeTimer?.invalidate()
        sizeTimer = nil
        player.stop()
    }

    deinit {
        stop()
    }

    // MARK: VLCMediaPlayerDelegate

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        let state = player.state
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            switch state {
            case .opening:
                self.stateText = "正在打开…"
            case .buffering:
                self.stateText = "缓冲中…"
            case .playing:
                self.stateText = "播放中"
                self.isPlaying = true
                self.watchdog?.cancel()
            case .paused:
                self.stateText = "已暂停"
                self.isPlaying = false
            case .stopped:
                self.stateText = "已停止"
                self.isPlaying = false
            case .ended:
                self.stateText = "已结束"
                self.isPlaying = false
            case .error:
                self.stateText = "播放失败"
                self.isPlaying = false
                self.errorText = "播放失败：该频道播不了，换个频道试试"
            case .esAdded:
                self.stateText = "播放中"
            @unknown default:
                self.stateText = "播放中"
            }
        }
    }
}

/// VLC 画面层：一个普通 UIView，挂给 player.drawable。
struct LiveVLCVideoView: UIViewRepresentable {
    var model: LiveVLCPlayerModel

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        model.attachDrawable(view)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// 直播软解播放页：VLC 播源地址。点频道走这里，不走 AVPlayer。
/// 退出本页（返回）时停播；切频道是先退出再点，旧的播放器跟着旧页一起停掉。
struct LiveVLCPlayerView: View {
    var episode: Episode
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: LiveVLCPlayerModel

    init(episode: Episode) {
        self.episode = episode
        _model = StateObject(wrappedValue: LiveVLCPlayerModel(urlString: episode.url))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 18))
                            .foregroundColor(.white)
                            .frame(width: 40, height: 40)
                            .background(.ultraThinMaterial)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    Text(episode.title)
                        .font(.headline).bold().foregroundColor(.white).lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                LiveVLCVideoView(model: model)
                VStack(spacing: 10) {
                    if let e = model.errorText {
                        Text(e).foregroundColor(.red)
                        Button("返回") { dismiss() }
                    }
                    HStack(spacing: 24) {
                        Button { model.togglePlay() } label: {
                            Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 30)).foregroundColor(.white)
                        }
                        .buttonStyle(.plain)
                        // 状态 · 分辨率 · 码率（VLCKit 不给码率，这里固定显示 —）。
                        Text("\(model.stateText) · \(model.resolutionText) · —")
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.75))
                    }
                    .padding(.bottom, 20)
                }
                .padding(.horizontal, 16)
            }
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }
}
