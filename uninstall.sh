#!/system/bin/sh
# 卸载：只停进程，绝不删 /data/adb/tailscale
# 那里面有 tailscaled.state（节点身份），删了就得重新登录一次，
# 而原版 uninstall.sh 的 `rm -rf /data/adb/tailscale` 正是当时踩过的坑。
pkill -f /data/adb/tailscale/bin/tailscaled 2>/dev/null
pkill -f /data/adb/tailscale/bin/demudns 2>/dev/null
exit 0
