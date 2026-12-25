# fr-home-aio (v2.0 Ultra-Lite On-Demand Edition)

> **Altare Free Sandbox / 无 Docker 沙箱？** 请使用原生二进制版 [altare-native/README.md](./altare-native/README.md)（零 Docker / 零 systemd / 单 Web 端口 / 常驻 < 250 MB 磁盘）。
> 配套逐步执行手册见 [altare-native/MUSE_GUIDE.md](./altare-native/MUSE_GUIDE.md)。

面向 **1.25 vCPU / 4GB RAM / 15GB 磁盘** 超低配 VPS 的极简按需一体化家庭媒体与 AI 交互栈部署仓库。
严格遵守合规原则：**不包含任何盗版源、DRM 绕过工具或非官方逆向代理 API**，仅集成开源官方元数据刮削器（`stashapp/CommunityScrapers`、LANraragi 内置元数据插件、Audiobookshelf/Kavita 内置元数据）、自建非 DRM 中心 `limuyo/media-hub-lite` 以及官方合法免费 LLM API。

## 一键安装

```bash
git clone https://github.com/limuyo/fr-home-aio.git fr-home-aio && cd fr-home-aio && bash deploy.sh --yes
```

> 首次运行前可按需编辑 `.env`（由 `deploy.sh` 从 `.env.example` 生成）；详细部署后操作与 15GB 磁盘维护见 [MUSE_GUIDE.md](./MUSE_GUIDE.md)。

## v2.0 按需分层架构

### 1. Always-On 核心层（常驻 ~220 MB RAM，镜像 < 500 MB）

| 组件 | 作用 | 资源特征 |
| :--- | :--- | :--- |
| **Xray** + **Hysteria2** | 共享端口代理入口（TCP + UDP） | 常驻低开销 |
| **Caddy** (`172.28.0.10`) | 统一 `basic_auth` 入口 + **零容器静态 HTML 导航页**（`< 2ms` 响应，移除 Homepage 容器） | 极低内存 |
| **Tomato** (`tomato-webui`) | 小说下载 WebUI | 轻量常驻 |
| **media-backend** | 非 DRM 媒体中心下载后端（`FILE_TTL_MINUTES=30`） | 轻量常驻 |
| **2GB ZRAM** | 内存压缩交换空间 | **0 磁盘占用** |

### 2. On-Demand 重型服务层（默认不启动，通过 `profiles` 按需拉起）

使用 `./ctl.sh` 按需启停，避免常驻内存与磁盘爆满：

```bash
./ctl.sh on <svc>      # 启动单个重型服务
./ctl.sh off <svc>     # 停止单个重型服务
./ctl.sh only <svc>    # 仅保留指定重型服务，其余全部休眠
./ctl.sh sleep         # 停止所有重型服务，仅保留 Always-On 核心层
./ctl.sh status        # 查看当前运行状态、内存与磁盘占用
./ctl.sh clean         # 清理悬空镜像、构建缓存与临时文件
```

支持的重型服务名：`stash`、`kavita`、`lanraragi`、`abs`（`audiobookshelf`）、`tavern`（`sillytavern`）、`kikoeru`。

## 15GB 磁盘生存法则

- **同时仅拉取/启用 1–2 个重型应用**，用完立即 `./ctl.sh off <svc>` 或 `./ctl.sh sleep`。
- **临时下载自动过期**：`media-backend` 设置 `FILE_TTL_MINUTES=30`，防止下载缓存撑爆根分区。
- **极简备份保留**：`backup.sh` 默认 `KEEP_COUNT=1`，仅保留最新 1 份轻量配置与数据库备份。
- **警戒线清理**：磁盘使用率 **> 80%** 时立即执行 `./ctl.sh clean`。
- **2GB ZRAM**：使用压缩内存 Swap，**0 磁盘空间成本**。

## 4 核心端口（+1 可选）极简架构

