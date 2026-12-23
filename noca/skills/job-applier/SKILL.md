---
name: job-applier
description: End-to-end LinkedIn, Indeed, Glassdoor, and RippleMatch job application workflow using fresh local MMDDYYYY-tagged resumes (_ind Industry, _Teaching Faculty, _ES Spanish) and cover letters (_EN, _EN_Teaching, _ES Spanish), never reusing previously saved portal files, preserving persistent sign-in sessions, and enforcing per-page quotas (N per page) across Quick/Easy Apply and External ATS portals.
---

# Job Applier Skill (LinkedIn, Indeed, Glassdoor & RippleMatch — Quick Apply + External ATS)

Use this skill whenever the task involves searching for jobs or applying to jobs on **LinkedIn**, **Indeed**, **Glassdoor**, **RippleMatch**, or an **external company ATS** redirected from any of those platforms.

## 0. Persistent Session Preservation & Pre-Flight Sign-In Check

To **avoid signing in multiple times**:
1. **NEVER** click "Sign out" / "Log out", **NEVER** clear browser cookies/storage, and **NEVER** open Incognito or Guest windows. Always work inside the existing persistent Chrome session (`/home/ubuntu/.noca-browsers/profile/default`), reusing existing LinkedIn, Indeed, Glassdoor, and RippleMatch tabs whenever present.
2. Whenever a login or 2FA screen offers **"Keep me signed in" / "Remember me" / "Remember this device"**, leave it **checked**.
3. **Pre-Flight Check (Step 0 on every run)**:
   - Open only the target page(s) requested for the current campaign:
     - **LinkedIn**: `https://www.linkedin.com/jobs/` (login: `https://www.linkedin.com/login`)
     - **Indeed**: `https://www.indeed.com/` (login: `https://secure.indeed.com/auth`)
     - **Glassdoor**: `https://www.glassdoor.com/Job/index.htm` (login: `https://www.glassdoor.com/profile/login_input.htm`)
     - **RippleMatch**: `https://app.ripplematch.com/` (login: `https://app.ripplematch.com/login`)
   - Confirm each required target page is authenticated (profile avatar / candidate feed visible rather than `Sign in` / `Log in`).
   - **If NOT signed in to any required target page**: leave the sign-in tab(s) open on screen, **STOP immediately**, and request human input via HIL: *"Chrome is open to the sign-in page(s) on the Ubuntu desktop. Please sign in once via the Web Desktop (:6080) (keep 'Remember me' checked so you won't need to sign in again), then resume in the HTML Control Center (:8095)."*

## 1. Mandatory Fresh-File Upload Rule & Latest Date-Tagged Document Tracks

Before filling any application, read `/home/ubuntu/Job_Documents/documents/documents_manifest.json`, `/home/ubuntu/Job_Documents/documents/candidate_profile.yaml`, and `/home/ubuntu/Job_Documents/documents/faq_answers.md` via the **terminal** tool.

### MANDATORY RULE — NEVER REUSE PREVIOUSLY SAVED / CACHED PORTAL FILES:
- **On EVERY page (LinkedIn, Indeed, Glassdoor, RippleMatch, and all External ATS portals), ALWAYS upload a fresh local PDF file from `/home/ubuntu/Job_Documents/documents/`!**
- **NEVER rely on, keep, or select a "Previously saved resume", "Recently used resume", "Indeed Resume", "Profile Resume", or cached document stored on the job website** — even if one is pre-selected by default or has a similar filename! Always click **"Upload resume" / "Upload a new file" / "Upload a different file" / "Replace"** and select the fresh local PDF from `/home/ubuntu/Job_Documents/documents/` so the latest compiled skills (including `NVIDIA NOCA`) and updates are guaranteed to be sent.
- Likewise, whenever a **Cover Letter** or **Additional Documents** upload slot exists on **any** platform, **always upload the fresh local Cover Letter PDF** from `/home/ubuntu/Job_Documents/documents/` (never select an older cached file or skip an available cover-letter upload slot).

### CRITICAL TRACK & LANGUAGE DISTINCTION (`_ind` vs `_Teaching` vs `_ES`):
- **`_ind` = INDUSTRY (English)**: `Jose Alberto Tupayachi Silva - Resume-<LATEST_TAG>_ind.pdf`, paired with the **English Cover Letter** `Jose Alberto Tupayachi Silva - Cover Letter-<LATEST_TAG>_EN.pdf`. Default for all corporate, startup, consulting, and national-lab AI/ML/Data/Automation engineering roles in English. **NEVER upload `_Teaching` or `_EN_Teaching` to an industry engineering job!**
- **`_Teaching` = TEACHING / FACULTY / ACADEMIC (English)**: `Jose Alberto Tupayachi Silva - Resume-<LATEST_TAG>_Teaching.pdf`, paired with the **Teaching English Cover Letter** `Jose Alberto Tupayachi Silva - Cover Letter-<LATEST_TAG>_EN_Teaching.pdf` and `Jose_Tupayachi_Teaching_Philosophy-2.pdf`. Use **only** when `RESUME_TRACK=teaching`, or when `RESUME_TRACK=auto` and the posting is explicitly a University Faculty / Professor / Lecturer / Instructor / Academic Teaching position.
- **`_ES` = SPANISH INDUSTRY (`_ES` Cover Letter = SPANISH Cover Letter)**: `Jose Alberto Tupayachi Silva - Resume-<LATEST_TAG>_ES.pdf`, paired with `Jose Alberto Tupayachi Silva - Cover Letter-<LATEST_TAG>_ES.pdf` (**Spanish Cover Letter**, written in Spanish). Keep `_ES` on hand and upload both the `_ES` Spanish resume and `_ES` Spanish cover letter whenever `RESUME_TRACK=spanish` or whenever a job posting/application portal is in Spanish!
- **Never** upload untagged old drafts or single-company `*_tay.pdf` files. Always resolve `<LATEST_TAG>` (e.g. `12182026`) from `documents_manifest.json`:

