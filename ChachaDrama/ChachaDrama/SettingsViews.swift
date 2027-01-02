import SwiftUI

/// 我的：订阅地址、内嵌 Python 版本、PY 自检、本地报错日志。
struct SettingsView: View {
    /// 是否正显示在底栏「我的」页（三页常驻只切显隐，靠它触发统计数字滚动）。
    var isActive: Bool = false
    /// 新集直达（1.2.19）要跳回首页播新集，所以把 feedVM 和底栏选择传进来。
    @ObservedObject var vm: FeedViewModel
    @Binding var tabSelection: Int
    @ObservedObject var store = Store.shared
    @ObservedObject var downloads = DownloadManager.shared
    @State private var showUpdatedList = false
    @State private var showDownloads = false
    @State private var subURLs = Store.shared.subURLs
    @State private var activeURL = Store.shared.subURL
    @State private var newURLText = ""
    @State private var savedHint = ""
    @State private var refreshing = false
    @State private var selfTestResult = ""
    @State private var testing = false
    @State private var logText = ErrorLog.read()
    @State private var tgBase = TgAPI.base
    @State private var tgSavedHint = ""
    @State private var showTgAuth = false
    @State private var showPyImport = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // 头像区 + 真实统计（追剧=收藏数，导入源=本地 PY 数，最近观看=续播记录数）
                HStack(spacing: 14) {
                    Text("茶")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundColor(Color(red: 0.03, green: 0.13, blue: 0.12))
                        .frame(width: 64, height: 64)
                        .background(Color.chachaTeal)
                        .clipShape(Circle())
                    VStack(alignment: .leading, spacing: 5) {
                        Text("茶茶短剧").font(.title2).bold().foregroundColor(.white)
                        Text("追剧 \(store.favorites.count) · 导入源 \(LocalPy.localSources().count) · 最近观看 \(store.resumes.count)")
                            .font(.subheadline).foregroundColor(.gray)
                    }
                    Spacer()
                }
                if store.updatedFavoriteCount > 0 {
                    Button { showUpdatedList = true } label: {
                        HStack(spacing: 8) {
                            Circle().fill(Color(red: 1, green: 0.18, blue: 0.33)).frame(width: 9, height: 9)
                            Text("\(store.updatedFavoriteCount) 部追剧有新集，点这里直达")
                                .font(.subheadline).foregroundColor(.white)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption).foregroundColor(.gray)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        .background(Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                    .sheet(isPresented: $showUpdatedList) {
                        UpdatedFavoritesView(vm: vm, tabSelection: $tabSelection)
                    }
                }
                HStack(spacing: 12) {
                    AnimatedStatCard(value: store.favorites.count, label: "追剧", isActive: isActive)
                    AnimatedStatCard(value: LocalPy.localSources().count, label: "导入源", isActive: isActive)
                    AnimatedStatCard(value: store.resumes.count, label: "最近观看", isActive: isActive)
                }
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("离线下载", icon: "arrow.down.circle.fill")
                    Button {
                        showDownloads = true
                    } label: {
                        HStack {
                            Text(downloads.items.isEmpty
                                 ? "还没有下载的集"
                                 : "已下载 \(downloads.items.count) 集 · \(DownloadManager.formatBytes(downloads.totalBytes()))")
                                .font(.subheadline).foregroundColor(.white)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundColor(.gray)
                        }
                    }
                    .buttonStyle(.plain)
                    Text("在选集页长按集数或点「下载当前集」；下好后没网也能看，左滑可删。")
                        .font(.caption).foregroundColor(.gray)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .sheet(isPresented: $showDownloads) { DownloadsView() }
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("订阅接口", icon: "antenna.radiowaves.left.and.right")
                    ForEach(subURLs, id: \.self) { url in
                        HStack {
                            Button {
                                activateSubURL(url)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: url == activeURL ? "checkmark.circle.fill" : "circle")
                                        .foregroundColor(url == activeURL ? Color.chachaTeal : .gray)
                                    Text(url).font(.caption).lineLimit(2)
                                }
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            if subURLs.count > 1 {
                                Button {
                                    Store.shared.removeSubURL(url)
                                    syncSubURLs()
                                    savedHint = "已删除该接口"
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.bordered).tint(Color.chachaTeal)
                            }
                        }
                    }
                    TextField("新增订阅地址", text: $newURLText)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never)
                    HStack {
                        Button("添加并切换") {
                            let url = newURLText.trimmingCharacters(in: .whitespaces)
                            guard !url.isEmpty else {
                                savedHint = "地址不能为空"
                                return
                            }
                            if subURLs.contains(url) {
                                activateSubURL(url)
                                savedHint = "已在列表中，已切换为当前接口"
                            } else {
                                Store.shared.subURLs = subURLs + [url]
                                Store.shared.setActiveSubURL(url)
                                newURLText = ""
                                syncSubURLs()
                                savedHint = "已添加并切换为当前接口"
                            }
                        }
                        .buttonStyle(.bordered).tint(Color.chachaTeal)
                        Button(refreshing ? "刷新中…" : "刷新订阅") {
                            Task { await refreshSubscription() }
                        }
                        .buttonStyle(.bordered).tint(Color.chachaTeal)
                        .disabled(refreshing)
                        Button("恢复默认") {
                            Store.shared.subURLs = [PyAPI.defaultSubscription]
                            Store.shared.subURL = PyAPI.defaultSubscription
                            syncSubURLs()
                            savedHint = "已恢复默认 ok海豚订阅"
                        }
                        .buttonStyle(.bordered).tint(Color.chachaTeal)
                    }
                    Text("点地址切换当前接口；刷新会重新拉当前接口并清掉已缓存的 PY 脚本，新加的源去剧场就能看到。")
                        .font(.caption).foregroundColor(.gray)
                    if !savedHint.isEmpty {
                        Text(savedHint).font(.caption).foregroundColor(.gray)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("本地 PY 源", icon: "arrow.down.circle.fill")
                    Button("导入 PY 文件") { showPyImport = true }
                        .buttonStyle(.bordered).tint(Color.chachaTeal)
                    Text("单独导入一个 py：粘贴链接下载或粘贴代码；也可以在文件 App 里长按 .py 文件 → 共享 → 茶茶短剧。导入的源排在剧场换源最前面，首页也先试它。")
                        .font(.caption).foregroundColor(.gray)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .sheet(isPresented: $showPyImport) {
                    NavigationStack { PyImportView() }
                }
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("Telegram 采集端", icon: "paperplane.fill")
                    TextField("采集端地址", text: $tgBase)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never)
                    HStack {
                        Button("保存地址") {
                            let url = tgBase.trimmingCharacters(in: .whitespaces)
                            guard !url.isEmpty else {
                                tgSavedHint = "地址不能为空"
                                return
                            }
                            TgAPI.base = url
                            tgSavedHint = "已保存，去首页 TG 档位查看"
                        }
                        .buttonStyle(.bordered).tint(Color.chachaTeal)
                        Button("扫码登录") { showTgAuth = true }
                            .buttonStyle(.bordered).tint(Color.chachaTeal)
                    }
                    Text("采集端跑在家里软路由上（默认 http://192.168.31.254:8899）；地址不对或服务没起，首页 TG 页会提示连不上。会话过期时在这里扫码重登，不用上路由器输验证码。")
                        .font(.caption).foregroundColor(.gray)
                    if !tgSavedHint.isEmpty {
                        Text(tgSavedHint).font(.caption).foregroundColor(.gray)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .sheet(isPresented: $showTgAuth) { TgAuthView() }
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("内嵌 Python", icon: "cpu")
                    Text(PyRuntime.version).font(.caption).foregroundColor(.gray)
                        .lineLimit(2)
                    Text("与 GHT63 iOS 同款 BeeWare 3.11 内嵌解释器；扩展模块的加载情况见自检结果。")
                        .font(.caption).foregroundColor(.gray)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("PY 自检", icon: "checkmark.shield.fill")
                    Button(testing ? "自检中…" : "开始自检") {
                        Task { await runSelfTest() }
                    }
                    .buttonStyle(.bordered).tint(Color.chachaTeal)
                    .disabled(testing)
                    if !selfTestResult.isEmpty {
                        Text(selfTestResult).font(.system(.caption, design: .monospaced))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("报错日志（本机）", icon: "doc.text.fill")
                    ScrollView {
                        Text(logText).font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 240)
                    HStack {
                        Button("刷新") { logText = ErrorLog.read() }.buttonStyle(.bordered).tint(Color.chachaTeal)
                        Button("清空") {
                            ErrorLog.clear()
                            logText = "暂无日志"
                        }.buttonStyle(.bordered).tint(Color.chachaTeal)
                        ShareLink(item: logText) { Text("分享") }.buttonStyle(.bordered).tint(Color.chachaTeal)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 16))
                Text("茶茶短剧 1.2.20（原生版）")
                    .font(.caption).foregroundColor(.gray)
                Text("说明：本版接订阅里的 PY 源与 CMS 源（也可单独导入本地 py 源），另接家里 Telegram 采集端（首页 TG 档位：剧聚合、收藏、继续观看、频道管理、缺集补全、扫码登录）；要 Crypto/lxml 的源能不能跑，看上面自检里 Crypto.Cipher.AES / lxml.etree 两行（自签下扩展模块要转成框架才能加载）。")
                    .font(.caption).foregroundColor(.gray)
            }
            .padding()
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(LinearGradient(colors: [Color(red: 0.02, green: 0.13, blue: 0.13),
                                        Color(red: 0.03, green: 0.04, blue: 0.05)],
                               startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .navigationTitle("我的")
        .task { await Store.shared.checkFavoriteUpdates() }
    }

    private func sectionTitle(_ title: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundColor(Color.chachaTeal)
                .frame(width: 28, height: 28)
                .background(Color.chachaTeal.opacity(0.16))
                .clipShape(Circle())
            Text(title).font(.headline).foregroundColor(.white)
        }
    }

