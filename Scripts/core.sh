#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
WORK="$ROOT/.build"
mkdir -p "$WORK" "$ROOT/Vendor"
LIBREV=8c213f5d626af7df39b0878773c4fc960dbf28e4
LIB="$WORK/lib-$LIBREV"
if [ ! -f "$LIB/go.mod" ]; then
  mkdir -p "$LIB"
  git -C "$LIB" init --quiet
  git -C "$LIB" fetch -q --depth=1 https://github.com/XTLS/libXray.git "$LIBREV"
  git -C "$LIB" checkout -q --detach FETCH_HEAD
fi
test "$(git -C "$LIB" rev-parse HEAD)" = "$LIBREV"
cd "$LIB"
XRVERSION=v1.260327.1-0.20261222153708-cb0b20ee851d
module=github.com/xtls/xray-core
go mod edit -dropreplace="$module"
src="$(go mod download -json "$module@$XRVERSION" | python3 -c 'import json,sys; print(json.load(sys.stdin)["Dir"])')"
dst="$WORK/xray-$XRVERSION"
if [ ! -d "$dst" ]; then
  cp -R "$src" "$dst"
  chmod -R u+w "$dst"
fi
go mod edit -replace="$module=$dst"
cp "$src/proxy/tun/tun_darwin.go" "$dst/proxy/tun/tun_darwin.go"
python3 - "$dst/proxy/tun/tun_darwin.go" <<'PY'
import pathlib,sys
p=pathlib.Path(sys.argv[1])
s=p.read_text()
assert s.count("func NewTun(")==1
p.write_text(s.replace("func NewTun(","func unusedSystemTun("))
PY
cp "$ROOT/Core/pipe.go" "$dst/proxy/tun/veya_darwin.go"
mkdir -p veyacore
cp "$ROOT/Core/main.go" "$ROOT/Core/veya_test.go" veyacore/
gofmt -w veyacore/*.go "$dst/proxy/tun/veya_darwin.go"
# Native macOS tests exercise the same adapter before cross-compilation.
go test -timeout 60s -count=1 -v ./veyacore
cat LICENSE "$src/LICENSE" > "$ROOT/Vendor/Licenses.txt"
export SDKROOT="$(xcrun --sdk iphoneos --show-sdk-path)"
export GOOS=ios GOARCH=arm64 CGO_ENABLED=1
export CC="$(xcrun --sdk iphoneos -f clang)"
export CGO_CFLAGS="-isysroot $SDKROOT -arch arm64 -miphoneos-version-min=16.0 -O2"
export CGO_LDFLAGS="-isysroot $SDKROOT -arch arm64 -miphoneos-version-min=16.0"
go build -trimpath -buildvcs=false -buildmode=c-archive -ldflags="-s -w" -o "$ROOT/Vendor/libVeya.a" ./veyacore
