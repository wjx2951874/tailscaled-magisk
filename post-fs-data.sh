#!/system/bin/sh
# post-fs-data 阶段（开机很早，/data 已挂载、/dev 还没被后到的服务改动）
# 只做两件必须早期完成的事：

DATA_DIR=/data/adb/tailscale
SOCK=$DATA_DIR/tailscaled.sock

# 1) TUN 字符设备。Android 默认没有 /dev/net/tun，缺了它 tailscaled 起来就崩，
#    这也是上一版「能打印版本号但进程马上没了」的最可能原因。
mkdir -p /dev/net
if [ ! -c /dev/net/tun ]; then
  mknod /dev/net/tun c 10 200
fi
chown root:root /dev/net/tun 2>/dev/null
chmod 0600 /dev/net/tun 2>/dev/null

# 2) 让 `tailscale status` 这类命令不用每次带 --socket
mkdir -p /var/run/tailscale
ln -sf "$SOCK" /var/run/tailscale/tailscaled.sock 2>/dev/null

exit 0
