#!/bin/bash
# Is what one version keeps on the phone still there in the other, both ways (the lead, 2026-12-25)?
#   scripts/store-check.sh OLD.app NEW.app OUT
# old (an account, messages, a draft, a waiting message) -> new over it (adds a draft and a waiting
# message) -> old over it -> new again. Each installs over the last one, as TestFlight does.
set -euo pipefail
OLD=$1; NEW=$2; OUT=$3; BUNDLE=sh.belfry.app
mkdir -p "$OUT"
: "${UDID:?a booted simulator}"
xcrun simctl bootstatus "$UDID" -b | tail -1
xcrun simctl uninstall "$UDID" "$BUNDLE" 2>/dev/null || true
step() { # number, app, what
  xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
  xcrun simctl install "$UDID" "$2"
  local data; data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
  rm -f "$data"/Documents/store-*.json
  xcrun simctl launch "$UDID" "$BUNDLE" -store "$3"
  sleep 20
  xcrun simctl io "$UDID" screenshot "$OUT/store-$1.png"
  for f in found after; do
    [ -f "$data/Documents/store-$f.json" ] && cp "$data/Documents/store-$f.json" "$OUT/store-$1-$f.json" && echo "STORE $1 $f: $(cat "$data/Documents/store-$f.json")"
  done
  return 0
}
step 1-old "$OLD" seed
step 2-new "$NEW" more
step 3-old "$OLD" say
step 4-new "$NEW" say
python3 -I - "$OUT" <<'P'
import json, sys
out = sys.argv[1]
def r(n): return json.load(open(f"{out}/store-{n}.json"))
first = r("1-old-after")
assert first["signed_in"] and len(first["waiting"]) == 1 and len(first["drafts"]) == 1 and first["messages"] >= 20, ("the first version kept nothing", first)
found = r("2-new-found")
assert found == first, ("old -> new lost something", first, found)
added = r("2-new-after")
assert len(added["waiting"]) == 2 and len(added["drafts"]) == 2, ("the new version added nothing", added)
for n in ("3-old-found", "4-new-found"):
    assert r(n) == added, (n + " lost something", added, r(n))
print("STORE CHECK OK: both ways, session, messages, drafts and waiting messages")
P
