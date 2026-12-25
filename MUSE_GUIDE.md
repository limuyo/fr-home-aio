# MUSE_GUIDE.md — fr-home v2.0 Ultra-Lite 部署与运行手册（MuseAI 专用）

本手册面向 MuseAI，用于在 **1.25 vCPU / 4GB RAM / 15GB 磁盘** 目标主机 `fr-home` 上完成 v2.0 Ultra-Lite 按需版部署、15GB 磁盘生存维护、合规元数据索引配置、SillyTavern 官方免费 API 接入、联通线路调优与定时备份。

> **合规红线**：仅使用合法开源官方元数据刮削器（`stashapp/CommunityScrapers`、LANraragi 内置元数据插件、Audiobookshelf/Kavita 内置元数据）、自建非 DRM 中心 `limuyo/media-hub-lite` 以及官方合法免费 LLM API。严禁接入盗版源、DRM 绕过工具或非官方逆向代理 API。

---

## 1. 克隆并一键部署（Always-On 核心层）

```bash
git clone https://github.com/limuyo/fr-home-aio.git ~/fr-home-aio
cd ~/fr-home-aio
chmod +x deploy.sh ctl.sh backup.sh audit/check_repo.py
python3 audit/check_repo.py
bash deploy.sh --yes
```

部署完成后确认：
- Always-On 核心层（**~220 MB RAM，镜像 < 500 MB**）处于 `healthy` 或 `Up` 状态：`xray`、`hysteria`、`caddy`（静态 HTML 导航页 `< 2ms`，**无 Homepage 容器**）、`tomato-webui`、`media-backend`。
- 宿主已启用 **2GB ZRAM**（`zramctl` 或 `free -h`），**0 磁盘占用**。
- 仅 `caddy` 占用公网 Web 端口，固定内网 IP 为 `172.28.0.10`。
- 6 个重型服务（`stash`、`kavita`、`lanraragi`、`audiobookshelf`、`sillytavern`、`kikoeru`）默认未启动，按需通过 `./ctl.sh` 管理。
- `.env` 未被提交到 Git（已被 `.gitignore` 忽略）。

---

## 2. 按需启停控制（`./ctl.sh`）

```bash
./ctl.sh status        # 查看运行容器、内存与磁盘占用
./ctl.sh on stash      # 按需启动单个重型服务（支持: stash | kavita | lanraragi | abs | tavern | kikoeru）
./ctl.sh off stash     # 停止单个重型服务释放内存
./ctl.sh only tavern   # 仅保留 SillyTavern，其余重型服务全部休眠
./ctl.sh sleep         # 一键休眠全部重型服务，回到 ~220 MB Always-On 核心态
./ctl.sh clean         # 清理悬空镜像、构建缓存与临时下载文件
```

---

## 3. 15GB 磁盘生存法则与巡检

```bash
df -h /
du -sh ~/fr-home-aio/appdata/* ~/fr-home-aio/media/* 2>/dev/null || true
```

严格执行以下规则，防止 15GB 根分区写满导致系统崩溃：
- **1–2 个重型应用上限**：同时仅拉取/启用 **1–2 个**重型应用，避免镜像叠加撑爆磁盘。
- **临时下载快速过期**：`media-backend` 保持 `FILE_TTL_MINUTES=30`。
- **单份备份保留**：`backup.sh` 保持 `KEEP_COUNT=1`，仅保留最新 1 份轻量配置与数据库归档。
- **> 80% 立即清理**：只要 `df -h /` 显示使用率 **> 80%**，立即执行 `./ctl.sh clean` 并停止非必要任务。
- **2GB ZRAM 零磁盘 Swap**：优先依赖 ZRAM 缓冲内存峰值，不额外划出大体积磁盘 swapfile。

---

## 4. Stash 与 LANraragi 合规元数据索引

- **Stash `CommunityScrapers` 官方元数据索引**：
  1. 执行 `./ctl.sh on stash`，通过 Caddy 认证访问 Stash 管理后台。
  2. 进入 **Settings → Metadata Providers → Scrapers**。
  3. 添加官方开源索引源：`stashapp/CommunityScrapers`（仅启用官方合规元数据刮削，不添加第三方盗版源）。
  4. 点击 **Reload Scrapers**，按需勾选少量官方刮削器，禁止在 15GB 磁盘 VPS 上全量生成预览视频或高体积缓存。
  5. 用完执行 `./ctl.sh off stash`。
