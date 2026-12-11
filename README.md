# K3 Clash

给 ASUS RT-AC3100（K3，bcm4709 / armv7l，Koolshare Merlin 384/386）做的 Clash 代理插件，
内核为自编译 **mihomo（Clash.Meta）v1.19.34**，以梅林软件中心插件形式安装，
面板地址 `Module_k3clash.asp`。

当前版本 **0.1.10**。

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
| DNS 分流 | 可选的「DNS 智能分流」：国内域名用上游网关下发的 DNS（内网域名才解析得对），国外域名走 Google / Cloudflare DoH 并经代理出口 |
| GEO 规则 | GeoIP.dat + GeoSite.dat 完整版内置，每 7 天自动检查更新（MetaCubeX 官方源，sha256 校验、原子替换），面板显示当前库日期 |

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

### 方式一：软件中心离线安装（推荐）

1. 梅林管理页 → 软件中心 → 离线安装，上传 `dist/k3clash-offline-install-x.y.z.tar.gz`。
2. 安装完成后在软件中心打开「K3 Clash」。

### 方式二：SSH 手动安装

```sh
mkdir -p /tmp/k3inst
tar xzf k3clash-offline-install-x.y.z.tar.gz -C /tmp/k3inst
sh /tmp/k3inst/k3clash/install.sh; echo "退出码: $?"
```

> 包内是 `k3clash/` 顶层目录，这是软件中心的硬要求（它按
> `/tmp/<插件名>/install.sh` 判断包名）。自己重新打包时**不要**压成扁平结构，
> 否则软件中心会报「没有找到插件的web页面」。

安装脚本会自行检查空间与包完整性，失败时会在输出和 `/tmp/upload/soft_log.txt`
里写明具体原因（例如「/jffs 剩余 12MB，至少需要 30MB」），并以非 0 退出。

**安装前空间要求**：

- `/jffs` 至少 **30MB** 可用（插件解压后约 24MB）
- `/tmp` 至少 **40MB** 可用（上传包与解压需要临时空间；重启路由器可释放内存盘）

### 首次使用顺序

1. 安装后插件默认**停用**，此时可以先导入配置，不必先打开开关。
2. 在「配置管理」导入本地 YAML，或填入订阅链接后点「更新订阅」。
3. 选中要用的配置，再打开启用开关。

> 0.1.5 起，内核未启动时也能直接导入 YAML；此前 `/tmp/k3clash` 尚未创建会导致
> 导入报 `error: yaml`（issue #1）。

外部管理面板：<http://<K3 IP>:9090/ui/>，密钥见插件面板「面板与安全」。

## 卸载

软件中心插件卡片卸载，或执行 `/koolshare/scripts/uninstall_k3clash.sh`。

## 已知限制

- 透明代理仅在路由器（主路由）模式下有效；AP / 中继模式请用 SOCKS 模式。
- bcm4709 内存有限（128MB 可用），不建议同时运行其他代理插件。
