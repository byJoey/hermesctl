#!/usr/bin/env bash
#
# Hermes CTL — 深度适配 Nous Hermes Agent（交互式控制面板）
# 设计：一切在「本脚本 + gum」里选参数；调用 hermes 时只传 CLI 参数，不进入官方 model/setup/
# gateway setup/tools TUI 等交互菜单（避免与 gum 界面割裂）。
# 文档: https://hermes-agent.nousresearch.com/docs/
# CLI 参考: https://hermes-agent.nousresearch.com/docs/reference/cli-commands
#
set -euo pipefail

HERMES_DOCS="https://hermes-agent.nousresearch.com/docs/"
HERMES_REPO="https://github.com/NousResearch/hermes-agent"
INSTALL_ONELINER='curl -fsSL https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.sh | bash'
HERMES_HOME="${HOME}/.hermes"
BACKUP_ROOT="${HOME}/hermes-backups"

SCRIPT_PATH="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)/$(basename "${BASH_SOURCE[0]:-$0}")"

# ── 基础工具 ─────────────────────────────────────────────────────────

is_macos() { [[ "$(uname -s)" == "Darwin" ]]; }
is_linux() { [[ "$(uname -s)" == "Linux" ]]; }
is_wsl() { [[ -n "${WSL_DISTRO_NAME:-}" ]] || grep -qi microsoft /proc/version 2>/dev/null; }

unsupported_windows_native() {
	case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) return 0 ;; esac
	return 1
}

_ensure_brew() {
	if ! command -v brew &>/dev/null; then
		[[ -f /opt/homebrew/bin/brew ]] && eval "$(/opt/homebrew/bin/brew shellenv)"
		[[ -f /usr/local/bin/brew ]] && eval "$(/usr/local/bin/brew shellenv)"
	fi
	command -v brew &>/dev/null
}

_install_gum_binary() {
	local arch os url latest tmp
	case "$(uname -m)" in
		x86_64)  arch="x86_64" ;;
		aarch64|arm64) arch="arm64" ;;
		armv7l)  arch="armv7" ;;
		*) echo "不支持的架构: $(uname -m)"; return 1 ;;
	esac
	case "$(uname -s)" in
		Darwin) os="darwin" ;;
		Linux)  os="linux" ;;
		*) echo "请用 brew / 包管理器安装 gum"; return 1 ;;
	esac
	latest=$(curl -fsSL https://api.github.com/repos/charmbracelet/gum/releases/latest \
		| grep '"tag_name"' | sed 's/.*"v\([^"]*\)".*/\1/')
	[[ -z "$latest" ]] && { echo "获取 gum 版本失败"; return 1; }
	url="https://github.com/charmbracelet/gum/releases/download/v${latest}/gum_${latest}_${os}_${arch}.tar.gz"
	tmp=$(mktemp -d)
	local bindir="/usr/local/bin"
	[[ -w "$bindir" ]] || bindir="${HOME}/.local/bin"
	mkdir -p "$bindir"
	curl -fsSL "$url" -o "$tmp/gum.tar.gz" \
		&& tar -xzf "$tmp/gum.tar.gz" -C "$tmp" \
		&& install -m 755 "$tmp/gum" "$bindir/gum"
	rm -rf "$tmp"
	export PATH="${bindir}:$PATH"
	command -v gum &>/dev/null
}

install_gum() {
	command -v gum &>/dev/null && return 0
	echo "正在安装 gum…"
	if command -v brew &>/dev/null; then
		brew install gum
	elif command -v apt &>/dev/null; then
		command -v gpg &>/dev/null || sudo apt-get install -y gnupg 2>/dev/null || true
		if sudo mkdir -p /etc/apt/keyrings 2>/dev/null && curl -fsSL https://repo.charm.sh/apt/gpg.key \
			| sudo gpg --dearmor -o /etc/apt/keyrings/charm.gpg 2>/dev/null; then
			echo "deb [signed-by=/etc/apt/keyrings/charm.gpg] https://repo.charm.sh/apt/ * *" \
				| sudo tee /etc/apt/sources.list.d/charm.list >/dev/null
			sudo apt-get update -y 2>/dev/null && sudo apt-get install -y gum 2>/dev/null || true
		fi
		command -v gum &>/dev/null || _install_gum_binary
	elif command -v dnf &>/dev/null; then
		sudo tee /etc/yum.repos.d/charm.repo >/dev/null <<'REPO'
[charm]
name=Charm
baseurl=https://repo.charm.sh/yum/
enabled=1
gpgcheck=1
gpgkey=https://repo.charm.sh/yum/gpg.key
REPO
		sudo dnf install -y gum 2>/dev/null || _install_gum_binary
	elif command -v yum &>/dev/null; then
		sudo tee /etc/yum.repos.d/charm.repo >/dev/null <<'REPO'
[charm]
name=Charm
baseurl=https://repo.charm.sh/yum/
enabled=1
gpgcheck=1
gpgkey=https://repo.charm.sh/yum/gpg.key
REPO
		sudo yum install -y gum 2>/dev/null || _install_gum_binary
	elif command -v apk &>/dev/null; then
		sudo apk add gum 2>/dev/null || _install_gum_binary
	elif command -v pacman &>/dev/null; then
		sudo pacman -S --noconfirm gum 2>/dev/null || _install_gum_binary
	elif command -v zypper &>/dev/null; then
		sudo zypper install -y gum 2>/dev/null || _install_gum_binary
	else
		_install_gum_binary
	fi
	command -v gum &>/dev/null || { echo "gum 安装失败: https://github.com/charmbracelet/gum"; return 1; }
}

install_fzf() {
	command -v fzf &>/dev/null && return 0
	echo "正在安装 fzf…"
	if command -v brew &>/dev/null; then
		brew install fzf
	elif command -v apt &>/dev/null; then
		sudo apt-get install -y fzf 2>/dev/null || true
	elif command -v dnf &>/dev/null; then
		sudo dnf install -y fzf 2>/dev/null || true
	elif command -v pacman &>/dev/null; then
		sudo pacman -S --noconfirm fzf 2>/dev/null || true
	else
		echo "未能自动安装 fzf（可选）。https://github.com/junegunn/fzf"
		return 0
	fi
	command -v fzf &>/dev/null || return 0
}

