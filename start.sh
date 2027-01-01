#!/system/bin/sh
# 拉起 tailscaled 一次，幂等。开机、手动重启、自动更新后重启，都走这里，
# 保证参数只有一份，不会出现"更新脚本用一套参数、开机用另一套"的分叉。

DATA_DIR=/data/adb/tailscale
BIN=$DATA_DIR/bin/tailscaled
STATE=$DATA_DIR/tailscaled.state
SOCK=$DATA_DIR/tailscaled.sock
LOG=$DATA_DIR/tailscaled.log
IFACE=tailscale0
PORT=41641

# tailscaled 会往 $HOME/.cache 写自己的日志策略缓存。su 环境下没有 HOME，
# 它就去写根目录的 /.cache（只读），日志里会刷一堆 read-only file system。
export HOME="$DATA_DIR"

# 安卓上的 Go 程序找不到系统 CA 根证书，HTTPS 会报 certificate signed by unknown authority。
# 模块自带一份干净的 Mozilla 根证书（不含任何代理/私有 CA），用 SSL_CERT_FILE 指过去。
[ -f "$DATA_DIR/cacert.pem" ] && export SSL_CERT_FILE="$DATA_DIR/cacert.pem"

# 安卓没有 /etc/resolv.conf，而 Go 写的程序（tailscaled、tsupdater）查域名只认这个文件。
# 文件不存在时 Go 会退回问 127.0.0.1:53（见 net/dnsconfig.go 的 defaultNS），
# 所以这里让 demudns 占住 127.0.0.1:53，把查询转给国内公共 DNS。
# 个别 ROM 能让模块的 system/etc/resolv.conf 生效，那就优先用文件，两者不冲突。
DNS_BIN=$DATA_DIR/bin/demudns
if ! grep -q '^nameserver' /etc/resolv.conf 2>/dev/null; then
  if [ -x "$DNS_BIN" ] && ! pidof demudns >/dev/null 2>&1; then
    setsid "$DNS_BIN" -listen 127.0.0.1:53,[::1]:53 >> "$LOG" 2>&1 &
    sleep 1
  fi
fi

# 日志超 512KB 滚动一次
if [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt 524288 ]; then
  mv -f "$LOG" "$LOG.old"
fi

# TUN 节点：Android 默认没有 /dev/net/tun，缺了 tailscaled 起来就崩
mkdir -p /dev/net
[ -c /dev/net/tun ] || mknod /dev/net/tun c 10 200
chmod 0600 /dev/net/tun 2>/dev/null

# 让 tailscale 命令免带 --socket
mkdir -p /var/run/tailscale
ln -sf "$SOCK" /var/run/tailscale/tailscaled.sock 2>/dev/null

# 清掉上一轮残留（避免 socket 被占）
pkill -f "$BIN" 2>/dev/null
pkill tailscaled 2>/dev/null
sleep 1

[ -x "$BIN" ] || {
  echo "[$(date '+%F %T')] 找不到可执行的 tailscaled，中止" >> "$LOG"
  exit 1
}

echo "=== $(date '+%F %T') 启动 tailscaled $(cat $DATA_DIR/version 2>/dev/null) ===" >> "$LOG"
DNS_NS=$(grep -c '^nameserver' /etc/resolv.conf 2>/dev/null || echo 0)
if pidof demudns >/dev/null 2>&1; then DNS_PX=在跑; else DNS_PX=未跑; fi
echo "=== $(date '+%F %T') DNS：resolv.conf $DNS_NS 个上游，demudns $DNS_PX ===" >> "$LOG"

if command -v setsid >/dev/null 2>&1; then
  setsid "$BIN" \
    --tun=$IFACE \
    --state=$STATE \
    --socket=$SOCK \
    --port=$PORT \
    --verbose=1 >> "$LOG" 2>&1 &
else
  "$BIN" \
    --tun=$IFACE \
    --state=$STATE \
    --socket=$SOCK \
    --port=$PORT \
    --verbose=1 >> "$LOG" 2>&1 &
fi

sleep 3

if pidof tailscaled >/dev/null 2>&1; then
  echo "=== $(date '+%F %T') tailscaled 已在运行 ===" >> "$LOG"
  exit 0
fi

echo "=== $(date '+%F %T') 启动失败，原因见 tailscaled.log 末尾 ===" >> "$LOG"
exit 1
