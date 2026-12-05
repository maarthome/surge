#!/usr/bin/env bash
# Update the local checkout and build Surge XT as LV2 on a Raspberry Pi 5 (aarch64).
#
# Usage (run from anywhere):
#   ./build-lv2-pi.sh              update, build, install to ~/.lv2
#   ./build-lv2-pi.sh --no-update  skip git pull / submodule update
#   ./build-lv2-pi.sh --clean      remove the build folder first
#   ./build-lv2-pi.sh --deps       also apt-install build dependencies
#   ./build-lv2-pi.sh --no-swap    don't create the temporary swap file
#   ./build-lv2-pi.sh --deploy     also copy the plugins to the pi-Stomp
#   ./build-lv2-pi.sh --zynthian   also copy the plugins to the Zynthian (can be combined with --deploy)
#   ./build-lv2-pi.sh --deploy-only  only copy (no update/build)
#   ./build-lv2-pi.sh --deb        also make a .deb package in ./dist
#   ./build-lv2-pi.sh --deb-only   only make the .deb from the existing build
#   --with-fx                      also build/install "Surge XT Effects" (off by default)
#                                  (also settable as WITH_FX=1)
#   --x11                          with --deploy: also install the "GUI" switch helper (VNC + web page)
#                                  on the pi-Stomp: apt xvfb x11vnc novnc websockify jalv matchbox + a service
#                                  (also settable as WITH_X11=1)
#   --knobs                        also build/install the old "Surge XT Knobs" plugin (LV2 knobs -> MIDI CC);
#                                  off by default, the pi-Stomp edits Surge XT's patch properties directly (WITH_KNOBS=1)
#   --patches / --no-patches       install the patches + wavetables or not (default: asks, and installs
#                                  them when you don't answer within 20 seconds; INSTALL_PATCHES=1|0)
#   --no-tune                      don't tune for the Raspberry Pi 5 CPU (-mcpu=cortex-a76); use this for a
#                                  build that must also run on an older Pi (TUNE_PI5=0), or
#                                  TUNE_CPU=cortex-a72 to tune for that core instead
#   --no-progress                  show the raw compiler output instead of the progress bar
#   --panel-scale N                size of the MOD UI panel, 1.0 = 1100x640 px (default 1.0)
#                                  (also settable as PANEL_SCALE=N)
#   --lv2-dir DIR                  where the .lv2 plugin folders go (default ~/.lv2)
#                                  only the plugins; patches/wavetables keep their own folder
#                                  (also settable as LV2_DIR=DIR)
#   PISTOMP=pistomp@pistomp.local  pi-Stomp ssh target (this is the default)
#   ZYNTHIAN=root@zynthian.local   Zynthian ssh target (this is the default)
#   ZYN_LV2_DIR=/usr/local/lib/lv2 where the bundles go on the Zynthian
#   ZYN_DATA_DIR=/usr/local/share/surge-xt       where the factory patches go on the Zynthian
#   JOBS=2 ./build-lv2-pi.sh       change parallel jobs (default: all cores)
#   SWAP_GB=8 ./build-lv2-pi.sh    change temporary swap size (default 6)
#
# A temporary swap file is created for the build and always removed again
# when the script ends (also on error or Ctrl+C). Needs sudo.

set -euo pipefail

BRANCH="My_adaptions"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR="$REPO_DIR/build-lv2"
LV2_DIR_EXPLICIT="${LV2_DIR:-}"   # empty = not chosen by the user
LV2_DIR="${LV2_DIR:-$HOME/.lv2}"
DATA_DIR="$HOME/.local/share/surge-xt"
JOBS="${JOBS:-$(nproc)}"
SWAP_GB="${SWAP_GB:-6}"
SWAP_FILE="/var/swap-surge-build"
SWAP_ACTIVE=0
PISTOMP="${PISTOMP:-pistomp@pistomp.local}"
ZYNTHIAN="${ZYNTHIAN:-root@zynthian.local}"
# Not /usr/lib/lv2: a bundle there shows up twice in Zynthian and it warns about duplicates
ZYN_LV2_DIR="${ZYN_LV2_DIR:-/usr/local/lib/lv2}"
ZYN_DATA_DIR="${ZYN_DATA_DIR:-/usr/local/share/surge-xt}"