install_base_deps() {
	local need=()
	for c in curl git; do
		command -v "$c" &>/dev/null || need+=("$c")
	done
	[[ ${#need[@]} -eq 0 ]] && return 0
	if is_macos; then
		_ensure_brew || return 1
		brew install "${need[@]}" nano jq python3 2>/dev/null || brew install "${need[@]}" 2>/dev/null || true
	elif command -v apt &>/dev/null; then
		sudo apt-get update -y 2>/dev/null && sudo apt-get install -y curl git nano jq python3 2>/dev/null || true
	elif command -v dnf &>/dev/null; then
		sudo dnf install -y curl git nano jq python3 2>/dev/null || true
	elif command -v pacman &>/dev/null; then
		sudo pacman -Sy --noconfirm --needed curl git nano jq 2>/dev/null || true
	fi
	command -v git &>/dev/null || { echo "需要 git"; return 1; }
	command -v curl &>/dev/null || { echo "需要 curl"; return 1; }
}

_install_hc_shortcut() {
	local store="${HOME}/.local/bin"
	mkdir -p "$store"
	local target="${store}/hermesctl.sh"
	cp -f "$SCRIPT_PATH" "$target" 2>/dev/null || ln -sf "$SCRIPT_PATH" "$target" 2>/dev/null || true
	chmod +x "$target" 2>/dev/null || true
	local hc="${store}/hc"
	cat > "$hc" <<EOF
#!/usr/bin/env bash
exec bash "${target}" "\$@"
EOF
	chmod +x "$hc"
	for rc in "${HOME}/.zshrc" "${HOME}/.bashrc"; do
		[[ -f "$rc" ]] || continue
		grep -qF '.local/bin' "$rc" 2>/dev/null && continue
		echo "export PATH=\"\${HOME}/.local/bin:\$PATH\"" >> "$rc"
	done
	export PATH="${store}:$PATH"
}

# ── UI（gum）────────────────────────────────────────────────────────

break_end() {
	echo
	gum style --foreground 240 "  ───────────────────────────────────────  "
	gum input --placeholder "» 按回车继续 «" --prompt "  " >/dev/null || true
	clear
}

ui_header() {
	gum style --bold --foreground 220 \
		--border rounded --border-foreground 220 \
		--padding "0 2" "$@"
	echo
}

ui_ok()   { gum style --foreground 46  "  ◉  $*"; }
ui_err()  { gum style --foreground 196 "  ✗  $*"; }
ui_warn() { gum style --foreground 208 "  ⚡  $*"; }
ui_info() { gum style --foreground 51  "  ◈  $*"; }
ui_step() { echo; gum style --bold --foreground 201 "  ▶  $*"; echo; }

# ── Hermes 调用 ─────────────────────────────────────────────────────

have_hermes() { command -v hermes &>/dev/null; }

hermes_cmd() {
	set +e
	hermes "$@"
	local r=$?
	set -e
	return "$r"
}

hermes_line() {
	have_hermes && hermes version 2>/dev/null | head -1 || echo "未安装"
}

gateway_hint_wsl() {
	is_wsl && ui_warn "WSL 上建议用「网关 · 前台运行 hermes gateway run」+ tmux，而非 systemd 的 start。"
}

require_hermes() {
	if ! have_hermes; then
		ui_err "未找到 hermes。请先执行「安装 · 官方一键安装」。"
		break_end
		return 1
	fi
	return 0
}

# ── 仅传参：模型 / 凭证 / 网关环境（不调用 hermes model、hermes setup 等官方交互）──

OPENROUTER_PUBLIC_BASE="https://openrouter.ai/api/v1"

ctl_config_set() {
	require_hermes || return 1
	[[ -n "${1:-}" && -n "${2:-}" ]] || return 1
	hermes_cmd config set "$1" "$2"
}

ctl_apply_model_preset() {
	require_hermes || return 1
	local prov mid slug url mode
	prov=$(gum choose --height 18 --cursor "❯ " \
		--header $'选择推理后端 → 再输入模型 ID\n' \
		"openrouter" \
		"anthropic" \
		"huggingface" \
		"gemini（Google AI Studio）" \
		"zai（GLM）" \
		"kimi-coding" \
		"deepseek" \
		"minimax" \
		"custom（自填 provider / URL）") || return 0

	case "$prov" in
		openrouter)
			mid=$(gum input --placeholder "如 anthropic/claude-sonnet-4.6" --prompt "model.default> ") || return 0
			[[ -n "$mid" ]] || return 0
			ctl_config_set model.provider openrouter
			ctl_config_set model.base_url "$OPENROUTER_PUBLIC_BASE"
			ctl_config_set model.api_mode chat_completions
			ctl_config_set model.default "$mid"
			;;
		anthropic)
			mid=$(gum input --placeholder "如 claude-sonnet-4-20250514" --prompt "model.default> ") || return 0
			[[ -n "$mid" ]] || return 0
			ctl_config_set model.provider anthropic
			ctl_config_set model.default "$mid"
			;;
		huggingface)
			mid=$(gum input --placeholder "HF 模型 id" --prompt "model.default> ") || return 0
			[[ -n "$mid" ]] || return 0
			ctl_config_set model.provider huggingface
			ctl_config_set model.default "$mid"
			;;
		*gemini*)
			mid=$(gum input --placeholder "如 gemini-2.5-pro-preview" --prompt "model.default> ") || return 0
			[[ -n "$mid" ]] || return 0
			ctl_config_set model.provider gemini
			ctl_config_set model.default "$mid"
			;;
		*zai*)
			mid=$(gum input --placeholder "如 glm-4-plus" --prompt "model.default> ") || return 0
			[[ -n "$mid" ]] || return 0
			ctl_config_set model.provider zai
			ctl_config_set model.default "$mid"
			;;
		*kimi*)
			mid=$(gum input --placeholder "模型 id" --prompt "model.default> ") || return 0
			[[ -n "$mid" ]] || return 0
			ctl_config_set model.provider kimi-coding
			ctl_config_set model.default "$mid"
			;;
		deepseek)
			mid=$(gum input --placeholder "如 deepseek-chat" --prompt "model.default> ") || return 0
			[[ -n "$mid" ]] || return 0
			ctl_config_set model.provider deepseek
			ctl_config_set model.default "$mid"
			;;
		minimax)
			mid=$(gum input --placeholder "模型 id" --prompt "model.default> ") || return 0
			[[ -n "$mid" ]] || return 0
			ctl_config_set model.provider minimax
			ctl_config_set model.default "$mid"
			;;
		*custom*)
			slug=$(gum input --placeholder "provider slug，如 openrouter" --prompt "model.provider> ") || return 0
			mid=$(gum input --placeholder "model.default" --prompt "model.default> ") || return 0
			url=$(gum input --placeholder "model.base_url（可空）" --prompt "base_url> ") || true
			mode=$(gum input --placeholder "model.api_mode（可空，如 chat_completions）" --prompt "api_mode> ") || true
			[[ -n "$slug" && -n "$mid" ]] || return 0
			ctl_config_set model.provider "$slug"
			ctl_config_set model.default "$mid"
			[[ -n "$url" ]] && ctl_config_set model.base_url "$url"
			[[ -n "$mode" ]] && ctl_config_set model.api_mode "$mode"
			;;
		*) return 0 ;;
	esac
	ui_ok "已写入 model.*。请确保 API Key 已在 .env 或 hermes auth add。"
}

menu_auth_list_remove_reset() {
	require_hermes || return 1
	local sub p t pf
	sub=$(gum choose "auth 子命令" "list" "remove" "reset") || return 0
	case "$sub" in
		list)
			pf=$(gum input --placeholder "provider 筛选（可空）" --prompt "provider> ") || true
			[[ -n "$pf" ]] && hermes_cmd auth list "$pf" || hermes_cmd auth list
			;;
		remove)
			p=$(gum input --placeholder "provider id" --prompt "provider> ") || return 0
			t=$(gum input --placeholder "index / id / label" --prompt "target> ") || return 0
			hermes_cmd auth remove "$p" "$t"
			;;
		reset)
			p=$(gum input --placeholder "provider id" --prompt "provider> ") || return 0
			hermes_cmd auth reset "$p"
			;;
	esac
}

ctl_auth_add_parametric() {
	require_hermes || return 1
	local how p key oauth_extra=()
	how=$(gum choose "凭证类型" "API Key（hermes auth add … --api-key）" "OAuth（hermes auth add … --type oauth）") || return 0
	p=$(gum choose --height 16 --cursor "❯ " \
		"openrouter" "anthropic" "openai-codex" "huggingface" "deepseek" \
		"minimax" "zai" "kimi-coding" "其它（手动输入 provider id）") || return 0
	[[ "$p" == *其它* ]] && p=$(gum input --placeholder "provider id" --prompt "provider> ") || true
	[[ -n "$p" ]] || return 0

	if [[ "$how" == *API* ]]; then
		key=$(gum input --placeholder "粘贴 API Key" --prompt "key> " --password) || return 0
		[[ -n "$key" ]] || return 0
		hermes_cmd auth add "$p" --type api-key --api-key "$key"
	else
		gum confirm "使用 --no-browser（SSH/无桌面）？" && oauth_extra+=(--no-browser)
		ui_warn "OAuth 过程中若 hermes 在终端提问，请在本窗口作答。"
		hermes_cmd auth add "$p" --type oauth "${oauth_extra[@]}"
	fi
}

ctl_setup_noninteractive() {
	require_hermes || return 1
	ui_warn "将执行: hermes setup <段> --non-interactive（依赖已有环境变量与 config）。"
	local s
	s=$(gum choose "setup 段" "model" "tts" "terminal" "gateway" "tools" "agent") || return 0
	gum spin --spinner meter --title "hermes setup $s --non-interactive" -- \
		env HERMES_SETUP_SECTION="$s" bash -c 'hermes setup "$HERMES_SETUP_SECTION" --non-interactive'
}

menu_gateway_env_tokens() {
	require_hermes || return 1
	local plat t a x y en mode users
	plat=$(gum choose "平台环境变量（hermes config set → .env）" \
		"Telegram" "Discord" "Slack" "WhatsApp" "返回") || return 0
	case "$plat" in
		*Telegram*)
			t=$(gum input --placeholder "TELEGRAM_BOT_TOKEN" --prompt "token> " --password) || return 0
			a=$(gum input --placeholder "TELEGRAM_ALLOWED_USERS（可选）" --prompt "users> ") || true
			[[ -n "$t" ]] && hermes_cmd config set TELEGRAM_BOT_TOKEN "$t"
			[[ -n "$a" ]] && hermes_cmd config set TELEGRAM_ALLOWED_USERS "$a"
			;;
		*Discord*)
			t=$(gum input --placeholder "DISCORD_BOT_TOKEN" --prompt "token> " --password) || return 0
			a=$(gum input --placeholder "DISCORD_ALLOWED_USERS（可选）" --prompt "users> ") || true
			[[ -n "$t" ]] && hermes_cmd config set DISCORD_BOT_TOKEN "$t"
			[[ -n "$a" ]] && hermes_cmd config set DISCORD_ALLOWED_USERS "$a"
			;;
		*Slack*)
			x=$(gum input --placeholder "SLACK_BOT_TOKEN xoxb-…" --prompt "xoxb> " --password) || return 0
			y=$(gum input --placeholder "SLACK_APP_TOKEN xapp-…" --prompt "xapp> " --password) || return 0
			a=$(gum input --placeholder "SLACK_ALLOWED_USERS（可选）" --prompt "users> ") || true
			[[ -n "$x" ]] && hermes_cmd config set SLACK_BOT_TOKEN "$x"
			[[ -n "$y" ]] && hermes_cmd config set SLACK_APP_TOKEN "$y"
			[[ -n "$a" ]] && hermes_cmd config set SLACK_ALLOWED_USERS "$a"
			;;
		*WhatsApp*)
			en=$(gum choose "WHATSAPP_ENABLED" "true" "false") || return 0
			mode=$(gum choose "WHATSAPP_MODE" "bot" "self-chat") || return 0
			users=$(gum input --placeholder "WHATSAPP_ALLOWED_USERS" --prompt "users> ") || true
			hermes_cmd config set WHATSAPP_ENABLED "$en"
			hermes_cmd config set WHATSAPP_MODE "$mode"
			[[ -n "$users" ]] && hermes_cmd config set WHATSAPP_ALLOWED_USERS "$users"
			ui_info "桥接与 QR 配对请仍按官方文档执行；此处仅写环境变量。"
			;;
		*) return 0 ;;
	esac
	ui_ok "已写入（若键名随版本变动请以 hermes config show 为准）。"
}

