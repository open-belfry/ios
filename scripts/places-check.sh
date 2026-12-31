#!/bin/bash
# Several accounts on one phone, on a store made by the released version (the lead, 2026-12-26; SPEC 19.111):
#   scripts/places-check.sh OLD.app NEW.app OUT
# 1. OLD: persons 1 and 2 with everything a person can have waiting, person 3 signed out again. NEW over
#    it: all of 1 and 2 is there, only what 3 left is gone. OLD again (going back), NEW again.
# 2. The same, but person 2's database can't be read: nothing at all is removed.
# 4. The belfry ended person 1's session: closed, person 2 untouched. OLD over it (going back): person 1 is not
#    signed in and nothing of them goes, also when person 4 signs in there. NEW, person 1 signs in again: all is there.
# 3. Person 1 signs out, person 4 signs in in the freed place: nothing of 1 is left, 2 is untouched.
set -euo pipefail
OLD=$1; NEW=$2; OUT=$3; BUNDLE=sh.belfry.app
mkdir -p "$OUT"
: "${UDID:?a booted simulator}"
data() { xcrun simctl get_app_container "$UDID" "$BUNDLE" data; }
fresh() { # the Keychain outlives the app: without this the last part's person is still signed in
  xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
  xcrun simctl uninstall "$UDID" "$BUNDLE" 2>/dev/null || true
  xcrun simctl keychain "$UDID" reset
}
step() { # name, app, what
  xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
  xcrun simctl install "$UDID" "$2"
  local d; d=$(data)
  rm -f "$d"/Documents/store-*.json
  xcrun simctl launch "$UDID" "$BUNDLE" -store "$3"
  for _ in $(seq 90); do [ -f "$d/Documents/store-report.json" ] && break; sleep 1; done
  sleep 2
  xcrun simctl io "$UDID" screenshot "$OUT/places-$1.png"
  cp "$d/Documents/store-report.json" "$OUT/places-$1.json" && echo "PLACES $1: $(cat "$OUT/places-$1.json")"
}
fresh
step b1-old "$OLD" two
# not a database any more; before anything of the new version has run
xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
DB="$(data)/Library/Application Support/belfry-store-check.invalid@a2.sqlite"
[ -f "$DB" ] || { echo "no database of person 2: $(ls "$(dirname "$DB")")"; exit 1; }
rm -f "$DB-wal" "$DB-shm"
head -c 8192 /dev/zero | tr '\0' 'x' > "$DB"
step b2-new "$NEW" files
fresh
step 1-old "$OLD" two
step 2-old "$OLD" report
step 3-new "$NEW" report
step 4-old "$OLD" report
step 5-new "$NEW" report
step 6-new "$NEW" swap
fresh
step 7-old "$OLD" two
step 8-new "$NEW" close
step 9-old "$OLD" report
step 10-old "$OLD" fourth
step 11-new "$NEW" back
tesseract "$OUT/places-6-new.png" stdout > "$OUT/places-6-new.txt" 2>/dev/null || echo "the picture could not be read" > "$OUT/places-6-new.txt"
python3 -I - "$OUT" <<'P'
import json, sys
out = sys.argv[1]
def r(n): return json.load(open(f"{out}/places-{n}.json"))
def full(rep, slot, n):
    a = rep["accounts"][slot]
    assert a["waiting"] == [f"Waiting photo of person {n}"] and a["said"] == [f"Kept by person {n}"] and a["draft"] == f"A draft of person {n}", (slot, a)
    assert a["address"] == f"garden-{n}@store-check.invalid" and a["people"] == 10 + n, (slot, a)
    assert len(a["photos"]) == 1 and len(a["private"]) == 1 and len(a["kept"]) == 2 and "missing" not in a["photos"] + a["private"] + a["kept"], (slot, a)
    names = rep["names"][str(n)]
    assert len(names) == 4 and set(names) <= set(rep["files"]), ("files gone", n, names, rep["files"])
    assert any(f"-01-0{n}-" in x for x in rep["recordings"]), ("recording gone", n, rep["recordings"])
def left(rep, n, slot): # what person N left in SLOT
    return [x for x in rep["names"][str(n)] if x in rep["files"]] + ([k for k in rep["keys"] if k.endswith("@" + slot)] if slot else [])
