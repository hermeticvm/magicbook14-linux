# MagicBook Art 14 Linux: 0 to 100

A used **HONOR MagicBook Art 14 2024** (DMI product `MRA-XXX`, board `M1010`,
Core Ultra 5 125H, 32 GB, 1 TB, 3120×2080 OLED panel), brought from a blank
Omarchy (Arch + Hyprland) install to a fully working daily driver.

Two weeks of intermittent tuning around real work, not a weekend sprint.

## The machine

| | |
|---|---|
| Model | HONOR MagicBook Art 14 2024, DMI `MRA-XXX`, board `M1010`, SKU `C233` |
| CPU / iGPU | Core Ultra 5 125H (Meteor Lake) / Intel Arc, `8086:7d55` on `i915` (native; carries Wa_22016122933). xe was force-bound 2026-10 → 2026-11-05 and is returned to when omarchy ships 7.4 with the workaround — the xe drop-in in `/etc/limine-entry-tool.d/` is disabled, not deleted |
| Display | EDO OLED (organic light-emitting diode) 3120×2080 3:2 120/60 Hz, touchscreen, rounded corners |
| Audio | Realtek ALC256 (`10ec:0256`, codec SSID `1ee7:2060`); HONOR advertises six speakers; physical routing is unverified |
| Fingerprint | FPC `10a5:a900` in the power button |
| Camera | Detachable magnetic FHD Camera, `3277:00a8`, USB port `3-4` |
| Battery | 62.5 Wh design / 56.2 Wh full (89.9% health at 128 cycles) |
| BIOS | 3.05 (2025-03-07) — newest `MRA-XXX` BIOS documented anywhere (3.01 and 3.05 seen in the wild); newer ones would arrive via HONOR PC Manager, not LVFS |

## Status: historical measurements and current setup

| Feature | State | Where |
|---|---|---|
| Speaker audio + bass profile | Both codec outputs heard on left and right; listener-selected EQ and limiter active; individual physical speakers unverified | [audio doc](docs/audio.md) |
| Fingerprint (polkit, lock screen) | Configured; sudo and normal login no longer use fingerprint | [fingerprint doc](docs/fingerprint.md) |
| Fn hotkeys incl. keyboard backlight | Overlay loaded; key capabilities present, physical keys need verification | [hotkeys doc](docs/hotkeys.md) |
| Webcam hot-plug notifications | ✅ working | udev rule in `system/udev/` |
| Power/charging behavior | ✅ measured + tuned | [power doc](docs/power.md) |
| CPU power envelope: power limits (PL1/PL2), energy performance preference (EPP), turbo, undervolt | ✅ measured: PL1 never binds, `EPP=power` already optimal, undervolt firmware-locked | [power doc](docs/power.md) |
| Idle power budget (system-on-chip floor) | ✅ measured: 2.58 W package, 5.78 W platform, 94 % GPU RC6 residency | [power doc](docs/power.md) |
| Display 10-bit over DSC (Display Stream Compression) | ✅ 10 bpc via runtime force, no kernel patch | [display doc](docs/display.md) |
| HDR10 (high dynamic range) per content, 1600 nits | ✅ fullscreen-only: `mpv-hdr` + auto-flip for tagged apps | [display doc](docs/display.md) |
| Session restore, gestures, rounded-corner UI | ✅ | `user/hypr/`, `user/omarchy/` |
| Touchscreen (FocalTech FTSC1000) + phantom-micmute removal | ✅ working, phantom `KEY_MICMUTE` device suppressed via HID-BPF | [touch doc](docs/touch.md) |
| Battery charge limit + "charge to full" button | ✅ enforced at 70–90 %, EC (embedded controller) arms its 3 presets only | [power doc](docs/power.md) |
| External 6K over USB-C | ✅ 6K@60 confirmed on one USB-C port (cold boot); hotplug still dead. HDMI falls back to 4K until HDMI 2.1 FRL lands | [display doc](docs/display.md) |
| xe GuC scheduler wedge (idle hangs, TLB fence timeouts, compositor resets) | ⚠️ root-caused upstream (Wa_22016122933, fix lands in kernel 7.4); machine back on `i915` until then — see status sections in the gpu doc | [gpu doc](docs/gpu.md) |
| NVMe IO stutters (PSI spikes, felt lag) | ⚠️ root-caused as dm-crypt writeback bursts (brave/journald); kyber scheduler exonerated after a controlled ABA re-test — the first A/B was contaminated, retracted with playbook in the io doc | [io doc](docs/io.md) |
| CPU 400 MHz fleet wedge (intermittent desktop stutter, all cores parked) | ✅ root-caused: `thermald` triggers a firmware-side HWP state that parks the whole CPU fleet at 400 MHz for seconds; thermald masked 2026-11-07 — the same 90 s probe went from 248 late frames to 0, battery cost none | [cpu doc](docs/cpu.md) |

## Layout

```
docs/       what was learned, with measurements and links
system/     root-owned files: hooks, udev rules, units, rebuild scripts
user/       home-directory config: Hyprland, Omarchy shell, EasyEffects
tools/      speaker measurement suite (play/record/FFT ladder)
```

## The three companion projects this machine depends on

