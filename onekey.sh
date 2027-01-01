#!/system/bin/sh
# 一键：下载 → 校验 → 清旧模块（不删节点身份）→ 安装 → 立刻自检
U=https://aka.doubaocdn.com/s/jZKVBbwbgT
O=/data/local/tmp/demu-tailscaled.zip
WANT=4a2a15fe81d4444f0052d1d322750487a0a4972e377d740b91f91fca2078dcaa
DATA=/data/adb/tailscale

echo "[1/5] 备份节点身份"
if [ -f "$DATA/tailscaled.state" ]; then
  cp -a "$DATA/tailscaled.state" "$DATA/tailscaled.state.predemu.bak" && echo "     已备份到 tailscaled.state.predemu.bak"
else
  echo "     没有旧身份，装完要登录一次"
fi

echo "[2/5] 下载"
if [ -x /data/data/com.termux/files/usr/bin/curl ]; then
  /data/data/com.termux/files/usr/bin/curl -fL --retry 3 -o "$O" "$U"
elif command -v curl >/dev/null 2>&1; then
  curl -fL --retry 3 -o "$O" "$U"
elif [ -x /data/adb/magisk/busybox ]; then
  /data/adb/magisk/busybox wget -O "$O" "$U"
else
  echo "     出错：找不到下载工具，先在 Termux 执行 pkg install curl"; exit 1
fi
ls -l "$O"

echo "[3/5] 校验"
GOT=$(sha256sum "$O" 2>/dev/null | cut -d' ' -f1)
if [ -n "$GOT" ] && [ "$GOT" != "$WANT" ]; then
  echo "     出错：sha256 不符，文件可能没下全，重来一次"; exit 1
fi
echo "     校验通过 ${GOT:-（系统没有 sha256sum，跳过比对，看大小 20910412 字节即可）}"

echo "[4/5] 清掉旧的开源模块（不动 /data/adb/tailscale）"
if [ -d /data/adb/modules/magisk-tailscaled ]; then
  printf '#!/system/bin/sh\nexit 0\n' > /data/adb/modules/magisk-tailscaled/uninstall.sh
  rm -rf /data/adb/modules/magisk-tailscaled
  echo "     已移除 magisk-tailscaled"
else
  echo "     没有旧模块"
fi

echo "[5/5] 安装"
if [ -x /data/adb/magisk/magisk ]; then
  echo "     安装器：Magisk"
  /data/adb/magisk/magisk --install-module "$O"
elif [ -x /data/adb/ksu/bin/ksud ]; then
  echo "     安装器：KernelSU"
  /data/adb/ksu/bin/ksud module install "$O"
elif command -v ksud >/dev/null 2>&1; then
  echo "     安装器：KernelSU"
  ksud module install "$O"
elif [ -x /data/adb/ap/bin/apd ]; then
  echo "     APatch：请到 APatch App 里从本地安装 $O"
else
  echo "     出错：没找到安装器"; ls -l /data/adb; exit 1
fi

# 模块是重启后才挂载到 /data/adb/modules 的，所以这里不走模块脚本，
# 直接用 customize.sh 已经落地的二进制试一次，验证 TUN 能不能建起来。
echo "--- 试跑一次（不依赖模块挂载）---"
if [ -x "$DATA/bin/tailscaled" ]; then
  mkdir -p /dev/net
  [ -c /dev/net/tun ] || mknod /dev/net/tun c 10 200
  setsid "$DATA/bin/tailscaled" --tun=tailscale0 --state="$DATA/tailscaled.state" \
    --socket="$DATA/tailscaled.sock" --port=41641 --accept-dns=false --verbose=1 \
    > "$DATA/manual.log" 2>&1 &
  sleep 6
  if pidof tailscaled >/dev/null 2>&1; then
    echo "     OK 进程在跑：$(pidof tailscaled)"
    ip -4 addr show tailscale0 2>/dev/null | head -3
    pkill -f "$DATA/bin/tailscaled" 2>/dev/null
    echo "     （试跑进程已停，重启后由模块托管）"
  else
    echo "     没起来，日志："
    tail -n 25 "$DATA/manual.log" 2>/dev/null
  fi
else
  echo "     $DATA/bin/tailscaled 不在，说明 customize.sh 没跑成功，重启后看模块目录"
fi
echo "--- 完事。重启后模块才生效，验证：su -c 'pidof tailscaled; tail -20 /data/adb/tailscale/tailscaled.log' ---"
