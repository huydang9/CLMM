#!/bin/bash
# Lists user-visible strings in the code that have no entry in Resources/{en,vi}.lproj.
# The Swift compiler reports every literal it treats as localizable (Text, Button, String(localized:), …),
# so this needs a clean build in a temporary folder (about a minute). Exits 1 when a key is missing.
#   ./scripts/check-strings.sh
set -euo pipefail
cd "$(dirname "$0")/.."

plutil -lint -s Resources/en.lproj/* Resources/vi.lproj/*

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
swift build -c debug --product DonDep --scratch-path "$WORK/build" \
    -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc "$WORK/strings" >"$WORK/build.log" 2>&1 \
    || { cat "$WORK/build.log"; exit 1; }

/usr/bin/python3 - "$WORK/strings" Resources <<'PY'
import glob, json, plistlib, subprocess, sys

extracted, resources = sys.argv[1], sys.argv[2]
used = {}
for path in glob.glob(f"{extracted}/*.stringsdata"):
    source = path.rsplit("/", 1)[-1].removesuffix(".stringsdata") + ".swift"
    for entries in json.load(open(path)).get("tables", {}).values():
        for entry in entries:
            used.setdefault(entry["key"], set()).add(source)

def keys(lang):
    strings = subprocess.run(["plutil", "-convert", "json", "-o", "-", f"{resources}/{lang}.lproj/Localizable.strings"],
                             check=True, capture_output=True, text=True).stdout
    found = set(json.loads(strings))
    try:
        found |= set(plistlib.load(open(f"{resources}/{lang}.lproj/Localizable.stringsdict", "rb")))
    except FileNotFoundError:
        pass
    return found

failed = False
for lang in ("en", "vi"):
    known = keys(lang)
    missing = sorted(k for k in used if k not in known)
    unused = sorted(k for k in known if k not in used)
    for key in missing:
        print(f"{lang}: missing \"{key}\"  ({', '.join(sorted(used[key]))})")
    for key in unused:
        print(f"{lang}: not used in code \"{key}\"")
    failed = failed or bool(missing)
print(f"{len(used)} localizable strings in code" + ("; some are missing translations" if failed else "; all translated"))
sys.exit(1 if failed else 0)
PY
