import SwiftUI
import UIKit

/// 首页顶部档位（截图顺序）：关注 = 本机关注的剧；漫剧 = 源内分类浏览；推荐 = 竖屏 Feed；继续 = 本机继续观看；TG = 家里 Telegram 采集端。
enum TopTab: String, CaseIterable {
    case follow = "关注"
    case category = "漫剧"
    case recommend = "推荐"
    case resume = "继续"
    case tg = "TG"
}

@MainActor
final class FeedViewModel: ObservableObject {
    @Published var topTab: TopTab = .recommend
    @Published var source: PySource?
    @Published var dramas: [Drama] = []
    @Published var classes: [PyClass] = []
    @Published var dramaIdx = 0
    @Published var epIdx = 0
    @Published var lineIdx = 0
    @Published var detail: DramaDetail?
    @Published var loadingDrama = false
    @Published var dramaError: String?
    @Published var hint: String?
    /// 推荐两种状态：false = 浏览（上下滑换一部随机短剧），true = 合集（上下滑换本剧各集）。
    @Published var isBinge = false
    lazy var player = FeedPlayerModel()

    nonisolated init() {}

    private var detailCache: [String: DramaDetail] = [:]
    private var hintTask: Task<Void, Never>?
    private var gotoLast = false
    /// 从“继续观看”点进来时要恢复的线路/集，loadCurrent 拉到详情后一次性用掉。
    private var pendingResumeLine: Int?
    private var pendingResumeEp: Int?

    var currentDrama: Drama? {
        dramas.indices.contains(dramaIdx) ? dramas[dramaIdx] : nil
    }
    var currentEpisode: DramaEpisode? {
        guard let det = detail, det.lines.indices.contains(lineIdx) else { return nil }
        let eps = det.lines[lineIdx].episodes
        guard eps.indices.contains(epIdx) else { return nil }
        return eps[epIdx]
    }

    /// 首进：订阅里按顺序试最多 3 个源，第一个能出首页的留下。
    func initialLoad() async {
        do {
            let sources = try await PyAPI.subscription(url: Store.shared.subURL)
            var lastErr = ""
            for s in sources.prefix(3) {
                do {
                    try await loadHome(source: s)
                    Store.shared.markSourceOK(s.api)
                    // 首屏先播起来，后台再从另外 2 个源补剧进推荐池，不堵首屏。
                    Task { await self.expandPool(excluding: s) }
                    return
                } catch {
                    Store.shared.markSourceFailed(s.api)
                    lastErr = "\(error)"
                }
            }
            dramaError = "前 3 个源都加载失败：\(lastErr)，请去剧场手动换源"
        } catch {
            dramaError = "订阅加载失败：\(error)"
        }
    }

    /// 加权打乱：源首页越靠前的剧（源自己排的热度顺序）越容易排在前面，
    /// 但顺序是随机的；PY 数据里没有播放量，绝不编造热度数字。
    static func weightedShuffle(_ list: [Drama]) -> [Drama] {
        list.enumerated().map { (idx, d) in
            (key: pow(Double.random(in: 0.0001...1), Double(idx + 1)), drama: d)
        }
        .sorted { $0.key > $1.key }
        .map { $0.drama }
    }

    /// 后台扩池：再拉 2 个源的首页，按剧名去重后打乱追加到推荐池尾部。
    /// 只在还在同一源的浏览模式时追加，避免用户已切源后混进旧源的剧。
    private func expandPool(excluding okSource: PySource) async {
        do {
            let sources = try await PyAPI.subscription(url: Store.shared.subURL)
            var extra: [Drama] = []
            for s in sources.filter({ $0.api != okSource.api }).prefix(2) {
                do {
                    let (_, list) = try await PyAPI.home(source: s)
                    Store.shared.markSourceOK(s.api)
                    extra += list
                } catch {
                    Store.shared.markSourceFailed(s.api)
                    continue
                }
                if extra.count >= 40 { break }
            }
            guard !extra.isEmpty, !isBinge, source?.api == okSource.api else { return }
            let seen = Set(dramas.map { $0.name })
            var fresh: [Drama] = []
            for d in extra where !d.name.isEmpty && !seen.contains(d.name)
                && !fresh.contains(where: { $0.name == d.name }) {
                fresh.append(d)
            }
            if !fresh.isEmpty { dramas += Self.weightedShuffle(fresh) }
        } catch { return }
    }

    func loadHome(source: PySource) async throws {
        let (cls, list) = try await PyAPI.home(source: source)
        self.source = source
        classes = cls
        // 推荐池按热度加权打乱：上下滑换的是随机短剧，不是按源顺序挨个播。
        dramas = Self.weightedShuffle(list)
        dramaIdx = 0
        epIdx = 0
        lineIdx = 0
        detail = nil
        isBinge = false
        await loadCurrent()
    }

    func loadCurrent() async {
        guard let d = currentDrama else { return }
        loadingDrama = true
        defer { loadingDrama = false }
        do {
            if let cached = detailCache[d.id] {
                detail = cached
            } else {
                let det = try await PyAPI.detail(source: d.source, drama: d)
                detailCache[d.id] = det
                detail = det
            }
            dramaError = nil
            // 追剧基线：详情加载成功即记真实集数并清该剧红点（非收藏时内部直接跳过）。
            if let det = detail, let count = det.lines.first?.episodes.count {
                Store.shared.noteEpisodeCount(dramaId: d.id, count: count, seen: true)
            }
            guard let det = detail, !det.lines.isEmpty else {
                dramaError = "该剧暂无播放线路"
                return
            }
            lineIdx = max(0, min(lineIdx, det.lines.count - 1))
            if let pr = pendingResumeLine {
                pendingResumeLine = nil
                lineIdx = max(0, min(pr, det.lines.count - 1))
            }
            let eps = det.lines[lineIdx].episodes
            guard !eps.isEmpty else {
                dramaError = "该线路暂无选集"
                return
            }
            if gotoLast {
                gotoLast = false
                epIdx = eps.count - 1
            } else if let pr = pendingResumeEp {
                pendingResumeEp = nil
                epIdx = max(0, min(pr, eps.count - 1))
            } else {
                epIdx = max(0, min(epIdx, eps.count - 1))
            }
            playCurrent()
        } catch {
            detail = nil
            dramaError = "详情加载失败：\(error)"
            ErrorLog.append("详情失败 \(d.name)：\(error)")
        }
    }

    func playCurrent() {
        guard let d = currentDrama, let det = detail,
              det.lines.indices.contains(lineIdx),
              det.lines[lineIdx].episodes.indices.contains(epIdx) else { return }
        let ep = det.lines[lineIdx].episodes[epIdx]
        player.onEnded = { [weak self] in
            Task { @MainActor in self?.next() }
        }
        player.load(drama: d, lines: det.lines, lineIdx: lineIdx, episode: ep,
                    source: d.source, resumeFrom: Store.shared.progress(for: ep.id))
    }

    /// 点“合集”进入本剧：之后上下滑换本剧各集，不再换剧。
    func enterBinge() {
        guard let det = detail, !det.lines.isEmpty else {
            showHint("该剧暂无播放线路")
            return
        }
        isBinge = true
        showHint("已进入合集，上下滑切换本剧各集")
    }

    /// 回到推荐浏览：上下滑重新换随机短剧。
    func exitBinge() {
        isBinge = false
    }

    /// 浏览模式下一部随机短剧；池子滑到底就重新加权打乱换一批。
    private func browseNext() {
        if dramaIdx + 1 < dramas.count {
            dramaIdx += 1
            epIdx = 0
            lineIdx = 0
            detail = nil
            Task { await loadCurrent() }
        } else {
            reshufflePool()
        }
    }

