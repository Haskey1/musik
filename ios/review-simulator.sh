#!/bin/bash
# Run only against a dedicated simulator. Never opens a physical device.
set -euo pipefail
cd "$(dirname "$0")"
: "${SIMULATOR_ID:?Pass a simulator UDID from xcrun simctl list devices}"
xcodegen generate --spec review.yml
/usr/bin/python3 review_fixture.py &
server=$!
trap 'kill "$server" 2>/dev/null || true' EXIT
for attempt in {1..30}; do
    kill -0 "$server"
    if curl --max-time 2 --noproxy '*' -fsS http://127.0.0.1:19877/api/auth/me >/dev/null 2>&1; then
        break
    fi
    if [[ $attempt == 30 ]]; then echo 'Fixture did not start' >&2; exit 1; fi
    sleep 0.2
done
kill -0 "$server"
xcodebuild -project MusikReview.xcodeproj -scheme DesignReview -configuration Debug \
    -destination "platform=iOS Simulator,id=$SIMULATOR_ID" -jobs 3 \
    -parallel-testing-enabled NO test "$@"