DO_UPDATE=1
DO_CLEAN=0
DO_DEPS=0
DO_SWAP=1
DO_DEPLOY=0
DO_ZYNTHIAN=0
DO_BUILD=1
DO_DEB=0
WITH_FX="${WITH_FX:-0}"
WITH_X11="${WITH_X11:-0}"
TUNE_PI5="${TUNE_PI5:-1}"       # Cortex-A76 code generation (Pi 5 only, will not run on a Pi 4)
TUNE_CPU="${TUNE_CPU:-cortex-a76}"   # the -mcpu name; cortex-a72 for a Pi 4
WITH_KNOBS="${WITH_KNOBS:-0}"   # MIDI-CC Knobs plugin; obsolete, the pi-Stomp edits Surge XT directly
PANEL_SCALE="${PANEL_SCALE:-1.0}"
PROGRESS=1
INSTALL_PATCHES="${INSTALL_PATCHES:-ask}"
while [[ $# -gt 0 ]]; do
  arg="$1"; shift
  case "$arg" in
    --no-update) DO_UPDATE=0 ;;
    --clean)     DO_CLEAN=1 ;;
    --deps)      DO_DEPS=1 ;;
    --no-swap)   DO_SWAP=0 ;;
    --deploy)    DO_DEPLOY=1 ;;
    --zynthian)  DO_ZYNTHIAN=1 ;;
    --zynthian-only) DO_ZYNTHIAN=1; DO_BUILD=0; DO_UPDATE=0; DO_SWAP=0 ;;
    --deb)       DO_DEB=1 ;;
    --deb-only)  DO_DEB=1; DO_BUILD=0; DO_UPDATE=0; DO_SWAP=0 ;;
    --deploy-only) DO_DEPLOY=1; DO_BUILD=0; DO_UPDATE=0; DO_SWAP=0 ;;
    --lv2-dir)
      [[ $# -gt 0 ]] || { echo "--lv2-dir needs a folder"; exit 1; }
      LV2_DIR_EXPLICIT="$1"; shift ;;
    --with-fx)   WITH_FX=1 ;;
    --patches)   INSTALL_PATCHES=1 ;;
    --no-patches) INSTALL_PATCHES=0 ;;
    --x11)       WITH_X11=1 ;;
    --knobs)     WITH_KNOBS=1 ;;
    --no-knobs)  WITH_KNOBS=0 ;;
    --no-tune)   TUNE_PI5=0 ;;
    --no-progress) PROGRESS=0 ;;
    --panel-scale)
      [[ $# -gt 0 ]] || { echo "--panel-scale needs a number"; exit 1; }
      PANEL_SCALE="$1"; shift ;;
    --panel-scale=*) PANEL_SCALE="${arg#--panel-scale=}" ;;
    --lv2-dir=*) LV2_DIR_EXPLICIT="${arg#--lv2-dir=}" ;;
    -h|--help)   sed -n '2,/^$/p' "$0"; exit 0 ;;
    *) echo "Unknown option: $arg"; exit 1 ;;
  esac
done

if [[ -n "$LV2_DIR_EXPLICIT" ]]; then
  LV2_DIR="${LV2_DIR_EXPLICIT/#\~/$HOME}"
fi

if ! awk -v s="$PANEL_SCALE" 'BEGIN{exit !(s ~ /^[0-9]+(\.[0-9]+)?$/ && s >= 0.5 && s <= 3)}'; then
  echo "--panel-scale must be a number between 0.5 and 3 (got: $PANEL_SCALE)"; exit 1
fi

# Which plugins to build/install: Surge XT always, Surge XT Effects only on request
BUNDLES=("Surge XT.lv2")
BUILD_TARGETS=(surge-xt_LV2)
if [[ "$WITH_KNOBS" == "1" ]]; then
  BUNDLES+=("Surge XT Knobs.lv2")
