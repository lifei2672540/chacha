import SwiftUI

@main
struct ChachaDramaApp: App {
    @StateObject private var feedVM = FeedViewModel()
    @ObservedObject private var store = Store.shared
    @State private var tabSelection = 0
    /// PY 源分享导入的结果弹窗（1.2.9）：非空就弹，关掉清回 nil。
    @State private var pyImportMessage: String?
    /// 底栏弹跳（1.2.19）：被点的那格图标 spring 弹一下。
    @State private var bounceIdx: Int?
    @State private var bounceScale: CGFloat = 1

    init() {
        PyRuntime.start()
        ErrorLog.append("App 启动")
    }

    var body: some Scene {
        WindowGroup {
            // 1.2.11 自定义悬浮底栏：视频区域只到进度条为止，底栏在视频下方独立占位，不再压住画面；
            // 进入合集（isBinge）后底栏自动隐藏、视频全屏。三个页面常驻 ZStack 只切显隐，状态不丢。
            VStack(spacing: 0) {
                ZStack {
                    FeedView(vm: feedVM, tabSelection: $tabSelection)
                        .opacity(tabSelection == 0 ? 1 : 0)
                        .allowsHitTesting(tabSelection == 0)
                    TheaterView(vm: feedVM, tabSelection: $tabSelection)
                        .opacity(tabSelection == 1 ? 1 : 0)
                        .allowsHitTesting(tabSelection == 1)
                    SettingsView(isActive: tabSelection == 2, vm: feedVM, tabSelection: $tabSelection)
                        .opacity(tabSelection == 2 ? 1 : 0)
                        .allowsHitTesting(tabSelection == 2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if !(tabSelection == 0 && feedVM.isBinge) {
                    bottomBar
                }
            }
            .background(Color.black)
            .task { await Store.shared.checkFavoriteUpdates() }
            .tint(Color.chachaTeal)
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
                // 备份 JSON（1.2.11）：长按导出的 chacha-py-sources.json → 共享 → 茶茶短剧，
                // 一键全部导入（同名覆盖）；不是本格式的 JSON 不处理。
                let ext = url.pathExtension.lowercased()
                if ext == "json" {
                    do {
                        let r = try LocalPy.importBackupFile(at: url)
                        pyImportMessage = r.fail == 0
                            ? "已一键导入 \(r.ok) 个 PY 源，在剧场换源里选（排在最前面）。"
                            : "已导入 \(r.ok) 个 PY 源，失败 \(r.fail) 个（其余不受影响）。"
                        tabSelection = 1
                    } catch {
                        pyImportMessage = "备份导入失败：\(error)"
                    }
                    return
                }
                guard ext == "py" else { return }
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

    /// 悬浮毛玻璃胶囊底栏：左右只留 8pt 边距贴边拉长，三等分，选中项青色胶囊填充。
    private var bottomBar: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { idx in
                Button(action: {
                    tabSelection = idx
                    bounceIdx = idx
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.45)) {
                        bounceScale = 1.18
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.55)) {
                            bounceScale = 1
                        }
                    }
                }) {
                    Text(["首页", "剧场", "我的"][idx])
                        .overlay(alignment: .topTrailing) {
                            if idx == 2 && store.updatedFavoriteCount > 0 {
                                Text("\(store.updatedFavoriteCount)")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Color(red: 1, green: 0.18, blue: 0.33))
                                    .clipShape(Capsule())
                                    .offset(x: 18, y: -8)
                            }
                        }
                        .font(.subheadline)
                        .bold(tabSelection == idx)
                        .scaleEffect(bounceIdx == idx ? bounceScale : 1)
                        .foregroundColor(tabSelection == idx ? Color(red: 0.03, green: 0.13, blue: 0.12) : .white.opacity(0.85))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(tabSelection == idx ? Color.chachaTeal : Color.clear)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .background(Color(white: 0.07).opacity(0.92))
        .clipShape(Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 1))
        // iPad 大屏（1.2.20）：底栏限宽 560 居中，不再全宽拉伸；手机宽<560 不变。
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .background(Color.black)
    }
}

extension Color {
    /// 1.2.11 设计稿主色（青）。
    static let chachaTeal = Color(red: 0.08, green: 0.84, blue: 0.78)
}
