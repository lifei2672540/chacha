import Foundation
import SQLite3
import SwiftUI

// MARK: - 数据库视频库（.db 直读版，1.5.17）
//
// 魔蚁频道配套库：SQLite 3.43.2、735.8 MB、UTF-8，9 张表、406.8 万行。
//   videos 323,798 行：vod_id, title, pic_url, m3u8_url, vod_remarks,
//     vod_pubdate, vod_area, vod_year, vod_content, vod_play_from,
//     vod_play_url, type_name, created_at
//   actresses 29,237 行：cate_id, name, avatar, created_at
//   tags 1,229 行：tag_name, created_at
//   index_categories 25,987 行：category_type, category_name, video_count,
//     cover_image, output_dir, updated_at
//     category_type 共 5 种：actor_ranking / actress / cate / tag / video_ranking
//   video_actress 476,559 行：vod_id, cate_id
//   video_category：vod_id, main_category
//   video_tag：vod_id, tag_name
//   video_ranking：vod_id, cate_id
//   actor_ranking 37 行：vod_id, cate_id
//
// 单表库（全球丽影库那种）：只有 videos 一张表，6 列——
//   vod_id, vod_name, vod_pic, vod_remarks, type_name, vod_play_url
//   （vod_play_url 是 MacCMS 集数格式“集名$地址”，见 1.5.28；无 title/pic_url/m3u8_url/created_at）。
//   识别：videos 表没有 title 列即按单表走；分类按 type_name 去重，最新按 rowid 倒序，
//   演员/标签无表直接返回空。
// 播放：m3u8_url 是 v.hersav.me 直链（用户浏览器实测可播，沙箱验过有效 HLS 清单）；
//   vod_play_from 全是 whos.tv，vod_play_url 与 m3u8_url 同一地址，无磁力线路。
//   封面 pic_url 同域名，/images/av/<hex>…。
// 做法：.db 文件由用户在文件 App 里挑，拷进 Documents/DbLibrary，只读打开，
//   不转格式、不解析 .sql 文本（.sql 的 GBK 编码问题也就不存在了）。
//   iOS 自带 SQLite3，不引新依赖；链接失败时见 project.yml 的 -lsqlite3。
// 1.5.23：① open() 先在新句柄上校验完再换进来，导入失败不再关掉当前已开的库
//   （之前失败会把旧库的句柄关了，界面还显示已开，分类点开就是空的）；
//   ② 拷完核对源文件和拷过来的文件大小，不一致就报“没拷全”并删掉残片，
//   不再把拷残的文件错报成“没有 videos 表”。
// 1.5.24：“没有 videos 表”的报错里写明源文件多大、拷过来多大、共几张表
//   （1.5.23 的大小核对只比了收件箱那份和拷过来的那份，两边一样残就报不出来）。
// 1.5.25：1.5.24 证实拷是拷全了（3.7 GB = 3.7 GB），但打开后是 0 张表，
//   所以再查两样：拷过来的文件头是不是 SQLite 魔数、数据库自己报了什么错。
// 1.5.26：1.5.25 拿到数据库自己的报错“unable to open database file”
//   （文件头是对的，SQLite 却打不开这个文件）。改成三种打开方式轮着试：
//   immutable=1（跳过文件锁和 WAL）、读写打开（让 SQLite 自己建 -shm、做恢复）、
//   只读打开；先删掉上次残留的 -wal/-shm/-journal 边车文件。
// 1.5.27：新库能导了，但分类一直出不来：单表库的分类查询原来是先 GROUP BY，
//   再给每个分类单独查一次 firstPic；8,309,612 行、type_name 上没有索引，
//   单独查一次就是全表扫一遍，60 个分类要扫 60 遍，分类一直转圈。改成一次
//   扫描出结果：按去后缀的分类名分组（type_name 是“分类名 /编号”，如“佬涩匹
//   /1553”），封面直接取组里最大的 vod_pic。点进分类也按去后缀的名字匹配。
// 1.5.28：分类能看了，但点开就报“播放地址为空”：vod_play_url 不是直链，
//   是 MacCMS 集数格式“集名$地址”，多集再用 # 隔开（如“第1集$https://…#第2集
//   $https://…”；单集也有“在线播放$https://…”）。之前是把整串原样当地址喂给
//   播放器，URL(string:) 建不出来就报空。改成先拆 # 再拆第一个 $，拆成选集
//   列表；没 $ 的直链照旧单集“正片”。封面同理：79 万行的 vod_pic 是相对路径
//   的站标“/logo/www.jiuju.live.avif”，不是真封面，AsyncImage 载不出来；
//   不是 http 开头的封面一律按空处理，不再白发请求。
// 1.5.29：地址拆对了，但 939,580 行（约 11%）的播放地址走 v-proxy.imgcaches.cc，
//   这个域名已注销，解析不到真服务器，直连和代理都通不了，播不了；详情页又只有
//   一条线路，没得换。改成同名找替补源：详情页按 vod_name 精确找别的记录（编号
//   不同），每条记录变成一条线路（源1/源2…），播放器“线路”里能切源；整条线路的
//   地址全是死域名就在前面标“失效”。只在当前片有死地址时才查替补（片名上有索引
//   idx_name，精确查是索引查找；活片不查，不浪费）；替补里能播的排在前面，失败
//   自动换线时先试能播的。

