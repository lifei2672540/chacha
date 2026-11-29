import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - 数据库视频库 Tab（1.5.17 建，1.5.19 改上滑自动加载）
//
// 入口在第 8 个 Tab（tag 7，GlassTabBar 同款玻璃条）。
// 结构照 TgHomeView / TgBrowseView：分类 → 视频网格 → 详情（现有 DetailView）→
// 播放（现有 PlayerView，直连 .m3u8 不嗅探）。
// 卡片不用 PosterCard：它会按标题去 TMDB 匹配海报，库里的标题去 TMDB 查不到还费请求，
// 这里用 DbPosterCard（同款布局，只显示库自己的封面）。

struct DbHomeView: View {
    @StateObject private var lib = DbLibrary.shared
    @State private var types: [String] = []
    @State private var selectedType = "actress"
    @State private var categories: [DbCategory] = []
    @State private var catPage = 1
    @State private var catHasMore = true
    @State private var catLoading = false
    @State private var latest: [DbVideo] = []
    @State private var latestPage = 1
    @State private var latestHasMore = true
    @State private var latestLoading = false
    @State private var keyword = ""
    @State private var results: [DbVideo] = []
    @State private var resultPage = 1
    @State private var resultHasMore = true
    @State private var searching = false
    @State private var searchLoading = false
    @State private var showImporter = false
    @State private var importing = false
    @State private var importError: String?
    @State private var showDeleteConfirm = false

    private var searchingActive: Bool { searching || !results.isEmpty }

