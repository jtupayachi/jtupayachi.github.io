#!/usr/bin/env python3
"""
NOCA Job Applier & Human-in-the-Loop (HIL) Live Web Dashboard Backend.
Exposes REST API + Single-Page HTML Control Center on port 8095:
  - Tracks submitted / reviewed / blocked job applications from applications_tracker.csv
  - Surfaces pending HIL requests (logins, 2FA, CAPTCHAs, final submit reviews, tool approvals)
  - Detects stalled/stuck tasks and lets the user respond, inject replanning corrections, pause, resume, or stop
  - Streams live screenshots of the Ubuntu 24.04 GUI Desktop (:1) and launches new campaigns
"""

from __future__ import annotations

import csv
import io
import json
import os
import re
import subprocess
import threading
import time
from datetime import datetime, timezone
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, urlparse

PORT = int(os.environ.get("DASHBOARD_PORT", "8095"))
SANDBOX_NAME = os.environ.get("NOCA_SANDBOX", "job-apply")
VM_NAME = os.environ.get("VM_NAME", "ubuntu-gui")
VM_HOST = os.environ.get("VM_HOST", "172.30.0.10")
VM_SSH_PORT = os.environ.get("VM_SSH_PORT", "2222")
VM_USER = os.environ.get("VM_USER", "ubuntu")
VM_PASSWORD = os.environ.get("VM_PASSWORD", "")
NOVNC_PORT = int(os.environ.get("NOVNC_PORT", "6080"))

SHARED_DIR = Path(os.environ.get("SHARED_DIR", "/shared"))
TRACKER_CSV = SHARED_DIR / "applications" / "applications_tracker.csv"
RESUMES_SRC_DIR = Path(os.environ.get("RESUMES_SRC_DIR", "/resumes_src"))
FAQ_SRC_FILE = Path(os.environ.get("FAQ_SRC_FILE", "/faq_src/answers.md"))
STATIC_DIR = Path(__file__).resolve().parent / "static"

STALL_THRESHOLD_SECONDS = int(os.environ.get("STALL_THRESHOLD_SECONDS", "120"))

CSV_COLUMNS = [
    "timestamp",
    "platform",
    "apply_type",
    "company",
    "job_title",
    "location",
    "job_url",
    "resume_used",
    "cover_letter_used",
    "status",
    "notes",
]

ACTIVE_STATES = {"running", "planning", "executing", "starting", "in_progress", "created"}
HIL_STATES = {"awaiting_feedback", "awaiting_input", "waiting_for_input"}


def run_noca(args: list[str], timeout: int = 25) -> tuple[int, str, str]:
    cmd = ["docker", "exec", "-i", "noca-operator", "noca-ctl", "noca", *args]
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
        return proc.returncode, proc.stdout, proc.stderr
    except subprocess.TimeoutExpired:
        return 124, "", f"Timed out after {timeout}s running noca {' '.join(args[:3])}"
    except Exception as exc:
        return 1, "", str(exc)


def run_vm_ssh(remote_cmd: str, timeout: int = 12, binary: bool = False) -> tuple[int, bytes | str, str]:
    if not VM_PASSWORD:
        return 1, b"" if binary else "", "VM_PASSWORD not set"
    cmd = [
        "sshpass",
        "-e",
        "ssh",
        "-o",
        "StrictHostKeyChecking=no",
        "-o",
        "UserKnownHostsFile=/dev/null",
        "-o",
        "ConnectTimeout=4",
        "-o",
        "PreferredAuthentications=password",
        "-o",
        "PubkeyAuthentication=no",
        "-p",
        str(VM_SSH_PORT),
        f"{VM_USER}@{VM_HOST}",
        remote_cmd,
    ]
    env = os.environ.copy()
    env["SSHPASS"] = VM_PASSWORD
    try:
        proc = subprocess.run(cmd, capture_output=True, timeout=timeout, env=env)
        if binary:
            return proc.returncode, proc.stdout, proc.stderr.decode("utf-8", "replace")
        return (
            proc.returncode,
            proc.stdout.decode("utf-8", "replace"),
            proc.stderr.decode("utf-8", "replace"),
        )
    except Exception as exc:
        return 1, b"" if binary else "", str(exc)


def ensure_tracker_csv() -> None:
    TRACKER_CSV.parent.mkdir(parents=True, exist_ok=True)
    if not TRACKER_CSV.exists():
        with open(TRACKER_CSV, "w", newline="", encoding="utf-8") as f:
            writer = csv.writer(f)
            writer.writerow(CSV_COLUMNS)