| 变量 / 端口 | 协议 | 服务 | 说明 |
| :--- | :--- | :--- | :--- |
| `PORT_PROXY=24443` | TCP + UDP | Xray REALITY + Hysteria2 | 共享端口代理入口 |
| `PORT_WEB=24444` | TCP (HTTPS) | Caddy (`172.28.0.10`) | 统一 `basic_auth` 入口 + 静态 HTML 导航页（Stash / LANraragi / Kavita / Audiobookshelf / Tomato） |
| `PORT_DL=24445` | TCP (HTTPS) | Caddy (`172.28.0.10`) | `media-backend` 管理与下载入口 |
| `PORT_ST=24446` | TCP (HTTPS) | Caddy (`172.28.0.10`) | SillyTavern 交互入口 |
| `PORT_ASMR=24447`（可选） | TCP (HTTPS) | Caddy (`172.28.0.10`) | Kikoeru 可选服务入口 |

> 所有内部 Web 服务均不直接暴露公网端口，统一经由固定 IP `172.28.0.10` 的 Caddy 转发并鉴权。

## 性能与安全调优

- **内存硬限制**：`docker-compose.yml` 中每个容器均配置 `mem_limit`，避免单服务 OOM 拖垮整机。
- **SillyTavern 低配调优**（`templates/sillytavern-config.yaml`）：
  - `performance.lazyLoadCharacters: true`：按需加载角色卡，加快首屏 UI 加载速度。
  - `extensions.autoUpdate: false` 与 `extensions.models.autoDownload: false`：禁用后台自动更新与模型拉取，保护 15GB 磁盘与 CPU。
  - `basicAuthMode: false` + `forwardedHeaders.trustedProxies: ["127.0.0.1", "::1", "172.28.0.10"]`：由 Caddy 统一承担认证。
- **官方免费 LLM API 合规接入**：AI Horde（匿名 Key `0000000000`）、OpenRouter `:free` 模型、Mistral Free Tier、Google Gemini AI Studio。

## 仓库自动化审计

提交前或部署前运行快速审计脚本（Python 3 标准库即可运行，耗时 <0.2s）：

```bash
python3 audit/check_repo.py
```

审计覆盖：
1. 必备文件存在性（含 `ctl.sh` 与 `templates/portal-index.html.tmpl`）及 `deploy.sh` / `ctl.sh` / `backup.sh` 可执行权限与 `bash -n` 语法检查。
2. `docker-compose.yml` 与各 YAML 模板语法检查。
3. `templates/xray-config.json.tmpl`（将 `__PORT_PROXY__` 替换为 `24443` 后）JSON 解析检查。
4. `docker-compose.yml` v2.0 约束：无 `homepage` 容器、全部 6 个重型服务（`stash`、`kavita`、`lanraragi`、`audiobookshelf`、`sillytavern`、`kikoeru`）均定义 `profiles`、暴露端口数 ≤ 5、全部服务配置 `mem_limit`、`caddy` 固定 IP `172.28.0.10`。
5. 端口与模板占位符策略：禁止 `80`/`443` 端口绑定，`Caddyfile.tmpl` 使用 `{$PORT_WEB}`，`portal-index.html.tmpl` 使用 `__PORT_WEB__` 且不含 `${PORT_`。
6. 敏感信息泄露扫描（`AIza...`、`sk-...`、`ghp_...`、未转义真实 bcrypt 哈希）。

## 目录结构

```text
fr-home-aio/
├── docker-compose.yml
├── .env.example
├── deploy.sh
├── ctl.sh
├── backup.sh
├── audit/
│   └── check_repo.py
├── templates/
│   ├── Caddyfile.tmpl
│   ├── portal-index.html.tmpl
│   ├── lrr.conf
│   ├── sysctl-proxy.conf
│   ├── sillytavern-config.yaml
│   ├── stash-config.yml.tmpl
│   ├── hysteria.yaml.tmpl
│   └── xray-config.json.tmpl
├── .gitignore
├── README.md
└── MUSE_GUIDE.md
```