ctl_tools_platform() {
	gum choose --height 12 --cursor "❯ " "cli" "telegram" "discord" "slack" "gateway"
}

open_url() {
	local url="$1"
	if is_macos; then open "$url" 2>/dev/null || true
	elif command -v xdg-open &>/dev/null; then xdg-open "$url" 2>/dev/null || true
	else ui_info "请打开: $url"
	fi
}

# ── 安装 / 升级 ─────────────────────────────────────────────────────

run_official_install() {
	ui_step "官方一键安装（install.sh）"
	echo
	gum style --foreground 240 "  $INSTALL_ONELINER"
	echo
	gum confirm "确认执行？" || return 0
	bash -c "$INSTALL_ONELINER"
	ui_warn "完成后请: source ~/.zshrc 或 source ~/.bashrc"
	break_end
}

manual_install_print() {
	gum style --bold "手动安装摘要（详见文档 Installation）"
	cat <<EOF

  git clone --recurse-submodules ${HERMES_REPO}.git && cd hermes-agent
  curl -LsSf https://astral.sh/uv/install.sh | sh
  uv venv venv --python 3.11 && export VIRTUAL_ENV="\$PWD/venv"
  uv pip install -e ".[all]"
  mkdir -p ~/.hermes/{cron,sessions,logs,memories,skills,pairing,hooks,image_cache,audio_cache,whatsapp/session}
  cp cli-config.yaml.example ~/.hermes/config.yaml && touch ~/.hermes/.env
  mkdir -p ~/.local/bin && ln -sf "\$PWD/venv/bin/hermes" ~/.local/bin/hermes

  文档: ${HERMES_DOCS}getting-started/installation
EOF
	break_end
}

menu_install_update() {
	while true; do
		clear
		ui_header "安装与升级"
		local c
		c=$(gum choose --height 14 --cursor "❯ " \
			--header $'↑↓ Enter 确认 · q 退出\n' \
			"官方一键安装 install.sh" \
			"hermes update（升级 Hermes）" \
			"hermes uninstall（卸载）" \
			"查看手动安装说明" \
			"返回") || break
		case "$c" in
			*"一键安装"*)    run_official_install ;;
			*"hermes update"*)
				require_hermes || continue
				gum spin --spinner meter --title "hermes update…" -- bash -c 'hermes update'
				break_end
				;;
			*"uninstall"*)
				require_hermes || continue
				gum confirm "确认卸载 Hermes？（可加 --full 删数据）" || continue
				local full=""
				gum confirm "同时删除 ~/.hermes 配置与数据（--full）？" && full="--full"
				gum confirm "最终确认执行卸载？" || continue
				if [[ -n "$full" ]]; then
					hermes_cmd uninstall --full --yes
				else
					hermes_cmd uninstall --yes
				fi
				break_end
				;;
			*"手动"*)        manual_install_print ;;
			*) break ;;
		esac
	done
}

# ── 对话与会话 ───────────────────────────────────────────────────────

menu_chat_sessions() {
	while true; do
		clear
		ui_header "对话与会话（仅传参，不进入官方会话浏览器 TUI）"
		require_hermes || { break_end; break; }
		local c
		c=$(gum choose --height 16 --cursor "❯ " \
			--header $'↑↓ Enter · q 退出\n' \
			"继续最近会话：hermes chat -c" \
			"按会话 ID 续聊：hermes chat -r <id>" \
			"会话列表：hermes sessions list" \
			"会话统计：hermes sessions stats" \
			"导出：hermes sessions export（填路径）" \
			"删除 / 清理 / 重命名（传参）" \
			"一键提问：hermes chat -q …" \
			"全屏 Hermes 对话（官方 TUI，可选）" \
			"返回") || break
		case "$c" in
			*"继续最近"*)    hermes_cmd chat -c; break_end ;;
			*"会话 ID"*)
				local sid
				sid=$(gum input --placeholder "session id" --prompt "id> ") || continue
				[[ -n "$sid" ]] && hermes_cmd chat -r "$sid"
				break_end
				;;
			*"list"*)         hermes_cmd sessions list; break_end ;;
			*"stats"*)        hermes_cmd sessions stats; break_end ;;
			*"导出"*)
				local out
				out=$(gum input --placeholder "输出 JSONL 路径，或 -" --prompt "path> ") || continue
				[[ -n "$out" ]] && hermes_cmd sessions export "$out"
				break_end
				;;
			*"删除"*)
				local sub jid title_new
				sub=$(gum choose "操作" "delete（需 id）" "prune（按天数）" "rename") || continue
				case "$sub" in
					*delete*)
						jid=$(gum input --placeholder "session_id" --prompt "id> ") || continue
						gum confirm "确认删除？" && hermes_cmd sessions delete "$jid" --yes
						;;
					*prune*)
						local days
						days=$(gum input --placeholder "天数，默认 90" --prompt "older-than> ") || continue
						gum confirm "确认 prune？" && hermes_cmd sessions prune --older-than "${days:-90}" --yes
						;;
					*rename*)
						jid=$(gum input --placeholder "session_id" --prompt "id> ") || continue
						title_new=$(gum input --placeholder "新标题" --prompt "title> ") || continue
						[[ -n "$jid" && -n "$title_new" ]] && hermes_cmd sessions rename "$jid" "$title_new"
						;;
				esac
				break_end
				;;
			*"一键提问"*)
				local q
				q=$(gum input --placeholder "输入问题…" --prompt "> ") || continue
				[[ -n "$q" ]] && hermes_cmd chat -q "$q"
				break_end
				;;
			*"全屏 Hermes"*)
				ui_warn "将进入官方 hermes 全屏界面。"
				hermes_cmd
				break_end
				;;
			*) break ;;
		esac
	done
}

# ── 网关 ─────────────────────────────────────────────────────────────

menu_gateway() {
	while true; do
		clear
		ui_header "消息网关（Telegram / Discord / …）"
		gateway_hint_wsl
		require_hermes || { break_end; break; }
		local c
		c=$(gum choose --height 20 --cursor "❯ " \
			--header $'↑↓ Enter · q 退出\n' \
			"平台 Token / 环境变量（本菜单填写 → config set）" \
			"前台运行：hermes gateway run（WSL/Docker 推荐）" \
			"启动后台服务：hermes gateway start" \
			"停止：hermes gateway stop" \
			"重启：hermes gateway restart" \
			"状态：hermes gateway status" \
			"安装为系统服务：hermes gateway install" \
			"卸载服务：hermes gateway uninstall" \
			"配对管理：hermes pairing …" \
			"返回") || break
		case "$c" in
			*"Token"*)    menu_gateway_env_tokens; break_end ;;
			*"前台运行"*) hermes_cmd gateway run; break_end ;;
			*"start"*)     hermes_cmd gateway start; break_end ;;
			*"stop"*)      hermes_cmd gateway stop; break_end ;;
			*"restart"*)   hermes_cmd gateway restart; break_end ;;
			*"gateway status"*) hermes_cmd gateway status; break_end ;;
			*"install"*)   hermes_cmd gateway install; break_end ;;
			*"卸载服务"*)  hermes_cmd gateway uninstall; break_end ;;
			*"配对"*)      menu_pairing ;;
			*) break ;;
		esac
	done
}

menu_pairing() {
	local c plat code uid
	c=$(gum choose --height 10 --cursor "❯ " \
		"pairing list" \
		"pairing approve <platform> <code>" \
		"pairing revoke <platform> <user_id>" \
		"pairing clear-pending" \
		"返回") || return 0
	case "$c" in
		*"list"*) hermes_cmd pairing list; break_end ;;
		*"approve"*)
			plat=$(gum choose "platform" "telegram" "discord" "slack" "whatsapp" "signal") || return 0
			code=$(gum input --placeholder "配对码" --prompt "code> ") || return 0
			[[ -n "$code" ]] && hermes_cmd pairing approve "$plat" "$code"
			break_end
			;;
		*"revoke"*)
			plat=$(gum choose "platform" "telegram" "discord" "slack" "whatsapp" "signal") || return 0
			uid=$(gum input --placeholder "用户 ID" --prompt "user_id> ") || return 0
			[[ -n "$uid" ]] && hermes_cmd pairing revoke "$plat" "$uid"
			break_end
			;;
		*"clear"*) hermes_cmd pairing clear-pending; break_end ;;
		*) return 0 ;;
	esac
}

# ── 模型 / 认证 / 工具 / setup ─────────────────────────────────────

