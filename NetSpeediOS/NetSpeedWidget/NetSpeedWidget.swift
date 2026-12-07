import ActivityKit
import SwiftUI
import WidgetKit

/// 灵动岛数据模型：必须和主 App 里的同名类型逐字一致
/// （类型名、字段名、字段类型），否则两端认不出是同一个 Activity。
/// 注意：Widget Extension 是独立进程，不能引用主 App 的代码，所以这里复制一份，
/// 主 App 那边改字段时这里必须同步改。
struct SpeedActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var downloadSpeed: Double  // B/s
        var uploadSpeed: Double    // B/s
        var todayDownload: Double  // 今日累计下载字节
        var todayUpload: Double    // 今日累计上传字节
        var showUpload: Bool       // 灵动岛是否同时显示上行
    }
}

@main
struct NetSpeedWidgetBundle: WidgetBundle {
    var body: some Widget {
        NetSpeedLiveActivity()
    }
}

/// 灵动岛 + 锁屏横幅。只做展示，不含任何主 App 的业务逻辑。
struct NetSpeedLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SpeedActivityAttributes.self) { context in
            // 锁屏横幅
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("↓ \(formatSpeed(context.state.downloadSpeed))")
                        .font(.headline)
                    if context.state.showUpload {
                        Text("↑ \(formatSpeed(context.state.uploadSpeed))")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("今日")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text("↓ \(formatBytes(context.state.todayDownload))")
                        .font(.subheadline)
                }
            }
            .padding()
            .activityBackgroundTint(.black)
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                // 展开态：左右各放一个速率，底部放今日总量
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("下载").font(.caption).foregroundColor(.secondary)
                        Text(formatSpeed(context.state.downloadSpeed))
                            .font(.headline)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("上传").font(.caption).foregroundColor(.secondary)
                        Text(context.state.showUpload ? formatSpeed(context.state.uploadSpeed) : "--")
                            .font(.headline)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text("今日 ↓ \(formatBytes(context.state.todayDownload))")
                        Spacer()
                        Text("今日 ↑ \(formatBytes(context.state.todayUpload))")
                    }
                    .font(.caption)
                    .foregroundColor(.secondary)
                }
            } compactLeading: {
                Text("↓\(formatSpeedShort(context.state.downloadSpeed))")
                    .font(.caption2)
            } compactTrailing: {
                Text(context.state.showUpload ? "↑\(formatSpeedShort(context.state.uploadSpeed))" : "")
                    .font(.caption2)
            } minimal: {
                Text("↓\(formatSpeedShort(context.state.downloadSpeed))")
                    .font(.caption2)
            }
        }
    }

    // MARK: - 显示换算（和主 App 的 NetworkMonitor.format* 保持一致）

    private func formatSpeed(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond < 1024 {
            return String(format: "%.0f B/s", bytesPerSecond)
        } else if bytesPerSecond < 1024 * 1024 {
            return String(format: "%.1f KB/s", bytesPerSecond / 1024)
        } else {
            return String(format: "%.2f MB/s", bytesPerSecond / (1024 * 1024))
        }
    }

    private func formatSpeedShort(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond < 1024 {
            return String(format: "%.0f", bytesPerSecond)
        } else if bytesPerSecond < 1024 * 1024 {
            return String(format: "%.0fK", bytesPerSecond / 1024)
        } else {
            return String(format: "%.1fM", bytesPerSecond / (1024 * 1024))
        }
    }

    private func formatBytes(_ bytes: Double) -> String {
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
}
