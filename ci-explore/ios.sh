#!/bin/bash
cd "$(dirname "$0")/.."; mkdir -p dist /tmp/shots; swift scripts/make-sample.swift; brew install -q xcodegen >/dev/null 2>&1
cat >> project.yml <<'Y'
  Touch:
    build:
      targets:
        PDFCopyIOS: all
    test:
      targets: [TouchUITests]
Y
python3 - <<'P'
s=open('project.yml').read()
s=s.replace("schemes:\n","""  TouchUITests:
    type: bundle.ui-testing
    platform: iOS
    sources: [ci-explore/UITests]
    dependencies: [{target: PDFCopyIOS}]
    settings: {base: {PRODUCT_BUNDLE_IDENTIFIER: local.pdfcopy.touch, GENERATE_INFOPLIST_FILE: YES, TEST_TARGET_NAME: PDFCopyIOS}}
schemes:
""",1); open('project.yml','w').write(s)
P
xcodegen generate -q
dev=$(xcrun simctl list devices available | grep -Eo 'iPhone [^(]*\([0-9A-F-]{36}\)' | head -1 | grep -Eo '[0-9A-F-]{36}')
xcrun simctl boot $dev; xcrun simctl bootstatus $dev >/dev/null
xcodebuild -project PDFCopy.xcodeproj -scheme Touch -destination "id=$dev" -derivedDataPath .build/ios CODE_SIGNING_ALLOWED=NO build-for-testing -quiet 2>&1 | tail -20
xcrun simctl install $dev .build/ios/Build/Products/Debug-iphonesimulator/PDFCopy.app
data=$(xcrun simctl get_app_container $dev local.pdfcopy.ios data); mkdir -p "$data/Documents"; cp dist/Sample.pdf "$data/Documents/"
xcodebuild -project PDFCopy.xcodeproj -scheme Touch -destination "id=$dev" -derivedDataPath .build/ios CODE_SIGNING_ALLOWED=NO test-without-building 2>&1 | grep -vE "^\s*$" | tail -150
for f in /tmp/shots/*.jpg; do sips -Z 900 "$f" >/dev/null; echo "FILE ios-$(basename $f) $(base64 -i $f | tr -d '\n')"; done
