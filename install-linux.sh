#!/usr/bin/env bash
set -euo pipefail

APP_NAME="wii-u-gc-adapter"
BIN_NAME="wii-u-gc-adapter"
MIN_LIBUSB_VER="1.0.16"
PREFIX="/usr/local"

need_cmd() { command -v "$1" >/dev/null 2>&1; }

prompt_yes_no() {
  local prompt="$1"
  local reply
  read -r -p "${prompt} [y/N] " reply
  case "${reply}" in
    y|Y|yes|YES) return 0 ;;
    *) return 1 ;;
  esac
}

ver_ge() {
  [[ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n1)" == "$2" ]]
}

detect_libusb_version() {
  if need_cmd pkg-config && pkg-config --exists libusb-1.0; then
    pkg-config --modversion libusb-1.0
    return 0
  fi
  if need_cmd ldconfig; then
    local line ver
    line="$(ldconfig -p 2>/dev/null | grep -Eo 'libusb-1\.0\.so\.[0-9]+\.[0-9]+\.[0-9]+' | head -n1 || true)"
    if [[ -n "${line}" ]]; then
      ver="${line#libusb-1.0.so.}"
      echo "${ver}"
      return 0
    fi
  fi
  return 1
}

install_deps_hint() {
  cat <<'EOF'

Dependency install hints (run manually, reviewed by you):
  Arch:    sudo pacman -S --needed base-devel git libusb pkgconf
  Debian:  sudo apt-get install build-essential git pkg-config libusb-1.0-0-dev
  Fedora:  sudo dnf install @development-tools git pkgconf-pkg-config libusb1-devel
  SUSE:    sudo zypper install -t pattern devel_basis && sudo zypper install git pkg-config libusb-1_0-devel

EOF
}

must_be_sudo() {
  if [[ "${EUID}" -ne 0 ]]; then
    echo "Run this script with sudo:"
    echo "  sudo ./install-linux.sh"
    exit 1
  fi
  if [[ -z "${SUDO_USER:-}" ]]; then
    echo "This script must be run via sudo so it can safely identify the target user."
    echo "Example:"
    echo "  sudo ./install-linux.sh"
    exit 1
  fi
}

must_be_sudo

TARGET_USER="${SUDO_USER}"
TARGET_HOME="$(getent passwd "${TARGET_USER}" | cut -d: -f6 || true)"
if [[ -z "${TARGET_HOME}" ]]; then
  echo "Could not determine home directory for user: ${TARGET_USER}"
  exit 1
fi

if [[ ! -f "./Makefile" || ! -f "./${BIN_NAME}.c" ]]; then
  echo "Run this from the ${APP_NAME} repo root."
  exit 1
fi

echo "[1/6] Checking libusb version >= ${MIN_LIBUSB_VER}..."
if ver="$(detect_libusb_version)"; then
  if ! ver_ge "${ver}" "${MIN_LIBUSB_VER}"; then
    echo "Found libusb version ${ver}, but need >= ${MIN_LIBUSB_VER}."
    install_deps_hint
    exit 1
  fi
  echo "Found libusb version ${ver}."
else
  echo "Could not detect libusb version."
  install_deps_hint
  exit 1
fi

echo "[2/6] Building ${APP_NAME}..."
make

if [[ ! -x "./${BIN_NAME}" ]]; then
  echo "Build completed but ./${BIN_NAME} is missing or not executable."
  exit 1
fi

BIN_DST="${PREFIX}/bin/${BIN_NAME}"
echo "[3/6] Optional install to ${BIN_DST}"

if prompt_yes_no "Install ${BIN_NAME} to ${BIN_DST}?"; then
  install -m 755 "./${BIN_NAME}" "${BIN_DST}"
  echo "Installed ${BIN_DST}"
else
  echo "Skipping system install."
fi

echo "[4/6] Optional: load uinput at boot"
if prompt_yes_no "Load the uinput kernel module automatically at boot?"; then
  modprobe uinput || true
  echo "uinput" > /etc/modules-load.d/uinput.conf
  echo "Wrote /etc/modules-load.d/uinput.conf"
else
  echo "Skipping uinput boot configuration."
fi

echo "[5/6] Optional: udev rules and group membership"
echo "Security note:"
echo "  Adding a user to the input group can grant broad access to input devices."
echo "  Udev rules that make devices too permissive can allow synthetic input injection."
echo "  Only enable these if you understand the implications for your system."

if prompt_yes_no "Add user '${TARGET_USER}' to the 'input' group?"; then
  if getent group input >/dev/null 2>&1; then
    usermod -aG input "${TARGET_USER}"
    echo "Added ${TARGET_USER} to input group."
    echo "!!! User must log out and log back in for this to take effect."
  else
    echo "Group 'input' does not exist on this system. Skipping."
  fi
else
  echo "Skipping user group modification."
fi

if prompt_yes_no "Install udev rules for /dev/uinput and the Wii U adapter (057e:0337)?"; then
  RULE_UINPUT="/etc/udev/rules.d/99-uinput.rules"
  RULE_ADAPTER="/etc/udev/rules.d/99-wii-u-gc-adapter.rules"

  cat > "${RULE_UINPUT}" <<'EOF'
# Allow members of group "input" to access uinput
KERNEL=="uinput", MODE="0660", GROUP="input", OPTIONS+="static_node=uinput"
EOF

  cat > "${RULE_ADAPTER}" <<'EOF'
# Wii U GameCube Controller Adapter (official) USB ID 057e:0337
# Grant access to the active desktop user (uaccess). This avoids needing input-group membership for the adapter itself.
SUBSYSTEM=="usb", ATTR{idVendor}=="057e", ATTR{idProduct}=="0337", TAG+="uaccess"
EOF

  udevadm control --reload-rules
  udevadm trigger

  echo "Wrote:"
  echo "  ${RULE_UINPUT}"
  echo "  ${RULE_ADAPTER}"
else
  echo "Skipping udev rule installation."
fi

echo "[6/6] Optional: start at boot via systemd service"
if prompt_yes_no "Create and enable a systemd service to run ${BIN_NAME} -u at boot?"; then
  if ! need_cmd systemctl; then
    echo "systemd not detected (systemctl not found). Skipping service setup."
  else
    if [[ ! -x "${BIN_DST}" ]]; then
      echo "Service setup requires ${BIN_DST} to exist."
      echo "Re-run and choose to install the binary first, or set PREFIX to a path in your ExecStart."
      exit 1
    fi

    SERVICE_PATH="/etc/systemd/system/${BIN_NAME}.service"
    cat > "${SERVICE_PATH}" <<EOF
[Unit]
Description=Wii U GameCube Adapter (uinput)
After=usb.target
Wants=usb.target

[Service]
Type=simple
ExecStart=${BIN_DST} -u
Restart=always
RestartSec=2
ExecStartPre=/sbin/modprobe uinput

[Install]
WantedBy=multi-user.target
EOF

    systemctl daemon-reload
    systemctl enable --now "${BIN_NAME}.service"
    echo "Enabled service: ${BIN_NAME}.service"
  fi
else
  echo "Skipping systemd service setup."
fi

echo
echo "Done."
echo "Uninstall systemd + /usr/local/bin with:"
echo "  sudo ./uninstall-linux-system.sh"

