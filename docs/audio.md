# Audio: ALC256 speaker fixup and processing

The M1010's codec SSID is `1ee7:2060`; its PCI audio SSID is `1ee7:2059`.
[HONOR advertises six speakers](https://www.honor.com/global/laptops/honor-magicbook-art-14/):
two tweeters and four bass units. Their physical wiring has not been established.

The active HDA model fixup exposes two stereo speaker outputs: `0x14` under
the **Bass Speaker** switch and `0x1b` under **Speaker**. Both are unmuted and
routed from DAC `0x02` during playback. Pin `0x1a` is an input, exposed as
Dock Mic. These codec labels do not establish which physical drivers are active.

The same pin configuration is used by the upstream fixup for the different
[MRB-XXX M1020](https://github.com/torvalds/linux/commit/d9448dca4235); an
[MRA-XXX M1030 owner](https://github.com/rs0x29a/Linux-on-HONOR-MagicBook-14-Pro-2026-AI_ZQC-P_M1010/issues/16#issuecomment-6023701740)
reports that it enables all six speakers on that board. This supports the
mapping, but is not a physical test of the M1010.

Terms used below: APO (audio processing object), DSP (digital signal
processor), DMIC (digital microphone), FFT (fast Fourier transform), EQ
(equalizer), LSP (Linux Studio Plugins), SSID (subsystem ID), ACPI (Advanced
Configuration and Power Interface), I2S (Inter-IC Sound), ALSA (Advanced Linux
Sound Architecture), SOF (Sound Open Firmware), BT (Bluetooth).

## Historical measurements: limitations

The earlier ladder played test stimuli and recorded the built-in DMIC, but the
raw recordings are absent from the documented `/tmp/speaker-suite` path. It
mislabeled the two mixer switches,
treated input-only `0x1a` as a speaker, and did not reliably establish whether
EasyEffects was in the playback path. The FFT magnitudes were not calibrated
sound-pressure levels. The table below is retained as a historical observation,
not proof of a frequency response, speaker topology, or absent bass drivers:

| Stimulus | Level | vs 1 kHz |
|---|---|---|
| 45 Hz | 18.5 dB | −47 |
| 60 Hz | 22.5 dB | −42.7 |
| 80 Hz | 29.8 dB | −35.4 |
| 120 Hz | 38.9 dB | −26.3 |
| 200 Hz | 49.3 dB | −15.9 |
| 500 Hz | 66.4 dB | +8.4 |
| 8 kHz | 70.3 dB | +12.3 |

The prior claim that the three physical speaker pairs were independently
measured is invalid: `0x1a` is not a speaker output. The ladder's **B** mode
muted `Bass Speaker` (`0x14`), while **C** muted `Speaker` (`0x1b`); those
labels were reversed. Do not run `tools/speaker-config.sh` or
`tools/speaker-ladder.sh`: their stock-mode module swap can leave audio
unbound on the current SOF model-override setup.

## Windows package observations

The unpacked HONOR Windows audio package contains an Awinic SKTune software
processing stack and DTS:X Ultra tuning data. This establishes that software
processing is used, not that there is no physical woofer or amplifier. ACPI
devices `10EC1308` and `INT34C2` report status 0 on this machine; that does
not rule out other amplifier hardware.

## The Linux stack that matches it

1. **Kernel**: use the stock ALC256 codec driver with the SOF HDA bus
   model override in `system/modprobe/90-honor-sof-audio.conf`. The model
   `alc256-honor-mrb-xxx-m1020-audio` selects the existing
   `ALC256_FIXUP_HONOR_MRB_XXX_M1020_AUDIO` pin fixup, previously selected
   on this board by a locally rebuilt codec SSID quirk. The override is
   specific to this machine's `1ee7:2060` codec and is not a general SOF
   configuration. The `hda_model` parameter belongs to
   `snd_sof_intel_hda_generic`, not `snd_hda_intel`; see the
   [SOF HDA source](https://github.com/torvalds/linux/blob/master/sound/soc/sof/intel/hda.c)
   and [Realtek model table](https://github.com/torvalds/linux/blob/master/sound/hda/codecs/realtek/alc269.c).
   On kernel 7.2.15 the codec reports the selected model and both speaker pins
   are enabled. Physical driver coverage and headphone behavior remain untested.

   Install from the repository root only on this board, after confirming that
   the installed stock codec contains this model and that no old codec overlay
   or rebuild hook will replace it. `modinfo -n snd_hda_codec_alc269` should
   resolve to the kernel's `kernel/` tree, not `updates/`. If it resolves to an
   old local overlay, disable the old codec rebuild first, then move only that
   overlay out of the module tree and run `depmod` before rebuilding the
   initramfs. Do not remove or replace unrelated modules. For the old overlay
   at its documented path, on the running kernel:

   ```sh
   modinfo -n snd_hda_codec_alc269
   sudo mv -i "/usr/lib/modules/$(uname -r)/updates/snd-hda-codec-alc269.ko" /var/tmp/snd-hda-codec-alc269.ko.old
   sudo depmod -a "$(uname -r)"
   modinfo -n snd_hda_codec_alc269
   ```

   Skip the move if there is no such overlay; investigate a different overlay
   path rather than assuming this command removes it. For the installed
   zstd-compressed stock module, confirm the model exists before proceeding
   (no output means stop):

   ```sh
   zstd -dc "$(modinfo -n snd_hda_codec_alc269)" | strings | grep -Fx 'alc256-honor-mrb-xxx-m1020-audio'
   ```

   The current default Limine UKI contains neither the SOF HDA module nor the
   Realtek codec module; both load after switching to the root filesystem.
   Install the option, then reboot to apply it:

   ```sh
   sudo install -Dm644 system/modprobe/90-honor-sof-audio.conf /etc/modprobe.d/90-honor-sof-audio.conf
   sudo reboot
   ```

   If a future boot image embeds the SOF HDA module, it must also include this
   modprobe file. Check with `lsinitcpio` and regenerate the Limine UKI if needed,
   preserving a known-good recovery entry.

   After reboot, check the active model and codec identification, then test
   speaker playback at a safe volume and the headphone jack; the parameter
   alone does not prove the pins or all six speakers work:

   ```sh
   cat /sys/module/snd_sof_intel_hda_generic/parameters/hda_model
   cat /proc/asound/card0/codec#0
   journalctl -k -b --no-pager | grep -Ei 'ALC256|hda|sof|fixup'
   speaker-test -D default -c 2 -t pink
   ```

   The first command should print `alc256-honor-mrb-xxx-m1020-audio` and the
   codec should report ALC256 and subsystem `0x1ee72060`. Stop `speaker-test`
   with Ctrl-C. Investigate any missing model, errors, or silent speaker
   outputs; do not use the older speaker ladder until it is corrected. Card and
   codec numbers can differ on other setups.

   To roll back, remove the installed modprobe file and reboot. If it was
   included in an initramfs, regenerate that image as well:

   ```sh
   sudo rm /etc/modprobe.d/90-honor-sof-audio.conf
   sudo reboot
   ```

   This returns to the stock automatic codec selection; it does not restore an
   old overlay. The earlier SSID quirk was contributed to the related HONOR
   bring-up repository in [PR #15](https://github.com/rs0x29a/Linux-on-HONOR-MagicBook-14-Pro-2026-AI_ZQC-P_M1010/pull/15),
   not to the upstream Linux kernel.
2. **EasyEffects** (`user/easyeffects/`): the `art14-bass` Speaker preset now
   uses a 10-band EQ and LSP limiter, with the Calf bass enhancer present but
   bypassed. EQ input gain is −3 dB; the 125 Hz band is +6.25 dB, the 250 Hz
   band is +2.625 dB, and the other bands are at 0 dB. Both channels match.
   This is a listening preference, not a measured safe limit for the drivers.

   On 2026-11-03 the listener reported severe compression with the previous
   enhancer and EQ. The enhancer had amount +7 dB and the EQ had +10 dB at
   64 Hz and +6 dB at 125 Hz. Bypassing those effects sounded much cleaner;
   the listener selected the new EQ through incremental A/B comparisons.
   The selected preset was loaded from disk and its gains, bypass states, and
   limiter were verified during playback. The earlier preset was backed up on
   the machine before replacement.

   EasyEffects 8.3.0-1 previously lacked `calf` and `lsp-plugins-lv2`; both
   are now installed. The Speaker autoload file is a device-to-preset mapping,
   not a preset copy. The limiter uses an internal sidechain with threshold
   −3 dB, Threshold Boost and Auto Leveling off, and output gain 0 dB. It is a
   sample-peak target, not a guarantee of true-peak, acoustic level, or speaker
   safety; downstream gain can undo it. Headphone/Bluetooth switching and
   resume with this revised preset remain unverified.

   **Deploy and configure** from the repository root. Calf and LSP are optional
   EasyEffects dependencies. On Omarchy, complete `omarchy update` first, then
   install them; do not perform a partial upgrade. The Omarchy update workflow
   may prune package caches and numbered snapshots, so review those first.

   ```sh
   omarchy update
   sudo pacman -S --needed calf lsp-plugins-lv2
   ```

   The 2026-11-02 repair used Omarchy's documented
   `OMARCHY_ALLOW_DIRECT_PACMAN=1` opt-out for a full `pacman -Syu` transaction
   after separately verifying a boot backup and snapshot. This bypassed the
   wider Omarchy update workflow; `omarchy-migrate --pending` found none.

   Back up the existing EasyEffects database and only the files being replaced,
   then install the two presets and the device/route mapping. These commands
   do not replace the user's EasyEffects settings or adjust volume:

   ```sh
   (
   set -eu
   data="${XDG_DATA_HOME:-$HOME/.local/share}/easyeffects"
   config="${XDG_CONFIG_HOME:-$HOME/.config}/easyeffects"
   speaker='alsa_output.pci-0000_00_1f.3-platform-skl_hda_dsp_generic.HiFi__Speaker__sink'
   backup=$(mktemp -d "$HOME/easyeffects-backup.XXXXXXXX")
   [ ! -d "$config" ] || cp -a "$config" "$backup/config"
   for file in "output/art14-bass.json" "output/art14-neutral.json" \
               "autoload/output/$speaker:Speaker.json"; do
     if [ -f "$data/$file" ]; then
       mkdir -p "$backup/$(dirname "$file")"
       cp -a "$data/$file" "$backup/$file"
     fi
   done
   printf 'Backup: %s\n' "$backup"
   install -Dm644 user/easyeffects/art14-bass.json "$data/output/art14-bass.json"
   install -Dm644 user/easyeffects/art14-neutral.json "$data/output/art14-neutral.json"
   install -Dm644 user/easyeffects/autoload.json "$data/autoload/output/$speaker:Speaker.json"
   )
   ```

   In EasyEffects Preferences → Presets, enable **Ignore the blocklist from
   presets** before loading either preset, so their required empty `blocklist`
   does not replace the user's excluded-app list. In Output → Presets →
   Autoload, enable **Fallback Preset** and select `art14-neutral`; make sure
   EasyEffects follows the system default output device. The mapping loads
   `art14-bass` on the specified Speaker route, while unmatched outputs fall
   back to an empty pipeline rather than inheriting speaker tuning. Existing
   explicit autoload mappings take precedence over this fallback; review them
   if headphones or Bluetooth already have their own presets. Preserve any
   intentional custom routing and restore it as appropriate.

   Keep playback stopped while making these changes; the fallback selector can
   initially show another preset until `art14-neutral` is selected.

   An autoload mapping is not a routing firewall: before autoload fires, when
   manually loading a preset, when bypassing EasyEffects, or if the app fails
   to follow a device change, the previous chain may remain active. Verify the
   chain on every route change, especially before using headphones. The mapping
   uses the exact PipeWire node name and route description `Speaker`; recreate
   it in the Autoload UI if either changes. The fallback and mapping do not
   configure stream targeting or override per-app output choices.

   Once the files and preferences are in place, restart the existing user
   service (no root) so it discovers the newly installed LV2 libraries:

   ```sh
   systemctl --user restart 'app-easyeffects\x2dservice@autostart.service'
   wpctl status
   pw-link -l
   journalctl --user -b -t easyeffects --since '5 minutes ago' --no-pager
   ```

   On Speaker, inspect the UI for the bass enhancer bypassed, equalizer enabled
   and limiter enabled, with threshold −3 dB, Threshold Boost off, Auto
   Leveling off and output gain 0 dB. Confirm the active stream goes through
   that chain to the Speaker sink, and that there are no new missing-plugin,
   port or preset-load errors. Check a headphone/Bluetooth route gets its
   intended non-speaker preset, then return to Speaker and check it reloads.
   Test playback only at a safe volume after these checks. Route switching and
   resume with the revised preset have not yet been live verified.

   The checked-in `easyeffectsrc` is a historical machine snapshot, not a
   deployment file: copying it wholesale would overwrite current input/output,
   window and other user preferences.

   Historical findings beyond the profile itself:

   **8.2.9 flag regression:** `--service-mode` sets the service-mode
   config but never emits the hide-window signal, so the UI shows at
   every boot; the *deprecated* `--gapplication-service` does both
   (src/command_line_parser.cpp:97–104). Fix without touching deprecated
   flags: `noWindowAfterStarting=true` in `[Window]` of `easyeffectsrc`.
   **Fixed upstream as [PR #5353](https://github.com/wwmm/easyeffects/pull/5353).**
   The tray icon is a *separate* key (`showTrayIcon`, default true) -
   set `false` in the same `[Window]` group for fully invisible service
   mode. Verified at the dbus level: `RegisteredStatusNotifierItems`
   empty after restart. (First attempt put it in `[General]` - kcfg
   grouping matters; the group is `[Window]`, per `easyeffects_db.kcfg`.
   EE also round-trips `easyeffectsrc` on preset loads, so hand-edits
   can race the app's own save.)

   **Preset schema:** 8.2.9's loader requires a `blocklist` key in the
   preset; a preset without it throws `key 'blocklist' not found` and the
   **entire preset load fails silently** (no plugins instantiated).
   Community-profile convention missed when building the preset by hand.
   `output.blocklist = []` remains in both output presets; autoload is a
   separate device-to-preset mapping, not a preset copy.

   **Suspend kills the chain:** s2idle tears down the PipeWire plugin
   nodes; EE 8.2.9's service instance never rebuilds them after resume
   (`easyeffects -l` against the running instance does not either -
   measured). `user/local-bin/easyeffects-resume-monitor` +
   `user/systemd-user/easyeffects-resume.service` fix it: a dbus
   `PrepareForSleep` monitor (mirroring omarchy's sleep-lock pattern -
   a user `suspend.target` unit never fires on resume; measured) that on
   resume waits for the Speaker sink to exist (restart at T+1s races
   PipeWire device restore and the autoload misses; measured) and then
   restarts the service. Validated end-to-end with a logind-path RTC-wake
   suspend cycle: chain rebuilt, headless, zero parse errors.

The historical EQ-only and music-recording results used the same uncalibrated
method and do not establish acoustic performance. A separate offline LV2 test
of the **previous** enhancer → EQ → limiter settings at 48 kHz took a
0.030-peak 80 Hz sine to 0.358 peak before limiting; with a 0.500-peak input,
the final sample peak was 0.708 (approximately −3 dBFS). These are synthetic
digital signals, not measurements of the physical speakers or true peaks.

## Controlled speaker and effects checks

On 2026-11-03, with media paused, each HDA speaker output was isolated using
its mixer switch. Quiet stereo tones were played through the EasyEffects sink
with processing bypassed; PipeWire links, switch state, and bypass state were
checked during each pass. The four-channel Mic1 capture went directly through
PipeWire, stayed in memory, and was discarded. Numbers are tone amplitudes
relative to pre-tone background at the laptop's microphones, **not SPL**:

| Tone | `0x14` above background | `0x1b` above background |
|---|---:|---:|
| 80 Hz | 17.2 dB | 3.2 dB |
| 150 Hz | 2.2 dB | 15.8 dB |
| 300 Hz | −2.9 dB | 21.0 dB |
| 500 Hz | −9.4 dB | 39.5 dB |
| 1 kHz | 10.8 dB | 37.1 dB |
| 2 kHz | 2.4 dB | 41.1 dB |
| 4 kHz | −7.1 dB | 45.3 dB |
| 6 kHz | −2.7 dB | 46.7 dB |

The 1 kHz `0x1b` left-only and right-only passes were 34.4 and 32.4 dB above
background; the corresponding `0x14` passes were −1.9 and 0.8 dB and are
inconclusive. A separate silent-stream check confirmed DAC `0x02` was running,
`0x14` was unmuted with output and EAPD enabled, and `0x1b` was muted while
isolated. This establishes the codec state, not physical driver coverage.

A repeat compared both-muted, `0x14`-only, and `0x1b`-only states twice at the
same low level, with bypass on and verified PipeWire links. Median microphone
amplitudes relative to the both-muted passes were:

| Tone | `0x14` versus muted | `0x1b` versus muted |
|---|---:|---:|
| 150 Hz | −0.9 dB | +14.5 dB |
| 1 kHz | −3.6 dB | +45.8 dB |
| 2 kHz | −0.6 dB | +49.6 dB |

Within this test's microphone noise, `0x14` was not distinguishable from the
muted baseline; `0x1b` was clear. A further, slightly louder but still low-level
both-muted → `0x14` → `0x14` → both-muted sweep from 80 Hz to 6 kHz gave
relative `0x14` readings from −5.5 to +4.5 dB. These measurements did not prove
that a physical speaker was disconnected; the later listening check below
detected both channels of `0x14`.

With both switches on and the then-current profile, processing versus bypass
changed the measured microphone response by +11.5 dB at 150 Hz, +2.8 dB at 300 Hz,
and −0.7 dB at 1 kHz. The 80 Hz bypass pass was below background, so no reliable
ratio can be inferred. These comparisons demonstrate a change in this setup,
not a calibrated speaker response, true-peak limit, or proof of safe excursion.

The original mixer switches, EasyEffects bypass state, and speaker volume were
restored or left unchanged. The built-in microphone's geometry and response
were not calibrated; near-field measurement is still needed to identify all
physical drivers. The existing ladder must not be used until its routing and
restoration are fixed.

### Listening check

In a separate, louder repeat on 2026-11-03, the listener confirmed hearing the
noise in each isolated pass: `0x14` left, `0x14` right, `0x1b` left and `0x1b`
right. The 150 Hz–7 kHz noise played directly to the Speaker sink without
EasyEffects processing. During each pass, the direct PipeWire links, running
analog PCM, and intended mixer switches were checked; the original switch
states were restored afterward. No microphone was used. The listener did not
report individual driver locations, so this verifies audible paths, not all
six physical drivers independently.

On 2026-11-04, a position-stable comparison at each keyboard-side grille played
the same left-only and right-only 250 Hz–6 kHz noise bursts through each codec
path in turn. The listener heard both `0x14` and `0x1b` at the left grille and
both at the right grille, but could not discern whether the sound came from
one or multiple drivers per side. Routes and mixer states were verified per
burst and restored. This confirms both paths are audible at both grilles; it
does not resolve the per-driver count or which physical drivers each path
feeds.

### Listening-based preset revision

For the selected EQ, a 20-second in-memory capture during playback at 80%
speaker volume measured a −4.42 dBFS input peak and −3.0 dBFS output peak.
Eighteen of 1,920,000 output samples were within 1% of the limiter's −3 dB
ceiling; none reached 0.999 full scale. The microphone also had no samples at
0.999 full scale. The capture was discarded and does not establish speaker
excursion, analog distortion, intersample peaks, or safe volume for other
material. The listener described the selected setting as full without audible
distortion and chose it as the new default.