struct DbVideo: Identifiable, Hashable {
    var id: String { vodId }
    var vodId: String
    var title: String
    var pic: String
    var m3u8: String
    var remarks: String
    var pubdate: String
    var area: String
    var year: String
    var content: String
    var playFrom: String
    var playUrl: String
    var typeName: String
    var createdAt: String

    /// 播放地址格式：MacCMS 集数串“集名$地址”，多集用 # 隔开（“第1集$https://…#第2集
    /// $https://…”）；单集也可能是“在线播放$https://…”；直链则没有 $。
    /// 拆成选集列表；拆不出有效地址时退回原样（播放器自己报错，别静默变空）。
    static func parseEpisodes(from raw: String) -> [Episode] {
        var out: [Episode] = []
        for part in raw.split(separator: "#", omittingEmptySubsequences: true) {
            let s = String(part)
            if let dollar = s.firstIndex(of: "$") {
                let label = String(s[..<dollar]).trimmingCharacters(in: .whitespaces)
                let url = String(s[s.index(after: dollar)...]).trimmingCharacters(in: .whitespaces)
                if !url.isEmpty { out.append(Episode(title: label.isEmpty ? "正片" : label, url: url)) }
            } else if !s.isEmpty {
                out.append(Episode(title: "正片", url: s))
            }
        }
        return out
    }

    /// 封面：只有 http(s) 开头的才是真图；相对路径（如站标 /logo/…）AsyncImage
    /// 载不出来，按空处理。
    static func normalizedPic(_ s: String) -> String { s.hasPrefix("http") ? s : "" }

    /// 已知死域名：imgcaches.cc（2026-11-29 起解析不到真服务器；新库 939,580 行
    /// 的播放地址走这个域名，直连和代理都通不了）。只认域名，不测连通性（测了也慢）。
    static func isDeadURL(_ url: String) -> Bool {
        guard let host = URL(string: url)?.host?.lowercased() else { return false }
        return host == "imgcaches.cc" || host.hasSuffix(".imgcaches.cc")
    }

    /// 本条记录的选集地址（拆完的；拆不出就原样当单集“正片”，和 toGroup 的退路一致）。
    private var episodes: [Episode] {
        let raw = m3u8.isEmpty ? playUrl : m3u8
        let eps = Self.parseEpisodes(from: raw)
        return eps.isEmpty ? [Episode(title: "正片", url: raw)] : eps
    }

    /// 全部选集地址都落在死域名上（这条记录播不了）。
    var allPlayURLsDead: Bool { !episodes.isEmpty && episodes.allSatisfy { Self.isDeadURL($0.url) } }

    /// 任一选集地址是死域名（需要找同名替补源）。
    var needsAlternates: Bool { episodes.contains { Self.isDeadURL($0.url) } }

    /// 线路名：能播的叫“源N”，整条线路都播不了的在前面标“失效”（“失效 源N”，一眼能认）。
    private static func lineLabel(for eps: [Episode], index: Int) -> String {
        let dead = !eps.isEmpty && eps.allSatisfy { isDeadURL($0.url) }
        return (dead ? "失效 " : "") + "源\(index)"
    }

    /// 转现有 VodGroup：直接复用详情页 + 播放器（直连 .m3u8 不嗅探）。
    /// alternates 是同名别的记录（vod_id 不同），每条变成一条线路，播放器“线路”里
    /// 能切源；能播的替补排在前面，失败自动换线时先试能播的。
    func toGroup(actor: String = "", content: String? = nil, alternates: [DbVideo] = []) -> VodGroup {
        var lines: [PlayLine] = [PlayLine(lineIndex: 1, episodes: episodes, label: Self.lineLabel(for: episodes, index: 1))]
        let sortedAlts = alternates.sorted { a, b in
            let aDead = a.allPlayURLsDead, bDead = b.allPlayURLsDead
            if aDead == bDead { return false }
            return !aDead
        }
        for (i, alt) in sortedAlts.enumerated() {
            let eps = alt.episodes
            lines.append(PlayLine(lineIndex: i + 2, episodes: eps, label: Self.lineLabel(for: eps, index: i + 2)))
        }
        let src = VodSource(sourceLabel: playFrom.isEmpty ? "数据库" : playFrom,
                            remarks: remarks, actor: actor, director: "",
                            lines: lines)
        return VodGroup(name: title, pic: pic, typeName: typeName, year: year,
                        content: content ?? self.content, sources: [src])
    }
}

