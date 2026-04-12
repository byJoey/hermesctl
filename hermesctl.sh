#!/usr/bin/env bash
#
# Hermes CTL — 深度适配 Nous Hermes Agent（交互式控制面板）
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
		ui_header "对话与会话"
		require_hermes || { break_end; break; }
		local c
		c=$(gum choose --height 14 --cursor "❯ " \
			--header $'↑↓ Enter · q 退出\n' \
			"启动 TUI：hermes" \
			"会话浏览 / 续聊：hermes sessions browse" \
			"会话列表：hermes sessions list" \
			"会话统计：hermes sessions stats" \
			"一键提问：hermes chat -q …" \
			"返回") || break
		case "$c" in
			*"启动 TUI"*)     hermes_cmd; break_end ;;
			*"browse"*)       hermes_cmd sessions browse; break_end ;;
			*"list"*)         hermes_cmd sessions list; break_end ;;
			*"stats"*)        hermes_cmd sessions stats; break_end ;;
			*"一键提问"*)
				local q
				q=$(gum input --placeholder "输入问题…" --prompt "> ") || continue
				[[ -n "$q" ]] && hermes_cmd chat -q "$q"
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
		c=$(gum choose --height 18 --cursor "❯ " \
			--header $'↑↓ Enter · q 退出\n' \
			"交互配置：hermes gateway setup" \
			"前台运行：hermes gateway run（WSL/Docker 推荐）" \
			"启动后台服务：hermes gateway start" \
			"停止：hermes gateway stop" \
			"重启：hermes gateway restart" \
			"状态：hermes gateway status" \
			"安装为系统服务：hermes gateway install" \
			"卸载服务：hermes gateway uninstall" \
			"WhatsApp：hermes whatsapp" \
			"配对管理：hermes pairing …" \
			"返回") || break
		case "$c" in
			*"setup"*)    hermes_cmd gateway setup; break_end ;;
			*"前台运行"*) hermes_cmd gateway run; break_end ;;
			*"start"*)     hermes_cmd gateway start; break_end ;;
			*"stop"*)      hermes_cmd gateway stop; break_end ;;
			*"restart"*)   hermes_cmd gateway restart; break_end ;;
			*"gateway status"*) hermes_cmd gateway status; break_end ;;
			*"install"*)   hermes_cmd gateway install; break_end ;;
			*"卸载服务"*)  hermes_cmd gateway uninstall; break_end ;;
			*"WhatsApp"*)  hermes_cmd whatsapp; break_end ;;
			*"配对"*)      menu_pairing ;;
			*) break ;;
		esac
	done
}

menu_pairing() {
	local c
	c=$(gum choose --height 10 --cursor "❯ " \
		"pairing list" \
		"pairing approve（输入代码）" \
		"pairing revoke" \
		"pairing clear-pending" \
		"返回") || return 0
	case "$c" in
		*"list"*) hermes_cmd pairing list; break_end ;;
		*"approve"*)
			local code
			code=$(gum input --placeholder "配对码" --prompt "> ") || return 0
			[[ -n "$code" ]] && hermes_cmd pairing approve "$code"
			break_end
			;;
		*"revoke"*)
			local id
			id=$(gum input --placeholder "用户 ID" --prompt "> ") || return 0
			[[ -n "$id" ]] && hermes_cmd pairing revoke "$id"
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
		ui_header "模型、认证与工具"
		require_hermes || { break_end; break; }
		local c
		c=$(gum choose --height 16 --cursor "❯ " \
			--header $'↑↓ Enter · q 退出\n' \
			"hermes model（选择模型与提供商）" \
			"hermes auth（凭证向导）" \
			"hermes auth list" \
			"hermes tools（交互配置工具集）" \
			"hermes tools --summary" \
			"setup 向导（全流程）" \
			"setup 仅 model / terminal / gateway / tools / agent" \
			"返回") || break
		case "$c" in
			*"hermes model"*)   hermes_cmd model; break_end ;;
			*"auth（凭证"*)     hermes_cmd auth; break_end ;;
			*"auth list"*)      hermes_cmd auth list; break_end ;;
			*"tools（交互"*)    hermes_cmd tools; break_end ;;
			*"--summary"*)      hermes_cmd tools --summary; break_end ;;
			*"全流程"*)         hermes_cmd setup; break_end ;;
			*"setup 仅"*)
				local s
				s=$(gum choose "选择 setup 段落" "model" "terminal" "gateway" "tools" "agent") || continue
				hermes_cmd setup "$s"
				break_end
				;;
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
			"hermes model" \
			"hermes auth / auth list" \
			"CLIProxyAPI 管理（启动 / OAuth / Key / 日志）" \
			"列出 .env 中已声明的变量名" \
			"打开环境变量官方文档" \
			"返回主菜单") || break

		case "$c" in
			*"LLM"*)            menu_api_keys_llm ;;
			*"工具类"*)         menu_api_keys_tools ;;
			*"对接本地 CLIProxy"*) hermes_link_local_cliproxy ;;
			*"hermes model"*)   require_hermes && { hermes_cmd model; break_end; } ;;
			*"hermes auth"*)
				require_hermes || continue
				local ac
				ac=$(gum choose "auth" "交互向导 hermes auth" "hermes auth list") || continue
				case "$ac" in
					*"list"*) hermes_cmd auth list ;;
					*)        hermes_cmd auth ;;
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
		ui_header "技能（Skills）与插件（Plugins）"
		require_hermes || { break_end; break; }
		local c
		c=$(gum choose --height 20 --cursor "❯ " \
			--header $'↑↓ Enter · q 退出\n' \
			"skills browse" \
			"skills search（需输入关键词）" \
			"skills install（需输入坐标）" \
			"skills list" \
			"skills config" \
			"skills check / update" \
			"plugins（交互总控）" \
			"plugins list" \
			"返回") || break
		case "$c" in
			*"browse"*)   hermes_cmd skills browse; break_end ;;
			*"search"*)
				local kw
				kw=$(gum input --placeholder "关键词" --prompt "> ") || continue
				hermes_cmd skills search "$kw"
				break_end
				;;
			*"install"*)
				local spec
				spec=$(gum input --placeholder "如 official/foo/bar" --prompt "> ") || continue
				hermes_cmd skills install "$spec"
				break_end
				;;
			*"skills list"*) hermes_cmd skills list; break_end ;;
			*"skills config"*) hermes_cmd skills config; break_end ;;
			*"check"*)
				hermes_cmd skills check
				gum confirm "是否执行 skills update？" && hermes_cmd skills update
				break_end
				;;
			*"plugins（交互"*) hermes_cmd plugins; break_end ;;
			*"plugins list"*)  hermes_cmd plugins list; break_end ;;
			*) break ;;
		esac
	done
}

