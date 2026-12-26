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
  local pid; pid=$(xcrun simctl launch "$UDID" "$BUNDLE" -store "$3" ${4:+-profile} | tee /dev/stderr | sed 's/.*: //')
  # what the app does in its first seconds; it slows the start, so these starts are not in the times
  # (it says when everything is loaded and waits 3 s: a profiler that came earlier saw only the
  # loading, run 51798340558)
  if [ "${4:-}" = profile ]; then
    for _ in $(seq 100); do [ -f "$data/Documents/store-started.json" ] && break; sleep 0.1; done
    sample "$pid" 6 2 -mayDie -file "$OUT/profile-$1.txt" > /dev/null 2>&1 || echo "no profile of $1"
  fi
  if [ "$3" = look ]; then sleep 1; xcrun simctl io "$UDID" screenshot "$OUT/store-$1-early.png"; fi
  sleep 40 # 2 to start, up to 12 for the encryption (twice with "more"), 5 to write
  xcrun simctl io "$UDID" screenshot "$OUT/store-$1.png"
  for f in found after time left; do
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
# the start times take half an hour more
[ "${STARTS:-yes}" = yes ] || exit 0
# what a person sees when a conversation is opened before the encryption has started: a message that
# came while the app was closed must be there by itself, never marked unreadable; and how long each
# start takes, old against new
step 5-new "$NEW" late
for n in 6-old 7-new 8-old 9-new 10-old 11-new 12-old 13-new 14-old 15-new; do
  case $n in *old) step $n "$OLD" look ;; *) step $n "$NEW" look ;; esac
  tesseract "$OUT/store-$n.png" stdout > "$OUT/store-$n.txt" 2>/dev/null || echo "the picture could not be read" > "$OUT/store-$n.txt"
done
step 16-old "$OLD" look profile
step 17-new "$NEW" look profile
python3 -I - "$OUT" <<'P'
import json, re, statistics, sys
out = sys.argv[1]
def r(n): return json.load(open(f"{out}/store-{n}-time.json"))
bad, took, enc = [], {"old": [], "new": []}, {"old": [], "new": []}
for n in ("1b-old", "2-new", "3-old", "4-new", "5-new", "6-old", "7-new", "8-old", "9-new", "10-old", "11-new", "12-old", "13-new", "14-old", "15-new"):
    s = r(n).get("encryption_after")
    print("START", n, "engine", r(n).get("engine_after"), "ready", r(n).get("ready_after"), "encryption after", s, "s, main thread blocked (at, for)", r(n).get("main_blocked"))
    if s is None: bad.append((n, "the encryption did not start"))
    else: enc[n.split("-")[1]].append(s)
for i, n in enumerate(("6-old", "7-new", "8-old", "9-new", "10-old", "11-new", "12-old", "13-new", "14-old", "15-new")):
    t, screen = r(n), " ".join(open(f"{out}/store-{n}.txt").read().split())
    screen = re.sub(r"(Arrived while closed) [lI|]", r"\1 1", screen) # how a 1 may be read
    print("START", n, "encryption after", t.get("encryption_after"), "s, the message in the conversation after", t.get("shown_after"), "s, on screen:", t["expected"] in screen, t)
    if t["expected"] != f"Arrived while closed {i + 1}" or not t.get("first_look_without_it"): bad.append((n, "NO COMPARISON: the message was not left unopened", t))
    if "shown_after" not in t: bad.append((n, "the message did not open by itself", t))
    elif t["expected"] not in screen: bad.append((n, "the message is not on the screen", screen[:300]))
    if t["marked_unreadable"]: bad.append((n, "marked unreadable while it waited", t))
    if "shown_after" in t: took[n.split("-")[1]].append(t["shown_after"])
for what, d in (("encryption", enc), ("the message shown", took)):
    if not (d["old"] and d["new"]): continue
    old, new = statistics.median(d["old"]), statistics.median(d["new"])
    print("START median,", what, ": old", old, sorted(d["old"]), "new", new, sorted(d["new"]))
    if new > old * 1.3 + 0.3: bad.append(("SLOWER", what, old, new))
assert not bad, bad
print("START CHECK OK")
P
