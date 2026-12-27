import AVFoundation
import SwiftUI
import UIKit

/// 离线下载（1.2.19）：选集页下载单集到沙盒 Documents/Downloads。
/// m3u8 走 AVAssetDownloadTask（存 .movpkg，系统管分片）；直链 mp4 等走 URLSession 下载文件。
/// 两条都是后台 session；App 被系统杀掉后任务由系统续跑，但完成回调要等下次打开 App
/// （无 AppDelegate 后台完成处理，属已知限制）。失败可重试，下载中可取消。
struct DownloadItem: Identifiable, Codable, Hashable {
    var id: String // 集 id
    var dramaId: String
    var dramaName: String
    var pic: String
    var epTitle: String
    var epIdx: Int
    var fileName: String
    var isHLS: Bool
    var createdAt: Date
}

/// 下载中/失败的一条：带齐重试所需的解析信息（源 + 线路 + playId）。
struct PendingDownload: Identifiable {
    var id: String
    var drama: Drama
    var lineLabel: String
    var episode: DramaEpisode
    var progress: Double = 0
    var failed: String?
}

@MainActor
final class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager()
    @Published private(set) var items: [DownloadItem] = []
    @Published private(set) var pending: [PendingDownload] = []

    private var assetSession: AVAssetDownloadURLSession!
    private var fileSession: URLSession!
    /// taskIdentifier -> 集 id（两条 session 分开记，避免 id 撞车）。
    private var assetTasks: [Int: String] = [:]
    private var fileTasks: [Int: String] = [:]
    private var tasksByEp: [String: URLSessionTask] = [:]
    /// 解析出的真实地址形态，决定完成时存什么扩展名。
    private var resolvedIsHLS: [String: Bool] = [:]
    private var resolvedExt: [String: String] = [:]

    private override init() {
        super.init()
        if let d = UserDefaults.standard.data(forKey: "dramaDownloads"),
           let arr = try? JSONDecoder().decode([DownloadItem].self, from: d) {
            // 文件已被清掉的记录直接丢弃，不留假条目。
            items = arr.filter { FileManager.default.fileExists(atPath: Self.fileURL(fileName: $0.fileName).path) }
        }
        let aq = OperationQueue.main
        assetSession = AVAssetDownloadURLSession(
            configuration: URLSessionConfiguration.background(withIdentifier: "com.chacha.drama.hlsdownload"),
            assetDownloadDelegate: self, delegateQueue: aq)
        fileSession = URLSession(
            configuration: URLSessionConfiguration.background(withIdentifier: "com.chacha.drama.filedownload"),
            delegate: self, delegateQueue: aq)
    }

    nonisolated static func downloadsDir() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    nonisolated static func fileURL(fileName: String) -> URL {
        downloadsDir().appendingPathComponent(fileName)
    }
    func fileURL(for item: DownloadItem) -> URL { Self.fileURL(fileName: item.fileName) }

    func isDownloaded(epId: String) -> Bool { items.contains { $0.id == epId } }
    func pendingState(epId: String) -> PendingDownload? { pending.first { $0.id == epId } }

    /// 集 id 太长且含特殊字符，文件名用稳定哈希（FNV-1a）。
    private func fileBase(epId: String) -> String {
        var hash: UInt64 = 1469598103934665603
        for b in epId.utf8 { hash = (hash ^ UInt64(b)) &* 1099511628211 }
        return String(format: "%016llx", hash)
    }

    func start(drama: Drama, lineLabel: String, episode: DramaEpisode) {
        if isDownloaded(epId: episode.id) { return }
        if let i = pending.firstIndex(where: { $0.id == episode.id }) {
            if pending[i].failed == nil { return } // 已在下载
            pending[i].failed = nil
            pending[i].progress = 0
        } else {
            pending.insert(PendingDownload(id: episode.id, drama: drama,
                                           lineLabel: lineLabel, episode: episode), at: 0)
        }
        Task { await resolveAndDownload(epId: episode.id) }
    }

    private func resolveAndDownload(epId: String) async {
        guard let p = pending.first(where: { $0.id == epId }) else { return }
        do {
            let (parse, url, headers) = try await PyAPI.play(source: p.drama.source,
                                                              flag: p.lineLabel, playId: p.episode.url)
            guard parse == 0, !url.isEmpty, let u = URL(string: url) else {
                fail(epId: epId, message: parse != 0 ? "这条线路需解析服务，下不了" : "线路未返回地址")
                return
            }
            let isHLS = u.path.lowercased().contains(".m3u8")
            resolvedIsHLS[epId] = isHLS
            if isHLS {
                let asset = AVURLAsset(url: u, options: headers.isEmpty ? nil
                                       : ["AVURLAssetHTTPHeaderFieldsKey": headers])
                guard let task = assetSession.makeAssetDownloadTask(
                    asset: asset, assetTitle: "\(p.drama.name) 第\(p.episode.index + 1)集",
                    assetArtworkData: nil, options: nil) else {
                    fail(epId: epId, message: "下载任务创建失败")
                    return
                }
                assetTasks[task.taskIdentifier] = epId
                tasksByEp[epId] = task
                task.resume()
            } else {
                var req = URLRequest(url: u)
                for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                let ext = u.pathExtension.isEmpty ? "mp4" : u.pathExtension.lowercased()
                resolvedExt[epId] = ext
                let task = fileSession.downloadTask(with: req)
                fileTasks[task.taskIdentifier] = epId
                tasksByEp[epId] = task
                task.resume()
            }
        } catch {
            fail(epId: epId, message: "解析失败：\(error)")
        }
    }

    func cancel(epId: String) {
        tasksByEp[epId]?.cancel()
        tasksByEp.removeValue(forKey: epId)
        pending.removeAll { $0.id == epId }
    }

    func delete(item: DownloadItem) {
        try? FileManager.default.removeItem(at: fileURL(for: item))
        items.removeAll { $0.id == item.id }
        saveItems()
    }

    /// 总占用：.movpkg 是目录，递归求和。
    func totalBytes() -> Int64 {
        items.reduce(0) { $0 + Self.size(of: fileURL(for: $1)) }
    }
    func bytes(of item: DownloadItem) -> Int64 { Self.size(of: fileURL(for: item)) }
    private static func size(of url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        }
        var total: Int64 = 0
        if let en = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let f as URL in en {
                total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        return total
    }
    nonisolated static func formatBytes(_ b: Int64) -> String {
        let mb = Double(b) / 1_000_000
        if mb >= 1000 { return String(format: "%.2f GB", mb / 1000) }
        return String(format: "%.1f MB", mb)
    }

    private func fail(epId: String, message: String) {
        if let i = pending.firstIndex(where: { $0.id == epId }) {
            pending[i].failed = message
        }
        tasksByEp.removeValue(forKey: epId)
    }

    private func complete(epId: String, downloadedTo location: URL) {
        guard let p = pending.first(where: { $0.id == epId }) else { return }
        let isHLS = resolvedIsHLS[epId] ?? false
        let ext = isHLS ? "movpkg" : (resolvedExt[epId] ?? "mp4")
        let fileName = fileBase(epId: epId) + "." + ext
        let dest = Self.fileURL(fileName: fileName)
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: location, to: dest)
        } catch {
            fail(epId: epId, message: "存文件失败：\(error.localizedDescription)")
            return
        }
        items.removeAll { $0.id == epId }
        items.insert(DownloadItem(id: epId, dramaId: p.drama.id, dramaName: p.drama.name,
                                  pic: p.drama.pic, epTitle: p.episode.title,
                                  epIdx: p.episode.index, fileName: fileName,
                                  isHLS: isHLS, createdAt: Date()), at: 0)
        pending.removeAll { $0.id == epId }
        tasksByEp.removeValue(forKey: epId)
        saveItems()
    }

    private func saveItems() {
        if let d = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(d, forKey: "dramaDownloads")
        }
    }

    private func setProgress(epId: String, fraction: Double) {
        if let i = pending.firstIndex(where: { $0.id == epId }) {
            pending[i].progress = min(max(fraction, 0), 1)
        }
    }
}

