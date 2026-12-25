# fr-home-aio · Altare Free Sandbox 原生无 Docker 版

面向 **Altare Free Sandbox**（新加坡节点 · 3 GiB RAM / 125% CPU / 10 GiB 磁盘 / 无 Docker / 无 systemd / 默认仅 3 个端口）的纯原生二进制部署方案。

> 严格遵守合规原则：**不包含任何盗版源、DRM 绕过工具或非官方逆向代理 API**。仅使用开源官方元数据刮削器（`stashapp/CommunityScrapers`、Kavita 内置元数据）、用户自建非 DRM 中心 `limuyo/media-hub-lite` 以及官方合法免费 LLM API（AI Horde、OpenRouter `:free`、Mistral Free、Google Gemini AI Studio）。

## 为什么原生二进制优于 Docker

| 维度 | Docker 版（根目录） | Altare 原生版（本目录） |
| :--- | :--- | :--- |
| 运行依赖 | Docker + systemd + ZRAM + sysctl | **零 Docker、零 systemd、零内核调优** |
| 常驻磁盘占用 | 镜像层 + Overlay2（通常 1.5–4 GB+） | **< 250 MB**（单二进制直跑） |
| 常驻内存占用 | ~220 MB（含 daemon 开销） | **~80–120 MB** |
| 端口需求 | 4–5 个公网端口 | **1 个 Web 端口（+1 可选代理端口）** |
| 启动与切换 | `docker compose` 拉镜/启停 | `127.0.0.1` 进程管理，秒级切换 |

## 服务分层（Core 常驻 vs On-Demand 按需）

| 层级 | 组件 | 默认状态 | 估算占用 | 说明 |
| :--- | :--- | :--- | :--- | :--- |
| **Core Always-On** | **Caddy** | 常驻 | ~20 MB RAM | 统一 `:__PORT_WEB__` 入口 + `basic_auth` + 静态 HTML 导航页 |
| **Core Always-On** | **Tomato** | 常驻 | ~20 MB RAM | 轻量小说下载 WebUI |
| **Core Always-On** | **media-backend** | 常驻 | ~40 MB RAM | `limuyo/media-hub-lite` 后端（`FILE_TTL_MINUTES=20`） |
| **Core Optional** | **Xray** | **默认关闭** (`ENABLE_PROXY=0`) | ~20 MB RAM | 仅在用户确认风险并显式开启时启用 |
| **On-Demand** | **kavita** | 按需 | 按需启停 | 统一替代 `LANraragi + Kavita`，节省一半内存与磁盘 |
| **On-Demand** | **stash** | 按需 | 按需启停 | 媒体管理 + `stashapp/CommunityScrapers` 官方刮削 |
| **On-Demand** | **tavern** | 按需 | 按需启停 | SillyTavern 前端（仅对接官方合法免费 LLM API） |

> Core 常驻总计：**磁盘 < 250 MB，内存约 80–120 MB**。重型服务默认不安装/不常驻，按需通过 `./ctl.sh` 启停。

## 单端口 `<PORT_WEB>` + 根路径切换 + SSH 隧道

Altare Free Sandbox 默认仅分配 **3 个端口**（通常为 `<SSH_PORT>`、`<PORT_WEB>`、`<PORT_PROXY>`），为节省 Altare Bolts 且不申请额外端口：

- **统一入口**：所有内部 Web 服务均监听 `127.0.0.1`，仅由 Caddy 暴露单一 `:__PORT_WEB__` 并强制 `basic_auth`。
- **零额外端口切换 SillyTavern**：使用 `./ctl.sh web-root tavern` 将根路径直接切为 SillyTavern；用完执行 `./ctl.sh web-root portal` 切回导航页。
- **SSH 本地隧道（无需暴露端口）**：需要临时并行访问某内部服务时，在本地执行 SSH 端口转发直接访问 `127.0.0.1`，无需在 Altare 面板购买额外端口。

```bash
ssh -p <SSH_PORT> -L 8000:127.0.0.1:8000 <USER>@<HOST>
```

## Altare ToS 与未确认项（诚实声明）

- **代理/VPN 风险**：Altare 禁止公共代理/VPN；**个人带认证节点属于灰色地带，存在封禁风险**。因此 `.env.example` 默认 `ENABLE_PROXY=0`，仅作 Opt-in，开启前必须确认接受风险。
- **UDP 状态未确认**：沙箱是否放行入站 UDP 尚未验证，默认 `ENABLE_HY2=0`。**请务必先运行 `bash probe.sh` 实测环境。**
- **重启自启**：无 systemd 环境下，建议在 Altare 面板的 Startup Command 中填入：
  ```bash
  bash ~/fr-home-aio/altare-native/start.sh --foreground
  ```
- **10 GiB 磁盘生存法则**：
  - `media-backend` 默认 `FILE_TTL_MINUTES=20`，临时文件自动清理。
  - `backup.sh` 默认 `KEEP_COUNT=1`，仅保留最新 1 份轻量备份。
  - 磁盘告警或用完重型应用后，及时执行 `./ctl.sh clean` 或 `./ctl.sh uninstall <app>`。

## 快速开始

```bash
cd ~/fr-home-aio/altare-native

# 1. 先探测沙箱环境（CPU / RAM / 磁盘 / UDP / 权限 / 端口）
bash probe.sh

# 2. 仓库静态自检（可选，推荐）
python3 audit/check_altare.py

# 3. 安装 Core 组件
bash install.sh --yes

# 4. 日常控制
./ctl.sh status
./ctl.sh on kavita            # 或 stash / tavern
./ctl.sh off kavita
./ctl.sh only tavern          # 仅保留 tavern，其余按需服务休眠
./ctl.sh web-root tavern      # 单端口根路径切为 SillyTavern
./ctl.sh web-root portal      # 切回静态导航页
./ctl.sh clean                # 清理缓存与临时文件
./ctl.sh uninstall kavita     # 卸载不常用应用以回收磁盘
```

> 给 MuseAI / 自动化代理的逐步执行手册见 [MUSE_GUIDE.md](./MUSE_GUIDE.md)。
