# 第三方组件声明

本模块分发的 `bin/tailscaled` 与 `bin/tailscale` 由 Tailscale Inc. 的开源项目编译而来：

- 项目：https://github.com/tailscale/tailscale
- 版本：见 `module.prop` 的 version 字段（形如 v1.106.8）
- 许可证：BSD 3-Clause，原文见同目录 `tailscale-BSD-3-Clause.txt`
- 是否修改：仅使用官方源码交叉编译，未修改 Go 源码；构建方式见仓库 `.github/workflows/build-release.yml`

本模块**不是** Tailscale Inc. 的官方产品，与其无隶属关系。"Tailscale" 为其各自权利人的商标，
此处仅用于客观说明所包含的软件来源。

其余部分（脚本、`demuproxy`、`tsupdater`、`demudns`）为本项目原创，按仓库根目录 `LICENSE`（MIT）授权。
