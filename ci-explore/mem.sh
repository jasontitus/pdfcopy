#!/bin/bash
# $1 = ax | noax. Counts live documents while pages are being refreshed.
swiftc -O ci-explore/ax.swift -o ax; codesign --force --deep --sign - dist/PDFCopy.app
open -a "$PWD/dist/PDFCopy.app" "$PWD/fx/large.pdf"; sleep 5; P=$(pgrep -x PDFCopy); echo "RESULT start $(./ax)"
count() { echo "$h" | awk -v n="$1" '{for(i=4;i<=NF;i++) if($i==n){print $1; exit}}'; }
for i in $(seq 13); do
  if [ "$1" = ax ]; then for k in $(seq 15); do ./ax >/dev/null; sleep 1; done; else sleep 16; fi
  h=$(heap $P 2>/dev/null); d=$(count PDFDocument)
  echo "RESULT $1 i=$i $(footprint $P 2>/dev/null | grep -m1 -Eo 'Footprint: [0-9.]+ [KMG]B') docs=$d pages=$(count PDFPage) cg=$(echo "$h" | grep -m1 -i 'CGPDFDocument' | awk '{print $1}')"
  [ -z "$d" ] && { echo "RESULT no document open"; exit 1; }
done
echo "RESULT end $(./ax)"
vmmap -summary $P 2>/dev/null | grep -E "MALLOC_LARGE|CG |IOSurface|IOAccel|MALLOC_SMALL|MALLOC_MEDIUM|VM_ALLOC|^TOTAL" | cut -c1-130 | sed 's/^/HEAP /'
heap $P -s 2>/dev/null | grep -A28 "COUNT" | cut -c1-130 | sed 's/^/HEAP /'
for a in $(heap $P -addresses PDFDocument 2>/dev/null | grep -Eo '^0x[0-9a-f]+' | head -6); do echo "HEAP ==== $a"; leaks $P --trace=$a 2>/dev/null | grep -v "^Process\|^Load\|^Path\|^$" | cut -c1-220 | sed -n 14,60p | sed 's/^/HEAP /'; done
