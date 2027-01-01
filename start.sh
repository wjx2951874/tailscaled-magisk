#!/system/bin/sh
# 拉起 tailscaled 一次，幂等。开机、手动重启、自动更新后重启，都走这里，
# 保证参数只有一份，不会出现"更新脚本用一套参数、开机用另一套"的分叉。
#
# 出口策略（v10 起自适应）：
#   直连优先——国内线路能直接到控制服务器时不碰任何代理，不依赖 Clash/FlClash；
#   直连不通才借本机代理端口（127.0.0.1 回环永远有路由，不受 VPN 抢默认路由影响）。
# 选中的模式写进 $EGRESS，心跳脚本靠它决定要不要切成另一条路。

DATA_DIR=/data/adb/tailscale
BIN=$DATA_DIR/bin/tailscaled
STATE=$DATA_DIR/tailscaled.state
SOCK=$DATA_DIR/tailscaled.sock
LOG=$DATA_DIR/tailscaled.log
IFACE=tailscale0
PORT=41641
EGRESS=$DATA_DIR/egress
PROXY_CONF=$DATA_DIR/proxy.conf
CURL=/data/data/com.termux/files/usr/bin/curl
CTRL=https://controlplane.tailscale.com/key

# 并发锁：心跳看护和手动启动可能同时进来，两个 start.sh 各自 kill 一遍，
# 会把刚拉起来的进程又杀掉，表现就是「启动了但查不到进程」。用目录锁挡住。
LOCK=$DATA_DIR/.start.lock
if ! mkdir "$LOCK" 2>/dev/null; then
  AGE=$(( $(date +%s) - $(stat -c %Y "$LOCK" 2>/dev/null || echo 0) ))
  if [ "$AGE" -lt 30 ]; then
    echo "=== $(date '+%F %T') 上一个启动还没结束，跳过本次 ===" >> "$LOG"
    exit 0
  fi
  rm -rf "$LOCK"
  mkdir "$LOCK" 2>/dev/null
fi
trap 'rm -rf "$LOCK"' EXIT INT TERM

# tailscaled 会往 $HOME/.cache 写自己的日志策略缓存。su 环境下没有 HOME，
# 它就去写根目录的 /.cache（只读），日志里会刷一堆 read-only file system。
export HOME="$DATA_DIR"

# 安卓上的 Go 程序找不到系统 CA 根证书，HTTPS 会报 certificate signed by unknown authority。
# 模块自带一份干净的 Mozilla 根证书（不含任何代理/私有 CA），用 SSL_CERT_FILE 指过去。
[ -f "$DATA_DIR/cacert.pem" ] && export SSL_CERT_FILE="$DATA_DIR/cacert.pem"

# 出口选择（直连优先 / 代理兜底）放在 egress.sh，心跳脚本用同一份，避免判断标准分叉
D=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
if [ -f "$D/egress.sh" ]; then
  . "$D/egress.sh"
else
  . "$DATA_DIR/egress.sh" 2>/dev/null
fi

MODE=
if pick_egress; then
  MODE=$(cat "$EGRESS" 2>/dev/null)
fi

if [ "$MODE" = "proxy" ] && [ -f "$PROXY_CONF" ]; then
  . "$PROXY_CONF"
  if [ -n "$TS_PROXY" ]; then
    export HTTPS_PROXY="$TS_PROXY" HTTP_PROXY="$TS_PROXY" ALL_PROXY="$TS_PROXY"
  fi
fi

# 安卓没有 /etc/resolv.conf，而 Go 写的程序（tailscaled、tsupdater）查域名只认这个文件。
# 文件不存在时 Go 会退回问 127.0.0.1:53（见 net/dnsconfig.go 的 defaultNS），
# 所以这里让 demudns 占住 127.0.0.1:53，把查询转给国内公共 DNS。
if ! grep -q '^nameserver' /etc/resolv.conf 2>/dev/null; then
  if [ -x "$DATA_DIR/bin/demudns" ] && ! pidof demudns >/dev/null 2>&1; then
    setsid "$DATA_DIR/bin/demudns" -listen 127.0.0.1:53,[::1]:53 >> "$LOG" 2>&1 &
    sleep 1
  fi
fi

# 日志超 512KB 滚动一次
if [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt 524288 ]; then
  mv -f "$LOG" "$LOG.old"
fi

# TUN 节点：Android 默认没有 /dev/net/tun，缺了 tailscaled 起来就崩
mkdir -p /dev/net 2>/dev/null
[ -c /dev/net/tun ] || mknod /dev/net/tun c 10 200
chmod 0600 /dev/net/tun 2>/dev/null

# 清掉上一轮残留。这里绝不能用 pkill -f：调用本脚本的 shell 命令行里也含这个路径，
# 会被自己匹配上、把自己杀掉，表现就是一串 Terminated、后面步骤全不执行。
OLD=$(pidof tailscaled 2>/dev/null)
if [ -n "$OLD" ]; then
  kill -9 $OLD 2>/dev/null
  sleep 1
fi

[ -x "$BIN" ] || {
  echo "[$(date '+%F %T')] 找不到可执行的 tailscaled，中止" >> "$LOG"
  exit 1
}

