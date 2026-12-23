#!/usr/bin/env python3
import os
import shlex
import signal
import subprocess
import sys
from pathlib import Path


def parent_is_gateway_cmd() -> bool:
    try:
        cmdline = Path(f"/proc/{os.getppid()}/cmdline").read_bytes().split(b"\x00")
        parts = [p.decode("utf-8", "ignore") for p in cmdline if p]
        return "gateway" in parts
    except Exception:
        return False


def not_systemd() -> int:
    sys.stderr.write("System has not been booted with systemd as init system (PID 1). Can't operate.\n")
    return 1


def pid_file(unit: str) -> Path:
    rt = Path(os.environ.get("XDG_RUNTIME_DIR", f"/tmp/noca-rt-{os.getuid()}"))
    rt.mkdir(parents=True, exist_ok=True)
    return rt / f"{unit}.pid"


def stop_unit(unit: str) -> None:
    pf = pid_file(unit)
    if not pf.exists():
        return
    try:
        pid = int(pf.read_text().strip())
        os.kill(pid, signal.SIGTERM)
    except Exception:
        pass
    try:
        pf.unlink()
    except Exception:
        pass


def start_unit(unit: str, restart: bool = False) -> int:
    home = Path(os.environ.get("HOME", "/home/ubuntu"))
    unit_path = home / ".config" / "systemd" / "user" / unit
    if not unit_path.exists():
        sys.stderr.write(f"Unit {unit} not found.\n")
        return 5

    pf = pid_file(unit)
    if not restart and pf.exists():
        try:
            pid = int(pf.read_text().strip())
            os.kill(pid, 0)
            return 0
        except Exception:
            pass
    if restart:
        stop_unit(unit)

    exec_cmd = None
    for line in unit_path.read_text().splitlines():
        line = line.strip()
        if line.startswith("ExecStart="):
            raw = line[len("ExecStart="):].replace("%%", "%").replace("$$", "$")
            exec_cmd = shlex.split(raw)
            break
    if not exec_cmd:
        sys.stderr.write(f"No ExecStart in {unit_path}\n")
        return 1

    label = unit[:-len(".service")] if unit.endswith(".service") else unit
    log_dir = home / ".noca" / "relay"
    log_dir.mkdir(parents=True, exist_ok=True)
    log_path = log_dir / f"{label}.log"
    with open(log_path, "ab") as lf:
        proc = subprocess.Popen(
            exec_cmd,
            cwd=str(home),
            env=os.environ.copy(),
            stdin=subprocess.DEVNULL,
            stdout=lf,
            stderr=lf,
            start_new_session=True,
        )
    pf.write_text(f"{proc.pid}\n")
    return 0


def main() -> int:
    args = [a for a in sys.argv[1:] if a != "--user"]
    if not args:
        return not_systemd()
    sub = args[0]
    if sub in ("list-units", "show", "status"):
        return not_systemd()
    if sub == "daemon-reload":
        if parent_is_gateway_cmd():
            return not_systemd()
        return 0
    units = [a for a in args[1:] if not a.startswith("-")]
    relay_units = [u for u in units if u.startswith("com.nvidia.noca.relay.")]
    if not relay_units:
        return not_systemd()
    unit = relay_units[0]
    if sub == "disable":
        return 0
    if sub == "stop":
        stop_unit(unit)
        return 0
    if sub == "enable":
        if "--now" in args[1:]:
            return start_unit(unit, restart=False)
        return 0
    if sub == "start":
        return start_unit(unit, restart=False)
    if sub == "restart":
        return start_unit(unit, restart=True)
    return not_systemd()


if __name__ == "__main__":
    sys.exit(main())