menu_model_tools() {
	while true; do
		clear
		ui_header "模型、认证与工具（仅传参 / config set）"
		require_hermes || { break_end; break; }
		local c plat names
		c=$(gum choose --height 20 --cursor "❯ " \
			--header $'↑↓ Enter · q 退出\n' \
			"设置默认模型（本菜单 → hermes config set model.*）" \
			"添加凭证：auth add（API Key 或 OAuth 传参）" \
			"auth list / remove / reset（传参）" \
			"tools list（--platform）" \
			"tools enable（平台 + 名称）" \
			"tools disable（平台 + 名称）" \
			"tools --summary" \
			"setup <段> --non-interactive" \
			"返回") || break
		case "$c" in
			*"设置默认模型"*) ctl_apply_model_preset; break_end ;;
			*"添加凭证"*)     ctl_auth_add_parametric; break_end ;;
			*"auth list / remove"*)
				menu_auth_list_remove_reset
				break_end
				;;
			*"tools list"*)
				plat=$(ctl_tools_platform) || continue
				hermes_cmd tools list --platform "$plat"
				break_end
				;;
			*"tools enable"*)
				plat=$(ctl_tools_platform) || continue
				names=$(gum input --placeholder "空格分隔，如 web memory" --prompt "names> ") || continue
				[[ -n "$names" ]] || continue
				read -r -a NA <<< "$names"
				hermes_cmd tools enable "${NA[@]}" --platform "$plat"
				break_end
				;;
			*"tools disable"*)
				plat=$(ctl_tools_platform) || continue
				names=$(gum input --placeholder "空格分隔" --prompt "names> ") || continue
				[[ -n "$names" ]] || continue
				read -r -a NA <<< "$names"
				hermes_cmd tools disable "${NA[@]}" --platform "$plat"
				break_end
				;;
			*"--summary"*)      hermes_cmd tools --summary; break_end ;;
			*"non-interactive"*) ctl_setup_noninteractive; break_end ;;
			*) break ;;
		esac
	done
}

# ── 第三方 API（继承 OpenClaw CTL 的 CLIProxy 管理思路，对接 Hermes 配置）
# 参考: openclawctl · cliproxyapi-installer
# Hermes 环境变量: https://hermes-agent.nousresearch.com/docs/reference/environment-variables

HERMES_ENV_REF="${HERMES_DOCS}reference/environment-variables"

_cliproxy_dir() {
	if is_macos; then
		echo "$(brew --prefix 2>/dev/null || echo /usr/local)/etc"
	else
		echo "${HOME}/cliproxyapi"
	fi
}

_cliproxy_conf() {
	if is_macos; then
		echo "$(_cliproxy_dir)/cliproxyapi.conf"
	else
		echo "$(_cliproxy_dir)/config.yaml"
	fi
}

_cliproxy_bin() {
	if is_macos; then
		command -v cliproxyapi 2>/dev/null || echo "cliproxyapi"
	else
		echo "${HOME}/cliproxyapi/cli-proxy-api"
	fi
}

_cliproxy_running() {
	if is_macos; then
		pgrep -f "cliproxyapi" >/dev/null 2>&1
	else
		pgrep -f "cli-proxy-api" >/dev/null 2>&1
	fi
}

_cliproxy_detect_port() {
	local config_file
	config_file="$(_cliproxy_conf)"
	awk '/^port:/ { gsub(/[^0-9]/, "", $2); if ($2 != "") print $2; exit }' \
		"$config_file" 2>/dev/null || true
}

_cliproxy_start_service() {
	if is_macos; then
		gum spin --spinner pulse --title "正在启动 CLIProxyAPI…" -- \
			bash -c "brew services start cliproxyapi 2>/dev/null; sleep 2"
	else
		systemctl --user enable cliproxyapi.service >/dev/null 2>&1 || true
		gum spin --spinner pulse --title "正在启动 CLIProxyAPI…" -- \
			bash -c "systemctl --user start cliproxyapi.service 2>/dev/null; sleep 3"
		if ! _cliproxy_running; then
			ui_warn "systemd 启动失败，改用后台直接运行…"
			local cliproxy_dir
			cliproxy_dir=$(_cliproxy_dir)
			(cd "$cliproxy_dir" && nohup ./cli-proxy-api >/tmp/cliproxyapi.log 2>&1 &)
			sleep 3
		fi
	fi
	if _cliproxy_running; then
		ui_ok "CLIProxyAPI 已启动"
		return 0
	fi
	ui_err "CLIProxyAPI 启动失败，请检查 $(_cliproxy_conf)"
	return 1
}

_cliproxy_stop_service() {
	if is_macos; then
		gum spin --spinner pulse --title "正在停止 CLIProxyAPI…" -- \
			bash -c "brew services stop cliproxyapi 2>/dev/null; sleep 2"
	else
		if systemctl --user is-active --quiet cliproxyapi.service 2>/dev/null; then
			gum spin --spinner pulse --title "正在停止 CLIProxyAPI…" -- \
				bash -c "systemctl --user stop cliproxyapi.service 2>/dev/null; sleep 2"
		fi
	fi
	local _pat
	_pat=$(is_macos && echo "cliproxyapi" || echo "cli-proxy-api")
	local pids
	pids=$(pgrep -f "$_pat" 2>/dev/null || true)
	if [[ -n "$pids" ]]; then
		echo "$pids" | xargs kill 2>/dev/null || true
		sleep 2
		pids=$(pgrep -f "$_pat" 2>/dev/null || true)
		[[ -n "$pids" ]] && echo "$pids" | xargs kill -9 2>/dev/null || true
	fi
	if ! _cliproxy_running; then
		ui_ok "CLIProxyAPI 已停止"
	else
		ui_err "停止失败，仍有进程残留"
	fi
}

_cliproxy_oauth_login() {
	local cliproxy_bin
	cliproxy_bin=$(_cliproxy_bin)
	if ! command -v "$cliproxy_bin" &>/dev/null && [[ ! -x "$cliproxy_bin" ]]; then
		ui_err "CLIProxyAPI 未安装：$cliproxy_bin"
		return 1
	fi

	local provider_choice
	provider_choice=$(gum choose --cursor "❯ " \
		--header $'  选择要登录的 AI 提供商\n  ↑↓ 移动 · Enter 确认 · q 取消' \
		"Claude (Anthropic)" \
		"Gemini (Google)" \
		"OpenAI / Codex" \
		"Qwen (通义千问)" \
		"iFlow" \
		"取消") || return 0

	local login_cmd="" login_port=""
	case "$provider_choice" in
		"Claude (Anthropic)") login_cmd="--claude-login"; login_port="54545" ;;
		"Gemini (Google)")    login_cmd="--login";        login_port="8085"  ;;
		"OpenAI / Codex")     login_cmd="--codex-login";  login_port="1455"  ;;
		"Qwen (通义千问)")     login_cmd="--qwen-login";   login_port=""      ;;
		"iFlow")              login_cmd="--iflow-login";  login_port="11451" ;;
		*)                    return 0 ;;
	esac

	local cliproxy_dir
	cliproxy_dir=$(_cliproxy_dir)
	local mode_input="" proj_input=""
	if [[ "$login_cmd" == "--login" ]]; then
		local mode_choice
		mode_choice=$(gum choose --cursor "❯ " \
			--header $'  选择 Gemini 登录模式\n' \
			"Google One（个人账号，自动发现项目）" \
			"Code Assist（GCP 项目，手动选择）") || return 0
		[[ "$mode_choice" == "Code Assist"* ]] && mode_input="1" || mode_input="2"
		if [[ "$mode_input" == "1" ]]; then
			local proj_raw
			proj_raw=$(gum input \
				--placeholder "项目编号或直接 Enter 默认(1)" \
				--prompt "  ❯ " --width 60) || return 0
			proj_input="${proj_raw:-1}"
		fi
	fi

	if [[ -n "$login_port" ]]; then
		if is_macos; then
			gum style --border rounded --border-foreground 51 --foreground 51 --bold --padding "0 2" "◈  本地浏览器登录"
			echo
			if [[ -n "$mode_input" ]]; then
				printf "%s\n%s\n" "$mode_input" "$proj_input" | "$cliproxy_bin" "$login_cmd"
			else
				"$cliproxy_bin" "$login_cmd"
			fi
		else
			gum style --border rounded --border-foreground 51 --foreground 51 --bold --padding "0 2" "◈  服务器登录"
			gum style --foreground 240 \
				"  浏览器授权后若跳转 localhost:${login_port} 失败属正常；" \
				"  复制地址栏完整 URL 粘贴到下方。"
			echo
			if [[ -n "$mode_input" ]]; then
				local fifo
				fifo=$(mktemp -u /tmp/cp_login_XXXXXX)
				mkfifo "$fifo"
				(cd "$cliproxy_dir" && "$cliproxy_bin" "$login_cmd" --no-browser < "$fifo") &
				local cli_pid=$!
				exec 9>"$fifo"
				printf "%s\n" "$mode_input" >&9
				sleep 0.3
				[[ -n "$proj_input" ]] && { printf "%s\n" "$proj_input" >&9; sleep 0.3; }
				exec 9>&-
				rm -f "$fifo"
			else
				(cd "$cliproxy_dir" && "$cliproxy_bin" "$login_cmd" --no-browser) &
				local cli_pid=$!
			fi
			sleep 2
			local callback_url
			callback_url=$(gum input \
				--placeholder "http://localhost:${login_port}/oauth2callback?code=..." \
				--prompt "  ❯ " --width 120 --char-limit 2000) || true
			[[ -n "$callback_url" ]] && curl -sf "$callback_url" >/dev/null 2>&1 || true
			sleep 1
			wait "$cli_pid" 2>/dev/null || true
		fi
	else
		ui_info "Qwen 等设备码流程：按终端提示在浏览器完成。"
		if is_macos; then
			"$cliproxy_bin" "$login_cmd"
		else
			(cd "$cliproxy_dir" && "$cliproxy_bin" "$login_cmd" --no-browser)
		fi
	fi
}

