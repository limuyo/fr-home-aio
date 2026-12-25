# fr-home-aio

面向低配 / 60GB 磁盘 VPS 的轻量一体化家庭媒体与 AI 交互栈部署仓库。
严格遵守合规原则：**不包含任何盗版源、DRM 绕过工具或非官方逆向代理 API**，仅集成开源官方元数据刮削器（`stashapp/CommunityScrapers`、LANraragi 内置元数据插件、Audiobookshelf/Kavita 内置元数据）、自建非 DRM 中心 `limuyo/media-hub-lite` 以及官方合法免费 LLM API。

## 一键安装

```bash
git clone https://github.com/limuyo/fr-home-aio.git fr-home-aio && cd fr-home-aio && bash deploy.sh --yes
```

> 首次运行前可按需通过环境变量传入端口与密码；详细部署后操作见 [MUSE_GUIDE.md](./MUSE_GUIDE.md)。

## 4 核心端口（+1 可选）极简架构

| 变量 / 端口 | 协议 | 服务 | 说明 |
| :--- | :--- | :--- | :--- |
| `PORT_PROXY=24443` | TCP + UDP | Xray REALITY + Hysteria2 | 共享端口代理入口 |
| `PORT_WEB=24444` | TCP (HTTPS) | Caddy (`172.28.0.10`) | 统一 `basic_auth` 入口（Homepage / Stash / LANraragi / Kavita / Audiobookshelf / Tomato） |
| `PORT_DL=24445` | TCP (HTTPS) | Caddy (`172.28.0.10`) | `media-backend` 管理与下载入口 |
| `PORT_ST=24446` | TCP (HTTPS) | Caddy (`172.28.0.10`) | SillyTavern 交互入口 |
| `PORT_ASMR=24447`（可选） | TCP (HTTPS) | Caddy (`172.28.0.10`) | Kikoeru 可选服务入口 |

> 所有内部 Web 服务均不直接暴露公网端口，统一经由固定 IP `172.28.0.10` 的 Caddy 转发并鉴权。

## 性能与空间优化

- **并行部署**：`deploy.sh` 并行执行 `docker compose pull`、Caddy bcrypt 哈希、Xray `x25519` 密钥与 Hysteria2 自签证书生成，浅克隆 `media-hub-lite`，大幅压缩装机耗时。
- **内存硬限制**：`docker-compose.yml` 中每个容器均配置 `mem_limit` 与 `cpus`，避免单服务 OOM 拖垮整机和梯子。
- **SillyTavern 低配调优**（`templates/sillytavern-config.yaml`）：
  - `performance.lazyLoadCharacters: true`：按需加载角色卡，显著加快首屏 UI 加载速度。
  - `extensions.autoUpdate: false` 与 `extensions.models.autoDownload: false`：禁用后台自动更新与模型拉取，保护 60GB 磁盘与 CPU。
  - `basicAuthMode: false` + `forwardedHeaders.trustedProxies: ["127.0.0.1", "::1", "172.28.0.10"]`：由 Caddy 统一承担认证，避免双重鉴权开销。
- **备份策略**：使用 `backup.sh` 定时备份配置与轻量数据库，排除大体积缓存/媒体文件。

## 仓库自动化审计

提交前或部署前运行快速审计脚本（Python 3 标准库即可运行，耗时 <0.2s）：

```bash
python3 audit/check_repo.py
```

## 目录结构

```text
fr-home-aio/
├── docker-compose.yml
├── .env.example
├── deploy.sh
├── backup.sh
├── audit/
│   └── check_repo.py
├── templates/
│   ├── Caddyfile.tmpl
│   ├── lrr.conf
│   ├── sysctl-proxy.conf
│   ├── sillytavern-config.yaml
│   ├── stash-config.yml.tmpl
│   ├── homepage-services.yaml.tmpl
│   ├── hysteria.yaml.tmpl
│   └── xray-config.json.tmpl
├── .gitignore
├── README.md
└── MUSE_GUIDE.md
```
