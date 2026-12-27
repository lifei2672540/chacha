import AVFoundation
import AVKit
import SwiftUI
import UIKit

/// 全屏竖屏播放层：不走 AVPlayerViewController。竖屏视频直填全屏，
/// 横屏视频自动改完整显示（不裁切），按视频实际尺寸在可播时决定。
struct PlayerLayerView: UIViewRepresentable {
    var player: AVPlayer?
    var gravity: AVLayerVideoGravity
    func makeUIView(context: Context) -> PlayerUIView { PlayerUIView() }
    func updateUIView(_ uiView: PlayerUIView, context: Context) {
        uiView.setPlayer(player)
        uiView.setGravity(gravity)
    }

    final class PlayerUIView: UIView {
        private let playerLayer = AVPlayerLayer()
        override init(frame: CGRect) {
            super.init(frame: frame)
            playerLayer.videoGravity = .resizeAspectFill
            self.layer.addSublayer(playerLayer)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layoutSubviews() {
            super.layoutSubviews()
            playerLayer.frame = bounds
        }
        func setPlayer(_ p: AVPlayer?) {
            playerLayer.player = p
            if p != nil { PiPManager.shared.register(layer: playerLayer) }
        }
        func setGravity(_ g: AVLayerVideoGravity) { playerLayer.videoGravity = g }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            // 全屏页退出后它的层离开窗口，画中画自动回退到首页那层。
            if window == nil { PiPManager.shared.unregister(layer: playerLayer) }
            else if playerLayer.player != nil { PiPManager.shared.register(layer: playerLayer) }
        }
    }
}

/// 转屏：全屏横屏视频时转到横屏，退出全屏时转回竖屏。
/// App 已在 Info.plist 声明支持横屏。
/// 优先用 iOS 16+ 的 requestGeometryUpdate（系统正规接口）；老办法 UIDevice.setValue
/// 在新系统上经常转不动，只当回退。
enum ScreenRotation {
    static func rotate(to orientation: UIInterfaceOrientation) {
        let mask: UIInterfaceOrientationMask = orientation.isLandscape ? .landscapeRight : .portrait
        if let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in
                rotateLegacy(to: orientation)
            }
            return
        }
        rotateLegacy(to: orientation)
    }

    private static func rotateLegacy(to orientation: UIInterfaceOrientation) {
        UIDevice.current.setValue(orientation.rawValue, forKey: "orientation")
        UIViewController.attemptRotationToDeviceOrientation()
    }
}

/// 画中画（1.2.19）：接现有自定义 AVPlayerLayer。维护一叠弱引用层，
/// 永远用最上面还挂在窗口里的那层建控制器；支持切后台自动小窗（canStart...AutomaticallyFromInline）。
/// 需 Info.plist 后台模式 audio（project.yml 已开）。
@MainActor
final class PiPManager: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    static let shared = PiPManager()
    @Published private(set) var isSupported = AVPictureInPictureController.isPictureInPictureSupported()
    private var layers: [WeakLayer] = []
    private var controller: AVPictureInPictureController?
    private weak var controllerLayer: AVPlayerLayer?

    private final class WeakLayer { weak var layer: AVPlayerLayer?; init(_ l: AVPlayerLayer) { layer = l } }

    func register(layer: AVPlayerLayer) {
        layers.removeAll { $0.layer == nil || $0.layer === layer }
        layers.append(WeakLayer(layer))
        refreshController()
    }
    func unregister(layer: AVPlayerLayer) {
        layers.removeAll { $0.layer == nil || $0.layer === layer }
        refreshController()
    }
    private func topLayer() -> AVPlayerLayer? {
        layers.last(where: { $0.layer?.superlayer != nil && $0.layer?.player != nil })?.layer
    }
    private func refreshController() {
        guard isSupported, let layer = topLayer() else { return }
        if controllerLayer === layer, controller != nil { return }
        controller = AVPictureInPictureController(playerLayer: layer)
        controller?.delegate = self
        if #available(iOS 14.2, *) {
            controller?.canStartPictureInPictureAutomaticallyFromInline = true
        }
        controllerLayer = layer
    }
    func start() {
        refreshController()
        guard let c = controller, c.isPictureInPicturePossible else { return }
        c.startPictureInPicture()
    }
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }
}