struct DbActress: Identifiable, Hashable {
    var id: String { cateId }
    var cateId: String
    var name: String
    var avatar: String
    var createdAt: String
}

struct DbCategory: Identifiable, Hashable {
    var id: String { type + "|" + name }
    var type: String
    var name: String
    var count: Int
    var cover: String

    /// 分类类型中文名（index_categories.category_type 的 5 种值）。
    var typeLabel: String {
        switch type {
        case "actress": return "演员"
        case "cate": return "分类"
        case "tag": return "标签"
        case "actor_ranking": return "演员榜"
        case "video_ranking": return "视频榜"
        default: return type
        }
    }
}

enum DbLibraryError: LocalizedError {
    case notDatabase
    case badHeader(size: Int64)
    case noVideosTable(source: Int64, dest: Int64, tables: Int, dbError: String)
    case copyFailed
    case copyIncomplete(source: Int64, dest: Int64)
    case openFailed

    var errorDescription: String? {
        switch self {
        case .notDatabase: return "选的不是 .db 文件：请在文件 App 里挑解压出来的 .db（不是 .sql.gz 也不是 .db.gz）。"
        case .badHeader(let size):
            return "拷过来的文件不是数据库文件（\(DbLibraryError.gb(size))），请用“选择 .db 文件”直接挑，不要用分享。"
        case .noVideosTable(let source, let dest, let tables, let dbError):
            let err = dbError.isEmpty ? "" : "；数据库报错：\(dbError)"
            return "这个库里没有 videos 表（源文件 \(DbLibraryError.gb(source))，拷过来 \(DbLibraryError.gb(dest))，共 \(tables) 张表\(err)），不是配套的数据库文件。"
        case .copyFailed: return "拷文件失败：空间不够，或文件被别的 App 占着。"
        case .copyIncomplete(let source, let dest):
            return "文件没拷全：源文件 \(DbLibraryError.gb(source))，拷过来只有 \(DbLibraryError.gb(dest))。请重新导入一次；大文件建议用“选择 .db 文件”直接挑，不要用分享。"
        case .openFailed: return "数据库打不开：文件可能损坏，重新下载一份再试。"
        }
    }

    /// 字节数写成 GB（1 位小数），报错里给用户看。
    static func gb(_ bytes: Int64) -> String {
        guard bytes >= 0 else { return "未知" }
        return String(format: "%.1f GB", Double(bytes) / 1_000_000_000.0)
    }
}

final class DbLibrary: ObservableObject {
    static let shared = DbLibrary()

    @Published private(set) var isOpen = false
    @Published private(set) var dbName = ""
    @Published private(set) var videoCount = 0

    private var db: OpaquePointer?
    /// 单表库标记（只在 queue 上读写）：videos 表没有 title 列即为单表。
    private var simpleSchema = false
    private let queue = DispatchQueue(label: "com.ght63.db", qos: .userInitiated)
    private let pathKey = "dbLibraryPath"
    private let nameKey = "dbLibraryName"
    private let pageSize = 30

    /// 文件 App 里“共享 → 茶茶点播”送来的 .db 地址（GHT63App.onOpenURL 存，DbHomeView 出现时取走导入）。
    var pendingOpenURL: URL?

    private var dbPath: String? { UserDefaults.standard.string(forKey: pathKey) }

    /// 打开结果：打不开和无表是两种错，导入时分开报（之前都报成“没有 videos 表”）。
    private enum DbOpenResult: Equatable { case ok, openFailed, noVideosTable(tableCount: Int, dbError: String) }

    // MARK: - 打开 / 导入 / 删除

    /// 启动时恢复上次导入的库（文件还在就直接打开）。调用方 await 它，
    /// 再查分类/最新 —— 恢复是异步开库，不等它就查不到东西。
    /// @Published 的改动走 MainActor：启动时是从 GHT63App.init 的 Task 里调的，不在主线程。
    func restoreIfNeeded() async -> Bool {
        guard let path = dbPath, FileManager.default.fileExists(atPath: path) else { return false }
        if await openAsync(path: path) == .ok {
            let name = UserDefaults.standard.string(forKey: nameKey) ?? (path as NSString).lastPathComponent
            let count = await totalVideos()
            await MainActor.run {
                self.dbName = name
                self.isOpen = true
                self.videoCount = count
            }
            return true
        }
        return false
    }

