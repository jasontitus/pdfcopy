#!/bin/bash
# $1 = ax | noax. Counts live documents while pages are being refreshed.
swiftc -O ci-explore/ax.swift -o ax; B=$(find .build -name PDFCopy -type f -perm +111 | grep -v dSYM | head -1); echo "RESULT binary $B"
"$B" "$PWD/fx/large.pdf" >/dev/null 2>&1 & P=$!
for i in $(seq 11); do
  if [ "$1" = ax ]; then for k in $(seq 20); do ./ax >/dev/null; sleep 1; done; else sleep 22; fi
  h=$(heap $P 2>/dev/null); echo "RESULT $1 t=$((i*22)) footprint=$(footprint $P 2>/dev/null | grep -m1 -Eo 'Footprint: [0-9.]+ [KMG]B') docs=$(echo "$h" | awk '/ PDFDocument /{print $1; exit}') cgdocs=$(echo "$h" | awk '/CGPDFDocument /{print $1; exit}') pages=$(echo "$h" | awk '/ PDFPage /{print $1; exit}')"
  [ $i = 1 ] && echo "$h" | grep -i pdf | head -25 | sed 's/^/HEAP /'
done
echo "RESULT largest regions"; vmmap -summary $P 2>/dev/null | grep -E "MALLOC_LARGE|CoreAnim|IOSurface|CG image|CG raster|VM_ALLOC|MALLOC_SMALL|IOAccel|TOTAL|mapped" | sed 's/^/HEAP /'
heap -s $P 2>/dev/null | sed -n 1,30p | cut -c1-150 | sed 's/^/HEAP /'
kill $P
