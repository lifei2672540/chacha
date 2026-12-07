import Foundation
import Network

/// 全网实时速率监测：每秒读一次网卡累计字节，算上下行速率；同时记今日总量与近 7 天历史。
final class NetworkMonitor: ObservableObject {
    static let shared = NetworkMonitor()

    @Published var downloadSpeed: Double = 0   // B/s
    @Published var uploadSpeed: Double = 0     // B/s
    @Published var todayDownload: Double = 0   // 今日累计下载字节
    @Published var todayUpload: Double = 0     // 今日累计上传字节
    @Published var networkType: String = "未知" // WiFi / 蜂窝 / 无网络
    @Published var isMonitoring = false

    private var timer: Timer?
    private var lastSample: (down: UInt64, up: UInt64, date: Date)?
    private let pathMonitor = NWPathMonitor()
    private let pathQueue = DispatchQueue(label: "com.lifly.netspeed.path")

    // 今日基线：当天 0 点时的累计计数器（存在 UserDefaults，重启 App 也能接上）
    private var baselineDateString = ""
    private var baselineDown: UInt64 = 0
    private var baselineUp: UInt64 = 0

    private init() {
        baselineDateString = UserDefaults.standard.string(forKey: "netspeed.baseline.date") ?? ""
        baselineDown = (UserDefaults.standard.object(forKey: "netspeed.baseline.down") as? NSNumber)?.uint64Value ?? 0
        baselineUp = (UserDefaults.standard.object(forKey: "netspeed.baseline.up") as? NSNumber)?.uint64Value ?? 0
        todayDownload = UserDefaults.standard.double(forKey: "netspeed.today.down")
        todayUpload = UserDefaults.standard.double(forKey: "netspeed.today.up")
    }