    private func syncSubURLs() {
        subURLs = Store.shared.subURLs
        activeURL = Store.shared.subURL
    }

    private func activateSubURL(_ url: String) {
        Store.shared.setActiveSubURL(url)
        syncSubURLs()
        savedHint = "已切换为当前接口，去剧场查看"
    }

    private func refreshSubscription() async {
        refreshing = true
        defer { refreshing = false }
        do {
            let sources = try await PyAPI.subscription(url: Store.shared.subURL)
            PyAPI.clearScriptCache()
            let py = sources.filter { !$0.isCMS }.count
            let cms = sources.count - py
            savedHint = "已刷新：当前接口共 \(sources.count) 个源（PY \(py) 个、CMS \(cms) 个），去剧场查看"
        } catch {
            savedHint = "刷新失败：\(firstLine("\(error)"))"
        }
    }

    private func probeScript(_ mod: String) -> String {
        "import \(mod)\nfrom base.spider import BaseSpider\nclass Spider(BaseSpider):\n    def homeContent(self, filter=False):\n        return {'class': [], 'list': []}\n"
    }

    private func firstLine(_ s: String, max: Int = 200) -> String {
        let line = s.components(separatedBy: .newlines).first ?? s
        return line.count > max ? String(line.prefix(max)) + "…" : line
    }