    private func reshufflePool() {
        guard !dramas.isEmpty else { return }
        let current = currentDrama
        var shuffled = Self.weightedShuffle(dramas)
        if shuffled.first?.id == current?.id, shuffled.count > 1 {
            shuffled.append(shuffled.removeFirst())
        }
        dramas = shuffled
        dramaIdx = 0
        epIdx = 0
        lineIdx = 0
        detail = nil
        showHint("已为你换一批推荐")
        Task { await loadCurrent() }
    }

    func next() {
        if isBinge {
            // 合集内：先换本剧下一集；到最后一集再上滑，回到推荐换下一部随机短剧。
            guard let det = detail, !det.lines.isEmpty else {
                showHint("该剧暂无播放线路")
                return
            }
            if det.lines.indices.contains(lineIdx),
               det.lines[lineIdx].episodes.indices.contains(epIdx + 1) {
                epIdx += 1
                playCurrent()
                return
            }
            isBinge = false
            browseNext()
            return
        }
        browseNext()
    }

    func prev() {
        if isBinge {
            // 合集内：先换本剧上一集；已在第 1 集再下滑，回到推荐（还是这部剧的卡片）。
            if epIdx > 0 {
                epIdx -= 1
                playCurrent()
                return
            }
            isBinge = false
            showHint("已返回推荐")
            return
        }
        if dramaIdx > 0 {
            dramaIdx -= 1
            epIdx = 0
            lineIdx = 0
            detail = nil
            Task { await loadCurrent() }
            return
        }
        showHint("已经是第一个推荐")
    }

    func jumpTo(drama: Drama, source: PySource, inList: [Drama]?) {
        self.source = source
        if let list = inList, let idx = list.firstIndex(of: drama) {
            dramas = list
            dramaIdx = idx
            // 从列表里挑的剧：浏览模式，上下滑换下一部剧；点合集再进本剧。
            isBinge = false
        } else {
            dramas = [drama]
            dramaIdx = 0
            // 单部剧（关注里点的）：直接进合集，上下滑换本剧各集。
            isBinge = true
        }
        epIdx = 0
        lineIdx = 0
        detail = nil
        topTab = .recommend
        Task { await loadCurrent() }
    }

    func jumpToEpisode(_ idx: Int) {
        guard let det = detail, det.lines.indices.contains(lineIdx),
              det.lines[lineIdx].episodes.indices.contains(idx) else { return }
        // 从选集页挑集 = 进本剧，之后上下滑换本剧各集。
        isBinge = true
        epIdx = idx
        playCurrent()
    }

    /// 从“继续观看”点进来：直接进合集，恢复到当时那条线路、那一集，播到上次的进度。
    /// 新集直达（1.2.19）：点进有新集的追剧，定位到第一集新集（基线集数 = 新集的 0 起序号）；
    /// 没基线就定位最新集。走单部剧合集路径，详情加载成功后红点自动清。
    func jumpToUpdated(_ fav: FavoriteDrama) {
        let d = fav.toDrama()
        if let base = fav.lastKnownEpisodeCount, base > 0 {
            pendingResumeLine = 0
            pendingResumeEp = base
        } else {
            gotoLast = true
        }
        jumpTo(drama: d, source: d.source, inList: nil)
    }

    func jumpToResume(_ item: ResumeItem) {
        let d = item.toDrama()
        pendingResumeLine = item.lineIdx
        pendingResumeEp = item.epIdx
        jumpTo(drama: d, source: d.source, inList: nil)
    }

    func setLine(_ idx: Int) {
        guard let det = detail, det.lines.indices.contains(idx) else { return }
        lineIdx = idx
        if !det.lines[idx].episodes.indices.contains(epIdx) { epIdx = 0 }
        playCurrent()
    }

    func nextLine() {
        guard let det = detail else { return }
        if lineIdx + 1 < det.lines.count {
            setLine(lineIdx + 1)
        } else {
            showHint("没有更多线路")
        }
    }

    func showHint(_ s: String) {
        hint = s
        hintTask?.cancel()
        hintTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled { hint = nil }
        }
    }
}

// MARK: - 首页

struct FeedView: View {
    @ObservedObject var vm: FeedViewModel
    @Binding var tabSelection: Int
    @State private var showEpisodeSheet = false
    @State private var showSearchSheet = false
    /// 顶部 Tab 青色下划线滑动动画（1.2.17）：matchedGeometryEffect 让下划线在档位间滑过去。
    @Namespace private var tabUnderlineNS

    var body: some View {
        VStack(spacing: 0) {
            // 进入合集后全屏适配：顶栏和底栏都隐藏，视频铺满；左上角悬浮返回钮退出合集。
            if !vm.isBinge {
                topBar
            }
            ZStack {
                switch vm.topTab {
                case .recommend:
                    feedPager
                case .follow:
                    FavoritesGrid(onPick: { f in
                        let s = PySource(name: f.sourceName, api: f.sourceApi, ext: f.sourceExt)
                        vm.jumpTo(drama: f.toDrama(), source: s, inList: nil)
                    }, onBrowse: {
                        withAnimation(.easeInOut(duration: 0.25)) { vm.topTab = .recommend }
                    })
                case .category:
                    CategoryBrowser(vm: vm, onPick: { d, list in
                        vm.jumpTo(drama: d, source: vm.source ?? d.source, inList: list)
                    })
                case .resume:
                    ResumeList(vm: vm)
                case .tg:
                    TgHomeView()
                }
            }
        }
        .sheet(isPresented: $showEpisodeSheet) {
            if vm.detail != nil { EpisodeSheet(vm: vm) }
        }
        .sheet(isPresented: $showSearchSheet) {
            SearchSheet(vm: vm)
        }
        .task {
            if vm.dramas.isEmpty { await vm.initialLoad() }
        }
    }

    private var topBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Menu {
                    Button(action: { tabSelection = 1 }) {
                        Label("换源（剧场）", systemImage: "arrow.left.arrow.right")
                    }
                    Button(action: { vm.topTab = .tg }) {
                        Label("TG 采集站", systemImage: "paperplane")
                    }
                } label: {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 36, height: 36)
                }
                Spacer()
                HStack(spacing: 26) {
                    ForEach(TopTab.allCases.filter { $0 != .tg }, id: \.self) { t in
                        Button(t.rawValue) {
                            withAnimation(.easeInOut(duration: 0.25)) { vm.topTab = t }
                        }
                        .font(.body)
                        .foregroundColor(vm.topTab == t ? .white : .white.opacity(0.6))
                        .bold(vm.topTab == t)
                        .overlay(alignment: .bottom) {
                            if vm.topTab == t {
                                Capsule().fill(Color.chachaTeal)
                                    .frame(width: 20, height: 3).offset(y: 7)
                                    .matchedGeometryEffect(id: "topTabUnderline", in: tabUnderlineNS)
                            }
                        }
                    }
                }
                .animation(.easeInOut(duration: 0.25), value: vm.topTab)
                Spacer()
                Button(action: { showSearchSheet = true }) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 36, height: 36)
                }
            }
            // 源胶囊：点它去剧场换源（沿用现有切源逻辑）
            Button(action: { tabSelection = 1 }) {
                HStack(spacing: 7) {
                    Text("源")
                        .font(.caption2).bold()
                        .foregroundColor(Color(red: 0.03, green: 0.13, blue: 0.12))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.chachaTeal)
                        .clipShape(Capsule())
                    Text(vm.source?.displayName ?? "选一个源")
                        .font(.footnote).foregroundColor(.white).lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.caption2).foregroundColor(.white.opacity(0.7))
                }
                .padding(.leading, 5).padding(.trailing, 12).padding(.vertical, 5)
                .background(Color.black.opacity(0.45))
                .clipShape(Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.2), lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .background(Color.black)
    }

    private var feedPager: some View {
        ZStack {
            if let drama = vm.currentDrama, vm.detail != nil {
                FeedCell(vm: vm, player: vm.player, drama: drama, showEpisodeSheet: $showEpisodeSheet)
                if vm.loadingDrama {
                    LoadingCoverView(pic: drama.pic)
                        .transition(.opacity)
                }
            } else if vm.loadingDrama {
                LoadingCoverView(pic: vm.currentDrama?.pic ?? "")
                    .transition(.opacity)
            } else if let err = vm.dramaError {
                VStack(spacing: 12) {
                    Text(err).foregroundColor(.red).multilineTextAlignment(.center).padding()
                    Button("去剧场换源") { tabSelection = 1 }.buttonStyle(.bordered)
                    Button("重试") { Task { await vm.loadCurrent() } }.buttonStyle(.bordered)
                }
                .padding()
            } else {
                EmptyStateView(icon: "play.rectangle.on.rectangle",
                               title: "暂无内容",
                               subtitle: "选一个源，首页就会刷出短剧",
                               buttonTitle: "去剧场选一个源") { tabSelection = 1 }
            }
            if vm.isBinge {
                Button(action: { vm.exitBinge() }) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 40, height: 40)
                        .background(Color.black.opacity(0.45))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.leading, 14)
                .padding(.top, 10)
            }
            if let hint = vm.hint {
                VStack {
                    Spacer()
                    Text(hint).font(.caption)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.black.opacity(0.7)).cornerRadius(8)
                        .padding(.bottom, 140)
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: vm.loadingDrama)
    }
}

