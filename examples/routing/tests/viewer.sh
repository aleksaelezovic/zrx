#!/usr/bin/env bash
# Run from the repository root. Set CHROME to the local Chrome executable if needed.
set -euo pipefail
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT

(cd examples/routing && zig build) | zig run tools/view_graph.zig > "$fixture/routing.html"
cp examples/routing/tests/viewer.js "$fixture/"
sed 's|</html>|<script src="viewer.js"></script></html>|' "$fixture/routing.html" > "$fixture/test.html"

"${CHROME:-google-chrome}" --headless --disable-gpu --no-first-run \
  --user-data-dir="$fixture/profile" --dump-dom "file://$fixture/test.html" > "$fixture/result.html"
if ! grep -Fq '<output id="viewer-test">passed</output>' "$fixture/result.html"; then
  echo 'Routing viewer smoke test failed' >&2
  grep -o '<output id="viewer-test">[^<]*</output>' "$fixture/result.html" >&2 || true
  exit 1
fi
