# NOCA Job Application Stack (Ubuntu 24.04 GUI KVM VM + Web Desktop + HTML HIL Dashboard)

Automated, human-in-the-loop job application deployment across **LinkedIn, Indeed, Glassdoor, and RippleMatch** (Quick/Easy Apply + External ATS portals), powered by **NVIDIA Open Computer Agent (`NOCA v0.0.2`)** + **OpenShell (`v0.1.4`)** + a hardware-accelerated **KVM Ubuntu 24.04 Xfce Desktop VM** with **noVNC Web Desktop (`:6080`)** and **HTML HIL Control Center (`:8095`)**.

Always uploads **fresh local PDF files** (never reusing previously saved/cached resumes on any job portal) from the chronologically latest `MMDDYYYY` date tag (`12182026`):
- **Industry English (`--track industry`, default)**: `Resume-<TAG>_ind.pdf` + `Cover Letter-<TAG>_EN.pdf`
- **Teaching / Academic (`--track teaching`)**: `Resume-<TAG>_Teaching.pdf` + `Cover Letter-<TAG>_EN_Teaching.pdf` + `Jose_Tupayachi_Teaching_Philosophy-2.pdf`
- **Spanish Industry (`--track spanish`)**: `Resume-<TAG>_ES.pdf` + `Cover Letter-<TAG>_ES.pdf` (*`_ES` cover letter = Spanish Cover Letter*)
- **Shared References & Profile**: `References-<TAG>.pdf`, `shared/documents/candidate_profile.yaml`, `shared/documents/faq_answers.md`, and `shared/documents/documents_manifest.json`

---

## Architecture

```text
Host Server (10.64.199.11)
├── vLLM (:8000) ── Qwen4-35B-A3B (Multimodal Vision + Tool Calling on A100-80GB)
│
└── Docker Compose Network: noca-net (172.30.0.0/24)
    ├── noca-dashboard (172.30.0.30) [HTML Control Center & HIL Console -> :8095]
    ├── noca-operator  (172.30.0.20) [DinD Control Plane]
    │   ├── NOCA CLI v0.0.2 + Unlocked Secret Service + Cosign v3.1.7
    │   ├── NOCA Model Router (127.0.0.1:8090 -> host vLLM :8000)
    │   ├── OpenShell v0.1.4 Gateway
    │   └── OpenShell Sandbox: "job-apply" (ghcr.io/nvidia/noca:v0.0.2 + job-applier skill)
    │
    └── noca-ubuntu-vm (172.30.0.10) [QEMU/KVM Hardware-Accelerated Ubuntu 24.04 GUI VM]
        ├── Full Linux Kernel + systemd PID 1 + systemd-creds encrypted NOCA controllers
        ├── Persistent X11 Display :1 (1920x1080x24 Xfce4 + AT-SPI Accessibility + Google Chrome Stable)
        ├── Shared noVNC Web Desktop (:6080 -> host 127.0.0.1:6080)
        ├── NOCA HTTPS Controllers: Computer (:8000), Browser/CDP (:8001), Terminal (:8002)
        └── VirtFS 9p Live Share: ./shared <-> /home/ubuntu/Job_Documents
```

---

## Quick Usage

### 1. Open the HTML Control Center (`:8095`) & Web Desktop (`:6080`)
Forward ports **`8095`** and **`6080`** in the Antigravity / VS Code **Ports** panel (or via SSH: `ssh -L 8095:127.0.0.1:8095 -L 6080:127.0.0.1:6080 cloud@<your-ssh-host>`):

- **HTML Control Center & HIL Console:** `http://localhost:8095/`
  - Tracks all submitted/reviewed/blocked applications from `applications_tracker.csv`
  - Surfaces pending HIL prompts (sign-in walls, 2FA, CAPTCHAs, final review confirmations) and stalled runs (>120s without progress), with 1-click **Reply & Resume**, **Approve/Deny Tool**, and **Inject Live Replan Instruction**
  - Streams live desktop screenshots (`:1`) and launches campaigns right from the browser
