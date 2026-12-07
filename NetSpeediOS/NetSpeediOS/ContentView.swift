import SwiftUI
import UIKit

struct ContentView: View {
    var body: some View {
        TabView {
            DataCenterView()
                .tabItem { Label("数据中心", systemImage: "cpu") }
            SpeedTestView()
                .tabItem { Label("网速测试", systemImage: "gauge") }
            UsageStatsView()
                .tabItem { Label("流量统计", systemImage: "chart.bar") }
            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
        }
    }
}

// MARK: - 数据中心

struct DataCenterView: View {
    @StateObject private var monitor = NetworkMonitor.shared
    @StateObject private var device = DeviceInfo.shared

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 16) {
                    // 实时网速
                    card(title: "实时网络") {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("↓ 下载").font(.caption).foregroundColor(.secondary)
                                Text(NetworkMonitor.formatSpeed(monitor.downloadSpeed))
                                    .font(.title2).bold().foregroundColor(.blue)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 4) {
                                Text("↑ 上传").font(.caption).foregroundColor(.secondary)
                                Text(NetworkMonitor.formatSpeed(monitor.uploadSpeed))
                                    .font(.title2).bold().foregroundColor(.pink)
                            }
                        }
                        HStack {
                            Text(monitor.networkType)
                            Spacer()
                            Text("今日 ↓ \(NetworkMonitor.formatBytes(monitor.todayDownload))  ↑ \(NetworkMonitor.formatBytes(monitor.todayUpload))")
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }
                    // CPU
                    card(title: "CPU 概览") {
                        HStack(alignment: .firstTextBaseline) {
                            Text("\(Int(device.cpuTotal * 100))%")
                                .font(.largeTitle).bold().foregroundColor(.blue)
                            Text("当前总占用").font(.caption).foregroundColor(.secondary)
                            Spacer()
                            Text("逻辑核心 \(device.cpuCoreCount)")
                                .font(.caption).foregroundColor(.secondary)
                        }
                        ForEach(device.cpuCores.indices, id: \.self) { i in
                            HStack {
                                Text("核心 #\(i + 1)").font(.caption).frame(width: 56, alignment: .leading)
                                ProgressView(value: device.cpuCores[i])
                                    .progressViewStyle(.linear)
                                Text("\(Int(device.cpuCores[i] * 100))%")
                                    .font(.caption).frame(width: 40, alignment: .trailing)
                            }
                        }
                    }
                    // 内存
                    card(title: "内存概览") {
                        HStack(alignment: .firstTextBaseline) {
                            Text("\(Int(device.memoryTotal > 0 ? Double(device.memoryUsed) / Double(device.memoryTotal) * 100 : 0))%")
                                .font(.largeTitle).bold().foregroundColor(.blue)
                            Text("当前总占用").font(.caption).foregroundColor(.secondary)
                            Spacer()
                            Text("总容量 \(NetworkMonitor.formatBytes(Double(device.memoryTotal)))")
                                .font(.caption).foregroundColor(.secondary)
                        }
                        memRow("活跃", device.memoryActive, .blue)
                        memRow("不活跃", device.memoryInactive, .orange)
                        memRow("联动", device.memoryWired, .purple)
                        memRow("压缩", device.memoryCompressed, .cyan)
                        memRow("空闲", device.memoryFree, .gray)
                    }
                    // 电池
                    card(title: "电池状态") {
                        HStack(alignment: .firstTextBaseline) {
                            Text(device.batteryLevel < 0 ? "--" : "\(Int(device.batteryLevel * 100))%")
                                .font(.largeTitle).bold().foregroundColor(.green)
                            Text(batteryStateText).font(.caption).foregroundColor(.secondary)
                            Spacer()
                        }
                        ProgressView(value: device.batteryLevel < 0 ? 0 : Double(device.batteryLevel))
                            .progressViewStyle(.linear).tint(.green)
                    }
                    // 屏幕与显示
                    card(title: "屏幕与显示") {
                        let screen = UIScreen.main
                        infoRow("分辨率", "\(Int(screen.bounds.width * screen.scale)) x \(Int(screen.bounds.height * screen.scale))  \(device.ppi > 0 ? "\(device.ppi) PPI" : "--")")
                        infoRow("刷新率", "\(Int(screen.maximumFramesPerSecond)) Hz")
                        infoRow("当前亮度", "\(Int(screen.brightness * 100))%")
                    }
                    // 磁盘
                    card(title: "磁盘空间") {
                        let used = device.diskTotal > device.diskFree ? device.diskTotal - device.diskFree : 0
                        let percent = device.diskTotal > 0 ? Double(used) / Double(device.diskTotal) : 0
                        HStack(alignment: .firstTextBaseline) {
                            Text("\(Int(percent * 100))%")
                                .font(.largeTitle).bold().foregroundColor(.pink)
                            Text("已用 \(NetworkMonitor.formatBytes(Double(used)))")
                                .font(.caption).foregroundColor(.secondary)
                            Spacer()
                            Text("总共 \(NetworkMonitor.formatBytes(Double(device.diskTotal))) · 剩余 \(NetworkMonitor.formatBytes(Double(device.diskFree)))")
                                .font(.caption).foregroundColor(.secondary)
                        }
                        ProgressView(value: percent).progressViewStyle(.linear).tint(.pink)
                    }
                    // 设备
                    card(title: "设备") {
                        infoRow("机型", "\(device.modelName)  \(device.chipName)")
                        infoRow("系统", "iOS \(device.iosVersion)")
                        infoRow("内核版本", "Darwin Kernel Version \(device.kernelVersion)")
                        infoRow("运行时间", DeviceInfo.uptimeString(device.uptime))
                        infoRow("主机名", "localhost")
                    }
                }
                .padding()
            }
            .navigationTitle("数据中心")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { device.start() }
        }
    }

    private var batteryStateText: String {
        switch device.batteryState {
        case .charging: return "充电中"
        case .full: return "已充满"
        case .unplugged: return "未充电"
        default: return ""
        }
    }

    private func memRow(_ name: String, _ bytes: UInt64, _ color: Color) -> some View {
        HStack {
            Text(name).font(.caption).frame(width: 48, alignment: .leading)
            ProgressView(value: device.memoryTotal > 0 ? Double(bytes) / Double(device.memoryTotal) : 0)
                .progressViewStyle(.linear).tint(color)
            Text(NetworkMonitor.formatBytes(Double(bytes)))
                .font(.caption).frame(width: 72, alignment: .trailing)
        }
    }

    private func infoRow(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).font(.caption).foregroundColor(.secondary)
            Spacer()
            Text(value).font(.caption)
        }
    }

    private func card<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content()
        }
        .padding()
        .background(Color(.secondarySystemBackground))
        .cornerRadius(16)
    }
}

