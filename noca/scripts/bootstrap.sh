#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
set -a
. "$ROOT/.env"
set +a

run_noca() {
  docker exec -i noca-operator noca-ctl noca "$@"
}

echo "[1/7] Waiting for noca-operator inner Docker daemon..."
for i in $(seq 1 90); do
  if docker exec noca-operator docker info >/dev/null 2>&1 && \
     docker exec noca-operator test -S /run/user/1000/bus; then
    break
  fi
  if [ "$i" -eq 90 ]; then
    echo "ERROR: noca-operator did not become ready in time." >&2
    exit 1
  fi
  sleep 2
done
echo "  -> noca-operator ready: $(run_noca version)"

echo "[2/7] Configuring and verifying NOCA Secret Service credential store..."
if ! run_noca credentials doctor >/dev/null 2>&1; then
  run_noca credentials configure --backend secret-service || true
fi
run_noca credentials doctor

echo "[3/7] Starting NOCA OpenShell v0.1.4 gateway..."
run_noca gateway start
run_noca gateway status

echo "[4/7] Configuring NOCA Model Router (${LLM_PROVIDER_NAME} -> ${LLM_BASE_URL}, model=${LLM_GENERAL_MODEL})..."
if ! run_noca router provider list 2>/dev/null | grep -q "${LLM_PROVIDER_NAME}"; then
  if [ "${LLM_PROVIDER_TYPE}" = "local" ]; then
    run_noca router provider create \
      --name "${LLM_PROVIDER_NAME}" \
      --type "${LLM_PROVIDER_TYPE}" \
      --base-url "${LLM_BASE_URL}" \
      --api-key-env LOCAL_API_KEY \
      --from-existing
  else
    run_noca router provider create \
      --name "${LLM_PROVIDER_NAME}" \
      --type "${LLM_PROVIDER_TYPE}" \
      --base-url "${LLM_BASE_URL}" \
      --from-existing
  fi
fi

if ! run_noca router route list 2>/dev/null | grep -q "noca/planning"; then
  run_noca router route add --alias noca/planning --provider "${LLM_PROVIDER_NAME}" --model "${LLM_PLANNING_MODEL}" --timeout 600
fi
if ! run_noca router route list 2>/dev/null | grep -q "noca/general"; then
  run_noca router route add --alias noca/general --provider "${LLM_PROVIDER_NAME}" --model "${LLM_GENERAL_MODEL}" --timeout 600
fi
run_noca router start
run_noca router status

echo "[5/7] Waiting for Ubuntu 24.04 GUI KVM VM (SSH + Xfce :1 + Google Chrome + noVNC :6080) to finish first-boot provisioning..."
for i in $(seq 1 240); do
  if docker exec noca-operator python3 -c '
import socket, sys
# 1) SSH banner check on guest :22 (forwarded via :2222)
s1 = socket.create_connection(("172.30.0.10", 2222), 2)
s1.settimeout(2)
ssh_banner = s1.recv(64)
s1.close()
assert b"SSH-2.0-" in ssh_banner

# 2) HTTP response from guest noVNC :6080 (starts after Chrome + Xfce :1 are installed)
s2 = socket.create_connection(("172.30.0.10", 6080), 2)
s2.settimeout(2)
s2.sendall(b"GET /vnc.html HTTP/1.0\r\nHost: localhost\r\n\r\n")
http_resp = s2.recv(64)
s2.close()
assert b"HTTP/" in http_resp
' >/dev/null 2>&1; then
    echo "  -> Verified guest SSH-2.0 (2222) and live X11/noVNC HTTP (6080)!"
    break
  fi
  if [ $((i % 10)) -eq 0 ]; then
    LAST_LINE=$(docker logs --tail 3 noca-ubuntu-vm 2>&1 | tr '\r\n' ' ' | tail -c 140 || true)
    echo "  ... provisioning VM (${i}/240): ${LAST_LINE}"
  fi
  if [ "$i" -eq 240 ]; then
    echo "ERROR: Ubuntu GUI VM did not finish provisioning within 12 minutes." >&2
    docker logs --tail 80 noca-ubuntu-vm >&2
    exit 1
  fi
  sleep 3
done

echo "[6/7] Registering Ubuntu GUI VM with NOCA and deploying signed v0.0.2 controllers (8000/8001/8002)..."
if ! run_noca vm list 2>/dev/null | grep -q "${VM_NAME}"; then
  printf '%s\n' "${VM_PASSWORD}" | run_noca vm add \
    --kind byovm \
    --name "${VM_NAME}" \
    --host 172.30.0.10 \
    --port 2222 \
    --user "${VM_USER}" \
    --os ubuntu-24.04 \
    --service-tag "${NOCA_TAG}" \
    --password-stdin
else
  run_noca vm services start "${VM_NAME}"
fi
run_noca vm test "${VM_NAME}"
run_noca vm services status "${VM_NAME}"

echo "[7/7] Creating NOCA OpenShell sandbox '${NOCA_SANDBOX}', linking to '${VM_NAME}', and uploading job-applier skill..."
if ! run_noca sandbox list 2>/dev/null | grep -q "${NOCA_SANDBOX}"; then
  run_noca sandbox create --name "${NOCA_SANDBOX}" --base-tag "${NOCA_TAG}" --pull-policy missing
fi
run_noca sandbox link "${NOCA_SANDBOX}" "${VM_NAME}"
run_noca router probe "${NOCA_SANDBOX}"

docker exec noca-operator bash -c '
SB_CID=$(docker ps --format "{{.Names}}" | grep "job-apply" | grep -v -- "-supervisor$" | head -n 1 || true)
[ -n "$SB_CID" ] && docker exec "$SB_CID" /bin/rm -rf /app/skills/job-applier /app/workspace/job_documents/documents || true
' || true
run_noca sandbox skill upload "${NOCA_SANDBOX}" /workspace/skills/job-applier || true
run_noca sandbox upload "${NOCA_SANDBOX}" /workspace/shared/documents /app/workspace/job_documents || true

echo "=== NOCA DEPLOYMENT COMPLETE ==="
run_noca sandbox info "${NOCA_SANDBOX}"
