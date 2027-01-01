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
MAGISK_BIN=$(command -v magisk)
[ -z "$MAGISK_BIN" ] && MAGISK_BIN=/data/adb/magisk/magisk
"$MAGISK_BIN" --install-module "$O"

echo "--- 立刻试跑一次（不用等重启）---"
sh /data/adb/modules/demu_tailscaled/start.sh >/dev/null 2>&1
sleep 2
if pidof tailscaled >/dev/null 2>&1; then
  echo "OK 进程在跑：$(pidof tailscaled)"
  echo "--- ip ---"
  ip -4 addr show tailscale0 2>/dev/null | head -3
else
  echo "没起来，最近日志："
  tail -n 25 /data/adb/tailscale/tailscaled.log 2>/dev/null
fi
echo "--- 完成。重启后开机自启生效，状态随时看：su -c 'tail -30 /data/adb/tailscale/tailscaled.log' ---"
