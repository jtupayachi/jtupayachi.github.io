#!/usr/bin/env bash
set -euo pipefail

STORAGE_DIR="${VM_STORAGE_DIR:-/vm-storage}"
SHARED_DIR="${VM_SHARED_DIR:-/shared}"
VM_USER="${VM_USER:-ubuntu}"
VM_PASSWORD="${VM_PASSWORD:?VM_PASSWORD must be set}"
VM_CPUS="${VM_CPUS:-4}"
VM_RAM_MB="${VM_RAM_MB:-8192}"
VM_DISK_SIZE="${VM_DISK_SIZE:-40G}"
CLOUD_IMG_URL="${CLOUD_IMG_URL:-https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img}"

mkdir -p "$STORAGE_DIR" "$SHARED_DIR"

BASE_IMG="$STORAGE_DIR/noble-server-cloudimg-amd64.img"
DISK_IMG="$STORAGE_DIR/ubuntu-24.04-gui.qcow2"
SEED_IMG="$STORAGE_DIR/seed.iso"

if [ ! -f "$BASE_IMG" ]; then
  echo "[noca-vm] Downloading Ubuntu 24.04 LTS (Noble) cloud image..."
  curl -fL --retry 3 -o "$BASE_IMG.part" "$CLOUD_IMG_URL"
  mv "$BASE_IMG.part" "$BASE_IMG"
fi

if [ ! -f "$DISK_IMG" ]; then
  echo "[noca-vm] Creating $VM_DISK_SIZE QCOW2 VM disk backed by Noble cloud image..."
  qemu-img create -f qcow2 -F qcow2 -b "$BASE_IMG" "$DISK_IMG" "$VM_DISK_SIZE"
fi

# Always refresh cloud-init seed so password/config stay deterministic while preserving disk state
WORK_SEED="$(mktemp -d)"
cat > "$WORK_SEED/meta-data" <<EOF
instance-id: noca-ubuntu-gui-01
local-hostname: noca-ubuntu-gui
EOF

cat > "$WORK_SEED/user-data" <<EOF
#cloud-config
hostname: noca-ubuntu-gui
manage_etc_hosts: true
ssh_pwauth: true
chpasswd:
  expire: false
  users:
    - name: ${VM_USER}
      password: "${VM_PASSWORD}"
      type: text
users:
  - default
  - name: ${VM_USER}
    gecos: NOCA Desktop User
    sudo: ALL=(ALL) NOPASSWD:ALL
    groups: [adm, sudo, video, plugdev, audio]
    shell: /bin/bash
    lock_passwd: false

