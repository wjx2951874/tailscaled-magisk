# Demu Tailscaled（Magisk 模块）

在已 root 的 Android 上让 `tailscaled` 以 root 守护进程方式常驻，**直接占用内核 TUN**，
不注册 VpnService，因此**不占用系统唯一的 VPN 通道**——Clash、别的 VPN、热点能同时用。

内置自动更新：**每 6 小时**对照上游 Tailscale，有新稳定版就自己换上。

## 相对 anasfanani/magisk-tailscaled 改了什么

| 问题 | 上一代 | 本版 |
| --- | --- | --- |
| 启动失败无提示 | `start.sh` 把输出全扔 `/dev/null` | 全量写 `/data/adb/tailscale/tailscaled.log` |
| 手工建模块目录不挂载 | —— | 正规 zip，走 `magisk --install-module` |
| 没有 `/dev/net/tun` | 未处理，起来就崩 | `post-fs-data.sh` + `start.sh` 两处 `mknod` |
| 进程挂了不自恢复 | 无守护 | 60 秒心跳重拉，连续 5 次退避 5 分钟 |
| 卸载 `rm -rf` 掉节点身份 | 踩过 | 卸载只 `pkill`，state 永久保留 |
| 安装时现下 GitHub 二进制 | 国内卡 0% | 二进制打进 zip，不联网装 |
| 上游长期不更新 | 停在 v2.0.0.1 | 云端 CI 每 6 小时跟版 + 手机端每 6 小时自更新 |


## 一条命令装好

在 Termux 里整段粘贴（heredoc，不用管引号转义）：

```sh
su -c 'sh -s' <<'SCRIPT'
<把仓库里的 onekey.sh 整段粘进来>
SCRIPT
```

或者下载 onekey.sh 到手机后：`su -c 'sh /sdcard/Download/onekey.sh'`。

脚本五步：备份节点身份 → 下载（curl / Magisk busybox wget 自动挑）→ sha256 校验 →
清掉旧的开源模块（不碰 `/data/adb/tailscale`）→ 安装并立刻试跑一次。

当前包 sha256：`4a2a15fe81d4444f0052d1d322750487a0a4972e377d740b91f91fca2078dcaa`，20910412 字节。

## 自动更新是怎么闭环的

```
GitHub Actions（每 6 小时）
  查 tailscale/tailscale 的 releases.atom → 拿最新稳定 tag
  该 tag 没发过 → 交叉编译 linux/arm64 → 发布 release（tailscaled / tailscale / SHA256SUMS）
        ↓
手机端 tsupdater（每 6 小时）
  查最新 tag → 跟本地 /data/adb/tailscale/version 比对
  有新版 → 下载（直连失败自动切 3 个镜像）→ sha256 校验 → 原子替换 → 重启守护
```

- 手动更新一次：`su -c '/data/adb/tailscale/bin/tsupdater -force'`
- 只看有没有新版：`su -c '/data/adb/tailscale/bin/tsupdater -check'`
- 更新日志：`/data/adb/tailscale/update.log`

tsupdater 是自己写的 Go 静态二进制，只用标准库，不依赖 curl / wget（Android 系统里通常没有这两个）。

## 目录

```
module.prop            模块信息
customize.sh           安装：三个二进制落地 /data/adb/tailscale/bin，写 version，建软链
post-fs-data.sh        开机早期：造 /dev/net/tun，铺 socket 软链
start.sh               拉起 tailscaled（幂等，开机/手动/更新后都走它）
service.sh             开机后期：等 boot_completed → start.sh → 心跳 + 定时更新
uninstall.sh           卸载：只 pkill，不删 state
updater/               tsupdater 源码（Go，仅标准库）
.github/workflows/     上游发新版就自动编译发布
bin/                   打包时放入的 arm64 静态二进制
```

## 安装

```sh
su -c "magisk --install-module /sdcard/Download/demu-tailscaled-v1.106.8.zip"
# 或 Magisk App → 模块 → 从本地安装
```

重启后：

```sh
su -c "tailscale status"     # 已软链到 /system/bin，不用敲全路径
su -c "tailscale up"         # 只有没有旧 state 时才需要，会打印登录链接
```

## 排查

```sh
su -c "cat /data/adb/tailscale/tailscaled.log"
su -c "cat /data/adb/tailscale/update.log"
su -c "ps -A | grep tailscaled"
su -c "ip -4 addr show tailscale0"
```

## 注意

- DNS 由 netd 管，tailscaled 写 `/etc/resolv.conf` 无效。想要安静一点就登录后执行一次
  `tailscale set --accept-dns=false`（这是客户端偏好，不是守护进程参数，写进 `start.sh` 会直接启动失败）。