// MARK: - 网速测试

struct SpeedTestView: View {
    @StateObject private var tester = SpeedTest()

    var body: some View {
        NavigationView {
            VStack(spacing: 24) {
                // 仪表盘
                ZStack {
                    Circle()
                        .trim(from: 0, to: 0.75)
                        .stroke(Color(.systemGray5), lineWidth: 16)
                        .rotationEffect(.degrees(135))
                        .frame(width: 220, height: 220)
                    Circle()
                        .trim(from: 0, to: 0.75 * min(tester.currentSpeedMbps / 100, 1))
                        .stroke(.blue, style: StrokeStyle(lineWidth: 16, lineCap: .round))
                        .rotationEffect(.degrees(135))
                        .frame(width: 220, height: 220)
                    VStack(spacing: 4) {
                        Text(String(format: "%.1f", tester.isTesting ? tester.currentSpeedMbps : max(tester.downloadMbps, tester.uploadMbps)))
                            .font(.system(size: 56, weight: .bold))
                            .foregroundColor(.blue)
                        Text("Mbps").font(.title3).foregroundColor(.blue)
                        Text(tester.statusText).font(.caption).foregroundColor(.secondary)
                    }
                }
                .padding(.top, 24)
                // 结果
                VStack(spacing: 10) {
                    resultRow("下载", tester.downloadMbps)
                    resultRow("上传", tester.uploadMbps)
                    infoRow("延迟", tester.latencyMs > 0 ? "\(Int(tester.latencyMs)) ms" : "-- ms")
                    infoRow("IP", tester.publicIP)
                    infoRow("节点", "自动选择")
                }
                .padding()
                .background(Color(.secondarySystemBackground))
                .cornerRadius(16)
                Button(tester.isTesting ? "测速中…" : "开始测速") {
                    tester.run()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(tester.isTesting)
                Spacer()
            }
            .padding()
            .navigationTitle("网速测试")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func resultRow(_ name: String, _ mbps: Double) -> some View {
        HStack {
            Text(name).font(.caption).foregroundColor(.secondary)
            Spacer()
            Text(mbps > 0 ? String(format: "%.2f Mbps", mbps) : "--")
                .font(.headline)
        }
    }

    private func infoRow(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).font(.caption).foregroundColor(.secondary)
            Spacer()
            Text(value).font(.caption)
        }
    }
}

// MARK: - 流量统计

struct UsageStatsView: View {
    @StateObject private var monitor = NetworkMonitor.shared
    @State private var history: [(date: String, down: Double, up: Double)] = []

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 16) {
                    card(title: "今日用量") {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("↓ 下载").font(.caption).foregroundColor(.secondary)
                                Text(NetworkMonitor.formatBytes(monitor.todayDownload))
                                    .font(.title2).bold()
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 4) {
                                Text("↑ 上传").font(.caption).foregroundColor(.secondary)
                                Text(NetworkMonitor.formatBytes(monitor.todayUpload))
                                    .font(.title2).bold()
                            }
                        }
                    }
                    card(title: "近 7 天") {
                        let maxValue = history.map { max($0.down, $0.up) }.max() ?? 1
                        HStack(alignment: .bottom, spacing: 10) {
                            ForEach(history.indices, id: \.self) { i in
                                VStack(spacing: 4) {
                                    VStack(spacing: 2) {
                                        Rectangle()
                                            .fill(Color.blue)
                                            .frame(width: 16, height: barHeight(history[i].down, maxValue: maxValue))
                                        Rectangle()
                                            .fill(Color.pink)
                                            .frame(width: 16, height: barHeight(history[i].up, maxValue: maxValue))
                                    }
                                    .frame(height: 120, alignment: .bottom)
                                    Text(shortDate(history[i].date))
                                        .font(.caption2).foregroundColor(.secondary)
                                }
                            }
                        }
                        HStack(spacing: 16) {
                            legend("下载", .blue)
                            legend("上传", .pink)
                        }
                        .font(.caption).foregroundColor(.secondary)
                    }
                    Text("蓝条是下载、粉条是上传；用量按当天 0 点的网卡计数器算，重启手机后计数器清零，当天总量会从 0 重新算。")
                        .font(.caption).foregroundColor(.secondary)
                }
                .padding()
            }
            .navigationTitle("流量统计")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { history = DailyUsageStore.last7Days() }
        }
    }

    private func barHeight(_ value: Double, maxValue: Double) -> CGFloat {
        guard maxValue > 0 else { return 2 }
        return Swift.max(2, CGFloat(value / maxValue) * 56)
    }

    private func shortDate(_ date: String) -> String {
        // yyyy-MM-dd → MM-dd
        let parts = date.split(separator: "-")
        if parts.count == 3 {
            return "\(parts[1])-\(parts[2])"
        }
        return date
    }

    private func legend(_ name: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Rectangle().fill(color).frame(width: 10, height: 10)
            Text(name)
        }
    }

    private func card<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content()
        }
        .padding()
        .background(Color(.secondarySystemBackground))
        .cornerRadius(16)
    }
}

