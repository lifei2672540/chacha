import ActivityKit
import Foundation

/// 灵动岛数据模型：必须和 Widget Extension 里的同名类型逐字一致
/// （类型名、字段名、字段类型），否则两端认不出是同一个 Activity。
struct SpeedActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var downloadSpeed: Double  // B/s
        var uploadSpeed: Double    // B/s
        var todayDownload: Double  // 今日累计下载字节
        var todayUpload: Double    // 今日累计上传字节
        var showUpload: Bool       // 灵动岛是否同时显示上行
    }
}

/// 灵动岛管理：开始 / 更新 / 结束；Activity 到 8 小时上限被系统结束时自动重开。
final class LiveActivityManager: ObservableObject {
    static let shared = LiveActivityManager()

    @Published var authorizationDenied = false  // 系统级被拒（用户在设置里关了灵动岛）
    @Published var activityStateText = "未启动"  // 灵动岛当前状态（设置页显示用）
    @Published var lastErrorText = ""          // 最近一次启动失败的原因

    // 设置项（UserDefaults 存，默认全开）
    var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: "netspeed.liveActivityOn") == nil { return true }
            return UserDefaults.standard.bool(forKey: "netspeed.liveActivityOn")
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "netspeed.liveActivityOn")
            objectWillChange.send()
            if newValue {
                startIfNeeded()
            } else {
                stop()
            }
        }
    }

    /// 刷新间隔（秒）：1 或 2
    var updateInterval: TimeInterval {
        get {
            let v = UserDefaults.standard.double(forKey: "netspeed.updateInterval")
            return v == 0 ? 1 : v
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "netspeed.updateInterval")
            objectWillChange.send()
        }
    }

    /// 系统灵动岛授权是否打开（设置 → App → 实时活动）
    var isAuthorized: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    /// 只显示下行（false）还是上下行都显示（true）
    var showUpload: Bool {
        get {
            if UserDefaults.standard.object(forKey: "netspeed.showUpload") == nil { return true }
            return UserDefaults.standard.bool(forKey: "netspeed.showUpload")
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "netspeed.showUpload")
            objectWillChange.send()
        }
    }

    private var activity: Activity<SpeedActivityAttributes>?
    private var lastUpdate = Date.distantPast
    private var lastState = SpeedActivityAttributes.ContentState(
        downloadSpeed: 0, uploadSpeed: 0, todayDownload: 0, todayUpload: 0, showUpload: true)
    private var restartTimer: Timer?

    private init() {
        // 每 30 秒检查一次：Activity 被系统结束（8 小时上限）或意外消失时自动重开
        restartTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.checkAndRestart()
        }
        if let restartTimer = restartTimer {
            RunLoop.main.add(restartTimer, forMode: .common)
        }
    }

    /// 每秒由 NetworkMonitor 调一次，内部按刷新间隔节流。
    func update(download: Double, upload: Double, todayDown: Double, todayUp: Double) {
        lastState = SpeedActivityAttributes.ContentState(
            downloadSpeed: download, uploadSpeed: upload,
            todayDownload: todayDown, todayUpload: todayUp, showUpload: showUpload)
        guard isEnabled else { return }
        let now = Date()
        guard now.timeIntervalSince(lastUpdate) >= updateInterval else { return }
        lastUpdate = now
        if let activity = activity {
            let state = lastState
            Task {
                await activity.update(using: state)
            }
        } else {
            startIfNeeded()
        }
    }

    /// 有开关开着、但当前没有在跑的 Activity 时启动一个。
    func startIfNeeded() {
        guard isEnabled else { return }
        // 已有在跑的就不再重复启动
        if let activity = activity, activity.activityState == .active {
            return
        }
        // 系统级开关被关了：提示用户去设置里开，不要反复请求
        let auth = ActivityAuthorizationInfo()
        guard auth.areActivitiesEnabled else {
            authorizationDenied = true
            activityStateText = "系统已拒绝"
            return
        }
        authorizationDenied = false
        // App 重启后系统里可能还挂着上一次启动的 Activity：直接接管，不要重复开
        if let existing = Activity<SpeedActivityAttributes>.activities.first(where: { $0.activityState == .active }) {
            activity = existing
            activityStateText = "进行中"
            lastErrorText = ""
            return
        }
        // 防止残留的旧 Activity 叠加
        for old in Activity<SpeedActivityAttributes>.activities {
            Task {
                await old.end(using: lastState, dismissalPolicy: .immediate)
            }
        }
        do {
            activity = try Activity<SpeedActivityAttributes>.request(
                attributes: SpeedActivityAttributes(),
                contentState: lastState,
                pushType: nil)
            activityStateText = "进行中"
            lastErrorText = ""
        } catch {
            activityStateText = "启动失败"
            lastErrorText = "\(error)"
            print("灵动岛启动失败：\(error)")
        }
    }

    /// 设置页“重新启动灵动岛”按钮用：丢掉本地引用，重新走启动流程。
    func restartNow() {
        activity = nil
        lastErrorText = ""
        startIfNeeded()
        refreshStatus()
    }

    /// 把当前真实状态同步到设置页的显示文字（设置页打开时调一次）。
    func refreshStatus() {
        if Activity<SpeedActivityAttributes>.activities.contains(where: { $0.activityState == .active }) {
            activityStateText = "进行中"
            lastErrorText = ""
            return
        }
        if !ActivityAuthorizationInfo().areActivitiesEnabled {
            activityStateText = "系统已拒绝"
            return
        }
        if !lastErrorText.isEmpty {
            activityStateText = "启动失败"
            return
        }
        activityStateText = "未启动"
    }

    func stop() {
        guard let activity = activity else { return }
        self.activity = nil
        activityStateText = "已关闭"
        let state = lastState
        Task {
            await activity.end(using: state, dismissalPolicy: .immediate)
        }
    }

    /// 定期检查：Activity 不见了（8 小时到期被系统结束、或被用户划掉）且开关还开着，就重开。
    private func checkAndRestart() {
        guard isEnabled else { return }
        if let activity = activity {
            if activity.activityState == .active || activity.activityState == .stale {
                return
            }
            self.activity = nil
        }
        // 系统里的 Activity 列表也可能还挂着一个已结束的，先清掉
        if Activity<SpeedActivityAttributes>.activities.isEmpty {
            startIfNeeded()
        }
    }
}
