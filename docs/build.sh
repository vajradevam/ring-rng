#!/bin/sh
# Compile every fig_*.tex to PDF, SVG and PNG (needs pdflatex, pdftocairo; PNG via pdftocairo too).
set -e
cd "$(dirname "$0")"
for f in fig_*.tex; do
  b=${f%.tex}
  pdflatex -interaction=nonstopmode -halt-on-error "$f" >"$b.log" 2>&1 || { tail -30 "$b.log"; exit 1; }
  pdftocairo -svg "$b.pdf" "$b.svg"
  pdftocairo -png -r 200 -singlefile "$b.pdf" "$b"
  rm -f "$b.aux" "$b.log"
  echo "built $b"
done