- **Interactive Ubuntu Web Desktop (`noVNC`):** `http://localhost:6080/`
  - Enter `<VM_PASSWORD from .env>` to interact directly with Display `:1` and sign into LinkedIn & Indeed once in NOCA's persistent Chrome profile (`/home/ubuntu/.noca-browsers/profile/default`).

To pop open LinkedIn & Indeed login tabs on the Ubuntu desktop from the terminal (or click **Sign-In Tabs** in the HTML UI):
```bash
./noca-apply.sh --open-login
```

### 2. Run Automated Job Applications (Quick Apply & External ATS)
`./noca-apply.sh` automatically syncs the latest `_ind` resume and `EN` cover letter from `../latex_resume/resumes/` and enforces a **pre-flight sign-in check**:

```bash
# 1) Apply to a single LinkedIn, Indeed, or external ATS posting (pauses at final Submit for review):
./noca-apply.sh --url "https://www.linkedin.com/jobs/view/XXXXXXXXXX/"

# 2) Run a search + apply batch (pauses at final Submit for review):
./noca-apply.sh --count 3 \
  --query "Search LinkedIn Jobs for 'AI Engineer' or 'Machine Learning Engineer' (Remote or United States, past week)"

# 3) Enable automatic final submission on a single URL:
./noca-apply.sh --url "https://www.indeed.com/viewjob?jk=XXXXXXXX" --auto-submit

# 4) Monitor live task status & events:
./noca task status job-apply --task-id <task-id>
./noca task events job-apply --task-id <task-id> --limit 50

# 5) Specify exact number of applications PER PAGE across all 4 pages (5x4 = 20 total) + auto-submit:
./noca-apply.sh --pages all --count 5 --auto-submit \
  --query "Search for 'AI Engineer' or 'Machine Learning Engineer' (Remote or United States, past week)"

# (Or target any subset: --pages linkedin,indeed  |  --pages glassdoor,ripplematch  |  --pages glassdoor)

# 6) Select a specific document track: industry (_ind, default) | teaching (_Teaching) | spanish (_ES) | auto:
./noca-apply.sh --track teaching --pages both --count 3 \
  --query "Search for 'Assistant Professor' or 'Lecturer in Computer Science / AI'"
```

### 3. Stopping Execution or Shutting Down the Server
```bash
# Stop any currently running job-application task immediately (keeps Ubuntu GUI & Chrome logins open):
./noca-stop.sh
# (or: ./noca-apply.sh --stop  |  ./noca-stop.sh --task-id <task-id>)

# Stop the entire NOCA + Ubuntu GUI VM Docker stack (frees RAM/CPU; preserves VM disk & Chrome logins):
./noca-stop.sh --server

# Start the NOCA + Ubuntu GUI VM stack back up later:
./noca-stop.sh --start-server
```

> **Human-in-the-Loop & Anti-Bot Policy**: Whenever LinkedIn, Indeed, or an external ATS (Workday, Greenhouse, Lever, iCIMS, Ashby) presents a login gate, 2FA prompt, CAPTCHA, or "Verify you are human" challenge, the agent immediately pauses and notifies you in the HTML Control Center (`:8095`) so you can complete it directly in the interactive Web Desktop (`:6080`).

### 4. Switching Local vLLM Between Qwen4 and NVIDIA Nemotron 3.5 Bolt 74B
Use the home-directory helper `~/switch-vllm-model.sh` to pause `Qwen4-35B-A3B` without deleting its container, start `nvidia/NVIDIA-Nemotron-3.5-Bolt-74B-A9B-24GB` (+ `LiLiCorr` drafter), and automatically update NOCA's router & coordinate profile (or switch back anytime):
```bash
~/switch-vllm-model.sh status      # Check active vLLM container, GPU memory, and NOCA routes
~/switch-vllm-model.sh nemotron    # Pause Qwen, start Nemotron 3.5 Bolt 74B-24GB, configure NOCA
~/switch-vllm-model.sh qwen        # Stop Nemotron, resume original Qwen4-35B-A3B container, configure NOCA
```



