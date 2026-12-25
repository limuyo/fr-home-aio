# MUSE_GUIDE.md — fr-home 部署与收尾运行手册（MuseAI 专用）

本手册面向 MuseAI，用于在目标主机 `fr-home` 上完成一键部署、合规元数据索引配置、SillyTavern 官方免费 API 接入、联通线路调优与定时备份。

> **合规红线**：仅使用合法开源官方元数据刮削器（`stashapp/CommunityScrapers`、LANraragi 内置元数据插件、Audiobookshelf/Kavita 内置元数据）、自建非 DRM 中心 `limuyo/media-hub-lite` 以及官方合法免费 LLM API。严禁接入盗版源、DRM 绕过工具或非官方逆向代理 API。

---

## 1. 克隆并一键部署

```bash
git clone https://github.com/limuyo/fr-home-aio.git ~/fr-home-aio
cd ~/fr-home-aio
chmod +x deploy.sh backup.sh audit/check_repo.py
python3 audit/check_repo.py
bash deploy.sh --yes
```

部署完成后确认：
- `docker ps` 中所有核心容器处于 `healthy` 或 `Up` 状态。
- 仅 `caddy` 占用公网 Web 端口，固定内网 IP 为 `172.28.0.10`。
- `.env` 未被提交到 Git（已被 `.gitignore` 忽略）。

---

## 2. 60GB 磁盘巡检与 Stash 官方元数据索引

先检查磁盘余量，确保根分区可用空间充足：

```bash
df -h /
du -sh ~/fr-home-aio/appdata/* ~/fr-home-aio/media/* 2>/dev/null || true
```

- 建议警戒线：剩余空间 **< 10GB** 时立即清理临时缓存、旧备份或停止新增扫描任务。
- **Stash `CommunityScrapers` 官方元数据索引配置**：
  1. 通过 Caddy 认证访问 Stash 管理后台。
  2. 进入 **Settings → Metadata Providers → Scrapers**。
  3. 添加官方开源索引源：`stashapp/CommunityScrapers`（仅启用官方合规元数据刮削，不添加第三方盗版源）。
  4. 点击 **Reload Scrapers**，按需勾选少量官方元数据刮削器，避免在低配 VPS 上一次性全量拉取大图/生成预览视频占用 60GB 空间。
  5. 在 **Settings → Tasks** 中仅按需执行 **Scan**，预览生成与转码默认保持低并发或按需手动触发。

---

## 3. LANraragi 内置元数据插件开关

1. 访问 LANraragi 管理界面 → **Settings → Plugins**。
2. 仅启用 **LANraragi 内置（Built-in）元数据插件**（按个人归档格式需要开启，如内置标签/标题识别插件）。
3. 保持 **Auto-Plugin** 在批量导入后再按需开启，避免导入期间 CPU 长时间满载。
4. 定期在 **Maintenance** 页面执行缓存清理，控制缩略图体积。

---

## 4. SillyTavern 官方免费 LLM API 配置

`templates/sillytavern-config.yaml` 已预置：
- `listen: true`、`port: 8000`、`whitelistMode: false`、`basicAuthMode: false`（认证交由 `172.28.0.10` 的 Caddy）
- `extensions.autoUpdate: false`、`extensions.models.autoDownload: false`
- `performance.lazyLoadCharacters: true`

首次打开 SillyTavern 后，在 **API Connections** 中按需配置以下**官方合法免费 API**（密钥仅填在 Web UI 本地设置中，严禁写入 Git 仓库）：

| 服务商 | 用途 / 模型 | 接入方式 |
| :--- | :--- | :--- |
| **AI Horde** | 免注册社区算力 | API Key 填 `0000000000`（官方公开匿名测试 Key），按队列等待 |
| **OpenRouter** | `:free` 免费模型池 | 使用个人官方 API Key，模型选择带 `:free` 后缀的官方免费模型 |
| **Mistral** | Mistral Free Tier | 使用官方 La Plateforme 创建的 Free Tier API Key |
| **Google Gemini** | AI Studio 免费额度 | 使用 Google AI Studio 官方颁发的 API Key |

> 提示：若使用多个免费 Key，请在前端切换预设或按速率限制轮换；切勿提交任何 `AIza...` 或 `sk-...` 到 `.env.example` 或 YAML 模板。

---

## 5. v2rayNG 中国联通线路调优建议

针对 `fr-home` + 中国联通宽带/移动网络环境（核心端口：`PORT_PROXY=24443` TCP+UDP 共享、`PORT_WEB=24444`、`PORT_DL=24445`、`PORT_ST=24446`，可选 `PORT_ASMR=24447`）：
1. **传输协议**：优先使用 Xray `24443` 端口（TCP / REALITY）作为主力；若晚高峰丢包明显，可切换至 Hysteria2（UDP `24443`，与 Xray 共享 `PORT_PROXY=24443`）。
2. **v2rayNG 客户端参数**：
   - `Mux`：Reality/XTLS-Vision 模式下保持 **关闭**。
   - `Sniffing`：开启（`http`, `tls`, `quic`），降低 DNS 污染。
   - `MTU / 分片`：仅在特定移动网络下遇到断流时尝试微调。
   - `DNS`：使用国内/海外分流 DNS，避免远端 DNS 绕路增加首包延迟。
3. **服务端内核**：确认宿主已启用 `bbr` 拥塞控制（`sysctl net.ipv4.tcp_congestion_control`）。

---

## 6. 定时备份与 Runtime 维护计划

`deploy.sh` 默认配置的备份计划为 **每周日 `04:00`**，如需手动核对或补充 `cron`：

```bash
# 编辑 crontab: crontab -e
# 每周日 04:00 执行轻量配置与数据库备份（与 deploy.sh 保持一致）
0 4 * * 0 /bin/bash $HOME/fr-home-aio/backup.sh >> $HOME/fr-home-aio/backup.log 2>&1

# 每周日 04:45 清理未使用的 Docker 悬空镜像（不影响数据卷）
45 4 * * 0 docker image prune -f >> $HOME/fr-home-aio/prune.log 2>&1
```

日常变更检查清单：
- [ ] 修改任何配置模板后运行 `python3 audit/check_repo.py`，确保 exit code 为 `0`。
- [ ] 定期运行 `df -h /`，确保剩余空间 ≥ 10GB。
- [ ] 定期抽查 `backup.sh` 生成的归档文件是否完整可读。