def read_applications() -> tuple[list[dict[str, Any]], dict[str, Any]]:
    ensure_tracker_csv()
    rows: list[dict[str, Any]] = []
    try:
        with open(TRACKER_CSV, "r", newline="", encoding="utf-8", errors="replace") as f:
            reader = csv.DictReader(f)
            for idx, r in enumerate(reader):
                item = {col: (r.get(col) or "").strip() for col in CSV_COLUMNS}
                item["_row_index"] = idx
                rows.append(item)
    except Exception:
        pass

    rows_rev = list(reversed(rows))
    stats = {
        "total": len(rows),
        "submitted": 0,
        "ready_for_review": 0,
        "blocked_needs_human": 0,
        "other": 0,
        "quick_apply": 0,
        "external_apply": 0,
    }
    for r in rows:
        st = r["status"].lower()
        at = r["apply_type"].lower()
        if "submit" in st or st in ("applied", "done", "completed"):
            stats["submitted"] += 1
        elif "review" in st or "pending" in st or "prepared" in st:
            stats["ready_for_review"] += 1
        elif "block" in st or "human" in st or "hil" in st or "fail" in st or "login" in st or "captcha" in st:
            stats["blocked_needs_human"] += 1
        else:
            stats["other"] += 1

        if "quick" in at or "easy" in at:
            stats["quick_apply"] += 1
        elif "ext" in at or "ats" in at or "workday" in at or "greenhouse" in at or "lever" in at:
            stats["external_apply"] += 1

    return rows_rev, stats