// MARK: - 竖屏单条：视频 + 右侧栏 + 底部信息 + 进度条

struct FeedCell: View {
    @ObservedObject var vm: FeedViewModel
    @ObservedObject var player: FeedPlayerModel
    var drama: Drama
    @Binding var showEpisodeSheet: Bool
    @ObservedObject var store = Store.shared
    /// 正在拖进度条时的目标位置（0...1），松手后调用 player.seek。
    @State private var seekFraction: Double?
    /// 双击快进/快退时闪一下的提示；长按 2 倍速进行中；长按松手后短暂屏蔽随之而来的单击（否则会误暂停）。
    @State private var seekFlash: String?
    @State private var fastForward = false
    @State private var suppressTap = false
    @State private var flashTask: Task<Void, Never>?
    /// 全屏播放开关：弹出全屏播放页（同一 AVPlayer 换一层铺满），退出时转回竖屏。
    @State private var isFullScreen = false
    /// 切剧过渡（1.2.15）：换剧时信息卡/右侧栏先隐后淡入，不碰播放器层。
    @State private var cellFade: Double = 1
    /// 封面氛围光（1.2.19）：当前剧封面主色，边缘低透明度晕染；取色后台做、按封面缓存。
    @State private var ambience: Color = .clear

    /// 左右两半屏的手势区：单击暂停/续播，双击左右快进/快退 10 秒，长按 2 倍速。
    /// 单击和双击都挂在同一半屏上，系统自己区分；长按松手后屏蔽一次单击，防误暂停。
    @ViewBuilder
    private func tapHalf(isLeft: Bool) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                player.seekBy(seconds: isLeft ? -10 : 10)
                seekFlash = isLeft ? "快退 10 秒" : "快进 10 秒"
                flashTask?.cancel()
                flashTask = Task {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    seekFlash = nil
                }
            }
            .onTapGesture(count: 1) {
                if suppressTap { return }
                player.togglePlay()
            }
            .onLongPressGesture(minimumDuration: 0.35, pressing: { pressing in
                if pressing {
                    player.startFastForward()
                    fastForward = true
                } else {
                    player.stopFastForward()
                    fastForward = false
                    suppressTap = true
                    Task {
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        suppressTap = false
                    }
                }
            }, perform: {})
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                PlayerLayerView(player: player.player, gravity: vm.isBinge ? .resizeAspect : player.gravity)
                    .ignoresSafeArea()
                // 氛围光：封面主色从上下边缘晕进来，不挡手势、不压画面中心。
                VStack(spacing: 0) {
                    LinearGradient(colors: [ambience.opacity(0.38), Color.clear],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 190)
                    Spacer()
                    LinearGradient(colors: [Color.clear, ambience.opacity(0.30)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 220)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .animation(.easeInOut(duration: 0.6), value: ambience)
                HStack(spacing: 0) {
                    tapHalf(isLeft: true)
                    tapHalf(isLeft: false)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if fastForward {
                    Text("2.0x").font(.subheadline).bold().foregroundColor(.white)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.black.opacity(0.7)).cornerRadius(8)
                        .padding(.top, 90)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                if let flash = seekFlash {
                    Text(flash).font(.subheadline).bold().foregroundColor(.white)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.black.opacity(0.7)).cornerRadius(8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
                // 暂停中央图标（1.2.17）：毛玻璃圆底 + 播放三角，暂停淡入、恢复淡出；
                // 纯 overlay 不挡手势，点任意处仍是原来的暂停/续播。
                if !player.isPlaying && !player.loading && player.error == nil {
                    ZStack {
                        Circle().fill(.ultraThinMaterial)
                            .frame(width: 92, height: 92)
                            .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 1))
                        Image(systemName: "play.fill")
                            .font(.system(size: 38))
                            .foregroundColor(.white)
                            .offset(x: 3)
                    }
                    .shadow(color: Color.black.opacity(0.35), radius: 12, x: 0, y: 4)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
                // 右侧栏（不编点赞/评论数：PY 数据里没有，绝不造假数字，只带文字标签）
                HStack {
                    Spacer()
                    VStack(spacing: 22) {
                        Button(action: { store.toggleFavorite(drama: drama, episodeCount: vm.detail?.lines.first?.episodes.count) }) {
                            ZStack(alignment: .bottom) {
                                AsyncImage(url: URL(string: drama.pic)) { phase in
                                    if let img = phase.image {
                                        img.resizable().aspectRatio(contentMode: .fill)
                                    } else {
                                        Color.chachaTeal
                                    }
                                }
                                .frame(width: 52, height: 52)
                                .clipShape(Circle())
                                .overlay(Circle().stroke(Color.chachaTeal, lineWidth: 2))
                                Image(systemName: store.isFavorite(drama: drama) ? "checkmark" : "plus")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.white)
                                    .frame(width: 20, height: 20)
                                    .background(store.isFavorite(drama: drama) ? Color.chachaTeal : Color(red: 1, green: 0.18, blue: 0.33))
                                    .clipShape(Circle())
                                    .offset(y: 8)
                            }
                        }
                        .buttonStyle(.plain)
                        Button(action: {
                            if let ep = vm.currentEpisode { store.toggleLike(epId: ep.id) }
                        }) {
                            let liked = vm.currentEpisode.map { store.isLiked(epId: $0.id) } ?? false
                            VStack(spacing: 3) {
                                Image(systemName: liked ? "heart.fill" : "heart")
                                    .font(.system(size: 30))
                                    .foregroundColor(liked ? .red : .white)
                                    .shadow(color: Color.black.opacity(0.45), radius: 4, x: 0, y: 2)
                                Text("点赞").font(.caption2).foregroundColor(.white)
                                    .shadow(color: Color.black.opacity(0.45), radius: 4, x: 0, y: 2)
                            }
                        }
                        .buttonStyle(.plain)
                        Button(action: { showEpisodeSheet = true }) {
                            VStack(spacing: 3) {
                                Image(systemName: "ellipsis.bubble")
                                    .font(.system(size: 30))
                                    .foregroundColor(.white)
                                    .shadow(color: Color.black.opacity(0.45), radius: 4, x: 0, y: 2)
                                Text("选集").font(.caption2).foregroundColor(.white)
                                    .shadow(color: Color.black.opacity(0.45), radius: 4, x: 0, y: 2)
                            }
                        }
                        .buttonStyle(.plain)
                        if let ep = vm.currentEpisode {
                            ShareLink(item: "\(drama.name) 第\(ep.index + 1)集 \(ep.title)") {
                                VStack(spacing: 3) {
                                    Image(systemName: "arrowshape.turn.up.forward")
                                        .font(.system(size: 30))
                                        .foregroundColor(.white)
                                        .shadow(color: Color.black.opacity(0.45), radius: 4, x: 0, y: 2)
                                    Text("分享").font(.caption2).foregroundColor(.white)
                                        .shadow(color: Color.black.opacity(0.45), radius: 4, x: 0, y: 2)
                                }
                            }
                        }
                        if PiPManager.shared.isSupported && player.player != nil && player.error == nil {
                            Button(action: { PiPManager.shared.start() }) {
                                Image(systemName: "pip.enter")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundColor(.white)
                                    .shadow(color: Color.black.opacity(0.45), radius: 4, x: 0, y: 2)
                                    .frame(width: 46, height: 46)
                                    .background(Color.black.opacity(0.45))
                                    .clipShape(Circle())
                                    .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                        if player.player != nil && player.error == nil {
                            Button(action: { isFullScreen = true }) {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundColor(.white)
                                    .shadow(color: Color.black.opacity(0.45), radius: 4, x: 0, y: 2)
                                    .frame(width: 46, height: 46)
                                    .background(Color.black.opacity(0.45))
                                    .clipShape(Circle())
                                    .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.trailing, 12)
                    .padding(.bottom, 36)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .opacity(vm.isBinge && player.isPlaying ? 0 : cellFade)
                .allowsHitTesting(!(vm.isBinge && player.isPlaying))
                .animation(.easeInOut(duration: 0.25), value: player.isPlaying)
                .animation(.easeInOut(duration: 0.25), value: vm.isBinge)
                // 左下毛玻璃信息卡：剧名一行 + 集数一行 + 合集/追剧双胶囊
                VStack(alignment: .leading, spacing: 7) {
                    Text(drama.name).font(.title3).bold().lineLimit(1).foregroundColor(.white)
                    if let ep = vm.currentEpisode {
                        Text("第\(ep.index + 1)集 · 更新至\(vm.detail?.lines.first?.episodes.count ?? 0)集")
                            .font(.subheadline).foregroundColor(.white.opacity(0.85)).lineLimit(1)
                    }
                    if let det = vm.detail, !det.remarks.isEmpty {
                        Text(det.remarks).font(.caption)
                            .foregroundColor(.white.opacity(0.75)).lineLimit(1)
                    }
                    HStack(spacing: 10) {
                        Button(action: {
                            // 浏览时点合集 = 进入本剧全屏（之后上下滑换本剧各集）；
                            // 已在合集里再点 = 打开选集页挑集。
                            if vm.isBinge { showEpisodeSheet = true } else { vm.enterBinge() }
                        }) {
                            HStack(spacing: 4) {
                                Text("合集 · 选集")
                                Image(systemName: "chevron.right").font(.caption2)
                            }
                            .font(.subheadline).foregroundColor(.white)
                            .padding(.horizontal, 16).padding(.vertical, 9)
                            .background(Color.white.opacity(0.08))
                            .clipShape(Capsule())
                            .overlay(Capsule().stroke(Color.white.opacity(0.35), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        Button(action: { store.toggleFavorite(drama: drama, episodeCount: vm.detail?.lines.first?.episodes.count) }) {
                            Text(store.isFavorite(drama: drama) ? "已追剧" : "追剧")
                                .font(.subheadline).bold()
                                .foregroundColor(Color(red: 0.03, green: 0.13, blue: 0.12))
                                .padding(.horizontal, 22).padding(.vertical, 9)
                                .background(Color.chachaTeal)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 3)
                }
                .padding(16)
                .frame(maxWidth: feedColumnWidth(geo.size) * 0.74, alignment: .leading)
                .background {
                    ZStack {
                        Rectangle().fill(.ultraThinMaterial)
                        Color.black.opacity(0.42)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(ambience == .clear ? Color.white.opacity(0.18) : ambience.opacity(0.55), lineWidth: 1))
                .padding(.leading, 14)
                .padding(.bottom, 42)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .opacity(vm.isBinge && player.isPlaying ? 0 : cellFade)
                .allowsHitTesting(!(vm.isBinge && player.isPlaying))
                .animation(.easeInOut(duration: 0.25), value: player.isPlaying)
                .animation(.easeInOut(duration: 0.25), value: vm.isBinge)
                // 进度条（可拖动/点按快进快退）：拖动时显示目标时间，松手跳到该位置。
                VStack(spacing: 4) {
                    Spacer()
                    GeometryReader { barGeo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.3))
                                .frame(height: seekFraction != nil ? 6 : 3)
                            Capsule().fill(Color.chachaTeal)
                                .frame(width: barGeo.size.width * (seekFraction ?? player.progress),
                                       height: seekFraction != nil ? 6 : 3)
                            Circle().fill(Color.chachaTeal)
                                .frame(width: seekFraction != nil ? 18 : 11,
                                       height: seekFraction != nil ? 18 : 11)
                                .overlay(Circle().stroke(Color.white.opacity(seekFraction != nil ? 0.9 : 0), lineWidth: 2))
                                .offset(x: barGeo.size.width * (seekFraction ?? player.progress)
                                        - (seekFraction != nil ? 9 : 5))
                            if let f = seekFraction, player.duration > 0 {
                                Text("\(formatTime(f * player.duration)) / \(formatTime(player.duration))")
                                    .font(.caption).bold().foregroundColor(.white)
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(Color.black.opacity(0.82))
                                    .clipShape(Capsule())
                                    .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 1))
                                    .fixedSize()
                                    .offset(x: min(max(barGeo.size.width * f - 52, 0),
                                                   max(barGeo.size.width - 104, 0)),
                                            y: -38)
                            }
                        }
                        .animation(.easeInOut(duration: 0.15), value: seekFraction == nil)
                        .frame(height: 28)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { v in
                                    seekFraction = min(max(v.location.x / barGeo.size.width, 0), 1)
                                }
                                .onEnded { v in
                                    let f = min(max(v.location.x / barGeo.size.width, 0), 1)
                                    player.seek(to: f)
                                    seekFraction = nil
                                }
                        )
                    }
                    .frame(height: 28)
                }
                // 加载 / 失败
                if player.loading {
                    LoadingCoverView(pic: drama.pic)
                        .transition(.opacity)
                } else if let err = player.error {
                    VStack(spacing: 10) {
                        Text(err).font(.caption).foregroundColor(.red)
                            .multilineTextAlignment(.center).padding(.horizontal)
                        HStack(spacing: 12) {
                            Button("换线路") { vm.nextLine() }.buttonStyle(.bordered)
                            Button("下一条") { vm.next() }.buttonStyle(.bordered)
                        }
                    }
                    .padding(.bottom, 120)
                }
            }
            .frame(width: feedColumnWidth(geo.size))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
            .animation(.easeInOut(duration: 0.25), value: player.loading)
            .animation(.easeInOut(duration: 0.25), value: player.isPlaying)
        }
        .gesture(
            DragGesture(minimumDistance: 30)
                .onEnded { v in
                    if v.translation.height < -50 {
                        vm.next()
                    } else if v.translation.height > 50 {
                        vm.prev()
                    }
                }
        )
        .fullScreenCover(isPresented: $isFullScreen) {
            FullScreenPlayerView(vm: vm, player: player)
        }
        .task(id: drama.pic) {
            if let c = await CoverColor.shared.color(for: drama.pic) {
                withAnimation(.easeInOut(duration: 0.6)) { ambience = c }
            }
        }
        .onChange(of: drama.id) { _ in
            cellFade = 0
            DispatchQueue.main.async {
                withAnimation(.easeOut(duration: 0.25)) { cellFade = 1 }
            }
        }
    }

    /// iPad / 横屏宽屏（1.2.20）：列宽放宽到 min(屏宽, 900) 居中，视频尽量大，
    /// 不再按 9:16 窄列（横屏视频在窄列里太小、上下大黑边）；合集共用本列宽，一并放宽。
    /// 手机（宽<=700）仍是全宽，行为不变。
    private func feedColumnWidth(_ size: CGSize) -> CGFloat {
        size.width > 700 ? min(size.width, 900) : size.width
    }

    private func formatTime(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        let i = Int(s)
        return "\(i / 60):\(String(format: "%02d", i % 60))"
    }
}

// MARK: - 全屏播放：同一 AVPlayer 换一层铺满全屏；横屏视频进全屏自动转横屏，退出转回竖屏。
// 点视频空白处显隐控制条（播放中 3 秒无操作自动隐藏）；播完自动下一条时全屏页跟着换，不退出。

struct FullScreenPlayerView: View {
    @ObservedObject var vm: FeedViewModel
    @ObservedObject var player: FeedPlayerModel
    @Environment(\.dismiss) var dismiss
    @State private var showControls = true
    @State private var seekFraction: Double?
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            // 全屏画面一律完整显示（不裁切）：竖屏视频竖屏铺满、横屏视频转横屏后铺满，都不超出屏幕。
            PlayerLayerView(player: player.player, gravity: .resizeAspect)
                .ignoresSafeArea()
            // 全屏点按层：盖在视频上、控制条下，点空白处显隐控制条；控制条上的按钮自己响应，不会误触。
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { toggleControls() }
            if showControls {
                VStack(spacing: 0) {
                    // 顶部：剧名/集数 + 退出全屏
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(vm.currentDrama?.name ?? "")
                                .font(.headline).bold().foregroundColor(.white).lineLimit(1)
                            if let ep = vm.currentEpisode {
                                Text("第\(ep.index + 1)集 | \(ep.title)")
                                    .font(.subheadline).foregroundColor(.white.opacity(0.8)).lineLimit(1)
                            }
                        }
                        Spacer()
                        Button(action: { dismiss() }) {
                            Image(systemName: "arrow.down.right.and.arrow.up.left")
                                .font(.system(size: 20)).foregroundColor(.white)
                                .padding(8).background(Color.black.opacity(0.5)).clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    Spacer()
                    // 中间：播放/暂停
                    Button(action: { player.togglePlay() }) {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 56)).foregroundColor(.white.opacity(0.9))
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    // 底部：快退 10 秒 / 时间 / 快进 10 秒 + 可拖进度条
                    VStack(spacing: 10) {
                        HStack(spacing: 20) {
                            Button(action: { player.seekBy(seconds: -10); scheduleHide() }) {
                                Image(systemName: "gobackward.10")
                                    .font(.system(size: 26)).foregroundColor(.white)
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            Text("\(formatTime(player.currentTime)) / \(formatTime(player.duration))")
                                .font(.caption).foregroundColor(.white)
                            Spacer()
                            Menu {
                                ForEach([Float(0.75), 1, 1.25, 1.5, 2], id: \.self) { r in
                                    Button(action: { player.setRate(r); scheduleHide() }) {
                                        if player.playbackRate == r {
                                            Label(rateLabel(r), systemImage: "checkmark")
                                        } else {
                                            Text(rateLabel(r))
                                        }
                                    }
                                }
                            } label: {
                                Text(rateLabel(player.playbackRate))
                                    .font(.subheadline).bold().foregroundColor(.white)
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(Color.black.opacity(0.5)).clipShape(Capsule())
                            }
                            Button(action: { player.seekBy(seconds: 10); scheduleHide() }) {
                                Image(systemName: "goforward.10")
                                    .font(.system(size: 26)).foregroundColor(.white)
                            }
                            .buttonStyle(.plain)
                        }
                        GeometryReader { barGeo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.3)).frame(height: 3)
                                Capsule().fill(Color.chachaTeal)
                                    .frame(width: barGeo.size.width * (seekFraction ?? player.progress), height: 3)
                                Circle().fill(Color.chachaTeal).frame(width: 11, height: 11)
                                    .offset(x: barGeo.size.width * (seekFraction ?? player.progress) - 5)
                            }
                            .frame(height: 28)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { v in
                                        seekFraction = min(max(v.location.x / barGeo.size.width, 0), 1)
                                    }
                                    .onEnded { v in
                                        let f = min(max(v.location.x / barGeo.size.width, 0), 1)
                                        player.seek(to: f)
                                        seekFraction = nil
                                        scheduleHide()
                                    }
                            )
                        }
                        .frame(height: 28)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.black)
        .onAppear {
            applyRotation()
            scheduleHide()
        }
        // 视频方向变了就跟着转：进全屏时视频还没就绪、播完换了不同方向的下一条，都会转。
        .onChange(of: player.isLandscape) { _ in applyRotation() }
        // 暂停时留着控制条，恢复播放 3 秒后再藏。
        .onChange(of: player.isPlaying) { playing in
            if playing { scheduleHide() } else { hideTask?.cancel() }
        }
        .onDisappear {
            hideTask?.cancel()
            ScreenRotation.rotate(to: .portrait)
        }
    }

    /// 按当前视频方向转屏：横屏视频转横屏，竖屏视频转回竖屏。
    private func applyRotation() {
        ScreenRotation.rotate(to: player.isLandscape ? .landscapeRight : .portrait)
    }

    private func toggleControls() {
        showControls.toggle()
        if showControls { scheduleHide() } else { hideTask?.cancel() }
    }

    /// 3 秒无操作自动藏控制条：没播（暂停/缓冲）就一直等，播了再等 3 秒藏；
    /// 一次性的检查不可靠（正好卡在暂停那一刻就永远不藏了），所以循环等。
    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if Task.isCancelled { return }
                if player.isPlaying {
                    showControls = false
                    return
                }
            }
        }
    }

    private func formatTime(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        let i = Int(s)
        return "\(i / 60):\(String(format: "%02d", i % 60))"
    }
}

