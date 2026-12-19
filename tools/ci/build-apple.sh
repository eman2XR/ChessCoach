#!/bin/bash
set -euo pipefail
case "$1:$2" in
  RealChess:visionOS) sdk=xros ;;
  RealChessPhone:iOS) sdk=iphoneos ;;
  *) exit 2 ;;
esac
out="$PWD/build/ci/$1"
xcodebuild -project RealChess.xcodeproj -scheme "$1" -configuration Debug \
  -destination "generic/platform=$2" -derivedDataPath "$out" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
app="$out/Build/Products/Debug-$sdk/RealChess.app"
test -x "$app/RealChess"
mkdir -p build/unsigned
ditto -c -k --keepParent "$app" "build/unsigned/$1-$sdk.zip"