    var body: some View {
        NavigationStack {
            Group {
                if !lib.isOpen {
                    importView
                } else {
                    libraryView
                }
            }
            .navigationTitle("数据库")
            .toolbarBackground(.visible, for: .navigationBar)
        }
        .task {
            _ = await lib.restoreIfNeeded()
            if let url = lib.pendingOpenURL {
                lib.pendingOpenURL = nil
                startImport(url)
            }
            types = await lib.categoryTypes()
            if let first = types.first { selectedType = first }
            if lib.isOpen {
                await loadCategories(reset: true)
                await loadLatest(reset: true)
            }
        }
        // 玻璃底栏留空：各 tab 的 NavigationStack 上都要写（1.4.3 的教训）。
        .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 76) }
    }

    /// 导入流程（选择器和“共享 → 茶茶点播”两条路共用）：拷文件 → 开库 → 刷新分类和最新。
    private func startImport(_ url: URL) {
        importing = true
        importError = nil
        Task {
            do {
                try await lib.importFile(from: url)
                types = await lib.categoryTypes()
                if let first = types.first { selectedType = first }
                await loadCategories(reset: true)
                await loadLatest(reset: true)
            } catch {
                importError = error.localizedDescription
            }
            importing = false
        }
    }

    // MARK: - 未导入

    private var importView: some View {
        VStack(spacing: 16) {
            Text("还没有导入数据库")
                .font(.headline).foregroundColor(.white)
            Text("在文件 App 里挑解压出来的 .db 文件（不是 .sql.gz，也不是 .db.gz）。文件会拷进 App 里，只读打开，原文件不动；库有 700 多 MB，拷过来要等一会儿。如果文件在 iCloud 云盘，先在文件 App 里下载到本机再选；也可以在文件 App 里长按 .db → 共享 → 茶茶点播，直接导进来。")
                .font(.subheadline).foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            if importing {
                ProgressView("正在拷文件…")
            } else {
                Button("选择 .db 文件") { showImporter = true }
                    .buttonStyle(.borderedProminent).tint(.red)
            }
            if let err = importError {
                Text(err).font(.caption).foregroundColor(.red)
                    .multilineTextAlignment(.center)
            }
            Text("库从哪来：魔蚁频道置顶的配套数据库，.db.gz 解压后就是它。")
                .font(.caption).foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
        .sheet(isPresented: $showImporter) {
            DbDocumentPicker(
                onPick: { url in
                    showImporter = false
                    startImport(url)
                },
                onCancel: { showImporter = false }
            )
        }
    }

    // MARK: - 已导入

    private var libraryView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    TextField("搜标题或编号", text: $keyword)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled(true)
                        .textInputAutocapitalization(.never)
                        .onSubmit { Task { await runSearch(reset: true) } }
                    Button("搜索") { Task { await runSearch(reset: true) } }
                        .buttonStyle(.borderedProminent).tint(.red)
                    if searchingActive {
                        Button("清除") {
                            searching = false
                            keyword = ""
                            results = []
                        }
                    }
                }
                .padding(.horizontal)

                if searchingActive {
                    searchSection
                } else {
                    browseSection
                }

                HStack {
                    Text("\(lib.dbName) · \(lib.videoCount) 部")
                        .font(.caption).foregroundColor(.secondary)
                    Spacer()
                    Button("删除数据库", role: .destructive) { showDeleteConfirm = true }
                        .font(.caption)
                }
                .padding(.horizontal)
            }
            .padding(.vertical)
        }
        .alert("删除数据库？", isPresented: $showDeleteConfirm) {
            Button("删除", role: .destructive) {
                lib.removeLibrary()
                types = []
                categories = []
                latest = []
                results = []
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("App 里拷的那份会删掉，文件 App 里的原文件不动。")
        }
        .onChange(of: selectedType) { _ in Task { await loadCategories(reset: true) } }
    }

    private var browseSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 分类类型：演员 / 分类 / 标签 / 演员榜 / 视频榜（库里有的才显示）
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(types, id: \.self) { t in
                        Button(DbCategory(type: t, name: "", count: 0, cover: "").typeLabel) {
                            selectedType = t
                        }
                        .buttonStyle(.borderedProminent).tint(selectedType == t ? .red : .gray)
                    }
                }
                .padding(.horizontal)
            }
            if catLoading && categories.isEmpty {
                ProgressView().frame(maxWidth: .infinity)
            } else if categories.isEmpty {
                Text("这个分类下是空的").foregroundColor(.secondary).padding(.horizontal)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 12)], spacing: 16) {
                    ForEach(categories) { c in
                        NavigationLink(destination: DbCategoryView(category: c)) {
                            DbCategoryCard(category: c)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
                if catHasMore {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .onAppear { Task { await loadCategories(reset: false) } }
                }
            }

            Text("最新入库").font(.headline).foregroundColor(.white).padding(.horizontal)
            if latestLoading && latest.isEmpty {
                ProgressView().frame(maxWidth: .infinity)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 12)], spacing: 16) {
                    ForEach(latest) { v in
                        NavigationLink(destination: DbDetailLoader(vod: v)) {
                            DbPosterCard(video: v)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
                if latestHasMore {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .onAppear { Task { await loadLatest(reset: false) } }
                }
            }
        }
    }

    private var searchSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("已载入 \(results.count) 条").font(.headline).foregroundColor(.white).padding(.horizontal)
            if searchLoading && results.isEmpty {
                ProgressView().frame(maxWidth: .infinity)
            } else if results.isEmpty && !searchLoading {
                Text("没搜到：换个词，或直接搜编号。").foregroundColor(.secondary).padding(.horizontal)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 12)], spacing: 16) {
                    ForEach(results) { v in
                        NavigationLink(destination: DbDetailLoader(vod: v)) {
                            DbPosterCard(video: v)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
                if resultHasMore {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .onAppear { Task { await runSearch(reset: false) } }
                }
            }
        }
    }

    // MARK: - 加载

    private func loadCategories(reset: Bool) async {
        if catLoading { return }
        catLoading = true
        defer { catLoading = false }
        if reset {
            catPage = 1
            categories = []
            catHasMore = true
        }
        let page = await lib.categories(type: selectedType, page: catPage)
        categories.append(contentsOf: page)
        catHasMore = page.count >= 60
        catPage += 1
    }

    private func loadLatest(reset: Bool) async {
        if latestLoading { return }
        latestLoading = true
        defer { latestLoading = false }
        if reset {
            latestPage = 1
            latest = []
            latestHasMore = true
        }
        let page = await lib.latestVideos(page: latestPage)
        latest.append(contentsOf: page)
        latestHasMore = page.count >= 30
        latestPage += 1
    }

    private func runSearch(reset: Bool) async {
        let kw = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else { return }
        if searchLoading { return }
        searchLoading = true
        defer { searchLoading = false }
        if reset {
            resultPage = 1
            results = []
            resultHasMore = true
            searching = true
        }
        let page = await lib.searchVideos(keyword: kw, page: resultPage)
        results.append(contentsOf: page)
        resultHasMore = page.count >= 30
        resultPage += 1
    }
}

// MARK: - 分类卡片（封面 + 名字 + 片数）