cliproxyapi_hermes_menu() {
	local config_file
	config_file=$(_cliproxy_conf)

	while true; do
		clear

		local cp_installed cp_running cp_version cp_port cp_keys
		if is_macos; then
			cp_version=$(brew info cliproxyapi 2>/dev/null | awk 'NR==1{print $4}')
		else
			cp_version=$(cat "$(_cliproxy_dir)/version.txt" 2>/dev/null || echo "")
		fi
		if [[ -n "$cp_version" ]]; then
			cp_installed="\033[38;5;46m◉ 已安装 v${cp_version}\033[0m"
		else
			cp_installed="\033[90m○ 未安装\033[0m"
		fi
		if _cliproxy_running; then
			cp_running="\033[38;5;46m▶ 运行中\033[0m"
		else
			cp_running="\033[90m■ 已停止\033[0m"
		fi
		cp_port=$(_cliproxy_detect_port)
		cp_port="${cp_port:-8317}"
		cp_keys=$(awk '/^api-keys:/{f=1;next} f&&/^[^ \t]/{exit} f&&/"sk-/{n++} END{print n+0}' \
			"$config_file" 2>/dev/null)

		gum style \
			--bold --foreground 51 \
			--border rounded --border-foreground 51 \
			--padding "1 4" --align center \
			"C L I P R O X Y   A P I" \
			"" \
			"[ OAuth 代理 · 与 OpenClaw CTL 同款操作]"
		echo -e "  $cp_installed    $cp_running"
		echo -e "  \033[90m端口 :${cp_port}    API Keys: ${cp_keys}\033[0m"
		echo

		local choice
		choice=$(gum choose --cursor "❯ " \
			--header $'  ─── CLIProxyAPI ───\n  ↑↓ Enter · q 退出' \
			"启动" \
			"停止" \
			"重启" \
			"查看日志" \
			"账号授权登录" \
			"生成并添加 API Key" \
			"查看 API Keys" \
			"编辑配置文件" \
			"更新" \
			"卸载" \
			"返回") || break

		case "$choice" in
			"启动")
				_cliproxy_start_service
				break_end
				;;
			"停止")
				_cliproxy_stop_service
				break_end
				;;
			"重启")
				_cliproxy_stop_service
				sleep 1
				_cliproxy_start_service
				break_end
				;;
			"查看日志")
				echo
				if is_macos; then
					local brew_log
					brew_log="$(brew --prefix 2>/dev/null)/var/log/cliproxyapi.log"
					if [[ -f "$brew_log" ]]; then
						tail -80 "$brew_log"
					elif [[ -f /tmp/cliproxyapi.log ]]; then
						tail -80 /tmp/cliproxyapi.log
					else
						ui_warn "未找到日志"
					fi
				elif systemctl --user is-active --quiet cliproxyapi.service 2>/dev/null; then
					journalctl --user -u cliproxyapi.service --no-pager -n 80
				elif [[ -f /tmp/cliproxyapi.log ]]; then
					tail -80 /tmp/cliproxyapi.log
				else
					ui_warn "未找到日志"
				fi
				break_end
				;;
			"账号授权登录")
				_cliproxy_oauth_login
				break_end
				;;
			"生成并添加 API Key")
				if [[ ! -f "$config_file" ]]; then
					ui_err "未找到配置：$config_file"
					break_end
					continue
				fi
				local new_key
				if command -v python3 &>/dev/null; then
					new_key="sk-$(python3 -c 'import secrets,string; print("".join(secrets.choice(string.ascii_letters+string.digits) for _ in range(48)))')"
				else
					new_key="sk-$(openssl rand -hex 24)"
				fi
				gum style --bold --foreground 46 "  ◉  新 API Key"
				gum style --bold --foreground 51 "     $new_key"
				if gum confirm "  写入 config？"; then
					if command -v python3 &>/dev/null; then
						python3 - "$config_file" "$new_key" <<'PY'
import sys, re
path, key = sys.argv[1], sys.argv[2]
txt = open(path).read()
txt = re.sub(r'(api-keys:\s*\n)', r'\1  - "' + key + '"\n', txt, count=1)
open(path, 'w').write(txt)
print("ok")
PY
						ui_ok "已写入"
					else
						ui_err "需要 python3 才能自动改 yaml，请手动把 Key 写入 api-keys"
					fi
				fi
				break_end
				;;
			"查看 API Keys")
				echo
				if [[ -f "$config_file" ]]; then
					awk '/^api-keys:/{f=1;next} f&&/^[^ \t]/{exit} f&&/"sk-/{print "  " $0}' "$config_file"
				else
					ui_warn "未找到配置"
				fi
				break_end
				;;
			"编辑配置文件")
				if [[ -f "$config_file" ]]; then
					"${EDITOR:-nano}" "$config_file"
				else
					ui_err "未找到配置"
					break_end
				fi
				;;
			"更新")
				if gum confirm "确认更新 CLIProxyAPI？"; then
					if is_macos; then
						gum spin --spinner globe --title "brew upgrade…" -- bash -c 'brew upgrade cliproxyapi'
					else
						curl -fsSL https://raw.githubusercontent.com/brokechubb/cliproxyapi-installer/refs/heads/master/cliproxyapi-installer \
							| bash -s -- upgrade
					fi
					ui_ok "完成"
				fi
				break_end
				;;
			"卸载")
				if gum confirm "确认卸载 CLIProxyAPI？"; then
					_cliproxy_stop_service 2>/dev/null || true
					if is_macos; then
						brew uninstall cliproxyapi 2>/dev/null || true
						rm -rf "${HOME}/.cli-proxy-api"
					else
						systemctl --user disable cliproxyapi.service >/dev/null 2>&1 || true
						rm -f "${HOME}/.config/systemd/user/cliproxyapi.service" 2>/dev/null || true
						rm -rf "$(_cliproxy_dir)"
					fi
					ui_ok "已卸载"
				fi
				break_end
				;;
			"返回"|*) break ;;
		esac
	done
}

hermes_config_set_key() {
	require_hermes || return 1
	local key="$1"
	local val
	val=$(gum input --placeholder "新值（留空取消）" --prompt "${key}> " --width 72) || return 1
	[[ -n "$val" ]] || return 1
	hermes_cmd config set "$key" "$val"
	ui_ok "已写入 $key（同时影响 ~/.hermes/.env 与运行配置，详见文档）"
}

menu_api_keys_llm() {
	require_hermes || return 1
	local k
	k=$(gum choose --height 22 --cursor "❯ " \
		--header $'选择要设置的 LLM / 网关变量\n（写入 hermes config set）\n' \
		"OPENROUTER_API_KEY" \
		"OPENROUTER_BASE_URL" \
		"AI_GATEWAY_API_KEY" \
		"OPENAI_API_KEY" \
		"OPENAI_BASE_URL" \
		"ANTHROPIC_API_KEY" \
		"GLM_API_KEY（z.ai）" \
		"KIMI_API_KEY" \
		"MINIMAX_API_KEY" \
		"DEEPSEEK_API_KEY" \
		"GOOGLE_API_KEY / GEMINI" \
		"HF_TOKEN" \
		"COPILOT_GITHUB_TOKEN / GH_TOKEN" \
		"返回") || return 0
	case "$k" in
		*"返回"*) return 0 ;;
		*"GLM"*)   hermes_config_set_key "GLM_API_KEY" ;;
		*"KIMI"*)  hermes_config_set_key "KIMI_API_KEY" ;;
		*"MINIMAX"*) hermes_config_set_key "MINIMAX_API_KEY" ;;
		*"DEEPSEEK"*) hermes_config_set_key "DEEPSEEK_API_KEY" ;;
		*"GOOGLE"*) hermes_config_set_key "GOOGLE_API_KEY" ;;
		*"COPILOT"*)
			local which
			which=$(gum choose "Copilot / GitHub token" "COPILOT_GITHUB_TOKEN" "GH_TOKEN") || return 0
			hermes_config_set_key "$which"
			;;
		*) hermes_config_set_key "$(echo "$k" | awk '{print $1}')" ;;
	esac
	break_end
}

