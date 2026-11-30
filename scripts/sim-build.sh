#!/bin/bash
# 시뮬레이터 빌드 + 설치 (xcodegen → xcodebuild → simctl install). 확인은 xcodebuild 결과만 믿는다
cd "$(dirname "$0")/.."
SIM=${SIM:-E378C6B9-E9BD-4F87-8955-5A762CB57229}
xcodegen generate >/dev/null
xcodebuild -project LearnByNews.xcodeproj -scheme LearnByNews -destination "id=$SIM" -derivedDataPath build/DerivedData build 2>&1 | grep -E "error:|BUILD"
xcrun simctl install "$SIM" build/DerivedData/Build/Products/Debug-iphonesimulator/LearnByNews.app
