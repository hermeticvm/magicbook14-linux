# GPU: the xe GuC scheduler wedge

The iGPU is `8086:7d55` (Meteor Lake), bound to `xe` by kernel command line
(`i915.force_probe=!7d55 xe.force_probe=7d55` — see the driver note in the
display doc). Since the switch from `i915`, the GuC — the microcontroller
that schedules GPU work — intermittently stops doing its job while staying
reachable. This is a driver-level failure, independent of the display stack
the display doc covers.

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

## Still open

- **0001-only build**: the discriminator that was never made — same
  sources, no backports. A clean bind pins the probe hang on the 0000
  series; a hang on the 0001-only build would indict the build context
  (`modules_prepare` + `make M=` against 7.2.8 headers).
- **i915 as an escape hatch**: the fallback boot path (stock cmdline,
  i915 bound by default) ran a full session with zero wedge
  signatures — GSC proxy timeouts appear only on the old 7.2.5 kernel.
  Not a verdict, but the one-boot A/B the display doc asked for is
  half-run, and a working i915 boot exists if the wedges worsen.
- **The wedge on stock xe**: present as documented above; reboot
  recovers. The evidence and the recovery design live upstream now
  (work item 9700, Hyprland#16691).
