#!/usr/bin/env bash
# One-shot bootstrap. No make required (Ubuntu minimal ships without it).
#   bash setup.sh                 # everything (or: ./setup.sh)
#   bash setup.sh tools           # one phase, e.g. only install dev tools
#   bash setup.sh base chsh inject  # ...or combine phases
# Phases: base chsh tools link inject easyeffects zram sshd submodules claude
set -euo pipefail

DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
have() { command -v "$1" >/dev/null 2>&1; }
is_steamos() { [[ -r /etc/os-release ]] && grep -qi 'steamos' /etc/os-release; }

OS="$(uname -s)"

# 1. zsh + tmux + base deps (must come before everything else).
#    On SteamOS, /usr is wiped on every OS update -> re-run `./setup.sh base` after each update.
ensure_base() {
  case "$OS" in
    Darwin)
      have brew || { echo "❌ Homebrew not found: https://brew.sh"; exit 1; }
      have zsh  || brew install zsh
      have tmux || brew install tmux
      ;;
    Linux)
      if is_steamos; then
        steamos_base
      else
        deb_base
      fi
      ;;
    *) echo "❌ Unsupported OS: $OS"; exit 1 ;;
  esac
}

deb_base() {
  if ! have zsh || ! have curl || ! have make || ! have git || ! have tmux; then
    sudo apt-get update
    have zsh  || sudo apt-get install -y zsh
    have curl || sudo apt-get install -y curl ca-certificates
    have make || sudo apt-get install -y make
    have git  || sudo apt-get install -y git
    have tmux || sudo apt-get install -y tmux
  fi
}