class StatePoller:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._wake = threading.Event()
        self._snapshot: dict[str, Any] = {
            "updated_at": None,
            "system": {"operator_up": False, "vm_up": False, "services_state": "unknown"},
            "tasks": [],
            "focus_task": None,
            "hil_alerts": [],
            "hil_history": [],
        }
        # task_id -> (revision, monotonic_ts)
        self._revision_tracker: dict[str, tuple[int, float]] = {}
        self._selected_task_id: str | None = None
        self._screenshot_lock = threading.Lock()
        self._screenshot_bytes: bytes = b""
        self._screenshot_ts: float = 0.0

    def set_selected_task(self, task_id: str | None) -> None:
        with self._lock:
            self._selected_task_id = task_id
        self.trigger_refresh()

    def trigger_refresh(self) -> None:
        self._wake.set()

    def get_overview(self) -> dict[str, Any]:
        apps, app_stats = read_applications()
        with self._lock:
            snap = dict(self._snapshot)
        manifest_path = SHARED_DIR / "documents" / "documents_manifest.json"
        latest_doc_tag = "12182026"
        if manifest_path.is_file():
            try:
                latest_doc_tag = json.loads(manifest_path.read_text(encoding="utf-8")).get("latest_tag") or latest_doc_tag
            except Exception:
                pass
        snap["applications"] = apps
        snap["application_stats"] = app_stats
        snap["config"] = {
            "sandbox": SANDBOX_NAME,
            "vm_name": VM_NAME,
            "novnc_port": NOVNC_PORT,
            "stall_threshold_seconds": STALL_THRESHOLD_SECONDS,
            "latest_doc_tag": latest_doc_tag,
        }
        return snap

    def get_screenshot(self, force: bool = False) -> bytes:
        now = time.monotonic()
        with self._screenshot_lock:
            if not force and self._screenshot_bytes and (now - self._screenshot_ts) < 2.0:
                return self._screenshot_bytes
        rc, data, _ = run_vm_ssh(
            "DISPLAY=:1 XAUTHORITY=/home/ubuntu/.Xauthority maim --format=png --quality=6 2>/dev/null "
            "|| DISPLAY=:1 XAUTHORITY=/home/ubuntu/.Xauthority import -window root png:-",
            timeout=8,
            binary=True,
        )
        if rc == 0 and isinstance(data, bytes) and data.startswith(b"\x89PNG"):
            with self._screenshot_lock:
                self._screenshot_bytes = data
                self._screenshot_ts = time.monotonic()
            return data
        with self._screenshot_lock:
            return self._screenshot_bytes

    def loop(self) -> None:
        while True:
            try:
                self._poll_once()
            except Exception as exc:
                print(f"[poller] warning: {exc}")
            self._wake.wait(timeout=4.0)
            self._wake.clear()

    def _poll_once(self) -> None:
        now_iso = datetime.now(timezone.utc).isoformat()
        op_check = subprocess.run(
            ["docker", "inspect", "-f", "{{.State.Running}}", "noca-operator"],
            capture_output=True,
            text=True,
        )
        vm_check = subprocess.run(
            ["docker", "inspect", "-f", "{{.State.Running}}", "noca-ubuntu-vm"],
            capture_output=True,
            text=True,
        )
        op_up = op_check.stdout.strip() == "true"
        vm_up = vm_check.stdout.strip() == "true"

        system_info: dict[str, Any] = {
            "operator_up": op_up,
            "vm_up": vm_up,
            "services_state": "stopped" if not vm_up else "running",
        }

        tasks: list[dict[str, Any]] = []
        if op_up:
            rc, out, _ = run_noca(["task", "list", SANDBOX_NAME, "--output", "json"], timeout=15)
            if rc == 0 and out.strip():
                try:
                    parsed = json.loads(out)
                    tasks = parsed.get("tasks") or []
                except Exception:
                    tasks = []

        with self._lock:
            preferred_id = self._selected_task_id

        # Pick focus task: 1) active / awaiting_feedback task, 2) user-selected task, 3) newest task
        focus_summary = None
        for t in tasks:
            st = (t.get("state") or "").lower()
            su = (t.get("status") or "").lower()
            if st in HIL_STATES or su in HIL_STATES or st in ACTIVE_STATES or su in ACTIVE_STATES:
                focus_summary = t
                break
        if focus_summary is None and preferred_id:
            for t in tasks:
                if t.get("task_id") == preferred_id:
                    focus_summary = t
                    break
        if focus_summary is None and tasks:
            focus_summary = tasks[0]

        focus_detail: dict[str, Any] | None = None
        hil_alerts: list[dict[str, Any]] = []
        hil_history: list[dict[str, Any]] = []

        if op_up and focus_summary:
            tid = focus_summary["task_id"]
            rc, out, _ = run_noca(
                ["task", "status", SANDBOX_NAME, "--task-id", tid, "--output", "json"],
                timeout=18,
            )
            if rc == 0 and out.strip():
                try:
                    focus_detail = self._enrich_task_detail(json.loads(out))
                except Exception as exc:
                    print(f"[poller] parse status error: {exc}")

        if focus_detail:
            hil_alerts = focus_detail.get("pending_hil", [])
            hil_history = focus_detail.get("hil_history", [])

        new_snap = {
            "updated_at": now_iso,
            "system": system_info,
            "tasks": tasks,
            "focus_task": focus_detail,
            "hil_alerts": hil_alerts,
            "hil_history": hil_history,
        }
        with self._lock:
            self._snapshot = new_snap

    def _enrich_task_detail(self, raw: dict[str, Any]) -> dict[str, Any]:
        tid = raw.get("task_id", "")
        state = (raw.get("state") or "").lower()
        status = (raw.get("status") or "").lower()
        rev = int(raw.get("revision") or 0)
        now_m = time.monotonic()

        prev = self._revision_tracker.get(tid)
        if prev is None or prev[0] != rev:
            self._revision_tracker[tid] = (rev, now_m)
            age_sec = 0
        else:
            age_sec = int(now_m - prev[1])

        is_running = (state in ACTIVE_STATES or status in ACTIVE_STATES) and state not in HIL_STATES and status not in HIL_STATES
        is_awaiting_hil = state in HIL_STATES or status in HIL_STATES
        is_stalled = is_running and age_sec >= STALL_THRESHOLD_SECONDS

        # Merge plan.steps descriptions with live steps[] statuses
        step_status_map: dict[str, str] = {}
        for s in raw.get("steps") or []:
            sid = s.get("step_id") or s.get("id")
            if sid:
                step_status_map[sid] = s.get("status") or "unknown"

        plan_obj = raw.get("plan")
        plan_steps = plan_obj.get("steps", []) if isinstance(plan_obj, dict) else []
        merged_steps: list[dict[str, Any]] = []
        seen_ids: set[str] = set()
        for ps in plan_steps:
            sid = ps.get("id") or ""
            seen_ids.add(sid)
            merged_steps.append(
                {
                    "id": sid,
                    "description": ps.get("description") or "",
                    "profile": ps.get("profile") or "",
                    "skills": ps.get("skills") or [],
                    "status": step_status_map.get(sid, "pending"),
                }
            )
        for sid, st in step_status_map.items():
            if sid not in seen_ids:
                merged_steps.append(
                    {"id": sid, "description": "", "profile": "", "skills": [], "status": st}
                )

        pending_hil: list[dict[str, Any]] = []
        hil_history: list[dict[str, Any]] = []
        for req in raw.get("requests") or []:
            kind = req.get("kind") or ""
            rstatus = (req.get("status") or "").lower()
            payload = req.get("payload") or {}
            req_id = req.get("id") or req.get("request_id") or payload.get("request_id") or ""
            item = {
                "task_id": tid,
                "request_id": req_id,
                "kind": kind,
                "status": rstatus,
                "question": payload.get("question") or "",
                "approvals": payload.get("approvals") or [],
                "response": req.get("response"),
            }
            if kind == "input":
                hil_history.append(item)
                if rstatus == "pending":
                    pending_hil.append(item)

        if is_stalled:
            pending_hil.append(
                {
                    "task_id": tid,
                    "request_id": "__stalled__",
                    "kind": "stalled",
                    "status": "pending",
                    "question": (
                        f"Task '{tid}' has been running without a state revision change for {age_sec}s. "
                        "Inspect the live desktop preview to check if an external ATS page hung, "
                        "or inject a steering/replan message below."
                    ),
                    "approvals": [],
                    "response": None,
                }
            )

        final_obj = raw.get("final")
        conclusion = final_obj.get("conclusion") if isinstance(final_obj, dict) else None

        return {
            "task_id": tid,
            "state": raw.get("state"),
            "status": raw.get("status"),
            "revision": rev,
            "used_requests": raw.get("used_requests", 0),
            "query": raw.get("original_query") or raw.get("query") or "",
            "is_running": is_running,
            "is_awaiting_hil": is_awaiting_hil,
            "is_stalled": is_stalled,
            "seconds_since_last_revision": age_sec,
            "merged_steps": merged_steps,
            "pending_hil": pending_hil,
            "hil_history": list(reversed(hil_history)),
            "conclusion": conclusion,
        }