fi
# Patches + wavetables: ask once, up front. No answer within 20 s (or no terminal) = install them.
if [[ "$INSTALL_PATCHES" == "ask" ]]; then
  INSTALL_PATCHES=1
  if [[ -t 0 ]]; then
    reply=""
    read -r -t 20 -p "Install the patches and wavetables too? [Y/n] (installs in 20 s if you don't answer) " reply || true
    echo
    case "$reply" in [nN]*) INSTALL_PATCHES=0 ;; esac
  fi
fi
[[ "$INSTALL_PATCHES" == "1" ]] && echo "==> Patches and wavetables: will be installed" || echo "==> Patches and wavetables: skipped"

if [[ "$WITH_FX" == "1" ]]; then
  BUNDLES+=("Surge XT Effects.lv2")
  BUILD_TARGETS+=(surge-fx_LV2)
fi

cd "$REPO_DIR"

if [[ $DO_DEPS -eq 1 ]]; then
  echo "==> Installing build dependencies"
  sudo apt-get update
  sudo apt-get install -y build-essential cmake git pkg-config \
    libcairo2-dev libxkbcommon-x11-dev libxkbcommon-dev libxcb-cursor-dev \
    libxcb-keysyms1-dev libxcb-util-dev libxrandr-dev libxinerama-dev \
    libxcursor-dev libasound2-dev libjack-jackd2-dev libfreetype-dev \
    libfontconfig1-dev
fi

if [[ $DO_UPDATE -eq 1 ]]; then
  echo "==> Updating local checkout ($BRANCH)"
  if ! git diff --quiet || ! git diff --cached --quiet; then
    echo "Local uncommitted changes found; stashing them first."
    git stash push -m "build-lv2-pi autostash $(date +%F_%T)"
  fi
  git fetch origin
  git checkout "$BRANCH"
  git pull --ff-only origin "$BRANCH"
  echo "==> Updating submodules"
  git submodule sync --recursive
  git submodule update --init --recursive
fi

if [[ $DO_CLEAN -eq 1 ]]; then
  echo "==> Removing $BUILD_DIR"
  rm -rf "$BUILD_DIR"
fi

build_with_progress() {
  # Runs the build and shows a progress bar (needs the [ 42%] or [42/100] lines that make and
  # ninja print). The complete output goes to build.log; on failure the end of it is shown.
  local log="$BUILD_DIR/build.log" rc=0
  local cmd=(cmake --build "$BUILD_DIR" --config Release --target "${BUILD_TARGETS[@]}" -j "$JOBS")

  if [[ $PROGRESS -eq 0 ]]; then
    "${cmd[@]}"
    return
  fi

  local start=$SECONDS is_tty=0 cols
  [[ -t 1 ]] && is_tty=1
  cols="$(tput cols 2>/dev/null || echo 80)"
  : > "$log"

  set +e
  "${cmd[@]}" 2>&1 | {
    local line p n m e msg bar i filled maxp=0 lastp=-1 width=30 room
    while IFS= read -r line; do
      printf '%s\n' "$line" >> "$log"
      p=-1
      if [[ $line =~ ^\[\ *([0-9]+)%\] ]]; then
        p=${BASH_REMATCH[1]}
      elif [[ $line =~ ^\[([0-9]+)/([0-9]+)\] ]]; then
        n=${BASH_REMATCH[1]}; m=${BASH_REMATCH[2]}
        (( m > 0 )) && p=$(( n * 100 / m ))
      fi

      if (( p >= 0 )); then
        (( p > maxp )) && maxp=$p
        e=$(( SECONDS - start ))
        msg="${line#*] }"
        if [[ $msg =~ ^Building\ [A-Za-z+]+\ object\ (.*) ]]; then
          msg="compiling ${BASH_REMATCH[1]##*/}"
        elif [[ $msg =~ ^Linking\ [A-Za-z+]+\ (shared\ library|shared\ module|static\ library|executable)\ (.*) ]]; then
          msg="linking ${BASH_REMATCH[2]##*/}"
        fi
        if (( is_tty )); then
          filled=$(( maxp * width / 100 )); bar=""
          for (( i = 0; i < width; i++ )); do
            (( i < filled )) && bar+="#" || bar+="."
          done
          room=$(( cols - width - 18 )); (( room < 10 )) && room=10
          printf '\r\033[K[%s] %3d%%  %d:%02d  %s' "$bar" "$maxp" $(( e / 60 )) $(( e % 60 )) "${msg:0:room}"
        elif (( maxp / 10 > lastp / 10 || lastp < 0 )); then
          printf 'build %3d%%  elapsed %d:%02d\n' "$maxp" $(( e / 60 )) $(( e % 60 ))
        fi
        lastp=$maxp
      elif [[ $line =~ (error|Error\ [0-9]|\*\*\*|FAILED|undefined\ reference) ]]; then
        (( is_tty )) && printf '\r\033[K'
        printf '%s\n' "$line"
      fi
    done
    (( is_tty )) && printf '\n'
  }
  rc=${PIPESTATUS[0]}
  set -e

  if [[ $rc -ne 0 ]]; then
    echo "Build failed (exit code $rc). Last lines of $log:"
    tail -n 30 "$log"
    exit "$rc"
  fi
  echo "    full build output: $log"
}

