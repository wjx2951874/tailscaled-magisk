# Demu Tailscaled（Magisk 模块）

在已 root 的 Android 上让 `tailscaled` 以 root 守护进程方式常驻，**直接占用内核 TUN**，
不注册 VpnService，因此**不占用系统唯一的 VPN 通道**——Clash、别的 VPN、热点都能同时用。

## 和前一代方案的区别

| 问题 | 上一版（anasfanani/magisk-tailscaled 手改） | 本版 |
| --- | --- | --- |
| 启动失败时无任何提示 | `start.sh` 把 stdout/stderr 全扔 `/dev/null` | 全量写进 `/data/adb/tailscale/tailscaled.log` |
| 手工在 `/data/adb/modules` 建目录，重启不挂载 | —— | 走 `magisk --install-module` / Magisk App 正规安装 |
| 没有 `/dev/net/tun` | 未处理，tailscaled 起来就崩 | `post-fs-data.sh` 里 `mknod /dev/net/tun c 10 200` |
| 进程挂了不会自恢复 | 无守护 | `service.sh` 内置 60s 心跳，掉线自动重拉（连续 5 次退避 5 分钟） |
| `uninstall.sh` 会 `rm -rf /data/adb/tailscale`，节点身份一起没 | 踩过 | 卸载只停进程，节点身份永久保留 |
| 命令要敲全路径 | —— | `/system/bin/tailscale`、`/system/bin/tailscaled` 软链 |

## 目录

```
module.prop            模块信息
customize.sh           安装：二进制落到 /data/adb/tailscale/bin，建软链
post-fs-data.sh        开机早期：造 /dev/net/tun，铺 socket 软链
service.sh             开机后期：拉起 tailscaled + 日志 + 守护线程
uninstall.sh           卸载：只 pkill，不删 state
bin/tailscale          v1.106.8 linux/arm64 静态编译
bin/tailscaled
```

## 安装

```sh
# 手机已 root（Magisk）
adb push demu-tailscaled-v1.106.8.zip /sdcard/Download/
su -c "magisk --install-module /sdcard/Download/demu-tailscaled-v1.106.8.zip"
# 或在 Magisk App → 模块 → 从本地安装
```

重启后：

```sh
su -c "tailscale status"
su -c "tailscale up"          # 只有没有旧 state 时才需要，会打印登录链接
```

## 排查

```sh
su -c "cat /data/adb/tailscale/tailscaled.log"
su -c "ps -A | grep tailscaled"
su -c "ip -4 addr show tailscale0"
```

日志里出现 `wgengine.NewUserspaceEngine` 之后的报错基本就是真实原因（TUN 权限、state 损坏等）。

## 手动起停

```sh
su -c "pkill -f /data/adb/tailscale/bin/tailscaled"          # 停
su -c "/data/adb/modules/demu_tailscaled/service.sh"          # 起（等同开机流程）
```

## 注意

- 默认 `--accept-dns=false`：Android 的 DNS 由 netd 管，tailscaled 写 `/etc/resolv.conf` 无效，
  开了反而徒增报错。要用 MagicDNS 主机名就改成 `true` 并自行处理解析。
- 节点身份在 `/data/adb/tailscale/tailscaled.state`，删掉等于退网，需要重新登录。
