#!/bin/sh
# K3 Clash 卸载脚本（由软件中心 ks_app_remove.sh 调用）
# 原则：每一步都尽力而为，任何单点失败都不中断卸载 —— 半卸载比卸载不干净更难处理。
export PATH=/koolshare/bin:/koolshare/scripts:/sbin:/usr/sbin:/bin:/usr/bin

target=/koolshare/k3clash
run=/tmp/k3clash-run
chain=K3CLASH

say() { echo "[k3clash] $*"; }

# ---------- 1. 让 cron 巡检让路 ----------
# 否则卸载过程中 watch 可能把内核又拉起来，rm -rf 一半遇到正在写入的进程。
mkdir -p "$run" 2>/dev/null
: > "$run/update.lock" 2>/dev/null

# ---------- 2. 停内核 + 摘防火墙链 ----------
say "停止内核与防火墙规则"
if [ -x "$target/control.sh" ]; then
    "$target/control.sh" stop >/dev/null 2>&1
fi

# ---------- 3. 兜底杀残留内核 ----------
# pid 文件被删/内核被手动 kill 后 control.sh stop 找不到进程，会留下监听 7890 的孤儿，
# 重装时端口被占。按 /proc/*/cmdline 的 argv[0] 精确匹配二进制路径（不用 ps|grep）。
for d in /proc/[0-9]*; do
    [ "$(tr '\000' '\n' < "$d/cmdline" 2>/dev/null | head -n 1)" = "$target/mihomo" ] || continue
    pid=${d#/proc/}
    case "$pid" in ''|*[!0-9]*) continue ;; esac
    say "清理残留内核进程 $pid"
    kill "$pid" 2>/dev/null
    sleep 1
    kill -9 "$pid" 2>/dev/null
done

# ---------- 4. 兜底摘链 ----------
# control.sh 不可用或 /tmp 已清空时，PREROUTING 里可能还挂着跳到 K3CLASH 的规则，
# 链在但内核已停 = 全网断流，必须无条件清掉。
for lan in br0 br1 eth0 eth1 eth2; do
    while iptables -t nat -D PREROUTING -i "$lan" -j "$chain" 2>/dev/null; do :; done
done
while iptables -t nat -D PREROUTING -j "$chain" 2>/dev/null; do :; done
iptables -t nat -F "$chain" 2>/dev/null
iptables -t nat -X "$chain" 2>/dev/null

# ---------- 5. 删定时任务与文件 ----------
cru d K3CLASHWatch 2>/dev/null

rm -f /koolshare/init.d/V98k3clash.sh /koolshare/init.d/N98k3clash.sh 2>/dev/null
rm -f /koolshare/webs/Module_k3clash.asp 2>/dev/null
rm -f /koolshare/res/k3clash-ui.js /koolshare/res/k3clash-logo.png \
    /koolshare/res/icon-k3clash.png 2>/dev/null
rm -f /www/res/k3clash-ui.js /www/res/k3clash-logo.png /www/res/icon-k3clash.png 2>/dev/null
rm -f /koolshare/scripts/k3clash_api.sh 2>/dev/null

say "删除插件目录"
rm -rf "$target" 2>/dev/null
rm -rf "$run" 2>/dev/null

# ---------- 6. 清软件中心注册项 ----------
# softcenter_module_k3clash_* 是软件中心的安装登记；
# 裸键 k3clash_enable 是列表页开关位 —— 残留 =1 会让卸载被永久拒绝（本次故障根因）。
for key in md5 version install description name title; do
    dbus remove "softcenter_module_k3clash_$key" 2>/dev/null
done
dbus remove k3clash_enable 2>/dev/null
dbus remove k3clash_version 2>/dev/null

# 最后删自己（软件中心第 5 步还会按前缀扫一遍，这里先删干净）
rm -f /koolshare/scripts/uninstall_k3clash.sh 2>/dev/null

say "K3 Clash 已卸载（插件配置与订阅已随目录删除）"
exit 0