// MARK: - 设置

struct SettingsView: View {
    @StateObject private var liveManager = LiveActivityManager.shared
    @State private var keepAliveOn = KeepAliveManager.shared.isEnabled

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("灵动岛")) {
                    Toggle("在灵动岛显示网速", isOn: Binding(
                        get: { liveManager.isEnabled },
                        set: { liveManager.isEnabled = $0 }
                    ))
                    if liveManager.authorizationDenied {
                        Text("系统灵动岛被关了：去“设置 → 网速灵动岛 → 实时活动”里打开。")
                            .font(.caption).foregroundColor(.red)
                    }
                    Picker("刷新间隔", selection: Binding(
                        get: { liveManager.updateInterval },
                        set: { liveManager.updateInterval = $0 }
                    )) {
                        Text("每 1 秒").tag(1.0)
                        Text("每 2 秒").tag(2.0)
                    }
                    Toggle("同时显示上行", isOn: Binding(
                        get: { liveManager.showUpload },
                        set: { liveManager.showUpload = $0 }
                    ))
                }
                Section(header: Text("灵动岛状态")) {
                    HStack {
                        Text("系统授权")
                        Spacer()
                        Text(liveManager.isAuthorized ? "已开" : "已关")
                            .foregroundColor(liveManager.isAuthorized ? .secondary : .red)
                    }
                    HStack {
                        Text("当前状态")
                        Spacer()
                        Text(liveManager.activityStateText).foregroundColor(.secondary)
                    }
                    if !liveManager.lastErrorText.isEmpty {
                        Text(liveManager.lastErrorText).font(.caption).foregroundColor(.red)
                    }
                    Button("重新启动灵动岛") {
                        liveManager.restartNow()
                    }
                }
                Section(header: Text("后台保活")) {
                    Toggle("静音音频保活", isOn: $keepAliveOn)
                        .onChange(of: keepAliveOn) { value in
                            KeepAliveManager.shared.isEnabled = value
                        }
                    Text("开着时 App 退后台也会一直跑，每秒更新灵动岛；关掉后 iOS 很快挂起 App，灵动岛数字就停了。")
                        .font(.caption).foregroundColor(.secondary)
                }
                Section(header: Text("关于")) {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text(appVersion()).foregroundColor(.secondary)
                    }
                    Text("灵动岛单次最长显示 8 小时，到期后 App 会自动重开一个（保活开着时才行）。保活用的是静音音频，不会出声，但会多耗一点电。网速取的是本机网卡的实时流量，和运营商测速不是一回事。")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { liveManager.refreshStatus() }
        }
    }

    /// 版本号直接读包里的 Info.plist，和 project.yml 保持一致，不会写错。
    private func appVersion() -> String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short)（build \(build)）"
    }
}
