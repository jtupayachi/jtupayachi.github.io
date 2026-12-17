#!/usr/bin/env bash
# Builds the industry and teaching resumes (tagged MMDDYYYY) in resumes/,
# then publishes the industry PDF as main.pdf for the website.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT/resumes"
TAG=12142026
SRC=Jose_Tupayachi_Resume_$TAG
NAME="Jose Alberto Tupayachi Silva - Resume-$TAG"
build() { # $1 = suffix, $2 = preamble
  for _ in 1 2; do
    pdflatex -interaction=nonstopmode -halt-on-error -jobname="build_$1" "$2\\input{$SRC.tex}" >/dev/null \
      || { echo "LaTeX error while building '$1' resume:"; grep -A3 '^!' "build_$1.log" | head -n 8; rm -f build_$1.*; exit 1; }
  done
  mv "build_$1.pdf" "$NAME""_$1.pdf"
  rm -f build_$1.aux build_$1.log build_$1.out
}
build ind ""
build Teaching "\\def\\TEACHING{1}"

# Spanish industry resume, generic cover letters (EN/ES), and standalone references sheet
CL="Jose Alberto Tupayachi Silva - Cover Letter-$TAG"
REF="Jose Alberto Tupayachi Silva - References-$TAG"
build_plain() { # $1 = source basename, $2 = output name
  for _ in 1 2; do
    pdflatex -interaction=nonstopmode -halt-on-error -jobname="build_x" "$1.tex" >/dev/null \
      || { echo "LaTeX error while building '$1':"; grep -A3 '^!' build_x.log | head -n 8; rm -f build_x.*; exit 1; }
  done
  mv build_x.pdf "$2"
  rm -f build_x.aux build_x.log build_x.out
}
build_plain "Jose_Tupayachi_Resume_ES_$TAG" "$NAME""_ES.pdf"
build_plain "Jose_Tupayachi_Cover_Letter_EN" "$CL""_EN.pdf"
build_plain "Jose_Tupayachi_Cover_Letter_EN_Teaching" "$CL""_EN_Teaching.pdf"
build_plain "Jose_Tupayachi_Cover_Letter_ES" "$CL""_ES.pdf"
build_plain "Jose_Tupayachi_References" "$REF.pdf"

cp "$NAME""_ind.pdf" "$ROOT/main.pdf"
echo "Built in resumes/: resumes (ind, Teaching, ES), cover letters (EN, EN_Teaching, ES), and references; main.pdf updated"
