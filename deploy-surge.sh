#!/usr/bin/env bash
# Install the built Surge XT LV2 bundles on the devices. Deploy only - nothing is
# compiled here; build-surge.sh does that.
#
# Usage (run from anywhere):
#   ./deploy-surge.sh              deploy to every device below
#   ./deploy-surge.sh --pistomp    deploy to the pi-Stomp only (flags can be combined)
#   ./deploy-surge.sh --dry-run    show what would be copied where, and change nothing
#   ./deploy-surge.sh -?           this help
#
# Devices (no flag = all of them):
#   --pistomp     pi-Stomp          pistomp@pistomp.local   needs the Pi 5 build
#   --zynthian    Zynthian          root@zynthian.local     needs the Pi 5 build
#   --pipedal     PiPedal           pipedal@pipedal.local   needs the Pi 4 build
#   --local       this dev Pi 5     no ssh                  needs the Pi 5 build
#
# Where things go:
#   pi-Stomp      plugins   ~/.lv2/Surge XT.lv2                     (PISTOMP_LV2_DIR)
#                 patches   ~/.local/share/surge-xt                  wavetables and presets
#   Zynthian      plugins   /usr/local/lib/lv2/Surge XT.lv2         (ZYN_LV2_DIR)
#                 patches   /usr/local/share/surge-xt               (ZYN_DATA_DIR)
#                 not /usr/lib/lv2: a bundle there shows up twice and Zynthian warns
#   PiPedal       plugins   /usr/lib/lv2/Surge XT.lv2               (PIPEDAL_LV2_DIR, needs sudo)
#                 patches   /usr/share/surge-xt                      (needs sudo)
#   dev Pi 5      plugins   ~/.lv2/Surge XT.lv2                     (LOCAL_LV2_DIR)
#                 patches   ~/.local/share/surge-xt                 (LOCAL_DATA_DIR)
#
# Options:
#   --patches / --no-patches  copy the factory patches and wavetables, or not
#                             (default: ask, and copy them if you don't answer in 20 s)
#   --x11                     with the pi-Stomp: also install the "GUI" button helper
#                             (editor window as a web page over VNC): apt xvfb x11vnc
#                             novnc websockify jalv matchbox + a user service
#   --no-restart              don't restart the host's services after copying
#   --dry-run                 list what would happen, copy nothing
#   -?, -h, --help            this help
#
# Environment:
#   PISTOMP=pistomp@pistomp.local    ssh target, this is the default
#   ZYNTHIAN=root@zynthian.local     ssh target, this is the default
#   PIPEDAL=pipedal@pipedal.local    ssh target, this is the default
#   SSH_TIMEOUT=8                    seconds to wait for a device before skipping it
#
# Every bundle found in the build folder is copied: "Surge XT.lv2" always, plus
# "Surge XT Effects.lv2" and "Surge XT Knobs.lv2" when they were built.
#
# A device that cannot be reached, or has no build for its CPU, is skipped; the others
# still get their copy. What was skipped is listed at the end and the exit code is 1.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PISTOMP="${PISTOMP:-pistomp@pistomp.local}"
ZYNTHIAN="${ZYNTHIAN:-root@zynthian.local}"
PIPEDAL="${PIPEDAL:-pipedal@pipedal.local}"
SSH_TIMEOUT="${SSH_TIMEOUT:-8}"

PISTOMP_LV2_DIR="${PISTOMP_LV2_DIR:-.lv2}"              # relative to the pi-Stomp user's home
PISTOMP_DATA_DIR="${PISTOMP_DATA_DIR:-.local/share/surge-xt}"
# Not /usr/lib/lv2: a bundle there shows up twice in Zynthian and it warns about duplicates
ZYN_LV2_DIR="${ZYN_LV2_DIR:-/usr/local/lib/lv2}"
ZYN_DATA_DIR="${ZYN_DATA_DIR:-/usr/local/share/surge-xt}"
PIPEDAL_LV2_DIR="${PIPEDAL_LV2_DIR:-/usr/lib/lv2}"
PIPEDAL_DATA_DIR="${PIPEDAL_DATA_DIR:-/usr/share/surge-xt}"
LOCAL_LV2_DIR="${LOCAL_LV2_DIR:-$HOME/.lv2}"
LOCAL_DATA_DIR="${LOCAL_DATA_DIR:-$HOME/.local/share/surge-xt}"

