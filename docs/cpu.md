# CPU: the 400 MHz fleet wedge is thermald-triggered, not thermal

A felt desktop sluggishness with **no measurable component cause**: every
subsystem probed clean (disk 0.35 ms cold reads, GPU 98.5 % RC6, network,
memory), yet the desktop froze in 100–190 ms holes. Root cause after a
three-arm A/B: **`thermald.service` triggers a firmware-side state that parks
the entire CPU fleet at minimum frequency** for seconds at a time. Masked
2026-11-07; the same 90 s measurement that counted 248 late frames before
counted **0** after.

Terms: HWP (Hardware P-states — firmware-driven frequency requests),
PSI (pressure stall information), PROCHOT (hardware thermal throttle
line), PL1/PL2 (power limits, see [power doc](power.md)), DPTF (Intel
Dynamic Tuning), EPP (energy performance preference), LP-E (low-power
E-cores, CPUs 0–1 on this board).

## How it was caught (2026-11-07)

The perceived lag had no single-process cause (top consumer: brave, 39 min
CPU over 42 h uptime). The decisive instrument was a **Wayland frame-callback
probe** (`tools/framepulse.c`): open a 64×64 window, record the compositor's
frame-completion timestamps for 90 s at 120 Hz, log every interval. 90 s of
normal use produced:

| | baseline | + lpmd stopped | + **thermald stopped** |
|---|---|---|---|
| late frames (>12 ms) | 248 | 213 | **0** |
| worst frame | 188 ms | 249 ms | 9.54 ms |
| p99 interval | 112 ms | 135 ms | 8.95 ms |

Frame pacing itself is otherwise perfect (median 8.32 ms against the
theoretical 8.33; the 5 s control run had 0/599 late frames).

Correlating each jank second against a 1 Hz clock/temperature log:

| jank seconds | clock state | package temp |
|---|---|---|
| 13–14, 24, 26, 29, 52–55, 79–80 | **min 400, avg 400 MHz** | **59–66 °C** |
| 12, 15, 25, 27, 30, 47–48, 51, 56, 78, 81 | min 400, avg 0.5–1.6 GHz (wedge/release flicker) | 59–67 °C |

Every storm coincides with the wedge; **none with heat** — the package was
cool at wedge time, every time.

## The wedge, characterized

- **Whole fleet at 400 MHz at once** (P, E and LP cores), dropping
  *spontaneously out of the healthy steady state* — no preceding burst, no
  temp spike. Seen once dropping at t+11 s healthy → t+12 s parked.
- Lasts 1–8 s; recovery is spontaneous (or on the next CPU blip), with no
  userspace cause. Recurs roughly every 20–30 s of light use.
- Not temperature-gated at release: wedges held at 59–61 °C. Earlier
  "LP cores never ramp" and "4.4 s single-core ramp" readings were the same
  state under a heat-soaked package (83–96 °C) — thermal soak makes the
  state easier to enter and slower to leave, but is not the state itself.
- A 1.2 s `hugo` build (~2 CPU-seconds) can trigger it: build → package
  83 °C → pinned busy core at 400 MHz for 1.4 s → release. Intermittent:
  identical back-to-back builds hung once and not the other.
- `intel_pstate` sysfs is clean throughout (`EPP=balance_performance`,
  `max_perf_pct=100`, no throttle counters incrementing on the wedged
  cores) — the clamp is below the kernel's visibility, in the HWP/
  firmware layer.

## Why thermald

`intel_lpmd` was exonerated first (A/B: 213 vs 248 late frames — no
change). `thermald` was running since boot, polling every 4 s, and its
Meteor Lake actions include writing HWP-request-layer controls — exactly
where the wedge lives; its 4 s poll also matches the spontaneous-release
timing. Cross-vendor corroboration of the same bug class:

- Framework 13 (Core Ultra X7 358H): identical "400 MHz core lock",
  intermittent, after throttle temps, suspected **stuck PROCHOT/firmware
  state**; two users' symptom stopped after **disabling thermald**;
  Framework shipped a UEFI (3.04 beta) whose changelog carries the fix.
