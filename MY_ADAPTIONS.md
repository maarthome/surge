# My adaptions to Surge XT (branch `My_adaptions`)

Fork: `maarthome/surge` of `surge-synthesizer/surge`. Goal: Surge XT as an LV2 plugin in MOD-UI on a
pi-Stomp (Pi 5, Debian trixie, aarch64), controlled from the pi-Stomp display and hardware knobs.
Companion repo: `maarthome/pi-stomp`, branch `My_Changes` (see its `MY_CHANGES.md`).

## 1. What is changed

| Area | Where | What it does |
|---|---|---|
| Build script | `build-surge.sh` | Updates the checkout and builds the LV2 bundles. Pi 5 (`-mcpu=cortex-a76`) by default, `--pi4` for the PiPedal; each tuning in its own `build-lv2-<tuning>` folder. Copies nothing to a device. |
| Deploy script | `deploy-surge.sh` | Installs a finished build on the pi-Stomp, Zynthian, PiPedal and this dev Pi; all four when given no arguments. Asks whether to copy patches/wavetables (copies after 20 s without an answer). A device that is off, or has no build for its CPU, is skipped and listed at the end. |
| MOD panel (web UI in mod-ui) | `resources/modgui/surge-xt/` (`javascript-surge-xt.js`, `stylesheet-surge-xt.css`, `icon-surge-xt.html`) | 1100x640 panel that looks like Surge's own GUI: scene, two filters with their frequency-response curves (F1 orange, F2 blue), mixer, filter and amp envelopes (A=0 goes straight up), macros across the bottom, GUI/bypass buttons top right. Parameters are set directly through `patch_set`, no MIDI. |
| Hardware display (pi-Stomp) | `plugins/surge_xt/__init__.py` in `maarthome/pi-stomp` (see its `MY_CHANGES.md`); `surge-patches.json` written into the bundle by `build-surge.sh` (`resources/modgui/surge-xt/gen-patchlist.py`) | The pi-Stomp edits Surge XT's own LV2 patch properties (`patch_set`), not control ports and not MIDI. Top row = patch picker (category menu, My presets), then 48 parameters in playing order. The values follow patch loads and edits in the Surge GUI. The parameter list and order live in the pi-Stomp repo (`_KNOBS`). |
| GUI switch / VNC editor | `resources/modgui/surge-xt/x11/`, `src/surge-xt/SurgeSynthProcessor.cpp/.h` | The "GUI" button starts the real Surge editor in a VNC/web page on the pi-Stomp. Both instances stay in sync through files in `/tmp/surge-sync` (state stays as it is, preset is not reset to init). Mouse pointer is visible in VNC. |
| Old "Surge XT Knobs" plugin | `resources/lv2-knobs/surge_xt_knobs.c` | Earlier approach (LV2 knobs -> MIDI CC). Obsolete, off by default. `--knobs` / `WITH_KNOBS=1` builds it. |

How the display stays in sync: `SurgeSynthProcessor::syncLoop()` announces every changed Surge parameter to the
host (`sendValueChangedMessageToListeners`, in batches), so mod-ui sends a `patch_set` for each one and the pi-Stomp
updates its rows. The old 48-control-port JUCE patch (`resources/patches/juce-lv2-control-ports.patch`) is obsolete;
`build-surge.sh` takes it out of `libs/JUCE` if it is still applied.

## 2. Procedures

### Build and deploy

Building and deploying are two scripts. Either one with `-?` lists its options; `deploy-surge.sh -?`
also lists the folders every device installs into.

```
cd ~/git/maarthome/surge
JOBS=4 ./build-surge.sh                      # update and build for the Pi 5
./deploy-surge.sh                            # copy to pi-Stomp, Zynthian, PiPedal and this Pi
./deploy-surge.sh --pistomp                  # one device only (flags combine)
./deploy-surge.sh --pistomp --x11            # also (re)install the VNC "GUI" helper there
./deploy-surge.sh --dry-run                  # show what would be copied where, change nothing
JOBS=4 ./build-surge.sh --pi4                # the PiPedal is a Pi 4 and needs its own build
JOBS=4 ./build-surge.sh --pi5 --pi4          # both tunings in one run
```

The PiPedal is the only Pi 4. A plain `build-surge.sh` makes no `cortex-a72` build, so a plain
`deploy-surge.sh` skips the PiPedal and says so at the end (exit code 1); `build-surge.sh --pi4`
first, and it is deployed with the rest.

The Zynthian copy puts the bundles in `/usr/local/lib/lv2` (not `/usr/lib/lv2`, which makes
Zynthian report duplicate plugins) and the factory patches in `/usr/local/share/surge-xt`.
Zynthian only offers plugins that are in its engines database, so the first copy runs
`regenerate_engines_db.sh` and enables Surge there; later copies just touch `lv2.stamp`, which is
how zynthian-ui reloads its LV2 data.

It leaves saved presets and snapshots alone: user LV2 presets live outside the plugin bundle, the
factory-data copy never deletes, the bundle copy runs without `--delete` so a curated TTL from
`zynthian-data/lv2-custom` survives, and a plugin already in the database keeps its entry. A
running instance keeps the old code until you pick Reload in the processor options.