WITH_X11=0
DO_RESTART=1
DRY_RUN=0
INSTALL_PATCHES="${INSTALL_PATCHES:-ask}"
TARGETS=()
SKIPPED=()
DONE=()

usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; }

while [[ $# -gt 0 ]]; do
  arg="$1"; shift
  case "$arg" in
    --pistomp)    TARGETS+=(pistomp) ;;
    --zynthian)   TARGETS+=(zynthian) ;;
    --pipedal)    TARGETS+=(pipedal) ;;
    --local)      TARGETS+=(local) ;;
    --patches)    INSTALL_PATCHES=1 ;;
    --no-patches) INSTALL_PATCHES=0 ;;
    --x11)        WITH_X11=1 ;;
    --no-restart) DO_RESTART=0 ;;
    --dry-run)    DRY_RUN=1 ;;
    '-?'|-h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; echo "Try: $(basename "$0") -?" >&2; exit 1 ;;
  esac
done

[[ ${#TARGETS[@]} -gt 0 ]] || TARGETS=(pistomp zynthian pipedal local)

run() { if [[ $DRY_RUN -eq 1 ]]; then echo "    would run: $*"; else "$@"; fi; }

skip() { SKIPPED+=("$1: $2"); echo "    SKIPPED - $2"; }

using_line() { echo "    using $(basename "$(dirname "$1")")"; }

# Which build folder a device needs: the Pi 4 cannot run cortex-a76 code, and an untuned
# build runs anywhere, so it stands in for either.
products_for() {
  local target="$1" t
  local -a order
  case "$target" in
    pipedal) order=(a72 generic) ;;
    *)       order=(a76 generic) ;;
  esac
  for t in "${order[@]}"; do
    if [[ -d "$REPO_DIR/build-lv2-$t/surge_xt_products/Surge XT.lv2" ]]; then
      echo "$REPO_DIR/build-lv2-$t/surge_xt_products"
      return 0
    fi
  done
  return 1
}

missing_build_hint() {
  case "$1" in
    pipedal) echo "no Pi 4 build found - run ./build-surge.sh --pi4" ;;
    *)       echo "no Pi 5 build found - run ./build-surge.sh" ;;
  esac
}

bundles_in() {
  local products="$1" b
  for b in "Surge XT.lv2" "Surge XT Effects.lv2" "Surge XT Knobs.lv2"; do
    [[ -d "$products/$b" ]] && printf '%s\n' "$b"
  done
}

reachable() {
  local ssh_target="$1"
  [[ $DRY_RUN -eq 1 ]] && return 0
  ssh -o BatchMode=yes -o ConnectTimeout="$SSH_TIMEOUT" -o StrictHostKeyChecking=accept-new \
      "$ssh_target" true 2>/dev/null
}

# Patches and wavetables: ask once, up front. No answer within 20 s (or no terminal) = copy them.
if [[ "$INSTALL_PATCHES" == "ask" ]]; then
  INSTALL_PATCHES=1
  if [[ -t 0 ]]; then
    reply=""
    read -r -t 20 -p "Copy the patches and wavetables too? [Y/n] (copies in 20 s if you don't answer) " reply || true
    echo
    case "$reply" in [nN]*) INSTALL_PATCHES=0 ;; esac
  fi
fi
[[ "$INSTALL_PATCHES" == "1" ]] && echo "==> Patches and wavetables: will be copied" || echo "==> Patches and wavetables: skipped"

