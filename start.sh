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

# 让 tailscaled 只走本机代理端口（Clash 等），不占用系统 VPN 通道：
# 国内直连会被 DNS 污染 + 阻断，走代理后域名由代理侧解析，控制连接和 DERP 都能通。
# 端口自动探测一次，探到就写进 proxy.conf，以后每次开机直接用，不再重复探测。
PROXY_CONF=$DATA_DIR/proxy.conf
CURL=/data/data/com.termux/files/usr/bin/curl
probe_proxy() {
  [ -x "$CURL" ] || return 1
  code=$("$CURL" -s -m 4 -x "$1" -o /dev/null -w '%{http_code}' https://controlplane.tailscale.com/key 2>/dev/null)
  case "$code" in 2*|3*|4*) return 0 ;; esac
  return 1
}
find_proxy() {
  [ -x "$CURL" ] || return 1
  for p in 7890 7891 7897 7893 2080 7895; do
    if probe_proxy "http://127.0.0.1:$p"; then
      echo "TS_PROXY=http://127.0.0.1:$p" > "$PROXY_CONF"
      return 0
    fi
  done
  for p in 1080 10809 7898 7899 7894; do
    if probe_proxy "socks5://127.0.0.1:$p"; then
      echo "TS_PROXY=socks5://127.0.0.1:$p" > "$PROXY_CONF"
      return 0
    fi
  done
  return 1
}

# 先信记录，但记录会失效（换了代理软件、改了混合端口），探不通就重找
if [ -f "$PROXY_CONF" ]; then
  . "$PROXY_CONF"
  if [ -n "$TS_PROXY" ] && [ -x "$CURL" ] && ! probe_proxy "$TS_PROXY"; then
    echo "=== $(date '+%F %T') 记录里的代理 $TS_PROXY 已不通，重新探测 ===" >> "$LOG"
    rm -f "$PROXY_CONF"
    TS_PROXY=
  fi
fi
if [ -z "$TS_PROXY" ] && [ ! -f "$PROXY_CONF" ]; then
  find_proxy && . "$PROXY_CONF"
fi
if [ -n "$TS_PROXY" ]; then
  export HTTPS_PROXY="$TS_PROXY" HTTP_PROXY="$TS_PROXY" ALL_PROXY="$TS_PROXY"
fi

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

# 清掉上一轮残留（避免 socket 被占）。
# 这里绝对不能用 pkill -f：调用本脚本的 shell 命令行里同样含这个路径，
# 会被自己匹配上、把自己杀掉，表现就是一串 Terminated、后面的步骤全不执行。
# 所以只按进程名取 PID 后精确杀。
OLD=$(pidof tailscaled 2>/dev/null)
if [ -n "$OLD" ]; then
  kill -9 $OLD 2>/dev/null
  sleep 1
fi

[ -x "$BIN" ] || {
  echo "[$(date '+%F %T')] 找不到可执行的 tailscaled，中止" >> "$LOG"
  exit 1
}

echo "=== $(date '+%F %T') 启动 tailscaled $(cat $DATA_DIR/version 2>/dev/null) ===" >> "$LOG"
DNS_NS=$(grep -c '^nameserver' /etc/resolv.conf 2>/dev/null || echo 0)
if pidof demudns >/dev/null 2>&1; then DNS_PX=在跑; else DNS_PX=未跑; fi
echo "=== $(date '+%F %T') DNS：resolv.conf $DNS_NS 个上游，demudns $DNS_PX ===" >> "$LOG"
echo "=== $(date '+%F %T') 代理：${TS_PROXY:-没探到（直连会失败）} ===" >> "$LOG"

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