    func start() {
        guard !isMonitoring else { return }
        isMonitoring = true
        let (down, up) = readInterfaceBytes()
        resetBaselineIfNeeded(currentDown: down, currentUp: up)
        lastSample = (down, up, Date())
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.sample()
        }
        if let timer = timer {
            RunLoop.main.add(timer, forMode: .common)
        }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                if path.status == .satisfied {
                    if path.usesInterfaceType(.wifi) {
                        self?.networkType = "WiFi"
                    } else if path.usesInterfaceType(.cellular) {
                        self?.networkType = "蜂窝"
                    } else if path.usesInterfaceType(.wiredEthernet) {
                        self?.networkType = "有线"
                    } else {
                        self?.networkType = "已连接"
                    }
                } else {
                    self?.networkType = "无网络"
                }
            }
        }
        pathMonitor.start(queue: pathQueue)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        isMonitoring = false
    }

    // MARK: - 采样

    private func sample() {
        let now = Date()
        let (down, up) = readInterfaceBytes()
        resetBaselineIfNeeded(currentDown: down, currentUp: up)
        if let last = lastSample {
            let dt = now.timeIntervalSince(last.date)
            if dt > 0 {
                let dDown = delta(new: down, old: last.down)
                let dUp = delta(new: up, old: last.up)
                // 单秒超过 300MB 当作计数器重置（重启手机/网卡重建），丢弃这次采样并重定基线
                if Double(dDown) / dt > 300 * 1024 * 1024 || Double(dUp) / dt > 300 * 1024 * 1024 {
                    baselineDown = down
                    baselineUp = up
                    saveBaseline()
                    downloadSpeed = 0
                    uploadSpeed = 0
                } else {
                    downloadSpeed = Double(dDown) / dt
                    uploadSpeed = Double(dUp) / dt
                }
            }
        }
        lastSample = (down, up, now)
        todayDownload = Double(delta(new: down, old: baselineDown))
        todayUpload = Double(delta(new: up, old: baselineUp))
        saveToday()
        // 推给灵动岛（内部按设置节流）
        LiveActivityManager.shared.update(
            download: downloadSpeed, upload: uploadSpeed,
            todayDown: todayDownload, todayUp: todayUpload)
    }

    /// 跨天时把昨天总量归档进 7 天历史，基线重置为当前计数器。
    private func resetBaselineIfNeeded(currentDown: UInt64, currentUp: UInt64) {
        let today = Self.dateString(Date())
        if baselineDateString != today {
            if !baselineDateString.isEmpty {
                DailyUsageStore.recordDay(
                    date: baselineDateString, down: todayDownload, up: todayUpload)
            }
            baselineDateString = today
            baselineDown = currentDown
            baselineUp = currentUp
            todayDownload = 0
            todayUpload = 0
            saveBaseline()
            saveToday()
        }
    }

    private func saveBaseline() {
        UserDefaults.standard.set(baselineDateString, forKey: "netspeed.baseline.date")
        UserDefaults.standard.set(NSNumber(value: baselineDown), forKey: "netspeed.baseline.down")
        UserDefaults.standard.set(NSNumber(value: baselineUp), forKey: "netspeed.baseline.up")
    }

    private func saveToday() {
        UserDefaults.standard.set(todayDownload, forKey: "netspeed.today.down")
        UserDefaults.standard.set(todayUpload, forKey: "netspeed.today.up")
    }

    // MARK: - 读网卡计数器（getifaddrs）

    /// 只统计 WiFi（en*）与蜂窝（pdp_ip*），排除回环（lo0）与 VPN（utun*），
    /// 否则 VPN 流量会在物理网卡上被重复计算。
    private func readInterfaceBytes() -> (down: UInt64, up: UInt64) {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return (0, 0) }
        defer { freeifaddrs(ifaddr) }
        var down: UInt64 = 0
        var up: UInt64 = 0
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = current.pointee.ifa_flags
            let isUp = (flags & UInt32(IFF_UP)) != 0
            let isRunning = (flags & UInt32(IFF_RUNNING)) != 0
            let isLoopback = (flags & UInt32(IFF_LOOPBACK)) != 0
            if isUp && isRunning && !isLoopback,
               let addr = current.pointee.ifa_addr,
               Int(addr.pointee.sa_family) == AF_LINK,
               let name = current.pointee.ifa_name,
               let data = current.pointee.ifa_data {
                let ifName = String(cString: name)
                if ifName.hasPrefix("en") || ifName.hasPrefix("pdp_ip") {
                    let ifData = data.assumingMemoryBound(to: if_data.self).pointee
                    down += UInt64(ifData.ifi_ibytes)
                    up += UInt64(ifData.ifi_obytes)
                }
            }
            ptr = current.pointee.ifa_next
        }
        return (down, up)
    }

    /// 32 位计数器回绕处理：ifi_ibytes/ifi_obytes 是 UInt32，到 4GB 会绕回 0。
    private func delta(new: UInt64, old: UInt64) -> UInt64 {
        if new >= old { return new - old }
        return new + (UInt64(UInt32.max) - old) + 1
    }

    // MARK: - 显示换算

    static func formatSpeed(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond < 1024 {
            return String(format: "%.0f B/s", bytesPerSecond)
        } else if bytesPerSecond < 1024 * 1024 {
            return String(format: "%.1f KB/s", bytesPerSecond / 1024)
        } else {
            return String(format: "%.2f MB/s", bytesPerSecond / (1024 * 1024))
        }
    }

    /// 灵动岛用的短格式（空间小）：12.4M、856K、0
    static func formatSpeedShort(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond < 1024 {
            return String(format: "%.0f", bytesPerSecond)
        } else if bytesPerSecond < 1024 * 1024 {
            return String(format: "%.0fK", bytesPerSecond / 1024)
        } else {
            return String(format: "%.1fM", bytesPerSecond / (1024 * 1024))
        }
    }

    static func formatBytes(_ bytes: Double) -> String {
        if bytes < 1024 {
            return String(format: "%.0f B", bytes)
        } else if bytes < 1024 * 1024 {
            return String(format: "%.1f KB", bytes / 1024)
        } else if bytes < 1024 * 1024 * 1024 {
            return String(format: "%.2f MB", bytes / (1024 * 1024))
        } else {
            return String(format: "%.2f GB", bytes / (1024 * 1024 * 1024))
        }
    }

    static func dateString(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}

/// 近 7 天用量历史（UserDefaults 存每天总量，key 是日期）。
enum DailyUsageStore {
    private static let key = "netspeed.daily.history"

    static func recordDay(date: String, down: Double, up: Double) {
        var history = loadRaw()
        history[date] = ["down": down, "up": up]
        // 只留最近 14 天，防止无限增长
        let sortedKeys = history.keys.sorted()
        if sortedKeys.count > 14 {
            for old in sortedKeys.dropLast(14) {
                history.removeValue(forKey: old)
            }
        }
        UserDefaults.standard.set(history, forKey: key)
    }

    /// 最近 7 天（含今天），缺失的日期补 0。
    static func last7Days() -> [(date: String, down: Double, up: Double)] {
        let history = loadRaw()
        var result: [(String, Double, Double)] = []
        let calendar = Calendar.current
        for offset in (0..<7).reversed() {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: Date()) else { continue }
            let key = NetworkMonitor.dateString(day)
            let entry = history[key]
            result.append((key, entry?["down"] ?? 0, entry?["up"] ?? 0))
        }
        // 今天的实时值以监测器为准（历史里今天还是 0）
        if let last = result.last {
            result[result.count - 1] = (
                last.0,
                max(last.1, NetworkMonitor.shared.todayDownload),
                max(last.2, NetworkMonitor.shared.todayUpload))
        }
        return result
    }

    private static func loadRaw() -> [String: [String: Double]] {
        return UserDefaults.standard.dictionary(forKey: key) as? [String: [String: Double]] ?? [:]
    }
}