deploy_pistomp() {
  local products="$1" bundle
  echo "==> pi-Stomp ($PISTOMP)"
  using_line "$products"
  echo "    plugins -> ~/$PISTOMP_LV2_DIR"
  run ssh "$PISTOMP" "mkdir -p '$PISTOMP_LV2_DIR' '$PISTOMP_DATA_DIR'"
  while read -r bundle; do
    run rsync -as --delete "$products/$bundle/" "$PISTOMP:$PISTOMP_LV2_DIR/$bundle/"
    echo "    copied $bundle"
  done < <(bundles_in "$products")
  if [[ "$INSTALL_PATCHES" == "1" ]]; then
    echo "    patches -> ~/$PISTOMP_DATA_DIR"
    run rsync -as "$REPO_DIR/resources/data/" "$PISTOMP:$PISTOMP_DATA_DIR/"
  fi
  if [[ $WITH_X11 -eq 1 ]]; then
    echo "    installing the GUI helper (VNC + web page)"
    run ssh "$PISTOMP" "mkdir -p ~/.local/share/surge-xt-x11 ~/.config/systemd/user"
    run rsync -as "$REPO_DIR/resources/modgui/surge-xt/x11/" "$PISTOMP:.local/share/surge-xt-x11/"
    run ssh "$PISTOMP" 'mv ~/.local/share/surge-xt-x11/surge-x11-helper.service ~/.config/systemd/user/ && chmod +x ~/.local/share/surge-xt-x11/surge-x11-*'
    run ssh -t "$PISTOMP" 'sudo apt-get install -y --no-remove xvfb x11vnc novnc websockify jalv matchbox-window-manager && sudo loginctl enable-linger "$USER" && systemctl --user daemon-reload && systemctl --user enable --now surge-x11-helper.service && systemctl --user restart surge-x11-helper.service' \
      || echo "    WARNING: GUI helper install failed - see the messages above"
  fi
  if [[ $DO_RESTART -eq 1 ]]; then
    echo "    restarting mod-host and mod-ui"
    run ssh -t "$PISTOMP" 'sudo systemctl restart mod-host mod-ui'
  fi
}

