#!/bin/bash
cd "$(dirname "$0")/.."; APP="$PWD/dist/PDFCopy.app"; D="$PWD/dist/fx"
C="$HOME/Library/Containers/local.pdfcopy.app/Data/Library/Caches/PDFCopy/Recognized-v4"
swiftc -O ci-explore/ax.swift -o dist/ax
shot() { screencapture -x s.png; sips -Z 1100 -s format jpeg -s formatOptions 55 s.png --out s.jpg >/dev/null; echo "FILE $1.jpg $(base64 -i s.jpg | tr -d '\n')"; }
osascript -e 'tell application "Finder" to get name of startup disk' >/dev/null 2>&1
if [ "$1" = files ]; then
for f in thirdparty signed owneronly nocopy loop shapes truncated; do
  pkill -x PDFCopy; sleep 1; rm -rf "$C"
  open -a "$APP" "$D/$f.pdf"
  for i in $(seq 25); do sleep 1; s=$(dist/ax); case "$s" in *"Ready ·"*|*failed*|*permit*|*"not a readable"*|*DEAD*) break;; esac; done
  echo "RESULT $f after ${i}s: $s"; sleep 1; shot "$f"
  for p in "$C"/*.pdf; do [ -f "$p" ] && echo "FILE $f-out.pdf $(base64 -i "$p" | tr -d '\n')"; done
done
echo "== doubleclick"; echo -n none | pbcopy; pkill -x PDFCopy; sleep 1; open -a "$APP" "$PWD/dist/Sample.pdf"; sleep 8
osascript -e 'tell application "System Events" to key code 125 using {command down, option down}'; sleep 1; shot page2
fi
if [ "$1" = drag ]; then
echo "== drag"; pkill -x PDFCopy; cp "$D/thirdparty.pdf" "$HOME/Desktop/dragme.pdf"
open -a "$APP"; sleep 3
osascript -e 'tell application "System Events" to tell process "PDFCopy" to set position of window 1 to {0, 40}' -e 'tell application "System Events" to tell process "PDFCopy" to set size of window 1 to {700, 560}'
osascript -e 'tell application "Finder" to set desktop position of file "dragme.pdf" of desktop to {900, 200}'; sleep 2
pos=$(osascript -e 'tell application "Finder" to get desktop position of file "dragme.pdf" of desktop'); echo "icon at $pos"; x=${pos%,*}; y=${pos#*, }
shot before-drag
cliclick -e 30 dd:$x,$y w:400 dm:$((x-20)),$y w:200 dm:700,300 w:200 dm:350,320 w:600 du:350,320; sleep 6
echo "RESULT drag-empty: $(dist/ax)"; shot after-drag
cp "$D/signed.pdf" "$HOME/Desktop/dragtwo.pdf"; sleep 1
osascript -e 'tell application "Finder" to set desktop position of file "dragtwo.pdf" of desktop to {900, 400}'; sleep 2
pos=$(osascript -e 'tell application "Finder" to get desktop position of file "dragtwo.pdf" of desktop'); x=${pos%,*}; y=${pos#*, }
cliclick -e 30 dd:$x,$y w:400 dm:$((x-20)),$y w:200 dm:700,300 w:200 dm:350,320 w:600 du:350,320; sleep 6
echo "RESULT drag-over-open-pdf: $(dist/ax)"; shot drag-two
fi
if [ "$1" = large ]; then
echo "== large"; pkill -x PDFCopy; sleep 1; rm -rf "$C"; start=$(date +%s); open -a "$APP" "$D/large.pdf"; max=0; slow=0; first=
while [ $(( $(date +%s) - start )) -lt 330 ]; do
  s=$(dist/ax); e=$(( $(date +%s) - start )); r=$(ps -o rss= -p "$(pgrep -x PDFCopy)" | tr -d ' '); [ -z "$r" ] && { echo "DIED at ${e}s"; break; }
  [ "$r" -gt $max ] && max=$r; ms=${s%%ms*}; [ "$ms" -gt $slow ] && slow=$ms
  [ -z "$first" ] && [[ "$s" == *"Page 1 ready"* ]] && { first=$e; echo "FIRST page ready ${e}s"; }
  n=$((n+1)); [ $((n % 15)) -eq 0 ] && echo "t=${e}s rss=$((r/1024))MB $s"
  [[ "$s" == *"Ready ·"* ]] && { echo "ALL ready ${e}s"; break; }; sleep 0.7
done
echo "RESULT large: max rss $((max/1024))MB, slowest UI answer ${slow}ms"; sleep 4; ls -l "$C"; shot large
pkill -x PDFCopy; sleep 1; start=$(date +%s); open -a "$APP" "$D/large.pdf"; for i in $(seq 40); do s=$(dist/ax); [[ "$s" == *"Ready ·"* ]] && break; sleep 0.5; done; echo "RESULT reopen from saved text: $(( $(date +%s) - start ))s $s"
fi
ls "$HOME/Library/Logs/DiagnosticReports" | grep -i pdfcopy && echo "CRASH REPORTS FOUND" || echo "no crash reports"