menu_api_keys_tools() {
	require_hermes || return 1
	local k
	k=$(gum choose --height 18 --cursor "❯ " \
		--header $'工具 / 搜索 / 浏览器 / 生图 等 API\n' \
		"FIRECRAWL_API_KEY" \
		"TAVILY_API_KEY" \
		"PARALLEL_API_KEY" \
		"EXA_API_KEY" \
		"BROWSERBASE_API_KEY" \
		"BROWSERBASE_PROJECT_ID" \
		"FAL_KEY" \
		"HONCHO_API_KEY" \
		"ELEVENLABS_API_KEY" \
		"返回") || return 0
	[[ "$k" == *"返回"* ]] && return 0
	hermes_config_set_key "$(echo "$k" | awk '{print $1}')"
	break_end
}

hermes_link_local_cliproxy() {
	require_hermes || return 1
	local port
	port=$(_cliproxy_detect_port)
	port="${port:-8317}"
	ui_info "将设置 OpenAI 兼容端点: http://127.0.0.1:${port}/v1"
	ui_warn "请确保 CLIProxyAPI 已启动，并已生成 sk- key。"
	local sk
	sk=$(gum input --placeholder "sk-…（来自 CLIProxy 配置）" --prompt "API Key> ") || return 0
	[[ -n "$sk" ]] || return 0
	hermes_cmd config set OPENAI_BASE_URL "http://127.0.0.1:${port}/v1"
	hermes_cmd config set OPENAI_API_KEY "$sk"
	ui_ok "已写入 OPENAI_BASE_URL + OPENAI_API_KEY。请执行 hermes model 选择对应 OpenAI 兼容路由。"
	break_end
}

list_hermes_env_var_names() {
	mkdir -p "${HERMES_HOME}"
	[[ -f "${HERMES_HOME}/.env" ]] || { ui_warn "尚无 ${HERMES_HOME}/.env"; break_end; return; }
	gum style --foreground 240 "  已声明变量名（不含值）："
	grep -E '^[[:upper:]][A-Z0-9_]*=' "${HERMES_HOME}/.env" 2>/dev/null | cut -d= -f1 | sort -u | sed 's/^/  · /'
	break_end
}

menu_third_party_api() {
	while true; do
		clear
		ui_header "第三方 API（密钥 · CLIProxy · 本地兼容端）"
		gum style --foreground 240 \
			"  Hermes 使用 ~/.hermes/.env 与 hermes config set；" \
			"  完整变量表见官方文档。"
		echo

		local c
		c=$(gum choose --height 20 --cursor "❯ " \
			--header $'↑↓ Enter · q 退出\n' \
			"LLM / 聚合商 / 网关密钥（分类列表）" \
			"工具类密钥（Firecrawl / Tavily / FAL …）" \
			"一键：Hermes 对接本地 CLIProxy（OpenAI 兼容 URL）" \
			"默认模型（config set，同主菜单）" \
			"凭证 auth add / list（传参）" \
			"CLIProxyAPI 管理（启动 / OAuth / Key / 日志）" \
			"列出 .env 中已声明的变量名" \
			"打开环境变量官方文档" \
			"返回主菜单") || break

		case "$c" in
			*"LLM"*)            menu_api_keys_llm ;;
			*"工具类"*)         menu_api_keys_tools ;;
			*"对接本地 CLIProxy"*) hermes_link_local_cliproxy ;;
			*"默认模型"*)       require_hermes && { ctl_apply_model_preset; break_end; } ;;
			*"凭证 auth"*)
				require_hermes || continue
				local ac
				ac=$(gum choose "auth" "添加（API Key / OAuth）" "list / remove / reset") || continue
				case "$ac" in
					*添加*) ctl_auth_add_parametric ;;
					*)      menu_auth_list_remove_reset ;;
				esac
				break_end
				;;
			*"CLIProxyAPI 管理"*) cliproxyapi_hermes_menu ;;
			*"列出 .env"*)        list_hermes_env_var_names ;;
			*"环境变量官方"*)     open_url "$HERMES_ENV_REF"; break_end ;;
			*"返回"*)             break ;;
			*)                    break ;;
		esac
	done
}

# ── 技能 / 插件 ─────────────────────────────────────────────────────

menu_skills_plugins() {
	while true; do
		clear
		ui_header "技能（Skills）与插件（Plugins）— 仅传参"
		require_hermes || { break_end; break; }
		local c spec kw src pid
		c=$(gum choose --height 24 --cursor "❯ " \
			--header $'↑↓ Enter · q 退出\n' \
			"skills search <query>（--source）" \
			"skills install <id>（--yes 跳过确认）" \
			"skills inspect <id>" \
			"skills list（--source）" \
			"skills check / update" \
			"skills uninstall <name>" \
			"plugins list" \
			"plugins install <git 或 owner/repo>" \
			"plugins update / remove / enable / disable <name>" \
			"返回") || break
		case "$c" in
			*"skills search"*)
				kw=$(gum input --placeholder "关键词" --prompt "query> ") || continue
				src=$(gum choose "--source" "all" "official" "skills-sh" "well-known" "github") || continue
				hermes_cmd skills search "$kw" --source "$src"
				break_end
				;;
			*"skills install"*)
				spec=$(gum input --placeholder "如 official/foo/bar" --prompt "id> ") || continue
				hermes_cmd skills install "$spec" --yes
				break_end
				;;
			*"inspect"*)
				spec=$(gum input --placeholder "skill id" --prompt "id> ") || continue
				hermes_cmd skills inspect "$spec"
				break_end
				;;
			*"skills list"*)
				src=$(gum choose "--source" "all" "hub" "builtin" "local") || continue
				hermes_cmd skills list --source "$src"
				break_end
				;;
			*"check"*)
				hermes_cmd skills check
				gum confirm "执行 skills update（全部可更新项）？" && hermes_cmd skills update
				break_end
				;;
			*"uninstall"*)
				spec=$(gum input --placeholder "skill name" --prompt "name> ") || continue
				hermes_cmd skills uninstall "$spec"
				break_end
				;;
			*"plugins list"*)  hermes_cmd plugins list; break_end ;;
			*"plugins install"*)
				pid=$(gum input --placeholder "URL 或 owner/repo" --prompt "id> ") || continue
				if gum confirm "加 --force（忽略非危险扫描警告）？"; then
					hermes_cmd plugins install "$pid" --force
				else
					hermes_cmd plugins install "$pid"
				fi
				break_end
				;;
			*"plugins update"*)
				local sub n
				sub=$(gum choose "操作" "update" "remove" "enable" "disable") || continue
				n=$(gum input --placeholder "插件目录名 name" --prompt "name> ") || continue
				case "$sub" in
					update)  hermes_cmd plugins update "$n" ;;
					remove)    hermes_cmd plugins remove "$n" ;;
					enable)    hermes_cmd plugins enable "$n" ;;
					disable)   hermes_cmd plugins disable "$n" ;;
				esac
				break_end
				;;
			*) break ;;
		esac
	done
}

# ── 记忆 / Honcho ───────────────────────────────────────────────────

menu_memory() {
	while true; do
		clear
		ui_header "记忆（Memory / Honcho）— 仅非交互子命令"
		require_hermes || { break_end; break; }
		local c hsub
		c=$(gum choose --height 14 --cursor "❯ " \
			"memory status" \
			"memory off（仅内置记忆）" \
			"honcho status / peers / sync（传参子命令）" \
			"打开文档：外部记忆 setup 说明" \
			"返回") || break
		case "$c" in
			*"memory status"*) hermes_cmd memory status; break_end ;;
			*"memory off"*)    hermes_cmd memory off; break_end ;;
			*"honcho"*)
				hsub=$(gum choose "honcho" "status" "status --all" "peers" "sync") || continue
				case "$hsub" in
					*"--all"*) hermes_cmd honcho status --all ;;
					*peers*)   hermes_cmd honcho peers ;;
					*sync*)   hermes_cmd honcho sync ;;
					*)        hermes_cmd honcho status ;;
				esac
				break_end
				;;
			*"打开文档"*) open_url "${HERMES_DOCS}user-guide/features/memory"; break_end ;;
			*) break ;;
		esac
	done
}

# ── MCP ─────────────────────────────────────────────────────────────

menu_mcp() {
	while true; do
		clear
		ui_header "MCP（传参添加；连接后官方仍可能问 y/n）"
		require_hermes || { break_end; break; }
		local c n u cmd rest authm aargs
		c=$(gum choose --height 14 --cursor "❯ " \
			"mcp list" \
			"mcp add --url（HTTP/SSE）" \
			"mcp add --command（stdio）" \
			"mcp remove <name>" \
			"mcp test <name>" \
			"mcp serve（前台）" \
			"返回") || break
		case "$c" in
			*"list"*) hermes_cmd mcp list; break_end ;;
			*"--url"*)
				n=$(gum input --placeholder "配置中的短名" --prompt "name> ") || continue
				u=$(gum input --placeholder "https://…" --prompt "url> ") || continue
				authm=$(gum choose "--auth" "省略" "oauth" "header") || continue
				aargs=()
				[[ "$authm" != "省略" ]] && aargs+=(--auth "$authm")
				ui_warn "若出现连接/工具确认提问，请在本终端作答。"
				hermes_cmd mcp add "$n" --url "$u" "${aargs[@]}"
				break_end
				;;
			*"--command"*)
				n=$(gum input --placeholder "短名" --prompt "name> ") || continue
				cmd=$(gum input --placeholder "如 npx" --prompt "command> ") || continue
				rest=$(gum input --placeholder "参数，空格分隔" --prompt "args> ") || continue
				read -r -a RA <<< "$rest"
				hermes_cmd mcp add "$n" --command "$cmd" --args "${RA[@]}"
				break_end
				;;
			*"remove"*)
				n=$(gum input --placeholder "服务器名" --prompt "name> ") || continue
				hermes_cmd mcp remove "$n"
				break_end
				;;
			*"test"*)
				n=$(gum input --placeholder "服务器名" --prompt "name> ") || continue
				hermes_cmd mcp test "$n"
				break_end
				;;
			*"serve"*)
				ui_warn "前台阻塞；Ctrl+C 结束。"
				hermes_cmd mcp serve
				break_end
				;;
			*) break ;;
		esac
	done
}

