import Foundation

/// 网速测试：下载/上传走 Cloudflare 测速端点，延迟用小请求测。15 秒超时。
final class SpeedTest: ObservableObject {
    @Published var isTesting = false
    @Published var statusText = "准备就绪"
    @Published var currentSpeedMbps: Double = 0  // 测速进行中的瞬时速度
    @Published var downloadMbps: Double = 0
    @Published var uploadMbps: Double = 0
    @Published var latencyMs: Double = 0
    @Published var publicIP: String = "--"

    private let downURL = URL(string: "https://speed.cloudflare.com/__down?bytes=25000000")!
    private let upURL = URL(string: "https://speed.cloudflare.com/__up")!
    private let pingURL = URL(string: "https://speed.cloudflare.com/__down?bytes=0")!
    private let metaURL = URL(string: "https://speed.cloudflare.com/meta")!

    func run() {
        guard !isTesting else { return }
        isTesting = true
        downloadMbps = 0
        uploadMbps = 0
        latencyMs = 0
        currentSpeedMbps = 0
        Task {
            await runAll()
            await MainActor.run { self.isTesting = false }
        }
    }

    private func runAll() async {
        await MainActor.run { self.statusText = "正在测延迟…" }
        latencyMs = await testLatency()
        publicIP = await fetchPublicIP()
        await MainActor.run { self.statusText = "正在测下载…" }
        let down = await testDownload()
        await MainActor.run {
            self.downloadMbps = down
            self.currentSpeedMbps = down
            self.statusText = "正在测上传…"
        }
        let up = await testUpload()
        await MainActor.run {
            self.uploadMbps = up
            self.currentSpeedMbps = 0
            self.statusText = "测速完成"
        }
    }

    // MARK: - 延迟（3 次小请求取最小值）

    private func testLatency() async -> Double {
        var samples: [Double] = []
        for _ in 0..<3 {
            let start = Date()
            do {
                let (_, response) = try await URLSession.shared.data(from: pingURL)
                if (response as? HTTPURLResponse)?.statusCode == 200 {
                    samples.append(Date().timeIntervalSince(start) * 1000)
                }
            } catch {
                // 单次失败就跳过，不中断整个测试
            }
        }
        return samples.min() ?? 0
    }

    // MARK: - 下载（25MB，delegate 记字节数，实时推瞬时速度）

    private func testDownload() async -> Double {
        let session = SpeedTestSession()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 15
        let urlSession = URLSession(configuration: config, delegate: session, delegateQueue: nil)
        let start = Date()
        var totalBytes = 0
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            session.onProgress = { received, _ in
                totalBytes = received
                let elapsed = Date().timeIntervalSince(start)
                if elapsed > 0 {
                    let mbps = Double(received) * 8 / elapsed / 1_000_000
                    Task { @MainActor in self.currentSpeedMbps = mbps }
                }
            }
            session.onFinish = { _ in continuation.resume() }
            urlSession.dataTask(with: downURL).resume()
        }
        urlSession.invalidateAndCancel()
        let elapsed = Date().timeIntervalSince(start)
        guard elapsed > 0 else { return 0 }
        return Double(totalBytes) * 8 / elapsed / 1_000_000
    }

    // MARK: - 上传（POST 10MB，delegate 记已发字节）

    private func testUpload() async -> Double {
        let session = SpeedTestSession()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 15
        let urlSession = URLSession(configuration: config, delegate: session, delegateQueue: nil)
        var request = URLRequest(url: upURL)
        request.httpMethod = "POST"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let body = Data(count: 10_000_000)
        let start = Date()
        var totalSent: Int64 = 0
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            session.onUploadProgress = { sent, _ in
                totalSent = sent
                let elapsed = Date().timeIntervalSince(start)
                if elapsed > 0 {
                    let mbps = Double(sent) * 8 / elapsed / 1_000_000
                    Task { @MainActor in self.currentSpeedMbps = mbps }
                }
            }
            session.onFinish = { _ in continuation.resume() }
            urlSession.uploadTask(with: request, from: body).resume()
        }
        urlSession.invalidateAndCancel()
        let elapsed = Date().timeIntervalSince(start)
        guard elapsed > 0 else { return 0 }
        return Double(totalSent) * 8 / elapsed / 1_000_000
    }

    // MARK: - 公网 IP（Cloudflare meta 接口）

    private func fetchPublicIP() async -> String {
        do {
            let (data, _) = try await URLSession.shared.data(from: metaURL)
            let text = String(decoding: data, as: UTF8.self)
            for line in text.split(separator: "\n") {
                if line.hasPrefix("ip=") {
                    return String(line.dropFirst(3))
                }
            }
        } catch {
            // 拿不到就留 "--"，不影响测速
        }
        return "--"
    }
}

/// 测速用的 URLSession delegate：下载记收到的字节，上传记已发的字节。
private final class SpeedTestSession: NSObject, URLSessionDataDelegate {
    var onProgress: ((Int, TimeInterval) -> Void)?
    var onUploadProgress: ((Int64, Int64) -> Void)?
    var onFinish: ((Error?) -> Void)?

    private let startTime = Date()
    private var downloaded = 0

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        downloaded += data.count
        onProgress?(downloaded, Date().timeIntervalSince(startTime))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        onUploadProgress?(totalBytesSent, totalBytesExpectedToSend)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        onFinish?(error)
    }
}