# JUCE writes one preset per program into manifest.ttl; move them to their own file so only the
# hosts we point at it read thousands of presets (deploy_zynthian adds the rdfs:seeAlso line).
split_presets() {
  local bundle="$1"
  [[ -d "$bundle" ]] || return 0
  python3 "$REPO_DIR/resources/lv2-presets/split-presets.py" "$bundle"
}

install_modgui() {
  # Adds the MOD UI panel (resources/modgui/surge-xt) to the built "Surge XT.lv2" bundle
  local bundle="$1"
  local src="$REPO_DIR/resources/modgui/surge-xt"
  local dst="$bundle/modgui"
  echo "==> Adding MOD UI panel to $(basename "$bundle")"
  mkdir -p "$dst"
  cp "$src/icon-surge-xt.html" "$src/screenshot-surge-xt.png" "$src/thumbnail-surge-xt.png" "$dst/"
  python3 "$src/scale-css.py" "$src/stylesheet-surge-xt.css" "$dst/stylesheet-surge-xt.css" "$PANEL_SCALE"
  echo "    panel scale: $PANEL_SCALE"
  python3 "$src/gen-patchlist.py" "$REPO_DIR/resources/data" \
     "$src/javascript-surge-xt.js" "$dst/javascript-surge-xt.js" "$bundle/surge-patches.json"
  cp "$src/modgui.ttl" "$bundle/modgui.ttl"
  if ! grep -q "modgui.ttl" "$bundle/manifest.ttl"; then
    printf '\n<https://surge-synthesizer.github.io/lv2/surge-xt>\n    rdfs:seeAlso <modgui.ttl> .\n' >> "$bundle/manifest.ttl"
  fi
}

build_knobs() {
  # "Surge XT Knobs": a small plain-C LV2 plugin with 24 control ports that sends MIDI CCs, so the
  # pi-Stomp display and knobs can edit Surge XT (the JUCE plugin itself has no control ports)
  local bundle="$1"
  local src="$REPO_DIR/resources/lv2-knobs"
  local sdk="$REPO_DIR/libs/JUCE/modules/juce_audio_processors_headless/format_types/LV2_SDK/lv2"
  [[ -d "$sdk" ]] || sdk="$REPO_DIR/libs/JUCE/modules/juce_audio_processors/format_types/LV2_SDK/lv2"
  echo "==> Building Surge XT Knobs"
  rm -rf "$bundle"
  python3 "$src/gen-knobs.py" "$bundle" >/dev/null
  # shellcheck disable=SC2086  # splitting CPU_FLAGS into separate words is intended
  gcc -O2 ${CPU_FLAGS:-} -Wall -shared -fPIC -I"$sdk" -I"$bundle" "$src/surge_xt_knobs.c" -o "$bundle/surge_xt_knobs.so" -lm
  rm -f "$bundle/knobs.h"
}