/// Feed 播放器：PY 解析 → AVPlayer，线路按顺序自动试，全部失败才报原因。
/// 看门狗 15 秒；播完回调 onEnded（Feed 切下一条）；进度每 10 秒存一次本机续播。
@MainActor
final class FeedPlayerModel: ObservableObject {
    @Published var player: AVPlayer?
    @Published var loading = false
    @Published var error: String?
    @Published var progress: Double = 0
    @Published var duration: Double = 0
    @Published var currentTime: Double = 0
    @Published var isPlaying = false
    @Published var gravity: AVLayerVideoGravity = .resizeAspectFill
    /// 视频是不是横屏（按实际尺寸定，全屏转屏就看它，不看 gravity）。
    @Published var isLandscape = false
    var onEnded: (() -> Void)?

    private var item: AVPlayerItem?
    private var statusObs: NSKeyValueObservation?
    private var endObs: NSObjectProtocol?
    private var timeObs: Any?
    private var watchdog: Task<Void, Never>?
    private var resolveTask: Task<Void, Never>?
    private var lastSave = Date.distantPast
    private var curEpId = ""
    private var curDrama: Drama?
    private var curSource: PySource?
    private var curLineIdx = 0
    private var curEpisode: DramaEpisode?
    private var savedRate: Float = 1
    /// 用户选的倍速（1.2.19）：UserDefaults 记住，切集/切剧保持；长按 2 倍速松手恢复到它。
    @Published var playbackRate: Float = {
        let r = UserDefaults.standard.float(forKey: "dramaPlaybackRate")
        return r > 0 ? r : 1
    }() {
        didSet { UserDefaults.standard.set(playbackRate, forKey: "dramaPlaybackRate") }
    }
    func setRate(_ r: Float) {
        playbackRate = r
        if let p = player, p.rate > 0 { p.rate = r }
    }
    private var ready = false

    func load(drama: Drama, lines: [DramaLine], lineIdx: Int, episode: DramaEpisode, source: PySource, resumeFrom: Double) {
        cleanup()
        guard !lines.isEmpty else {
            error = "该剧暂无播放线路"
            return
        }
        loading = true
        error = nil
        progress = 0
        duration = 0
        currentTime = 0
        isPlaying = false
        gravity = .resizeAspectFill
        isLandscape = false
        ready = false
        curEpId = episode.id
        curDrama = drama
        curSource = source
        curLineIdx = lineIdx
        curEpisode = episode
        resolveTask = Task { [weak self] in
            guard let self else { return }
            // 先试当前线路，之后按顺序试其余线路（不绕回，避免重复）
            let order = Array(lineIdx..<lines.count) + Array(0..<lineIdx)
            var lastErr = ""
            for li in order {
                if Task.isCancelled { return }
                let line = lines[li]
                do {
                    let (parse, url, headers) = try await PyAPI.play(source: source, flag: line.label, playId: episode.url)
                    if parse != 0 { lastErr = "线路 \(line.label.isEmpty ? "线路\(li + 1)" : line.label) 需解析服务"; continue }
                    if url.isEmpty { lastErr = "线路未返回地址"; continue }
                    guard let u = URL(string: url) else { lastErr = "地址无效"; continue }
                    self.buildItem(url: u, headers: headers, resumeFrom: resumeFrom)
                    return
                } catch {
                    lastErr = "\(error)"
                }
            }
            self.loading = false
            self.error = "所有线路都播不了：" + lastErr
            ErrorLog.append("播放失败 \(drama.name) 第\(episode.index + 1)集 \(lastErr)")
        }
    }

