#!/system/bin/sh
# 带看门狗的一轮试验：先确保有网 → 起中继 → 试 TUN → 90 秒不成自动退回用户态
# 设计原则：无论成败，脚本结束时手机都必须是"有网"的状态；所有调用都有 timeout，不会卡死终端。

D=/data/adb/tailscale
M=/data/adb/modules/demu_tailscaled
LOG=$D/tailscaled.log
B=$D/bin
TS=$B/tailscale
SOCK=$D/tailscaled.sock

tun_addr() { ip -4 addr show tailscale0 2>/dev/null | awk '/inet 100\./{split($2,a,"/");print a[1]; exit}'; }

restart() {
  for p in demuproxy tailscaled; do
    P=$(pidof $p 2>/dev/null)
    [ -n "$P" ] && kill -9 $P 2>/dev/null
  done
  sleep 2
  timeout 20 sh $M/start.sh
  sleep 3
}

echo "[1/4] 先退回用户态，确保现在有网"
echo userspace > $D/mode
restart
timeout 10 $TS --socket=$SOCK status 2>&1 | head -2

echo "[2/4] 起本机中继"
[ -f /data/local/tmp/dp ] && cp -f /data/local/tmp/dp $B/demuproxy
chmod 0755 $B/demuproxy 2>/dev/null
echo "  中继文件=$( [ -x $B/demuproxy ] && echo 有 || echo 没有)"
if ! pidof demuproxy >/dev/null 2>&1; then
  [ -x $B/demuproxy ] && setsid $B/demuproxy -listen 127.0.0.1:7899 >> $LOG 2>&1 &
  sleep 1
fi
echo "  中继进程=$(pidof demuproxy || echo none)"

echo "[3/4] 切 tun，最多等 90 秒"
echo tun > $D/mode
restart
i=0
A=
while [ $i -lt 18 ]; do
  A=$(tun_addr)
  [ -n "$A" ] && break
  sleep 5
  i=$((i + 1))
done
echo "  网卡=${A:-无}"

echo "[4/4] 判定"
if [ -n "$A" ]; then
  timeout 10 $TS --socket=$SOCK status 2>&1 | head -3
  echo "RESULT=ok tun 已起 $A"
else
  echo "  日志尾："
  grep -E 'unreachable|deadline|doLogin|本机中继|state: ' $LOG 2>/dev/null | tail -3
  echo userspace > $D/mode
  restart
  echo "RESULT=fail 已自动退回用户态，网络已恢复"
fi
