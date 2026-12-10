#!/bin/sh
# K3 Clash - Koolshare Merlin armv7l (384/386) offline installer
# 保留已有 data/（订阅缓存、选中节点），内核、界面与规则数据库随包更新。

set -e

BASE=$(cd "$(dirname "$0")" && pwd)

# 软件中心（离线安装器）会把安装脚本的 stdout 重定向到 soft_log.txt，
# 这里再往同一个文件追加会让每行日志重复两遍，所以只输出到 stdout。
log() {
    echo "[k3clash] $*"
}

# 任何退出（含中途失败）都必须释放更新锁：
# 残留 update.lock 会让 cron 巡检永远以为在安装，再也不自愈内核。
cleanup() {
    rm -f /tmp/k3clash-run/update.lock 2>/dev/null || true
}
trap cleanup EXIT INT TERM

fail_install() {
    log "安装失败：$*"
    exit 1
}

ver=$(cat "$BASE/k3clash/version" 2>/dev/null)
log "开始安装 K3 Clash ${ver:-未知版本}"

# ---------- 包完整性 ----------
for f in k3clash/mihomo k3clash/control.sh k3clash/geo-update.sh k3clash/hook.sh \
         k3clash/version k3clash/data/GeoIP.dat k3clash/data/GeoSite.dat \
         webs/Module_k3clash.asp res/k3clash-ui.js; do
    [ -f "$BASE/$f" ] || fail_install "安装包不完整，缺少 $f（压缩包可能未完整解压）"
done
[ -d "$BASE/k3clash/data/ui" ] || fail_install "安装包不完整，缺少 k3clash/data/ui（面板资源）"

# ---------- 空间检查（在停旧内核之前做，空间不足时保持现状不动） ----------
avail_mb() {
    df -k "$1" 2>/dev/null | awk 'NR==2{printf "%d", $4/1024}'
}
NEED_JFFS_MB=30
NEED_TMP_MB=40
jffs_mb=$(avail_mb /jffs)
tmp_mb=$(avail_mb /tmp)
log "可用空间：/jffs ${jffs_mb:-?}MB，/tmp ${tmp_mb:-?}MB"
if [ -n "$jffs_mb" ] && [ "$jffs_mb" -lt "$NEED_JFFS_MB" ]; then
    fail_install "/jffs 剩余 ${jffs_mb}MB，至少需要 ${NEED_JFFS_MB}MB（先卸载旧版或清理 /jffs）"
fi
if [ -n "$tmp_mb" ] && [ "$tmp_mb" -lt "$NEED_TMP_MB" ]; then
    fail_install "/tmp 剩余 ${tmp_mb}MB，至少需要 ${NEED_TMP_MB}MB（重启路由器可释放内存盘）"
fi

# ---------- 停旧内核 ----------
touch /tmp/k3clash-run/update.lock 2>/dev/null || true
old_pid=
if [ -r /tmp/k3clash-run/pid ]; then read -r old_pid < /tmp/k3clash-run/pid; fi
/koolshare/k3clash/control.sh stop >/dev/null 2>&1 || true
if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
    kill "$old_pid" 2>/dev/null || true
    sleep 1
    kill -9 "$old_pid" 2>/dev/null || true
fi
log "安装包目录：$BASE"

mkdir -p /koolshare/k3clash /koolshare/scripts /koolshare/webs /koolshare/res /www/res \
    /jffs/scripts /koolshare/init.d /koolshare/k3clash/data/providers 2>/dev/null ||
    fail_install "创建目录失败（检查 JFFS 空间与只读状态）"

# 所有写入统一走这里，失败时给出具体目标而不是静默退出
put() {
    cp -f "$1" "$2" 2>/dev/null || fail_install "写入失败：$2（检查 JFFS 空间与权限）"
}

# 大文件（内核 13MB）先写 .new 再原子替换：写一半空间不足也不会毁掉旧内核
put_atomic() {
    cp -f "$1" "$2.new" 2>/dev/null || { rm -f "$2.new"; fail_install "写入失败：$2（检查 JFFS 空间）"; }
    mv -f "$2.new" "$2" 2>/dev/null || { rm -f "$2.new"; fail_install "替换失败：$2"; }
}

# ---------- 内核与脚本 ----------
put_atomic "$BASE/k3clash/mihomo" /koolshare/k3clash/mihomo
put "$BASE/k3clash/control.sh" /koolshare/k3clash/control.sh
put "$BASE/k3clash/geo-update.sh" /koolshare/k3clash/geo-update.sh
put "$BASE/k3clash/hook.sh" /koolshare/k3clash/hook.sh
put "$BASE/k3clash/version" /koolshare/k3clash/version

# ---------- data：规则数据库与面板随包更新，用户数据保留 ----------
KEEP_DATA=0
if [ -f /koolshare/k3clash/data/settings ]; then KEEP_DATA=1; fi
if [ "$KEEP_DATA" = "1" ]; then
    log "检测到已有配置，保留订阅与选中节点"
