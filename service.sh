#!/system/bin/sh
# 开机服务：等系统起完 → 拉起 tailscaled → 心跳看护 + 每 6 小时自查更新

MODDIR=${0%/*}
DATA_DIR=/data/adb/tailscale
LOG=$DATA_DIR/tailscaled.log

# 等系统真正就绪，太早拉起来容易在网络/DNS 未就绪时反复失败
n=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ $n -lt 150 ]; do
  sleep 2
  n=$((n + 1))
done
sleep 8

sh "$MODDIR/start.sh"

# 心跳：60 秒看一次，掉了就用同一套 start.sh 重拉；连续失败 5 次后放慢到 5 分钟一轮
(
  fails=0
  while :; do
    sleep 60
    # demudns 是 tailscaled 的域名解析通道，掉了要立刻补，不然 tailscaled 会「活着但登不上」
    if [ -x /data/adb/tailscale/bin/demudns ] && ! pidof demudns >/dev/null 2>&1; then
      if ! grep -q '^nameserver' /etc/resolv.conf 2>/dev/null; then
        echo "=== $(date '+%F %T') demudns 不在，补起来 ===" >> "$LOG"
        setsid /data/adb/tailscale/bin/demudns -listen 127.0.0.1:53,[::1]:53 >> "$LOG" 2>&1 &
      fi
    fi
    if pidof tailscaled >/dev/null 2>&1; then
      fails=0
      continue
    fi
    fails=$((fails + 1))
    echo "=== $(date '+%F %T') 进程不在，第 $fails 次重拉 ===" >> "$LOG"
    sh "$MODDIR/start.sh"
    if [ $fails -gt 5 ]; then
      sleep 300
      fails=0
    fi
  done
) &

# 自动更新：开机 2 分钟后查一次，之后每 6 小时一次。
# 新版就下载 + sha256 校验 + 原子替换 + 重启，全过程写 /data/adb/tailscale/update.log
(
  sleep 120
  while :; do
    TSUPD_DATA=$DATA_DIR SSL_CERT_FILE=$DATA_DIR/cacert.pem "$DATA_DIR/bin/tsupdater" >> "$LOG" 2>&1
    sleep 21600
  done
) &

exit 0
