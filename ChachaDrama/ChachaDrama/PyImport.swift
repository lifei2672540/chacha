import SwiftUI
import UniformTypeIdentifiers

/// 本地 PY 源（1.2.9，和茶茶点播 1.5.38 同款）：单独导入一个 py 文件，
/// 存 Documents/pyspiders + UserDefaults 登记，api 记为 local://文件名，
/// PyAPI.script 直接读本地文件。导入的源在订阅列表里排最前面。
enum LocalPy {
    static let localDirName = "pyspiders"
    private static let localListKey = "localPySources"

    static func localDir() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent(localDirName, isDirectory: true)
    }

    static func localSourcesRaw() -> [[String: Any]] {
        guard let data = UserDefaults.standard.data(forKey: localListKey),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return list
    }

    static func localSources() -> [PySource] {
        localSourcesRaw().compactMap { d in
            guard let name = d["name"] as? String, let file = d["file"] as? String else { return nil }
            return PySource(name: name, api: "local://" + file, ext: d["ext"] as? String ?? "")
        }
    }

    /// 导入单个 py（分享文件/粘贴链接/粘贴代码共用）：写文件、登记、清脚本缓存。
    /// 同文件名覆盖旧的，改完重新导入立刻生效，不用重启 App。
    static func importPy(name: String, fileName: String, code: String, ext: String = "") throws -> PySource {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PySpider.PyError.bridge("py 内容是空的")
        }
        guard code.contains("Spider") else {
            throw PySpider.PyError.bridge("文件里没找到 Spider，不像 PY 源")
        }
        let file = sanitizePyFileName(fileName)
        let dir = localDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try code.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        let api = "local://" + file
        PyAPI.forgetScript(api: api)
        var list = localSourcesRaw()
        list.removeAll { ($0["file"] as? String) == file }
        var entry: [String: Any] = ["name": name, "file": file]
        if !ext.isEmpty { entry["ext"] = ext }
        list.append(entry)
        let data = try JSONSerialization.data(withJSONObject: list)
        UserDefaults.standard.set(data, forKey: localListKey)
        return PySource(name: name, api: api, ext: ext)
    }

    /// 分享导入：读文件 App 送来的 .py（收件箱副本不是安全作用域资源，
    /// 不能 guard startAccessing——茶茶点播海阔 1.5.32 就是这么把文件拦在门外的）。
    static func importPyFile(at url: URL) throws -> PySource {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let code = decodePyText(data)
        let file = url.lastPathComponent
        let name = (file as NSString).deletingPathExtension
        return try importPy(name: name.isEmpty ? file : name, fileName: file, code: code)
    }

    static func deleteLocalSource(_ source: PySource) {
        let file = source.api.replacingOccurrences(of: "local://", with: "")
        try? FileManager.default.removeItem(at: localDir().appendingPathComponent(file))
        PyAPI.forgetScript(api: source.api)
        var list = localSourcesRaw()
        list.removeAll { ($0["file"] as? String) == file }
        if let data = try? JSONSerialization.data(withJSONObject: list) {
            UserDefaults.standard.set(data, forKey: localListKey)
        }
    }

    /// py 文本解码：UTF-8 优先，退 GB18030，最后有损 UTF-8。
    static func decodePyText(_ data: Data) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let s = String(data: data, encoding: gb) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - 一键导出 / 一键导入全部手动源（备份文件单个 JSON）

    /// 备份格式标识，导入时靠它认是不是本 App 导出的文件。
    static let backupType = "chacha-py-sources-backup"

    /// 把全部手动导入的源（名称、文件名、ext、代码全文）打包成一个 JSON。
    /// 没有可导出的源时抛错，调用方提示用户。
    static func exportBackupData() throws -> Data {
        var sources: [[String: Any]] = []
        for d in localSourcesRaw() {
            guard let name = d["name"] as? String, let file = d["file"] as? String else { continue }
            let path = localDir().appendingPathComponent(file)
            guard let data = try? Data(contentsOf: path) else { continue }
            var entry: [String: Any] = ["name": name, "file": file, "code": decodePyText(data)]
            if let ext = d["ext"] as? String, !ext.isEmpty { entry["ext"] = ext }
            sources.append(entry)
        }
        guard !sources.isEmpty else {
            throw PySpider.PyError.bridge("还没有手动导入的 PY 源，没有可导出的")
        }
        let fmt = ISO8601DateFormatter()
        let root: [String: Any] = [
            "app": "chacha-drama",
            "type": backupType,
            "version": 1,
            "exportedAt": fmt.string(from: Date()),
            "sources": sources,
        ]
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    /// 导出成临时文件给系统分享面板（存到文件 App / 发给自己都行）。
    static func exportBackupFile() throws -> URL {
        let data = try exportBackupData()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("chacha-py-sources.json")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// 是不是本 App 导出的备份 JSON（分享导入入口靠它分流，不误吞别的 JSON）。
    static func isBackupData(_ data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (root["type"] as? String) == backupType && (root["sources"] as? [[String: Any]]) != nil
    }

    /// 一键导入备份：逐个走现有 importPy（同名覆盖），一个坏不影响其他。
    /// 返回 (成功数, 失败数)；格式不对直接抛错。
    static func importBackup(data: Data) throws -> (ok: Int, fail: Int) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["type"] as? String) == backupType,
              let sources = root["sources"] as? [[String: Any]] else {
            throw PySpider.PyError.bridge("这不是茶茶短剧导出的 PY 源备份文件")
        }
        var ok = 0
        var fail = 0
        for entry in sources {
            guard let name = entry["name"] as? String,
                  let code = entry["code"] as? String, !code.isEmpty else {
                fail += 1
                continue
            }
            let file = (entry["file"] as? String) ?? (name + ".py")
            let ext = (entry["ext"] as? String) ?? ""
            do {
                _ = try importPy(name: name, fileName: file, code: code, ext: ext)
                ok += 1
            } catch {
                fail += 1
            }
        }
        return (ok, fail)
    }

    /// 分享导入备份文件（文件 App 长按导出的 JSON → 共享 → 茶茶短剧）。
    static func importBackupFile(at url: URL) throws -> (ok: Int, fail: Int) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        return try importBackup(data: data)
    }

    /// 文件名清洗：只留字母数字、中文和 -_.，其余换 -，保证 .py 结尾。
    static func sanitizePyFileName(_ raw: String) -> String {
        var base = (raw as NSString).lastPathComponent
        if base.lowercased().hasSuffix(".py") { base = String(base.dropLast(3)) }
        var out = ""
        for ch in base {
            if ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == "." {
                out.append(ch)
            } else {
                out.append("-")
            }
        }
        while out.hasPrefix(".") || out.hasPrefix("-") { out.removeFirst() }
        if out.isEmpty { out = "imported" }
        return out + ".py"
    }
}