extension DownloadManager: AVAssetDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask,
                                didLoad timeRange: CMTimeRange, totalTimeRangesLoaded loadedTimeRanges: [NSValue],
                                timeRangeExpectedToLoad: CMTimeRange) {
        let expected = timeRangeExpectedToLoad.duration.seconds
        let loaded = loadedTimeRanges.reduce(0.0) { $0 + $1.timeRangeValue.duration.seconds }
        Task { @MainActor in
            if let epId = self.assetTasks[assetDownloadTask.taskIdentifier], expected > 0 {
                self.setProgress(epId: epId, fraction: loaded / expected)
            }
        }
    }
    nonisolated func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask,
                                didFinishDownloadingTo location: URL) {
        // location 是临时位置，回调返回后即失效，必须当场搬走（这里在回调线程同步搬到中转名）。
        let tmp = Self.downloadsDir().appendingPathComponent("tmp-\(assetDownloadTask.taskIdentifier).movpkg")
        try? FileManager.default.removeItem(at: tmp)
        try? FileManager.default.moveItem(at: location, to: tmp)
        Task { @MainActor in
            if let epId = self.assetTasks[assetDownloadTask.taskIdentifier] {
                self.complete(epId: epId, downloadedTo: tmp)
            }
        }
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        Task { @MainActor in
            if let epId = self.fileTasks[downloadTask.taskIdentifier], totalBytesExpectedToWrite > 0 {
                self.setProgress(epId: epId,
                                 fraction: Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
            }
        }
    }
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        let tmp = Self.downloadsDir().appendingPathComponent("tmp-\(downloadTask.taskIdentifier).part")
        try? FileManager.default.removeItem(at: tmp)
        try? FileManager.default.moveItem(at: location, to: tmp)
        Task { @MainActor in
            if let epId = self.fileTasks[downloadTask.taskIdentifier] {
                self.complete(epId: epId, downloadedTo: tmp)
            }
        }
    }
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                                didCompleteWithError error: Error?) {
        guard let error = error else { return }
        if (error as NSError).code == NSURLErrorCancelled { return }
        Task { @MainActor in
            let epId = self.assetTasks[task.taskIdentifier] ?? self.fileTasks[task.taskIdentifier]
            if let epId = epId, self.pending.contains(where: { $0.id == epId }) {
                self.fail(epId: epId, message: "下载失败：\(error.localizedDescription)")
            }
        }
    }
}

