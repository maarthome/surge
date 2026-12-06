#!/usr/bin/env bash
#------------------------------------------------------------------------------
# Rescan one plugin's LV2 presets on the Zynthian.
#
# Rewrites only that plugin's cache (/zynthian/config/jalv/presets_<name>.json);
# every other plugin's cache and the engines database are left alone. Zynthian
# builds those caches from the bundle's TTLs rather than reading them live, so
# this is what makes new presets appear without regenerating everything.
#
#   ./zynthian-rescan-presets.sh                 # Surge XT
#   ./zynthian-rescan-presets.sh <uri> [<uri>…]  # any installed plugin
#   ZYNTHIAN=root@zynthian.local                 # ssh target
#
# Run it on the Zynthian itself and it works there directly; anywhere else it
# goes over ssh to $ZYNTHIAN, default root@zynthian.local.
#
# A plugin only reports presets its manifest.ttl declares or points at with
# rdfs:seeAlso, so a scan cannot find presets the bundle does not declare.
#------------------------------------------------------------------------------
set -euo pipefail

ZYNTHIAN="${ZYNTHIAN:-}"
if [[ -z "$ZYNTHIAN" ]]; then
  # On the device itself there is nothing to ssh to
  if [[ -f /zynthian/config/zynthian_envars.sh ]]; then
    ZYNTHIAN=local
  else
    ZYNTHIAN=root@zynthian.local
  fi
fi

uris=("$@")
[[ ${#uris[@]} -gt 0 ]] || uris=("https://surge-synthesizer.github.io/lv2/surge-xt")

read -r -d '' body <<'REMOTE' || true
set -e
source /zynthian/config/zynthian_envars.sh >/dev/null 2>&1
cd /tmp
cat > /tmp/zyn_rescan.py <<'PY'
import importlib.util
import logging
import os
import sys

logging.disable(logging.INFO)
spec = importlib.util.spec_from_file_location(
    "zl", f"{os.environ['ZYNTHIAN_UI_DIR']}/zyngine/zynthian_lv2.py")
zl = importlib.util.module_from_spec(spec)
spec.loader.exec_module(zl)

uri = sys.argv[1]
info = zl.generate_plugin_presets_cache(uri) or {}
presets = sum(len(v.get("presets", [])) for v in info.values())
banks = sum(1 for v in info.values() if v.get("presets"))
print(f"    {uri}: {presets} presets in {banks} banks")
if presets <= 1:
    print("    (the bundle declares no presets; its manifest.ttl needs them, or an"
          " rdfs:seeAlso line pointing at the file that holds them)")
PY
for uri in $ZYN_URIS; do
  python3 /tmp/zyn_rescan.py "$uri"
done
rm -f /tmp/zyn_rescan.py
REMOTE

if [[ "$ZYNTHIAN" == "local" ]]; then
  echo "==> Rescanning presets on this Zynthian"
  ZYN_URIS="${uris[*]}" bash -c "$body"
else
  echo "==> Rescanning presets on $ZYNTHIAN"
  ssh "$ZYNTHIAN" "ZYN_URIS='${uris[*]}' bash -s" <<<"$body"
fi