func rateLabel(_ r: Float) -> String {
    r == 1 ? "1.0x" : String(format: "%gx", Double(r))
}

// MARK: - 加载状态：封面模糊背景 + 青色转圈，不黑屏；没封面退回纯转圈。

struct LoadingCoverView: View {
    var pic: String

    var body: some View {
        ZStack {
            if !pic.isEmpty {
                AsyncImage(url: URL(string: pic)) { phase in
                    if let img = phase.image {
                        img.resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Color.black
                    }
                }
                .blur(radius: 24)
                .overlay(Color.black.opacity(0.45))
                .clipped()
            }
            VStack(spacing: 14) {
                ProgressView().tint(Color.chachaTeal).scaleEffect(1.4)
                Text("加载中…").font(.subheadline).foregroundColor(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

// MARK: - 选集（合集）

struct EpisodeSheet: View {
    @ObservedObject var vm: FeedViewModel
    @ObservedObject var downloads = DownloadManager.shared
    @Environment(\.dismiss) var dismiss
    /// 剧情介绍展开状态（1.2.18）：默认 3 行，点「展开」看全文。
    @State private var introExpanded = false

    /// 清理介绍文本：去 HTML 标签、常见实体、多余空白；空则返回空串（整区不显示）。
    private func cleanedIntro(_ raw: String) -> String {
        var s = raw
        s = s.replacingOccurrences(of: "<br\\s*/?>", with: "\n",
                                   options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "</p>", with: "\n",
                                   options: [.caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: "",
                                   options: [.regularExpression])
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">",
                        "&quot;": "\"", "&#39;": "'", "&apos;": "'"]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        let lines = s.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let det = vm.detail, !det.lines.isEmpty {
                    // 选集面板头（1.2.17）：封面小图 + 剧名 + 共N集 + 已看到第X集。
                    // X 只认真实播放进度：当前线路里最后一个有进度的集；没看过就不显示，不编。
                    if det.lines.indices.contains(vm.lineIdx) {
                        let eps = det.lines[vm.lineIdx].episodes
                        let watchedMax = eps.filter { Store.shared.progress(for: $0.id) > 0 }
                            .map { $0.index + 1 }.max() ?? 0
                        HStack(spacing: 14) {
                            AsyncImage(url: URL(string: vm.currentDrama?.pic ?? "")) { phase in
                                if let img = phase.image {
                                    img.resizable().aspectRatio(contentMode: .fill)
                                } else {
                                    Color(white: 0.2)
                                }
                            }
                            .frame(width: 64, height: 90)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            VStack(alignment: .leading, spacing: 5) {
                                Text(vm.currentDrama?.name ?? "")
                                    .font(.title3).bold().foregroundColor(.white).lineLimit(2)
                                Text("选集 · 共 \(eps.count) 集")
                                    .font(.subheadline).foregroundColor(.gray)
                                if watchedMax > 0 {
                                    Text("已看到第 \(watchedMax) 集")
                                        .font(.subheadline).foregroundColor(Color.chachaTeal)
                                }
                            }
                            Spacer()
                        }
                        .padding(.horizontal)
                        .padding(.top, 14)
                        .padding(.bottom, 6)
                    }
                    // 介绍 + 线路 + 集数网格同在一个滚动区（1.2.18），介绍展开不挤压网格。
                    ScrollView {
                    // 剧情介绍（1.2.18）：用已加载 detail.content，不新发请求；为空整区不显示。
                    let intro = cleanedIntro(det.content)
                    if !intro.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(intro)
                                .font(.subheadline)
                                .foregroundColor(Color.white.opacity(0.75))
                                .lineLimit(introExpanded ? nil : 3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if intro.count > 90 {
                                Button(introExpanded ? "收起" : "展开") {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        introExpanded.toggle()
                                    }
                                }
                                .font(.subheadline)
                                .foregroundColor(Color.chachaTeal)
                            }
                        }
                        .padding(.horizontal)
                        .padding(.top, 8)
                    }
                    // 倍速选择（1.2.19）：记住选择，切集/切剧保持；长按屏幕仍是临时 2.0x。
                    HStack(spacing: 8) {
                        Text("倍速").font(.subheadline).foregroundColor(.gray)
                        ForEach([Float(0.75), 1, 1.25, 1.5, 2], id: \.self) { r in
                            Button(rateLabel(r)) { vm.player.setRate(r) }
                                .buttonStyle(.bordered)
                                .tint(vm.player.playbackRate == r ? Color.chachaTeal : .gray)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.top, 8)
                    HStack(spacing: 8) {
                        if let drama = vm.currentDrama, let ep = vm.currentEpisode,
                           det.lines.indices.contains(vm.lineIdx) {
                            if downloads.isDownloaded(epId: ep.id) {
                                Label("本集已下载", systemImage: "checkmark.circle.fill")
                                    .font(.caption).foregroundColor(Color.chachaTeal)
                            } else if let p = downloads.pendingState(epId: ep.id), p.failed == nil {
                                Text("下载中 \(Int(p.progress * 100))%")
                                    .font(.caption).foregroundColor(.gray)
                            } else {
                                Button {
                                    downloads.start(drama: drama,
                                                    lineLabel: det.lines[vm.lineIdx].label,
                                                    episode: ep)
                                } label: {
                                    Label("下载当前集", systemImage: "arrow.down.circle")
                                        .font(.caption)
                                }
                                .buttonStyle(.bordered).tint(Color.chachaTeal)
                            }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.top, 8)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(det.lines.indices, id: \.self) { li in
                                let label = det.lines[li].label.isEmpty ? "线路\(li + 1)" : det.lines[li].label
                                Button(label) { vm.setLine(li) }
                                    .buttonStyle(.bordered)
                                    .tint(vm.lineIdx == li ? Color.chachaTeal : .gray)
                            }
                        }
                        .padding(.horizontal)
                    }
                    .padding(.vertical, 8)
                    if det.lines.indices.contains(vm.lineIdx) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 10)], spacing: 10) {
                                ForEach(det.lines[vm.lineIdx].episodes) { ep in
                                    let isCurrent = vm.epIdx == ep.index
                                    let isWatched = Store.shared.progress(for: ep.id) > 0
                                    Button {
                                        vm.jumpToEpisode(ep.index)
                                        dismiss()
                                    } label: {
                                        Text("\(ep.index + 1)")
                                            .font(.subheadline).bold(isCurrent)
                                            .foregroundColor(isCurrent ? Color(red: 0.03, green: 0.13, blue: 0.12) : (isWatched ? Color.white.opacity(0.45) : .white))
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 10)
                                            .background(isCurrent ? Color.chachaTeal : Color.white.opacity(isWatched ? 0.06 : 0.14))
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .overlay(alignment: .topTrailing) {
                                        if downloads.isDownloaded(epId: ep.id) {
                                            Image(systemName: "arrow.down.circle.fill")
                                                .font(.caption2).foregroundColor(Color.chachaTeal)
                                                .offset(x: 3, y: -3)
                                        } else if downloads.pendingState(epId: ep.id) != nil {
                                            Image(systemName: "arrow.down.circle")
                                                .font(.caption2).foregroundColor(.gray)
                                                .offset(x: 3, y: -3)
                                        }
                                    }
                                    .contextMenu {
                                        if downloads.isDownloaded(epId: ep.id) {
                                            Label("已下载，去「我的-离线下载」看",
                                                  systemImage: "checkmark.circle.fill")
                                        } else if let drama = vm.currentDrama {
                                            Button {
                                                downloads.start(drama: drama,
                                                                lineLabel: det.lines[vm.lineIdx].label,
                                                                episode: ep)
                                            } label: {
                                                Label("下载本集", systemImage: "arrow.down.circle")
                                            }
                                        }
                                    }
                                }
                            }
                            .padding()
                        }
                    }
                    if let ep = vm.currentEpisode {
                        Text("正在播：第\(ep.index + 1)集 \(ep.title)")
                            .font(.caption).foregroundColor(.gray).padding(.bottom)
                    }
                } else {
                    EmptyStateView(icon: "list.bullet.rectangle",
                                   title: "暂无选集",
                                   subtitle: "这部剧暂时没有可选的集数")
                }
            }
            .navigationTitle("选集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 跨源搜索：一次搜订阅里的前 5 个源（PY + CMS），按剧名去重，边搜边出结果。

struct SearchSheet: View {
    @ObservedObject var vm: FeedViewModel
    @Environment(\.dismiss) var dismiss
    @State private var wd = ""
    @State private var results: [Drama] = []
    @State private var searching = false
    @State private var status = ""
    @State private var error: String?
    /// 搜索历史（1.2.17）：本机 UserDefaults 存最近 8 个词，搜索执行时记录；
    /// 历史为空时胶囊行用当前源的真实分类名兜底，点胶囊走原搜索路径。
    @State private var history: [String] =
        UserDefaults.standard.stringArray(forKey: "dramaSearchHistory") ?? []

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    TextField("搜全部源剧名", text: $wd)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never)
                    Button("搜索") { Task { await doSearch() } }
                }
                .padding()
                if wd.trimmingCharacters(in: .whitespaces).isEmpty && !searching {
                    let words = history.isEmpty
                        ? Array(vm.classes.map { $0.name }.filter { !$0.isEmpty }.prefix(8))
                        : history
                    if !words.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(history.isEmpty ? "热门分类" : "最近搜过")
                                    .font(.subheadline).bold().foregroundColor(.white)
                                Spacer()
                                if !history.isEmpty {
                                    Button {
                                        history = []
                                        UserDefaults.standard.removeObject(forKey: "dramaSearchHistory")
                                    } label: {
                                        Image(systemName: "trash").font(.caption).foregroundColor(.gray)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 10) {
                                    ForEach(words, id: \.self) { w in
                                        Button(w) {
                                            wd = w
                                            Task { await doSearch() }
                                        }
                                        .font(.subheadline)
                                        .foregroundColor(.white.opacity(0.9))
                                        .padding(.horizontal, 16).padding(.vertical, 8)
                                        .background(Color.white.opacity(0.08))
                                        .clipShape(Capsule())
                                        .overlay(Capsule().stroke(Color.chachaTeal.opacity(0.45), lineWidth: 1))
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal)
                        .padding(.bottom, 12)
                    }
                }
                if searching {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(status).font(.caption).foregroundColor(.gray)
                    }
                    .padding(.bottom, 8)
                }
                if let error = error, results.isEmpty, !searching {
                    EmptyStateView(icon: "magnifyingglass",
                                   title: "没搜到相关短剧",
                                   subtitle: error,
                                   buttonTitle: "清空重搜") {
                        wd = ""
                        self.error = nil
                        results = []
                    }
                    .padding(.top, 24)
                }
                // iPad 大屏（1.2.20）：宽>700 海报格子放大到 140，手机宽<=700 仍 105 不变。
                GeometryReader { geo in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: geo.size.width > 700 ? 140 : 105), spacing: 12)], spacing: 16) {
                        ForEach(results) { d in
                            Button {
                                // 结果来自哪个源就用哪个源播，别用当前源去播别的源的剧。
                                vm.jumpTo(drama: d, source: d.source, inList: results)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    DramaCard(drama: d)
                                    Text(d.source.displayName).font(.caption2)
                                        .foregroundColor(.gray).lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                            .dramaPreview(drama: d) {
                                vm.jumpTo(drama: d, source: d.source, inList: results)
                                dismiss()
                            }
                        }
                    }
                    .padding()
                }
                }
            }
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func doSearch() async {
        let w = wd.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty else { return }
        var h = history.filter { $0 != w }
        h.insert(w, at: 0)
        history = Array(h.prefix(8))
        UserDefaults.standard.set(history, forKey: "dramaSearchHistory")
        searching = true
        error = nil
        results = []
        status = "正在拉订阅…"
        defer { searching = false }
        do {
            let sources = try await PyAPI.subscription(url: Store.shared.subURL)
            var found: [Drama] = []
            var tried = 0
            for s in sources.prefix(5) {
                // PY 源先看脚本是否要 Crypto/lxml：要的话本机跑不起来，直接跳过，不浪费一次桥调用。
                if !s.isCMS {
                    do {
                        let code = try await PyAPI.script(api: s.api)
                        if code.contains("Crypto") || code.contains("lxml") { continue }
                    } catch { continue }
                }
                tried += 1
                status = "正在搜第 \(tried) 个源…"
                do {
                    let list = try await PyAPI.search(source: s, wd: w)
                    let seen = Set(found.map { $0.name })
                    found += list.filter { !$0.name.isEmpty && !seen.contains($0.name) }
                    results = found
                    status = "已搜 \(tried) 个源，共 \(found.count) 部"
                } catch { continue }
            }
            if found.isEmpty {
                error = "前 5 个源都没搜到“\(w)”"
            } else {
                error = nil
            }
        } catch {
            self.error = "订阅加载失败：\(error)"
        }
    }
}