# 运行形态，默认 userspace。这是发布版的选择：稳、不接管任何流量。
#   userspace：不建网卡，只开 SOCKS5 127.0.0.1:1055，需要 App 支持代理，但最稳、零风险。
#   tun：建内核网卡 tailscale0，所有 App 流量自动进隧道，免配置。
#        实测在某些 ROM 上 tailscaled 自己 dial 带 0x80000 标记会超时（路由本身是对的），
#        因此 tun 形态下让它只连本机 demuproxy，真正的出网由普通身份进程完成。
#        仍建议自己确认能用再切：tun 起不来会把整机流量吸进死隧道。
# 想切换：su -c 'echo tun > /data/adb/tailscale/mode'，再跑一次 start.sh。
RUN_MODE=$(cat "$DATA_DIR/mode" 2>/dev/null)
[ -n "$RUN_MODE" ] || RUN_MODE=userspace

if [ "$RUN_MODE" = "tun" ]; then
  TUN_ARGS="--tun=$IFACE"
  # 本机中继：tailscaled 的控制面只走 127.0.0.1:7899，避免带标记的直连被环境拦掉
  if [ -x "$DATA_DIR/bin/demuproxy" ] && ! pidof demuproxy >/dev/null 2>&1; then
    setsid "$DATA_DIR/bin/demuproxy" -listen 127.0.0.1:7899 >> "$LOG" 2>&1 &
    sleep 1
  fi
  # 如果探测到了真实代理（FlClash），优先用它；否则用我们自己的中继
  if [ "$MODE" = "proxy" ] && [ -n "$TS_PROXY" ]; then
    export HTTPS_PROXY="$TS_PROXY" HTTP_PROXY="$TS_PROXY"
    echo "=== $(date '+%F %T') tun 出口：$TS_PROXY ===" >> "$LOG"
  else
    export HTTPS_PROXY="http://127.0.0.1:7899" HTTP_PROXY="http://127.0.0.1:7899"
    echo "=== $(date '+%F %T') tun 出口：本机中继 127.0.0.1:7899 ===" >> "$LOG"
  fi
else
  TUN_ARGS="--tun=userspace-networking --socks5-server=127.0.0.1:1055"
fi

echo "=== $(date '+%F %T') 启动 tailscaled $(cat $DATA_DIR/version 2>/dev/null)（$RUN_MODE） ===" >> "$LOG"
if pidof demudns >/dev/null 2>&1; then DNS_PX=在跑; else DNS_PX=未跑; fi
echo "=== $(date '+%F %T') DNS：demudns $DNS_PX ===" >> "$LOG"
case "$MODE" in
  direct) echo "=== $(date '+%F %T') 出口：直连 ===" >> "$LOG" ;;
  proxy)  echo "=== $(date '+%F %T') 出口：${TS_PROXY:-未知代理} ===" >> "$LOG" ;;
  *)      echo "=== $(date '+%F %T') 出口：直连和代理都不通，先按直连拉起 ===" >> "$LOG" ;;
esac

if command -v setsid >/dev/null 2>&1; then
  setsid "$BIN" \
    $TUN_ARGS \
    --state=$STATE \
    --socket=$SOCK \
    --port=$PORT \
    --verbose=1 >> "$LOG" 2>&1 &
else
  "$BIN" \
    $TUN_ARGS \
    --state=$STATE \
    --socket=$SOCK \
    --port=$PORT \
    --verbose=1 >> "$LOG" 2>&1 &
fi

sleep 3

if pidof tailscaled >/dev/null 2>&1; then
  # tun 模式下补一次路由修正（用户态模式不需要，它不碰路由）
  [ "$RUN_MODE" = "tun" ] && [ -f "$D/routefix.sh" ] && sh "$D/routefix.sh" >/dev/null 2>&1
  echo "=== $(date '+%F %T') tailscaled 已在运行 ===" >> "$LOG"

  # tun 模式 45 秒看门狗：网卡没拿到 100.x 说明隧道没连上，
  # 此时全机流量都指着一条死隧道，必须立刻退回用户态，绝不能让它挂着。
  if [ "$RUN_MODE" = "tun" ] && [ -z "$DEMU_NO_FALLBACK" ]; then
    i=0; OK=0
    while [ $i -lt 9 ]; do
      if ip -4 addr show "$IFACE" 2>/dev/null | grep -q 'inet 100\.'; then OK=1; break; fi
      sleep 5
      i=$((i + 1))
    done
    if [ $OK -eq 0 ]; then
      echo "=== $(date '+%F %T') tun 45 秒未拿到地址，自动退回用户态 ===" >> "$LOG"
      echo userspace > "$DATA_DIR/mode"
      P=$(pidof tailscaled 2>/dev/null); [ -n "$P" ] && kill -9 $P
      sleep 2
      DEMU_NO_FALLBACK=1 sh "$0"
      exit 0
    fi
    echo "=== $(date '+%F %T') tun 已就绪" >> "$LOG"
  fi
  exit 0
fi

echo "=== $(date '+%F %T') 启动失败，原因见日志末尾 ===" >> "$LOG"
exit 1
