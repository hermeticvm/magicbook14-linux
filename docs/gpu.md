# GPU: the xe GuC scheduler wedge (closed — machine on i915)

**Current driver (2026-11-07): i915, bound natively.** No `force_probe`
arguments on the kernel command line; the xe drop-in sits disabled
(`/etc/limine-entry-tool.d/xe-driver.conf.disabled`), regenerable per the
resolution section below. The wedge's root cause structurally cannot occur
under i915 — it carries Wa_22016122933. omarchy is at **7.2.15** as of this
date: still pre-7.4, so `xe` remains without the workaround; return to xe
only when omarchy ships a kernel containing the series.

Everything from here down is the record of the xe era (2026-10 → 2026-11-05),
when the iGPU (`8086:7d55`, Meteor Lake) was bound to `xe` by kernel command
line (`i915.force_probe=!7d55 xe.force_probe=7d55` — see the driver note in
the display doc) and the GuC — the microcontroller that schedules GPU work —
intermittently stopped doing its job while staying reachable. That was a
driver-level failure, independent of the display stack the display doc
covers.

## The failure, as logged

Three signatures, all one device-level cause, all at idle:

1. `Timedout job ... not started` — a job the GuC accepted but never
   scheduled. Kernel 7.2.8 recovers with a full GT0 reset, which kills the
   compositor's render context; Hyprland 0.56.2 then aborts on its own GL
   assert (`Render::GL::CHyprOpenGLImpl::begin()`). Three compositor
   crashes in one week, plus one evening with seven unstarted-job timeouts
   in 13 minutes that even GT0 resets did not clear — that one ended in a
   reboot.
2. `*ERROR* TLB invalidation fence timeout, seqno=N recv=N-1` — 45 events
   across five boots. 7.2.8's fence TDR completes the timed-out fence with
   `-ETIME` and does nothing else, so the GuC stays wedged and rendering
   stalls for the fence timeout on every subsequent invalidation. This is
   the multi-second pointer lag.
3. Follow-on GT0 hangs, plausibly stale TLBs: the fence is errored while the
   invalidation it belonged to never completed, and the memory it protected
   is then freed with translations possibly still cached.

Attribution of the job timeouts: ghostty 9×, Hyprland 3×, brave 2× — but
ghostty is just the client most consistently on the GPU; Hyprland's entries
are collateral (its context dies with the GT reset, never the solo first
timeout).

## What the devcoredump proves

Captured at one `not started` hang (GT0, `guc_id=74`, ghostty's render
context):

| Field | Value | Meaning |
|---|---|---|
| H2G CTB | `broken: 0`, head/tail consistent, GuC consumed all | requests delivered |
| G2H CTB | `broken: 0`, `g2h outstanding: 0` | transport healthy, no lost acks queued |
| Context LRC head/tail | 4228 / 4400 | the job is written and armed in the ring |
| GuC firmware | 70.53.0 = wanted | newest `mtl_guc_70.bin` that exists upstream |

GuC has the work and ignores it, while its message channel is alive. That
is a scheduler state bug in the firmware/driver interface, not message loss
and not an application bug. The same reading fits the TLB timeouts: the
invalidation request is consumed (H2G advances) and the ack never arrives.

## What it is not (measured, not guessed)

- **Not stale firmware**: `mtl_guc_70.bin` 70.53.0 is the latest in
  linux-firmware; the driver loads exactly what it asks for.
- **Not a missing recovery fix**: every GuC submission recovery commit in
  7.3 was verified present in 7.2.8 by reverse-apply — `b1107d085e7e`
  (unstarted-job TDR → GT reset + resubmit), `a889e9b06bfd` (wedge only
  after releasing the queue), `13087ad7817` (no WARN when wedged), and the
  suspend/resume series `4b1ae138b0e1`, `173202a5a3a9`, `65f40fa5022b`,
  `dad2af2da9ea`, `412c885692ca`, `3c316b09072c`. The wedge happens with
  all of them in place.
- **Not machine suspend/resume**: runtime-only events; the laptop never
  suspended in the journal window.
- **Not the ctx-TLB-inval race**: `has_ctx_tlb_inval` is false for
  Meteor Lake (`graphics_xelpg`), so the 7.3 context-based invalidation
  fixes (`aa625e1e`, `f22dbf90`) do not run on this hardware at all.