# Nothing here touches saved presets or snapshots: user LV2 presets live outside the bundle, the
# factory data copy adds files without deleting, and an already-registered plugin keeps its engines
# database entry (only lv2.stamp is touched, which is how zynthian-ui reloads its LV2 data).
#
# Zynthian keeps its own engines database; a bundle that is only copied in stays invisible until
# regenerate_engines_db.sh has seen it, and it is added disabled, so the first install enables it
# too. Later updates only need lv2.stamp touched. Same steps as zynthian-ui's own installer.
deploy_zynthian() {
  local products="$1" bundle uris
  echo "==> Zynthian ($ZYNTHIAN)"
  using_line "$products"
  echo "    plugins -> $ZYN_LV2_DIR"
  echo "    leaving presets, snapshots and the engines database entry alone"
  run ssh "$ZYNTHIAN" "mkdir -p '$ZYN_LV2_DIR' '$ZYN_DATA_DIR'"
  while read -r bundle; do
    # No --delete: Zynthian's own files may sit in the bundle (a curated TTL from
    # zynthian-data/lv2-custom, presets written into it), and those are not ours to remove
    run rsync -as "$products/$bundle/" "$ZYNTHIAN:$ZYN_LV2_DIR/$bundle/"
    echo "    copied $bundle"
  done < <(bundles_in "$products")
  if [[ "$INSTALL_PATCHES" == "1" ]]; then
    echo "    patches -> $ZYN_DATA_DIR"
    run rsync -as "$REPO_DIR/resources/data/" "$ZYNTHIAN:$ZYN_DATA_DIR/"
  fi

  uris="https://surge-synthesizer.github.io/lv2/surge-xt"
  [[ -d "$products/Surge XT Effects.lv2" ]] && uris="$uris https://surge-synthesizer.github.io/lv2/surge-xt-fx"

  if [[ $DRY_RUN -eq 1 ]]; then
    echo "    would point the manifest at factory_presets.ttl and register with the engines database"
    return
  fi

  # lilv only reads presets the manifest points at, and the rsync above just replaced the
  # manifest with the build's own. Add the line back, for the Zynthian alone: the pi-Stomp's
  # mod-ui would otherwise list every patch as a preset.
  echo "    pointing the manifest at factory_presets.ttl"
  # shellcheck disable=SC2087  # unquoted on purpose: $ZYN_LV2_DIR must expand here, not there
  ssh "$ZYNTHIAN" "bash -s" <<ZYNPRESETS
set -e
cd "$ZYN_LV2_DIR/Surge XT.lv2"
if [ ! -f factory_presets.ttl ]; then
  echo "    no factory_presets.ttl in the bundle, skipping"
elif grep -q 'rdfs:seeAlso <factory_presets.ttl>' manifest.ttl; then
  echo "    already pointed at it"
else
  sed -i 's#rdfs:seeAlso <dsp.ttl>#rdfs:seeAlso <factory_presets.ttl> ;\n\trdfs:seeAlso <dsp.ttl>#' manifest.ttl
  grep -q 'rdfs:seeAlso <factory_presets.ttl>' manifest.ttl && echo "    added" || echo "    WARNING: could not add the line"
fi
ZYNPRESETS

  echo "    registering with Zynthian's engines database"
  ssh "$ZYNTHIAN" "ZYN_URIS='$uris' bash -s" <<'ZYNEOF'
set -e
source /zynthian/config/zynthian_envars.sh >/dev/null 2>&1
cd /tmp
cat > /tmp/surge_zyn_engines.py <<'PY'
import importlib.util, logging, os, sys
logging.disable(logging.INFO)
spec = importlib.util.spec_from_file_location(
    "zl", f"{os.environ['ZYNTHIAN_UI_DIR']}/zyngine/zynthian_lv2.py")
zl = importlib.util.module_from_spec(spec)
spec.loader.exec_module(zl)
cmd, uri = sys.argv[1], sys.argv[2]
keys = [k for k, i in zl.engines.items() if i.get("URL") == uri]
if cmd == "indb":
    sys.exit(0 if keys else 1)
if not keys:
    print(f"    WARNING: <{uri}> is not in the engines database; check that it loads (lv2info)")
    sys.exit(0)
for key in keys:
    info = zl.engines[key]
    if info.get("ENABLED"):
        print(f"    {key}: already enabled")
        continue
    info["ENABLED"] = True
    info["EDIT"] = max(1, info.get("EDIT", 0))   # a user edit, so regenerations keep it on
    zl.save_engines()
    print(f"    {key}: enabled")
PY
known=1
for uri in $ZYN_URIS; do
  python3 /tmp/surge_zyn_engines.py indb "$uri" || known=0
done
if [ "$known" = "0" ]; then
  echo "    first install: regenerate_engines_db.sh"
  "$ZYNTHIAN_SYS_DIR/sbin/regenerate_engines_db.sh" 2>&1 | grep -v '^DEBUG\|^INFO' | tail -5
  for uri in $ZYN_URIS; do
    python3 /tmp/surge_zyn_engines.py enable "$uri"
  done
else
  echo "    already in the engines database, update only"
fi
touch "$ZYNTHIAN_CONFIG_DIR/lv2.stamp"
rm -f /tmp/surge_zyn_engines.py
ZYNEOF
  # shellcheck disable=SC2086  # splitting $uris into one argument per URI is intended
  ZYNTHIAN="$ZYNTHIAN" "$REPO_DIR/resources/lv2-presets/zynthian-rescan-presets.sh" $uris

  echo "    done; a running instance keeps the old code, use Reload in the processor options"
}