- [`rs0x29a/Linux-on-HONOR-…-M1010`](https://github.com/rs0x29a/Linux-on-HONOR-MagicBook-14-Pro-2026-AI_ZQC-P_M1010) - fix repo where this board was
  verified ([PR #15](https://github.com/rs0x29a/Linux-on-HONOR-MagicBook-14-Pro-2026-AI_ZQC-P_M1010/pull/15),
  [hardware dump #16](https://github.com/rs0x29a/Linux-on-HONOR-MagicBook-14-Pro-2026-AI_ZQC-P_M1010/issues/16)).
  It covers the sibling HONOR MagicBook 14 Pro 2026 AI, board code `ZQC-P`;
  this machine is the Art 14 (`MRA-XXX`/`M1010`). Source of the keymap patch
  and the audio SSID quirk.
- [`cityji/honor-magickbookpro-fingerprint-driver`](https://github.com/cityji/honor-magickbookpro-fingerprint-driver) -
  the fingerprint driver; first FW-`22.26.2.43` data point
  ([issue #1](https://github.com/cityji/honor-magickbookpro-fingerprint-driver/issues/1)).
- HONOR's own driver portal ([downloads page](https://www.honor.com/my/support/downloads/),
  model "HONOR MagicBook Art 14 (MRA-561)") - source of the Windows audio package
  that explained the speaker system (see the audio doc).

## Install

This is a snapshot, not an installer: files are where they live on the machine,
paths intact. To reuse a piece, read its doc first - several items
(PAM wiring, the module overlay) have order-of-operations and safety notes.
`system/` maps to `/`, `user/` maps to `$HOME`.

The WMI hotkey overlay is built by `system/bin/honor-modules-rebuild.sh`. The
pacman hook targets the installed kernel and fails closed if it cannot verify
matching Omarchy sources. Speaker pin configuration uses a stock SOF model
override; neither the kernel module nor UKI is shipped in this snapshot.

## Honest failure log

Things that were tried and did not work, kept because they cost real time:

1. **eDP DSC patch on i915/Meteor Lake** - the prefer-DSC patch black-screens
   at early KMS on this board (it works on the sibling Panther Lake board),
   documented upstream. This machine now runs the `xe` driver instead, which
   is the recommendation for this device class (see the display doc), so the
   i915 verdict is historical - but do not assume the patch is safe here. The
   goal it chased (10 bpc on a link that can't carry it uncompressed) was
   achieved with zero kernel changes: a `bitdepth=10` monitor rule plus a boot
   unit writing the driver's runtime debugfs force flags. See the
   [display doc](docs/display.md) for the working stack.

2. **Speaker topology** - an earlier ladder attributed audio to pin `0x1a`
   and concluded there was no physical bass driver. That conclusion is not
   supported: `0x1a` is an input, the ladder mislabeled the two output
   switches, and the raw recordings were not found at their documented path.
   HONOR advertises two tweeters and four bass units; their physical wiring
   remains unverified.

3. **Battery charge-limit presets copied from the sibling board** - the
   offsets that board documents are battery telemetry here; this embedded
   controller (EC) maps charge state to different addresses, so the limit read
   back as written while the EC ignored it.

4. **Hyprland auto-HDR with mpv** - `render:cm_auto_hdr` keys on apps that
   tag their surfaces via the Wayland color-management protocol. mpv's
   `--target-colorspace-hint` doesn't tag (verified: sRGB window during PQ
   playback), so the auto-flip never triggers for it. gamescope-tagged games
   should still auto-flip; mpv gets the `mpv-hdr` wrapper, which flips
   explicitly and restores on exit.

5. **6K display hotplug over USB-C** - dead at runtime. Thunderbolt 4 (TB4)
   class displays wait for USB4 host negotiation, which needs host USB Power
   Delivery (PD) `Enter Mode` commands this machine can't issue: there is no
   USB Type-C Connector System Software Interface (UCSI) here, no
   `/sys/class/typec`, and the HONOR EC dialect-locks the mux. Cold boot with
   the display attached does work: 6K@60 is confirmed on one of the two ports
   (which one was not recorded, so try both), with the EC arming DisplayPort
   alternate mode (DP-alt) at POST and Linux inheriting the link. The hotplug
   half was measured in one session and not re-verified since the switch to
   `xe` - treat that half as a lead. Attach before power-on; don't hotplug.
   HDMI is not an alternative for 6K: it falls back to 4K until HDMI 2.1 FRL
   support lands.

6. **Backporting the 7.3 GuC suspend/resume series to fix the xe wedge** -
   the entire candidate series (`4b1ae138b0e1` through `3c316b09072c`, six
   commits), cherry-picked from the 7.3 changelog because the failure
   signature matched, was already in the 7.2.8 tree the kernel ships:
   reverse-apply proved it, and a first build attempt failed on
   "previously applied" as the cheaper confirmation. The same is true of
   the unstarted-job TDR fix (`b1107d085e7e`) and both wedge-ordering
   fixes. A day of patch archaeology to learn the wedge happens with
   every known recovery fix in place - which is the finding, and the
   reason the actual fix is a two-hunk recovery patch instead of a
   backport ([gpu doc](docs/gpu.md)). The ctx-TLB-inval fixes in the
   same 7.3 set never applied to this hardware at all: Meteor Lake is
   `graphics_xelpg`, `has_ctx_tlb_inval` false.

## License

Personal configuration and documentation; no warranty. Scripts borrowed from
the companion projects keep their upstream licenses.
