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

for f in tailscaled tailscale tsupdater demudns; do
  [ -f "$MODPATH/bin/$f" ] || continue
  dst="$BIN_DIR/$f"
  if [ -e "$dst" ] || [ -L "$dst" ]; then
    # 旧模块把 tailscale 做成了指向 tailscaled 的软链，直接 cp -f 会顺着链写坏被指的文件，
    # 所以先按真实内容备份（-L 跟随链），再删掉这个入口，最后落新文件。
    [ -f "$dst" ] && cp -Lf "$dst" "$dst.bak"
    rm -f "$dst"
  fi
  cp -f "$MODPATH/bin/$f" "$dst"
  chmod 0755 "$dst"
  ui_print "- 落地 $BIN_DIR/$f"
done

echo "$VERSION" > "$DATA_DIR/version"

# CA 根证书：安卓上 Go 程序读不到系统根证书，HTTPS 一律报 unknown authority
if [ -f "$MODPATH/cacert.pem" ]; then
  cp -f "$MODPATH/cacert.pem" "$DATA_DIR/cacert.pem"
  chmod 0644 "$DATA_DIR/cacert.pem"
  rm -f "$MODPATH/cacert.pem"
  ui_print "- 落地 CA 根证书（Mozilla 干净版，不含私有 CA）"
fi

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
