# MUSE_GUIDE · Altare Free Sandbox 原生版操作手册

本手册供 **MuseAI / 部署代理** 按顺序执行。每一步都以「先探测、后安装、默认关闭高风险项、严控 10 GiB 磁盘」为原则。

## Step 1：拉取仓库并运行环境探测（必做）

```bash
git clone https://github.com/limuyo/fr-home-aio.git ~/fr-home-aio
cd ~/fr-home-aio/altare-native
bash probe.sh
```

**向用户汇报的探测结论（安装前完成）：**
- CPU / 内存 / 根分区剩余空间（确认是否接近 `3 GiB RAM / 10 GiB Disk`）
- 是否存在 Docker / systemd（预期均不可用）
- UDP 出站/入站支持情况（决定是否永远保持 `ENABLE_HY2=0`）
- 已分配的 `<HOST>`、`<SSH_PORT>`、`<PORT_WEB>`、`<PORT_PROXY>`

## Step 2：自检与安装 Core

```bash
cd ~/fr-home-aio/altare-native
python3 audit/check_altare.py
```

确认全部通过后，根据用户提供的参数生成 `.env` 并安装：
- `<HOST>`：Altare 分配的服务器地址
- `<SSH_PORT>`：SSH 端口
- `<PORT_WEB>`：单一 Web 入口端口（**不要使用 80 或 443**）
- `<PORT_PROXY>`：代理端口（仅当用户明确要求开启时使用，**不要使用 443**）

> **代理 Opt-in 确认**：向用户明确说明 Altare 禁止公共代理/VPN、个人带认证节点属于灰色地带且有封禁风险。只有用户明确同意后才可将 `.env` 中的 `ENABLE_PROXY=0` 改为 `ENABLE_PROXY=1`；UDP 未确认前保持 `ENABLE_HY2=0`。

```bash
bash install.sh --yes
```

## Step 3：状态验收与面板自启配置

```bash
./ctl.sh status
df -h /
```

验收标准：
- `Core` 服务（Caddy + Tomato + media-backend）正常运行且监听 `127.0.0.1` / `:__PORT_WEB__`。
- `df -h /` 使用率 **< 25%**（给 10 GiB 沙箱留足余量）。
- 若 Altare 面板支持自定义 Startup Command，填入：
  ```bash
  bash ~/fr-home-aio/altare-native/start.sh --foreground
  ```

## Step 4：按需启用重型服务与单端口切换

```bash
# 按需启用 Kavita（统一替代 LANraragi + Kavita）
./ctl.sh on kavita

# 按需启用 Stash（官方元数据刮削）
./ctl.sh on stash

# 切换 SillyTavern：只留 tavern 并将单端口根路径切过去
./ctl.sh only tavern
./ctl.sh web-root tavern

# 用完切回静态导航页并回收内存
./ctl.sh web-root portal
./ctl.sh off tavern
```

也可以在不切换根路径的情况下，通过 SSH 本地隧道临时访问内部服务：

```bash
ssh -p <SSH_PORT> -L <LOCAL_PORT>:127.0.0.1:<INTERNAL_PORT> <USER>@<HOST>
```

### SillyTavern 官方合法免费 LLM API 对接表

| 服务商 | API 类型 | 说明 |
| :--- | :--- | :--- |
| **AI Horde** | 匿名/官方免费池 | API Key 填写 `0000000000` 即可测试 |
| **OpenRouter** | OpenAI 兼容 | 选择带 `:free` 后缀的免费模型 |
| **Mistral Free** | OpenAI 兼容 | 官方免费层级配额 |
| **Google Gemini AI Studio** | Google AI / 官方 API | 使用用户自申请的官方 Key（切勿写入仓库） |

> 严禁接入任何非官方逆向代理 API 或在仓库/日志中明文保存真实密钥。

## Step 5：10 GiB 磁盘日常维护

- **自动策略**：`media-backend` 默认 `FILE_TTL_MINUTES=20`；`backup.sh` 默认 `KEEP_COUNT=1`。
- **清理缓存与临时文件**：
  ```bash
  ./ctl.sh clean
  ```
- **卸载不常用的按需应用**：
  ```bash
  ./ctl.sh uninstall kavita
  ./ctl.sh uninstall stash
  ./ctl.sh uninstall tavern
  ```
- **轻量备份**：
  ```bash
  bash backup.sh
  ```
