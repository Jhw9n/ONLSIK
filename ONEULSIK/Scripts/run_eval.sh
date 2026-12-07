#!/bin/bash
# 검색 정확도 평가(#53): ONEULSIKTests/MealEvaluationTests/evaluate()만 시뮬레이터에서 돌려
# 평가 세트(ONEULSIK/Resource/Evaluation/EvaluationSet.json) 결과를 TestReports/<날짜_시각>_eval.md로 저장한다.
# 회귀 테스트(run_tests.sh)와 따로 돌리고, 판정이 기대와 달라도 실패로 치지 않는다(기준선 측정용).
# 사용법: Scripts/run_eval.sh
#         SIMULATOR="iPhone 18 Pro" Scripts/run_eval.sh
#         EVAL_TITLE="기준선" Scripts/run_eval.sh
# .xcresult와 로그는 임시 폴더에 남기고 저장소에는 넣지 않는다.
set -uo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

started_at="$(date '+%Y-%m-%d %H:%M:%S %z')"
stamp="$(date '+%Y-%m-%d_%H%M')"
work="$(mktemp -d "${TMPDIR:-/tmp}/oneulsik-eval.XXXXXX")"
log="$work/xcodebuild.log"
output="$work/eval.md"

min_ios="$(grep -B8 'PRODUCT_BUNDLE_IDENTIFIER = junghwan.ONEULSIKTests;' ONEULSIK.xcodeproj/project.pbxproj \
    | sed -n 's/.*IPHONEOS_DEPLOYMENT_TARGET = \([0-9.]*\);.*/\1/p' | head -1)"
min_ios="${min_ios:-18.0}"
if [[ -z "${SIMULATOR_ID:-}" ]]; then
    SIMULATOR_ID="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
name, minimum = sys.argv[1], tuple(int(x) for x in sys.argv[2].split("."))
found = []
for runtime, items in json.load(sys.stdin)["devices"].items():
    if "iOS" not in runtime:
        continue
    version = tuple(int(x) for x in runtime.rsplit("iOS-", 1)[-1].split("-"))
    for d in items:
        if d["name"].startswith("iPhone") and version >= minimum and (not name or d["name"] == name):
            found.append((version, d["udid"]))
print(sorted(found, reverse=True)[0][1] if found else "")
' "${SIMULATOR:-}" "$min_ios")"
fi
if [[ -z "${SIMULATOR_ID:-}" ]]; then
    echo "iOS ${min_ios} 이상 iPhone 시뮬레이터를 찾지 못했습니다."
    exit 70
fi
simulator_name="$(xcrun simctl list devices -j | python3 -c '
import json, sys
for items in json.load(sys.stdin)["devices"].values():
    for d in items:
        if d["udid"] == sys.argv[1]: print(d["name"]); sys.exit()
' "$SIMULATOR_ID")"
dirty="$(git status --porcelain | grep -q . && echo " (커밋되지 않은 변경 있음)" || echo "")"
notes="실행 시각: ${started_at}
브랜치: \`$(git branch --show-current)\`, 커밋: \`$(git rev-parse --short HEAD)\`${dirty}
시뮬레이터: ${simulator_name}"

echo "시뮬레이터: ${simulator_name} (${SIMULATOR_ID}), 결과 폴더: ${work}"
TEST_RUNNER_ONEULSIK_EVAL_OUTPUT="$output" \
TEST_RUNNER_ONEULSIK_EVAL_TITLE="${EVAL_TITLE:-검색 정확도 평가} ${stamp}" \
TEST_RUNNER_ONEULSIK_EVAL_NOTES="$notes" \
xcodebuild test -project ONEULSIK.xcodeproj -scheme ONEULSIK \
    -destination "id=${SIMULATOR_ID}" \
    -only-testing:"ONEULSIKTests/MealEvaluationTests/evaluate()" \
    -resultBundlePath "$work/MealEvaluation.xcresult" > "$log" 2>&1
status=$?
if [[ ! -s "$output" ]]; then
    tail -30 "$log"
    echo "평가 결과 파일이 없습니다(xcodebuild 종료 코드 ${status}). 로그: $log"
    exit 1
fi
mkdir -p TestReports
report="TestReports/${stamp}_eval.md"
cp "$output" "$report"
echo "보고서: $report"