write_files:
  - path: /etc/ssh/sshd_config.d/01-noca-pwauth.conf
    permissions: "0644"
    content: |
      PasswordAuthentication yes
      KbdInteractiveAuthentication yes
      UsePAM yes

  - path: /usr/local/bin/provision-noca-desktop.sh
    permissions: "0755"
    content: |
      #!/usr/bin/env bash
      set -euxo pipefail
      export DEBIAN_FRONTEND=noninteractive

      # Ensure SSH password auth cannot be overridden by 60-cloudimg-settings.conf
      rm -f /etc/ssh/sshd_config.d/60-cloudimg-settings.conf
      systemctl reload ssh || systemctl restart ssh || true

      # Mount 9p shared host folder (/home/ubuntu/Job_Documents) via fstab
      mkdir -p /home/${VM_USER}/Job_Documents
      if ! grep -q '^jobdocs ' /etc/fstab; then
        echo "jobdocs /home/${VM_USER}/Job_Documents 9p trans=virtio,version=9p2000.L,rw,_netdev,nofail,access=any 0 0" >> /etc/fstab
      fi
      mount -a || true
      chown ${VM_USER}:${VM_USER} /home/${VM_USER} || true

      if [ ! -f /var/lib/noca-desktop-installed ]; then
        apt-get update -o Acquire::Retries=3
        apt-get install -y --no-install-recommends \
          xfce4 xfce4-goodies xfce4-terminal \
          dbus-x11 dbus-user-session at-spi2-core gir1.2-atspi-2.0 python3-gi libatk-adaptor x11-xserver-utils \
          tigervnc-standalone-server tigervnc-tools \
          novnc python3-websockify \
          curl wget gnupg ca-certificates git imagemagick lsof maim net-tools \
          python3 python3-pip python3-tk python3-venv \
          scrot xauth xdotool xfce4-screenshooter xterm \
          xdg-utils shared-mime-info desktop-file-utils libglib2.0-bin exo-utils \
          jq unzip poppler-utils fonts-liberation fonts-noto-color-emoji \
          libnss3 libxss1 libasound2t64 libatk-bridge2.0-0t64 libgtk-3-0t64 libgbm1

        # Install official Google Chrome Stable (.deb, full native sandbox, not Snap stub)
        curl -fL --retry 3 -o /tmp/google-chrome-stable_current_amd64.deb \
          https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb
        apt-get install -y /tmp/google-chrome-stable_current_amd64.deb
        rm -f /tmp/google-chrome-stable_current_amd64.deb

        touch /var/lib/noca-desktop-installed
      fi

      # Ensure DISPLAY=:1 and XAUTHORITY are visible to SSH sessions and NOCA controllers
      for f in /home/${VM_USER}/.profile /home/${VM_USER}/.bashrc; do
        touch "\$f"
        grep -q 'DISPLAY=:1' "\$f" || cat >> "\$f" <<'EOP'
      export DISPLAY=:1
      export XAUTHORITY=/home/ubuntu/.Xauthority
      export GTK_MODULES=gail:atk-bridge
      export ACCESSIBILITY_ENABLED=1
      EOP
      done
      loginctl enable-linger ${VM_USER} || true
      USER_UID="\$(id -u ${VM_USER})"
      grep -q '^DISPLAY=' /etc/environment || echo 'DISPLAY=":1"' >> /etc/environment
      grep -q '^XAUTHORITY=' /etc/environment || echo "XAUTHORITY=\"/home/${VM_USER}/.Xauthority\"" >> /etc/environment
      mkdir -p /etc/systemd/system.conf.d
      cat > /etc/systemd/system.conf.d/90-noca-display.conf <<EOSD
      [Manager]
      DefaultEnvironment="DISPLAY=:1" "XAUTHORITY=/home/${VM_USER}/.Xauthority" "XDG_RUNTIME_DIR=/run/user/\${USER_UID}" "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/\${USER_UID}/bus" "XDG_CONFIG_HOME=/home/${VM_USER}/.config" "XDG_CACHE_HOME=/home/${VM_USER}/.cache"
      EOSD
      systemctl daemon-reexec || true

      # Configure TigerVNC password & persistent Xfce + AT-SPI startup on :1
      install -d -m 0700 -o ${VM_USER} -g ${VM_USER} /home/${VM_USER}/.vnc
      printf '%s\n' "${VM_PASSWORD}" | tigervncpasswd -f > /home/${VM_USER}/.vnc/passwd
      chown ${VM_USER}:${VM_USER} /home/${VM_USER}/.vnc/passwd
      chmod 0600 /home/${VM_USER}/.vnc/passwd

      cat > /home/${VM_USER}/.vnc/xstartup <<'EOX'
      #!/usr/bin/env bash
      unset SESSION_MANAGER
      export XDG_RUNTIME_DIR="/run/user/\$(id -u)"
      export DBUS_SESSION_BUS_ADDRESS="unix:path=\${XDG_RUNTIME_DIR}/bus"
      export XDG_SESSION_TYPE=x11
      export GTK_MODULES=gail:atk-bridge
      export QT_LINUX_ACCESSIBILITY_ALWAYS_ON=1
      export ACCESSIBILITY_ENABLED=1
      if [ -x /usr/libexec/at-spi-bus-launcher ]; then
        /usr/libexec/at-spi-bus-launcher --launch-immediately >/dev/null 2>&1 &
      fi
      (
        sleep 5
        xset s off || true
        xset -dpms || true
        xset s noblank || true
        xfconf-query -c xfce4-screensaver -p /saver/enabled -n -t bool -s false 2>/dev/null || true
        xfconf-query -c xfce4-screensaver -p /lock/enabled -n -t bool -s false 2>/dev/null || true
        xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/dpms-enabled -n -t bool -s false 2>/dev/null || true
      ) &
      exec startxfce4
      EOX
      chown ${VM_USER}:${VM_USER} /home/${VM_USER}/.vnc/xstartup
      chmod 0755 /home/${VM_USER}/.vnc/xstartup

      # Pre-configure Google Chrome preferences, enterprise session-persistence policy & Desktop shortcuts
      mkdir -p /etc/opt/chrome/policies/managed
      cat > /etc/opt/chrome/policies/managed/noca_session_persistence.json <<'EOCP'
      {
        "RestoreOnStartup": 1,
        "ClearBrowsingDataOnExitList": [],
        "PasswordManagerEnabled": true,
        "CredentialsEnableService": true,
        "IncognitoModeAvailability": 1,
        "DefaultCookiesSetting": 1,
        "BlockThirdPartyCookies": false
      }
      EOCP
      chmod 0644 /etc/opt/chrome/policies/managed/noca_session_persistence.json
      install -d -m 0755 -o ${VM_USER} -g ${VM_USER} /home/${VM_USER}/Desktop /home/${VM_USER}/.config /home/${VM_USER}/.cache /home/${VM_USER}/.config/google-chrome/Default
      chown -R ${VM_USER}:${VM_USER} /home/${VM_USER}/.config /home/${VM_USER}/.cache /home/${VM_USER}/Desktop
      ln -sfn /home/${VM_USER}/Job_Documents /home/${VM_USER}/Desktop/Job_Documents
      chown -h ${VM_USER}:${VM_USER} /home/${VM_USER}/Desktop/Job_Documents

      cat > /home/${VM_USER}/Desktop/Google-Chrome-Jobs.desktop <<'EOD'
      [Desktop Entry]
      Version=1.0
      Type=Application
      Name=Chrome (LinkedIn, Indeed, Glassdoor & RippleMatch - NOCA Shared Profile)
      Comment=Open LinkedIn, Indeed, Glassdoor, and RippleMatch in NOCA's persistent Chrome profile
      Exec=/usr/bin/google-chrome-stable --user-data-dir=/home/ubuntu/.noca-browsers/profile/default --no-first-run --password-store=basic https://www.linkedin.com/jobs/ https://www.indeed.com/ https://www.glassdoor.com/Job/index.htm https://app.ripplematch.com/
      Icon=google-chrome
      Terminal=false
      Categories=Network;WebBrowser;
      EOD
      chown ${VM_USER}:${VM_USER} /home/${VM_USER}/Desktop/Google-Chrome-Jobs.desktop
      chmod 0755 /home/${VM_USER}/Desktop/Google-Chrome-Jobs.desktop

      # Systemd service for persistent X11 :1 (1920x1080x24, AlwaysShared)
      cat > /etc/systemd/system/noca-xvnc.service <<EOS
      [Unit]
      Description=NOCA Persistent Shared X11 Desktop (:1)
      After=network.target

      [Service]
      Type=simple
      User=${VM_USER}
      Group=${VM_USER}
      WorkingDirectory=/home/${VM_USER}
      Environment=HOME=/home/${VM_USER}
      Environment=USER=${VM_USER}
      ExecStartPre=/bin/sh -c '/usr/bin/tigervncserver -kill :1 >/dev/null 2>&1 || rm -f /tmp/.X1-lock /tmp/.X11-unix/X1'
      ExecStart=/usr/bin/tigervncserver :1 -fg -localhost yes -geometry 1920x1080 -depth 24 -AlwaysShared=1 -rfbauth /home/${VM_USER}/.vnc/passwd
      ExecStop=/usr/bin/tigervncserver -kill :1
      Restart=always
      RestartSec=3

      [Install]
      WantedBy=multi-user.target
      EOS

      # Systemd service for noVNC (:6080 -> 127.0.0.1:5901) + index.html auto-redirect
      cat > /usr/share/novnc/index.html <<'EOH'
      <!DOCTYPE html>
      <html><head><meta http-equiv="refresh" content="0; url=vnc.html?autoconnect=true&resize=scale"></head>
      <body>Redirecting to <a href="vnc.html?autoconnect=true&resize=scale">NOCA Ubuntu Desktop</a>...</body></html>
      EOH

      cat > /etc/systemd/system/noca-novnc.service <<EOS
      [Unit]
      Description=NOCA noVNC Web View (:6080 -> :5901)
      After=noca-xvnc.service
      Requires=noca-xvnc.service

      [Service]
      Type=simple
      User=${VM_USER}
      ExecStart=/usr/bin/websockify --web=/usr/share/novnc/ 0.0.0.0:6080 127.0.0.1:5901
      Restart=always
      RestartSec=3

      [Install]
      WantedBy=multi-user.target
      EOS

      systemctl daemon-reload
      systemctl enable --now noca-xvnc.service
      systemctl enable --now noca-novnc.service

      touch /var/lib/noca-vm-ready