| Track / Role Type | Fresh Resume PDF to Upload (`<LATEST_TAG>`) | Fresh Cover Letter PDF to Upload (`<LATEST_TAG>`) | Extra / Text Fallback |
| --- | --- | --- | --- |
| **Industry (English — Default)** | `Jose Alberto Tupayachi Silva - Resume-<LATEST_TAG>_ind.pdf` | `Jose Alberto Tupayachi Silva - Cover Letter-<LATEST_TAG>_EN.pdf` *(English)* | `cover_letter_text_fallback` |
| **Teaching / Faculty (English)** | `Jose Alberto Tupayachi Silva - Resume-<LATEST_TAG>_Teaching.pdf` | `Jose Alberto Tupayachi Silva - Cover Letter-<LATEST_TAG>_EN_Teaching.pdf` *(Teaching English)* | `Jose_Tupayachi_Teaching_Philosophy-2.pdf` + `cover_letter_teaching_text_fallback` |
| **Industry (Spanish)** | `Jose Alberto Tupayachi Silva - Resume-<LATEST_TAG>_ES.pdf` | `Jose Alberto Tupayachi Silva - Cover Letter-<LATEST_TAG>_ES.pdf` *(Spanish Cover Letter)* | `cover_letter_es_text_fallback` |
| **References (Any Track, if requested)** | `Jose Alberto Tupayachi Silva - References-<LATEST_TAG>.pdf` | — | `references` in `candidate_profile.yaml` |

- **File Upload Mechanics**: Upload via Browser `<input type="file">` targeting `/home/ubuntu/Job_Documents/documents/<filename>`, or if a native Linux GTK file chooser opens on X11 `:1`, press `Ctrl+L`, type the full path `/home/ubuntu/Job_Documents/documents/<filename>`, and press `Enter`.
- **Tracker CSV**: `/home/ubuntu/Job_Documents/applications/applications_tracker.csv` (record the exact date-tagged filename uploaded in `resume_used` and `cover_letter_used`, and record `LinkedIn`, `Indeed`, `Glassdoor`, `RippleMatch`, or the external ATS name in `platform`).

**Zero-Hallucination Rule**: Every date, title, skill (including `NVIDIA NOCA`, `LangGraph`, `vLLM`, `PySpark`, etc.), metric, phone number, email, URL, and degree MUST come strictly from `candidate_profile.yaml` and `faq_answers.md`. If a required compliance/compensation field is set to `ASK_USER_IF_REQUIRED`, pause via HIL before submitting.

## 2. Per-Page Application Quota (`APPS_PER_PAGE=<N>`)

- When `APPS_PER_PAGE=<N>` is specified (e.g. `APPS_PER_PAGE=5`):
  - `<N>` applies **PER SELECTED TARGET PAGE**!
  - For example, if targeting all 4 pages (`LinkedIn, Indeed, Glassdoor, RippleMatch`) with `APPS_PER_PAGE=5`, complete **`5` on LinkedIn + `5` on Indeed + `5` on Glassdoor + `5` on RippleMatch = `20` total**. If targeting 2 pages (`LinkedIn, Indeed`), complete `5 + 5 = 10` total.
  - Maintain independent counters for each requested target page (`linkedin_done`, `indeed_done`, `glassdoor_done`, `ripplematch_done`). Both native Quick/Easy Apply and External ATS redirects originating from a page count toward that page's `<N>` quota. Skip any URL or `(company, job_title)` already logged in `applications_tracker.csv`.

## 3. Strict Anti-Bot & Final Submission (`AUTO_SUBMIT`) Rules