# the control: the released version made what is compared, and person 3 left things behind
one = r("1-old"); full(one, "first", 1); full(one, "a2", 2)
two = r("2-old"); full(two, "first", 1); full(two, "a2", 2)
assert two["accounts"] == one["accounts"], ("NO COMPARISON: the released version does not find its own accounts again", one, two)
# a released version from before 4544175 leaves person 3's things behind, a later one clears them itself
behind = left(two, 3, "a3")
for n in ("3-new", "4-old", "5-new"):
    x = r(n); full(x, "first", 1); full(x, "a2", 2)
    assert x["accounts"] == one["accounts"], (n + ": an account changed", one["accounts"], x["accounts"])
    assert not left(x, 3, "a3"), (n + ": something of person 3 is still there", left(x, 3, "a3"))
print("PLACES CHECK 1 OK: both accounts whole in the new version, back in the released one, and again; " + ("only person 3's things went" if behind else "person 3 had left nothing in the released version: the clearing was NOT compared"))
b, c = r("b1-old"), r("b2-new")
full(b, "first", 1); full(b, "a2", 2); full(c, "first", 1)
for k in ("files", "recordings", "keys", "databases"):
    assert set(b[k]) <= set(c[k]), ("a database that can't be read, and something was removed", k, sorted(set(b[k]) - set(c[k])))
assert set(left(b, 3, "a3")) <= set(left(c, 3, "a3")), "person 3's things went although person 2's database can't be read"
print("PLACES CHECK 2 OK: one database can't be read: nothing was removed")
s = r("6-new"); full(s, "a2", 2)
assert s["accounts"]["a2"] == one["accounts"]["a2"], ("the second account changed", one["accounts"]["a2"], s["accounts"]["a2"])
f = s["accounts"]["first"]
assert f["said"] == ["Kept by person 4"], ("person 4 is not in the freed place", f)
assert not f["waiting"] and not f["private"] and not f["kept"] and not f["draft"] and not f["address"] and f["people"] == 0, ("person 4 finds something of person 1", f)
assert not left(s, 1, ""), ("files of person 1 are still there", left(s, 1, ""))
assert "person 1" not in json.dumps({k: s[k] for k in ("accounts", "files", "keys")}), s
words = " ".join(open(f"{out}/places-6-new.txt").read().split())
assert "person 4" in words and "person 1" not in words and "person 2" not in words, ("the screen", words)
assert not any(x.startswith("recordings@first/") for x in s["recordings"]), ("person 4 finds a recording in the freed place", s["recordings"])
print("PLACES CHECK 3 OK: person 1 signed out, person 4 in the freed place finds nothing of them; the second account is untouched")
a = r("7-old"); full(a, "first", 1); full(a, "a2", 2)
shut = r("8-new")["closed"]
assert any(x.endswith("/db.sqlite") for x in shut) and any("/attachments/dm/" in x for x in shut), ("not all of person 1 was put away", shut)
for n in ("8-new", "9-old", "10-old"):
    x = r(n); full(x, "a2", 2)
    f = x["accounts"].get("first")
    assert (f is None) == (n != "10-old"), (n + ": person 1 is signed in", x["accounts"])
    assert "person 1" not in json.dumps(x["accounts"]), (n + ": something of person 1 shows", x["accounts"])
    assert set(shut) <= set(x["closed"]), (n + ": what person 1 kept is not whole", sorted(set(shut) - set(x["closed"])))
assert r("10-old")["accounts"]["first"]["said"] == ["Kept by person 4"], r("10-old")["accounts"]["first"]
z = r("11-new"); full(z, "a2", 2)
assert z["accounts"]["first"]["said"] == ["Kept by person 4"] and "person 1" not in json.dumps(z["accounts"]["first"]), z["accounts"]["first"]
again = [k for k, v in z["accounts"].items() if v["said"] == ["Kept by person 1"]]
assert len(again) == 1, ("person 1 signed in again and is not there", z["accounts"])
full(z, again[0], 1)
assert z["accounts"][again[0]] == a["accounts"]["first"], ("person 1 changed", a["accounts"]["first"], z["accounts"][again[0]])
assert not z["closed"], ("still put away", z["closed"])
print("PLACES CHECK 4 OK: closed, kept whole through the released version and a new person there, and all back for the same person")
P
