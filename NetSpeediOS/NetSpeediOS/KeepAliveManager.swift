import AVFoundation
import Foundation

/// 静音音频保活：App 退后台后，iOS 很快会挂起进程、定时器停掉，灵动岛数字就不动了。
/// 办法是占住 audio 后台模式（Info.plist 里 UIBackgroundModes 含 audio），
/// 用 AVAudioEngine 循环播一段静音 PCM，让系统认为 App 一直在放音频，
/// 进程就不挂起，NetworkMonitor 的每秒采样和灵动岛更新就能一直在后台跑。
final class KeepAliveManager {
    static let shared = KeepAliveManager()

    private(set) var isRunning = false
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?

    var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: "netspeed.keepAliveOn") == nil { return true }
            return UserDefaults.standard.bool(forKey: "netspeed.keepAliveOn")
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "netspeed.keepAliveOn")
            if newValue {
                start()
            } else {
                stop()
            }
        }
    }

    private init() {
        // 被电话/其他音频打断后，恢复时继续播静音
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: nil)
    }

    func start() {
        guard !isRunning else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            // mixWithOthers：不抢别的 App 的声音，静音本来也听不见
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            print("音频会话启动失败：\(error)")
            return
        }
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1) else {
            return
        }
        engine.connect(player, to: engine.mainMixerNode, format: format)
        // 0.5 秒静音缓冲，循环播放
        let frameCount = AVAudioFrameCount(44100 * 0.5)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            return
        }
        buffer.frameLength = frameCount
        // 显式清零，确保是静音（刚分配的缓冲不保证全 0）
        if let channelData = buffer.floatChannelData {
            for ch in 0..<Int(format.channelCount) {
                memset(channelData[ch], 0, Int(frameCount) * MemoryLayout<Float>.size)
            }
        }
        player.scheduleBuffer(buffer, at: nil, options: .loops, completionHandler: nil)
        do {
            try engine.start()
            player.play()
            self.engine = engine
            self.playerNode = player
            isRunning = true
        } catch {
            print("音频引擎启动失败：\(error)")
        }
    }

    func stop() {
        playerNode?.stop()
        engine?.stop()
        engine = nil
        playerNode = nil
        try? AVAudioSession.sharedInstance().setActive(false)
        isRunning = false
    }

    @objc private func handleInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let typeValue = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
            return
        }
        if type == .ended {
            // 打断结束：恢复播放
            if isEnabled {
                isRunning = false
                engine = nil
                playerNode = nil
                start()
            }
        }
    }
}