# ── Cron / Webhook ──────────────────────────────────────────────────

menu_cron_webhook() {
	while true; do
		clear
		ui_header "定时任务（Cron）与 Webhook（传参）"
		require_hermes || { break_end; break; }
		local c cc jid sched pr nm dv wn wargs ev n wa ea
		c=$(gum choose --height 18 --cursor "❯ " \
			"cron list / status / tick" \
			"cron create <schedule> [prompt]（+可选 flag）" \
			"cron edit / pause / resume / remove / run（带 job id）" \
			"webhook list" \
			"webhook subscribe <name>（填参数）" \
			"webhook test" \
			"返回") || break
		case "$c" in
			"cron list"*)
				cc=$(gum choose "cron" "list" "status" "tick") || continue
				if [[ "$cc" == list ]] && gum confirm "list 包含已暂停（--all）？"; then
					hermes_cmd cron list --all
				else
					hermes_cmd cron "$cc"
				fi
				break_end
				;;
			*"cron create"*)
				sched=$(gum input --placeholder "如 0 9 * * * 或 30m" --prompt "schedule> ") || continue
				pr=$(gum input --placeholder "任务说明（可空）" --prompt "prompt> ") || true
				nm=$(gum input --placeholder "--name 可空" --prompt "name> ") || true
				dv=$(gum input --placeholder "--deliver 可空" --prompt "deliver> ") || true
				wargs=(cron create "$sched")
				[[ -n "$pr" ]] && wargs+=("$pr")
				[[ -n "$nm" ]] && wargs+=(--name "$nm")
				[[ -n "$dv" ]] && wargs+=(--deliver "$dv")
				hermes_cmd "${wargs[@]}"
				break_end
				;;
			*"cron edit"*)
				cc=$(gum choose "操作" "edit" "pause" "resume" "remove" "run") || continue
				jid=$(gum input --placeholder "job id" --prompt "id> ") || continue
				if [[ "$cc" == edit ]]; then
					pr=$(gum input --placeholder "--prompt 新内容可空" --prompt "prompt> ") || true
					sched=$(gum input --placeholder "--schedule 可空" --prompt "schedule> ") || true
					ea=("$jid")
					[[ -n "$sched" ]] && ea+=(--schedule "$sched")
					[[ -n "$pr" ]] && ea+=(--prompt "$pr")
					hermes_cmd cron edit "${ea[@]}"
				else
					hermes_cmd cron "$cc" "$jid"
				fi
				break_end
				;;
			*"webhook list"*) hermes_cmd webhook list; break_end ;;
			*"webhook subscribe"*)
				wn=$(gum input --placeholder "路由名 name" --prompt "name> ") || continue
				pr=$(gum input --placeholder "--prompt 可空" --prompt "prompt> ") || true
				dv=$(gum input --placeholder "--deliver 默认 log" --prompt "deliver> ") || true
				ev=$(gum input --placeholder "--events 可空" --prompt "events> ") || true
				wa=(webhook subscribe "$wn")
				[[ -n "$pr" ]] && wa+=(--prompt "$pr")
				[[ -n "$dv" ]] && wa+=(--deliver "$dv")
				[[ -n "$ev" ]] && wa+=(--events "$ev")
				hermes_cmd "${wa[@]}"
				break_end
				;;
			*"webhook test"*)
				n=$(gum input --placeholder "订阅名" --prompt "name> ") || continue
				hermes_cmd webhook test "$n"
				break_end
				;;
			*) break ;;
		esac
	done
}

# ── 日志与诊断 ───────────────────────────────────────────────────────

menu_logs_diag() {
	while true; do
		clear
		ui_header "日志与诊断"
		require_hermes || { break_end; break; }
		local c
		c=$(gum choose --height 18 --cursor "❯ " \
			--header $'↑↓ Enter · q 退出\n' \
			"logs list（日志文件列表）" \
			"logs agent（默认最近 80 行）" \
			"logs gateway" \
			"logs errors" \
			"logs 跟随 tail -f（选日志类型）" \
			"doctor" \
			"doctor --fix" \
			"dump（脱敏环境摘要）" \
			"status" \
			"status --deep" \
			"insights（用量分析）" \
			"返回") || break
		case "$c" in
			*"logs list"*)    hermes_cmd logs list; break_end ;;
			*"logs agent"*)   hermes_cmd logs agent -n 80; break_end ;;
			*"logs gateway"*) hermes_cmd logs gateway -n 80; break_end ;;
			*"logs errors"*)  hermes_cmd logs errors -n 80; break_end ;;
			*"跟随"*)
				local logn
				logn=$(gum choose "跟随" "agent" "gateway" "errors") || continue
				ui_warn "Ctrl+C 停止跟随"
				hermes_cmd logs "$logn" -f
				break_end
				;;
			*"doctor --fix"*) gum spin --spinner meter --title "doctor --fix…" -- bash -c 'hermes doctor --fix'; break_end ;;
			*"doctor"*)       hermes_cmd doctor; break_end ;;
			*"dump"*)
				gum confirm "是否在 dump 中显示 key 首尾片段？（--show-keys）" \
					&& hermes_cmd dump --show-keys || hermes_cmd dump
				break_end
				;;
			*"status --deep"*) hermes_cmd status --deep; break_end ;;
			*"status"*)        hermes_cmd status; break_end ;;
			*"insights"*)
				local days
				days=$(gum input --placeholder "天数，默认 30" --prompt "days> ") || continue
				[[ -z "$days" ]] && days=30
				hermes_cmd insights --days "$days"
				break_end
				;;
			*) break ;;
		esac
	done
}

# ── 配置 ───────────────────────────────────────────────────────────

menu_config() {
	while true; do
		clear
		ui_header "配置文件"
		require_hermes || { break_end; break; }
		local c
		c=$(gum choose --height 14 --cursor "❯ " \
			"config show" \
			"config edit（编辑器）" \
			"config set（键值）" \
			"config path / env-path" \
			"config check + migrate" \
			"用 nano 打开 ~/.hermes/.env" \
			"返回") || break
		case "$c" in
			*"show"*)  hermes_cmd config show; break_end ;;
			*"edit"*)  hermes_cmd config edit; break_end ;;
			*"set"*)
				local k v
				k=$(gum input --placeholder "键，如 OPENROUTER_API_KEY" --prompt "key> ") || continue
				v=$(gum input --placeholder "值" --prompt "val> ") || continue
				[[ -n "$k" ]] && hermes_cmd config set "$k" "$v"
				break_end
				;;
			*"path"*)
				ui_info "config: $(hermes_cmd config path 2>/dev/null | tail -1)"
				ui_info "env:   $(hermes_cmd config env-path 2>/dev/null | tail -1)"
				break_end
				;;
			*"check"*)
				hermes_cmd config check 2>/dev/null || true
				hermes_cmd config migrate 2>/dev/null || true
				break_end
				;;
			*".env"*)
				mkdir -p "$HERMES_HOME"
				[[ -f "${HERMES_HOME}/.env" ]] || touch "${HERMES_HOME}/.env"
				command -v nano &>/dev/null && nano "${HERMES_HOME}/.env" || "${EDITOR:-vi}" "${HERMES_HOME}/.env"
				break_end
				;;
			*) break ;;
		esac
	done
}

# ── OpenClaw 迁移 ───────────────────────────────────────────────────

menu_claw_migrate() {
	clear
	ui_header "从 OpenClaw 迁移（hermes claw migrate）"
	require_hermes || { break_end; return; }
	ui_info "详见: ${HERMES_DOCS}guides/migrate-from-openclaw"
	local c
	c=$(gum choose --height 10 --cursor "❯ " \
		"dry-run（预览）" \
		"preset full（含密钥，默认）" \
		"preset user-data（不含 API key）" \
		"自定义 source 路径" \
		"返回") || return 0
	case "$c" in
		*"dry-run"*) hermes_cmd claw migrate --dry-run; break_end ;;
		*"full"*)    hermes_cmd claw migrate --preset full; break_end ;;
		*"user-data"*) hermes_cmd claw migrate --preset user-data; break_end ;;
		*"自定义"*)
			local p
			p=$(gum input --placeholder "~/.openclaw" --prompt "source> ") || return 0
			hermes_cmd claw migrate --source "${p:-$HOME/.openclaw}"
			break_end
			;;
		*) return 0 ;;
	esac
}