// MARK: - 离线下载列表（我的页入口）+ 本地播放

struct DownloadsView: View {
    @ObservedObject var manager = DownloadManager.shared
    @Environment(\.dismiss) var dismiss
    @State private var playing: DownloadItem?

    var body: some View {
        NavigationStack {
            Group {
                if manager.items.isEmpty && manager.pending.isEmpty {
                    EmptyStateView(icon: "arrow.down.circle",
                                   title: "还没有离线下载",
                                   subtitle: "在选集页长按集数，或点「下载当前集」，下好后没网也能看")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        if !manager.pending.isEmpty {
                            Section("下载中") {
                                ForEach(manager.pending) { p in
                                    HStack(spacing: 12) {
                                        cover(p.drama.pic)
                                        VStack(alignment: .leading, spacing: 5) {
                                            Text(p.drama.name).font(.subheadline).bold()
                                                .foregroundColor(.white).lineLimit(1)
                                            Text("第\(p.episode.index + 1)集 \(p.episode.title)")
                                                .font(.caption).foregroundColor(.gray).lineLimit(1)
                                            if let failed = p.failed {
                                                Text(failed).font(.caption).foregroundColor(.red).lineLimit(2)
                                            } else {
                                                ProgressView(value: p.progress)
                                                    .tint(Color.chachaTeal)
                                                Text("已下载 \(Int(p.progress * 100))%")
                                                    .font(.caption2).foregroundColor(.gray)
                                            }
                                        }
                                        Spacer()
                                        if p.failed != nil {
                                            Button("重试") {
                                                manager.start(drama: p.drama, lineLabel: p.lineLabel,
                                                              episode: p.episode)
                                            }
                                            .buttonStyle(.bordered).tint(Color.chachaTeal)
                                        } else {
                                            Button("取消") { manager.cancel(epId: p.id) }
                                                .buttonStyle(.bordered).tint(.gray)
                                        }
                                    }
                                    .listRowBackground(Color.white.opacity(0.05))
                                }
                            }
                        }
                        if !manager.items.isEmpty {
                            Section("已下载 · 共 \(DownloadManager.formatBytes(manager.totalBytes()))") {
                                ForEach(manager.items) { item in
                                    Button { playing = item } label: {
                                        HStack(spacing: 12) {
                                            cover(item.pic)
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(item.dramaName).font(.subheadline).bold()
                                                    .foregroundColor(.white).lineLimit(1)
                                                Text("第\(item.epIdx + 1)集 \(item.epTitle)")
                                                    .font(.caption).foregroundColor(.gray).lineLimit(1)
                                                Text(DownloadManager.formatBytes(manager.bytes(of: item)))
                                                    .font(.caption2).foregroundColor(Color.chachaTeal)
                                            }
                                            Spacer()
                                            Image(systemName: "play.circle")
                                                .font(.title2).foregroundColor(Color.chachaTeal)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .listRowBackground(Color.white.opacity(0.05))
                                    .swipeActions {
                                        Button(role: .destructive) { manager.delete(item: item) } label: {
                                            Label("删除", systemImage: "trash")
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(LinearGradient(colors: [Color(red: 0.02, green: 0.13, blue: 0.13),
                                            Color(red: 0.03, green: 0.04, blue: 0.05)],
                                       startPoint: .top, endPoint: .bottom).ignoresSafeArea())
            .navigationTitle("离线下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .sheet(item: $playing) { item in
                LocalPlayerView(item: item)
            }
        }
    }

    private func cover(_ pic: String) -> some View {
        AsyncImage(url: URL(string: pic)) { phase in
            if let img = phase.image {
                img.resizable().aspectRatio(contentMode: .fill)
            } else {
                Color(white: 0.2)
            }
        }
        .frame(width: 48, height: 67)
        .clipped()
        .cornerRadius(6)
    }
}

/// 本地文件播放：复用现有 PlayerLayerView + AVPlayer，独立小播放器，不碰 Feed 播放状态。
struct LocalPlayerView: View {
    var item: DownloadItem
    @Environment(\.dismiss) var dismiss
    @State private var player: AVPlayer?
    @State private var isPlaying = false
    @State private var progress: Double = 0
    @State private var duration: Double = 0
    @State private var current: Double = 0
    @State private var timeObs: Any?
    @State private var seekFraction: Double?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerLayerView(player: player, gravity: .resizeAspect)
                .ignoresSafeArea()
            Color.clear.contentShape(Rectangle())
                .onTapGesture { toggle() }
            VStack {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.dramaName).font(.headline).bold()
                            .foregroundColor(.white).lineLimit(1)
                        Text("第\(item.epIdx + 1)集 \(item.epTitle) · 离线")
                            .font(.subheadline).foregroundColor(.white.opacity(0.8)).lineLimit(1)
                    }
                    Spacer()
                    Button(action: { dismiss() }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .bold)).foregroundColor(.white)
                            .padding(9).background(Color.black.opacity(0.5)).clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16).padding(.top, 12)
                Spacer()
                if !isPlaying {
                    Image(systemName: "play.fill")
                        .font(.system(size: 56)).foregroundColor(.white.opacity(0.9))
                        .allowsHitTesting(false)
                    Spacer()
                }
                VStack(spacing: 8) {
                    GeometryReader { barGeo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.3)).frame(height: 3)
                            Capsule().fill(Color.chachaTeal)
                                .frame(width: barGeo.size.width * (seekFraction ?? progress), height: 3)
                            Circle().fill(Color.chachaTeal).frame(width: 11, height: 11)
                                .offset(x: barGeo.size.width * (seekFraction ?? progress) - 5)
                        }
                        .frame(height: 28)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { v in
                                seekFraction = min(max(v.location.x / barGeo.size.width, 0), 1)
                            }
                            .onEnded { v in
                                let f = min(max(v.location.x / barGeo.size.width, 0), 1)
                                if duration > 0 {
                                    player?.seek(to: CMTime(seconds: f * duration,
                                                            preferredTimescale: 600))
                                }
                                seekFraction = nil
                            })
                    }
                    .frame(height: 28)
                    HStack {
                        Text("\(formatTime(current)) / \(formatTime(duration))")
                            .font(.caption).foregroundColor(.white)
                        Spacer()
                        Button(action: { toggle() }) {
                            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 24)).foregroundColor(.white)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
        }
        .onAppear { start() }
        .onDisappear {
            if let t = timeObs { player?.removeTimeObserver(t) }
            timeObs = nil
            player?.pause()
            player = nil
        }
    }

    private func start() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let p = AVPlayer(url: DownloadManager.shared.fileURL(for: item))
        player = p
        timeObs = p.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { time in
            let dur = p.currentItem?.duration.seconds ?? 0
            let cur = time.seconds
            if dur.isFinite && dur > 0 {
                duration = dur
                current = cur
                progress = min(max(cur / dur, 0), 1)
            }
            isPlaying = p.rate > 0
        }
        p.play()
        isPlaying = true
    }

    private func toggle() {
        guard let p = player else { return }
        if p.rate > 0 { p.pause(); isPlaying = false }
        else { p.play(); isPlaying = true }
    }

    private func formatTime(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        let i = Int(s)
        return "\(i / 60):\(String(format: "%02d", i % 60))"
    }
}
