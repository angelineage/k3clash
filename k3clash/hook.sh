#!/bin/sh
# 开机钩子：由 install.sh 复制为 /koolshare/init.d/V98k3clash.sh
case "${0##*/}" in
    V98k3clash.sh)
        /usr/sbin/cru a K3CLASHWatch '* * * * * /koolshare/k3clash/hook.sh'
        # 开机延迟 30 秒启动（后台执行，等系统网络/存储就绪）
        /koolshare/k3clash/control.sh delayed-start >/dev/null 2>&1
        ;;
esac
# 自更新进行中时别插手：install.sh 正在替换插件文件并自行重启内核。
[ -f /tmp/k3clash-run/update.lock ] && exit 0
/koolshare/k3clash/control.sh watch >/dev/null 2>&1