// MARK: - 手动导入单个 py（粘贴链接下载 / 粘贴代码；文件本身走分享导入）

struct PyImportView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var nameText = ""
    @State private var urlText = ""
    @State private var codeText = ""
    @State private var extText = ""
    @State private var busy = false
    @State private var message: String?
    @State private var messageOK = false
    @State private var localSources: [PySource] = []
    @State private var exportURL: URL?
    @State private var showExporter = false
    @State private var showImporter = false
    var body: some View {
        List {
            Section {
                TextField("名称（可选，留空用文件名）", text: $nameText)
                    .textInputAutocapitalization(.never)
                TextField("ext 配置（可选，一般留空）", text: $extText)
                    .textInputAutocapitalization(.never)
            } footer: {
                Text("导入的源排在剧场换源最前面，首页也先试它。同名重新导入会覆盖旧的，立刻生效。")
                    .foregroundColor(.gray)
            }
            Section {
                TextField("粘贴 .py 文件链接（http/https）", text: $urlText)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                Button(busy ? "导入中…" : "下载并导入") { Task { await importFromURL() } }
                    .disabled(busy || urlText.trimmingCharacters(in: .whitespaces).isEmpty)
            } header: {
                Text("链接导入").foregroundColor(.gray)
            }
            Section {
                TextEditor(text: $codeText)
                    .frame(minHeight: 180)
                    .font(.system(.footnote, design: .monospaced))
                Button(busy ? "导入中…" : "导入代码") { importFromCode() }
                    .disabled(busy || codeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: {
                Text("粘贴代码导入").foregroundColor(.gray)
            } footer: {
                Text("也可以在文件 App 里长按 .py 文件 → 共享 → 茶茶短剧，直接导入。")
                    .foregroundColor(.gray)
            }
            Section {
                Button("一键导出全部（\(localSources.count) 个）") { exportAll() }
                    .foregroundColor(Color.chachaTeal)
                Button("一键导入备份") { showImporter = true }
                    .foregroundColor(Color.chachaTeal)
            } header: {
                Text("备份 / 恢复").foregroundColor(.gray)
            } footer: {
                Text("导出把全部手动导入的源打包成一个文件，存好后重装 App 一键导回，不用一个一个加。导入也可以在文件 App 里长按备份文件 → 共享 → 茶茶短剧。")
                    .foregroundColor(.gray)
            }
            if let message = message {
                Section {
                    Text(message).foregroundColor(messageOK ? .green : .red)
                }
            }
            if !localSources.isEmpty {
                Section {
                    ForEach(localSources) { s in
                        Text(s.displayName)
                    }
                    .onDelete { idx in
                        for i in idx { LocalPy.deleteLocalSource(localSources[i]) }
                        localSources = LocalPy.localSources()
                    }
                } header: {
                    Text("已导入（\(localSources.count) 个）").foregroundColor(.gray)
                } footer: {
                    Text("左滑可删。").foregroundColor(.gray)
                }
            }
        }
        .navigationTitle("导入 PY 文件")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("关闭") { dismiss() }
            }
        }
        .task { localSources = LocalPy.localSources() }
        .sheet(isPresented: $showExporter) {
            if let exportURL = exportURL {
                PyShareSheet(items: [exportURL])
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url):
                do {
                    let r = try LocalPy.importBackupFile(at: url)
                    localSources = LocalPy.localSources()
                    show(r.fail == 0 ? "已一键导入 \(r.ok) 个 PY 源。" : "已导入 \(r.ok) 个，失败 \(r.fail) 个（其余不受影响）。", ok: r.fail == 0)
                } catch {
                    show("导入备份失败：\(error)", ok: false)
                }
            case .failure(let error):
                show("没选上文件：\(error.localizedDescription)", ok: false)
            }
        }
    }
    private func exportAll() {
        do {
            exportURL = try LocalPy.exportBackupFile()
            showExporter = true
        } catch {
            show("\(error)", ok: false)
        }
    }
    private func importFromURL() async {
        let raw = urlText.trimmingCharacters(in: .whitespaces)
        guard raw.lowercased().hasPrefix("http://") || raw.lowercased().hasPrefix("https://"),
              let enc = raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: enc) else {
            show("链接不对，要 http/https 开头的 .py 地址", ok: false)
            return
        }
        busy = true
        defer { busy = false }
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 30
            let (data, _) = try await URLSession.shared.data(for: req)
            let code = LocalPy.decodePyText(data)
            let file = url.lastPathComponent
            let fallback = (file as NSString).deletingPathExtension
            let name = nameText.trimmingCharacters(in: .whitespaces)
            let src = try LocalPy.importPy(name: name.isEmpty ? (fallback.isEmpty ? "导入的源" : fallback) : name,
                                           fileName: file.isEmpty ? "imported.py" : file,
                                           code: code,
                                           ext: extText.trimmingCharacters(in: .whitespaces))
            localSources = LocalPy.localSources()
            show("已导入「\(src.displayName)」，去剧场换源里选它（排在最前面）。", ok: true)
        } catch {
            show("导入失败：\(error)", ok: false)
        }
    }
    private func importFromCode() {
        let name = nameText.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else {
            show("粘贴代码导入要先填名称", ok: false)
            return
        }
        do {
            let src = try LocalPy.importPy(name: name,
                                           fileName: name + ".py",
                                           code: codeText,
                                           ext: extText.trimmingCharacters(in: .whitespaces))
            localSources = LocalPy.localSources()
            show("已导入「\(src.displayName)」，去剧场换源里选它（排在最前面）。", ok: true)
        } catch {
            show("导入失败：\(error)", ok: false)
        }
    }
    private func show(_ text: String, ok: Bool) {
        message = text
        messageOK = ok
    }
}

/// 系统分享面板（导出备份文件用）：存到文件 App、发微信/AirDrop 都走它。
struct PyShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