- Acer Nitro Lite 16 on Ubuntu: all cores at 400 MHz until an EC-level
  reset (charger unplug/replug).
- Arch Ryzen laptop: 400 MHz throttling fixed by a BIOS update.
- powertop issue #156 (Tiger Lake): cores stuck at 400 MHz.

## The fix and what it costs

```sh
pkexec systemctl stop thermald && pkexec systemctl mask thermald
```

Masked, not stopped-and-forgotten: it would otherwise return at boot.
Revert: `pkexec systemctl unmask thermald && pkexec systemctl start thermald`.

**Battery cost: none, measured.** Two 5-min battery-counter runs, same
conditions: mean 11.93 vs 11.18 W, median 11.52 vs 11.95 W — within noise —
and the idle floor identical to 10 mW (**7.25 vs 7.26 W**). Expected
physics: thermald only acts on thermal events, so it is inert at idle, and
under sustained load the firmware's own limits dominate regardless (see
the instrument caveat in the [power doc](power.md): these runs were at
100 % SoC, so the *relative* A/B stands but the absolute watt figures are
unverified — average over minutes, never trust single samples).

**Thermal protection is not lost.** PROCHOT, Tjmax and the PL limits are
hardware/firmware paths thermald never owned. Measured here on AC with
thermald active: an 18-core burn hit 87–96 °C and the firmware clamped on
its own — thermald was not actually preventing that, it was adding the
wedge on top.

Heat still matters, just differently: it sets **how easily the wedge
triggers and how long recovery takes**. The chassis floor is 58–68 °C
idle; anything that heat-soaks the package (compiles, sustained all-core
work) makes the state more frequent. On AC the sustained envelope is
thermal-limited (the [power doc](power.md) "PL1 never binds" row was
measured on battery, where the platform caps below 41 W before thermals
matter; on AC the thermals bind first).

## Firmware status

MagicBook Art 14 2024 (`MRA-XXX`): BIOS **3.01** (2024-09) and **3.05**
(2025-03) documented in the wild; 3.05 is installed here and is the newest
known. HONOR ships BIOS only through PC Manager (Windows); not on LVFS, so
no fwupd channel. If a BIOS newer than 3.05 ever appears, flash it and
re-test with thermald unmasked (rerun the probe below) — Framework's
equivalent bug was fixed in firmware, and the same may land here.

## Diagnostics on the shelf

- **Frame probe**: `tools/framepulse.c` — build with
  `wayland-scanner client-header $(pkg-config --variable=pkgdatadir wayland-scanner)/../wayland-protocols/stable/xdg-shell/xdg-shell.xml …`
  (see the header comment) and run under `WAYLAND_DISPLAY=…` for 90 s
  while using the machine; it prints interval stats and every >12 ms
  frame. Keep the window visible — hidden windows stop receiving frame
  callbacks.
- **Two-second verdict**: `grep MHz /proc/cpuinfo | awk '{print $4}' |
  sort -n | uniq -c` — all-400 output during a sluggish moment means the
  wedge returned.
- `intel_lpmd` is **not** implicated (A/B'd) and stays enabled.

## Unproven / open

- The exact MSR/ACPI write that wedges the firmware was not traced (needs
  root MSR tracing or an intel_lpmd/thermald debug level). "Thermald
  triggers it" is established by controlled A/B, not by mechanism.
- The wedge may still be reachable without thermald (a 90 s clean run is
  the evidence bar, not forever). If sluggishness returns: the grep
  one-liner distinguishes wedge from anything new in two seconds.
- This doc supersedes one claim in the [io doc](io.md): root-cgroup
  `io.pressure` is *also* held up by `i915_flip` workers alone (their
  uninterruptible vblank waits are accounted as IO pressure), disk idle —
  so nonzero root PSI with all-zero children is not automatically
  writeback.
