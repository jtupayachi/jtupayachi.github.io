#!/usr/bin/env bash
# Launch a NOCA job application task across LinkedIn, Indeed, Glassdoor, and RippleMatch
# (Quick/Easy Apply + External ATS Apply), ALWAYS uploading fresh local MMDDYYYY-tagged PDFs
# (_ind Industry + _EN, _Teaching + _EN_Teaching, or Spanish _ES resume + _ES Spanish cover letter)
# rather than reusing previously saved portal files.
#
# Examples:
#   # 5 applications PER PAGE across ALL 4 pages (5 LinkedIn + 5 Indeed + 5 Glassdoor + 5 RippleMatch = 20 total):
#   ./noca-apply.sh --pages all --count 5 --auto-submit \
#     --query "Search for 'AI Engineer' or 'Machine Learning Engineer' (Remote or United States, past week)"
#
#   # 5 applications PER PAGE on LinkedIn + Indeed (10 total):
#   ./noca-apply.sh --pages linkedin,indeed --count 5 --auto-submit \
#     --query "Search for 'AI Engineer' or 'Machine Learning Engineer' (Remote or United States, past week)"
#
#   # 5 applications on Glassdoor + RippleMatch (10 total):
#   ./noca-apply.sh --pages glassdoor,ripplematch --count 5 --auto-submit \
#     --query "Search for 'AI Engineer' or 'Data & ML Engineer' (Remote or United States)"
#
#   # Open LinkedIn, Indeed, Glassdoor & RippleMatch sign-in tabs once on the Ubuntu desktop:
#   ./noca-apply.sh --open-login
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
set -a
. "$ROOT/.env"
set +a

JOB_URL=""
CUSTOM_QUERY=""
MAX_APPS_PER_PAGE=""
PAGES="all"
TRACK="industry"
AUTO_SUBMIT="false"
OPEN_LOGIN="false"
APPROVE_TOOLS_FLAG="--approve-tools"
TASK_ID="apply-$(date +%Y%m%d-%H%M%S)"

usage() {
  cat <<EOF
Usage:
  ./noca-apply.sh --query "<search criteria>" [--pages all|both|linkedin,indeed,glassdoor,ripplematch] [--track industry|teaching|spanish|auto] [--count <N>] [--auto-submit]
  ./noca-apply.sh --url <job-posting-url> [--track industry|teaching|spanish|auto] [--auto-submit]
  ./noca-apply.sh --open-login
  ./noca-apply.sh --stop

Options:
  --query <text>              Job search & application instructions
  --pages <targets>           Target job pages:
                                'all' (LinkedIn + Indeed + Glassdoor + RippleMatch; default)
                                'both' (LinkedIn + Indeed)
                                or any comma/plus-separated subset of: linkedin, indeed, glassdoor, ripplematch
  --track <track>             Document track:
                                'industry' (_ind resume + _EN cover letter, Spanish _ES on hand; default)
                                'teaching' (_Teaching resume + _EN_Teaching cover letter + Teaching Philosophy)
                                'spanish'  (_ES Spanish resume + _ES Spanish cover letter)
                                'auto'     (auto-pick _ind, _Teaching, or _ES per posting)
  -n, --count <N>             Applications to complete PER SELECTED PAGE (e.g. --pages all --count 5 => 5x4 = 20 total)
  --url <url>                 Direct LinkedIn, Indeed, Glassdoor, RippleMatch, or external ATS job URL to apply to
  --auto-submit               Automatically click final Submit once fresh files & all fields validate cleanly
  --open-login                Open LinkedIn, Indeed, Glassdoor & RippleMatch sign-in tabs in NOCA's persistent Chrome profile
  --stop                      Stop any currently running NOCA job-application task immediately
  --require-tool-approvals    Require manual approval before each browser/desktop/terminal action
  --task-id <id>              Custom NOCA task ID (default: ${TASK_ID})
EOF
  exit 1
}