private struct DbCategoryCard: View {
    var category: DbCategory
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            AsyncImage(url: URL(string: category.cover)) { phase in
                switch phase {
                case .success(let img): img.resizable().scaledToFill()
                default: Color.gray.opacity(0.3)
                }
            }
            .frame(width: 110, height: 154)
            .clipped()
            .cornerRadius(12)
            Text(category.name).font(.subheadline).foregroundColor(.white).lineLimit(1)
            Text("\(category.count) 部").font(.caption).foregroundColor(.gray).lineLimit(1)
        }
        .frame(width: 110, alignment: .leading)
    }
}

// MARK: - 视频卡片（PosterCard 同款布局，不走 TMDB 匹配）

private struct DbPosterCard: View {
    var video: DbVideo
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topTrailing) {
                AsyncImage(url: URL(string: video.pic)) { phase in
                    switch phase {
                    case .success(let img): img.resizable().scaledToFill()
                    default: Color.gray.opacity(0.3)
                    }
                }
                .frame(width: 110, height: 154)
                .clipped()
                .cornerRadius(12)
                if !video.remarks.isEmpty {
                    Text(video.remarks)
                        .font(.caption2.bold())
                        .foregroundColor(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.black.opacity(0.65))
                        .cornerRadius(6)
                        .padding(6)
                        .lineLimit(1)
                }
            }
            Text(video.title).font(.subheadline).foregroundColor(.white).lineLimit(1)
            Text([video.typeName, video.year].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption).foregroundColor(.gray).lineLimit(1)
        }
        .frame(width: 110, alignment: .leading)
    }
}

// MARK: - 分类点进去的视频列表

struct DbCategoryView: View {
    var category: DbCategory
    @State private var videos: [DbVideo] = []
    @State private var page = 1
    @State private var hasMore = true
    @State private var loading = false

    var body: some View {
        Group {
            if loading && videos.isEmpty {
                ProgressView()
            } else if videos.isEmpty {
                Text("这个分类下没有视频").foregroundColor(.secondary)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 12)], spacing: 16) {
                        ForEach(videos) { v in
                            NavigationLink(destination: DbDetailLoader(vod: v)) {
                                DbPosterCard(video: v)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding()
                    if hasMore {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .onAppear { Task { await load(reset: false) } }
                    }
                }
            }
        }
        .navigationTitle(category.name)
        .task { await load(reset: true) }
    }

    private func load(reset: Bool) async {
        if loading { return }
        loading = true
        defer { loading = false }
        if reset {
            page = 1
            videos = []
            hasMore = true
        }
        let items = await DbLibrary.shared.videos(for: category, page: page)
        videos.append(contentsOf: items)
        hasMore = items.count >= 30
        page += 1
    }
}

// MARK: - 详情加载器（补演员 + 标签再进现有详情页，TrendDetailLoader 同款）

struct DbDetailLoader: View {
    var vod: DbVideo
    @State private var group: VodGroup?
    @State private var error: String?

    var body: some View {
        Group {
            if let group = group {
                DetailView(group: group)
            } else if let error = error {
                Text(error).foregroundColor(.red).padding()
            } else {
                ProgressView()
            }
        }
        .task { await load() }
    }

    private func load() async {
        let actresses = await DbLibrary.shared.actresses(forVodId: vod.vodId)
        let tags = await DbLibrary.shared.tags(forVodId: vod.vodId)
        let actor = actresses.map { $0.name }.joined(separator: " ")
        var content = vod.content
        if !tags.isEmpty {
            content += "\n标签：" + tags.joined(separator: " ")
        }
        group = vod.toGroup(actor: actor, content: content.isEmpty ? nil : content)
    }
}

// MARK: - 文件选择器（1.5.17）
//
// 1.5.16 用的系统 .fileImporter 在真机上点了文件没反应（选框不关、回调不走，
// 文件已下载到本机也一样）。改成 UIDocumentPickerViewController 直包：
// 代理方法里接选择结果，选完自己关 sheet。类型照旧只认 .db/.sqlite/.sqlite3。
struct DbDocumentPicker: UIViewControllerRepresentable {
    var onPick: (URL) -> Void
    var onCancel: () -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let types: [UTType] = [UTType(filenameExtension: "db") ?? .data,
                               UTType(filenameExtension: "sqlite") ?? .data,
                               UTType(filenameExtension: "sqlite3") ?? .data]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: DbDocumentPicker
        init(_ parent: DbDocumentPicker) { self.parent = parent }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { parent.onPick(url) }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.onCancel()
        }
    }
}
