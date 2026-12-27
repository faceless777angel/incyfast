#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/opt/local/bin"
if [ "$(uname -s)" != Darwin ]; then
    echo "Для сборки нужен Mac с Xcode. На Windows используй GitHub Actions."
    exit 1
fi
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-version
command -v xcodegen >/dev/null || { echo "Установи XcodeGen, например brew install xcodegen";exit 1; }
command -v go >/dev/null || { echo "Установи Go 1.27.5 или новее.";exit 1; }
go version
python3 Scripts/verify.py
mkdir -p .build output
xcrun swiftc Shared/Profiles.swift Tests/main.swift -o .build/ProfileTests
.build/ProfileTests
xcrun swiftc -target "$(uname -m)-apple-macosx14.0" -parse-as-library Shared/*.swift Tests/FeedTests.swift -o .build/RefreshTests
.build/RefreshTests
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
flags=(-typecheck -parse-as-library -sdk "$sdk" -target arm64-apple-ios16.0 -swift-version 5)
xcrun swiftc "${flags[@]}" -module-name Veya App/*.swift Shared/*.swift
xcrun swiftc "${flags[@]}" -module-name Tunnel -application-extension -import-objc-header Tunnel/Bridge.h Tunnel/*.swift
xcrun swift Scripts/Icon.swift
bash Scripts/core.sh
xcodegen generate
if [ "$#" -gt 0 ] && [ "$1" = "--prepare" ]; then
    echo "Veya.xcodeproj готов."
    exit 0
fi
xcodebuild -project Veya.xcodeproj -scheme Veya -configuration Release \
    -sdk iphoneos -destination 'generic/platform=iOS' \
    -derivedDataPath "$PWD/.build/DerivedData" \
    CODE_SIGN_IDENTITY="" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO ARCHS=arm64 build
app="$PWD/.build/DerivedData/Build/Products/Release-iphoneos/Veya.app"
xcrun lipo "$app/Veya" -verify_arch arm64
xcrun lipo "$app/PlugIns/Tunnel.appex/Tunnel" -verify_arch arm64
stage="$(mktemp -d "$PWD/.build/package.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/Payload"
ditto --norsrc "$app" "$stage/Payload/Veya.app"
python3 Scripts/adhoc.py "$stage/Payload/Veya.app"
(cd "$stage" && /usr/bin/zip -q -X -r Veya-1.1-TrollStore.ipa Payload)
python3 Scripts/verify.py "$stage/Veya-1.1-TrollStore.ipa"
mv "$stage/Veya-1.1-TrollStore.ipa" output/Veya-1.1-TrollStore.ipa
(cd output && shasum -a 256 Veya-1.1-TrollStore.ipa > SHA256.txt)
cat output/SHA256.txt
du -h output/Veya-1.1-TrollStore.ipa