    private func runSelfTest() async {
        testing = true
        defer { testing = false }
        var lines: [String] = []
        // 标准库扩展 + Crypto/lxml：后两行就是要 Crypto/lxml 的源能不能跑的答案。
        for mod in ["_hashlib", "_sha2", "_sha256", "_ssl", "ssl", "math", "re", "_struct", "Crypto.Cipher.AES", "lxml.etree"] {
            do {
                _ = try await PyAPI.runOffMain(code: probeScript(mod), ext: "", method: "home", argsJson: "[]")
                lines.append("✓ \(mod)")
            } catch {
                lines.append("✗ \(mod)：\(firstLine("\(error)"))")
            }
        }
        do {
            let sources = try await PyAPI.subscription(url: Store.shared.subURL)
            let py = sources.filter { !$0.isCMS }.count
            let cms = sources.count - py
            lines.append("订阅 PY 源 \(py) 个、CMS 源 \(cms) 个")
            var tried = 0
            for s in sources where tried < 3 {
                // CMS 源不用脚本，直接拉首页测；PY 源先看脚本是否要 Crypto/lxml。
                if s.isCMS {
                    tried += 1
                    do {
                        let (cls, list) = try await PyAPI.home(source: s)
                        Store.shared.markSourceOK(s.api)
                        lines.append("✓ \(s.displayName) [CMS]：分类 \(cls.count) 个、推荐 \(list.count) 条")
                    } catch {
                        Store.shared.markSourceFailed(s.api)
                        lines.append("✗ \(s.displayName) [CMS]：\(firstLine("\(error)"))")
                    }
                    continue
                }
                let code = (try? await PyAPI.script(api: s.api)) ?? ""
                if code.contains("Crypto") || code.contains("lxml") { continue }
                tried += 1
                do {
                    let (cls, list) = try await PyAPI.home(source: s)
                    Store.shared.markSourceOK(s.api)
                    lines.append("✓ \(s.displayName)：分类 \(cls.count) 个、推荐 \(list.count) 条")
                } catch {
                    Store.shared.markSourceFailed(s.api)
                    lines.append("✗ \(s.displayName)：\(firstLine("\(error)"))")
                }
            }
            if tried == 0 {
                lines.append("前几个源都要 Crypto/lxml，跳过源测试")
            }
        } catch {
            lines.append("订阅加载失败：\(firstLine("\(error)"))")
        }
        selfTestResult = lines.joined(separator: "\n")
    }
}

