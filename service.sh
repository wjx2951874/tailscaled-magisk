#!/system/bin/sh
# 开机服务：等系统起完 → 拉起 tailscaled → 心跳看护（进程在不在 + 出口路还通不通）+ 每 6 小时自查更新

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

. "$MODDIR/egress.sh" 2>/dev/null

# 心跳：60 秒一轮。除了"进程没了就重拉"，还负责复查出口——
# FlClash 的 VPN 一开一关会改变 root 能不能直连，路变了必须按新线路重启，
# 否则 tailscaled 会抱着一条已经断的路一直重试，看着"活着"其实连不上。
(
  fails=0
  tun_miss=0
  while :; do
    sleep 60
    # demudns 是域名解析通道，掉了要立刻补，不然 tailscaled 会「活着但登不上」
    if [ -x /data/adb/tailscale/bin/demudns ] && ! pidof demudns >/dev/null 2>&1; then
      if ! grep -q '^nameserver' /etc/resolv.conf 2>/dev/null; then
        echo "=== $(date '+%F %T') demudns 不在，补起来 ===" >> "$LOG"
        setsid /data/adb/tailscale/bin/demudns -listen 127.0.0.1:53,[::1]:53 >> "$LOG" 2>&1 &
      fi
    fi

    CUR=$(cat "$DATA_DIR/egress" 2>/dev/null)
    NEW=
    if probe_direct; then
      NEW=direct
    elif find_proxy; then
      NEW=proxy
    fi
    if [ -n "$NEW" ] && [ "$CUR" != "$NEW" ]; then
      echo "=== $(date '+%F %T') 出口由 ${CUR:-未知} 变为 $NEW，按新线路重启 ===" >> "$LOG"
      sh "$MODDIR/start.sh"
      fails=0
      continue
    fi

    # tun 模式看护：连续 3 轮都建不出 tailscale0，说明登录没成，自动退回用户态保证能用
    if [ "$(cat "$DATA_DIR/mode" 2>/dev/null)" = "tun" ]; then
      if ip -4 addr show tailscale0 2>/dev/null | grep -q 'inet 100\.'; then
        tun_miss=0
      else
        tun_miss=$((tun_miss + 1))
        echo "=== $(date '+%F %T') tun 模式还没建出网卡（第 $tun_miss 轮） ===" >> "$LOG"
        if [ $tun_miss -ge 3 ]; then
          echo userspace > "$DATA_DIR/mode"
          echo "=== $(date '+%F %T') tun 连续 3 轮不成功，自动退回用户态模式 ===" >> "$LOG"
          sh "$MODDIR/start.sh"
          tun_miss=0
          continue
        fi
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
# 新版就下载 + sha256 校验 + 原子替换 + 重启，全过程写进同一份日志。
(
  sleep 120
  while :; do
    TSUPD_DATA=$DATA_DIR SSL_CERT_FILE=$DATA_DIR/cacert.pem "$DATA_DIR/bin/tsupdater" >> "$LOG" 2>&1
    sleep 21600
  done
) &

exit 0