steamos_base() {
  local need=()
  have zsh  || need+=(zsh)
  have tmux || need+=(tmux)
  have git  || need+=(git)
  have make || need+=(make)
  have curl || need+=(curl)
  [[ ${#need[@]} -eq 0 ]] && { echo "✅ SteamOS base: all present"; return; }
  echo "📦 SteamOS: disabling read-only root + installing: ${need[*]}"
  sudo steamos-readonly disable
  sudo pacman-key --init
  sudo pacman-key --populate archlinux
  sudo pacman -Sy --noconfirm archlinux-keyring || true
  sudo pacman -S --noconfirm --needed "${need[@]}"
}

# 2. Default shell -> zsh.
#    SteamOS: do NOT chsh to /usr/bin/zsh (wiped on update -> broken login).
#    Launch zsh from ~/.bashrc instead; falls back to bash if zsh is missing.
set_default_shell() {
  local zsh_bin
  zsh_bin="$(command -v zsh || true)"
  [[ -z "$zsh_bin" ]] && { echo "⚠️  zsh not found, skipping"; return; }
  if [[ "$SHELL" == */zsh ]]; then
    echo "✅ default shell already zsh"
    return
  fi
  if is_steamos; then
    local line='[ -z "$ZSH_VERSION" ] && command -v zsh >/dev/null 2>&1 && exec zsh'
    touch "$HOME/.bashrc"
    grep -qF "$line" "$HOME/.bashrc" || printf '\n%s\n' "$line" >> "$HOME/.bashrc"
    echo "✅ SteamOS: 'exec zsh' injected into ~/.bashrc (safe across updates)"
  else
    echo "🐚 Setting default shell to $zsh_bin (password may be required)..."
    chsh -s "$zsh_bin"
  fi
}

# 3. Dev tools: zoxide, starship, mise (user-space, survive SteamOS updates).
install_tools() {
  bash "$DOTFILES_DIR/shell/inc/install-tools.sh"
}

# 4. Symlinks + git global ignores.
link_configs() {
  ln -sfn "$DOTFILES_DIR/tmux.conf" "$HOME/.tmux.conf"
  mkdir -p "$HOME/.config/zsh" && ln -sfn "$DOTFILES_DIR/shell/framework/zimrc" "$HOME/.config/zsh/zimrc"
  mkdir -p "$HOME/.local/bin"
  git config --global core.excludesfile "$DOTFILES_DIR/git/.gitignore"
}

# 5. Inject shell sources (idempotent). Order: zimfw BEFORE zoxide/starship.
append_once() {  # <file> <line>
  touch "$1"
  grep -qF "$2" "$1" || echo "$2" >> "$1"
}
inject_shell() {
  append_once "$HOME/.zshrc"    "source \"$DOTFILES_DIR/shell/zim.sh\""
  append_once "$HOME/.zshrc"    "source \"$DOTFILES_DIR/shell/zsh.sh\""
  append_once "$HOME/.zprofile" "source \"$DOTFILES_DIR/shell/zprofile.sh\""
}

# 6. EasyEffects EQ (Linux only): bù tông màu cho DAC USB rẻ tiền (hub tai nghe).
#    Cài app, đặt preset EQ + autoload-fallback cho mọi output device, autostart service mode.
install_easyeffects() {
  [[ "$OS" == "Linux" ]] || { echo "⏭ easyeffects: Linux only, skipping"; return 0; }
  have easyeffects || sudo apt-get install -y easyeffects

  # Preset EQ (V-shape: boost bass + treble cho DAC lẹt).
  mkdir -p "$HOME/.local/share/easyeffects/output"
  cp -f "$DOTFILES_DIR/system/linux/easyeffects/output/usb-hub-vshape.json" \
        "$HOME/.local/share/easyeffects/output/usb-hub-vshape.json"

  # Settings EE (QSettings ini): fallback autoload preset cho mọi output device + autostart.
  local db="$HOME/.config/easyeffects/db/easyeffectsrc" s
  mkdir -p "$(dirname "$db")" && touch "$db"
  for s in \
    "lastLoadedOutputPreset=usb-hub-vshape" \
    "outputAutoloadingUsesFallback=true" \
    "outputAutoloadingFallbackPreset=usb-hub-vshape" \
    "processAllOutputs=true" \
    "autostartOnLogin=true"
  do
    local key="${s%%=*}"
    grep -qs "^${key}=" "$db" || sed -i "1i ${s}" "$db"
  done

  # Autostart service mode (không mở cửa sổ khi login).
  mkdir -p "$HOME/.config/autostart"
  if [[ -r /usr/share/applications/com.github.wwmm.easyeffects.desktop && ! -e "$HOME/.config/autostart/com.github.wwmm.easyeffects.desktop" ]]; then
    sed 's/^Exec=easyeffects$/Exec=easyeffects -l usb-hub-vshape/' \
      /usr/share/applications/com.github.wwmm.easyeffects.desktop \
      > "$HOME/.config/autostart/com.github.wwmm.easyeffects.desktop"
  fi
}

# 6b. zram swap (Ubuntu/Debian only; macOS tự lo, SteamOS có zram riêng).
#     Dùng zram-tools (zramswap.service); tắt zram-generator mặc định của Ubuntu vì 2 bên tranh /dev/zram0.
setup_zram() {
  [[ "$OS" == "Linux" ]] || { echo "⏭ zram: Linux only, skipping"; return 0; }
  is_steamos && { echo "⏭ zram: SteamOS manages its own zram, skipping"; return 0; }
  have apt-get || { echo "⏭ zram: apt-based distro only, skipping"; return 0; }
  local src="$DOTFILES_DIR/system/linux/zram" changed=0 f dst
  dpkg -s zram-tools >/dev/null 2>&1 || { sudo apt-get install -y zram-tools; changed=1; }

  for f in zramswap:/etc/default/zramswap 99-zram.conf:/etc/sysctl.d/99-zram.conf; do
    dst="${f#*:}"
    if ! cmp -s "$src/${f%%:*}" "$dst"; then
      sudo install -m 644 "$src/${f%%:*}" "$dst"
      changed=1
    fi
  done
  sudo sysctl -q -p /etc/sysctl.d/99-zram.conf

  # File rỗng trong /etc đè /usr/lib/systemd/zram-generator.conf -> generator không tạo zram0.
  if [[ ! -e /etc/systemd/zram-generator.conf || -s /etc/systemd/zram-generator.conf ]]; then
    sudo truncate -s 0 /etc/systemd/zram-generator.conf
    sudo systemctl stop dev-zram0.swap systemd-zram-setup@zram0.service 2>/dev/null || true
    sudo systemctl daemon-reload
    changed=1
  fi

  sudo systemctl enable --quiet zramswap
  # Restart = swapoff zram (đẩy data về RAM) -> chỉ làm khi cần.
  if (( changed )) || ! systemctl is-active --quiet zramswap; then
    sudo systemctl restart zramswap
  fi
  zramctl
}

# 7. sshd hardening (Linux + macOS): no password login + chỉ nhận SSH qua Tailscale.
harden_sshd() {
  bash "$DOTFILES_DIR/system/ssh-harden.sh"
}

# 8. Git submodules.
init_submodules() {
  git -C "$DOTFILES_DIR" submodule update --recursive --init
}

# 9. Claude Code statusline: vendored starship-claude + symlinks + settings.
#    Safe to re-run; only the statusLine key in ~/.claude/settings.json is touched.
setup_claude() {
  mkdir -p "$HOME/.local/bin" "$HOME/.claude"
  ln -sfn "$DOTFILES_DIR/claude/bin/starship-claude" "$HOME/.local/bin/starship-claude"
  ln -sfn "$DOTFILES_DIR/claude/bin/statusline-parts" "$HOME/.local/bin/statusline-parts"
  ln -sfn "$DOTFILES_DIR/claude/starship-claude.toml" "$HOME/.claude/starship.toml"
  if [ ! -f "$HOME/.claude/settings.json" ]; then
    echo "⚠️  ~/.claude/settings.json not found, skipping statusLine setup"
    return 0
  fi
  local tmp
  tmp=$(mktemp)
  jq --arg cmd "$DOTFILES_DIR/claude/bin/statusline" \
    '.statusLine = {type: "command", command: $cmd}' \
    "$HOME/.claude/settings.json" > "$tmp" &&
    mv "$tmp" "$HOME/.claude/settings.json" ||
    { rm -f "$tmp"; echo "❌ failed to update ~/.claude/settings.json"; return 1; }
  echo "✅ Claude statusline -> $DOTFILES_DIR/claude/bin/statusline"
}

# Subcommands (run individually): base chsh tools link inject submodules
# No args -> run all in order.
dispatch() {
  case "$1" in
    base)       ensure_base ;;
    chsh)       set_default_shell ;;
    tools)      install_tools ;;
    link)       link_configs ;;
    inject)     inject_shell ;;
    easyeffects) install_easyeffects ;;
    zram)       setup_zram ;;
    sshd)       harden_sshd ;;
    submodules) init_submodules ;;
    claude)     setup_claude ;;
    *) echo "❌ unknown phase: $1"; echo "usage: $0 [base chsh tools link inject easyeffects zram sshd submodules claude]..."; exit 1 ;;
  esac
}

if [[ $# -eq 0 ]]; then
  ensure_base
  set_default_shell
  install_tools
  link_configs
  inject_shell
  setup_zram
  harden_sshd
  init_submodules
  setup_claude
else
  for phase in "$@"; do dispatch "$phase"; done
fi

echo
echo "✅ Done. Restart your shell: exec zsh"