// MARK: - 关注页 + 漫剧页 + 通用剧卡

struct FavoritesGrid: View {
    @ObservedObject var store = Store.shared
    var onPick: (FavoriteDrama) -> Void
    var onBrowse: (() -> Void)? = nil

    var body: some View {
        if store.favorites.isEmpty {
            EmptyStateView(icon: "heart",
                           title: "还没有追的剧",
                           subtitle: "去首页刷到喜欢的，点追剧就行",
                           buttonTitle: onBrowse == nil ? nil : "去逛逛",
                           action: onBrowse)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // iPad 大屏（1.2.20）：宽>700 海报格子放大到 140，手机宽<=700 仍 105 不变。
            GeometryReader { geo in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: geo.size.width > 700 ? 140 : 105), spacing: 12)], spacing: 16) {
                    ForEach(store.favorites) { f in
                        Button { onPick(f) } label: {
                            DramaCard(drama: f.toDrama())
                        }
                        .buttonStyle(.plain)
                        .dramaPreview(drama: f.toDrama()) { onPick(f) }
                    }
                }
                .padding()
            }
            }
        }
    }
}

// MARK: - 继续观看：本机存的进度（看满 5 秒的集），点进去恢复到当时那集、那个进度。

struct ResumeList: View {
    @ObservedObject var vm: FeedViewModel
    @ObservedObject var store = Store.shared

