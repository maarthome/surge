#!/usr/bin/env bash
# Build Surge XT as LV2 for the Raspberry Pi devices. Build only - nothing is copied
# to a device here; deploy-surge.sh does that.
#
# Usage (run from anywhere):
#   ./build-surge.sh               update the checkout and build for the Pi 5 (cortex-a76)
#   ./build-surge.sh --pi4         build for the Pi 4 (cortex-a72) instead - this is what
#                                  the PiPedal needs; an a76 build will not run there
#   ./build-surge.sh --pi5 --pi4   build both in one run
#   ./build-surge.sh -?            this help
#
# Options:
#   --pi5            build for the Pi 5 (cortex-a76): pi-Stomp, Zynthian, dev Pi. The default.
#   --pi4            build for the Pi 4 (cortex-a72): the PiPedal. Not built unless asked for.
#   --generic        build untuned aarch64 code that runs on any 64-bit Pi
#   --no-update      skip git pull / submodule update
#   --clean          remove this tuning's build folder first
#   --deps           apt-install the build dependencies
#   --no-swap        don't create the temporary swap file
#   --no-progress    show the raw compiler output instead of the progress bar
#   --with-fx        also build "Surge XT Effects" (off by default)
#   --knobs          also build the old "Surge XT Knobs" plugin (LV2 knobs -> MIDI CC);
#                    obsolete, the pi-Stomp edits Surge XT's patch properties directly
#   --panel-scale N  size of the MOD UI panel, 1.0 = 1100x640 px (default 1.0)
#   --deb            also make a .deb package in ./dist
#   --deb-only       only make the .deb from an existing build, no compiling
#   -?, -h, --help   this help
#
# Environment:
#   JOBS=4           parallel compile jobs (default: all cores)
#   SWAP_GB=6        size of the temporary swap file (default 6)
#   WITH_FX=1        same as --with-fx
#   WITH_KNOBS=1     same as --knobs
#   PANEL_SCALE=N    same as --panel-scale
#   DEB_LV2_DIR=DIR  LV2 folder the .deb installs into (default /usr/lib/lv2)
#
# Build folders, one per tuning, so the two never overwrite each other:
#   Pi 5      build-lv2-a76/surge_xt_products
#   Pi 4      build-lv2-a72/surge_xt_products
#   generic   build-lv2-generic/surge_xt_products
#
# A temporary swap file is created for the build and always removed again when the
# script ends (also on error or Ctrl+C). Needs sudo.

set -euo pipefail

BRANCH="My_adaptions"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
JOBS="${JOBS:-$(nproc)}"
SWAP_GB="${SWAP_GB:-6}"
SWAP_FILE="/var/swap-surge-build"
SWAP_ACTIVE=0

DO_UPDATE=1
DO_CLEAN=0
DO_DEPS=0
DO_SWAP=1
DO_BUILD=1
DO_DEB=0
WITH_FX="${WITH_FX:-0}"
WITH_KNOBS="${WITH_KNOBS:-0}"
PANEL_SCALE="${PANEL_SCALE:-1.0}"
DEB_LV2_DIR="${DEB_LV2_DIR:-/usr/lib/lv2}"
PROGRESS=1
TUNINGS=()

usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; }

while [[ $# -gt 0 ]]; do
  arg="$1"; shift
  case "$arg" in
    --pi5)       TUNINGS+=(a76) ;;
    --pi4)       TUNINGS+=(a72) ;;
    --generic)   TUNINGS+=(generic) ;;
    --no-update) DO_UPDATE=0 ;;
    --clean)     DO_CLEAN=1 ;;
    --deps)      DO_DEPS=1 ;;
    --no-swap)   DO_SWAP=0 ;;
    --no-progress) PROGRESS=0 ;;
    --with-fx)   WITH_FX=1 ;;
    --knobs)     WITH_KNOBS=1 ;;
    --no-knobs)  WITH_KNOBS=0 ;;
    --deb)       DO_DEB=1 ;;
    --deb-only)  DO_DEB=1; DO_BUILD=0; DO_UPDATE=0; DO_SWAP=0 ;;
    --panel-scale)
      [[ $# -gt 0 ]] || { echo "--panel-scale needs a number" >&2; exit 1; }
      PANEL_SCALE="$1"; shift ;;
    --panel-scale=*) PANEL_SCALE="${arg#--panel-scale=}" ;;
    '-?'|-h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; echo "Try: $(basename "$0") -?" >&2; exit 1 ;;
  esac
done

# No tuning asked for means the Pi 5 one. The Pi 4 build is never implied: it is only
# for the PiPedal, and building both by default would double every build.
[[ ${#TUNINGS[@]} -gt 0 ]] || TUNINGS=(a76)

if ! awk -v s="$PANEL_SCALE" 'BEGIN{exit !(s ~ /^[0-9]+(\.[0-9]+)?$/ && s >= 0.5 && s <= 3)}'; then
  echo "--panel-scale must be a number between 0.5 and 3 (got: $PANEL_SCALE)" >&2; exit 1
fi

# Which plugins to build: Surge XT always, the others only on request
BUNDLES=("Surge XT.lv2")
BUILD_TARGETS=(surge-xt_LV2)
[[ "$WITH_KNOBS" == "1" ]] && BUNDLES+=("Surge XT Knobs.lv2")
if [[ "$WITH_FX" == "1" ]]; then
  BUNDLES+=("Surge XT Effects.lv2")
  BUILD_TARGETS+=(surge-fx_LV2)
fi

cpu_of()     { case "$1" in a76) echo cortex-a76 ;; a72) echo cortex-a72 ;; *) echo "" ;; esac; }
builddir_of() { echo "$REPO_DIR/build-lv2-$1"; }
device_of()  { case "$1" in a76) echo "pi-Stomp, Zynthian, dev Pi" ;; a72) echo "PiPedal" ;; *) echo "any 64-bit Pi" ;; esac; }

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
    git stash push -m "build-surge autostash $(date +%F_%T)"
  fi
  git fetch origin
  git checkout "$BRANCH"
  git pull --ff-only origin "$BRANCH"
  echo "==> Updating submodules"
  git submodule sync --recursive
  git submodule update --init --recursive