- **LANraragi 内置元数据插件**：
  1. 执行 `./ctl.sh on lanraragi`，访问 **Settings → Plugins**。
  2. 仅启用 **LANraragi 内置（Built-in）元数据插件**。
  3. 保持 **Auto-Plugin** 在批量导入后再按需开启，定期在 **Maintenance** 清理缩略图缓存。
  4. 用完执行 `./ctl.sh off lanraragi`。

---

## 5. SillyTavern 官方免费 LLM API 配置

`templates/sillytavern-config.yaml` 已预置：
- `listen: true`、`port: 8000`、`whitelistMode: false`、`basicAuthMode: false`（认证交由 `172.28.0.10` 的 Caddy）
- `extensions.autoUpdate: false`、`extensions.models.autoDownload: false`
- `performance.lazyLoadCharacters: true`

执行 `./ctl.sh on tavern` 打开 SillyTavern 后，在 **API Connections** 中按需配置以下**官方合法免费 API**（密钥仅填在 Web UI 本地设置中，严禁写入 Git 仓库）：

| 服务商 | 用途 / 模型 | 接入方式 |
| :--- | :--- | :--- |
| **AI Horde** | 免注册社区算力 | API Key 填 `0000000000`（官方公开匿名测试 Key），按队列等待 |
| **OpenRouter** | `:free` 免费模型池 | 使用个人官方 API Key，模型选择带 `:free` 后缀的官方免费模型 |
| **Mistral** | Mistral Free Tier | 使用官方 La Plateforme 创建的 Free Tier API Key |
| **Google Gemini** | AI Studio 免费额度 | 使用 Google AI Studio 官方颁发的 API Key |

> 提示：切勿提交任何 `AIza...` 或 `sk-...` 到 `.env.example` 或 YAML 模板；用完执行 `./ctl.sh off tavern`。

---

## 6. v2rayNG 中国联通线路调优建议

核心端口：`PORT_PROXY=24443`（TCP+UDP 共享）、`PORT_WEB=24444`、`PORT_DL=24445`、`PORT_ST=24446`，可选 `PORT_ASMR=24447`。
1. **传输协议**：优先使用 Xray `24443` 端口（TCP / REALITY）作为主力；若晚高峰丢包明显，可切换至 Hysteria2（UDP `24443`）。
2. **v2rayNG 客户端参数**：
   - `Mux`：Reality/XTLS-Vision 模式下保持 **关闭**。
   - `Sniffing`：开启（`http`, `tls`, `quic`），降低 DNS 污染。
   - `DNS`：使用国内/海外分流 DNS，减少首包延迟。
3. **服务端内核**：确认宿主已启用 `bbr` 拥塞控制（`sysctl net.ipv4.tcp_congestion_control`）。

---

## 7. 定时备份与 Runtime 维护计划

```bash
# 编辑 crontab: crontab -e
# 每周日 04:00 执行轻量配置与数据库备份（KEEP_COUNT=1）
0 4 * * 0 /bin/bash $HOME/fr-home-aio/backup.sh >> $HOME/fr-home-aio/backup.log 2>&1

# 每周日 04:45 清理悬空镜像与缓存（不影响数据卷）
45 4 * * 0 /bin/bash $HOME/fr-home-aio/ctl.sh clean >> $HOME/fr-home-aio/prune.log 2>&1
```

日常变更检查清单：
- [ ] 修改任何配置模板后运行 `python3 audit/check_repo.py`，确保 exit code 为 `0`。
- [ ] 定期运行 `df -h /` 与 `./ctl.sh status`，确保磁盘使用率 **≤ 80%**。
- [ ] 不用的重型服务及时 `./ctl.sh sleep`，确保核心态维持在 ~220 MB RAM。
- [ ] 定期抽查 `backup.sh` 生成的最新 1 份归档文件是否完整可读。
