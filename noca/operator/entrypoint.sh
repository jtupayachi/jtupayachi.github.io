#!/usr/bin/env bash
set -euo pipefail

DIND_DIR="${DIND_STORAGE_DIR:-/dind-storage}"
EXT4_IMG="$DIND_DIR/noca_runtime.ext4"
EXT4_SIZE="${DIND_DISK_SIZE:-30G}"

mkdir -p "$DIND_DIR" /noca-ext4 /var/lib/docker /etc/docker

# Mount a single sparse ext4 volume stored on /mnt/ceph_drive for both Docker overlay2
# and /home/ubuntu (.noca + OpenShell SQLite + keyrings) with native ext4 permissions & flock.
STORAGE_DRIVER="overlay2"
if ! mountpoint -q /noca-ext4; then
  if [ ! -f "$EXT4_IMG" ]; then
    echo "[noca-operator] Creating $EXT4_SIZE sparse ext4 image at $EXT4_IMG..."
    truncate -s "$EXT4_SIZE" "$EXT4_IMG"
    mkfs.ext4 -F -m 0 "$EXT4_IMG" >/dev/null
  fi
  mount -o loop "$EXT4_IMG" /noca-ext4
  echo "[noca-operator] Mounted $EXT4_IMG on /noca-ext4."
fi

mkdir -p /noca-ext4/docker /noca-ext4/ubuntu_home
if ! mountpoint -q /var/lib/docker; then
  mount --bind /noca-ext4/docker /var/lib/docker
fi
if [ ! -f /noca-ext4/ubuntu_home/.bashrc ] && [ -f /etc/skel/.bashrc ]; then
  cp -a /etc/skel/. /noca-ext4/ubuntu_home/
fi
if ! mountpoint -q /home/ubuntu; then
  mount --bind /noca-ext4/ubuntu_home /home/ubuntu
fi

mkdir -p /home/ubuntu/.noca /home/ubuntu/.local/share/keyrings
chown -R ubuntu:ubuntu /home/ubuntu
chmod 0700 /home/ubuntu /home/ubuntu/.noca /home/ubuntu/.local/share/keyrings

cat > /etc/docker/daemon.json <<EOF
{
  "bip": "192.168.240.1/24",
  "default-address-pools": [
    {"base": "192.168.241.0/20", "size": 24}
  ],
  "dns": ["10.123.32.10", "10.123.40.10"],
  "storage-driver": "${STORAGE_DRIVER}"
}
EOF

rm -f /var/run/docker.pid /var/run/docker/containerd/containerd.pid || true

echo "[noca-operator] Starting inner Docker daemon..."
dockerd >/var/log/dockerd.log 2>&1 &

for i in $(seq 1 60); do
  if docker info >/dev/null 2>&1; then
    echo "[noca-operator] Inner Docker daemon is ready."
    break
  fi
  if [ "$i" -eq 60 ]; then
    echo "[noca-operator] ERROR: dockerd failed to start:" >&2
    tail -n 50 /var/log/dockerd.log >&2
    exit 1
  fi
  sleep 1
done
chmod 666 /var/run/docker.sock || true

# Ensure /run/user/1000 is tmpfs owned by ubuntu (required by NOCA Linux credential runtime)
mkdir -p /run/user/1000
if ! df -T /run/user/1000 | awk 'NR==2 {print $2}' | grep -Eq '^(tmpfs|ramfs)$'; then
  mount -t tmpfs -o rw,nosuid,nodev,mode=0700,uid=1000,gid=1000 tmpfs /run/user/1000
fi
chown ubuntu:ubuntu /run/user/1000
chmod 0700 /run/user/1000

# Start persistent D-Bus user bus & unlocked Secret Service (gnome-keyring-daemon)
rm -f /run/user/1000/bus
sudo -u ubuntu dbus-daemon --session --address=unix:path=/run/user/1000/bus --fork

sudo -u ubuntu -H env \
  HOME=/home/ubuntu \
  XDG_RUNTIME_DIR=/run/user/1000 \
  DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus \
  bash -c '
    printf "noca-secret-unlock\n" | gnome-keyring-daemon --unlock --replace --components=secrets >/dev/null
    python3 - <<PY
import secretstorage
conn = secretstorage.dbus_init()
try:
    c = secretstorage.get_default_collection(conn)
    if c.is_locked():
        c.unlock()
except Exception:
    c = secretstorage.create_collection(conn, "Default", "default")
print("[noca-operator] Unlocked Secret Service collection:", c.get_label(), "locked=", c.is_locked())
PY
  '

echo "[noca-operator] Ready. Waiting for commands..."
exec tail -f /var/log/dockerd.log
