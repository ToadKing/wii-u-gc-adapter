#!/usr/bin/env bash
set -euo pipefail

BIN="/usr/local/bin/wii-u-gc-adapter"
SERVICE="wii-u-gc-adapter.service"
SERVICE_PATH="/etc/systemd/system/${SERVICE}"

if [[ "${EUID}" -ne 0 ]]; then
  echo "Run as root:"
  echo "  sudo ./uninstall-linux-system.sh"
  exit 1
fi

echo "Disabling service if present..."
if systemctl list-unit-files 2>/dev/null | grep -q "^${SERVICE}"; then
  systemctl disable --now "${SERVICE}" || true
fi

echo "Removing service file if present..."
if [[ -f "${SERVICE_PATH}" ]]; then
  rm -f "${SERVICE_PATH}"
  systemctl daemon-reload || true
fi

echo "Removing binary if present..."
if [[ -f "${BIN}" ]]; then
  rm -f "${BIN}"
fi

echo "Done."
echo "Note: This does not remove /etc/modules-load.d/uinput.conf or any udev rules."