else
    log "首次安装，写入默认设置"
fi
# 旧版本遗留的 geoip.metadb（408KB，实为 geosite 数据，GEOIP 规则根本用不上）：
# 升级时顺手清掉，避免占着 JFFS 又被误当成 GeoIP 库。
rm -f /koolshare/k3clash/data/geoip.metadb
# GeoIP.dat 23.8MB：mihomo 的 GEOIP 规则只认这个（geoip.metadb 是 geosite 数据，
# 拿它当 GeoIP 用会导致规则 size=0、静默不匹配）。旧库已占 23.8MB，JFFS 放不下
# .new 双份，只能直接覆盖。
put "$BASE/k3clash/data/GeoIP.dat" /koolshare/k3clash/data/GeoIP.dat
put "$BASE/k3clash/data/GeoSite.dat" /koolshare/k3clash/data/GeoSite.dat
# 面板资源：先把旧目录挪走，写入失败则回滚，避免半套资源导致面板打不开
ui_old=/koolshare/k3clash/data/ui.old
rm -rf "$ui_old"
if [ -d /koolshare/k3clash/data/ui ]; then
    mv /koolshare/k3clash/data/ui "$ui_old" 2>/dev/null || true
fi
if ! cp -rf "$BASE/k3clash/data/ui" /koolshare/k3clash/data/ui 2>/dev/null; then
    rm -rf /koolshare/k3clash/data/ui
    if [ -d "$ui_old" ]; then mv "$ui_old" /koolshare/k3clash/data/ui; fi
    fail_install "写入面板资源失败（检查 JFFS 空间）"
fi
rm -rf "$ui_old"
if [ "$KEEP_DATA" != "1" ]; then
    secret=$(printf '%s' "$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)$(date +%s)$$" |
        md5sum 2>/dev/null | cut -c1-16)
    printf "enabled=0\nproxy_mode=auto\nsub_name=\nsub_url=\nsecret='%s'\n" "$secret" \
        > /koolshare/k3clash/data/settings || fail_install "写入默认设置失败（JFFS 空间不足？）"
fi

# ---------- 页面 / 资源 / 脚本 ----------
for item in "$BASE"/webs/*; do
    [ -f "$item" ] || continue
    put "$item" /koolshare/webs/
done
for item in "$BASE"/res/*; do
    [ -f "$item" ] || continue
    put "$item" /koolshare/res/
    put "$item" /www/res/
done
for item in "$BASE"/scripts/*; do
    [ -f "$item" ] || continue
    put "$item" /koolshare/scripts/
done
for item in "$BASE"/jffs/scripts/*; do
    [ -f "$item" ] || continue
    # 仅在目标不存在时写入：这些是 koolshare 引导桩，不覆盖用户已有的
    # 自定义脚本（如 services-start 里的 SSH 公钥恢复块）。
    tgt="/jffs/scripts/$(basename "$item")"
    [ -f "$tgt" ] || put "$item" "$tgt"
done

# ---------- 开机钩子与权限 ----------
put "$BASE/k3clash/hook.sh" /koolshare/init.d/V98k3clash.sh
chmod 755 /koolshare/init.d/V98k3clash.sh /koolshare/k3clash/control.sh \
    /koolshare/k3clash/geo-update.sh /koolshare/k3clash/hook.sh \
    /koolshare/k3clash/mihomo \
    /koolshare/scripts/k3clash*.sh /koolshare/scripts/uninstall_k3clash.sh 2>/dev/null || true
chmod +x /jffs/scripts/* 2>/dev/null || true
chmod 644 /koolshare/webs/Module_k3clash.asp /koolshare/res/k3clash-ui.js 2>/dev/null || true

# ---------- 软件中心注册 ----------
dbus set softcenter_module_k3clash_name=k3clash
dbus set softcenter_module_k3clash_title="K3 Clash"
dbus set softcenter_module_k3clash_description="Clash.Meta 内核 - 订阅 / 透明代理 / SOCKS / zashboard"
dbus set softcenter_module_k3clash_install=4
dbus set softcenter_module_k3clash_version=$(cat /koolshare/k3clash/version)
# 软件中心列表页的开关位（裸键 k3clash_enable）与插件真实启停（data/settings 的
# enabled）没有任何联动：一旦残留 =1，软件中心会以「插件已经开启」为由永久拒绝卸载。
# 安装时清掉，卸载保护交给 uninstall 脚本自己停内核。
dbus remove k3clash_enable 2>/dev/null || true
# 巡检 cron 由总开关驱动：hook.sh 会在开关开启时自行注册，关闭时注销；
# install.sh 不再无条件注册，避免总开关关闭后仍有定时空转。

# 已启用则按现有设置重启；首次安装默认停用，待用户填写订阅后启用
if [ -f /koolshare/k3clash/data/settings ]; then
    /koolshare/k3clash/control.sh start >/dev/null 2>&1 || true
fi
log "安装完成"
exit 0