## The fix that was built: a driver overlay package

[`circumspace/pkgbuilds` → `xe-mtl-fixes`](https://github.com/circumspace/pkgbuilds)
builds the `xe` module from the vanilla kernel tarball against the running
`linux-omarchy` headers and installs it to
`/usr/lib/modules/<kver>/updates/`, shadowing the in-tree module from the
next boot. It carries:

| Patch | Content |
|---|---|
| `0000` | all drm/xe fixes from stable 7.2.9 → 7.2.11 (15 files) |
| `0001` | TLB fence timeout → `xe_gt_reset_async(gt)` — i915 parity |

`0001` is the one that changes behavior: instead of completing a timed-out
TLB fence with `-ETIME` and leaving the GuC wedged (and translations
stale), the fence TDR now also queues a GT reset, which recovers the
scheduler; the reset worker already calls `xe_tlb_inval_reset()` to
complete any remaining pending fences, and wedges the device if the reset
itself fails. `xe_gt_reset_async()` no-ops while a reset is in flight, so
there is no reset storm. A GT0 reset can still take Hyprland down through
its `begin()` assert — that is the pre-patch job-timeout behavior arriving
seconds earlier, in exchange for the GT not staying wedged.

**Load-path correction (cost a whole evening, 2026-10-29):** the first
install *looked* active — taint `E`+`O`, vermagic gate green, `depmod`
resolving `updates/xe.ko` — but the running module was still the in-tree
one. `kms` in `mkinitcpio.conf` bakes xe into the initramfs, which loads
before the rootfs is consulted; `MODULES=()` only means "not added
manually", the kms hook still pulls it, and "binds after 'Freeing unused
kernel image memory'" is consistent with early KMS too. The wedge fired
unrecovered that evening (`TLB invalidation fence timeout` at 22:03 with no
reset behind it), which is what gave it away. The only trustworthy check is
a build-ID comparison of `/sys/module/xe/notes/.note.gnu.build-id` against
both on-disk candidates, and the install must be followed by
`sudo limine-mkinitcpio` + reboot. The package scriptlet does the
initramfs rebuild on install/upgrade/remove; verify after the first boot
with the build-ID, nothing else.

## Outcome: the overlay is retired, the machine runs stock xe (2026-10-29)

The initramfs rebuild finally put the patched module first in the load
order — and the default boot (xe forced by cmdline) died before journald
could persist anything. Twice, on two different load paths: first with
the module baked into the initramfs (early KMS), then with `kms`
removed from the mkinitcpio hooks so xe would bind from the rootfs
after `switch_root`. The second attempt fell inside the seconds-wide
window before journald flushes early-boot messages from tmpfs to disk,
so even the instrumented retry lost its journal.

The module itself loads cleanly — it sat resident-but-unbound for a
whole session while i915 drove the display — so by elimination the
probe hangs. What differs from the module that bound on this machine
for weeks is the 0000 backport series (15 files, some in display and
GuC paths) and the out-of-tree build context; 0001 cannot be the cause,
since a TLB fence TDR never runs on the probe path. The discriminating
build — 0001 only, no backports — was never made.

`pacman -R` on 2026-10-29 returned the machine to the stock in-tree xe
and omarchy's own mkinitcpio hooks. The wedge is therefore present as
documented above; a reboot recovers it, as it always did. The package
and its patches remain in `circumspace/pkgbuilds` as the reference for
a future 0001-only build; install, verification and the build-ID
check stay documented in its README.

## Upstream

Both filed 2026-10-29:

- **xe**: [drm/xe work item 9700](https://gitlab.freedesktop.org/drm/xe/kernel/-/work_items/9700) -
  the report and devcoredump attachment carry the CTB-healthy evidence above,
  which is the interesting part for them since every known recovery path is
  already in 7.2.8. Filed under AI disclosure per the kernel's
  tool-generated-content guidelines.

- **Hyprland**: [hyprwm/Hyprland#16691](https://github.com/hyprwm/Hyprland/issues/16691) -
  the compositor-side abort on post-reset context loss, with the recovery
  design and an offer to implement it. Until it lands, a GT reset still
  takes the session down; that is Hyprland's assert, not the overlay
  misbehaving.

## 2026-11-06: root cause found upstream — the GuC never stalled

An Arrow Lake twin of this failure was root-caused upstream in the interim
(Tales A. Mendonça, [work item 8678](https://gitlab.freedesktop.org/drm/xe/kernel/-/work_items/8678),
merged to drm-xe-next 2026-09-24 as `63360b328b1f`, `fc668a6e9c5f`,
`d5b0bf3f37f1`, Reviewed-by Matthew Brost): on the standalone media GT of
MTL/ARL (media version 13.00), memory shared between the CPU and the
media GT's GuC must not be mapped cached on the CPU side — the CPU can
read stale cache lines for data the GuC has already written. i915 has
carried this as **Wa_22016122933** (`intel_gt_needs_wa_22016122933`, used
by `intel_guc_allocate_vma()` and `intel_gt_coherent_map_type()`) since
the MTL bring-up; `xe` never inherited it.

What that rewrites in the analysis above: the GuC was answering the whole
time. On the affected ARL machines, GuC-log decode showed every TLB
invalidation handled promptly — the G2H ack was already in memory, and the
CPU kept reading a stale (empty) view of the CTB until natural eviction,
which is what the near-constant ~2.3s "ack stall" and our
`seqno=N recv=N-1` signature were. The devcoredump reading above —
"GuC has the work and ignores it" — was the wrong mechanism for the TLB
signature; the CTB state we read is itself the stale CPU view. The
upstream fix (uncached mappings for the media-GT GuC-shared allocations:
CTBs, log, ADS, SLPC, engine activity) stopped the TLB stalls **and** the
downstream freezes/job wedges on the ARL machines entirely — six weeks,
>10M invalidations, two GuC firmware versions, zero incidents — so the
whole signature cluster in this document is one root cause, not two bugs.

Landing: the series is in 7.4 (`7.4-rc1` tagged 2026-11-01). It carries
no `Cc: stable` — MTL/ARL is `require_force_probe` in xe — so **no 7.2.x
or 7.3.x will ever get it**. Check when omarchy rebases:
`grep 22016122933` in the kernel changelog. Our
[work item 9700](https://gitlab.freedesktop.org/drm/xe/kernel/-/work_items/9700)
should be updated/closed against 8678's conclusion.

The one *known, deliberately not carried* remainder: the ARL MCR steering
semaphore series (fixes the occasional `drm_WARN_ON_ONCE(ret == -110)` in
`xe_gt_mcr_multicast_write` at s2idle resume, seen once here in five days,
self-recovering) — still v1 on the list with open review questions.

## The second overlay attempt and the third boot failure (2026-11-05)

`xe-mtl-fixes` was rebuilt against 7.2.15 as a clean backport of the
merged series — `0001`–`0003` = `63360b328b1f`/`fc668a6e9c5f`/
`d5b0bf3f37f1` verbatim (devcoredump on TLB timeout, late-ack log, the
workaround itself) plus `0004` = the reset backstop re-ported onto the
series-modified fence TDR. Binary verified before install: exact vermagic
match, `xe_guc_bo_wa_flags` present, late-ack string present, the backstop
confirmed as a tail call to `xe_gt_reset_async` in
`xe_tlb_inval_fence_timeout`. Installed, initramfs rebuilt, reboot →
**unbootable**. The failed boot persisted no journal at all (boot list
jumps from the pre-install session straight to the recovered one, ~1 h
gap) — the same pre-journal probe-hang signature as the 7.2.8 attempt,
recovered only via USB and a locally rebuilt kernel.

Three boot failures on two disjoint patch sets (0000-series; upstream
series + backstop) is a verdict on the **delivery mechanism**, not the
patches: an out-of-tree `updates/` module shadowing the in-tree xe on a
force-probe GPU leaves no fallback — with `i915.force_probe=!7d55` on the
cmdline, a hung xe probe means no display driver binds at all, hence USB
for every recovery. The package README is now marked RETIRED / DO NOT
INSTALL; the patches stay in `circumspace/pkgbuilds` (they apply cleanly
to 7.2.15) for the one safe route if ever needed: folded into a full
`linux-omarchy` kernel build, default boot entry on i915, so a hang costs
a boot-menu selection.

## Resolution: back to i915 (2026-11-05)

The escape hatch this doc kept open is taken. The xe force lives in an
omarchy `limine-entry-tool` drop-in — not in `limine.conf` directly, which
would be regenerated on update — and the drop-in documents its own
revert: remove the file, run `limine-mkinitcpio`:

```sh
sudo mv /etc/limine-entry-tool.d/xe-driver.conf{,.disabled}
sudo limine-mkinitcpio     # regenerates both UKIs and limine.conf
```

i915 binds `7d55` natively (the `!7d55` exclusion existed solely to hand
the device to xe) **and carries Wa_22016122933**, so the stale-cache
failure mode structurally cannot occur here. First-boot verification
(2026-11-06): probe clean, GuC submission + SLPC + RC enabled on both
GTs, HuC authenticated, zero wedge signatures of any kind. Battery
~9.9–11.6 W during active use (UPower `energy-rate`, the omarchy panel's
own metric) against the xe-era ~8.6 W screen-on idle in the power doc —
not a matched comparison; the power doc's idle ladder still needs one
re-run under i915. Panel: unchanged (native mode, XRGB2101010, DSC
active 10→8 bpp — the runtime DSC path from the display doc is untouched
by the driver switch).

Two messages this doc earlier framed as xe symptoms appear identically
under i915 — `Selective fetch area calculation failed in pipe A` and the
`intel_bios_init` VBT WARN ("Port A asks to use VBT vswing/preemph
tables") — they are panel/VBT firmware quirks, not driver bugs.

Return to xe when omarchy ships a kernel containing the series (7.4,
~January 2027): `mv` the drop-in back, `limine-mkinitcpio`, reboot.
Caveat: pre-existing Limine **snapshot entries replay their snapshot-era
cmdlines**, so old snapshot entries still force xe — they boot the old
system state by design; don't use them as a GPU test path.

## 2026-11-07: spot checks under i915

- Driver state re-verified live: `i915` bound to `7d55`, `/proc/cmdline`
  carries no `force_probe` arguments, `xe-driver.conf.disabled` in place in
  `/etc/limine-entry-tool.d/`. Nothing regressed since the 2026-11-06
  first-boot verification.
- omarchy kernel is **7.2.15** — the Wa_22016122933 series still has not
  arrived on this distro (expected in 7.4). The return-to-xe section's
  recipe stays as written.
- A new display-pipeline observation from the thermald investigation
  ([cpu.md](cpu.md)): under i915 at 120 Hz, the `i915_flip` worker sits in
  uninterruptible waits up to one frame interval (~8–16 ms) per frame —
  normal vblank pacing, **but** the kernel accounts uninterruptible sleep
  as IO pressure, so one flip worker alone can hold root `io.pressure`
  near 10 % with the disk idle. This produced a day-long false disk-I/O
  suspect; documented in [io.md](io.md) and [cpu.md](cpu.md). Expect the
  same accounting under any driver at high refresh; it is cosmetic unless
  you read PSI without checking D state.
- Upstream trail: work item 9700 was meant to be updated/closed against
  8678's conclusion. State re-checked 2026-11-07 — **unverifiable from the
  CLI**: the work-items API path returns 404 for this ID and the page is
  JS-rendered. Treat as still open here; close it next time the tracker
  is open in a browser.

## Still open

- **0001-only build — closed as moot.** The discriminating experiment ran
  with different content and the same outcome: a second, disjoint patch
  set (the upstream series backport) bricked the boot exactly like the
  0000-series build did. The overlay delivery path is the convicted
  common factor, so no further `updates/`-shadow build is worth a boot.
  If the fix is ever wanted before 7.4: the preserved patches, folded
  into a full `linux-omarchy` kernel build, with the default boot entry
  on i915 so a probe hang costs a boot-menu pick, not USB surgery.
- **i915 as an escape hatch — taken.** It is now the daily driver
  (2026-11-05); zero wedge signatures on the first boots, and the root
  cause cannot occur under i915 by construction (it carries the
  workaround).
- **The wedge on stock xe — no longer present.** xe is not bound. The
  evidence lives upstream (work item 9700 to be closed against 8678;
  Hyprland#16691 remains the compositor-side recovery ask, relevant again
  whenever a GT reset happens under any driver).
- **Open, carried forward**: the power doc's idle ladder needs one
  re-run under i915 for a matched battery A/B (see the resolution
  section); and 9700 should be updated to point at 8678's root cause so
  the upstream trail closes.