    var body: some View {
        if store.resumes.isEmpty {
            EmptyStateView(icon: "clock.arrow.circlepath",
                           title: "还没有继续观看的记录",
                           subtitle: "看满 5 秒的剧会自动出现在这里",
                           buttonTitle: "去推荐看看") {
                withAnimation(.easeInOut(duration: 0.25)) { vm.topTab = .recommend }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(store.resumes) { item in
                        HStack(spacing: 12) {
                            Button { vm.jumpToResume(item) } label: {
                                HStack(spacing: 12) {
                                    AsyncImage(url: URL(string: item.pic)) { phase in
                                        if let img = phase.image {
                                            img.resizable().aspectRatio(contentMode: .fill)
                                        } else {
                                            Color(white: 0.2)
                                        }
                                    }
                                    .frame(width: 56, height: 78)
                                    .clipped()
                                    .cornerRadius(6)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.name).font(.subheadline).bold()
                                            .foregroundColor(.white).lineLimit(1)
                                        Text("第\(item.epIdx + 1)集 \(item.epTitle)")
                                            .font(.caption).foregroundColor(.gray).lineLimit(1)
                                        Text("已看 \(formatTime(item.time))")
                                            .font(.caption).foregroundColor(Color.chachaTeal)
                                    }
                                    Spacer()
                                    Image(systemName: "play.circle")
                                        .font(.title2).foregroundColor(Color.chachaTeal)
                                }
                            }
                            .buttonStyle(.plain)
                            Button { store.removeResume(id: item.id) } label: {
                                Image(systemName: "trash").foregroundColor(.gray)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal)
                    }
                    Button("清空全部") { store.clearResumes() }
                        .buttonStyle(.bordered)
                        .padding(.top, 8)
                }
                .padding(.vertical)
            }
        }
    }

    private func formatTime(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        let i = Int(s)
        return "\(i / 60):\(String(format: "%02d", i % 60))"
    }
}

