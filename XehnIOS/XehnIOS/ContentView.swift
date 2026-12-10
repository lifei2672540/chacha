import SwiftUI

// 第一阶段占位界面：只展示状态，不连引擎、不建隧道。
// 第二阶段按安卓版做首页 / 设置 / 节点选择 / 日志。
struct ContentView: View {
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
