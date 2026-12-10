# XehnIOS

xehn 安卓版（WARP / Psiphon / VPN Gate）的 iOS 移植。Go 引擎复用上游，
界面与系统 VPN 走原生 Swift + NetworkExtension。

- 上游：https://github.com/hezhanleiok/xehn ，分支 `xehn-android`，版本 0.2.37
- 引擎钉死提交：`4cee625229c9cc084b2cd77a97c191260e8421f0`
- 引擎 Go 版本：1.26.3（Psiphon 的 psiphon-tls 用反射校验 `crypto/tls` 字段布局，
  Go 1.27 会 panic，所以绝对不能用 1.27）
- iOS App：0.1.0（build 1），iOS 16.0+，iPhone / iPad 通用
- Bundle ID：主 App `com.xehn.ios`，隧道扩展 `com.xehn.ios.tunnel`

## 当前阶段：第一阶段（骨架）

- Go 引擎经 `gomobile bind -target=ios` 出 `Engine.xcframework`（CI 里现做，不入库）。
- 主 App 只有占位界面，隧道扩展是空壳，不建隧道、不走流量。
- 目标只是验证：引擎能绑过、工程能编过、未签名 IPA 里 `.appex`、
  entitlements 引用、arm64 二进制都对。

## 签名（用户自己做）

未签名 IPA 不能直接装。用户用自己的付费开发者证书签名。签之前必须先在
Apple 开发者后台给 `com.xehn.ios` 和 `com.xehn.ios.tunnel` 两个 App ID
都打开 NetworkExtension 能力，否则签名那步会失败。
未签名 IPA 里装不进 entitlements，真正生效的是签名时用的 provisioning profile。

## 第二阶段（未做）

隧道扩展里接 Go 引擎：建 `NEPacketTunnelNetworkSettings`、把 tun fd 交给
`Engine.SetTunFD`、再调 `Engine.Connect`；按安卓版做 SwiftUI 首页 / 设置 /
节点选择 / 日志。还要试 `-tags=with_gvisor` 对 mihomo 的 tun 有没有影响
（第一阶段绑定没带这个 tag，只求编过）。

## 许可

引擎链接了 psiphon-tunnel-core 与 mihomo，都是 GPL-3.0，源码随仓库公开，
见 THIRD-PARTY-LICENSES.md。个人自用没问题。