# ── Profile ─────────────────────────────────────────────────────────

menu_profile() {
	while true; do
		clear
		ui_header "多配置 Profile"
		require_hermes || { break_end; break; }
		local c
		c=$(gum choose --height 14 --cursor "❯ " \
			"profile list" \
			"profile use（切换默认）" \
			"profile create（可 --clone）" \
			"profile export（备份为 tar.gz）" \
			"profile import" \
			"profile show / delete（慎用）" \
			"返回") || break
		case "$c" in
			*"list"*) hermes_cmd profile list; break_end ;;
			*"use"*)
				local n
				n=$(gum input --placeholder "profile 名" --prompt "> ") || continue
				hermes_cmd profile use "$n"
				break_end
				;;
			*"create"*)
				local n cl
				n=$(gum input --placeholder "新 profile 名" --prompt "> ") || continue
				cl=""
				gum confirm "从当前配置克隆（--clone）？" && cl="--clone"
				hermes_cmd profile create "$n" $cl
				break_end
				;;
			*"export"*)
				local n f
				n=$(gum input --placeholder "profile 名" --prompt "> ") || continue
				f=$(gum input --placeholder "输出路径，如 ~/hermes-profile.tgz" --prompt "> ") || continue
				hermes_cmd profile export "$n" -o "${f:-$HOME/hermes-profile.tgz}"
				break_end
				;;
			*"import"*)
				local f name
				f=$(gum input --placeholder "tar.gz 路径" --prompt "> ") || continue
				name=$(gum input --placeholder "导入为 profile 名（可选）" --prompt "> ") || continue
				[[ -n "$name" ]] && hermes_cmd profile import "$f" --name "$name" || hermes_cmd profile import "$f"
				break_end
				;;
			*"show"*)
				local cc
				cc=$(gum choose "谨慎操作" "profile show（输入名）" "profile delete -y") || continue
				if [[ "$cc" == *show* ]]; then
					n=$(gum input --placeholder "profile 名" --prompt "> ") || continue
					hermes_cmd profile show "$n"
				else
					gum confirm "确认删除 profile？不可逆" || continue
					n=$(gum input --placeholder "要删除的 profile 名" --prompt "> ") || continue
					hermes_cmd profile delete -y "$n"
				fi
				break_end
				;;
			*) break ;;
		esac
	done
}

# ── 备份 ~/.hermes ──────────────────────────────────────────────────

menu_backup_home() {
	clear
	ui_header "备份与还原 ~/.hermes"
	mkdir -p "$BACKUP_ROOT"
	local c
	c=$(gum choose --height 8 --cursor "❯ " \
		"备份 tar.gz 到 ${BACKUP_ROOT}" \
		"列出已有备份" \
		"还原（覆盖当前 ~/.hermes）" \
		"返回") || return 0
	case "$c" in
		*"备份 tar"*)
			[[ -d "$HERMES_HOME" ]] || { ui_err "目录不存在: $HERMES_HOME"; break_end; return; }
			local ts out
			ts=$(date +%Y%m%d-%H%M%S)
			out="${BACKUP_ROOT}/hermes-home-${ts}.tar.gz"
			tar -czf "$out" -C "$HOME" .hermes
			ui_ok "已写入: $out"
			break_end
			;;
		*"列出"*)
			ls -la "$BACKUP_ROOT" 2>/dev/null || ui_warn "暂无备份"
			break_end
			;;
		*"还原"*)
			local pick
			local -a files=()
			while IFS= read -r pick; do [[ -n "$pick" ]] && files+=("$pick"); done < <(ls -1t "$BACKUP_ROOT"/*.tar.gz 2>/dev/null || true)
			[[ ${#files[@]} -gt 0 ]] || { ui_err "没有可用 .tar.gz"; break_end; return; }
			pick=$(gum choose "${files[@]}") || return 0
			gum confirm "将解压覆盖 ${HERMES_HOME}，确认？" || return 0
			mkdir -p "$HOME"
			tar -xzf "$pick" -C "$HOME"
			ui_ok "还原完成"
			break_end
			;;
		*) return 0 ;;
	esac
}

# ── 补全 / 杂项 ─────────────────────────────────────────────────────

menu_completion_acp() {
	local c
	c=$(gum choose --height 8 --cursor "❯ " \
		"completion bash（追加说明）" \
		"completion zsh" \
		"acp server：hermes acp（前台）" \
		"返回") || return 0
	case "$c" in
		*"bash"*)
			ui_info "执行: hermes completion bash >> ~/.bashrc"
			hermes_cmd completion bash | head -5
			ui_warn "请手动将完整输出追加到 shell 配置。"
			break_end
			;;
		*"zsh"*)
			ui_info "执行: hermes completion zsh >> ~/.zshrc"
			hermes_cmd completion zsh | head -5
			ui_warn "请手动将完整输出追加到 shell 配置。"
			break_end
			;;
		*"acp"*)
			require_hermes || return 0
			ui_warn "前台运行 ACP；Ctrl+C 结束。"
			hermes_cmd acp
			break_end
			;;
		*) return 0 ;;
	esac
}

# ── 主菜单 ──────────────────────────────────────────────────────────

hermes_main_menu() {
	while true; do
		clear
		gum style \
			--bold --foreground 220 \
			--border rounded --border-foreground 220 \
			--padding "1 6" --align center \
			"H E R M E S   C T L" \
			"" \
			"Nous Research · Hermes Agent"
		echo
		gum style --foreground 240 "  $(hermes_line)    ~/.hermes    输入 hc 可快速启动（安装后）"
		is_wsl && gum style --foreground 208 "  WSL：网关请优先用 gateway run + tmux"
		echo

		local choice
		choice=$(gum choose --height 30 --cursor "❯ " \
			--header $'  ─── CONTROL CENTER ───\n  ↑↓ 移动 · Enter 确认 · / 搜索 · q 退出' \
			"安装与升级（一键安装 / update / 卸载）" \
			"对话与会话（TUI / sessions / chat）" \
			"消息网关（gateway / WhatsApp / 配对）" \
			"模型与认证（model / auth / tools / setup）" \
			"第三方 API（密钥 · CLIProxy · 本地 OpenAI 兼容端）" \
			"技能与插件（skills / plugins）" \
			"记忆与 Honcho（memory / honcho）" \
			"MCP（add / list / serve）" \
			"Cron 与 Webhook" \
			"日志与诊断（logs / doctor / dump / status）" \
			"配置文件（config / .env）" \
			"从 OpenClaw 迁移（claw migrate）" \
			"多配置 Profile" \
			"备份与还原 ~/.hermes" \
			"Shell 补全与 ACP" \
			"在浏览器打开官方文档" \
			"打开 GitHub 仓库" \
			"退出") || break

		case "$choice" in
			*"安装与升级"*)     menu_install_update ;;
			*"对话与会话"*)     menu_chat_sessions ;;
			*"消息网关"*)       menu_gateway ;;
			*"模型与认证"*)     menu_model_tools ;;
			*"第三方 API"*)     menu_third_party_api ;;
			*"技能与插件"*)     menu_skills_plugins ;;
			*"记忆与 Honcho"*)  menu_memory ;;
			*"MCP"*)            menu_mcp ;;
			*"Cron"*)           menu_cron_webhook ;;
			*"日志与诊断"*)     menu_logs_diag ;;
			*"配置文件"*)       menu_config ;;
			*"OpenClaw"*)       menu_claw_migrate ;;
			*"Profile"*)        menu_profile ;;
			*"备份与还原"*)     menu_backup_home ;;
			*"补全与 ACP"*)     if require_hermes; then menu_completion_acp; fi ;;
			*"官方文档"*)       open_url "$HERMES_DOCS"; break_end ;;
			*"GitHub"*)         open_url "$HERMES_REPO"; break_end ;;
			*"退出"*)           gum style --foreground 46 "  再见。"; exit 0 ;;
		esac
	done
}

bootstrap() {
	if unsupported_windows_native; then
		echo "Hermes 不支持原生 Windows，请在 WSL2 中运行本脚本。"
		echo "文档: ${HERMES_DOCS}getting-started/installation"
		exit 1
	fi
	is_macos && _ensure_brew || true
	_install_hc_shortcut
	install_base_deps || { echo "基础依赖安装失败"; exit 1; }
	install_gum || { echo "gum 安装失败"; exit 1; }
	install_fzf || true
}

# ── 入口 ────────────────────────────────────────────────────────────

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
	cat <<EOF
用法: $0

  深度适配 Hermes Agent 的交互控制面板（依赖 gum）。
  文档: $HERMES_DOCS

首次运行会尝试安装: gum、fzf（可选）、python3（便于改 CLIProxy yaml）、并写入 ~/.local/bin/hc

「第三方 API」菜单继承 OpenClaw CTL 的 CLIProxyAPI 操作，并通过 hermes config set 对接 Hermes。
EOF
	exit 0
fi

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
	bootstrap
	clear
	hermes_main_menu
fi