while [ $# -gt 0 ]; do
  case "$1" in
    --url) JOB_URL="$2"; shift 2 ;;
    --query) CUSTOM_QUERY="$2"; shift 2 ;;
    --pages|--platforms) PAGES="$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')"; shift 2 ;;
    --track) TRACK="$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')"; shift 2 ;;
    -n|--count|--max-apps) MAX_APPS_PER_PAGE="$2"; shift 2 ;;
    --auto-submit) AUTO_SUBMIT="true"; shift ;;
    --open-login|--login-setup) OPEN_LOGIN="true"; shift ;;
    --stop) exec "$ROOT/noca-stop.sh" ;;
    --require-tool-approvals) APPROVE_TOOLS_FLAG=""; shift ;;
    --task-id) TASK_ID="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "Unknown argument: $1" >&2; usage ;;
  esac
done

if [ "$OPEN_LOGIN" = "true" ]; then
  echo "Opening LinkedIn, Indeed, Glassdoor, and RippleMatch in NOCA's persistent Chrome profile on Ubuntu desktop (:1)..."
  docker exec -e PASS="${VM_PASSWORD}" noca-operator python3 -c '
import os, pty, select
cmd = (
    "DISPLAY=:1 XAUTHORITY=/home/ubuntu/.Xauthority nohup /usr/bin/google-chrome-stable "
    "--user-data-dir=/home/ubuntu/.noca-browsers/profile/default --no-first-run --password-store=basic "
    "https://www.linkedin.com/login https://secure.indeed.com/auth "
    "https://www.glassdoor.com/profile/login_input.htm https://app.ripplematch.com/login "
    ">/tmp/chrome-login.log 2>&1 & sleep 1; echo OPENED_OK"
)
pid, fd = pty.fork()
if pid == 0:
    os.execvp("ssh", ["ssh", "-o", "StrictHostKeyChecking=no", "-o", "PreferredAuthentications=password", "-o", "PubkeyAuthentication=no", "-p", "2222", "ubuntu@172.30.0.10", cmd])
out = b""
sent = False
while True:
    r, _, _ = select.select([fd], [], [], 10)
    if not r: break
    try:
        c = os.read(fd, 4096)
        if not c: break
        out += c
        if not sent and b"assword:" in out:
            os.write(fd, (os.environ["PASS"] + "\n").encode())
            sent = True
    except OSError:
        break
'
  echo "LinkedIn, Indeed, Glassdoor & RippleMatch login tabs are now open on the Ubuntu desktop! Sign in once via Web Desktop (http://localhost:6080/) (keep 'Remember me' checked), then launch your campaign from ./noca-apply.sh or http://localhost:8095/."
  exit 0
fi

if [ -z "$JOB_URL" ] && [ -z "$CUSTOM_QUERY" ]; then
  usage
fi

if [ -n "$MAX_APPS_PER_PAGE" ] && ! [[ "$MAX_APPS_PER_PAGE" =~ ^[1-9][0-9]*$ ]]; then
  echo "ERROR: --count must be a positive integer (got: '$MAX_APPS_PER_PAGE')" >&2
  exit 1
fi

# Normalize --pages into canonical comma-separated keys & display labels via Python
PARSED_PAGES="$(python3 - "$PAGES" <<'PY'
import sys
raw = sys.argv[1].strip().lower()
aliases = {
    "li": "linkedin", "linkedin": "linkedin",
    "in": "indeed", "indeed": "indeed",
    "gd": "glassdoor", "glassdoor": "glassdoor",
    "rm": "ripplematch", "ripplematch": "ripplematch",
}
labels = {
    "linkedin": "LinkedIn",
    "indeed": "Indeed",
    "glassdoor": "Glassdoor",
    "ripplematch": "RippleMatch",
}
if raw in ("all", "all4"):
    keys = ["linkedin", "indeed", "glassdoor", "ripplematch"]
elif raw in ("both", "li+in"):
    keys = ["linkedin", "indeed"]
else:
    keys = []
    for tok in raw.replace("+", ",").split(","):
        tok = tok.strip()
        if not tok:
            continue
        if tok not in aliases:
            sys.exit(f"INVALID:{tok}")
        k = aliases[tok]
        if k not in keys:
            keys.append(k)
if not keys:
    sys.exit("INVALID:empty")
