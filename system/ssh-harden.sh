#!/usr/bin/env bash
# Harden sshd (Linux + macOS): tắt login bằng mật khẩu + chỉ nhận SSH từ Tailscale/localhost.
#   bash system/ssh-harden.sh      (hoặc: make sshd / bash setup.sh sshd)
# Idempotent: chạy lại nhiều lần không sao. Không cắt phiên SSH đang mở.
# macOS: sshd do launchd chạy theo từng kết nối -> cấu hình mới áp dụng ngay, không cần reload.
#        Không tự bật Remote Login. Update macOS lớn có thể ghi đè /etc/ssh -> chạy lại sau mỗi lần nâng cấp.
# Chặn ở tầng sshd bằng AllowUsers (không dùng ListenAddress vì lúc boot
# sshd thường lên trước tailscale -> bind IP tailscale fail -> mất sshd).
set -euo pipefail
have() { command -v "$1" >/dev/null 2>&1; }

OS="$(uname -s)"
case "$OS" in Linux|Darwin) ;; *) echo "⏭ ssh-harden: $OS không hỗ trợ, skipping"; exit 0 ;; esac
SSHD="$(command -v sshd || echo /usr/sbin/sshd)"
[[ -x "$SSHD" ]] || { echo "⏭ ssh-harden: openssh-server chưa cài, skipping"; exit 0; }

D=/etc/ssh/sshd_config.d
F1=$D/00-no-password.conf
F2=$D/01-tailscale-only.conf

if ! sudo grep -qE '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/' /etc/ssh/sshd_config; then
  echo "❌ /etc/ssh/sshd_config không Include sshd_config.d/*.conf -> tự thêm tay rồi chạy lại." >&2
  exit 1
fi

echo "🔒 [1/4] Ghi cấu hình vào $D ..."
sudo mkdir -p "$D"
printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\n' | sudo tee "$F1" >/dev/null
# 100.64.0.0/10 + fd7a:115c:a1e0::/48 = dải IP của Tailscale
printf 'AllowUsers *@100.64.0.0/10 *@fd7a:115c:a1e0::/48 *@127.0.0.1 *@::1\n' | sudo tee "$F2" >/dev/null

# macOS chưa từng bật Remote Login thì chưa có host key -> sshd -t/-T luôn fail.
# Cấu hình trên là tĩnh, hợp lệ -> giữ file, bỏ qua bước kiểm (có hiệu lực khi bật Remote Login).
if ! ls /etc/ssh/ssh_host_*_key >/dev/null 2>&1; then
  echo "ℹ️  Chưa có host key (Remote Login chưa bật bao giờ) -> đã ghi cấu hình, bỏ qua kiểm tra."
  exit 0
fi

echo "🔎 [2/4] Kiểm cú pháp sshd..."
if ! sudo "$SSHD" -t; then
  echo "❌ Cấu hình lỗi -> gỡ 2 file vừa tạo, không reload." >&2
  sudo rm -f "$F1" "$F2"
  exit 1
fi

if [[ "$OS" == "Darwin" ]]; then
  echo "🔄 [3/4] macOS: không cần reload (launchd chạy sshd mới cho mỗi kết nối)."
  sudo launchctl print system/com.openssh.sshd >/dev/null 2>&1 \
    && echo "   Remote Login: BẬT" || echo "   Remote Login: TẮT (cấu hình sẽ áp dụng khi bật)"
else
  echo "🔄 [3/4] Reload sshd (nếu đang chạy)..."
  # Ubuntu/Debian: ssh.service; Fedora/Arch: sshd.service
  for svc in ssh sshd; do
    if systemctl list-unit-files "$svc.service" --no-legend 2>/dev/null | grep -q "^$svc.service"; then
      sudo systemctl try-reload-or-restart "$svc"
      break
    fi
  done
fi

echo "📋 [4/4] Cấu hình đang chạy:"
sudo "$SSHD" -T | grep -Ei '^(passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication|allowusers)' || true

# ufw (Ubuntu): chỉ thêm luật khi ufw đang bật; không tự bật ufw (tránh chặn cổng docker/dev).
if have ufw && sudo ufw status | grep -q '^Status: active'; then
  sudo ufw allow in on tailscale0 to any port 22 proto tcp
  sudo ufw deny 22/tcp
else
  echo "ℹ️  ufw không bật -> bỏ qua (chặn ở tầng sshd là đủ để LAN không login được)."
fi
echo "✅ ssh-harden xong. Thử SSH mới từ máy khác (qua Tailscale) để chắc vẫn vào được."
