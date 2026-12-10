import SwiftUI
import Engine

// 第一阶段占位界面：只展示状态，不连引擎、不建隧道。
// 第二阶段按安卓版做首页 / 设置 / 节点选择 / 日志。
// 注意：这里建一个 Engine 实例并读版本号，不只是为了显示，
// 也是为了让链接器真正链接 Engine.framework（Swift 不引用
// 框架符号时，链接器会把没用到的框架省掉，CI 的 Verify IPA
// 就会报 APP DOES NOT LINK ENGINE）。
struct ContentView: View {
    private static let engineVersion: String = {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.path ?? NSTemporaryDirectory()
        guard let engine = EngineNewEngine(dir) else { return "未知" }
        return engine.versionString()
    }()

    var body: some View {
        NavigationStack {
            List {
                Section("状态") {
                    HStack {
                        Text("连接状态")
                        Spacer()
                        Text("未连接")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("引擎版本")
                        Spacer()
                        Text(Self.engineVersion)
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("版本")
                        Spacer()
                        Text("0.1.0（第一阶段骨架）")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("出口") {
                    Text("WARP / Psiphon / VPN Gate")
                        .foregroundStyle(.secondary)
                }
                Section {
                    Button("连接") {}
                        .disabled(true)
                    Text("第一阶段只验证工程能编过、包能装上，隧道还没接通。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Xehn")
        }
    }
}