# ── 记忆 / Honcho ───────────────────────────────────────────────────

menu_memory() {
	while true; do
		clear
		ui_header "记忆（Memory / Honcho）"
		require_hermes || { break_end; break; }
		local c
		c=$(gum choose --height 12 --cursor "❯ " \
			"memory setup" \
			"memory status" \
			"memory off（仅内置记忆）" \
			"honcho（子命令需已启用 Honcho 提供商）" \
			"返回") || break
		case "$c" in
			*"memory setup"*)  hermes_cmd memory setup; break_end ;;
			*"memory status"*) hermes_cmd memory status; break_end ;;
			*"memory off"*)    hermes_cmd memory off; break_end ;;
			*"honcho"*)
				ui_info "将启动 honcho 交互；若命令不存在请先在 config 中启用 honcho 提供商。"
				hermes_cmd honcho
				break_end
				;;
			*) break ;;
		esac
	done
}

# ── MCP ─────────────────────────────────────────────────────────────

menu_mcp() {
	while true; do
		clear
		ui_header "MCP"
		require_hermes || { break_end; break; }
		local c
		c=$(gum choose --height 12 --cursor "❯ " \
			"mcp list" \
			"mcp add（按 CLI 提示）" \
			"mcp test（服务器名）" \
			"mcp configure" \
			"mcp serve（作为 MCP Server 运行）" \
			"返回") || break
		case "$c" in
			*"list"*) hermes_cmd mcp list; break_end ;;
			*"add"*)  hermes_cmd mcp add; break_end ;;
			*"test"*)
				local n
				n=$(gum input --placeholder "MCP 服务器名" --prompt "> ") || continue
				hermes_cmd mcp test "$n"
				break_end
				;;
			*"configure"*) hermes_cmd mcp configure; break_end ;;
			*"serve"*)
				ui_warn "前台阻塞运行；Ctrl+C 结束。"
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
		ui_header "定时任务（Cron）与 Webhook"
		require_hermes || { break_end; break; }
		local c
		c=$(gum choose --height 18 --cursor "❯ " \
			"cron list / status / tick" \
			"cron create（按 CLI 向导）" \
			"cron edit / pause / resume / remove" \
			"webhook list" \
			"webhook subscribe" \
			"webhook test" \
			"返回") || break
		case "$c" in
			"cron list"*)
				local cc
				cc=$(gum choose "cron" "list" "status" "tick") || continue
				hermes_cmd cron "$cc"
				break_end
				;;
			*"create"*) hermes_cmd cron create; break_end ;;
			*"edit"*)
				local cc
				cc=$(gum choose "操作" "edit" "pause" "resume" "remove" "run") || continue
				hermes_cmd cron "$cc"
				break_end
				;;
			*"webhook list"*) hermes_cmd webhook list; break_end ;;
			*"webhook subscribe"*)
				hermes_cmd webhook subscribe
				break_end
				;;
			*"webhook test"*)
				local n
				n=$(gum input --placeholder "订阅名" --prompt "> ") || continue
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
