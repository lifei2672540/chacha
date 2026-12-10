import NetworkExtension

// 第一阶段空壳：能编译、能装进包、能被系统加载，但不建隧道、不走流量。
// 第二阶段在这里接 Go 引擎：建 NEPacketTunnelNetworkSettings、
// 把 tun fd 交给 Engine.SetTunFD、再调 Engine.Connect。
class PacketTunnelProvider: NEPacketTunnelProvider {
    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        NSLog("[XehnTunnel] startTunnel (phase-1 skeleton, no traffic)")
        completionHandler(nil)
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        NSLog("[XehnTunnel] stopTunnel")
        completionHandler()
    }
}