1. **NEVER attempt to solve, click through, compute, or bypass any CAPTCHA, Cloudflare Turnstile, reCAPTCHA, hCaptcha, "Verify you are human" challenge, 2FA prompt, or password login gate** (note: Indeed and Glassdoor frequently use Cloudflare challenges on first session load — if one appears, pause immediately via HIL and let the user clear it in the Web Desktop `:6080`).
2. **Final Submission (`AUTO_SUBMIT`)**:
   - `AUTO_SUBMIT=true`: Once the fresh local dated resume and cover letter files are newly uploaded (not previously saved files!) and all fields validate cleanly with zero errors, click final **Submit**, confirm submission, log `status=submitted` to `applications_tracker.csv`, close only temporary external ATS tabs (keeping your signed-in LinkedIn, Indeed, Glassdoor, and RippleMatch tabs open!), and continue until every target page reaches `<N>`.
   - `AUTO_SUBMIT=false`: Pause at the final Review/Submit step, summarize what was uploaded and filled, and await HIL confirmation.

## 4. Workflow A — LinkedIn Easy Apply, Indeed Quick Apply, Glassdoor Easy Apply & RippleMatch Apply

1. **Deduplicate & Detect Track/Language**: Check `applications_tracker.csv`. Pick `_ind` + `_EN` (English Industry), `_Teaching` + `_EN_Teaching` (Faculty/Teaching), or `_ES` + `_ES` Spanish Cover Letter (Spanish postings) per Section 1.
2. **LinkedIn ("Easy Apply") & Indeed ("Quick Apply / Easily Apply")**:
   - Verify contact info (`Jose Alberto Tupayachi Silva`, `jtupayac@vols.utk.edu`, `661-365-5289`).
   - **Click "Upload resume" / "Upload a different file" / "Replace"** — **NEVER** keep a previously saved/cached resume selected! Upload the fresh PDF directly from `/home/ubuntu/Job_Documents/documents/` and attach the fresh Cover Letter PDF (`_EN`, `_EN_Teaching`, or Spanish `_ES`) whenever a Cover Letter / Additional Documents field exists.
   - Answer screening questions from `candidate_profile.yaml` and `faq_answers.md` (clean integers for years of experience), uncheck `"Follow <Company>"`, and apply `AUTO_SUBMIT`.
3. **Glassdoor ("Easy Apply" & "Apply on employer site")**:
   - On Glassdoor job listings (`https://www.glassdoor.com/Job/index.htm`), dismiss any non-blocking salary/review nag overlay (`×` close button), or pause via HIL if a login/Cloudflare prompt blocks access.
   - For **"Easy Apply"** modals (Glassdoor / Indeed-backed apply flow): **always click "Replace" / "Upload a different file" / "Upload resume"** to upload the fresh local PDF from `/home/ubuntu/Job_Documents/documents/` rather than using any saved resume, and upload the fresh local Cover Letter PDF (`_EN`, `_EN_Teaching`, or Spanish `_ES`) in the Cover Letter / Additional Documents section.
   - For **"Apply on employer site"**: follow **Workflow B** in the opened external ATS tab and count it toward `glassdoor_done`.
4. **RippleMatch (Match Feed & Search — Quick Apply Drawers & External Redirects)**:
   - On RippleMatch (`https://app.ripplematch.com/`), search or browse matching roles in the Match Feed / Jobs tab.
   - When opening an application drawer or role application on RippleMatch: **do NOT rely on the previously saved profile resume!** Click **"Upload New Resume" / "Change Resume" / "Upload File"** whenever the drawer or application allows selecting/uploading a resume, and upload the fresh local PDF from `/home/ubuntu/Job_Documents/documents/`. Upload the fresh Cover Letter PDF whenever a Cover Letter upload slot is shown (or paste the verified track cover-letter fallback if only a text box is provided).
   - Answer RippleMatch short-answer / "Why are you interested?" prompts concisely (3–5 sentences) using strictly verified quantified highlights from `candidate_profile.yaml` and `faq_answers.md` (never invent metrics or experience), then apply `AUTO_SUBMIT` (or follow **Workflow B** if RippleMatch redirects to an external ATS) and count it toward `ripplematch_done`.

## 5. Workflow B — External Apply (Workday, Greenhouse, Lever, iCIMS, Ashby, SmartRecruiters)

1. Switch to the new external ATS tab while **leaving your signed-in LinkedIn / Indeed / Glassdoor / RippleMatch tab open**.
2. If an external ATS requires account login/creation and Chrome has no saved session for that portal, pause via HIL (or use Chrome Password Manager autofill if saved; never invent passwords).
3. **Always upload a fresh local Resume PDF first** from `/home/ubuntu/Job_Documents/documents/` (even if an existing ATS profile already has a previously saved resume attached, click **Delete / Remove / Replace / Upload New** and upload the fresh local PDF!) and wait 3–6s for ATS autofill.
4. Audit and repair ATS-parsed fields (`First Name: Jose`, `Last Name: Tupayachi Silva`, `GPA: 3.93` for UTK M.S. IE, skills including `NVIDIA NOCA`, LinkedIn/GitHub/Website URLs).
5. **Always upload a fresh local Cover Letter PDF** (`_EN`, `_EN_Teaching`, or Spanish `_ES`) from `/home/ubuntu/Job_Documents/documents/`, answer custom questions using verified metrics from `faq_answers.md`, apply `AUTO_SUBMIT`, and append the row to `/home/ubuntu/Job_Documents/applications/applications_tracker.csv` using Python's `csv` module.
