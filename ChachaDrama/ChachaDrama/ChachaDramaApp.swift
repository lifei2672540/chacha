import SwiftUI

@main
struct ChachaDramaApp: App {
    @StateObject private var feedVM = FeedViewModel()
    @State private var tabSelection = 0
    /// PY 源分享导入的结果弹窗（1.2.9）：非空就弹，关掉清回 nil。
    @State private var pyImportMessage: String?

    init() {
        PyRuntime.start()
        ErrorLog.append("App 启动")
    }

    var body: some Scene {
        WindowGroup {
            TabView(selection: $tabSelection) {
                FeedView(vm: feedVM, tabSelection: $tabSelection)
                    .tabItem { Label("首页", systemImage: "house") }
                    .tag(0)
                TheaterView(vm: feedVM, tabSelection: $tabSelection)
                    .tabItem { Label("剧场", systemImage: "film") }
                    .tag(1)
                SettingsView()
                    .tabItem { Label("我的", systemImage: "person") }
                    .tag(2)
            }
            .tint(.orange)
            .preferredColorScheme(.dark)
            .alert("导入 PY 源", isPresented: Binding(
                get: { pyImportMessage != nil },
                set: { if !$0 { pyImportMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(pyImportMessage ?? "")
            }
            .onOpenURL { url in
                // PY 源分享导入（1.2.9）：文件 App 长按 .py → 共享 → 茶茶短剧，
                // 当场导入、弹窗确认、切到剧场（换源里排最前面）。
                guard url.pathExtension.lowercased() == "py" else { return }
                do {
                    let src = try LocalPy.importPyFile(at: url)
                    pyImportMessage = "已导入 PY 源「\(src.displayName)」，在剧场换源里选它（排在最前面）。"
                } catch {
                    pyImportMessage = "PY 源导入失败：\(error)"
                }
                tabSelection = 1
            }
        }
    }
}