fi

build_with_progress() {
  # Runs the build and shows a progress bar (needs the [ 42%] or [42/100] lines that make and
  # ninja print). The complete output goes to build.log; on failure the end of it is shown.
  local build_dir="$1"
  local log="$build_dir/build.log" rc=0
  local cmd=(cmake --build "$build_dir" --config Release --target "${BUILD_TARGETS[@]}" -j "$JOBS")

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
# hosts we point at it read thousands of presets (deploy-surge.sh adds the rdfs:seeAlso line).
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
  local bundle="$1" cpu_flags="$2"
  local src="$REPO_DIR/resources/lv2-knobs"
  local sdk="$REPO_DIR/libs/JUCE/modules/juce_audio_processors_headless/format_types/LV2_SDK/lv2"
  [[ -d "$sdk" ]] || sdk="$REPO_DIR/libs/JUCE/modules/juce_audio_processors/format_types/LV2_SDK/lv2"
  echo "==> Building Surge XT Knobs"
  rm -rf "$bundle"
  python3 "$src/gen-knobs.py" "$bundle" >/dev/null
  # shellcheck disable=SC2086  # splitting cpu_flags into separate words is intended
  gcc -O2 $cpu_flags -Wall -shared -fPIC -I"$sdk" -I"$bundle" "$src/surge_xt_knobs.c" -o "$bundle/surge_xt_knobs.so" -lm
  rm -f "$bundle/knobs.h"
}

