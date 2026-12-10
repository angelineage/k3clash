#!/bin/sh
# K3 Clash 规则数据库更新器（独立脚本，由 control.sh 后台触发）
# 走 mihomo 代理出口下载 GeoIP.dat / GeoSite.dat，sha256 校验通过后原子替换。
# 失败静默保留旧库，绝不删除或改写 control.sh。

export PATH=/koolshare/bin:/koolshare/scripts:/sbin:/usr/sbin:/bin:/usr/bin

root=/koolshare/k3clash
data=$root/data
run=/tmp/k3clash-run
geoip_dat=$data/GeoIP.dat
geosite_dat=$data/GeoSite.dat
geo_ver=$data/geo-version
geo_check=$data/geo-lastcheck
geo_lock=$run/geo-update.lock

BASE='https://github.com/MetaCubeX/meta-rules-dat/releases/latest/download'
API='https://api.github.com/repos/MetaCubeX/meta-rules-dat/releases/latest'
CONTROL=$root/control.sh

log() {
    printf '%s [%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" "$2" >> "$run/plugin.log" 2>/dev/null
}

proxy_url() { printf 'http://127.0.0.1:7890'; }
wget_through_proxy() {
    http_proxy=$(proxy_url) https_proxy=$(proxy_url) \
        wget -q -T 180 --tries=2 -O "$1" "$2" 2>/dev/null
}
text_through_proxy() {
    http_proxy=$(proxy_url) https_proxy=$(proxy_url) \
        wget -q -T 30 -O - "$1" 2>/dev/null
}

# 当前本地版本
local_version() {
    local v
    v=$(cat "$geo_ver" 2>/dev/null)
    case "$v" in *'|'*) printf '%s' "${v%%|*}" ;; *)
        date -r "$geosite_dat" +%Y-%m-%d 2>/dev/null || date +%Y-%m-%d ;;
    esac
}

# 远端版本：MetaCubeX 的 tag 恒为 "latest"，真实日期在 published_at 里。
# published_at: 2026-12-09T06:56:06Z → 2026-12-09
remote_version() {
    local raw pub try
    # 代理出口间歇可用，重试 4 次
    try=0
    while [ "$try" -lt 4 ]; do
        try=$((try + 1))
        raw=$(text_through_proxy "$API")
        pub=$(printf '%s' "$raw" | awk -F'"' '/"published_at"/{print $4; exit}' 2>/dev/null)
        case "$pub" in
            *T*) printf '%s' "${pub%%T*}"; return 0 ;;
        esac
        sleep 2
    done
    printf ''
}

fetch_one() {
    # 下载到 data 同目录的临时文件，使后续 mv 是同一文件系统内的原子 rename
    local name=$1 want_sha=$2 sha try got
    local dest="$data/${name}.dl"
    [ -n "$want_sha" ] || return 1
    try=0
    while [ "$try" -lt 4 ]; do
        try=$((try + 1))
        rm -f "$dest"
        wget_through_proxy "$dest" "${BASE}/${name}" || :
        [ -s "$dest" ] || { log 警告 "  ${name} 第${try}次下载：空文件"; sleep 2; continue; }
        got=$(wc -c < "$dest" 2>/dev/null || echo 0)
        sha=$(sha256sum "$dest" 2>/dev/null | awk '{print $1}')
        if [ "$sha" = "$want_sha" ]; then
            log 信息 "  ${name} 第${try}次下载成功（$got 字节）"
            return 0
        fi
        log 警告 "  ${name} 第${try}次：大小 $got，sha 不符"
    done
    rm -f "$dest"
    return 1
}

# 互斥：已有更新进程在跑就退出
if [ -f "$geo_lock" ]; then
    lpid=$(cat "$geo_lock" 2>/dev/null)
    case "$lpid" in ''|*[!0-9]*) rm -f "$geo_lock" ;; *)
        kill -0 "$lpid" 2>/dev/null && exit 0
        rm -f "$geo_lock" ;; esac
fi
printf '%s\n' "$$" > "$geo_lock" 2>/dev/null
trap 'rm -f "$geo_lock"' EXIT INT TERM

rv=$(remote_version)
if [ -z "$rv" ]; then
    log 警告 "规则库检查：无法获取远端版本（代理不可用？），保留旧库"
    printf '%s\n' "$(date +%s)" > "$geo_check" 2>/dev/null
    exit 1
fi
lv=$(local_version)
if [ -n "$lv" ] && [ "$lv" = "$rv" ]; then
    log 信息 "规则库已是最新版本（$rv）"
    printf '%s\n' "$(date +%s)" > "$geo_check" 2>/dev/null
    exit 0
fi
log 信息 "规则库发现新版本：$rv（本地 $lv），经代理更新中"

get_sha() {
    local s try=0
    while [ "$try" -lt 4 ]; do
        try=$((try + 1))
        s=$(text_through_proxy "${BASE}/$1.sha256sum" | awk '{print $1}')
        case "$s" in *[!0-9a-f]*|'') sleep 2 ;; *) printf '%s' "$s"; return 0 ;; esac
    done
    printf ''
}

changed=0
want_sha=$(get_sha geosite.dat)
if [ -n "$want_sha" ] && fetch_one geosite.dat "$want_sha"; then
    mv -f "$data/geosite.dat.dl" "$geosite_dat" 2>/dev/null && {
        changed=1; log 信息 "规则库 GeoSite.dat 已更新"; }
else
    log 警告 "规则库 GeoSite.dat 下载/校验失败，保留旧库"
fi

want_sha=$(get_sha geoip.dat)
if [ -n "$want_sha" ] && fetch_one geoip.dat "$want_sha"; then
    mv -f "$data/geoip.dat.dl" "$geoip_dat" 2>/dev/null && {
        changed=1; log 信息 "规则库 GeoIP.dat 已更新"; }
else
    log 警告 "规则库 GeoIP.dat 下载/校验失败，保留旧库"
fi

printf '%s\n' "$(date +%s)" > "$geo_check" 2>/dev/null

if [ "$changed" = 1 ]; then
    printf '%s|0|0\n' "$rv" > "$geo_ver" 2>/dev/null
    log 信息 "规则库版本记录：$rv"
    # 重启内核让新库生效（调用 control.sh 的 restart，它是稳定的）
    [ -x "$CONTROL" ] && "$CONTROL" restart >/dev/null 2>&1 || \
        log 警告 "规则库已更新，但内核重启失败，下次启动生效"
fi
exit 0
