#!/system/bin/sh
# 出口选择：直连优先，直连不通才借本机代理端口。
# start.sh（启动时决定）和 service.sh（心跳里复查）共用这一份，避免两边判断标准分叉。

DATA_DIR=/data/adb/tailscale
PROXY_CONF=$DATA_DIR/proxy.conf
EGRESS=$DATA_DIR/egress
LOG=$DATA_DIR/tailscaled.log
CURL=/data/data/com.termux/files/usr/bin/curl
CTRL=https://controlplane.tailscale.com/key

# Termux 的 curl 可能从环境里继承了 http_proxy，那样"直连探测"实际是走代理，
# 结论就全反了（本项目就被这个坑过一次）。所以探测前先把代理变量摘掉。
probe_direct() {
  [ -x "$CURL" ] || return 1
  code=$(env -u http_proxy -u https_proxy -u all_proxy \
             -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY \
             "$CURL" --noproxy '*' -s -m 5 -o /dev/null -w '%{http_code}' "$CTRL" 2>/dev/null)
  case "$code" in 2*|3*|4*) return 0 ;; esac
  return 1
}

probe_proxy() {
  [ -x "$CURL" ] || return 1
  code=$("$CURL" -s -m 4 -x "$1" -o /dev/null -w '%{http_code}' "$CTRL" 2>/dev/null)
  case "$code" in 2*|3*|4*) return 0 ;; esac
  return 1
}

# 按常见端口找本机代理（HTTP 混合口优先，再试 SOCKS）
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
  rm -f "$PROXY_CONF"
  return 1
}

# 决定当前该用哪条路，结果写进 $EGRESS（direct / proxy）。
# 开机时网络可能还没起来，探测失败不代表真不通，所以重试几轮再认输。
pick_egress() {
  i=0
  while [ $i -lt 5 ]; do
    if probe_direct; then echo direct > "$EGRESS"; return 0; fi
    if find_proxy; then echo proxy > "$EGRESS"; return 0; fi
    i=$((i + 1))
    [ $i -lt 5 ] && sleep 4
  done
  return 1
}
