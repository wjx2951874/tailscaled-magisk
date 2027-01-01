# Demu Tailscaled

在已 root 的 Android 设备上常驻一个 `tailscaled`，**不占用系统 VPN 通道**，可以和 Clash 一类的代理 App 共存。

> 非官方项目。与 Tailscale Inc. 无隶属关系，只是打包了它的开源客户端。

## 它和同类模块的区别

| | 本项目 | 常见老模块 |
|---|---|---|
| 跟随上游 | GitHub Actions 每 6 小时检查一次上游 release，有新稳定版自动交叉编译、发版，手机端自动更新 | 二进制常年停在旧版本 |
| 掉线自愈 | 心跳看护，进程没了重拉，出口线路变了按新线路重启 | 无 |
| 卸载 | 保留节点身份，重装不用重新登录 | 常见直接 `rm -rf` 把身份删掉 |
| VPN 通道 | 不申请 VpnService，系统 VPN 留给别的 App | 部分实现会抢占 |

## 环境要求

- 已 root：**KernelSU** 或 **Magisk**
- Android 12 及以上（未在更低版本验证）
- 已实测机型：**REDMI Note 12 Turbo / HyperOS + KernelSU**
  其他 ROM 未验证，若 `tun` 形态有问题请按下面的回退方式处理

## 安装

把 release 里的 zip 用 KernelSU/Magisk 管理器安装，或命令行：

```sh
su -c 'ksud module install /sdcard/Download/demu-tailscaled.zip'
```

安装后**重启一次**才生效（KernelSU/Magisk 都是先放进 `modules_update`，重启才挂载）。

重启后登录一次：

```sh
su -c '/data/adb/tailscale/bin/tailscale --socket=/data/adb/tailscale/tailscaled.sock login'
```

它会打印一个 `https://login.tailscale.com/a/...` 链接，浏览器打开授权即可。之后身份存在 `tailscaled.state` 里，不会再问。

## 两种运行形态

默认是 `userspace`，最稳。

- **userspace**：只在本机开一个 SOCKS5（`127.0.0.1:1055`），不建网卡、不碰路由。
  缺点是需要用它的 App 支持填代理，例如浏览器、curl。
- **tun**：建内核网卡 `tailscale0`，所有 App 流量自动进隧道，免配置。
  缺点是在部分 ROM 上 `tailscaled` 自身出站会被系统丢弃（连接带特殊标记），
  本模块用本机中继 `demuproxy` 绕开；但如果隧道最终没连上，全机流量会被吸进死隧道。

切换方式（改完执行一次 `start.sh` 或重启手机）：

```sh
su -c 'echo tun > /data/adb/tailscale/mode'          # 切 tun
su -c 'echo userspace > /data/adb/tailscale/mode'    # 切回 userspace
```

**安全阀**：切到 `tun` 后，模块会在 45 秒内检查是否拿到 `100.x` 地址，没拿到就自动退回
`userspace` 并重启，不会让你一直断网。

## 让别的设备访问手机上的端口

`tun` 形态下，本机监听 `0.0.0.0:<端口>` 的服务，同 tailnet 的其他设备可直接访问
`http://<本机 tailnet IP>:<端口>`。注意监听地址不能是 `127.0.0.1`，那只有本机能连。

节点名默认取系统 hostname，可能显示成 `localhost-0`。改名：

```sh
su -c '/data/adb/tailscale/bin/tailscale --socket=/data/adb/tailscale/tailscaled.sock set --hostname=my-phone-module'
```

节点名只能用小写字母、数字和连字符。

## 排障

日志在 `/data/adb/tailscale/tailscaled.log`，自动更新日志也在同一份里。

| 现象 | 先看这里 |
|---|---|
| 装了没反应 | 是否重启过；`ls /data/adb/modules/demu_tailscaled` 是否存在 |
| 连不上、一直 retry | 日志里搜 `unreachable`（路由问题）或 `deadline`（连接超时） |
| 手机上不了网 | `cat /data/adb/tailscale/mode`，若是 `tun` 先切回 `userspace` |
| 找不到服务名或 IP | `tailscale status`，确认已登录、节点在线 |

一条命令导出诊断信息（贴给维护者时用）：

```sh
su -c 'D=/data/adb/tailscale; echo "[模式]$(cat $D/mode)"; echo "[pid]$(pidof tailscaled)"; ip -4 addr show tailscale0 2>/dev/null | grep inet; netstat -ltn 2>/dev/null | grep -E "1055|7899"; tail -20 $D/tailscaled.log'
```

## 卸载

正常卸载会**保留** `/data/adb/tailscale`，节点身份和登录状态不丢，重装继续用。

想彻底清掉（会丢身份，需要重新登录）：

```sh
su -c 'rm -rf /data/adb/tailscale'
```

## 文件说明

| 路径 | 作用 |
|---|---|
| `/data/adb/tailscale/bin/tailscaled` | 守护进程本体 |
| `/data/adb/tailscale/bin/tailscale` | 命令行 |
| `/data/adb/tailscale/bin/demuproxy` | tun 形态下的本机出网中继（仅监听 127.0.0.1） |
| `/data/adb/tailscale/bin/demudns` | 安卓没有 `/etc/resolv.conf` 时的 DNS 转发器 |
| `/data/adb/tailscale/bin/tsupdater` | 自动更新 |
| `/data/adb/tailscale/tailscaled.state` | 节点身份，别删 |

## 许可

本项目代码 MIT，见 `LICENSE`。
分发的 `tailscaled`/`tailscale` 源自 Tailscale Inc. 的 BSD-3-Clause 开源项目，声明与原文见 `LICENSES/`。
构建方式见 `.github/workflows/build-release.yml`。
