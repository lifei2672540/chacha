# 第三方许可

本项目分发时必须遵守 GPL-3.0：Go 引擎链接了以下两个 GPL-3.0 组件，
源码随仓库公开，不删许可证声明。

## 引擎（上游源码，CI 里按钉死提交拉取）

- 上游仓库：https://github.com/hezhanleiok/xehn ，分支 `xehn-android`
- 钉死提交：`4cee625229c9cc084b2cd77a97c191260e8421f0`（版本 0.2.37）
- 引擎模块：`github.com/xhwarp/android-engine`

## GPL-3.0 组件（经 Go 依赖链接进引擎）

| 组件 | 许可证 | 位置 |
| --- | --- | --- |
| psiphon-tunnel-core | GPL-3.0 | Go 依赖（见 `engine/go.mod`） |
| mihomo（openvpn 客户端等） | GPL-3.0 | `engine/third_party/mihomo/`（本地副本，README 说明改动） |

## 其他依赖（随上游）

| 组件 | 许可证 | 位置 |
| --- | --- | --- |
| amneziawg-go / wireguard-go | MIT | Go 依赖 |
| gVisor | Apache-2.0 | Go 依赖 |
| qpack | MIT | `engine/third_party/qpack/`（含 LICENSE.md） |
| tailscale-netlink | BSD-3-Clause | `engine/third_party/tailscale-netlink/`（含 LICENSE） |

`engine/third_party/` 下每份本地源码副本都带有说明其改动原因的 README，
随源码一同分发。
