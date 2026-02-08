#!/usr/bin/env bash
# Deploy systemd + udev so the TRNG runs after software is already installed.
# Run from project root (folder containing infnoise.service.override).
set -e

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cd "$SCRIPT_DIR"

echo "== udev"
sudo cp -f /usr/local/lib/udev/rules.d/75-infnoise.rules /etc/udev/rules.d/
sudo udevadm control --reload-rules
sudo udevadm trigger

echo "== systemd"
sudo cp -f infnoise.service.override /etc/systemd/system/infnoise.service
sudo rm -f /etc/systemd/system/infnoise.service.d/no-wait-device.conf
sudo mkdir -p /etc/systemd/system/infnoise.service.d
sudo tee /etc/systemd/system/infnoise.service.d/order-before-entropy.conf >/dev/null << 'EOF'
[Unit]
Before=sshd.service httpd.service nginx.service
EOF
sudo systemctl daemon-reload
sudo systemctl enable infnoise.service
sudo systemctl start infnoise.service || sudo udevadm trigger

echo "Done. Check: systemctl status infnoise"
