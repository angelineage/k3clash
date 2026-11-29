#!/bin/sh
# K3 Clash - Koolshare Merlin armv7l (384/386) offline installer
# 保留已有 data/（订阅缓存、选中节点），内核、界面与规则数据库随包更新。

set -e

BASE=$(cd "$(dirname "$0")" && pwd)
LOG=/tmp/upload/soft_log.txt

log() {
    echo "[k3clash] $*"
    echo "[k3clash] $*" >> "$LOG" 2>/dev/null || true
}

log "开始安装 K3 Clash"

# 先停旧内核，避免安装中被巡检拉起造成新旧混跑
touch /tmp/k3clash/update.lock 2>/dev/null || true
old_pid=
[ -r /tmp/k3clash/pid ] && read -r old_pid < /tmp/k3clash/pid
/koolshare/k3clash/control.sh stop >/dev/null 2>&1 || true
if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
    kill "$old_pid" 2>/dev/null || true
    sleep 1
    kill -9 "$old_pid" 2>/dev/null || true
fi
log "安装包目录：$BASE"

mkdir -p /koolshare/k3clash /koolshare/scripts /koolshare/webs /koolshare/res /www/res \
    /jffs/scripts /koolshare/init.d /koolshare/k3clash/data/providers

# ---------- 内核与脚本 ----------
cp -f "$BASE/k3clash/mihomo" /koolshare/k3clash/mihomo
cp -f "$BASE/k3clash/control.sh" /koolshare/k3clash/control.sh
cp -f "$BASE/k3clash/hook.sh" /koolshare/k3clash/hook.sh
cp -f "$BASE/k3clash/version" /koolshare/k3clash/version

# ---------- data：规则数据库与面板随包更新，用户数据保留 ----------
KEEP_DATA=0
[ -f /koolshare/k3clash/data/settings ] && KEEP_DATA=1
if [ "$KEEP_DATA" = "1" ]; then
    log "检测到已有配置，保留订阅与选中节点"
else
    log "首次安装，写入默认设置"
fi
cp -f "$BASE/k3clash/data/geoip.metadb" /koolshare/k3clash/data/geoip.metadb
cp -f "$BASE/k3clash/data/GeoSite.dat" /koolshare/k3clash/data/GeoSite.dat
rm -rf /koolshare/k3clash/data/ui
cp -rf "$BASE/k3clash/data/ui" /koolshare/k3clash/data/ui
if [ "$KEEP_DATA" != "1" ]; then
    secret=$(printf '%s' "$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)$(date +%s)$$" |
        md5sum 2>/dev/null | cut -c1-16)
    printf "enabled=0\nproxy_mode=auto\nsub_name=\nsub_url=\nsecret='%s'\n" "$secret" \
        > /koolshare/k3clash/data/settings
fi

# ---------- 页面 / 资源 / 脚本 ----------
for item in "$BASE"/webs/*; do
    [ -f "$item" ] || continue
    cp -f "$item" /koolshare/webs/
done
for item in "$BASE"/res/*; do
    [ -f "$item" ] || continue
    cp -f "$item" /koolshare/res/
    cp -f "$item" /www/res/
done
for item in "$BASE"/scripts/*; do
    [ -f "$item" ] || continue
    cp -f "$item" /koolshare/scripts/
done
for item in "$BASE"/jffs/scripts/*; do
    [ -f "$item" ] || continue
    # 仅在目标不存在时写入：这些是 koolshare 引导桩，不覆盖用户已有的
    # 自定义脚本（如 services-start 里的 SSH 公钥恢复块）。
    tgt="/jffs/scripts/$(basename "$item")"
    [ -f "$tgt" ] || cp -f "$item" "$tgt"
done

# ---------- 开机钩子与权限 ----------
cp -f "$BASE/k3clash/hook.sh" /koolshare/init.d/V98k3clash.sh
chmod 755 /koolshare/init.d/V98k3clash.sh /koolshare/k3clash/control.sh \
    /koolshare/k3clash/hook.sh /koolshare/k3clash/mihomo \
    /koolshare/scripts/k3clash*.sh /koolshare/scripts/uninstall_k3clash.sh 2>/dev/null || true
chmod +x /jffs/scripts/* 2>/dev/null || true
chmod 644 /koolshare/webs/Module_k3clash.asp /koolshare/res/k3clash-ui.js 2>/dev/null || true

# ---------- 软件中心注册 ----------
dbus set softcenter_module_k3clash_name=k3clash
dbus set softcenter_module_k3clash_title="K3 Clash"
dbus set softcenter_module_k3clash_description="Clash.Meta 内核 - 订阅 / 透明代理 / SOCKS / zashboard"
dbus set softcenter_module_k3clash_install=4
dbus set softcenter_module_k3clash_version=$(cat "$BASE/k3clash/version")
# 开机自启巡检
/usr/sbin/cru a K3CLASHWatch '* * * * * /koolshare/k3clash/hook.sh' 2>/dev/null || true

rm -f /tmp/k3clash/update.lock

# 已启用则按现有设置重启；首次安装默认停用，待用户填写订阅后启用
if [ -f /koolshare/k3clash/data/settings ]; then
    /koolshare/k3clash/control.sh start >/dev/null 2>&1 || true
fi
log "安装完成"
exit 0
