#!/system/bin/sh
# 修 tailscaled 自己在安卓上的路由。
#
# 背景：tailscaled 给自身流量（去控制服务器、去 DERP）打 0x80000 标记，
# 让这些包查独立的 table 52，从而不绕进自己的隧道。普通 Linux 上这张表由它自己
# 从主表复制默认网关；安卓的默认网关放在 per-network 表（wlan0 / rmnet_dataX）里，
# 复制结果是空表，于是它自己的包"无路可走"，日志一直报 network is unreachable，
# 表现就是「手机能上网、curl 能通、偏偏 Tailscale 连不上」。
# 这里由 root 补两件事：给 table 52 写默认路由；删掉挡在它前面的 unreachable 规则。
#
# 只在打了 0x80000 标记的流量上生效，不碰其他 App 的路由，可反复执行。

DATA_DIR=/data/adb/tailscale
LOG=$DATA_DIR/tailscaled.log

find_gw() {
  for T in wlan0 wlan1 wlan2 rmnet_data0 rmnet_data1 rmnet_data2 rmnet_data3 main; do
    R=$(ip route show table "$T" 2>/dev/null | grep '^default' | head -1)
    [ -n "$R" ] || continue
    set -- $R
    if [ "$2" = "via" ]; then
      GW=$3; DV=$5
    else
      GW=; DV=$3
    fi
    [ -n "$DV" ] && [ "$DV" != "dev" ] && return 0
  done
  return 1
}

# 网关会随 WiFi/流量切换而变，取不到就下次再来，不当成错误
find_gw || exit 0

if [ -n "$GW" ]; then
  ip route replace default via "$GW" dev "$DV" table 52 2>/dev/null
else
  ip route replace default dev "$DV" table 52 2>/dev/null
fi

# 这两条是"把带标记的包判成不可达"的规则，留着就轮不到 table 52
ip rule del prio 5250 2>/dev/null
ip rule del prio 5230 2>/dev/null

# 只在第一次（或网关变了）时打一行日志，避免心跳每分钟刷屏
LAST=$DATA_DIR/.routefix
NOW="$GW $DV"
if [ "$(cat "$LAST" 2>/dev/null)" != "$NOW" ]; then
  echo "$NOW" > "$LAST"
  echo "=== $(date '+%F %T') 路由修正：table 52 默认走 $DV ${GW:+via $GW}，已清掉不可达规则 ===" >> "$LOG"
fi

exit 0