runcmd:
  - [ /usr/local/bin/provision-noca-desktop.sh ]
EOF

cloud-localds "$SEED_IMG" "$WORK_SEED/user-data" "$WORK_SEED/meta-data"
rm -rf "$WORK_SEED"

KVM_ARGS=()
if [ -e /dev/kvm ]; then
  echo "[noca-vm] Hardware KVM acceleration (/dev/kvm) enabled!"
  KVM_ARGS=(-enable-kvm -cpu host)
else
  echo "[noca-vm] WARNING: /dev/kvm not found; falling back to TCG software emulation."
  KVM_ARGS=(-cpu max)
fi

echo "[noca-vm] Starting Ubuntu 24.04 GUI VM (${VM_CPUS} vCPUs, ${VM_RAM_MB} MB RAM)..."
exec qemu-system-x86_64 \
  "${KVM_ARGS[@]}" \
  -smp "${VM_CPUS}" \
  -m "${VM_RAM_MB}" \
  -machine q35 \
  -drive "file=${DISK_IMG},if=virtio,cache=writeback" \
  -drive "file=${SEED_IMG},if=virtio,format=raw,readonly=on" \
  -virtfs "local,path=${SHARED_DIR},mount_tag=jobdocs,security_model=none,id=jobdocs" \
  -netdev "user,id=net0,hostfwd=tcp::2222-:22,hostfwd=tcp::6080-:6080,hostfwd=tcp::8000-:8000,hostfwd=tcp::8001-:8001,hostfwd=tcp::8002-:8002" \
  -device virtio-net-pci,netdev=net0 \
  -display none \
  -serial mon:stdio
