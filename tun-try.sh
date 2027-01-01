#!/system/bin/sh
# 一次性 TUN 试验：看标记路由 → 补默认路由 → 以 TUN 形态拉起 → 30 秒内给结论
# 只输出关键几行，最后一行 RESULT= 给你看

D=/data/adb/tailscale
M=/data/adb/modules/demu_tailscaled
LOG=$D/tailscaled.log
CTL=192.200.0.103
TS=/data/adb/tailscale/bin/tailscale
SOCK=$D/tailscaled.sock

# 1. 先停掉现在的，免得两个抢 tailscale0
P=$(pidof tailscaled); [ -n "$P" ] && kill -9 $P
sleep 2

# 2. TUN 设备必须存在
[ -c /dev/net/tun ] || { mkdir -p /dev/net 2>/dev/null; mknod /dev/net/tun c 10 200 2>/dev/null; chmod 666 /dev/net/tun 2>/dev/null; }
[ -c /dev/net/tun ] || { echo "RESULT=fail 没有 /dev/net/tun，内核没开 TUN"; exit 0; }

# 3. 看内核按 tailscaled 的标记会怎么走（这是之前 unreachable 的根因所在）
echo "[前] $(ip route get $CTL mark 0x80000 2>&1 | head -1)"

# 4. 补主表默认路由：安卓默认路由在网络专属表里，主表常空
IF=wlan0
ip -o link show $IF >/dev/null 2>&1 || IF=$(ip -o link show up 2>/dev/null | awk -F': ' '!/lo/{print $2; exit}')
GW=$(ip route show table 52 2>/dev/null | awk '/^default/{print $3; exit}')
[ -z "$GW" ] && GW=$(ip route show table main 2>/dev/null | awk '/^default/{print $3; exit}')
[ -z "$GW" ] && GW=$(ip -4 addr show $IF 2>/dev/null | awk '/inet /{split($2,a,"/"); print a[1]}' | awk -F. '{print $1"."$2"."$3".1"}')
ip route replace default via $GW dev $IF 2>/dev/null
ip route replace default via $GW dev $IF table 52 2>/dev/null
# 删掉会直接判死的规则（5250/5240/5230 都是 unreachable 类型）
for i in 5230 5240 5250; do ip rule del pref $i 2>/dev/null; done
echo "[修] dev=$IF gw=$GW"

# 5. 再看一次，路由改成什么样
echo "[后] $(ip route get $CTL mark 0x80000 2>&1 | head -1)"

# 6. 切 TUN 模式拉起
echo tun > $D/mode
: > $LOG
sh $M/start.sh
sleep 5

# 7. 最多等 30 秒，边等边看网卡有没有拿到 100.x
i=0
while [ $i -lt 6 ]; do
  if ip -4 addr show tailscale0 2>/dev/null | grep -q 'inet 100\.'; then break; fi
  sleep 5
  i=$((i + 1))
done

IP=$(ip -4 addr show tailscale0 2>/dev/null | awk '/inet 100\./{split($2,a,"/"); print a[1]; exit}')
echo "[pid] $(pidof tailscaled || echo none)"
echo "[网卡] ${IP:-没有 tailscale0}"

# 8. 出口线路 + 日志里最后一句跟连接有关的
echo "[出口] $(cat $D/egress 2>/dev/null)"
grep -E 'unreachable|deadline|doLogin|TryLogin|is up|NeedsLogin|state: ' "$LOG" 2>/dev/null | tail -3

# 9. 结论
ST=$(timeout 12 $TS --socket=$SOCK status 2>&1 | head -4)
echo "$ST"
if echo "$ST" | grep -qE '100\.[0-9]+\.[0-9]+\.[0-9]+'; then
  echo "RESULT=ok TUN 通了，全局走隧道"
else
  echo "RESULT=fail TUN 还没通，看上面 [前]/[后] 两行路由"
fi