make_deb() {
  # Packages a finished build (plugins, MOD panel, factory data) as a .deb:
  #   $DEB_LV2_DIR/Surge XT.lv2 etc, and /usr/share/surge-xt for the factory data
  local tuning="$1"
  local build_dir products
  build_dir="$(builddir_of "$tuning")"
  products="$build_dir/surge_xt_products"
  command -v dpkg-deb >/dev/null || { echo "dpkg-deb not found" >&2; exit 1; }
  [[ -d "$products/Surge XT.lv2" ]] || { echo "No $tuning build found in $products (build first)" >&2; exit 1; }
  [[ "$DEB_LV2_DIR" == /* ]] || { echo "DEB_LV2_DIR must be an absolute path (got: $DEB_LV2_DIR)" >&2; exit 1; }
  install_modgui "$products/Surge XT.lv2"
  split_presets "$products/Surge XT.lv2"

  local arch ver pkg stage out
  arch="$(dpkg --print-architecture)"
  ver="1.0+$(date +%Y%m%d).$(git -C "$REPO_DIR" rev-parse --short HEAD)"
  pkg="surge-xt-lv2-mod"
  stage="$(mktemp -d)"
  out="$REPO_DIR/dist/${pkg}_${ver}_${arch}-${tuning}.deb"

  local deb_tuning_note="" deb_cpu
  deb_cpu="$(cpu_of "$tuning")"
  if [[ -n "$deb_cpu" ]]; then
    deb_tuning_note="
 Built with -mcpu=$deb_cpu, so it needs that core or newer (cortex-a76 = Raspberry Pi 5,
 cortex-a72 = Raspberry Pi 4)."
  fi

  echo "==> Building $out"
  mkdir -p "$stage/DEBIAN" "$stage$DEB_LV2_DIR" "$stage/usr/share/surge-xt" "$REPO_DIR/dist"
  for bundle in "${BUNDLES[@]}"; do
    [[ -d "$products/$bundle" ]] && cp -R "$products/$bundle" "$stage$DEB_LV2_DIR/"
  done
  cp -R "$REPO_DIR/resources/data/." "$stage/usr/share/surge-xt/"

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

add_swap() {
  # Clean up a leftover file from an interrupted earlier run
  if grep -qx "$SWAP_FILE" < <(swapon --show=NAME --noheadings); then
    sudo swapoff "$SWAP_FILE"
  fi
  sudo rm -f "$SWAP_FILE"

  local free_gb
  free_gb=$(( $(df --output=avail -k "$(dirname "$SWAP_FILE")" | tail -1) / 1024 / 1024 ))
  if (( free_gb < SWAP_GB + 2 )); then
    echo "Not enough free disk space for ${SWAP_GB} GB swap (${free_gb} GB free). Use --no-swap or SWAP_GB=<smaller>." >&2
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
}

drop_stale_cache() {
  # CMake records the source and binary paths in CMakeCache.txt. Moving the checkout (as
  # ~/git -> ~/git/maarthome did) makes every later configure fail until the cache is gone.
  local build_dir="$1" cached
  [[ -f "$build_dir/CMakeCache.txt" ]] || return 0
  cached="$(sed -n 's/^CMAKE_HOME_DIRECTORY:INTERNAL=//p' "$build_dir/CMakeCache.txt" | head -1)"
  if [[ -n "$cached" && "$cached" != "$REPO_DIR" ]]; then
    echo "==> Build folder was configured for $cached, now $REPO_DIR - removing it"
    rm -rf "$build_dir"
  fi
}

build_one() {
  local tuning="$1"
  local build_dir products cpu cpu_flags=""
  build_dir="$(builddir_of "$tuning")"
  products="$build_dir/surge_xt_products"
  cpu="$(cpu_of "$tuning")"

  echo
  echo "############ $tuning build  ($(device_of "$tuning")) ############"

  [[ $DO_CLEAN -eq 0 ]] || { echo "==> Removing $build_dir"; rm -rf "$build_dir"; }
  drop_stale_cache "$build_dir"

  local juce_dir="$REPO_DIR/libs/JUCE"
  local juce_patch="$REPO_DIR/resources/patches/juce-lv2-control-ports.patch"
  # Surge XT's controls reach the pi-Stomp as LV2 patch properties now; take the old
  # control-port patch out
  if git -C "$juce_dir" apply --check -R "$juce_patch" 2>/dev/null; then
    echo "==> Removing the obsolete JUCE control-port patch"
    git -C "$juce_dir" apply -R "$juce_patch"
  fi
  rm -f "$juce_dir/modules/juce_audio_plugin_client/surge_lv2_controls.h"

  # -Wno-psabi silences GCC's vector-argument notes, as upstream's cmake/arm-native.cmake does.
  # Changing these flags between runs makes CMake reconfigure, which rebuilds everything - which
  # is why each tuning gets its own build folder.
  if [[ -n "$cpu" && "$(uname -m)" == "aarch64" ]]; then
    if echo 'int main(){}' | ${CXX:-c++} "-mcpu=$cpu" -Wno-psabi -x c++ -c - -o /dev/null 2>/dev/null; then
      cpu_flags="-mcpu=$cpu -Wno-psabi"
      echo "==> Tuning for -mcpu=$cpu (needs that core or newer to run)"
    else
      echo "==> The compiler does not accept -mcpu=$cpu, building generic"
    fi
  else
    echo "==> Untuned build, runs on any 64-bit Pi"
  fi

  echo "==> Configuring (LV2 on, standalone and VST3 off)"
  cmake -S "$REPO_DIR" -B "$build_dir" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_FLAGS="$cpu_flags" \
    -DCMAKE_CXX_FLAGS="$cpu_flags" \
    -DSURGE_BUILD_LV2=TRUE \
    -DSURGE_SKIP_VST3=TRUE \
    -DSURGE_SKIP_STANDALONE=TRUE

  echo "==> Building ${BUNDLES[*]} with $JOBS jobs (this takes a while on a Pi)"
  build_with_progress "$build_dir"

  [[ "$WITH_KNOBS" != "1" ]] || build_knobs "$products/Surge XT Knobs.lv2" "$cpu_flags"
  install_modgui "$products/Surge XT.lv2"
  split_presets "$products/Surge XT.lv2"

  echo "==> $tuning build ready: $products"
}

if [[ $DO_BUILD -eq 1 ]]; then
  [[ $DO_SWAP -eq 0 ]] || add_swap
  for tuning in "${TUNINGS[@]}"; do
    build_one "$tuning"
  done
  [[ $DO_SWAP -eq 0 ]] || remove_swap
fi

if [[ $DO_DEB -eq 1 ]]; then
  for tuning in "${TUNINGS[@]}"; do
    make_deb "$tuning"
  done
fi

echo
echo "==> Done. Commit: $(git rev-parse --short HEAD)"
for tuning in "${TUNINGS[@]}"; do
  echo "    $tuning -> $(builddir_of "$tuning")/surge_xt_products   ($(device_of "$tuning"))"
done
echo "    Nothing was copied to a device. Run ./deploy-surge.sh for that."
