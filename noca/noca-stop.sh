#!/usr/bin/env bash
# Stop active NOCA job-application task execution immediately, or stop the entire NOCA + VM server stack.
#
# Usage:
#   ./noca-stop.sh                    # Stop any active/paused job-applying task(s) (keeps Ubuntu GUI & Chrome logins running)
#   ./noca-stop.sh --task-id <id>     # Stop a specific task ID
#   ./noca-stop.sh --server           # Stop the entire NOCA + Ubuntu GUI VM Docker stack (preserves disk & logins)
#   ./noca-stop.sh --start-server     # Start the NOCA + Ubuntu GUI VM stack back up after --server
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
set -a
. "$ROOT/.env"
set +a

MODE="tasks"
TARGET_TASK_ID=""

while [ $# -gt 0 ]; do
  case "$1" in
    --task-id) TARGET_TASK_ID="$2"; MODE="single-task"; shift 2 ;;
    --tasks) MODE="tasks"; shift ;;
    --server|--all) MODE="server"; shift ;;
    --start-server|--resume-server) MODE="start-server"; shift ;;
    -h|--help)
      sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//' >&2
      exit 1
      ;;
  esac
done

stop_active_tasks() {
  if ! docker ps --format '{{.Names}}' | grep -qx 'noca-operator'; then
    echo "noca-operator container is not running."
    return 0
  fi

  # Discover active or awaiting_feedback task IDs inside the sandbox & registry
  ACTIVE_IDS=$(docker exec noca-operator python3 -c '
import glob, json, os, subprocess

# Check sandboxes.yaml for active_task_id and inspect persisted task runs inside sandbox
ids = set()
sb_yaml = "/home/ubuntu/.noca/sandboxes.yaml"
if os.path.exists(sb_yaml):
    for line in open(sb_yaml):
        line = line.strip()
        if line.startswith("active_task_id:"):
            val = line.split(":", 1)[1].strip().strip("\"\x27")
            if val:
                ids.add(val)
for tid in sorted(ids):
    print(tid)
' 2>/dev/null || true)

  if [ -z "$ACTIVE_IDS" ]; then
    echo "Checking sandbox '${NOCA_SANDBOX}' for any running task process..."
    "$ROOT/noca" task stop "${NOCA_SANDBOX}" 2>/dev/null && echo "Stopped active task on ${NOCA_SANDBOX}." || echo "No active task currently running on '${NOCA_SANDBOX}'."
  else
    for tid in $ACTIVE_IDS; do
      echo "Stopping task '${tid}' on sandbox '${NOCA_SANDBOX}'..."
      "$ROOT/noca" task stop "${NOCA_SANDBOX}" --task-id "${tid}" 2>/dev/null || "$ROOT/noca" task stop "${NOCA_SANDBOX}" 2>/dev/null || true
    done
    echo "Active task execution stopped. (Ubuntu GUI VM, Web Desktop, and Chrome sessions remain open.)"
  fi
}

case "$MODE" in
  single-task)
    echo "Stopping task '${TARGET_TASK_ID}' on sandbox '${NOCA_SANDBOX}'..."
    "$ROOT/noca" task stop "${NOCA_SANDBOX}" --task-id "${TARGET_TASK_ID}"
    echo "Task '${TARGET_TASK_ID}' stopped."
    ;;
  tasks)
    stop_active_tasks
    ;;
  server)
    stop_active_tasks || true
    echo "Stopping NOCA operator and Ubuntu GUI VM containers (preserving VM disk & Chrome logins)..."
    cd "$ROOT"
    docker compose stop
    echo "Server stopped. To start everything back up later, run: ./noca-stop.sh --start-server"
    ;;
  start-server)
    echo "Starting NOCA operator and Ubuntu GUI VM containers..."
    cd "$ROOT"
    docker compose up -d
    "$ROOT/scripts/bootstrap.sh"
    ;;
esac