print("|".join([",".join(keys), ", ".join(labels[k] for k in keys), str(len(keys))]))
PY
)" || {
  echo "ERROR: --pages must be 'all', 'both', or a comma-separated list of linkedin,indeed,glassdoor,ripplematch (got: '$PAGES')" >&2
  exit 1
}

IFS='|' read -r PAGES_KEYS PAGES_LABELS PAGES_COUNT <<< "$PARSED_PAGES"

case "$TRACK" in
  industry|ind) TRACK="industry" ;;
  teaching|teach|academic|faculty) TRACK="teaching" ;;
  spanish|es) TRACK="spanish" ;;
  auto) TRACK="auto" ;;
  *) echo "ERROR: --track must be 'industry', 'teaching', 'spanish', or 'auto' (got: '$TRACK')" >&2; exit 1 ;;
esac

# Chronologically sync latest MMDDYYYY-tagged Industry (_ind/_EN), Teaching (_Teaching/_EN_Teaching), & Spanish (_ES) PDFs
SYNC_JSON="$(python3 "$ROOT/scripts/sync_documents.py")"
LATEST_TAG="$(printf '%s' "$SYNC_JSON" | python3 -c 'import sys,json; print(json.load(sys.stdin).get("latest_tag") or "12182026")')"
echo "Synced latest dated job documents (TAG=${LATEST_TAG}): Industry (_ind/_EN), Teaching (_Teaching/_EN_Teaching), Spanish (_ES resume + _ES Spanish cover letter), References."

QUOTA_CLAUSE=""
if [ -n "$MAX_APPS_PER_PAGE" ]; then
  TOTAL_APPS=$((MAX_APPS_PER_PAGE * PAGES_COUNT))
  PER_PAGE_BREAKDOWN="$(python3 - "$PAGES_KEYS" "$MAX_APPS_PER_PAGE" <<'PY'
import sys
labels = {"linkedin": "LinkedIn", "indeed": "Indeed", "glassdoor": "Glassdoor", "ripplematch": "RippleMatch"}
keys = sys.argv[1].split(",")
n = sys.argv[2]
print(" AND ".join(f"{n} applications on {labels[k]}" for k in keys))
PY
)"
  QUOTA_CLAUSE="TARGET_PAGES=[${PAGES_LABELS}], APPS_PER_PAGE=${MAX_APPS_PER_PAGE} (TOTAL=${TOTAL_APPS}): complete exactly ${PER_PAGE_BREAKDOWN} (${TOTAL_APPS} total across Quick/Easy Apply and External ATS redirects; skip duplicates already in applications_tracker.csv)."
fi

FRESH_UPLOAD_CLAUSE="FRESH-FILE UPLOAD RULE (MANDATORY ON ALL PAGES): On LinkedIn, Indeed, Glassdoor, RippleMatch, and every External ATS portal, ALWAYS click 'Upload resume' / 'Upload new file' / 'Replace' and upload the fresh local PDF files directly from /home/ubuntu/Job_Documents/documents/ — NEVER select, keep, or reuse any previously saved/cached resume or cover letter stored on the website!"

if [ "$TRACK" = "teaching" ]; then
  TRACK_CLAUSE="RESUME_TRACK=teaching: Upload the fresh TEACHING / FACULTY resume 'Jose Alberto Tupayachi Silva - Resume-${LATEST_TAG}_Teaching.pdf' and Teaching English cover letter 'Jose Alberto Tupayachi Silva - Cover Letter-${LATEST_TAG}_EN_Teaching.pdf' (plus 'Jose_Tupayachi_Teaching_Philosophy-2.pdf' if Teaching Philosophy is requested)."
elif [ "$TRACK" = "spanish" ]; then
  TRACK_CLAUSE="RESUME_TRACK=spanish: Upload the fresh SPANISH INDUSTRY resume 'Jose Alberto Tupayachi Silva - Resume-${LATEST_TAG}_ES.pdf' and the SPANISH cover letter ('_ES' means Spanish) 'Jose Alberto Tupayachi Silva - Cover Letter-${LATEST_TAG}_ES.pdf'."
