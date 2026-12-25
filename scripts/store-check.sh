#!/bin/bash
# Is what one version keeps on the phone still there in the other, both ways (the lead, 2026-12-25)?
#   scripts/store-check.sh OLD.app NEW.app OUT
# old (an account, messages, a draft, a waiting message) -> new over it (adds a draft and a waiting
# message, and takes in one more encrypted message with a new key) -> old over it -> new again. Each installs over the last one, as TestFlight does.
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
  sleep 40 # 2 to start, up to 12 for the encryption (twice with "more"), 5 to write
  xcrun simctl io "$UDID" screenshot "$OUT/store-$1.png"
  for f in found after; do
    [ -f "$data/Documents/store-$f.json" ] && cp "$data/Documents/store-$f.json" "$OUT/store-$1-$f.json" && echo "STORE $1 $f: $(cat "$data/Documents/store-$f.json")"
  done
  return 0
}
step 1-old "$OLD" seed
# the control: the version that wrote it finds it again, else the rest says nothing
step 1b-old "$OLD" say
step 2-new "$NEW" more
step 3-old "$OLD" say
step 4-new "$NEW" say
python3 -I - "$OUT" <<'P'
import json, sys
out = sys.argv[1]
def r(n): return json.load(open(f"{out}/store-{n}.json"))
first = r("1-old-after")
one, two = "Encrypted by Lina for the first version", "Encrypted by Ben for the first version"
third = "Encrypted by Lina for the second version"
assert first["conversation_keys"] == 2 and first["device_lists"] == 4 and first["first_list"] == 2 and first["older_keys"] == 1, ("no encryption state to compare", first)
assert first["opened"] == sorted([one, two]) and first["read"] == sorted([one, two]), ("the encrypted messages did not open", first)
assert "nothing" not in (first["device_key"], first["conversation_keys_hash"], first["conversations_hash"]), first
assert first["signed_in"] and len(first["waiting"]) == 1 and len(first["drafts"]) == 1 and first["messages"] >= 20, ("the first version kept nothing", first)
again = r("1b-old-found")
assert again == first, ("NO COMPARISON: the first version does not find its own account again", first, again)
found = r("2-new-found")
assert found == first, ("old -> new lost something", first, found)
added = r("2-new-after")
assert added["conversation_keys"] == 3 and added["opened"] == sorted([one, two, third]) == added["read"], ("the new version did not take the new key", added)
assert added["device_key"] == first["device_key"] and added["older_keys_hash"] == first["older_keys_hash"] and added["device_lists_hash"] == first["device_lists_hash"], ("a key or a list changed", first, added)
assert len(added["waiting"]) == 2 and len(added["drafts"]) == 2, ("the new version added nothing", added)
for n in ("3-old-found", "4-new-found"):
    assert r(n) == added, (n + " lost something", added, r(n))
print("STORE CHECK OK: both ways: session, messages, drafts, waiting messages, device key, conversation keys, device lists, encrypted messages opened again")
P
