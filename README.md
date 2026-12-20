# Hermes CTL

**仓库：** <https://github.com/byJoey/hermesctl>

面向 [Nous Research Hermes Agent](https://github.com/NousResearch/hermes-agent) 的 **交互式控制面板**（Bash + [gum](https://github.com/charmbracelet/gum)）。将官方 CLI 与常见运维动作收进菜单，并继承 [OpenClaw CTL (openclawctl)](https://github.com/byJoey/openclawctl) 中 **CLIProxyAPI / 第三方 API 密钥** 的管理思路，用 `hermes config set` 与 `~/.hermes/.env` 对接 Hermes。

- **官方文档：** <https://hermes-agent.nousresearch.com/docs/>
- **CLI 参考：** <https://hermes-agent.nousresearch.com/docs/reference/cli-commands>

## 交互原则

- 选项与表单一律在 **本脚本 + gum** 中完成。
- 调用 `hermes` 时只带 **子命令与参数**，不进入官方的 `hermes model` / `hermes setup` / `gateway setup` / `sessions browse` / `tools` 全屏配置等交互界面（减少与 gum 菜单的割裂感）。
- 默认模型等通过 **`hermes config set model.*`** 或 **`hermes auth add … --api-key`** 等传参方式写入；少数命令（如 `mcp add` 连接后）上游仍可能在终端询问 y/n，属 Hermes 内部行为。

## 功能概览

| 区域 | 说明 |
|------|------|
| 安装与升级 | 官方 `install.sh`、`hermes update`、`hermes uninstall` |
| 对话与会话 | TUI、`sessions`、`chat -q` |
| 消息网关 | `gateway` 启停/服务、`whatsapp`、配对 |
| 模型与认证 | `model`、`auth`、`tools`、`setup` |
| **第三方 API** | LLM/工具环境变量向导、**CLIProxyAPI 全菜单**、一键 `OPENAI_BASE_URL` 指向本机代理 |
| 技能与插件 | `skills`、`plugins` |
| 记忆 / Honcho / MCP / Cron / Webhook | 对应 `hermes` 子命令 |
| 日志与诊断 | `logs`、`doctor`、`dump`、`status`、`insights` |
| 配置 | `config`、`nano` 编辑 `.env` |
| OpenClaw 迁移 | `hermes claw migrate` |
| Profile / 备份 | `profile`、打包 `~/.hermes` |
| 补全与 ACP | `completion`、`hermes acp` |

**平台：** macOS、Linux、**WSL2**（不支持原生 Windows；与 Hermes 官方一致）。

## 系统要求

- `bash`、`curl`、`git`
- 首次运行会尝试安装 **gum**（必选）、**fzf**（可选）、**python3**（用于 CLIProxy 配置里写入 API Key 等）

## 用法

### 克隆本仓库

```bash
git clone https://github.com/byJoey/hermesctl.git
cd hermesctl
chmod +x hermesctl.sh
./hermesctl.sh
```

### 一行下载运行（与克隆等价，便于随手试）

```bash
curl -fsSL https://raw.githubusercontent.com/byJoey/hermesctl/main/hermesctl.sh -o hermesctl.sh && chmod +x hermesctl.sh && ./hermesctl.sh
```

### 直接运行（本地已有脚本时）

```bash
chmod +x hermesctl.sh
./hermesctl.sh
```

### 快捷命令 `hc`

首次启动脚本会把自身复制到 `~/.local/bin/hermesctl.sh` 并生成 `~/.local/bin/hc`，并在 `~/.zshrc` / `~/.bashrc` 中追加 `PATH`（若尚未包含）。之后：

```bash
source ~/.zshrc   # 或 ~/.bashrc
hc
```

### 帮助

```bash
./hermesctl.sh --help
```

## 第三方 API 与 CLIProxy

- **Hermes** 侧通过 **`hermes config set <VAR> <value>`** 写入密钥与端点，完整变量表见 [Environment Variables](https://hermes-agent.nousresearch.com/docs/reference/environment-variables)。
- **CLIProxyAPI** 子菜单与 OpenClaw CTL 类似：启停服务、OAuth 登录、生成/查看 `sk-`、编辑配置、更新与卸载。
- **一键对接本机 CLIProxy**：自动读取配置中的监听端口（默认 `8317`），设置  
  `OPENAI_BASE_URL=http://127.0.0.1:<port>/v1` 与 `OPENAI_API_KEY`，然后请在 **`hermes model`** 中选择对应的 OpenAI 兼容路由。

## 与 OpenClaw CTL 的关系

- **OpenClaw CTL** 面向 OpenClaw / MoltBot 网关与 `openclaw.json` 等。
- **Hermes CTL** 面向 Hermes 的 `hermes` CLI 与 `~/.hermes`；仅将 **CLIProxyAPI 操作与「第三方密钥」交互模式** 迁移过来，并非复刻全部 OpenClaw 逻辑。

## 致谢

- [Hermes Agent](https://github.com/NousResearch/hermes-agent) — Nous Research  
- [OpenClaw CTL / openclawctl](https://github.com/byJoey/openclawctl) — 交互与 CLIProxy 管理参考  
- [cliproxyapi-installer](https://github.com/brokechubb/cliproxyapi-installer) — CLIProxyAPI Linux 更新路径  

## 许可证

[MIT + NO CLAUDE (MITNC-1.0)](LICENSE)：对除 Anthropic 及其模型与爬虫以外的所有人按 MIT 条款开放。
