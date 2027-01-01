#!/system/bin/sh
# late_start service 阶段（开机完成、系统服务起好后执行）
# 核心：所有输出都写进 tailscaled.log，不再像原版 start.sh 那样扔 /dev/null，
#       出问题时能第一时间看到 tailscaled 自己报了什么。

DATA_DIR=/data/adb/tailscale
BIN=$DATA_DIR/bin/tailscaled
CLI=$DATA_DIR/bin/tailscale
STATE=$DATA_DIR/tailscaled.state
SOCK=$DATA_DIR/tailscaled.sock
LOG=$DATA_DIR/tailscaled.log
IFACE=tailscale0
PORT=41641

# 等系统真正起完，太早拉起来容易在 DNS/网络就绪前失败
n=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ $n -lt 150 ]; do
  sleep 2
  n=$((n + 1))
done
sleep 8

# 日志超过 512KB 就滚动一次，避免无限增长
if [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt 524288 ]; then
  mv -f "$LOG" "$LOG.old"
fi

start_daemon() {
  mkdir -p /dev/net
  [ -c /dev/net/tun ] || mknod /dev/net/tun c 10 200
  chmod 0600 /dev/net/tun 2>/dev/null
  mkdir -p /var/run/tailscale
  ln -sf "$SOCK" /var/run/tailscale/tailscaled.sock 2>/dev/null

  # 清掉上一轮残留（比如手动启动过、socket 被占）
  pkill -f "$BIN" 2>/dev/null
  sleep 1

  echo "=== $(date '+%F %T') 启动 tailscaled ===" >> "$LOG"
  if command -v setsid >/dev/null 2>&1; then
    setsid "$BIN" \
      --tun=$IFACE \
      --state=$STATE \
      --socket=$SOCK \
      --port=$PORT \
      --accept-dns=false \
      --verbose=1 >> "$LOG" 2>&1 &
  else
    "$BIN" \
      --tun=$IFACE \
      --state=$STATE \
      --socket=$SOCK \
      --port=$PORT \
      --accept-dns=false \
      --verbose=1 >> "$LOG" 2>&1 &
  fi
  sleep 3
}

start_daemon

# 守护线程：进程掉了就重拉，连续失败 5 次后拉长间隔，防止疯狂重启
(
  fails=0
  while :; do
    sleep 60
    if pidof tailscaled >/dev/null 2>&1; then
      fails=0
      continue
    fi
    fails=$((fails + 1))
    echo "=== $(date '+%F %T') tailscaled 不在，第 $fails 次重拉 ===" >> "$LOG"
    start_daemon
    if [ $fails -gt 5 ]; then
      sleep 300
      fails=0
    fi
  done
) &

exit 0
