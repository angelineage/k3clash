(function () {
    "use strict";

    const messages = {
        internal: "插件内部错误，详见内核日志。",
        storage: "运行目录或设置写入失败（检查 /tmp 与 JFFS 剩余空间）。",
        url: "订阅地址须以 http:// 或 https:// 开头。",
        invalid: "输入包含非法字符（引号 / 反引号 / 反斜杠 / 换行）。",
        secret: "密钥须为 6-63 位字母或数字，或留空沿用。",
        mode: "工作模式无效。",
        ap: "AP/中继模式下不允许透明代理（gateway），请改用 SOCKS 或自动。",
        conflict: "检测到 k3xray 正在运行，两者互斥。请先停用 k3xray 再启用 K3 Clash。",
        notfound: "条目不存在，请刷新后重试。",
        restart: "设置已保存，但内核重启失败，详见内核日志。",
        start: "内核启动失败，详见内核日志。",
        notrun: "内核未运行，请先启用代理。",
        nosub: "当前配置不是订阅。",
        provider: "订阅拉取失败，请检查地址与路由器连通性。",
        yaml: "YAML 无效：内核无法解析该配置（保留原配置不变）。",
        rules: "自定义名单格式有误或内核预检失败（保留原名单不变）。",
        upload: "上传失败，请检查网络连接后重试。",
        busy: "规则库正在后台更新中，请稍候。"
    };

    // 这些动作可能触发内核重启，给足超时
    const SLOW_ACTIONS = ["toggle", "sub-update", "sub-add", "sub-del", "sub-use",
        "yaml-import", "yaml-edit", "yaml-del", "yaml-use", "save-mode", "save-secret",
        "save-bypass", "save-dns-split", "rules-save"];

    const element = id => document.getElementById(id);

    async function rpc(action, ...args) {
        const request = {
            id: Math.floor(Math.random() * 900000) + 100000,
            method: "k3clash_api.sh",
            params: [action, ...args],
            fields: {}
        };
        const controller = new AbortController();
        const timeout = setTimeout(() => controller.abort(),
            SLOW_ACTIONS.includes(action) ? 150000 : 25000);
        try {
            const response = await fetch("/_api/", {
                method: "POST", cache: "no-store", credentials: "same-origin",
                headers: { "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8" },
                body: JSON.stringify(request), signal: controller.signal
            });
            if (!response.ok) throw new Error("软件中心请求失败，请刷新页面或重新登录。");
            const { result } = await response.json();
            if (typeof result !== "string") throw new Error(messages.internal);
            const data = JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(result), char => char.charCodeAt(0))));
            if (!data.ok) {
                let message = messages[data.error] || messages.internal;
                if (data.reason) message += "\n内核报错：" + data.reason;
                throw new Error(message);
            }
            return data;
        } finally {
            clearTimeout(timeout);
        }
    }

    function feedback(message, error = false) {
        const node = element("feedback");
        node.textContent = message;
        node.classList.toggle("error", error);
    }

    function busy(label) {
        feedback(label);
    }

    let status = null;
    let geoBusyLocal = false;

    function modeLabel(value) {
        return { auto: "自动", socks: "仅 SOCKS", gateway: "网关透明代理" }[value] || value;
    }

    function fmtBytes(size) {
        const n = Number(size) || 0;
        if (n >= 1048576) return (n / 1048576).toFixed(2) + " MB";
        if (n >= 1024) return (n / 1024).toFixed(1) + " KB";
        return n + " B";
    }

    function fmtTime(unix) {
        const n = Number(unix) || 0;
        if (!n) return "";
        const d = new Date(n * 1000);
        const pad = v => String(v).padStart(2, "0");
        return d.getFullYear() + "-" + pad(d.getMonth() + 1) + "-" + pad(d.getDate()) +
            " " + pad(d.getHours()) + ":" + pad(d.getMinutes());
    }

    function render() {
        if (!status) return;
        const running = status.running;
        const enabled = status.enabled;
        const active = status.active || {};
        const subActive = active.type === "sub";
        const stateText = element("status-text");
        const statusNode = element("status");
        if (running) {
            statusNode.dataset.state = "running";
            let text = "内核运行中 · " + modeLabel(status.effective);
            // 网关模式额外显示防火墙规则是否真的挂上（端口在听但规则没挂一样上不了网）
            if (status.effective === "gateway")
                text += status.fw ? " · 网关规则已挂载" : " · 网关规则未挂载";
            stateText.textContent = text;
        } else if (enabled) {
            statusNode.dataset.state = "failed";
            stateText.textContent = status.error === "config"
                ? "配置有误，内核未能启动（见日志）" : "内核未运行（见日志）";
        } else {
            statusNode.dataset.state = "waiting";
            stateText.textContent = "代理停用";
        }
        // 状态行右侧显示当前配置名（未启用/无配置时隐藏），点击跳转到配置管理
        const cfgWrap = element("status-config");
        const cfgName = element("status-config-name");
        const showCfg = (running || enabled) && !!active.name;
        cfgWrap.hidden = !showCfg;
        cfgName.textContent = showCfg ? active.name : "";

        const badge = element("workmode-badge");
        const modeState = running ? status.effective : (enabled ? status.effective : "off");
        badge.dataset.state = modeState;
        const badgeText = modeState === "off" ? "停用" : modeLabel(modeState);
        badge.textContent = badgeText;

        element("plugin-version").textContent = "插件 " + (status.plugin || "…");
        if (updateInfo && compareVersion(updateInfo.version, status.plugin || "") > 0) {
            element("plugin-version").classList.add("update-available");
            element("plugin-version").title = "发现新版本 v" + updateInfo.version + "，点击立即更新";
        }
        element("core-version").textContent = "内核 " + (status.core || "…");

        const host = status.lan_ip || window.location.hostname;
        element("endpoint-mixed").textContent = host + ":" + status.ports.mixed;
        element("endpoint-controller").textContent = host + ":" + status.ports.controller;
        const geo = status.geo || {};
        const geoNode = element("endpoint-geo");
        if (geoNode) {
            const gdate = geo.date || "—";
            const gip = Number(geo.geoip || 0);
            const gsite = Number(geo.geosite || 0);
            const busy = geoBusyLocal || geo.busy === true;
            geoNode.textContent = busy
                ? "已按下 · 检查更新中…"
                : (gdate + (gip || gsite ? " · IP " + gip + " / 域 " + gsite : ""));
            geoNode.title = busy
                ? "规则库正在后台更新，请稍候"
                : "点击检查更新（当前版本 " + gdate + "）";
            geoNode.dataset.busy = busy ? "1" : "0";
            geoNode.classList.toggle("busy", busy);
        }

        const isRouter = status.router_mode === "gateway";
        for (const btn of element("proxy-mode").querySelectorAll(".seg-btn")) {
            const locked = btn.dataset.mode === "gateway" && !isRouter;
            btn.disabled = locked;
            btn.title = locked ? "AP/中继模式下透明代理不可用，请使用 SOCKS 或自动" : "";
            btn.classList.toggle("selected", btn.dataset.mode === (status.mode || "auto"));
        }

        const enable = element("enabled");
        enable.disabled = false;
        enable.checked = enabled;

        for (const id of ["sub-name", "sub-url", "sub-add", "secret", "save-secret",
            "yaml-pick", "yaml-import", "custom-save", "custom-reload",
            "btn-add-sub", "btn-add-yaml"]) {
            element(id).disabled = false;
        }
        for (const btn of element("proxy-mode").querySelectorAll(".seg-btn"))
            if (!btn.disabled) btn.disabled = false;
        // 当前密钥直接显示在输入框里（新用户装完即可照抄进 zashboard）；
        // 输入框聚焦或已有未保存输入时不覆盖
        const secretInput = element("secret");
        if (document.activeElement !== secretInput && !secretInput.dataset.dirty) {
            secretInput.value = status.secret || "";
        }

        renderConfigs();

        setTicker(status.last_log);

        element("guide-socks-host").textContent = host;
        element("guide-socks-port").textContent = status.ports.mixed;
        element("guide-gw-host").textContent = host;
        element("guide-gateway-warn").hidden = status.router_mode !== "ap";
        element("guide-socks").hidden = modeState !== "socks";
        element("guide-gateway").hidden = modeState !== "gateway";
        element("guide-off").hidden = modeState !== "off";

        const bypassNode = element("bypass-chn");
        bypassNode.disabled = false;
        bypassNode.checked = status.bypass_chn === true;
        element("bypass-chn-info").textContent = status.bypass_chn === true
            ? ("已开启 · 网段列表 " + (status.chn_entries || 0) + " 条")
            : "关闭";

        const dnsSplitNode = element("dns-split");
        if (dnsSplitNode) {
            dnsSplitNode.disabled = false;
            dnsSplitNode.checked = status.dns_split === true;
            element("dns-split-info").textContent = status.dns_split === true
                ? "已开启 · 国内走上游DNS / 国外走 Google+CF DoH"
                : "关闭 · 阿里 DoH";
        }

        const panelUrl = "http://" + window.location.hostname + ":" + status.ports.controller + "/ui/";
        const panelLink = element("zashboard-url");
        const panelHint = element("zashboard-hint");
        panelLink.textContent = running ? "外部管理面板" : "—";
        panelHint.hidden = !running;
        if (running) {
            panelLink.href = panelUrl;
            panelLink.title = panelUrl;
        } else {
            panelLink.removeAttribute("href");
        }
    }

    // ---------- 插件自更新 ----------
    // 版本号按钮兼任更新入口：进入页面时浏览器直接问 GitHub 的 releases
    // API（不走路由器，CORS 对 api.github.com 开放），仓库版本比当前新就
    // 高亮闪动；点击后浏览器下载 release 资产、经 /_upload 传给路由器，
    // 由后端 update-apply 校验解包并在后台跑包内 install.sh。
    const githubRepo = "angelineage/k3clash";
    let updateInfo;
    let updateChecking;

    function compareVersion(a, b) {
        const pa = String(a || "").replace(/^v/, "").split(".");
        const pb = String(b || "").replace(/^v/, "").split(".");
        for (let i = 0; i < 3; i++) {
            const na = parseInt(pa[i], 10) || 0;
            const nb = parseInt(pb[i], 10) || 0;
            if (na !== nb) return na - nb;
        }
        return 0;
    }

    async function checkUpdate() {
        if (updateChecking || updateInfo) return;
        updateChecking = true;
        const button = element("plugin-version");
        try {
            const response = await fetch("https://api.github.com/repos/" + githubRepo + "/releases/latest",
                {cache: "no-store"});
            if (!response.ok) throw new Error("release api " + response.status);
            const release = await response.json();
            const tag = String(release.tag_name || "").replace(/^v/, "");
            const asset = (release.assets || []).find(item => /\.tar\.gz$/.test(item.name));
            if (!tag || !asset || !compareVersion(tag, status.plugin || "")) return;
            updateInfo = {version: tag, url: asset.browser_download_url, size: asset.size};
            render();
        } catch {
            button.title = "检查更新失败，稍后再点这里重试";
        } finally {
            updateChecking = false;
        }
    }

    function uploadUpdate(blob) {
        const id = String(Math.floor(Math.random() * 900000) + 100000);
        const filename = "k3clash-update-" + id + ".tar.gz";
        const data = new FormData();
        data.append(filename, blob, filename);
        return new Promise((resolve, reject) => {
            const request = new XMLHttpRequest();
            request.open("POST", "/_upload");
            request.timeout = 300000;
            request.upload.addEventListener("progress", event => {
                if (event.lengthComputable)
                    busy("已上传 " + Math.floor(event.loaded * 100 / event.total) + "%");
            });
            request.addEventListener("load", () => request.status === 200 ? resolve(id)
                : reject(new Error("更新包上传失败（" + request.status + "）")));
            request.addEventListener("error", () => reject(new Error("更新包上传失败")));
            request.addEventListener("timeout", () => reject(new Error("更新包上传超时")));
            request.send(data);
        });
    }

    async function runSelfUpdate() {
        const info = updateInfo;
        try {
            busy("正在下载 v" + info.version + " 的离线包…");
            const response = await fetch(info.url, {cache: "no-store"});
            if (!response.ok) throw new Error("下载失败（" + response.status + "）");
            const blob = await response.blob();
            if (info.size && blob.size !== info.size) throw new Error("下载不完整，请重试。");
            const id = await uploadUpdate(blob);
            busy("路由器校验并解包…");
            await rpc("update-apply", id, String(blob.size));
            const deadline = Date.now() + 240000;
            for (;;) {
                await new Promise(resolve => setTimeout(resolve, 2500));
                let state;
                try { state = await rpc("update-status"); } catch { continue; }
                if (state.version && compareVersion(state.version, info.version) === 0) {
                    feedback("已更新到 v" + info.version + "，页面即将刷新。");
                    await new Promise(resolve => setTimeout(resolve, 1500));
                    location.reload();
                    return;
                }
                if (state.running === false) {
                    throw new Error("安装失败：" + (state.log || "安装器异常退出"));
                }
                if (Date.now() > deadline) throw new Error("更新超时，请检查运行日志或改用离线安装。");
                busy("安装中… " + (state.log || ""));
            }
        } catch (error) {
            updateInfo = undefined;
            element("plugin-version").classList.remove("update-available");
            feedback("更新失败：" + error.message, true);
            await refresh();
        }
    }

    element("plugin-version").addEventListener("click", () => {
        if (!updateInfo) { void checkUpdate(); return; }
        void runSelfUpdate();
    });

    // ---------- 滚动日志条（标题栏下方，显示最新一条插件日志） ----------

    function setTicker(text) {
        const node = element("ticker-text");
        const next = text || "暂无插件日志";
        if (node.textContent === next) return;
        const fresh = node.cloneNode(false);
        fresh.textContent = next;
        node.replaceWith(fresh);
    }

    // ---------- 配置列表（订阅 + 本地 YAML） ----------

    function renderConfigs() {
        const list = element("config-list");
        list.textContent = "";
        const rows = [];
        for (const s of status.subs || []) {
            rows.push({ type: "sub", id: s.id, name: s.name, meta: s.url });
        }
        for (const y of status.yamls || []) {
            rows.push({
                type: "yaml", id: y.id,
                name: y.name || "YAML " + y.id,
                meta: fmtBytes(y.size) + (y.time ? " · " + fmtTime(y.time) : "")
            });
        }
        element("config-empty").hidden = rows.length > 0;
        for (const row of rows) {
            const item = document.createElement("div");
            item.className = "cfg-row";
            const isActive = status.active.type === row.type && status.active.id === row.id;
            if (isActive) item.classList.add("is-active");

            const typeBadge = document.createElement("span");
            typeBadge.className = "mode-badge";
            typeBadge.dataset.state = row.type === "sub" ? "socks" : "gateway";
            typeBadge.textContent = row.type === "sub" ? "订阅" : "YAML";

            const main = document.createElement("div");
            main.className = "cfg-main";
            const name = document.createElement("span");
            name.className = "cfg-name";
            name.textContent = row.name || "未命名";
            const meta = document.createElement("span");
            meta.className = "cfg-meta";
            meta.textContent = row.meta;
            meta.title = row.meta;
            main.append(name, meta);

            item.append(typeBadge, main);

            if (isActive) {
                const tag = document.createElement("span");
                tag.className = "cfg-active";
                tag.textContent = "使用中";
                item.append(tag);
                // 使用中的订阅可直接更新（内核内置 provider 一键拉取）
                if (row.type === "sub" && status.running) {
                    const upd = document.createElement("button");
                    upd.type = "button";
                    upd.textContent = "更新";
                    upd.addEventListener("click", async () => {
                        busy("正在向订阅源拉取节点…");
                        upd.disabled = true;
                        try {
                            const data = await rpc("sub-update");
                            await refresh();
                            feedback("订阅已更新：" + data.nodes + " 个节点。");
                        } catch (error) {
                            upd.disabled = false;
                            feedback(error.message, true);
                        }
                    });
                    item.append(upd);
                }
            } else {
                const use = document.createElement("button");
                use.type = "button";
                use.textContent = "使用";
                use.addEventListener("click", async () => {
                    busy(row.type === "sub" ? "切换订阅并重启内核…" : "切换 YAML 并重启内核…");
                    try {
                        await rpc(row.type === "sub" ? "sub-use" : "yaml-use", row.id);
                        await refresh();
                        await loadLog(true);
                        feedback("已切换配置。");
                    } catch (error) {
                        feedback(error.message, true);
                        await refresh();
                    }
                });
                item.append(use);
            }

            // YAML 行：编辑 / 导出
            if (row.type === "yaml") {
                const edit = document.createElement("button");
                edit.type = "button";
                edit.textContent = "编辑";
                edit.addEventListener("click", () => openEditor(row));
                item.append(edit);

                const exp = document.createElement("button");
                exp.type = "button";
                exp.textContent = "导出";
                exp.addEventListener("click", async () => {
                    busy("读取 YAML…");
                    try {
                        const data = await rpc("yaml-get", row.id);
                        const blob = new Blob([data.content || ""],
                            { type: "text/yaml;charset=utf-8" });
                        const url = URL.createObjectURL(blob);
                        const a = document.createElement("a");
                        a.href = url;
                        a.download = (row.name || "config").replace(/[\\/:*?"<>|]/g, "_") + ".yaml";
                        document.body.append(a);
                        a.click();
                        a.remove();
                        setTimeout(() => URL.revokeObjectURL(url), 3000);
                        feedback("已导出「" + a.download + "」。");
                    } catch (error) {
                        feedback(error.message, true);
                    }
                });
                item.append(exp);
            }

            const del = document.createElement("button");
            del.type = "button";
            del.textContent = "删除";
            del.addEventListener("click", async () => {
                if (!window.confirm("确定删除「" + (row.name || row.id) + "」？当前使用的配置删除后恢复直连。")) return;
                busy("删除配置…");
                try {
                    await rpc(row.type === "sub" ? "sub-del" : "yaml-del", row.id);
                    await refresh();
                    await loadLog();
                    feedback("已删除。");
                } catch (error) {
                    feedback(error.message, true);
                    await refresh();
                }
            });
            item.append(del);

            list.append(item);
        }
    }

    // ---------- YAML 导入（文件 / 粘贴都走 /_upload 通道） ----------

    function uploadFile(file) {
        const token = Math.random().toString(36).slice(2, 10);
        const filename = "k3clash-yaml-" + token + ".yaml";
        const data = new FormData();
        data.append(filename, file, filename);
        return new Promise((resolve, reject) => {
            const request = new XMLHttpRequest();
            request.open("POST", "/_upload");
            request.timeout = 60000;
            request.addEventListener("load", () =>
                request.status === 200 ? resolve(token) : reject(new Error(messages.upload)));
            request.addEventListener("error", () => reject(new Error(messages.upload)));
            request.addEventListener("timeout", () => reject(new Error(messages.upload)));
            request.send(data);
        });
    }

    async function importYaml(file, name) {
        busy("正在上传 YAML…");
        element("yaml-import").disabled = true;
        try {
            const token = await uploadFile(file);
            busy("正在解析并验证 YAML…");
            await rpc("yaml-import", token, String(file.size), name || "");
            element("yaml-form").hidden = true;
            await refresh();
            await loadLog();
            feedback("YAML 已导入。");
        } catch (error) {
            feedback(error.message, true);
            await refresh();
        } finally {
            element("yaml-import").disabled = false;
        }
    }

    // ---------- YAML 编辑（读取 → textarea → 上传保存，预检失败自动回滚） ----------

    let editingId = null;

    async function openEditor(row) {
        busy("读取 YAML…");
        try {
            const data = await rpc("yaml-get", row.id);
            editingId = row.id;
            element("editor-name").textContent = row.name || ("YAML " + row.id);
            element("editor-text").value = data.content || "";
            element("sub-form").hidden = true;
            element("yaml-form").hidden = true;
            element("yaml-editor").hidden = false;
            feedback("");
        } catch (error) {
            feedback(error.message, true);
        }
    }

    function closeEditor() {
        editingId = null;
        element("editor-text").value = "";
        element("yaml-editor").hidden = true;
    }

    async function saveEditor() {
        if (editingId === null) return;
        const text = element("editor-text").value;
        if (!text.trim()) {
            feedback("内容为空，未保存。", true);
            return;
        }
        busy("正在保存修改…");
        element("editor-save").disabled = true;
        try {
            const blob = new Blob([text], { type: "text/yaml" });
            const token = await uploadFile(blob);
            busy("正在解析并验证 YAML…");
            await rpc("yaml-edit", editingId, token, String(blob.size));
            closeEditor();
            await refresh();
            await loadLog();
            feedback("YAML 已保存生效。");
        } catch (error) {
            feedback(error.message, true);
            await refresh();
        } finally {
            element("editor-save").disabled = false;
        }
    }

    // ---------- 基础刷新 ----------

    async function refresh(quiet = true) {
        try {
            status = await rpc("status");
            render();
            if (!quiet) feedback("");
        } catch (error) {
            feedback(error.message, true);
        }
    }

    // ---------- 自定义分流名单 ----------

    async function loadRules(force = false) {
        try {
            const data = await rpc("rules-get");
            for (const [id, key] of [["custom-direct", "direct"], ["custom-proxy", "proxy"]]) {
                const node = element(id);
                if (force || (document.activeElement !== node && !node.dataset.dirty)) {
                    node.value = data[key] || "";
                }
            }
            return true;
        } catch (error) {
            feedback(error.message, true);
            return false;
        }
    }

    async function saveRules() {
        const direct = element("custom-direct").value.trim();
        const proxy = element("custom-proxy").value.trim();
        busy("正在上传自定义分流名单…");
        element("custom-save").disabled = true;
        try {
            // 软件中心拼 API 参数时不给含换行 / # 的文本加引号，正文必须走上传通道
            const directBlob = new Blob([direct], { type: "text/plain;charset=UTF-8" });
            const proxyBlob = new Blob([proxy], { type: "text/plain;charset=UTF-8" });
            let dToken = await uploadFile(directBlob);
            let pToken = await uploadFile(proxyBlob);
            while (pToken === dToken) pToken = await uploadFile(proxyBlob);
            busy("正在校验名单并重启内核…");
            await rpc("rules-save", dToken, String(directBlob.size),
                pToken, String(proxyBlob.size));
            await loadRules(true);
            await refresh();
            await loadLog();
            feedback("自定义分流名单已保存并生效。");
        } catch (error) {
            feedback(error.message, true);
            await loadRules(true);
        } finally {
            element("custom-save").disabled = false;
        }
    }

    // ---------- 日志（增量拉取：offset 断点续传，只传新增行） ----------

    let logTimer = null;
    let logOffset = 0;
    let logLines = [];   // 原始行缓冲（上限 400 行）
    const LOG_MAX = 400;

    async function loadLog(full = false) {
        try {
            if (full) logOffset = 0;
            const data = await rpc("log", String(logOffset));
            const text = data.log || "";
            if (data.reset || full) logLines = [];   // 内核重启/清空日志：整体替换
            logOffset = data.offset || 0;
            for (const line of text.split("\n")) {
                if (line.trim()) logLines.push(line);
            }
            if (logLines.length > LOG_MAX) logLines = logLines.slice(-LOG_MAX);
            renderLogLines();
        } catch (error) {
            feedback(error.message, true);
        }
    }

    // 日志渲染：按行着色（k3clash 标记 / 警告 / 错误），可选只看警告与错误
    function renderLogLines() {
        const node = element("activity-output");
        const filterOn = element("log-filter").checked;
        node.textContent = "";
        if (!logLines.length) {
            node.textContent = "暂无日志";
            return;
        }
        // 最新日志在最上：倒序遍历，打开时停在顶部
        let shown = 0;
        const frag = document.createDocumentFragment();
        for (let i = logLines.length - 1; i >= 0; i--) {
            const line = logLines[i];
            const lower = line.toLowerCase();
            // 插件日志格式：`时间 [信息/警告/错误] 消息`；内核失败时附加的原生输出按 level 着色
            const isErr = /\[错误\]|level=(error|fatal)|fata\[/.test(lower);
            const isWarn = /\[警告\]|level=warn/.test(lower);
            if (filterOn && !(isErr || isWarn)) continue;
            const span = document.createElement("span");
            span.className = "ln" + (isErr ? " ln-err" : isWarn ? " ln-warn" : "");
            span.textContent = line;
            frag.append(span);
            shown++;
        }
        if (!shown) {
            const empty = document.createElement("span");
            empty.className = "ln ln-none";
            empty.textContent = "（当前过滤条件下没有记录）";
            frag.append(empty);
        }
        node.append(frag);
        node.scrollTop = 0;
    }

    // ---------- 视图切换（运行状态 / 运行日志，参照 OpenClash 的页签） ----------

    function syncLogTimer() {
        const want = document.body.dataset.view === "log"
            && element("log-auto").checked && !document.hidden;
        if (want && !logTimer) logTimer = setInterval(() => loadLog(), 3000);
        if (!want && logTimer) {
            clearInterval(logTimer);
            logTimer = null;
        }
    }

    function syncTimers() {
        syncLogTimer();
    }

    function switchView(view) {
        document.body.dataset.view = view;
        for (const [id, name] of [["tab-run", "run"], ["tab-config", "config"], ["tab-log", "log"]]) {
            element(id).setAttribute("aria-selected", view === name ? "true" : "false");
        }
        element("log-popout").hidden = view !== "log";
        history.replaceState(null, "", "#" + view);
        syncTimers();
        if (view === "log") loadLog();
    }

    // ---------- 事件 ----------

    function wire() {
        element("enabled").addEventListener("change", async event => {
            event.target.disabled = true;
            busy(event.target.checked ? "启动内核…" : "停止内核…");
            try {
                await rpc("toggle", event.target.checked ? "1" : "0");
                await refresh();
                await loadLog();
                feedback(event.target.checked ? "内核已启动。" : "内核已停止。");
            } catch (error) {
                feedback(error.message, true);
                await refresh();
            }
        });

        // 添加订阅
        element("sub-add").addEventListener("click", async () => {
            const name = element("sub-name").value.trim();
            const url = element("sub-url").value.trim();
            if (!/^https?:\/\//i.test(url)) {
                feedback(messages.url, true);
                return;
            }
            busy("添加订阅…");
            element("sub-add").disabled = true;
            try {
                await rpc("sub-add", name, url);
                element("sub-name").value = "";
                element("sub-url").value = "";
                element("sub-form").hidden = true;
                await refresh();
                await loadLog();
                feedback("订阅已添加。");
            } catch (error) {
                feedback(error.message, true);
                await refresh();
            } finally {
                element("sub-add").disabled = false;
            }
        });

        // YAML 文件选择
        element("yaml-pick").addEventListener("click", () => element("yaml-file").click());
        element("yaml-file").addEventListener("change", () => {
            const file = element("yaml-file").files[0];
            element("yaml-file-name").textContent = file ? file.name : "未选择文件";
        });

        // 导入：优先文件，其次粘贴内容
        element("yaml-import").addEventListener("click", async () => {
            const file = element("yaml-file").files[0];
            if (file) {
                if (!/\.(ya?ml)$/i.test(file.name)) {
                    feedback("请选择 .yaml / .yml 文件。", true);
                    return;
                }
                const name = file.name.replace(/\.(ya?ml)$/i, "").slice(0, 48);
                element("yaml-file").value = "";
                element("yaml-file-name").textContent = "未选择文件";
                await importYaml(file, name);
                return;
            }
            const text = element("yaml-text").value;
            if (!text.trim()) {
                feedback("请先选择 YAML 文件，或在下方粘贴 YAML 内容。", true);
                return;
            }
            element("yaml-text").value = "";
            await importYaml(new Blob([text], { type: "text/yaml" }), "");
        });

        // 工作模式：分段按钮，点击即保存生效
        element("proxy-mode").addEventListener("click", async event => {
            const btn = event.target.closest(".seg-btn");
            if (!btn || btn.disabled) return;
            const mode = btn.dataset.mode;
            for (const b of element("proxy-mode").querySelectorAll(".seg-btn")) b.disabled = true;
            busy("保存工作模式…");
            try {
                await rpc("save-mode", mode);
                await refresh();
                await loadLog();
                feedback("工作模式已保存并生效。");
            } catch (error) {
                feedback(error.message, true);
                await refresh();
            }
        });

        // 外部控制密钥（当前密钥直接显示在输入框）
        const secretInput = element("secret");
        secretInput.addEventListener("input", () => { secretInput.dataset.dirty = "1"; });
        element("save-secret").addEventListener("click", async () => {
            const value = secretInput.value.trim();
            if (value && !/^[a-zA-Z0-9]{6,63}$/.test(value)) {
                feedback(messages.secret, true);
                return;
            }
            busy("保存密钥…");
            element("save-secret").disabled = true;
            try {
                await rpc("save-secret", value);
                delete secretInput.dataset.dirty;
                await refresh();
                await loadLog();
                feedback("密钥已保存。");
            } catch (error) {
                feedback(error.message, true);
            } finally {
                element("save-secret").disabled = false;
            }
        });

        // 表单折叠：添加订阅 / 导入 YAML 互斥展开
        element("btn-add-sub").addEventListener("click", () => {
            const form = element("sub-form");
            form.hidden = !form.hidden;
            element("yaml-form").hidden = true;
            if (!form.hidden) element("sub-name").focus();
        });
        element("btn-add-yaml").addEventListener("click", () => {
            const form = element("yaml-form");
            form.hidden = !form.hidden;
            element("sub-form").hidden = true;
            element("yaml-editor").hidden = true;
            if (!form.hidden) element("yaml-pick").focus();
        });
        element("sub-form-close").addEventListener("click", () => { element("sub-form").hidden = true; });
        element("yaml-form-close").addEventListener("click", () => { element("yaml-form").hidden = true; });

        // 规则数据库：点击检查更新（后台异步，不阻塞）
        const geoNode = element("endpoint-geo");
        if (geoNode) {
            const geoUpdate = async () => {
                if (geoBusyLocal || geoNode.dataset.busy === "1") {
                    feedback("规则库正在更新中，请稍候。");
                    return;
                }
                // 按下即变色并显示执行状态，不等待后端返回
                geoBusyLocal = true;
                geoNode.classList.add("busy");
                geoNode.dataset.busy = "1";
                geoNode.textContent = "已按下 · 检查更新中…";
                geoNode.title = "规则库正在后台更新，请稍候";
                busy("已按下「规则数据库」，正在检查更新…");
                try {
                    await rpc("geo-update");
                    // 后台脚本异步执行，轮询直到锁释放；至少等 1.5s 避开建锁竞态
                    const started = Date.now();
                    const deadline = started + 180000;
                    let idle = 0;
                    while (Date.now() < deadline) {
                        await new Promise(resolve => setTimeout(resolve, 1200));
                        await refresh();
                        const g = (status && status.geo) || {};
                        if (g.busy === true) { idle = 0; }
                        else if (Date.now() - started >= 1500 && ++idle >= 2) break;
                    }
                    feedback("规则库检查完成，请查看下方日志与版本日期。");
                } catch (error) {
                    feedback("检查失败：" + error.message, true);
                } finally {
                    geoBusyLocal = false;
                    geoNode.classList.remove("busy");
                    await refresh();
                }
            };
            geoNode.setAttribute("role", "button");
            geoNode.addEventListener("click", () => { void geoUpdate(); });
            geoNode.addEventListener("keydown", event => {
                if (event.key === "Enter" || event.key === " ") { event.preventDefault(); void geoUpdate(); }
            });
        }

        // 大陆直连绕过内核
        element("bypass-chn").addEventListener("change", async event => {
            const want = event.target.checked ? "1" : "0";
            event.target.disabled = true;
            busy(want === "1" ? "开启大陆直连绕过…" : "关闭大陆直连绕过…");
            try {
                await rpc("save-bypass", want);
                await refresh();
                await loadLog();
                feedback(want === "1" ? "大陆直连绕过已开启。" : "大陆直连绕过已关闭。");
            } catch (error) {
                feedback(error.message, true);
                await refresh();
            }
        });

        // DNS 智能分流（国内上游 DNS / 国外 Google+CF DoH）
        if (element("dns-split")) {
            element("dns-split").addEventListener("change", async event => {
                const want = event.target.checked ? "1" : "0";
                event.target.disabled = true;
                busy(want === "1" ? "开启 DNS 智能分流…" : "关闭 DNS 智能分流…");
                try {
                    await rpc("save-dns-split", want);
                    await refresh();
                    await loadLog();
                    feedback(want === "1" ? "DNS 智能分流已开启，内核已重启。" : "DNS 智能分流已关闭，恢复阿里 DoH。");
                } catch (error) {
                    feedback(error.message, true);
                    await refresh();
                }
            });
        }

        // 自定义分流名单
        for (const id of ["custom-direct", "custom-proxy"]) {
            element(id).addEventListener("input", () => { element(id).dataset.dirty = "1"; });
        }
        element("custom-save").addEventListener("click", () => { void saveRules(); });
        element("custom-reload").addEventListener("click", async () => {
            if (await loadRules(true)) feedback("名单已从路由器重新载入。");
        });

        // YAML 编辑器
        element("editor-save").addEventListener("click", saveEditor);
        element("editor-cancel").addEventListener("click", closeEditor);

        element("refresh-log").addEventListener("click", () => loadLog(true));
        element("clear-log").addEventListener("click", async () => {
            try {
                await rpc("log-clear");
                logOffset = 0;
                logLines = [];
                renderLogLines();
            } catch (error) {
                feedback(error.message, true);
            }
        });
        element("tab-run").addEventListener("click", () => switchView("run"));
        element("tab-config").addEventListener("click", () => switchView("config"));
        element("tab-log").addEventListener("click", () => switchView("log"));
        // 状态行里的当前配置名：点击跳转到配置管理选项卡
        element("status-config-name").addEventListener("click", () => switchView("config"));
        element("status-config-name").addEventListener("keydown", event => {
            if (event.key === "Enter" || event.key === " ") {
                event.preventDefault();
                switchView("config");
            }
        });
        element("log-auto").addEventListener("change", syncTimers);
        element("log-filter").addEventListener("change", renderLogLines);
        document.addEventListener("visibilitychange", syncTimers);
    }

    busy("读取服务状态…");
    wire();
    // 深链接：#log / #config 直接进对应视图（「新标签页打开」用 #log）
    const initialView = window.location.hash === "#log" ? "log"
        : window.location.hash === "#config" ? "config" : "run";
    switchView(initialView);
    refresh(false).then(() => { loadLog(); void checkUpdate(); void loadRules(); });
    // 状态区 30 秒轮询：页面隐藏时暂停，回来立即补一次
    setInterval(() => {
        if (document.hidden) return;
        refresh();
    }, 30000);
}());