deploy_pipedal() {
  local products="$1" bundle
  echo "==> PiPedal ($PIPEDAL)"
  using_line "$products"
  echo "    plugins -> $PIPEDAL_LV2_DIR (written as root)"
  # /usr/lib/lv2 is root-owned, so rsync runs sudo on the far side
  run ssh "$PIPEDAL" "sudo mkdir -p '$PIPEDAL_LV2_DIR' '$PIPEDAL_DATA_DIR'"
  while read -r bundle; do
    run rsync -as --delete --rsync-path="sudo rsync" \
        "$products/$bundle/" "$PIPEDAL:$PIPEDAL_LV2_DIR/$bundle/"
    echo "    copied $bundle"
  done < <(bundles_in "$products")
  if [[ "$INSTALL_PATCHES" == "1" ]]; then
    echo "    patches -> $PIPEDAL_DATA_DIR"
    run rsync -as --rsync-path="sudo rsync" \
        "$REPO_DIR/resources/data/" "$PIPEDAL:$PIPEDAL_DATA_DIR/"
  fi
  if [[ $DO_RESTART -eq 1 ]]; then
    echo "    restarting pipedald so it rescans the plugins"
    run ssh -t "$PIPEDAL" 'sudo systemctl restart pipedald'
  fi
}

deploy_local() {
  local products="$1" bundle sudo_cmd=""
  echo "==> this dev Pi 5 (no ssh)"
  using_line "$products"
  echo "    plugins -> $LOCAL_LV2_DIR"
  if [[ -d "$LOCAL_LV2_DIR" ]]; then
    [[ -w "$LOCAL_LV2_DIR" ]] || sudo_cmd="sudo"
  else
    [[ -w "$(dirname "$LOCAL_LV2_DIR")" ]] || sudo_cmd="sudo"
  fi
  [[ -z "$sudo_cmd" ]] || echo "    (needs sudo to write to $LOCAL_LV2_DIR)"
  # shellcheck disable=SC2086  # $sudo_cmd is empty or the single word "sudo", by design
  run $sudo_cmd mkdir -p "$LOCAL_LV2_DIR"
  while read -r bundle; do
    # shellcheck disable=SC2086
    run $sudo_cmd rm -rf "$LOCAL_LV2_DIR/$bundle"
    # shellcheck disable=SC2086
    run $sudo_cmd cp -R "$products/$bundle" "$LOCAL_LV2_DIR/"
    echo "    installed $bundle"
  done < <(bundles_in "$products")
  if [[ "$INSTALL_PATCHES" == "1" ]]; then
    echo "    patches -> $LOCAL_DATA_DIR"
    run mkdir -p "$LOCAL_DATA_DIR"
    run cp -R "$REPO_DIR/resources/data/." "$LOCAL_DATA_DIR/"
  fi
  echo "    note: a PiPedal or MOD host running here rescans only after its own restart"
}

for target in "${TARGETS[@]}"; do
  echo
  if ! products="$(products_for "$target")"; then
    echo "==> $target"
    skip "$target" "$(missing_build_hint "$target")"
    continue
  fi
  case "$target" in
    pistomp)  ssh_target="$PISTOMP" ;;
    zynthian) ssh_target="$ZYNTHIAN" ;;
    pipedal)  ssh_target="$PIPEDAL" ;;
    local)    ssh_target="" ;;
  esac
  if [[ -n "$ssh_target" ]] && ! reachable "$ssh_target"; then
    echo "==> $target ($ssh_target)"
    skip "$target" "cannot reach $ssh_target (powered off, or no ssh key?)"
    continue
  fi
  case "$target" in
    pistomp)  deploy_pistomp  "$products" ;;
    zynthian) deploy_zynthian "$products" ;;
    pipedal)  deploy_pipedal  "$products" ;;
    local)    deploy_local    "$products" ;;
  esac
  DONE+=("$target")
done

echo
echo "==> Summary"
[[ ${#DONE[@]} -eq 0 ]] || printf '    deployed: %s\n' "${DONE[*]}"
if [[ ${#SKIPPED[@]} -gt 0 ]]; then
  echo "    skipped:"
  printf '      %s\n' "${SKIPPED[@]}"
  exit 1
fi
echo "    nothing skipped"
