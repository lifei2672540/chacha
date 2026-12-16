import SwiftUI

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
