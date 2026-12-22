<!doctype html>
<html lang="zh-CN">
<head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <meta name="referrer" content="same-origin">
    <title>K3 Clash</title>
    <link rel="icon" href="/res/k3clash-logo.png">
    <link rel="stylesheet" href="/index_style.css">
    <link rel="stylesheet" href="/form_style.css">
    <style>
html { background-color: #21333e; }
body.k3-page { background-color: #21333e; }

.k3-layout {
    box-sizing: border-box;
    display: grid;
    grid-template-columns: 17px 202px minmax(0, 1fr);
    align-items: start;
    width: 998px;
    max-width: 100%;
    margin: 0 auto 20px;
}
.k3-layout:not(:has(#mainMenu > *)):not(:has(#subMenu > *)) { grid-template-columns: minmax(0, 1fr); }
.k3-layout:not(:has(#mainMenu > *)):not(:has(#subMenu > *)) > .k3-gutter { display: none; }
.k3-sidebar:has(#mainMenu:empty):has(#subMenu:empty), #tabMenu:empty, #footer:empty { display: none; }
.k3-workspace { min-width: 0; margin-right: 15px; }

.k3-panel {
    --surface: #34454e;
    --inset: #273941;
    --ink: #f3f7f8;
    --muted: #becdd3;
    --line: #516974;
    --accent: #82d9ef;
    --danger: #ffb6b3;
    --success: #8de8ac;
    --metric-value: #ffdc75;
    color-scheme: dark;
    box-sizing: border-box;
    color: var(--ink);
    font: 14px/1.5 "Microsoft YaHei", Arial, sans-serif;
    background: linear-gradient(152deg, #4b5c62, #3b4c55 40%, #35474f);
    border: 1px solid #5a6f7a;
    border-radius: 8px;
    padding: 16px;
    box-shadow: 0 8px 22px #101e274d;
}
.k3-panel *, .k3-panel *::before, .k3-panel *::after { box-sizing: border-box; }
.k3-panel a { color: var(--accent); text-decoration: none; }
.k3-panel a:hover { text-decoration: underline; }
.k3-panel h1 { margin: 0; font-size: 26px; line-height: 1.2; letter-spacing: -.35px; }
.k3-panel h2 { margin: 0; font-size: 16px; font-weight: 700; }
.k3-panel p { margin: 5px 0 0; }
.k3-panel .row, .k3-panel .actions, .k3-brand { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }
.k3-panel .row { justify-content: space-between; }
.k3-back { font-size: 12px; }
.k3-header { margin: 10px 0 18px; padding: 4px 2px; }
.k3-brand img { border-radius: 8px; }
.k3-versions { display: flex; flex-wrap: wrap; gap: 6px; }
.k3-panel .k3-versions p {
    margin: 0;
    padding: 4px 9px;
    border-radius: 5px;
    border: 1px solid #627984;
    background: #30434c;
    color: #d1e2e9;
    font: 12px/1.45 Consolas, monospace;
}
.k3-panel .k3-versions button {
    margin: 0;
    padding: 4px 9px;
    border-radius: 5px;
    border: 1px solid #627984;
    background: #30434c;
    color: #d1e2e9;
    font: 12px/1.45 Consolas, monospace;
    cursor: pointer;
}
.k3-panel .k3-versions button:hover { border-color: var(--accent); }
.k3-panel .k3-versions #plugin-version.update-available {
    border-color: #e6a23c;
    color: #ffd28a;
    animation: k3clash-update-pulse 1.6s ease-in-out infinite;
}
@keyframes k3clash-update-pulse {
    0%, 100% { box-shadow: 0 0 0 0 #e6a23c60; }
    50% { box-shadow: 0 0 0 4px #e6a23c30; }
}
.k3-panel section {
    margin: 0 0 11px;
    padding: 12px 14px;
    background: var(--surface);
    border: 1px solid var(--line);
    border-radius: 6px;
}
.k3-panel section:last-child { margin-bottom: 0; }
.k3-panel .hint, .k3-panel .endpoint, .k3-panel label { color: var(--muted); font-size: 12px; }
.k3-panel .service-state { display: flex; align-items: baseline; gap: 7px; color: var(--muted); font-size: 12px; }
.k3-panel .service-state::before { content: ""; flex: 0 0 7px; height: 7px; border-radius: 50%; background: #9eafb5; }
.k3-panel .service-state[data-state="running"]::before { background: var(--success); }
.k3-panel .service-state[data-state="waiting"]::before { background: #ffe097; }
.k3-panel .service-state[data-state="failed"]::before { background: var(--danger); }
.service-title-row { align-items: baseline; justify-content: flex-start; gap: 12px; }
.service-title-row #status { margin: 0; }
.status-config { font-size: 12px; overflow-wrap: anywhere; min-width: 0; }
.status-config-label { color: #c9c9c9; }
.status-config-name { color: #ffd76a; font-weight: 700; cursor: pointer; }
.status-config-name:hover { text-decoration: underline; }
.k3-panel .mode-badge {
    padding: 2px 8px; border: 1px solid var(--line); border-radius: 999px;
    background: var(--inset); color: var(--muted); font-size: 11px; font-weight: 700; white-space: nowrap;
}
.k3-panel .mode-badge[data-state="socks"] { border-color: #4d86a3; color: #9fdcf5; }
.k3-panel .mode-badge[data-state="gateway"] { border-color: #4d9a72; color: #a9ecc4; }
.k3-panel .mode-badge[data-state="off"] { border-color: #7a6a4d; color: #e8d4a4; }
.endpoint-grid { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 8px; margin: 10px 0 0; padding: 0; list-style: none; }
@media (max-width: 560px) { .endpoint-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); } }
.live-grid { grid-template-columns: repeat(4, minmax(0, 1fr)); margin-top: 8px; }
@media (max-width: 560px) { .live-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); } }
.live-grid .endpoint-card dt { font-size: 11px; }
.live-grid .endpoint-card dd { font-size: 14px; }
.k3-ticker {
    overflow: hidden; white-space: nowrap; margin: 0 0 12px; padding: 6px 10px;
    background: var(--inset); border: 1px solid var(--line); border-radius: 5px;
    color: var(--muted); font: 12px/1.6 Consolas, "Microsoft YaHei", monospace;
}
.k3-ticker-inner { display: inline-block; padding-left: 100%; animation: k3-ticker 16s linear infinite; }
@keyframes k3-ticker { from { transform: translateX(0); } to { transform: translateX(-100%); } }
@media (prefers-reduced-motion: reduce) { .k3-ticker-inner { animation: none; padding-left: 0; } }
.endpoint-card { display: flex; flex-direction: column; gap: 2px; min-width: 0; padding: 7px 9px; background: var(--inset); border: 1px solid var(--line); border-radius: 5px; }
.endpoint-card dt { color: var(--muted); font-size: 12px; }
.endpoint-card dd { margin: 0; color: var(--metric-value); font: 13px Consolas, monospace; font-weight: 700; overflow-wrap: anywhere; }
#endpoint-geo { cursor: pointer; user-select: none; border-radius: 4px; transition: background .15s, color .15s; }
#endpoint-geo:hover { background: #354a54; color: var(--accent); }
#endpoint-geo:active { background: #2a3c44; }
#endpoint-geo.busy { cursor: progress; color: var(--accent); animation: geo-pulse 1.2s ease-in-out infinite; }
@keyframes geo-pulse { 50% { opacity: .5; } }
@media (prefers-reduced-motion: reduce) { #endpoint-geo.busy { animation: none; } }
.k3-panel .k3-brand .toggle { display: flex; align-items: center; gap: 6px; margin: 0 0 0 6px; white-space: nowrap; }
.k3-tabs { display: flex; align-items: center; gap: 4px; margin: 0 0 12px; padding: 0 2px; border-bottom: 1px solid var(--line); }
.k3-tabs button {
    background: transparent; border: none; border-bottom: 2px solid transparent; border-radius: 6px 6px 0 0;
    min-height: 34px; padding: 6px 14px; font-size: 13px; font-weight: 700; color: var(--muted); cursor: pointer;
}
.k3-tabs button:hover { background: #3d515b; color: var(--ink); }
.k3-tabs button[aria-selected="true"] { color: var(--accent); border-bottom-color: var(--accent); }
.k3-tabs #log-popout { margin-left: auto; font-size: 12px; white-space: nowrap; }
.k3-panel .toggle.mini { margin: 0; }
.k3-panel .toggle.mini span { font-size: 12px; color: var(--muted); }
.k3-panel .bypass-row { margin: 6px 0; }
.k3-panel .bypass-row .toggle { display: flex; align-items: center; gap: 6px; margin: 0; white-space: nowrap; }
.k3-panel .bypass-row .hint { margin: 0; }
body[data-view="log"] [data-view="run"],
body[data-view="log"] [data-view="config"],
body[data-view="run"] [data-view="log"],
body[data-view="run"] [data-view="config"],
body[data-view="config"] [data-view="log"],
body[data-view="config"] [data-view="run"] { display: none !important; }
body[data-view="log"] main.k3-panel { display: flex; flex-direction: column; min-height: calc(100vh - 130px); }
body[data-view="log"] section[data-view="log"] { flex: 1; display: flex; flex-direction: column; }
body[data-view="log"] .activity-output { flex: 1; max-height: none; }
.activity-output .ln { display: block; }
.activity-output .ln-warn { color: #ffe097; }
.activity-output .ln-err { color: var(--danger); }
.activity-output .ln-sys { color: var(--accent); font-weight: 700; }
.activity-output .ln-none { color: var(--muted); }
.k3-panel .toggle input {
    appearance: none; width: 36px; height: 20px; margin: 0; flex: 0 0 36px; position: relative;
    cursor: pointer; border: 1px solid #8095a0; border-radius: 11px; background: #45575f;
}
.k3-panel .toggle input::before {
    content: ""; position: absolute; top: 3px; left: 3px; width: 12px; height: 12px;
    background: #edf6f9; border-radius: 50%; transition: transform .15s ease;
}
.k3-panel .toggle input:checked { background: #19779a; border-color: #6698aa; }
.k3-panel .toggle input:checked::before { transform: translateX(16px); }
.k3-panel .toggle input:disabled, .k3-panel button:disabled { opacity: .57; cursor: default; }
.k3-panel :focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
.k3-panel label { display: block; margin-top: 8px; }
.k3-panel button, .k3-panel textarea, .k3-panel input, .k3-panel select { font: inherit; color: inherit; }
.k3-panel button {
    padding: 4px 10px; border: 1px solid #72868f; border-radius: 5px;
    background: linear-gradient(#4c626c, #374c56); cursor: pointer; font-size: 12px; min-height: 28px;
}
.k3-panel button:hover:not(:disabled) { background: #4b7081; border-color: #a1cad8; }
.k3-panel button.primary { background: linear-gradient(#257b9a, #195c75); border-color: #6e9eaf; }
.seg-group { display: inline-flex; border: 1px solid #a1cad8; border-radius: 6px; overflow: hidden; }
.seg-group .seg-btn {
    border: 0; border-radius: 0; background: transparent; min-height: 28px;
    padding: 3px 12px; font-size: 12px; font-weight: 700; line-height: 1; cursor: pointer;
}
.seg-group .seg-btn + .seg-btn { border-left: 1px solid #a1cad8; }
.seg-group .seg-btn:hover:not(:disabled):not(.selected) { background: #4b7081; }
.seg-group .seg-btn.selected { background: linear-gradient(#257b9a, #195c75); color: #fff; font-weight: 500; }
.k3-panel select, .k3-panel input, .k3-panel textarea {
    background: #25363f; border: 1px solid #667d88; border-radius: 5px; padding: 4px 7px;
}
.k3-panel textarea { display: block; width: 100%; margin: 5px 0 9px; padding: 7px 8px; resize: vertical; }
.k3-panel .field-grid { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 5px 12px; margin: 8px 0; }
.k3-panel .field-grid input, .k3-panel .field-grid select { display: block; width: 100%; margin-top: 4px; }
.k3-panel .field-grid .wide { grid-column: 1 / -1; }
.k3-panel .field-grid > .actions { align-items: flex-end; }
.k3-panel #options .actions { margin-top: 8px; }
.k3-panel .workmode-row { grid-template-columns: auto minmax(0, 1fr); align-items: center; margin: 4px 0; }
.k3-panel .workmode-inline { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }
.k3-panel .workmode-inline .mode-badge { margin-left: auto; }
section[aria-labelledby="workmode-title"] { padding: 10px 12px; }
.k3-panel .mode-guide { margin-top: 8px; padding: 8px 10px; border: 1px solid var(--line); border-radius: 6px; background: var(--inset); }
.k3-panel .mode-guide h3 { margin: 0 0 6px; font-size: 13px; color: var(--ink); }
.k3-panel .mode-endpoint { display: flex; flex-wrap: wrap; gap: 8px 22px; margin: 0 0 10px; }
.k3-panel .mode-endpoint div { display: flex; align-items: baseline; gap: 6px; }
.k3-panel .mode-endpoint dt { color: var(--muted); font-size: 12px; }
.k3-panel .mode-endpoint dd { margin: 0; }
.k3-panel .mode-steps { margin: 0; padding-left: 18px; font-size: 12px; line-height: 1.75; color: #c6d5db; }
.k3-panel .mode-steps li + li { margin-top: 2px; }
.k3-panel .mode-guide code {
    padding: 1px 5px; border: 1px solid #4d6270; border-radius: 4px; background: #22343d;
    color: #b7e6ff; font: 12px/1.5 Consolas, monospace;
}
.k3-panel .mode-guide .hint { margin: 8px 0 0; }
.k3-panel .mode-guide .error { margin: 8px 0 0; }
.k3-panel .zashboard-entry { display: flex; flex-wrap: wrap; align-items: center; gap: 10px; margin-top: 8px; }
.k3-panel .zashboard-entry code { font: 13px Consolas, monospace; color: #b7e6ff; overflow-wrap: anywhere; }
.k3-panel .zashboard-entry a { font: 13px Consolas, monospace; color: var(--accent); overflow-wrap: anywhere; }
.k3-panel .config-list { display: flex; flex-direction: column; gap: 6px; margin: 10px 0 4px; }
.k3-panel .cfg-row {
    display: flex; align-items: center; gap: 8px; flex-wrap: wrap;
    padding: 8px 10px; background: var(--inset); border: 1px solid var(--line); border-radius: 5px;
}
.k3-panel .cfg-main { display: flex; flex-direction: column; gap: 2px; min-width: 0; flex: 1; }
.k3-panel .cfg-name { font-size: 13px; font-weight: 700; color: var(--ink); overflow-wrap: anywhere; }
.k3-panel .cfg-meta { font: 11px Consolas, monospace; color: var(--muted); overflow-wrap: anywhere; }
.k3-panel .cfg-active { color: var(--success); font-size: 12px; font-weight: 700; white-space: nowrap; }
.k3-panel .cfg-row.is-active { border-color: #4d9a72; box-shadow: inset 3px 0 0 #4d9a72; }
.k3-panel .config-actions { margin-top: 8px; }
.k3-panel .cfg-form { margin-top: 10px; padding: 10px; border: 1px dashed var(--line); border-radius: 6px; background: var(--inset); }
.k3-panel .cfg-form .actions { margin-top: 6px; }
.k3-panel .yaml-import { margin-top: 10px; padding-top: 10px; border-top: 1px dashed var(--line); }
.k3-panel .secret-row { margin-top: 10px; }
.k3-panel .secret-row label { margin-top: 0; white-space: nowrap; }
.k3-panel .activity-output {
    margin: 8px 0 0; padding: 8px 10px; border: 1px solid var(--line); border-radius: 5px;
    background: var(--inset); min-height: 6em; max-height: min(62vh, 36rem); overflow: auto;
    white-space: pre-wrap; overflow-wrap: anywhere;
    font: 12px/1.65 Consolas, "Microsoft YaHei", monospace;
}
.k3-panel #feedback { white-space: pre-line; }
.k3-panel .error { color: var(--danger); }
.k3-panel [hidden] { display: none !important; }
@media (max-width: 740px) {
    .k3-layout { display: block; padding: 0 8px; }
    .k3-gutter, .k3-sidebar, #tabMenu { display: none; }
    .k3-panel { padding: 12px; }
}
@media (max-width: 550px) {
    .k3-panel .field-grid, .endpoint-grid { grid-template-columns: 1fr; }
}
@media (prefers-reduced-motion: reduce) { .k3-panel .toggle input::before { transition: none; } }
    </style>
    <script src="/state.js"></script>
    <script src="/help.js"></script>
    <script src="/general.js"></script>
    <script src="/popup.js"></script>
    <script src="/js/jquery.js"></script>
    <script src="/form.js"></script>
    <script defer src="/res/k3clash-ui.js?v=0.1.11"></script>
</head>
<body class="k3-page">
<div id="TopBanner"></div>
<div id="Loading" class="popup_bg"></div>
<div class="k3-layout">
<div class="k3-gutter" aria-hidden="true"></div>
<aside class="k3-sidebar">
    <div id="mainMenu"></div>
    <div id="subMenu"></div>
</aside>
<div class="k3-workspace">
<div id="tabMenu" class="submenuBlock"></div>
<main class="k3-panel">
    <a class="k3-back" href="/Module_Softcenter.asp">‹ 软件中心</a>
    <header class="k3-header row">
        <div class="k3-brand">
            <img src="/res/k3clash-logo.png" width="48" height="48" alt="">
            <h1>K3 Clash</h1>
            <label class="toggle"><input type="checkbox" id="enabled" role="switch" disabled><span>启用代理</span></label>
        </div>
        <div class="k3-versions">
            <button type="button" id="plugin-version" title="检查新版本">插件 …</button>
            <p id="core-version">内核 …</p>
        </div>
    </header>

    <div id="ticker" class="k3-ticker" aria-label="最新日志"><span id="ticker-text" class="k3-ticker-inner">读取插件日志…</span></div>

    <nav class="k3-tabs" role="tablist" aria-label="插件视图">
        <button id="tab-run" type="button" role="tab" aria-selected="true">运行状态</button>
        <button id="tab-config" type="button" role="tab" aria-selected="false">配置管理</button>
        <button id="tab-log" type="button" role="tab" aria-selected="false">运行日志</button>
        <a id="log-popout" href="/Module_k3clash.asp#log" target="_blank" rel="noopener" hidden>新标签页打开 ↗</a>
    </nav>

    <section aria-label="运行状态" data-view="run">
        <div class="row service-title-row">
            <p id="status" class="service-state">
                <span id="status-text" role="status">读取服务状态…</span>
            </p>
            <span id="status-config" class="status-config" hidden>
                <span class="status-config-label">当前配置：</span><span id="status-config-name" class="status-config-name" role="button" tabindex="0" title="点击跳转到配置管理">—</span>
            </span>
        </div>
        <dl class="endpoint-grid" aria-label="服务端口">
            <div class="endpoint-card"><dt>SOCKS5 / HTTP 混合代理</dt><dd id="endpoint-mixed">—</dd></div>
            <div class="endpoint-card"><dt>外部控制（REST API）</dt><dd id="endpoint-controller">—</dd></div>
            <div class="endpoint-card"><dt>规则数据库（点击检查更新）</dt><dd id="endpoint-geo" role="button" tabindex="0" title="点击检查规则库更新">—</dd></div>
        </dl>
    </section>

    <section aria-labelledby="workmode-title" data-view="run">
        <div class="field-grid workmode-row">
            <div class="workmode-inline">
                <div class="seg-group" id="proxy-mode" role="group" aria-label="工作模式">
                    <button type="button" class="seg-btn" data-mode="auto" disabled>自动</button>
                    <button type="button" class="seg-btn" data-mode="gateway" disabled>透明代理</button>
                    <button type="button" class="seg-btn" data-mode="socks" disabled>SOCKS</button>
                </div>
                <span id="workmode-badge" class="mode-badge">—</span>
            </div>
        </div>
        <p class="hint">切换工作模式后立即保存并重启内核生效。</p>
        <div class="actions bypass-row">
            <label class="toggle"><input type="checkbox" id="bypass-chn" role="switch" disabled><span>大陆直连绕过内核</span></label>
            <span id="bypass-chn-info" class="hint">—</span>
        </div>
        <p class="hint">开启后，目标为中国大陆 IP 的 TCP 连接由内核 NAT 直通、不进 Clash 用户态，降低 CPU 占用；网段列表每 7 天自动更新。注意：强制代理名单对「解析到大陆 IP 的目标」不生效；国外流量与 fake-ip 域名不受影响。</p>
        <div class="actions bypass-row">
            <label class="toggle"><input type="checkbox" id="dns-split" role="switch" disabled><span>DNS 智能分流</span></label>
            <span id="dns-split-info" class="hint">—</span>
        </div>
        <p class="hint">开启后：国内域名（含公司内网）走上级网关下发的 DNS，国外域名走 Google / Cloudflare DoH（经代理出口）。适合公司内网域名被公网 DNS 解析错误时使用。关闭则恢复插件托管的阿里 DoH。</p>
        <div id="workmode-guide" class="mode-guide">
            <div id="guide-socks" class="mode-guide-block" hidden>
                <dl class="mode-endpoint">
                    <div><dt>代理</dt><dd>SOCKS5 / HTTP · 无认证</dd></div>
                    <div><dt>地址</dt><dd><code id="guide-socks-host">—</code> : <code id="guide-socks-port">7890</code></dd></div>
                </dl>
                <ol class="mode-steps">
                    <li>Windows / macOS / iOS / Android：系统网络设置里选 SOCKS5，填上面的地址与端口（手机在 Wi-Fi 高级设置里改）。</li>
                    <li>浏览器插件（SwitchyOmega 等）：选 SOCKS5，勾选“使用远程 DNS（socks5h）”避免 DNS 泄露。</li>
                </ol>
                <p class="hint">只有填了代理的设备走 Clash 内核，其余设备仍经原网关上网。</p>
            </div>
            <div id="guide-gateway" class="mode-guide-block" hidden>
                <ol class="mode-steps">
                    <li>客户端默认网关指向本机 LAN 地址 <code id="guide-gw-host">—</code>；本机作主路由时保持 DHCP 自动获取即可。</li>
                    <li>流量由防火墙自动接管（TCP 透明代理 + DNS 劫持），客户端不用填代理。</li>
                </ol>
                <p id="guide-gateway-warn" class="error" hidden>当前路由器工作在 AP / 中继模式：二层桥接下客户端流量不经过本机三层转发，透明代理不会生效。请改用「仅 SOCKS」，或把本机切回路由器模式后再用此模式。</p>
            </div>
            <div id="guide-off" class="mode-guide-block" hidden>
                <p class="hint">代理已关闭。启用后按所选工作模式生效：网关模式自动接管，SOCKS 模式在 <code>7890</code> 端口等待客户端连接。</p>
            </div>
        </div>
    </section>

    <section aria-labelledby="options-title" data-view="config">
        <h2 id="options-title">配置管理</h2>
        <div id="config-list" class="config-list"></div>
        <p id="config-empty" class="hint" hidden>还没有可用配置：先添加订阅链接，或导入本地 YAML。列表里点「使用」即切换并重启内核生效。</p>
        <div class="actions config-actions">
            <button class="primary" id="btn-add-sub" type="button" disabled>＋ 添加订阅</button>
            <button id="btn-add-yaml" type="button" disabled>＋ 导入 YAML</button>
        </div>
        <div id="sub-form" class="cfg-form" hidden>
            <div class="field-grid">
                <label>订阅名称<input id="sub-name" type="text" maxlength="48" autocomplete="off" spellcheck="false" placeholder="例如 我的机场"></label>
                <label>订阅地址（Clash 订阅链接）<input id="sub-url" type="url" maxlength="2048" autocomplete="off" spellcheck="false" placeholder="https://…"></label>
            </div>
            <div class="actions">
                <button class="primary" id="sub-add" type="button" disabled>添加</button>
                <button id="sub-form-close" type="button">收起</button>
            </div>
        </div>
        <div id="yaml-form" class="cfg-form" hidden>
            <p class="hint">导入本地 YAML：文件中的端口、DNS、外部控制参数由插件接管，节点与规则按原样生效。导入时会用内核预检，解析不过的配置不会被收下。</p>
            <input type="file" id="yaml-file" accept=".yaml,.yml" hidden>
            <div class="actions">
                <button id="yaml-pick" type="button" disabled>选择 YAML 文件…</button>
                <span id="yaml-file-name" class="hint">未选择文件</span>
            </div>
            <textarea id="yaml-text" rows="4" spellcheck="false" placeholder="也可以把 YAML 内容直接粘贴到这里"></textarea>
            <div class="actions">
                <button class="primary" id="yaml-import" type="button" disabled>导入</button>
                <button id="yaml-form-close" type="button">收起</button>
            </div>
        </div>
        <div id="yaml-editor" class="cfg-form" hidden>
            <p class="hint">编辑 YAML：<b id="editor-name">—</b>（保存时自动用内核预检，解析不会被收下时保留原配置不变）</p>
            <textarea id="editor-text" rows="16" spellcheck="false" autocapitalize="off" autocorrect="off"></textarea>
            <div class="actions">
                <button class="primary" id="editor-save" type="button">保存</button>
                <button id="editor-cancel" type="button">取消</button>
            </div>
        </div>
    </section>

    <section aria-labelledby="custom-title" data-view="config">
        <h2 id="custom-title">自定义分流名单</h2>
        <p class="hint">每行一个域名 / IP / CIDR，或 Clash 规则表达式（例如 <code>DOMAIN-SUFFIX,example.com</code>、<code>IP-CIDR,10.0.0.0/8</code>）。<code>#</code> 开头为注释。直连名单优先级高于强制代理名单；保存后自动重启内核生效。</p>
        <div class="field-grid">
            <label>不走代理（白名单 / 直连）<textarea id="custom-direct" rows="9" spellcheck="false" autocapitalize="off" autocorrect="off" placeholder="例如：&#10;company.example&#10;192.168.99.0/24&#10;DOMAIN-SUFFIX,internal.example"></textarea></label>
            <label>强制走代理（黑名单 / 代理）<textarea id="custom-proxy" rows="9" spellcheck="false" autocapitalize="off" autocorrect="off" placeholder="例如：&#10;example.com&#10;1.2.3.0/24&#10;DOMAIN-SUFFIX,blocked.example"></textarea></label>
        </div>
        <div class="actions">
            <button class="primary" id="custom-save" type="button" disabled>保存并生效</button>
            <button id="custom-reload" type="button" disabled>重新载入</button>
        </div>
        <p class="hint">裸域名按「域名后缀」匹配（含子域）；裸 IP / CIDR 按 IP 段匹配。名单对所有配置模式（订阅 / YAML）都生效，且排在原配置规则之前。</p>
    </section>

    <section aria-labelledby="panel-title" data-view="run">
        <h2 id="panel-title">面板与安全</h2>
        <div class="zashboard-entry">
            <a id="zashboard-url" target="_blank" rel="noopener">—</a>
            <span id="zashboard-hint" class="hint" hidden>（点击直接打开）</span>
        </div>
        <div class="actions secret-row">
            <label for="secret">外部控制密钥</label>
            <input id="secret" type="text" maxlength="63" autocomplete="off" spellcheck="false" placeholder="—">
            <button id="save-secret" type="button" disabled>保存密钥</button>
        </div>
    </section>

    <section aria-labelledby="activity-title" data-view="log">
        <div class="row">
            <h2 id="activity-title">插件日志</h2>
            <div class="actions">
                <label class="toggle mini"><input type="checkbox" id="log-filter"><span>只看警告/错误</span></label>
                <label class="toggle mini"><input type="checkbox" id="log-auto" checked><span>自动刷新</span></label>
                <button id="refresh-log" type="button">刷新</button>
                <button id="clear-log" type="button">清空</button>
            </div>
        </div>
        <pre id="activity-output" class="activity-output">读取日志…</pre>
    </section>
    <p id="feedback" role="status" aria-live="polite"></p>
</main>
</div>
</div>
<div id="footer"></div>
</body>
</html>
