#!/usr/bin/env python3
"""
Chronologically resolve and stage the latest MMDDYYYY-tagged job documents
from latex_resume/resumes/ into noca/shared/documents/, strictly distinguishing:
  - Industry (English): Resume-<TAG>_ind.pdf + Cover Letter-<TAG>_EN.pdf
  - Teaching/Academic (English): Resume-<TAG>_Teaching.pdf + Cover Letter-<TAG>_EN_Teaching.pdf + Teaching_Philosophy
  - Industry (Spanish): Resume-<TAG>_ES.pdf + Cover Letter-<TAG>_ES.pdf
  - References: References-<TAG>.pdf
(Excludes single-job *_tay.pdf tailored outputs so a company-specific draft is never reused accidentally.)
"""

from __future__ import annotations

import json
import os
import re
import shutil
from datetime import datetime
from pathlib import Path

NOCA_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_RESUMES_SRC = NOCA_ROOT.parent / "latex_resume" / "resumes"
DEFAULT_FAQ_SRC = NOCA_ROOT.parent / "faq_resume" / "answers.md"
DEFAULT_DEST = NOCA_ROOT / "shared" / "documents"

PATTERNS = {
    "resume_ind": re.compile(r"^Jose Alberto Tupayachi Silva - Resume-(\d{8})_ind\.pdf$"),
    "cover_en": re.compile(r"^Jose Alberto Tupayachi Silva - Cover Letter-(\d{8})_EN\.pdf$"),
    "resume_teaching": re.compile(r"^Jose Alberto Tupayachi Silva - Resume-(\d{8})_Teaching\.pdf$"),
    "cover_en_teaching": re.compile(r"^Jose Alberto Tupayachi Silva - Cover Letter-(\d{8})_EN_Teaching\.pdf$"),
    "resume_es": re.compile(r"^Jose Alberto Tupayachi Silva - Resume-(\d{8})_ES\.pdf$"),
    "cover_es": re.compile(r"^Jose Alberto Tupayachi Silva - Cover Letter-(\d{8})_ES\.pdf$"),
    "references": re.compile(r"^Jose Alberto Tupayachi Silva - References-(\d{8})\.pdf$"),
}

ALIASES = {
    "resume_ind": "Jose_Alberto_Tupayachi_Silva_Resume_ind.pdf",
    "cover_en": "Jose_Alberto_Tupayachi_Silva_Cover_Letter_EN.pdf",
    "resume_teaching": "Jose_Alberto_Tupayachi_Silva_Resume_Teaching.pdf",
    "cover_en_teaching": "Jose_Alberto_Tupayachi_Silva_Cover_Letter_EN_Teaching.pdf",
    "resume_es": "Jose_Alberto_Tupayachi_Silva_Resume_ES.pdf",
    "cover_es": "Jose_Alberto_Tupayachi_Silva_Cover_Letter_ES.pdf",
    "references": "Jose_Alberto_Tupayachi_Silva_References.pdf",
}

TEACHING_PHILOSOPHY_NAME = "Jose_Tupayachi_Teaching_Philosophy-2.pdf"
TEACHING_PHILOSOPHY_ALIAS = "Jose_Alberto_Tupayachi_Silva_Teaching_Philosophy.pdf"


def parse_mmddyyyy(tag: str) -> datetime:
    return datetime.strptime(tag, "%m%d%Y")


def sync_documents(
    resumes_src: Path = DEFAULT_RESUMES_SRC,
    faq_src: Path = DEFAULT_FAQ_SRC,
    dest_dir: Path = DEFAULT_DEST,
) -> dict:
    dest_dir.mkdir(parents=True, exist_ok=True)
    if not resumes_src.is_dir():
        raise FileNotFoundError(f"Resumes source directory not found: {resumes_src}")

    best: dict[str, tuple[datetime, str, Path]] = {}
    for entry in resumes_src.iterdir():
        if not entry.is_file():
            continue
        for key, rx in PATTERNS.items():
            m = rx.match(entry.name)
            if not m:
                continue
            tag = m.group(1)
            try:
                dt = parse_mmddyyyy(tag)
            except ValueError:
                continue
            prev = best.get(key)
            if prev is None or (dt, entry.stat().st_mtime) > (prev[0], prev[2].stat().st_mtime):
                best[key] = (dt, tag, entry)

    tp_src = resumes_src / TEACHING_PHILOSOPHY_NAME
    keep_names = {info[2].name for info in best.values()} | set(ALIASES.values())
    if tp_src.is_file():
        keep_names.update({TEACHING_PHILOSOPHY_NAME, TEACHING_PHILOSOPHY_ALIAS})

    for existing in dest_dir.glob("*.pdf"):
        if existing.name not in keep_names:
            existing.unlink()

    docs_map: dict[str, dict[str, str]] = {}
    for key, (_, tag, src_path) in sorted(best.items()):
        tagged_dest = dest_dir / src_path.name
        alias_dest = dest_dir / ALIASES[key]
        shutil.copy2(src_path, tagged_dest)
        shutil.copy2(src_path, alias_dest)
        docs_map[key] = {
            "track": (
                "industry_en" if key in ("resume_ind", "cover_en")
                else "teaching_en" if key in ("resume_teaching", "cover_en_teaching")
                else "industry_es" if key in ("resume_es", "cover_es")
                else "shared"
            ),
            "tag": tag,
            "tagged_filename": src_path.name,
            "vm_tagged_path": f"/home/ubuntu/Job_Documents/documents/{src_path.name}",
            "vm_alias_path": f"/home/ubuntu/Job_Documents/documents/{ALIASES[key]}",
        }

    if tp_src.is_file():
        shutil.copy2(tp_src, dest_dir / TEACHING_PHILOSOPHY_NAME)
        shutil.copy2(tp_src, dest_dir / TEACHING_PHILOSOPHY_ALIAS)
        docs_map["teaching_philosophy"] = {
            "track": "teaching_en",
            "tag": best["resume_teaching"][1] if "resume_teaching" in best else "",
            "tagged_filename": TEACHING_PHILOSOPHY_NAME,
            "vm_tagged_path": f"/home/ubuntu/Job_Documents/documents/{TEACHING_PHILOSOPHY_NAME}",
            "vm_alias_path": f"/home/ubuntu/Job_Documents/documents/{TEACHING_PHILOSOPHY_ALIAS}",
        }

    if faq_src.is_file():
        shutil.copy2(faq_src, dest_dir / "faq_answers.md")

    latest_tag = best["resume_ind"][1] if "resume_ind" in best else None
    manifest = {
        "synced_at": datetime.now().isoformat(timespec="seconds"),
        "latest_tag": latest_tag,
        "tracks_note": (
            "_ind = Industry English resume (paired with _EN English cover letter); "
            "_Teaching = Teaching/Faculty/Academic resume (paired with _EN_Teaching cover letter + Teaching Philosophy); "
            "_ES = Spanish Industry resume (paired with _ES Spanish cover letter). "
            "ALWAYS upload these fresh local PDF files on every platform rather than selecting any previously saved/cached resume."
        ),
        "documents": docs_map,
    }
    (dest_dir / "documents_manifest.json").write_text(
        json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
    )
    return manifest


if __name__ == "__main__":
    src = Path(os.environ.get("RESUMES_SRC_DIR", str(DEFAULT_RESUMES_SRC)))
    faq = Path(os.environ.get("FAQ_SRC_FILE", str(DEFAULT_FAQ_SRC)))
    dst = Path(os.environ.get("DOCS_DEST_DIR", str(DEFAULT_DEST)))
    print(json.dumps(sync_documents(src, faq, dst), indent=2))