    private func buildItem(url: URL, headers: [String: String], resumeFrom: Double) {
        // 后台/画中画续播需要 playback 音频会话（静音键下也有声，视频 App 常规做法）。
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let asset = AVURLAsset(url: url, options: headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let it = AVPlayerItem(asset: asset)
        item = it
        let p = AVPlayer(playerItem: it)
        player = p
        statusObs = it.observe(\.status, options: [.new]) { [weak self] it, _ in
            Task { @MainActor in self?.handleStatus(it, resumeFrom: resumeFrom) }
        }
        endObs = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: it, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleEnded() }
        }
        timeObs = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor in self?.tick(time: time) }
        }
        watchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard let self, !Task.isCancelled, !self.ready else { return }
            self.loading = false
            self.error = "加载超时 15s"
            self.player?.pause()
            self.isPlaying = false
        }
    }

    private func handleStatus(_ it: AVPlayerItem, resumeFrom: Double) {
        guard it == item else { return }
        switch it.status {
        case .readyToPlay:
            ready = true
            watchdog?.cancel()
            loading = false
            // 按视频实际尺寸定显示方式：竖屏直填，横屏完整显示不裁切
            let size = it.presentationSize
            if size.width > 0, size.height > 0 {
                gravity = size.height >= size.width ? .resizeAspectFill : .resizeAspect
                isLandscape = size.width > size.height
            }
            if resumeFrom > 5,
               let dur = player?.currentItem?.duration.seconds, dur.isFinite,
               resumeFrom < dur - 10 {
                player?.seek(to: CMTime(seconds: resumeFrom, preferredTimescale: 600))
            }
            player?.play()
            player?.rate = playbackRate
            isPlaying = true
        case .failed:
            loading = false
            error = "播放器失败：" + (it.error?.localizedDescription ?? "未知错误")
        default:
            break
        }
    }

    private func tick(time: CMTime) {
        guard let it = player?.currentItem else { return }
        let dur = it.duration.seconds
        let cur = time.seconds
        if dur.isFinite && dur > 0 {
            progress = min(max(cur / dur, 0), 1)
            duration = dur
            currentTime = cur
        }
        isPlaying = (player?.rate ?? 0) > 0
        if Date().timeIntervalSince(lastSave) >= 10 {
            lastSave = Date()
            Store.shared.saveProgress(epId: curEpId, time: cur)
            if let d = curDrama, let e = curEpisode {
                Store.shared.saveResume(drama: d, lineIdx: curLineIdx, episode: e, time: cur, duration: duration)
            }
        }
    }

    /// 快进/快退：拖动或点按进度条跳到指定位置；暂停时跳完仍暂停，播放中跳完继续播。
    func seek(to fraction: Double) {
        guard let p = player, let it = p.currentItem else { return }
        let dur = it.duration.seconds
        guard dur.isFinite && dur > 0 else { return }
        let f = min(max(fraction, 0), 1)
        let t = f * dur
        progress = f
        currentTime = t
        p.seek(to: CMTime(seconds: t, preferredTimescale: 600),
               toleranceBefore: .zero, toleranceAfter: .zero)
        Store.shared.saveProgress(epId: curEpId, time: t)
        if let d = curDrama, let e = curEpisode {
            Store.shared.saveResume(drama: d, lineIdx: curLineIdx, episode: e, time: t, duration: duration)
        }
    }

    /// 双击左右快进/快退固定秒数（到头或到尾就停住，不循环）。
    func seekBy(seconds: Double) {
        guard let p = player, let it = p.currentItem else { return }
        let dur = it.duration.seconds
        guard dur.isFinite && dur > 0 else { return }
        let t = min(max(p.currentTime().seconds + seconds, 0), dur)
        progress = t / dur
        currentTime = t
        p.seek(to: CMTime(seconds: t, preferredTimescale: 600),
               toleranceBefore: .zero, toleranceAfter: .zero)
        Store.shared.saveProgress(epId: curEpId, time: t)
        if let d = curDrama, let e = curEpisode {
            Store.shared.saveResume(drama: d, lineIdx: curLineIdx, episode: e, time: t, duration: duration)
        }
    }

    /// 长按 2 倍速：按住时记下当前速率（暂停就是 0），松开恢复原速率。
    func startFastForward() {
        guard let p = player else { return }
        savedRate = p.rate
        p.rate = 2
        isPlaying = true
    }
    func stopFastForward() {
        guard let p = player else { return }
        // 原来在播就恢复到用户选的倍速；原来暂停就回到暂停。
        p.rate = savedRate > 0 ? playbackRate : 0
        isPlaying = savedRate > 0
    }

    private func handleEnded() {
        isPlaying = false
        onEnded?()
    }

    func togglePlay() {
        guard let p = player else { return }
        if p.rate > 0 {
            p.pause()
            isPlaying = false
        } else {
            p.play()
            p.rate = playbackRate
            isPlaying = true
        }
    }

    func cleanup() {
        resolveTask?.cancel()
        resolveTask = nil
        watchdog?.cancel()
        watchdog = nil
        statusObs?.invalidate()
        statusObs = nil
        if let o = endObs {
            NotificationCenter.default.removeObserver(o)
            endObs = nil
        }
        if let t = timeObs {
            player?.removeTimeObserver(t)
            timeObs = nil
        }
        if !curEpId.isEmpty, let cur = player?.currentTime().seconds, cur > 0 {
            Store.shared.saveProgress(epId: curEpId, time: cur)
            if let d = curDrama, let e = curEpisode {
                Store.shared.saveResume(drama: d, lineIdx: curLineIdx, episode: e, time: cur, duration: duration)
            }
        }
        player?.pause()
        player = nil
        item = nil
        ready = false
        curDrama = nil
        curSource = nil
        curEpisode = nil
    }
}
