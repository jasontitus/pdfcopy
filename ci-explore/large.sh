#!/bin/bash
# Runs a 300-page scan to the end; needs about ten minutes on a runner without a Neural Engine.
APP="$PWD/dist/PDFCopy.app"; C="$HOME/Library/Containers/local.pdfcopy.app/Data/Library/Caches/PDFCopy/Recognized-v4"
swiftc -O ci-explore/ax.swift -o dist/ax; open -a "$APP" "$PWD/dist/fx/large.pdf"; start=$(date +%s); max=0; slow=0; n=0
while [ $(( $(date +%s) - start )) -lt 1300 ]; do
  s=$(dist/ax); e=$(( $(date +%s) - start )); r=$(ps -o rss= -p "$(pgrep -x PDFCopy)" | tr -d ' '); [ -z "$r" ] && { echo "DIED at ${e}s"; break; }
  [ "$r" -gt $max ] && max=$r; ms=${s%%ms*}; [ "$ms" -gt $slow ] && slow=$ms; n=$((n+1)); [ $((n % 60)) -eq 0 ] && echo "t=${e}s rss=$((r/1024))MB $s"
  [[ "$s" == *"| Ready ·"* ]] && { echo "ALL ready ${e}s"; break; }; sleep 1
done
echo "RESULT large: max rss $((max/1024))MB, slowest answer ${slow}ms"; sleep 4; ls -l "$C"; head -c 40 "$C"/*.pdf | strings | head -2
osascript -e 'tell application "PDFCopy" to quit'; sleep 3; start=$(date +%s); open -a "$APP" "$PWD/dist/fx/large.pdf"
for i in $(seq 80); do s=$(dist/ax); [[ "$s" == *"| Ready ·"* ]] && break; sleep 0.3; done; echo "RESULT reopened in $(( $(date +%s) - start ))s: $s"
cat > dist/t.swift <<'S'
import PDFKit
let d = PDFDocument(url: URL(fileURLWithPath: CommandLine.arguments[1]))!
let bad = (0..<d.pageCount).filter { i in let t = d.page(at: i)?.string ?? ""; return t.components(separatedBy: "Large document page").count != 2 || !t.contains("Line 12 of") }
print("RESULT saved copy pages=\(d.pageCount) pages without their text exactly once: \(bad.map { $0 + 1 })")
S
swiftc dist/t.swift -o dist/t && dist/t "$C"/*.pdf
