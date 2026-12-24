#!/bin/sh
set -eu
SCALE="${1:-}"
case "$SCALE" in
    1|1.0|1.25|1.5|1.75|2|2.0|2.25|2.5|2.75|3|3.0|3.5|4|4.0) ;;
    *)
        # Also accept phosh fractional rational scales like 1.739130... or 2.264150...
        echo "$SCALE" | grep -Eq '^[1-4](\.[0-9]+)?$' || exit 1
        ;;
esac
INI=/etc/phosh/phoc.ini
[ -f "$INI" ] || cp /usr/share/phosh/phoc.ini "$INI"
python3 - "$INI" "$SCALE" <<'PY'
import re, sys
ini_path, scale = sys.argv[1], sys.argv[2]
text = open(ini_path, "r", encoding="utf-8").read()
pattern = r"(^\[output:HWCOMPOSER-1\]\n(?:[^\[]*\n)*?^scale\s*=).*$"
new_text, n = re.subn(pattern, rf"\g<1> {scale}", text, flags=re.MULTILINE)
if n == 0:
    new_text = text.rstrip() + f"\n\n[output:HWCOMPOSER-1]\nscale = {scale}\n"
if new_text != text:
    open(ini_path, "w", encoding="utf-8").write(new_text)
PY
