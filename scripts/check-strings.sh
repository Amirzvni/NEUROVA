#!/bin/bash
# Fails if English and Persian string tables have different keys, or if code uses a key missing from them.
set -euo pipefail
cd "$(dirname "$0")/.."
R=App/Resources
keys() { grep -oE '^"[^"]+"' "$1" | tr -d '"' | sort -u; }
plutil -lint -s $R/en.lproj/Localizable.strings $R/fa.lproj/Localizable.strings
if ! diff <(keys $R/en.lproj/Localizable.strings) <(keys $R/fa.lproj/Localizable.strings) >/dev/null; then
  echo "en/fa string keys differ:"; diff <(keys $R/en.lproj/Localizable.strings) <(keys $R/fa.lproj/Localizable.strings) || true; exit 1
fi
used=$(grep -rhoE --include='*.swift' '(s|strings)\("[a-zA-Z0-9_.]+"' App | sed -E 's/.*\("//; s/"$//' | sort -u)
missing=$(comm -23 <(echo "$used") <(keys $R/en.lproj/Localizable.strings))
if [ -n "$missing" ]; then echo "keys used in code but missing: $missing"; exit 1; fi
echo "strings OK ($(keys $R/en.lproj/Localizable.strings | wc -l | tr -d ' ') keys, en = fa)"
