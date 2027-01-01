#!/system/bin/sh
# Magisk 安装阶段执行。目的：
#   1) 把二进制落到 /data/adb/tailscale/bin（模块目录外），升级/重装模块都不会带走程序和节点身份
#   2) 写版本号文件，自动更新器据此判断要不要去拉新版
#   3) 用软链把 tailscale / tailscaled 挂到 /system/bin

DATA_DIR=/data/adb/tailscale
BIN_DIR=$DATA_DIR/bin
VERSION=$(grep '^version=' "$MODPATH/module.prop" | cut -d= -f2)

ui_print "- Demu Tailscaled $VERSION"

mkdir -p "$BIN_DIR"

if [ -f "$DATA_DIR/tailscaled.state" ]; then
  ui_print "- 检测到已有节点身份，保留（不会要求重新登录）"
else
  ui_print "- 没有节点身份，重启后执行一次 tailscale up 登录"
fi

for f in tailscaled tailscale tsupdater; do
  [ -f "$MODPATH/bin/$f" ] || continue
  if [ -f "$BIN_DIR/$f" ]; then
    cp -f "$BIN_DIR/$f" "$BIN_DIR/$f.bak"
  fi
  cp -f "$MODPATH/bin/$f" "$BIN_DIR/$f"
  chmod 0755 "$BIN_DIR/$f"
  ui_print "- 落地 $BIN_DIR/$f"
done

echo "$VERSION" > "$DATA_DIR/version"

# 装完把 zip 里的二进制副本删掉，模块目录只留脚本，省 50MB
rm -rf "$MODPATH/bin"

# 命令入口
mkdir -p "$MODPATH/system/bin"
ln -sf "$BIN_DIR/tailscale" "$MODPATH/system/bin/tailscale"
ln -sf "$BIN_DIR/tailscaled" "$MODPATH/system/bin/tailscaled"

set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm_recursive "$BIN_DIR" 0 0 0755 0755
set_perm "$DATA_DIR/version" 0 0 0644

ui_print "- 安装完成，重启后生效"
ui_print "- 手动更新：su -c '/data/adb/tailscale/bin/tsupdater -force'"