struct CategoryBrowser: View {
    @ObservedObject var vm: FeedViewModel
    var onPick: (Drama, [Drama]) -> Void
    @State private var selCat = ""
    @State private var items: [Drama] = []
    @State private var pg = 1
    @State private var pagecount = 1
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            if vm.classes.isEmpty {
                Text("该源无分类，显示首页推荐").foregroundColor(.gray).font(.caption)
                    .padding(.vertical, 8)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Button("全部") { Task { await pickCat("") } }
                            .buttonStyle(.bordered)
                            .tint(selCat.isEmpty ? Color.chachaTeal : .gray)
                        ForEach(vm.classes) { c in
                            Button(c.name) { Task { await pickCat(c.id) } }
                                .buttonStyle(.bordered)
                                .tint(selCat == c.id ? Color.chachaTeal : .gray)
                        }
                    }
                    .padding(.horizontal)
                }
                .padding(.vertical, 8)
            }
            if loading && items.isEmpty {
                Spacer()
                ProgressView()
                Spacer()
            } else if let error = error, items.isEmpty {
                EmptyStateView(icon: "exclamationmark.triangle",
                               title: "分类加载失败",
                               subtitle: error,
                               buttonTitle: "显示全部") { Task { await pickCat("") } }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if items.isEmpty {
                EmptyStateView(icon: "rectangle.stack",
                               title: "这个分类暂无内容",
                               subtitle: "换个分类看看，或回到全部",
                               buttonTitle: "显示全部") { Task { await pickCat("") } }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // iPad 大屏（1.2.20）：宽>700 海报格子放大到 140，手机宽<=700 仍 105 不变。
                GeometryReader { geo in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: geo.size.width > 700 ? 140 : 105), spacing: 12)], spacing: 16) {
                        ForEach(items) { d in
                            Button { onPick(d, items) } label: {
                                DramaCard(drama: d)
                            }
                            .buttonStyle(.plain)
                            .dramaPreview(drama: d) { onPick(d, items) }
                        }
                    }
                    .padding()
                    if !selCat.isEmpty && pg < pagecount {
                        Button("加载更多") { Task { await loadMore() } }
                            .buttonStyle(.bordered)
                            .padding(.bottom)
                    }
                }
                }
            }
            if let error = error, !items.isEmpty {
                Text(error).font(.caption).foregroundColor(.red).padding(.horizontal)
            }
        }
        .onAppear { if items.isEmpty { items = vm.dramas } }
        .onChange(of: vm.dramas) { new in
            if selCat.isEmpty { items = new }
        }
    }

    private func pickCat(_ id: String) async {
        selCat = id
        pg = 1
        loading = true
        defer { loading = false }
        do {
            if id.isEmpty {
                items = vm.dramas
                pagecount = 1
                error = nil
            } else {
                guard let s = vm.source else {
                    error = "请先在剧场选一个源"
                    return
                }
                let (list, pc) = try await PyAPI.category(source: s, tid: id, pg: 1)
                items = list
                pagecount = pc
                error = nil
            }
        } catch {
            self.error = "分类加载失败：\(error)"
        }
    }

    private func loadMore() async {
        guard let s = vm.source, !selCat.isEmpty, pg < pagecount else { return }
        loading = true
        defer { loading = false }
        do {
            let (list, _) = try await PyAPI.category(source: s, tid: selCat, pg: pg + 1)
            items += list
            pg += 1
        } catch {
            self.error = "翻页失败：\(error)"
        }
    }
}