/// 统计卡（1.2.17）：切到「我的」页时数字从 0 滚到真实值（约 0.6 秒），真值不变。
struct AnimatedStatCard: View {
    var value: Int
    var label: String
    var isActive: Bool
    @State private var displayed = 0

    var body: some View {
        VStack(spacing: 4) {
            Text("\(displayed)").font(.title).bold().foregroundColor(Color.chachaTeal)
                .contentTransition(.numericText())
                .animation(.easeOut(duration: 0.6), value: displayed)
            Text(label).font(.caption).foregroundColor(.gray)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .background(Color.white.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .onAppear { if isActive { roll() } }
        .onChange(of: isActive) { active in
            if active { roll() }
        }
        .onChange(of: value) { newValue in
            if isActive {
                withAnimation(.easeOut(duration: 0.6)) { displayed = newValue }
            } else {
                displayed = newValue
            }
        }
    }

    private func roll() {
        displayed = 0
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.6)) { displayed = value }
        }
    }
}


// MARK: - 新集直达列表（1.2.19）：列出本轮检查确认有新集的追剧，点一部跳到第一集新集。

struct UpdatedFavoritesView: View {
    @ObservedObject var vm: FeedViewModel
    @Binding var tabSelection: Int
    @ObservedObject var store = Store.shared
    @Environment(\.dismiss) var dismiss

    var body: some View {
        NavigationStack {
            Group {
                let list = store.favorites.filter { store.updatedFavoriteIds.contains($0.id) }
                if list.isEmpty {
                    EmptyStateView(icon: "checkmark.circle",
                                   title: "没有新集了",
                                   subtitle: "追的剧都看到最新了")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(list) { fav in
                        Button {
                            dismiss()
                            tabSelection = 0
                            vm.jumpToUpdated(fav)
                        } label: {
                            HStack(spacing: 12) {
                                AsyncImage(url: URL(string: fav.pic)) { phase in
                                    if let img = phase.image {
                                        img.resizable().aspectRatio(contentMode: .fill)
                                    } else {
                                        Color(white: 0.2)
                                    }
                                }
                                .frame(width: 48, height: 67)
                                .clipped()
                                .cornerRadius(6)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(fav.name).font(.subheadline).bold()
                                        .foregroundColor(.white).lineLimit(1)
                                    if let n = store.updatedEpisodeCounts[fav.id], n > 0 {
                                        Text("新增 \(n) 集，点开从新集看起")
                                            .font(.caption).foregroundColor(Color.chachaTeal)
                                    }
                                }
                                Spacer()
                                Image(systemName: "play.circle")
                                    .font(.title2).foregroundColor(Color.chachaTeal)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.white.opacity(0.05))
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(LinearGradient(colors: [Color(red: 0.02, green: 0.13, blue: 0.13),
                                            Color(red: 0.03, green: 0.04, blue: 0.05)],
                                       startPoint: .top, endPoint: .bottom).ignoresSafeArea())
            .navigationTitle("追剧新集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