POLLER = StatePoller()


def sync_latest_documents() -> str:
    docs_dir = SHARED_DIR / "documents"
    docs_dir.mkdir(parents=True, exist_ok=True)
    patterns = {
        "resume_ind": (re.compile(r"^Jose Alberto Tupayachi Silva - Resume-(\d{8})_ind\.pdf$"), "Jose_Alberto_Tupayachi_Silva_Resume_ind.pdf"),
        "cover_en": (re.compile(r"^Jose Alberto Tupayachi Silva - Cover Letter-(\d{8})_EN\.pdf$"), "Jose_Alberto_Tupayachi_Silva_Cover_Letter_EN.pdf"),
        "resume_teaching": (re.compile(r"^Jose Alberto Tupayachi Silva - Resume-(\d{8})_Teaching\.pdf$"), "Jose_Alberto_Tupayachi_Silva_Resume_Teaching.pdf"),
        "cover_en_teaching": (re.compile(r"^Jose Alberto Tupayachi Silva - Cover Letter-(\d{8})_EN_Teaching\.pdf$"), "Jose_Alberto_Tupayachi_Silva_Cover_Letter_EN_Teaching.pdf"),
        "resume_es": (re.compile(r"^Jose Alberto Tupayachi Silva - Resume-(\d{8})_ES\.pdf$"), "Jose_Alberto_Tupayachi_Silva_Resume_ES.pdf"),
        "cover_es": (re.compile(r"^Jose Alberto Tupayachi Silva - Cover Letter-(\d{8})_ES\.pdf$"), "Jose_Alberto_Tupayachi_Silva_Cover_Letter_ES.pdf"),
        "references": (re.compile(r"^Jose Alberto Tupayachi Silva - References-(\d{8})\.pdf$"), "Jose_Alberto_Tupayachi_Silva_References.pdf"),
    }
    best: dict[str, tuple[datetime, str, Path]] = {}
    if RESUMES_SRC_DIR.is_dir():
        for entry in RESUMES_SRC_DIR.iterdir():
            if not entry.is_file():
                continue
            for key, (rx, _) in patterns.items():
                m = rx.match(entry.name)
                if not m:
                    continue
                tag = m.group(1)
                try:
                    dt = datetime.strptime(tag, "%m%d%Y")
                except ValueError:
                    continue
                prev = best.get(key)
                if prev is None or (dt, entry.stat().st_mtime) > (prev[0], prev[2].stat().st_mtime):
                    best[key] = (dt, tag, entry)

        tp_src = RESUMES_SRC_DIR / "Jose_Tupayachi_Teaching_Philosophy-2.pdf"
        keep_names = {info[2].name for info in best.values()} | {alias for _, alias in patterns.values()}
        if tp_src.is_file():
            keep_names.update({"Jose_Tupayachi_Teaching_Philosophy-2.pdf", "Jose_Alberto_Tupayachi_Silva_Teaching_Philosophy.pdf"})
        for existing in docs_dir.glob("*.pdf"):
            if existing.name not in keep_names:
                existing.unlink()

        docs_map: dict[str, dict[str, str]] = {}
        for key, (_, tag, src_path) in sorted(best.items()):
            alias = patterns[key][1]
            data = src_path.read_bytes()
            (docs_dir / src_path.name).write_bytes(data)
            (docs_dir / alias).write_bytes(data)
            docs_map[key] = {
                "tag": tag,
                "tagged_filename": src_path.name,
                "vm_tagged_path": f"/home/ubuntu/Job_Documents/documents/{src_path.name}",
                "vm_alias_path": f"/home/ubuntu/Job_Documents/documents/{alias}",
            }
        if tp_src.is_file():
            tp_bytes = tp_src.read_bytes()
            (docs_dir / "Jose_Tupayachi_Teaching_Philosophy-2.pdf").write_bytes(tp_bytes)
            (docs_dir / "Jose_Alberto_Tupayachi_Silva_Teaching_Philosophy.pdf").write_bytes(tp_bytes)

        latest_tag = best["resume_ind"][1] if "resume_ind" in best else "12182026"
        manifest = {
            "synced_at": datetime.now().isoformat(timespec="seconds"),
            "latest_tag": latest_tag,
            "documents": docs_map,
        }
        (docs_dir / "documents_manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    else:
        latest_tag = "12182026"

    if FAQ_SRC_FILE.is_file():
        (docs_dir / "faq_answers.md").write_bytes(FAQ_SRC_FILE.read_bytes())
    return latest_tag


PLATFORM_LABELS = {
    "linkedin": "LinkedIn",
    "indeed": "Indeed",
    "glassdoor": "Glassdoor",
    "ripplematch": "RippleMatch",
}


def parse_target_pages(pages: str | None) -> list[str]:
    raw = (pages or "all").strip().lower()
    if raw in ("all", "all4"):
        return ["linkedin", "indeed", "glassdoor", "ripplematch"]
    if raw in ("both", "li+in"):
        return ["linkedin", "indeed"]
    aliases = {
        "li": "linkedin",
        "linkedin": "linkedin",
        "in": "indeed",
        "indeed": "indeed",
        "gd": "glassdoor",
        "glassdoor": "glassdoor",
        "rm": "ripplematch",
        "ripplematch": "ripplematch",
    }
    keys: list[str] = []
    for tok in raw.replace("+", ",").split(","):
        tok = tok.strip()
        k = aliases.get(tok)
        if k and k not in keys:
            keys.append(k)
    return keys or ["linkedin", "indeed", "glassdoor", "ripplematch"]


def build_campaign_goal(
    mode: str,
    query: str,
    url: str,
    count: int | None,
    auto_submit: bool,
    pages: str = "all",
    track: str = "industry",
    latest_tag: str = "12182026",
) -> str:
    auto_str = "true" if auto_submit else "false"
    tr = (track or "industry").lower()
    fresh_upload_clause = (
        "FRESH-FILE UPLOAD RULE (MANDATORY ON ALL PAGES): On LinkedIn, Indeed, Glassdoor, RippleMatch, "
        "and every External ATS portal, ALWAYS click 'Upload resume' / 'Upload new file' / 'Replace' and upload "
        "the fresh local PDF files directly from /home/ubuntu/Job_Documents/documents/ — NEVER select, keep, "
        "or reuse any previously saved/cached resume or cover letter stored on the website! "
    )
    if tr == "teaching":
        track_clause = (
            f"RESUME_TRACK=teaching: Upload fresh TEACHING / FACULTY resume 'Jose Alberto Tupayachi Silva - Resume-{latest_tag}_Teaching.pdf' "
            f"and Teaching English cover letter 'Jose Alberto Tupayachi Silva - Cover Letter-{latest_tag}_EN_Teaching.pdf' "
            "(plus 'Jose_Tupayachi_Teaching_Philosophy-2.pdf' if requested). "
        )
    elif tr == "spanish":
        track_clause = (
            f"RESUME_TRACK=spanish: Upload fresh SPANISH INDUSTRY resume 'Jose Alberto Tupayachi Silva - Resume-{latest_tag}_ES.pdf' "
            f"and the SPANISH cover letter ('_ES' means Spanish) 'Jose Alberto Tupayachi Silva - Cover Letter-{latest_tag}_ES.pdf'. "
        )
    elif tr == "auto":
        track_clause = (
            f"RESUME_TRACK=auto: Remember '_ind' = INDUSTRY, '_Teaching' = TEACHING/FACULTY, and '_ES' = SPANISH (including '_ES' Spanish cover letter). "
            f"Upload fresh 'Jose Alberto Tupayachi Silva - Resume-{latest_tag}_ind.pdf' + 'Cover Letter-{latest_tag}_EN.pdf' for English industry/engineering roles; "
            f"'Resume-{latest_tag}_Teaching.pdf' + 'Cover Letter-{latest_tag}_EN_Teaching.pdf' ONLY for university faculty/professor/lecturer/teaching roles; "
            f"and 'Resume-{latest_tag}_ES.pdf' + Spanish 'Cover Letter-{latest_tag}_ES.pdf' for Spanish roles. "
        )
    else:
        track_clause = (
            f"RESUME_TRACK=industry: Remember '_ind' = INDUSTRY (NEVER upload '_Teaching' on industry jobs!) and '_ES' cover letter = SPANISH cover letter. "
            f"Upload fresh 'Jose Alberto Tupayachi Silva - Resume-{latest_tag}_ind.pdf' and "
            f"'Jose Alberto Tupayachi Silva - Cover Letter-{latest_tag}_EN.pdf' for English postings, "
            f"or fresh 'Jose Alberto Tupayachi Silva - Resume-{latest_tag}_ES.pdf' and Spanish "
            f"'Jose Alberto Tupayachi Silva - Cover Letter-{latest_tag}_ES.pdf' on hand for Spanish postings. "
        )
    doc_clause = (
        f"Read /home/ubuntu/Job_Documents/documents/documents_manifest.json, candidate_profile.yaml, "
        f"and faq_answers.md first (latest date tag={latest_tag}). {fresh_upload_clause}{track_clause}"
    )
    if mode == "url" and url:
        return (
            "Use the job-applier skill. STEP 0 (MANDATORY): Reuse the persistent Chrome session (never sign out or clear cookies); "
            "verify Chrome is signed in first and pause via HIL if logged out. "
            f"{doc_clause}"
            f"Open {url} in Google Chrome, complete Quick/Easy Apply or External ATS Apply uploading fresh local files (never saved portal files), "
            f"and log the outcome to /home/ubuntu/Job_Documents/applications/applications_tracker.csv. AUTO_SUBMIT={auto_str}. "
            "Never bypass/solve any CAPTCHA/anti-bot/login/2FA challenge—pause for human help via Web Desktop (:6080)."
        )
    page_keys = parse_target_pages(pages)
    page_labels = [PLATFORM_LABELS[k] for k in page_keys]
    pages_display = ", ".join(page_labels)
    quota = ""
    if count and count > 0:
        total = count * len(page_keys)
        breakdown = " AND ".join(f"{count} applications on {lbl}" for lbl in page_labels)
        quota = (
            f"TARGET_PAGES=[{pages_display}], APPS_PER_PAGE={count} (TOTAL={total}): "
            f"complete and {'submit' if auto_submit else 'prepare'} exactly {breakdown} "
            f"({total} total across Quick/Easy Apply and External ATS redirects; "
            f"skip duplicates already in applications_tracker.csv). "
        )
    return (
        "Use the job-applier skill. STEP 0 (MANDATORY): Reuse the persistent Chrome session (never sign out or clear cookies); "
        f"verify Chrome is signed into the target page(s) ({pages_display}) before searching, and pause immediately via HIL if logged out. "
        f"{doc_clause}"
        f"Campaign objective: {query}. {quota}AUTO_SUBMIT={auto_str}. "
        "Never bypass/solve any CAPTCHA/anti-bot/login/2FA challenge—pause for human help via Web Desktop (:6080). "
        "Log every application to /home/ubuntu/Job_Documents/applications/applications_tracker.csv."
    )


class DashboardHandler(BaseHTTPRequestHandler):
    def log_message(self, fmt: str, *args: Any) -> None:
        return

    def _send_json(self, payload: Any, status: int = 200) -> None:
        body = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _read_json(self) -> dict[str, Any]:
        length = int(self.headers.get("Content-Length") or "0")
        if length <= 0:
            return {}
        raw = self.rfile.read(length)
        return json.loads(raw.decode("utf-8"))

    def do_HEAD(self) -> None:
        self.send_response(HTTPStatus.OK)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.end_headers()

    def do_GET(self) -> None:
        parsed = urlparse(self.path)
        path = parsed.path
        qs = parse_qs(parsed.query)

        if path in ("/", "/index.html"):
            html = (STATIC_DIR / "index.html").read_bytes()
            self.send_response(HTTPStatus.OK)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(html)))
            self.end_headers()
            self.wfile.write(html)
            return

        if path == "/api/overview":
            if "task_id" in qs and qs["task_id"]:
                POLLER.set_selected_task(qs["task_id"][0])
            self._send_json(POLLER.get_overview())
            return

        if path == "/api/screenshot.png":
            force = qs.get("force", ["0"])[0] == "1"
            img = POLLER.get_screenshot(force=force)
            if not img:
                self.send_response(HTTPStatus.SERVICE_UNAVAILABLE)
                self.end_headers()
                return
            self.send_response(HTTPStatus.OK)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(img)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(img)
            return

        if path == "/api/applications/export.csv":
            ensure_tracker_csv()
            data = TRACKER_CSV.read_bytes()
            self.send_response(HTTPStatus.OK)
            self.send_header("Content-Type", "text/csv; charset=utf-8")
            self.send_header("Content-Disposition", 'attachment; filename="applications_tracker.csv"')
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return

        if path.startswith("/api/task/") and path.endswith("/events"):
            tid = path.split("/")[3]
            if not re.match(r"^[A-Za-z0-9._-]+$", tid):
                self._send_json({"ok": False, "error": "Invalid task_id"}, 400)
                return
            rc, out, err = run_noca(
                ["task", "events", SANDBOX_NAME, "--task-id", tid, "--limit", "35", "--output", "json"],
                timeout=18,
            )
            if rc != 0:
                self._send_json({"ok": False, "error": err or out}, 500)
                return
            try:
                self._send_json({"ok": True, **json.loads(out)})
            except Exception:
                self._send_json({"ok": True, "events": [], "raw": out})
            return

        self.send_response(HTTPStatus.NOT_FOUND)
        self.end_headers()

    def do_POST(self) -> None:
        parsed = urlparse(self.path)
        path = parsed.path
        try:
            body = self._read_json()
        except Exception as exc:
            self._send_json({"ok": False, "error": f"Invalid JSON: {exc}"}, 400)
            return

        if path == "/api/select-task":
            POLLER.set_selected_task(body.get("task_id") or None)
            self._send_json({"ok": True})
            return

        if path == "/api/hil/respond":
            tid = (body.get("task_id") or "").strip()
            rid = (body.get("request_id") or "").strip()
            decision = (body.get("decision") or "").strip()
            message = (body.get("message") or "").strip()
            if not tid or not rid:
                self._send_json({"ok": False, "error": "task_id and request_id are required"}, 400)
                return
            args = ["task", "respond", SANDBOX_NAME, "--task-id", tid, "--request-id", rid]
            if decision in ("approve", "deny"):
                args.extend(["--decision", decision])
            elif message:
                args.extend(["--message", message])
            else:
                self._send_json({"ok": False, "error": "Provide either decision (approve/deny) or message"}, 400)
                return
            rc, out, err = run_noca(args, timeout=25)
            POLLER.trigger_refresh()
            if rc != 0:
                self._send_json({"ok": False, "error": (err or out).strip()}, 500)
                return
            self._send_json({"ok": True, "output": out.strip()})
            return

        if path == "/api/task/inject":
            tid = (body.get("task_id") or "").strip()
            message = (body.get("message") or "").strip()
            if not tid or not message:
                self._send_json({"ok": False, "error": "task_id and message are required"}, 400)
                return
            rc, out, err = run_noca(
                ["task", "inject", SANDBOX_NAME, "--task-id", tid, "--message", message],
                timeout=25,
            )
            POLLER.trigger_refresh()
            if rc != 0:
                self._send_json({"ok": False, "error": (err or out).strip()}, 500)
                return
            self._send_json({"ok": True, "output": out.strip()})
            return

        if path == "/api/task/control":
            action = (body.get("action") or "").strip()
            tid = (body.get("task_id") or "").strip()
            if action == "open_login":
                rc, _, err = run_vm_ssh(
                    "DISPLAY=:1 XAUTHORITY=/home/ubuntu/.Xauthority nohup /usr/bin/google-chrome-stable "
                    "--user-data-dir=/home/ubuntu/.noca-browsers/profile/default --no-first-run "
                    "--password-store=basic https://www.linkedin.com/login https://secure.indeed.com/auth "
                    "https://www.glassdoor.com/profile/login_input.htm https://app.ripplematch.com/login "
                    ">/tmp/chrome-login.log 2>&1 & sleep 1",
                    timeout=10,
                )
                if rc != 0:
                    self._send_json({"ok": False, "error": err.strip()}, 500)
                    return
                self._send_json({"ok": True, "output": "Opened LinkedIn, Indeed, Glassdoor & RippleMatch sign-in tabs on Ubuntu desktop."})
                return

            if not tid:
                self._send_json({"ok": False, "error": "task_id is required"}, 400)
                return

            if action == "stop":
                rc, out, err = run_noca(["task", "stop", SANDBOX_NAME, "--task-id", tid], timeout=25)
            elif action == "pause":
                rc, out, err = run_noca(["task", "pause", SANDBOX_NAME, "--task-id", tid], timeout=25)
            elif action == "resume":
                rc, out, err = run_noca(["task", "start", SANDBOX_NAME, "--task-id", tid], timeout=25)
            else:
                self._send_json({"ok": False, "error": f"Unknown action '{action}'"}, 400)
                return
            POLLER.trigger_refresh()
            if rc != 0:
                self._send_json({"ok": False, "error": (err or out).strip()}, 500)
                return
            self._send_json({"ok": True, "output": out.strip()})
            return

        if path == "/api/campaign/start":
            mode = (body.get("mode") or "query").strip()
            query = (body.get("query") or "").strip()
            url = (body.get("url") or "").strip()
            pages = (body.get("pages") or "all").strip().lower()
            track = (body.get("track") or "industry").strip().lower()
            auto_submit = bool(body.get("auto_submit", False))
            raw_count = body.get("count")
            count = int(raw_count) if raw_count not in (None, "", 0, "0") else None
            if mode == "url" and not url:
                self._send_json({"ok": False, "error": "Job URL is required"}, 400)
                return
            if mode != "url" and not query:
                self._send_json({"ok": False, "error": "Search query is required"}, 400)
                return
            latest_tag = sync_latest_documents()
            tid = f"apply-{datetime.now().strftime('%Y%m%d-%H%M%S')}"
            goal = build_campaign_goal(mode, query, url, count, auto_submit, pages=pages, track=track, latest_tag=latest_tag)
            rc, out, err = run_noca(
                ["task", "start", SANDBOX_NAME, "--approve-tools", "--task-id", tid, "--query", goal],
                timeout=30,
            )
            POLLER.set_selected_task(tid)
            if rc != 0:
                self._send_json({"ok": False, "error": (err or out).strip()}, 500)
                return
            self._send_json({"ok": True, "task_id": tid, "latest_tag": latest_tag, "output": out.strip()})
            return

        if path == "/api/applications/update":
            ensure_tracker_csv()
            row_index = body.get("row_index")
            new_status = (body.get("status") or "").strip()
            new_notes = body.get("notes")
            with open(TRACKER_CSV, "r", newline="", encoding="utf-8", errors="replace") as f:
                all_rows = list(csv.DictReader(f))
            if row_index is None or not (0 <= int(row_index) < len(all_rows)):
                self._send_json({"ok": False, "error": "Invalid row_index"}, 400)
                return
            idx = int(row_index)
            if new_status:
                all_rows[idx]["status"] = new_status
            if new_notes is not None:
                all_rows[idx]["notes"] = str(new_notes).strip()
            buf = io.StringIO()
            writer = csv.DictWriter(buf, fieldnames=CSV_COLUMNS, extrasaction="ignore")
            writer.writeheader()
            for r in all_rows:
                writer.writerow({c: r.get(c, "") for c in CSV_COLUMNS})
            TRACKER_CSV.write_text(buf.getvalue(), encoding="utf-8")
            self._send_json({"ok": True})
            return

        self.send_response(HTTPStatus.NOT_FOUND)
        self.end_headers()


def main() -> None:
    ensure_tracker_csv()
    t = threading.Thread(target=POLLER.loop, daemon=True)
    t.start()
    server = ThreadingHTTPServer(("0.0.0.0", PORT), DashboardHandler)
    print(f"[noca-dashboard] Listening on http://0.0.0.0:{PORT}")
    server.serve_forever()


if __name__ == "__main__":
    main()