elif [ "$TRACK" = "auto" ]; then
  TRACK_CLAUSE="RESUME_TRACK=auto: Remember '_ind' = INDUSTRY, '_Teaching' = TEACHING/FACULTY, and '_ES' = SPANISH (including '_ES' Spanish cover letter). Upload fresh 'Jose Alberto Tupayachi Silva - Resume-${LATEST_TAG}_ind.pdf' + 'Cover Letter-${LATEST_TAG}_EN.pdf' for English industry/engineering postings; 'Resume-${LATEST_TAG}_Teaching.pdf' + 'Cover Letter-${LATEST_TAG}_EN_Teaching.pdf' ONLY for university faculty/professor/lecturer/teaching postings; and 'Resume-${LATEST_TAG}_ES.pdf' + Spanish 'Cover Letter-${LATEST_TAG}_ES.pdf' for Spanish postings."
else
  TRACK_CLAUSE="RESUME_TRACK=industry: Remember '_ind' = INDUSTRY (NEVER upload '_Teaching' on industry jobs!) and '_ES' cover letter = SPANISH cover letter. Upload fresh 'Jose Alberto Tupayachi Silva - Resume-${LATEST_TAG}_ind.pdf' and 'Jose Alberto Tupayachi Silva - Cover Letter-${LATEST_TAG}_EN.pdf' for English postings, or fresh 'Jose Alberto Tupayachi Silva - Resume-${LATEST_TAG}_ES.pdf' and Spanish 'Jose Alberto Tupayachi Silva - Cover Letter-${LATEST_TAG}_ES.pdf' on hand if a posting is in Spanish."
fi

DOC_CLAUSE="Read /home/ubuntu/Job_Documents/documents/documents_manifest.json, candidate_profile.yaml, and faq_answers.md first (latest tag=${LATEST_TAG}). ${FRESH_UPLOAD_CLAUSE} ${TRACK_CLAUSE}"

if [ -n "$JOB_URL" ]; then
  GOAL="Use the job-applier skill. STEP 0 (MANDATORY): Reuse the persistent Chrome session (never sign out or clear cookies); verify sign-in first and pause via HIL if logged out. ${DOC_CLAUSE} Open ${JOB_URL}, complete Quick/Easy Apply or External ATS Apply uploading fresh local files (never saved portal files), and log to applications_tracker.csv. AUTO_SUBMIT=${AUTO_SUBMIT}. Never bypass CAPTCHAs/2FA/login gates—pause for human help via Web Desktop (:6080)."
else
  GOAL="Use the job-applier skill. STEP 0 (MANDATORY): Reuse the persistent Chrome session (never sign out or clear cookies); verify Chrome is signed into the target page(s) (${PAGES_LABELS}) first and pause via HIL if logged out. ${DOC_CLAUSE} Campaign objective: ${CUSTOM_QUERY}. ${QUOTA_CLAUSE} AUTO_SUBMIT=${AUTO_SUBMIT}. Never bypass CAPTCHAs/2FA/login gates—pause for human help via Web Desktop (:6080). Log every application to /home/ubuntu/Job_Documents/applications/applications_tracker.csv."
fi

echo "Starting NOCA task '${TASK_ID}' on sandbox '${NOCA_SANDBOX}' (TRACK=${TRACK}, PAGES=${PAGES_KEYS}, APPS_PER_PAGE=${MAX_APPS_PER_PAGE:-unspecified}, AUTO_SUBMIT=${AUTO_SUBMIT}, DOC_TAG=${LATEST_TAG})..."
"$ROOT/noca" task start "${NOCA_SANDBOX}" ${APPROVE_TOOLS_FLAG} --task-id "${TASK_ID}" --query "${GOAL}"

cat <<EOF

Task '${TASK_ID}' launched!
Dashboard & Control Center:
  http://localhost:${DASHBOARD_PORT:-8095}/
Interactive Web Desktop:
  http://localhost:${NOVNC_PORT:-6080}/

CLI controls:
  ./noca task status ${NOCA_SANDBOX} --task-id ${TASK_ID}
  ./noca-stop.sh                       # Stop active task execution immediately
  ./noca-stop.sh --server              # Shut down NOCA + VM containers cleanly
EOF
