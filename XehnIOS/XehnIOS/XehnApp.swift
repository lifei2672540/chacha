import SwiftUI

// 第一阶段：工程骨架。主 App 只有占位界面，隧道扩展是空壳，
// Go 引擎只链接进包里、还没接线。第二阶段再接隧道与界面。
@main
struct XehnApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
