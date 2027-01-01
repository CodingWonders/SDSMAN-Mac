#!/bin/bash
# Runs the tests. They start the stand-in server themselves.   test.sh [arguments of swift test]
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/env.sh
[ $# -eq 0 ] || exec swift test --parallel "$@"
swift build --build-tests
# In several processes: drawing windows keeps the main thread busy, which the live updates need, too.
logs=$(mktemp -d)
trap 'rm -rf "$logs"' EXIT
part() {
    local log="$logs/$1"; shift
    swift test --skip-build --parallel "$@" 2>&1 | tee "$log" || return 1
    # A process that ends early says nothing, and still ends without an error.
    grep -aq "Test run with .* passed" "$log" || { echo "error: a part of the tests ended early: $*"; return 1; }
}
parts=()
part 1 --filter 'RenderTests/(pages|certificate|lost)' & parts+=($!)
part 2 --filter RenderTests --skip 'RenderTests/(pages|certificate|lost|wds|about|driver)' & parts+=($!)
part 3 --filter 'RenderTests/(wds|about|driver)' & parts+=($!)
part 4 --skip RenderTests & parts+=($!)
status=0
for part in "${parts[@]}"; do wait "$part" || status=1; done
exit $status
