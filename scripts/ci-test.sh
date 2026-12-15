#!/usr/bin/env bash
# Runs unit + UI tests on an available iPhone simulator with signing disabled.
# Usage: scripts/ci-test.sh [unit|all]
set -euo pipefail
cd "$(dirname "$0")/.."
MODE="${1:-all}"
mkdir -p build

if [[ ! -d Denote.xcodeproj ]] || [[ project.yml -nt Denote.xcodeproj/project.pbxproj ]]; then
  xcodegen generate --spec project.yml
fi

# Pick the newest available iPhone simulator runtime/device.
UDID=$(xcrun simctl list devices available -j | python3 -c '
import json, sys, re
data = json.load(sys.stdin)["devices"]
best = None
for runtime, devices in data.items():
    m = re.search(r"iOS-(\d+)-(\d+)", runtime)
    if not m: continue
    ver = (int(m.group(1)), int(m.group(2)))
    for d in devices:
        if d.get("isAvailable") and d["name"].startswith("iPhone"):
            key = (ver, "Pro" not in d["name"], d["name"])
            if best is None or key[0] > best[0][0]:
                best = (key, d["udid"], d["name"], runtime)
if not best: sys.exit("no iPhone simulator available")
print(best[1]); print(best[2], best[3], file=sys.stderr)
')
echo "Using simulator $UDID"

TARGETS=()
if [[ "$MODE" == "unit" ]]; then TARGETS=(-only-testing:DenoteTests); fi

rm -rf build/TestResults.xcresult
# Unit tests write sample exported documents (DOCX/PDF) here so they can be inspected from CI artifacts.
mkdir -p build/samples
export TEST_RUNNER_DENOTE_SAMPLES_DIR="$PWD/build/samples"
set +e
xcodebuild test \
  -project Denote.xcodeproj -scheme Denote -configuration Debug \
  -destination "id=$UDID" \
  -derivedDataPath build/DerivedData \
  -resultBundlePath build/TestResults.xcresult \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  "${TARGETS[@]+"${TARGETS[@]}"}" 2>&1 | tee build/test.log | grep -E '^(Test Suite|Test Case .*(passed|failed|skipped)|.*error:|\*\* TEST|Executed)'
STATUS=${PIPESTATUS[0]}
set -e

xcrun xcresulttool get test-results summary --path build/TestResults.xcresult --compact > build/test-summary.json 2>/dev/null || true
if [[ -s build/test-summary.json ]]; then
  python3 - <<'EOF'
import json
s = json.load(open("build/test-summary.json"))
keys = ["result", "totalTestCount", "passedTests", "failedTests", "skippedTests", "expectedFailures"]
print("TEST SUMMARY: " + ", ".join(f"{k}={s.get(k)}" for k in keys))
EOF
fi
exit "$STATUS"
