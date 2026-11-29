# K3 Clash

给 ASUS RT-AC3100（K3，bcm4709 / armv7l，Koolshare Merlin 384/386）做的 Clash 代理插件，
内核为自编译 **mihomo（Clash.Meta）v1.19.34**，以梅林软件中心插件形式安装，
面板地址 `Module_k3clash.asp`。

当前版本 **0.1.4**。

## 内核说明（bcm4709 专用优化）

- GOARM=5 软浮点（bcm4709 无 NEON/VFPv4-D32，GOARM=7 会 SIGILL）
- `-tags with_low_memory`：中继缓冲 32K→16K、UDP 16K→8K，降低内存占用
- 不带 `with_gvisor`（TUN 栈，本插件不用 TUN，纯死代码）
- `-ldflags "-s -w"` + UPX 4.2.4 压缩，55MB → 13MB
- 运行时注入 `GOGC=50`（实测 RSS ~81MB，50 个节点全 xhttp 订阅）

## 功能

| 功能 | 说明 |
| --- | --- |
| 工作模式 | 自动 / 透明代理（网关）/ SOCKS，分段按钮即改即存 |
| AP 模式保护 | 路由器处于 AP / 中继模式时拒绝透明代理（二层桥接下不生效），自动降级 SOCKS |
| 插件互斥 | 与 k3xray 双向互斥，任一方内核运行时另一方拒绝启动 |
| 订阅管理 | 多订阅（mihomo proxy-providers，86400s 自动更新 + 手动刷新） |
| YAML 管理 | 本地 YAML 导入 / 编辑 / 导出 / 切换，改前自动备份、`mihomo -t` 预检、失败回滚 |
| 外部面板 | 内置 zashboard v3.30（含 3D 地球视图），`http://<K3>:9090/ui/` |
| 日志 | 增量拉取插件日志 + mihomo 内核日志，分级着色 |
| 自愈 | 每分钟 cron 巡检拉起内核与防火墙；开机延迟 30 秒启动；启动锁防并发双内核 |
| GEO 规则 | GeoSite.dat 内置 + geoip-lite.metadb（cn + private，408KB） |

## 目录结构

```
k3clash/           插件主体（control.sh、hook.sh、内核 mihomo、data 规则库与面板）
res/               前端 JS 与图片
scripts/           软件中心 API 与卸载脚本
webs/              Module_k3clash.asp 面板
jffs/scripts/      koolshare 引导桩（安装时不覆盖已有文件）
install.sh         离线安装脚本
dist/              打包好的离线安装包
```

## 安装

1. 梅林管理页 → 软件中心 → 离线安装，上传 `dist/k3clash-offline-install-0.1.4.tar.gz`。
2. 安装完成后在软件中心打开「K3 Clash」，填入订阅链接，启用即可。
3. 外部管理面板：<http://<K3 IP>:9090/ui/>，密钥见插件面板「面板与安全」。

## 卸载

软件中心插件卡片卸载，或执行 `/koolshare/scripts/uninstall_k3clash.sh`。

## 已知限制

- 透明代理仅在路由器（主路由）模式下有效；AP / 中继模式请用 SOCKS 模式。
- bcm4709 内存有限（128MB 可用），不建议同时运行其他代理插件。