    /// 从文件 App 挑 .db 拷进 Documents/DbLibrary，校验后打开。
    func importFile(from url: URL) async throws {
        let ext = url.pathExtension.lowercased()
        guard ext == "db" || ext == "sqlite" || ext == "sqlite3" else { throw DbLibraryError.notDatabase }
        let fileName = url.lastPathComponent
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DbLibrary", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var dest = dir.appendingPathComponent(fileName)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: url, to: dest)
        } catch {
            try? FileManager.default.removeItem(at: dest)
            throw DbLibraryError.copyFailed
        }
        // 拷完核对大小：3.7 GB 这种大文件，分享过来可能只拷了一部分；
        // 大小对不上就删掉残片报“没拷全”，别把它错报成“没有 videos 表”。
        let sourceSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
        let destSize = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? NSNumber)?.int64Value ?? -1
        if sourceSize >= 0 && destSize >= 0 && sourceSize != destSize {
            try? FileManager.default.removeItem(at: dest)
            throw DbLibraryError.copyIncomplete(source: Int64(sourceSize), dest: destSize)
        }
        // 文件头校验：SQLite 文件前 16 字节必须是 "SQLite format 3" 魔数；
        // 拷过来的文件要是连文件头都不对，说明分享只传了个空壳，直接报“不是数据库文件”。
        let headerOK: Bool = {
            guard let fh = try? FileHandle(forReadingFrom: dest) else { return false }
            defer { try? fh.close() }
            guard let data = try? fh.read(upToCount: 16), data.count == 16 else { return false }
            return data == Data("SQLite format 3\0".utf8)
        }()
        guard headerOK else {
            try? FileManager.default.removeItem(at: dest)
            throw DbLibraryError.badHeader(size: destSize)
        }
        // 删掉上次残留的 -wal/-shm/-journal 边车文件：旧的边车文件会干扰新拷进来的库
        // （拷的时候只拷 .db，边车文件本来就不会跟着过来，留下的只能是旧的）。
        for suffix in ["-wal", "-shm", "-journal"] {
            try? FileManager.default.removeItem(atPath: dest.path + suffix)
        }
        // 735 MB 的库不进 iCloud 备份，否则备份会被它撑满。
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dest.setResourceValues(values)
        switch await openAsync(path: dest.path) {
        case .ok: break
        case .openFailed:
            try? FileManager.default.removeItem(at: dest)
            throw DbLibraryError.openFailed
        case .noVideosTable(let tableCount, let dbError):
            try? FileManager.default.removeItem(at: dest)
            throw DbLibraryError.noVideosTable(source: Int64(sourceSize), dest: destSize, tables: tableCount, dbError: dbError)
        }
        UserDefaults.standard.set(dest.path, forKey: pathKey)
        UserDefaults.standard.set(fileName, forKey: nameKey)
        let count = await totalVideos()
        await MainActor.run {
            self.dbName = fileName
            self.isOpen = true
            self.videoCount = count
        }
    }

    /// 关库并删文件（删前不留残留，下次重新导入）。
    func removeLibrary() {
        queue.sync { closeLocked() }
        if let path = dbPath {
            try? FileManager.default.removeItem(atPath: path)
        }
        UserDefaults.standard.removeObject(forKey: pathKey)
        UserDefaults.standard.removeObject(forKey: nameKey)
        dbName = ""
        videoCount = 0
        isOpen = false
    }

    private func openAsync(path: String) async -> DbOpenResult {
        await withCheckedContinuation { cont in
            queue.async { cont.resume(returning: self.open(path: path)) }
        }
    }

    /// 打开 + 校验 videos 表在不在，并识别是不是单表库。必须在 queue 上调。
    /// 先在新句柄上校验完再换进来：校验失败时当前已开的库原样不动
    /// （之前是先关旧库再校验，导入失败会把旧库的句柄关了，界面还显示已开，
    /// 分类点开就是空的；删了重导才能恢复）。
    /// 三种打开方式轮着试：immutable=1（拷进来的文件不会再变，跳过文件锁和 WAL，
    /// 专治“unable to open database file”）、读写打开（让 SQLite 自己建 -shm、
    /// 做必要的恢复）、只读打开（原来的方式，失败时带回表数和数据库报错）。
    private func open(path: String) -> DbOpenResult {
        let immutableURI = "file://" + (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path) + "?immutable=1"
        if let h = openHandleWithVideos(name: immutableURI, flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_URI) {
            return installOpenHandle(h)
        }
        if let h = openHandleWithVideos(name: path, flags: SQLITE_OPEN_READWRITE) {
            return installOpenHandle(h)
        }
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil)
        guard rc == SQLITE_OK, let h = handle else {
            if let h = handle { sqlite3_close(h) }
            return .openFailed
        }
        let hasVideos = scalarInt(h, sql: "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='videos'") > 0
        guard hasVideos else {
            let tableCount = scalarInt(h, sql: "SELECT COUNT(*) FROM sqlite_master WHERE type='table'")
            let err = sqliteError(h)
            sqlite3_close(h)
            return .noVideosTable(tableCount: tableCount, dbError: err)
        }
        return installOpenHandle(h)
    }

    /// 打开并确认有 videos 表：成功返回句柄（调用方负责装上），失败关句柄返回 nil。
    private func openHandleWithVideos(name: String, flags: Int32) -> OpaquePointer? {
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(name, &handle, flags, nil)
        guard rc == SQLITE_OK, let h = handle else {
            if let h = handle { sqlite3_close(h) }
            return nil
        }
        let hasVideos = scalarInt(h, sql: "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='videos'") > 0
        guard hasVideos else {
            sqlite3_close(h)
            return nil
        }
        return h
    }

    /// 句柄已确认有 videos 表：识别是不是单表库，关旧库，装上新句柄。
    private func installOpenHandle(_ h: OpaquePointer) -> DbOpenResult {
        let isSimple = scalarInt(h, sql: "SELECT COUNT(*) FROM pragma_table_info('videos') WHERE name='title'") == 0
        closeLocked()
        db = h
        simpleSchema = isSimple
        return .ok
    }

    private func closeLocked() {
        if let h = db {
            sqlite3_close(h)
            db = nil
        }
        simpleSchema = false
    }

    /// 单表库 6 列映射成 queryVideos 要的 13 列固定顺序（alias 为 nil 时不写表别名）：
    /// 标题=vod_name，封面=vod_pic，播放地址=m3u8=vod_play_url（直链），其余空。
    private func simpleCols(alias: String? = nil) -> String {
        let p = alias.map { $0 + "." } ?? ""
        return "SELECT \(p)vod_id, \(p)vod_name, \(p)vod_pic, \(p)vod_play_url, \(p)vod_remarks, '', '', '', '', '', \(p)vod_play_url, \(p)type_name, ''"
    }

    // MARK: - 查询（全部走 queue，不堵主线程）

    func totalVideos() async -> Int {
        await run { self.scalarInt(sql: "SELECT COUNT(*) FROM videos") }
    }

    func latestVideos(page: Int) async -> [DbVideo] {
        let offset = max(0, page - 1) * pageSize
        return await run {
            if self.simpleSchema {
                return self.queryVideos(sql: self.simpleCols() + " FROM videos ORDER BY rowid DESC LIMIT \(self.pageSize) OFFSET \(offset)", args: [])
            }
            return self.queryVideos(sql: """
                SELECT vod_id, title, pic_url, m3u8_url, vod_remarks, vod_pubdate,
                       vod_area, vod_year, vod_content, vod_play_from, vod_play_url,
                       type_name, created_at FROM videos
                ORDER BY created_at DESC LIMIT \(self.pageSize) OFFSET \(offset)
                """, args: [])
        }
    }

    /// 标题或编号搜（编号如 mvsd-546 也能直接搜到）。
    func searchVideos(keyword: String, page: Int) async -> [DbVideo] {
        let kw = escapeLike(keyword)
        let offset = max(0, page - 1) * pageSize
        return await run {
            if self.simpleSchema {
                return self.queryVideos(sql: self.simpleCols() + " FROM videos WHERE vod_name LIKE ? ESCAPE '\\' OR vod_id LIKE ? ESCAPE '\\' ORDER BY rowid DESC LIMIT \(self.pageSize) OFFSET \(offset)", args: ["%\(kw)%", "%\(kw)%"])
            }
            return self.queryVideos(sql: """
                SELECT vod_id, title, pic_url, m3u8_url, vod_remarks, vod_pubdate,
                       vod_area, vod_year, vod_content, vod_play_from, vod_play_url,
                       type_name, created_at FROM videos
                WHERE title LIKE ? ESCAPE '\\' OR vod_id LIKE ? ESCAPE '\\'
                ORDER BY created_at DESC LIMIT \(self.pageSize) OFFSET \(offset)
                """, args: ["%\(kw)%", "%\(kw)%"])
        }
    }

    /// 分类类型（固定 5 种，按“演员 / 分类 / 标签 / 演员榜 / 视频榜”排，只返回库里有的）。
    func categoryTypes() async -> [String] {
        if await run({ self.simpleSchema }) { return ["cate"] }
        let order = ["actress", "cate", "tag", "actor_ranking", "video_ranking"]
        let found: [String] = await run {
            self.queryStrings(sql: "SELECT DISTINCT category_type FROM index_categories", args: [])
        }
        return order.filter { found.contains($0) }
    }

    /// 某类下的分类（按片数倒序，分页）。单表库：分类就是 type_name 去重。
    func categories(type: String, page: Int) async -> [DbCategory] {
        if await run({ self.simpleSchema }) {
            guard type == "cate" else { return [] }
            let offset = max(0, page - 1) * 60
            return await run {
                var out: [DbCategory] = []
                // 一次扫描出结果：按去后缀的分类名分组，封面取组里最大的 vod_pic。
                // 不再每个分类单独查 firstPic（type_name 上没有索引，单独查一次
                // 就是全表扫一遍，60 个分类要扫 60 遍，分类一直出不来）。
                let sql = """
                    SELECT CASE WHEN instr(type_name, ' /') > 0 THEN substr(type_name, 1, instr(type_name, ' /') - 1) ELSE type_name END,
                           COUNT(*), MAX(vod_pic)
                    FROM videos WHERE type_name != '' GROUP BY 1 ORDER BY COUNT(*) DESC LIMIT 60 OFFSET \(offset)
                    """
                self.forEachRow(sql: sql, args: []) { stmt in
                    out.append(DbCategory(type: "cate", name: self.text(stmt, 0), count: Int(sqlite3_column_int(stmt, 1)), cover: DbVideo.normalizedPic(self.text(stmt, 2))))
                }
                return out
            }
        }
        let offset = max(0, page - 1) * 60
        return await run {
            var out: [DbCategory] = []
            let sql = """
                SELECT category_type, category_name, video_count, cover_image
                FROM index_categories WHERE category_type = ?
                AND (video_count > 0 OR category_type IN ('actor_ranking', 'video_ranking'))
                ORDER BY video_count DESC LIMIT 60 OFFSET \(offset)
                """
            self.forEachRow(sql: sql, args: [type]) { stmt in
                out.append(DbCategory(type: self.text(stmt, 0), name: self.text(stmt, 1),
                                      count: Int(sqlite3_column_int(stmt, 2)), cover: self.text(stmt, 3)))
            }
            // 分类封面兜底：cover_image 为空，或指到已死的图床（imgcaches.cc 域名已注销，
            // 全站分类封面都是这个域名），改用该分类下最新一部影片的封面。
            for i in out.indices {
                let c = out[i]
                if c.cover.isEmpty || c.cover.contains("imgcaches.cc") {
                    if let pic = self.firstPic(for: c) {
                        out[i] = DbCategory(type: c.type, name: c.name, count: c.count, cover: pic)
                    }
                }
            }
            return out
        }
    }

    /// 分类卡片封面兜底：取该分类下最新一部影片的 pic_url。查法与 videos(for:) 的主查一致，
    /// 查不到再退到备用条件；返回空表示该分类下确实没有影片。
    private func firstPic(for category: DbCategory) -> String? {
        if simpleSchema {
            guard category.type == "cate" else { return nil }
            var pic: String?
            forEachRow(sql: "SELECT vod_pic FROM videos WHERE type_name = ? ORDER BY rowid DESC LIMIT 1", args: [category.name]) { stmt in
                let s = self.text(stmt, 0)
                if !s.isEmpty { pic = s }
            }
            return pic
        }
        let cols = "SELECT v.pic_url FROM videos v"
        let tail = " ORDER BY v.created_at DESC LIMIT 1"
        var candidates: [(String, [String])] = []
        switch category.type {
        case "cate":
            candidates = [
                (cols + " JOIN video_category vc ON vc.vod_id = v.vod_id WHERE vc.main_category = ?" + tail, [category.name]),
                (cols + " WHERE v.type_name = ?" + tail, [category.name]),
            ]
        case "tag":
            candidates = [
                (cols + " JOIN video_tag vt ON vt.vod_id = v.vod_id WHERE vt.tag_name = ?" + tail, [category.name]),
            ]
        case "actress":
            candidates = [
                (cols + " JOIN video_actress va ON va.vod_id = v.vod_id JOIN actresses a ON a.cate_id = va.cate_id WHERE a.name = ?" + tail, [category.name]),
                (cols + " JOIN video_actress va ON va.vod_id = v.vod_id WHERE va.cate_id = ?" + tail, [category.name]),
            ]
        case "actor_ranking":
            candidates = [
                (cols + " JOIN video_actress va ON va.vod_id = v.vod_id JOIN actresses a ON a.cate_id = va.cate_id JOIN actor_ranking r ON r.vod_id = '/actresses/' || a.name" + tail, []),
                (cols + " JOIN video_actress va ON va.vod_id = v.vod_id JOIN actresses a ON a.cate_id = va.cate_id JOIN actor_ranking r ON r.vod_id = '/actresses/' || a.cate_id" + tail, []),
            ]
        case "video_ranking":
            candidates = [
                (cols + " JOIN video_ranking r ON r.vod_id = v.vod_id WHERE r.cate_id = ?" + tail, [category.name]),
                (cols + " JOIN video_ranking r ON r.vod_id = v.vod_id" + tail, []),
            ]
        default:
            return nil
        }
        for (sql, args) in candidates {
            var pic: String?
            forEachRow(sql: sql, args: args) { stmt in
                let s = self.text(stmt, 0)
                if !s.isEmpty { pic = s }
            }
            if let pic = pic { return pic }
        }
        return nil
    }

    /// 分类点进去的视频。主查关联表，查不到再退到备用条件（库的关联值各处写法不一，空结果不直接判死刑）。
    func videos(for category: DbCategory, page: Int) async -> [DbVideo] {
        if await run({ self.simpleSchema }) {
            guard category.type == "cate" else { return [] }
            let offset = max(0, page - 1) * pageSize
            return await run {
                // 按去后缀的分类名匹配（和 categories() 里的分组是同一套算法）。
                self.queryVideos(sql: self.simpleCols(alias: "v") + " FROM videos v WHERE (CASE WHEN instr(v.type_name, ' /') > 0 THEN substr(v.type_name, 1, instr(v.type_name, ' /') - 1) ELSE v.type_name END) = ? ORDER BY v.rowid DESC LIMIT \(self.pageSize) OFFSET \(offset)", args: [category.name])
            }
        }
        let offset = max(0, page - 1) * pageSize
        let cols = """
            SELECT v.vod_id, v.title, v.pic_url, v.m3u8_url, v.vod_remarks, v.vod_pubdate,
                   v.vod_area, v.vod_year, v.vod_content, v.vod_play_from, v.vod_play_url,
                   v.type_name, v.created_at FROM videos v
            """
        let tail = " ORDER BY v.created_at DESC LIMIT \(pageSize) OFFSET \(offset)"
        switch category.type {
        case "cate":
            let primary = cols + " JOIN video_category vc ON vc.vod_id = v.vod_id WHERE vc.main_category = ?" + tail
            let rows: [DbVideo] = await run { self.queryVideos(sql: primary, args: [category.name]) }
            if !rows.isEmpty { return rows }
            let fallback = cols + " WHERE v.type_name = ?" + tail
            return await run { self.queryVideos(sql: fallback, args: [category.name]) }
        case "tag":
            let sql = cols + " JOIN video_tag vt ON vt.vod_id = v.vod_id WHERE vt.tag_name = ?" + tail
            return await run { self.queryVideos(sql: sql, args: [category.name]) }
        case "actress":
            let primary = cols + """
                 JOIN video_actress va ON va.vod_id = v.vod_id
                 JOIN actresses a ON a.cate_id = va.cate_id WHERE a.name = ?
                """ + tail
            let rows: [DbVideo] = await run { self.queryVideos(sql: primary, args: [category.name]) }
            if !rows.isEmpty { return rows }
            let fallback = cols + " JOIN video_actress va ON va.vod_id = v.vod_id WHERE va.cate_id = ?" + tail
            return await run { self.queryVideos(sql: fallback, args: [category.name]) }
        case "actor_ranking":
            let sel = """
                SELECT DISTINCT v.vod_id, v.title, v.pic_url, v.m3u8_url, v.vod_remarks, v.vod_pubdate,
                       v.vod_area, v.vod_year, v.vod_content, v.vod_play_from, v.vod_play_url,
                       v.type_name, v.created_at FROM videos v
                """
            let primary = sel + """
                 JOIN video_actress va ON va.vod_id = v.vod_id
                 JOIN actresses a ON a.cate_id = va.cate_id
                 JOIN actor_ranking r ON r.vod_id = '/actresses/' || a.name
                """ + tail
            let rows: [DbVideo] = await run { self.queryVideos(sql: primary, args: []) }
            if !rows.isEmpty { return rows }
            let fallback = sel + """
                 JOIN video_actress va ON va.vod_id = v.vod_id
                 JOIN actresses a ON a.cate_id = va.cate_id
                 JOIN actor_ranking r ON r.vod_id = '/actresses/' || a.cate_id
                """ + tail
            return await run { self.queryVideos(sql: fallback, args: []) }
        case "video_ranking":
            let primary = cols + " JOIN video_ranking r ON r.vod_id = v.vod_id WHERE r.cate_id = ?" + tail
            let rows: [DbVideo] = await run { self.queryVideos(sql: primary, args: [category.name]) }
            if !rows.isEmpty { return rows }
            let fallback = cols + " JOIN video_ranking r ON r.vod_id = v.vod_id" + tail
            return await run { self.queryVideos(sql: fallback, args: []) }
        default:
            return []
        }
    }

    /// 某视频的演员（详情页用）。
    func actresses(forVodId vodId: String) async -> [DbActress] {
        if await run({ self.simpleSchema }) { return [] }
        return await run {
            var out: [DbActress] = []
            let sql = """
                SELECT a.cate_id, a.name, a.avatar, a.created_at FROM actresses a
                JOIN video_actress va ON va.cate_id = a.cate_id WHERE va.vod_id = ?
                """
            self.forEachRow(sql: sql, args: [vodId]) { stmt in
                out.append(DbActress(cateId: self.text(stmt, 0), name: self.text(stmt, 1),
                                     avatar: self.text(stmt, 2), createdAt: self.text(stmt, 3)))
            }
            return out
        }
    }

    /// 某视频的标签（详情页用）。
    func tags(forVodId vodId: String) async -> [String] {
        if await run({ self.simpleSchema }) { return [] }
        return await run {
            self.queryStrings(sql: "SELECT tag_name FROM video_tag WHERE vod_id = ?", args: [vodId])
        }
    }

    /// 按编号取一条完整记录（详情页刷新用）。
    func video(vodId: String) async -> DbVideo? {
        await run {
            if self.simpleSchema {
                return self.queryVideos(sql: self.simpleCols() + " FROM videos WHERE vod_id = ? LIMIT 1", args: [vodId]).first
            }
            return self.queryVideos(sql: """
                SELECT vod_id, title, pic_url, m3u8_url, vod_remarks, vod_pubdate,
                       vod_area, vod_year, vod_content, vod_play_from, vod_play_url,
                       type_name, created_at FROM videos WHERE vod_id = ? LIMIT 1
                """, args: [vodId]).first
        }
    }

    /// 按标题精确取一条（最近观看续播用：RecentItem 只存了剧名）。
    func video(byTitle title: String) async -> DbVideo? {
        await run {
            if self.simpleSchema {
                return self.queryVideos(sql: self.simpleCols() + " FROM videos WHERE vod_name = ? LIMIT 1", args: [title]).first
            }
            return self.queryVideos(sql: """
                SELECT vod_id, title, pic_url, m3u8_url, vod_remarks, vod_pubdate,
                       vod_area, vod_year, vod_content, vod_play_from, vod_play_url,
                       type_name, created_at FROM videos WHERE title = ? LIMIT 1
                """, args: [title]).first
        }
    }

    /// 同名别的记录（替补源）：片名精确相等、编号不同。片名上有索引 idx_name，
    /// 精确查是索引查找，不扫全表。详情页只在当前片有死地址时才调（见 needsAlternates）。
    func alternates(forName name: String, excluding vodId: String, limit: Int = 8) async -> [DbVideo] {
        await run {
            if self.simpleSchema {
                return self.queryVideos(sql: self.simpleCols() + " FROM videos WHERE vod_name = ? AND vod_id != ? ORDER BY rowid DESC LIMIT \(limit)", args: [name, vodId])
            }
            return self.queryVideos(sql: """
                SELECT vod_id, title, pic_url, m3u8_url, vod_remarks, vod_pubdate,
                       vod_area, vod_year, vod_content, vod_play_from, vod_play_url,
                       type_name, created_at FROM videos WHERE title = ? AND vod_id != ? ORDER BY created_at DESC LIMIT \(limit)
                """, args: [name, vodId])
        }
    }

    // MARK: - 底层（全部在 queue 上跑，调用方不用管线程）

    private func run<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { cont in
            queue.async { cont.resume(returning: work()) }
        }
    }

    private func escapeLike(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    private func text(_ stmt: OpaquePointer?, _ col: Int32) -> String {
        guard let p = sqlite3_column_text(stmt, col) else { return "" }
        return String(cString: p)
    }

    private func scalarInt(sql: String) -> Int { scalarInt(db, sql: sql) }

    /// 在指定句柄上跑单值查询（open() 校验新库时用，不动当前 db）。
    private func sqliteError(_ handle: OpaquePointer?) -> String {
        guard let handle = handle, let c = sqlite3_errmsg(handle) else { return "" }
        let s = String(cString: c)
        return s == "not an error" ? "" : s
    }

    private func scalarInt(_ handle: OpaquePointer?, sql: String) -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else { return 0 }
        defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int(s, 0))
    }

    private func queryStrings(sql: String, args: [String]) -> [String] {
        var out: [String] = []
        forEachRow(sql: sql, args: args) { stmt in out.append(text(stmt, 0)) }
        return out
    }

    private func forEachRow(sql: String, args: [String], body: (OpaquePointer?) -> Void) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else { return }
        defer { sqlite3_finalize(s) }
        for (i, a) in args.enumerated() {
            sqlite3_bind_text(s, Int32(i + 1), a, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        while sqlite3_step(s) == SQLITE_ROW {
            body(s)
        }
    }

    /// 13 列固定顺序的视频行（见 latestVideos/searchVideos/videos(for:) 里的 SELECT）。
    private func queryVideos(sql: String, args: [String]) -> [DbVideo] {
        var out: [DbVideo] = []
        forEachRow(sql: sql, args: args) { stmt in
            out.append(DbVideo(
                vodId: text(stmt, 0), title: text(stmt, 1), pic: DbVideo.normalizedPic(text(stmt, 2)),
                m3u8: text(stmt, 3), remarks: text(stmt, 4), pubdate: text(stmt, 5),
                area: text(stmt, 6), year: text(stmt, 7), content: text(stmt, 8),
                playFrom: text(stmt, 9), playUrl: text(stmt, 10),
                typeName: text(stmt, 11), createdAt: text(stmt, 12)))
        }
        return out
    }
}