struct DramaCard: View {
    var drama: Drama
    var width: CGFloat = 110
    @ObservedObject var store = Store.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                AsyncImage(url: URL(string: drama.pic)) { phase in
                    if let img = phase.image {
                        img.resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Color(white: 0.2)
                    }
                }
                .frame(width: width, height: width * 1.4)
                .clipped()
                if !drama.remarks.isEmpty {
                    Text(drama.remarks)
                        .font(.caption2).bold()
                        .foregroundColor(Color.chachaTeal)
                        .lineLimit(1)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.black.opacity(0.55))
                }
                // 卡片进度条（1.2.19）：真实观看进度才显示，没有就不显示。
                if let frac = store.cardProgress(dramaId: drama.id), frac > 0.01 {
                    VStack {
                        Spacer()
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.white.opacity(0.25)).frame(height: 3)
                            Rectangle().fill(Color.chachaTeal)
                                .frame(width: width * frac, height: 3)
                        }
                    }
                }
            }
            .frame(width: width, height: width * 1.4)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            Text(drama.name).font(.caption).bold().lineLimit(2).foregroundColor(.white)
        }
        .frame(width: width)
    }
}

// MARK: - 空状态（1.2.17）：大图标 + 一句文案 + 可选按钮（按钮只走现成跳转，没有就不显示）。

struct EmptyStateView: View {
    var icon: String
    var title: String
    var subtitle: String
    var buttonTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().fill(Color.chachaTeal.opacity(0.14))
                    .frame(width: 96, height: 96)
                Image(systemName: icon)
                    .font(.system(size: 40, weight: .light))
                    .foregroundColor(Color.chachaTeal)
            }
            Text(title).font(.headline).foregroundColor(.white)
                .multilineTextAlignment(.center)
            Text(subtitle).font(.subheadline).foregroundColor(.gray)
                .multilineTextAlignment(.center)
            if let buttonTitle = buttonTitle, let action = action {
                Button(buttonTitle) { action() }
                    .font(.subheadline).bold()
                    .foregroundColor(Color(red: 0.03, green: 0.13, blue: 0.12))
                    .padding(.horizontal, 34).padding(.vertical, 12)
                    .background(Color.chachaTeal)
                    .clipShape(Capsule())
                    .buttonStyle(.plain)
                    .padding(.top, 4)
            }
        }
        .padding(.horizontal, 32)
    }
}

// MARK: - 长按预览（1.2.17）：系统 contextMenu 长按弹出大封面预览，菜单里「立即播放」走原点按路径；
// 正常点按与滚动不受影响。Drama 数据里没有简介字段，只显示剧名/集数备注/来源，绝不编简介。

struct DramaPreviewView: View {
    var drama: Drama

    var body: some View {
        HStack(spacing: 14) {
            AsyncImage(url: URL(string: drama.pic)) { phase in
                if let img = phase.image {
                    img.resizable().aspectRatio(contentMode: .fill)
                } else {
                    Color(white: 0.2)
                }
            }
            .frame(width: 118, height: 165)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 8) {
                Text(drama.name).font(.headline).bold()
                    .foregroundColor(.white).lineLimit(3)
                if !drama.remarks.isEmpty {
                    Text(drama.remarks).font(.subheadline)
                        .foregroundColor(Color.chachaTeal).lineLimit(2)
                }
                Text(drama.source.displayName).font(.caption)
                    .foregroundColor(.gray).lineLimit(1)
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "play.fill").font(.caption)
                    Text("立即播放").font(.subheadline).bold()
                }
                .foregroundColor(Color(red: 0.03, green: 0.13, blue: 0.12))
                .padding(.horizontal, 18).padding(.vertical, 9)
                .background(Color.chachaTeal)
                .clipShape(Capsule())
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(width: 320, height: 197)
        .background(Color(red: 0.09, green: 0.10, blue: 0.12))
    }
}

extension View {
    /// 给剧卡按钮挂长按预览：预览大图 + 菜单「立即播放」（与点按同一动作）。
    func dramaPreview(drama: Drama, onPlay: @escaping () -> Void) -> some View {
        contextMenu {
            Button(action: onPlay) {
                Label("立即播放", systemImage: "play.fill")
            }
        } preview: {
            DramaPreviewView(drama: drama)
        }
    }
}


// MARK: - 封面主色（1.2.19 氛围光）：后台下载封面降采样取平均色，按地址缓存；失败返回 nil 不晕染。

actor CoverColor {
    static let shared = CoverColor()
    private var cache: [String: Color] = [:]

    func color(for pic: String) async -> Color? {
        if pic.isEmpty { return nil }
        if let c = cache[pic] { return c }
        guard let url = URL(string: pic),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let img = UIImage(data: data) else { return nil }
        let c = Self.averageColor(img)
        if let c = c { cache[pic] = c }
        return c
    }

    private static func averageColor(_ image: UIImage) -> Color? {
        // 画进 1x1 上下文即得平均色，便宜且够用。
        var pixel: [UInt8] = [0, 0, 0, 0]
        guard let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8,
                                  bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let cg = image.cgImage else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Color(red: Double(pixel[0]) / 255, green: Double(pixel[1]) / 255,
                     blue: Double(pixel[2]) / 255)
    }
}
