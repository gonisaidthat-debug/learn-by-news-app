#!/bin/bash
# 시뮬레이터 스크린샷: sim-shot.sh <이름> [LBN_ROUTE] [LBN_MOCK=1] [sleep초]
# 환경의 LBN_* 변수(LBN_SESSION=1, LBN_AUTOSUBMIT=1, LBN_AUTOOPEN=s3 …)는 전부 앱에 그대로 넘긴다(SIMCTL_CHILD_ 접두). 값에 공백은 못 쓴다.
# 결과 PNG는 OUT 디렉터리(기본: 스크래치패드가 있으면 그곳, 아니면 build/shots)
cd "$(dirname "$0")/.."
SIM=${SIM:-E378C6B9-E9BD-4F87-8955-5A762CB57229}
OUT=${OUT:-/private/tmp/claude-501/-Users-yys260705-task-only-learn-by-news-app/827a6fd2-4e89-4d87-a161-b5428b8b50b5/scratchpad}
[ -d "$OUT" ] || { OUT=build/shots; mkdir -p "$OUT"; }
xcrun simctl terminate "$SIM" com.goni.learn-by-news 2>/dev/null
args=("SIMCTL_CHILD_LBN_MOCK=${3:-1}")
[ -n "$2" ] && args+=("SIMCTL_CHILD_LBN_ROUTE=$2")
while IFS= read -r kv; do args+=("SIMCTL_CHILD_$kv"); done < <(env | grep '^LBN_')
env "${args[@]}" xcrun simctl launch "$SIM" com.goni.learn-by-news >/dev/null
sleep "${4:-3}"
xcrun simctl io "$SIM" screenshot "$OUT/$1.png" >/dev/null 2>&1 && echo "$OUT/$1.png"