make_deb() {
  # Packages the finished build (plugins, MOD panel, factory data) as a .deb:
  #   <lv2 dir>/Surge XT.lv2, <lv2 dir>/Surge XT Effects.lv2 (default /usr/lib/lv2; --lv2-dir
  #   changes it), and /usr/share/surge-xt for the factory data
  local products="$BUILD_DIR/surge_xt_products"
  command -v dpkg-deb >/dev/null || { echo "dpkg-deb not found"; exit 1; }
  [[ -d "$products/Surge XT.lv2" ]] || { echo "No build found in $products (build first)"; exit 1; }
  install_modgui "$products/Surge XT.lv2"
  split_presets "$products/Surge XT.lv2"

  local arch ver pkg stage out deb_lv2
  deb_lv2="/usr/lib/lv2"
  if [[ -n "$LV2_DIR_EXPLICIT" ]]; then
    [[ "$LV2_DIR" == /* ]] || { echo "For --deb, --lv2-dir must be an absolute path (got: $LV2_DIR)"; exit 1; }
    deb_lv2="$LV2_DIR"
  fi
  arch="$(dpkg --print-architecture)"
  ver="1.0+$(date +%Y%m%d).$(git -C "$REPO_DIR" rev-parse --short HEAD)"
  pkg="surge-xt-lv2-mod"
  stage="$(mktemp -d)"
  out="$REPO_DIR/dist/${pkg}_${ver}_${arch}.deb"

  local deb_tuning_note="" deb_cpu
  deb_cpu="$(sed -n 's/^CMAKE_CXX_FLAGS:STRING=.*-mcpu=\([^ ]*\).*/\1/p' "$BUILD_DIR/CMakeCache.txt" 2>/dev/null)"
  if [[ -n "$deb_cpu" ]]; then
    deb_tuning_note="
 Built with -mcpu=$deb_cpu, so it needs that core or newer (cortex-a76 = Raspberry Pi 5)."
  fi

  echo "==> Building $out"
  mkdir -p "$stage/DEBIAN" "$stage$deb_lv2" "$stage/usr/share/surge-xt" "$REPO_DIR/dist"
  for bundle in "${BUNDLES[@]}"; do
    [[ -d "$products/$bundle" ]] && cp -r "$products/$bundle" "$stage$deb_lv2/"
  done
  cp -r "$REPO_DIR/resources/data/." "$stage/usr/share/surge-xt/"

  cat > "$stage/DEBIAN/control" <<CONTROL
Package: $pkg
Version: $ver
Architecture: $arch
Maintainer: maarthome <maarthome@users.noreply.github.com>
Section: sound
Priority: optional
Depends: libasound2t64 | libasound2, libfreetype6, libx11-6, libxrandr2, libxinerama1, libxcursor1
Conflicts: surge-xt-lv2
Description: Surge XT LV2 plugins with a MOD UI panel (My_adaptions fork)
 Surge XT synthesizer and Surge XT Effects as LV2 plugins, with a custom
 MOD UI panel for playing from a keyboard on a pi-Stomp.$deb_tuning_note
CONTROL

  cat > "$stage/DEBIAN/postinst" <<'POSTINST'
#!/bin/sh
set -e
# Let MOD pick up the new plugins (only if MOD is installed here)
for unit in mod-host mod-ui; do
  if systemctl list-unit-files "$unit.service" >/dev/null 2>&1; then
    systemctl try-restart "$unit" || true
  fi
done
exit 0
POSTINST
  chmod 755 "$stage/DEBIAN/postinst"

  find "$stage" -type d -exec chmod 755 {} +
  dpkg-deb --root-owner-group --build "$stage" "$out" >/dev/null
  rm -rf "$stage"
  echo "==> Done: $out"
  echo "    Install with: sudo apt install \"$out\""
}

# Nothing here touches saved presets or snapshots: user LV2 presets live outside the bundle, the
# factory data copy adds files without deleting, and an already-registered plugin keeps its engines
# database entry (only lv2.stamp is touched, which is how zynthian-ui reloads its LV2 data).
#
# Zynthian keeps its own engines database; a bundle that is only copied in stays invisible until
# regenerate_engines_db.sh has seen it, and it is added disabled, so the first install enables it
# too. Later updates only need lv2.stamp touched. Same steps as zynthian-ui's own installer.
deploy_zynthian() {
  local products="$BUILD_DIR/surge_xt_products"
  echo "==> Deploying to Zynthian ($ZYNTHIAN)"
  echo "    LV2 folder on Zynthian: $ZYN_LV2_DIR"
  echo "    leaving presets, snapshots and the engines database entry alone"
  ssh "$ZYNTHIAN" "mkdir -p '$ZYN_LV2_DIR' '$ZYN_DATA_DIR'"
  local copied=0
  for bundle in "${BUNDLES[@]}"; do
    if [[ -d "$products/$bundle" ]]; then
      # No --delete: Zynthian's own files may sit in the bundle (a curated TTL from
      # zynthian-data/lv2-custom, presets written into it), and those are not ours to remove
      rsync -as "$products/$bundle/" "$ZYNTHIAN:$ZYN_LV2_DIR/$bundle/"
      echo "    copied $bundle"
      copied=1
    else
      echo "    WARNING: $products/$bundle not found (build first)"
    fi
  done
  if [[ $copied -eq 0 ]]; then
    echo "    nothing copied, skipping the engines database"
    return
  fi
  if [[ "$INSTALL_PATCHES" == "1" ]]; then
    echo "==> Copying factory data (patches, wavetables) to $ZYN_DATA_DIR"
    rsync -as "$REPO_DIR/resources/data/" "$ZYNTHIAN:$ZYN_DATA_DIR/"
  fi
  local uris="https://surge-synthesizer.github.io/lv2/surge-xt"
  [[ "$WITH_FX" == "1" ]] && uris="$uris https://surge-synthesizer.github.io/lv2/surge-xt-fx"
  # lilv only reads presets the manifest points at, and the rsync above just replaced the
  # manifest with the build's own. Add the line back, for the Zynthian alone: the pi-Stomp's
  # mod-ui would otherwise list every patch as a preset.
  echo "==> Pointing the manifest at factory_presets.ttl"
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

  echo "==> Registering with Zynthian's engines database"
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
  echo "==> Refreshing Zynthian's preset cache"
  ssh "$ZYNTHIAN" "ZYN_URI='https://surge-synthesizer.github.io/lv2/surge-xt' bash -s" <<'ZYNCACHE'
set -e
source /zynthian/config/zynthian_envars.sh >/dev/null 2>&1
cd /tmp
python3 - "$ZYN_URI" <<'PY'
import importlib.util, logging, os, sys
logging.disable(logging.INFO)
spec = importlib.util.spec_from_file_location(
    "zl", f"{os.environ['ZYNTHIAN_UI_DIR']}/zyngine/zynthian_lv2.py")
zl = importlib.util.module_from_spec(spec)
spec.loader.exec_module(zl)
info = zl.generate_plugin_presets_cache(sys.argv[1])
banks = [b for b, v in (info or {}).items() if v.get("presets")]
print(f"    {sum(len(v['presets']) for v in (info or {}).values())} presets in {len(banks)} banks")
PY
ZYNCACHE
  echo "    done; a running instance keeps the old code, use Reload in the processor options"
}

deploy_pistomp() {
  local products="$BUILD_DIR/surge_xt_products"
  echo "==> Deploying to pi-Stomp ($PISTOMP)"
  local remote_lv2=".lv2"            # relative to the pi-Stomp user's home
  [[ -n "$LV2_DIR_EXPLICIT" ]] && remote_lv2="$LV2_DIR_EXPLICIT"
  echo "    LV2 folder on pi-Stomp: $remote_lv2"
  ssh "$PISTOMP" "mkdir -p '$remote_lv2' ~/.local/share/surge-xt"
  for bundle in "${BUNDLES[@]}"; do
    if [[ -d "$products/$bundle" ]]; then
      rsync -as --delete "$products/$bundle/" "$PISTOMP:$remote_lv2/$bundle/"
      echo "    copied $bundle"
    else
      echo "    WARNING: $products/$bundle not found (build first)"
    fi
  done
  if [[ "$INSTALL_PATCHES" == "1" ]]; then
    echo "==> Copying factory data (patches, wavetables)"
    rsync -as "$REPO_DIR/resources/data/" "$PISTOMP:.local/share/surge-xt/"
  fi
  if [[ $WITH_X11 -eq 1 ]]; then
    echo "==> Installing the GUI helper (VNC + web page) on the pi-Stomp"
    ssh "$PISTOMP" "mkdir -p ~/.local/share/surge-xt-x11 ~/.config/systemd/user"
    rsync -as "$REPO_DIR/resources/modgui/surge-xt/x11/" "$PISTOMP:.local/share/surge-xt-x11/"
    ssh "$PISTOMP" 'mv ~/.local/share/surge-xt-x11/surge-x11-helper.service ~/.config/systemd/user/ && chmod +x ~/.local/share/surge-xt-x11/surge-x11-*'
    ssh -t "$PISTOMP" 'sudo apt-get install -y --no-remove xvfb x11vnc novnc websockify jalv matchbox-window-manager && sudo loginctl enable-linger "$USER" && systemctl --user daemon-reload && systemctl --user enable --now surge-x11-helper.service && systemctl --user restart surge-x11-helper.service' \
      || echo "    WARNING: GUI helper install failed - see the messages above"
  fi
  echo "==> Restarting MOD on the pi-Stomp so it finds the new plugins"
  ssh -t "$PISTOMP" 'sudo systemctl restart mod-host mod-ui'
}

if [[ $DO_BUILD -eq 1 ]]; then
  remove_swap() {
    if [[ $SWAP_ACTIVE -eq 1 ]]; then
      echo "==> Removing temporary swap file $SWAP_FILE"
      sudo swapoff "$SWAP_FILE" || true
      SWAP_ACTIVE=0
    fi
    if [[ -e "$SWAP_FILE" ]]; then
      sudo rm -f "$SWAP_FILE"
    fi
  }

  if [[ $DO_SWAP -eq 1 ]]; then
    # Clean up a leftover file from an interrupted earlier run
    if swapon --show=NAME --noheadings | grep -qx "$SWAP_FILE"; then
      sudo swapoff "$SWAP_FILE"
    fi
    sudo rm -f "$SWAP_FILE"

    free_gb=$(( $(df --output=avail -k "$(dirname "$SWAP_FILE")" | tail -1) / 1024 / 1024 ))
    if (( free_gb < SWAP_GB + 2 )); then
      echo "Not enough free disk space for ${SWAP_GB} GB swap (${free_gb} GB free). Use --no-swap or SWAP_GB=<smaller>."
      exit 1
    fi

    echo "==> Creating temporary ${SWAP_GB} GB swap file $SWAP_FILE"
    trap remove_swap EXIT
    trap "exit 130" INT TERM
    if ! sudo fallocate -l "${SWAP_GB}G" "$SWAP_FILE" 2>/dev/null; then
      sudo dd if=/dev/zero of="$SWAP_FILE" bs=1M count=$(( SWAP_GB * 1024 )) status=progress
    fi
    sudo chmod 600 "$SWAP_FILE"
    sudo mkswap "$SWAP_FILE" >/dev/null
    sudo swapon "$SWAP_FILE"
    SWAP_ACTIVE=1
    free -h
  fi

  JUCE_DIR="$REPO_DIR/libs/JUCE"
  JUCE_PATCH="$REPO_DIR/resources/patches/juce-lv2-control-ports.patch"
  # Surge XT's controls reach the pi-Stomp as LV2 patch properties now; take the old control-port patch out
  if git -C "$JUCE_DIR" apply --check -R "$JUCE_PATCH" 2>/dev/null; then
    echo "==> Removing the obsolete JUCE control-port patch"
    git -C "$JUCE_DIR" apply -R "$JUCE_PATCH"
  fi
  rm -f "$JUCE_DIR/modules/juce_audio_plugin_client/surge_lv2_controls.h"

  # -Wno-psabi silences GCC's vector-argument notes, as upstream's cmake/arm-native.cmake does.
  # Changing these flags between runs makes CMake reconfigure, which rebuilds everything.
  CPU_FLAGS=""
  if [[ "$TUNE_PI5" == "1" && "$(uname -m)" == "aarch64" ]]; then
    if echo 'int main(){}' | ${CXX:-c++} "-mcpu=$TUNE_CPU" -Wno-psabi -x c++ -c - -o /dev/null 2>/dev/null; then
      CPU_FLAGS="-mcpu=$TUNE_CPU -Wno-psabi"
      echo "==> Tuning for -mcpu=$TUNE_CPU (needs that core or newer to run); --no-tune builds generic"
    else
      echo "==> The compiler does not accept -mcpu=$TUNE_CPU, building generic"
    fi
  fi

  echo "==> Configuring (LV2 on, standalone and VST3 off)"
  cmake -S "$REPO_DIR" -B "$BUILD_DIR" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_FLAGS="$CPU_FLAGS" \
    -DCMAKE_CXX_FLAGS="$CPU_FLAGS" \
    -DSURGE_BUILD_LV2=TRUE \
    -DSURGE_SKIP_VST3=TRUE \
    -DSURGE_SKIP_STANDALONE=TRUE

  echo "==> Building ${BUNDLES[*]} with $JOBS jobs (this takes a while on a Pi)"
  build_with_progress

  PRODUCTS="$BUILD_DIR/surge_xt_products"
  [[ "$WITH_KNOBS" != "1" ]] || build_knobs "$PRODUCTS/Surge XT Knobs.lv2"
  install_modgui "$PRODUCTS/Surge XT.lv2"
  split_presets "$PRODUCTS/Surge XT.lv2"
  echo "==> Installing LV2 bundles to $LV2_DIR"
  SUDO=""
  if [[ -d "$LV2_DIR" ]]; then
    [[ -w "$LV2_DIR" ]] || SUDO="sudo"
  else
    [[ -w "$(dirname "$LV2_DIR")" ]] || SUDO="sudo"
  fi
  [[ -z "$SUDO" ]] || echo "    (needs sudo to write to $LV2_DIR)"
  $SUDO mkdir -p "$LV2_DIR"
  for bundle in "${BUNDLES[@]}"; do
    if [[ -d "$PRODUCTS/$bundle" ]]; then
      $SUDO rm -rf "$LV2_DIR/$bundle"
      $SUDO cp -r "$PRODUCTS/$bundle" "$LV2_DIR/"
      echo "    installed $bundle"
    else
      echo "    WARNING: $PRODUCTS/$bundle not found"
    fi
  done

  if [[ "$INSTALL_PATCHES" == "1" ]]; then
    echo "==> Installing factory data (patches, wavetables) to $DATA_DIR"
    mkdir -p "$DATA_DIR"
    cp -r "$REPO_DIR/resources/data/." "$DATA_DIR/"
  fi
fi

if [[ $DO_DEB -eq 1 ]]; then
  make_deb
fi

if [[ $DO_DEPLOY -eq 1 ]]; then
  deploy_pistomp
fi

if [[ $DO_ZYNTHIAN -eq 1 ]]; then
  deploy_zynthian
fi

echo "==> Done. Commit: $(git rev-parse --short HEAD)"