- 节点身份在 `/data/adb/tailscale/tailscaled.state`，删掉等于退网。
- 内核被裁掉 TUN 时（日志报 `operation not permitted` / `no such device`），
  把 `start.sh` 里的 `--tun=tailscale0` 换成 `--tun=userspace-networking`，走本地 SOCKS5 `127.0.0.1:1055`。

## 为什么要自带 /etc/resolv.conf（v5 新增）

安卓的域名解析由 netd 管，系统里**没有** `/etc/resolv.conf` 这个文件。而 Go 写的程序（`tailscaled`、`tsupdater`）解析域名只认它，缺了就会退到 `127.0.0.1:53`，直接被拒：

```
failed to resolve "controlplane.tailscale.com": ... connection refused
"You are logged out. The last login error was: fetch control key ..."
```

表现就是：进程在跑、`tailscaled0` 却没地址、永远未登录。模块现在把 `system/etc/resolv.conf` 带进 zip，开机时由 Magisk/KernelSU 的 overlay 铺到 `/etc/resolv.conf`（只影响 Go 程序，安卓自身与所有 App 的 DNS 走 netd，不受影响）。`start.sh` 里还有一层兜底：文件不存在就现场写一次，并在日志里打印 `=== DNS 上游：N 个 ===` 便于自检。

另外 `start.sh` 现在会 `export HOME=/data/adb/tailscale`，避免 tailscaled 往只读的 `/.cache` 写日志缓存。

## v6：为什么改成自带 DNS 转发器（demudns）

v5 试过用模块的 `system/etc/resolv.conf` 让 overlay 铺到 `/etc/resolv.conf`，实测在部分 KernelSU + HyperOS 组合上**不生效**（文件在模块目录里躺着，`/etc/resolv.conf` 依旧不存在），而且根分区只读，脚本也写不进去。

于是换了个不依赖系统文件的办法：Go 在没有 `/etc/resolv.conf` 时会把查询发到 `127.0.0.1:53`（`net/dnsconfig.go` 的 `defaultNS`）。模块现在自带 `bin/demudns`——一个几十行的静态 Go 程序，占住 `127.0.0.1:53` 和 `[::1]:53`，把查询转给 223.5.5.5 / 119.29.29.29 / 114.114.114.114。

好处是：`tailscaled` 和 `tsupdater` 都是 Go 程序，全自动受益；不写任何系统文件；不影响安卓自身和 App 的 DNS（它们走 netd）。`start.sh` 开机拉起它，`service.sh` 心跳每 60 秒补一次，`uninstall.sh` 里一并 pkill。

自检日志里现在能看到 `=== DNS：resolv.conf 0 个上游，demudns 在跑 ===` 这一行。

## v7：CA 根证书 + 屏蔽 IPv6

真机上接着冒出两个错：

1. `dial tcp [2606:b740:49::103]:443: connect: network is unreachable` —— DNS 现在通了，但返回了 IPv6，程序优先去拨，移动网络没 IPv6 通路。→ `demudns` 加了 `-noaaaa`（默认开），对 AAAA 查询直接回空答案，只让程序走 IPv4。
2. `tls: failed to verify certificate: x509: certificate signed by unknown authority` —— 安卓的 Go 程序读不到系统根证书。→ 模块自带 `cacert.pem`（Mozilla 干净版，已剔除构建机出口代理的私有 CA），安装时落到 `/data/adb/tailscale/cacert.pem`，`start.sh` 与 `service.sh` 都用 `SSL_CERT_FILE` 指过去。

## v8：让 tailscaled 只走本机代理端口

国内直连 `controlplane.tailscale.com` 会被 DNS 污染（解析到 `192.200.0.x` 这类假地址，且每次还变）并被阻断，而手机上其他 App 能上网是因为走了 Clash 的 VPN。

所以 `start.sh` 现在会自动探测本机代理端口（常见 7890/7891/7897/7893/2080 的 HTTP 口，以及 1080/10809 的 SOCKS 口），探测方式是用 curl 通过该端口访问控制服务器，返回 2xx/3xx/4xx 即认定可用，结果写进 `/data/adb/tailscale/proxy.conf`，之后每次开机直接复用。找到后给 tailscaled 设 `HTTPS_PROXY`/`HTTP_PROXY`/`ALL_PROXY`——它只连本机端口，域名由 Clash 那边解析出海，**系统 VPN 通道完全不占**。

代理没探到时，回落到 demudns + 直连（会失败，但日志里 `代理：没探到` 一行能一眼看出原因）。