After a deploy mod-host and mod-ui restart. Check on the pi-Stomp:

```
ls ~/.lv2/"Surge XT.lv2"/surge-patches.json          # the patch list the display menu reads
```

### Patches as LV2 presets (zynthian)

An LV2 host builds its preset list from the plugin's programs. Upstream exposes one program for
LV2 (`getNumPrograms()` returns 1 for everything but VST3) and names them `"Program N"`, so a host
sees a single useless preset. This fork exposes `modPatchList` as the program list when
`wrapperType == wrapperType_LV2`, naming each one `"Category/Name"` exactly as
`gen-patchlist.py` does, so the patch list, the `surgext-mod-patch` property and the pedal's
browser all stay in one order. VST3 and standalone keep upstream's MIDI program slots.

JUCE then writes every patch into `manifest.ttl` as a preset.
`resources/lv2-presets/split-presets.py` moves them to `factory_presets.ttl` and adds a
`pset:Bank` per top-level category, with 3rd party banks prefixed `3P ` so they sort apart. The
manifest keeps only one `rdfs:seeAlso` line pointing at that file, and `--zynthian` adds it there
and nowhere else: without it lilv ignores the presets, and with it on the pi-Stomp mod-ui would
list every patch as a preset.

`--zynthian` also refreshes zynthian's own preset cache
(`/zynthian/config/jalv/presets_Surge_XT.json`), which it builds from the TTLs rather than reading
them live, by calling `resources/lv2-presets/zynthian-rescan-presets.sh`. Run that on its own to
rescan without redeploying:

```
./resources/lv2-presets/zynthian-rescan-presets.sh            # Surge XT
./resources/lv2-presets/zynthian-rescan-presets.sh <uri> ...   # any installed plugin
```

It touches only the named plugin's cache; a scan can still only report presets the bundle's
manifest declares or points at. Copied to the Zynthian it runs there directly, without ssh:

```
scp resources/lv2-presets/zynthian-rescan-presets.sh root@zynthian.local:/root/my_scripts/
ssh root@zynthian.local /root/my_scripts/zynthian-rescan-presets.sh
```

### CPU tuning

The default build targets the Pi 5's Cortex-A76 instead of Debian's plain `armv8-a`. Surge's DSP
is SSE intrinsics mapped onto NEON by simde, so this buys A76 scheduling and the armv8.2
instructions, not vectorisation that was missing before: expect single-digit percent, and judge it
by voice count before buffer drops rather than by the flag. The script skips the flag on a
non-aarch64 host and when the compiler rejects it.

```
./build-surge.sh --generic                   # untuned armv8-a, runs on any 64-bit Pi
./build-surge.sh --pi4                       # tune for the Pi 4 (cortex-a72) instead
```

Each tuning has its own build folder - `build-lv2-a76`, `build-lv2-a72`, `build-lv2-generic` - so
switching between them does not reconfigure CMake and rebuild everything, and both builds can sit
there at once. `--deb` records the tuning in the package description and in the file name.

Moving the checkout (as `~/git` -> `~/git/maarthome` did) leaves a build folder pointing at the old
path, which makes CMake refuse to configure. `build-surge.sh` notices that and removes the folder.

### Change the order, names or set of parameters on the display

Edit `_KNOBS` in `plugins/surge_xt/__init__.py` in the pi-Stomp repo (storage id, label, default; the id is the
`a_...` / `macro_N` name Surge uses), then `./deploy.sh` there. Nothing changes in this repo, and the plugin does not
have to be re-added to the pedalboard.

### Change the MOD panel

- Layout and controls: `resources/modgui/surge-xt/javascript-surge-xt.js` (`KNOBS` table: key -> parameter, label, type, options; layout in `build()`; graphs in `drawFilters()` and `drawEnv()`).
- Look: `stylesheet-surge-xt.css`. Size: `--panel-scale N` (1.0 = 1100x640).
- Deploy with `./deploy-surge.sh --pistomp`; reload the mod-ui page.

### Optional: old MIDI knobs plugin

```
JOBS=4 ./build-surge.sh --knobs
./deploy-surge.sh
```

## 3. Troubleshooting

- Display shows no Surge parameters: update the pi-Stomp software (`./deploy.sh` in `pi-stomp`) and restart it; the plugin URI must be `https://surge-synthesizer.github.io/lv2/surge-xt`.
- Patch row shows a bar instead of a name, or the menu does not open: `surge-patches.json` is missing from the `Surge XT.lv2` bundle on the pi-Stomp; run `./build-surge.sh && ./deploy-surge.sh --pistomp`.
- Values on the display look stale after loading a patch: they follow Surge's own change notices (about half a second per 50 parameters); wait a moment.
- Sync/CC logs: `/tmp/surge-sync/log`, `/tmp/surge-cc.log` (on the pi-Stomp).
- Package installs on the dev Pi: never install `jackd2` on the pi-Stomp, use `apt --no-remove`.
