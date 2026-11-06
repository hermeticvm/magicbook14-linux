# IO: kyber was taxing every request on this NVMe

Storage stack: YMTC PC300-1TB-B (firmware YM0500CC), LUKS on `nvme0n1p2` →
btrfs (`compress=zstd:3`, `ssd`), swap on zram + an (unused, 0 B) btrfs
swapfile. All writes pass through `dm-crypt`'s `kcryptd` — which matters
for every measurement method below.

## The finding (2026-11-06, A/B on the live system)

Omarchy ships a udev rule pinning the **kyber** I/O scheduler on all real
disks (`/etc/udev/rules.d/60-omarchy-io-scheduler.rules`). On this drive,
kyber's latency targets misbehave badly:

| scheduler | 4K O_DIRECT read | min | median | p95 | max |
|---|---|---|---|---|---|
| kyber | 60 samples, 200 ms apart | 0.25 ms | **2.79 ms** | 3.64 ms | 4.20 ms |
| mq-deadline | same probe, minutes later | 0.01 ms | **0.02 ms** | 0.05 ms | 0.06 ms |

A ~140× median latency tax on *every* request. User-visible effect: when a
writeback burst queued up (see writers below), foreground reads joined a
multi-millisecond-service-time queue — perceived as a desktop stutter, and
at one point IO PSI `full` (all non-idle tasks IO-blocked) hit 9.5% of a
10 s window. CPU PSI was 0.00 throughout: the "CPU-bound stutter" first
suspected was neither CPU nor GPU (i915's journal was clean through the
event) — it was this.

Fixed by `/etc/udev/rules.d/61-magicbook-io-scheduler.rules` — an nvme-only
override setting `mq-deadline`, with the A/B numbers in the file's comment.
Udev runs rules in lexical order, so 61- overwrites the same `ATTR{queue/scheduler}`
set by omarchy's 60- rule and survives package updates to it (a drop-in beats
editing the original). USB/SD disks keep omarchy's kyber choice; only the
NVMe is overridden.

Probe used (keep it: it is how the finding was proven):

```python
import os, time
f = os.open('/path/to/big/file', os.O_RDONLY | os.O_DIRECT)
size = os.fstat(f).st_size
lat = []
for i in range(60):
    t0 = time.perf_counter()
    os.pread(f, 4096, (i * 1234567) % (size - 4096))
    lat.append((time.perf_counter() - t0) * 1000)
    time.sleep(0.2)
lat.sort(); print(lat[0], lat[30], lat[-1])   # min / median / max, ms
```

The 200 ms spacing also probes for NVMe power-state exit latency (APST):
none was observed — worst case 4.2 ms under kyber was queue latency, not
wake-up cost. ASPM policy is `powersave` via cmdline; no exit spikes
appeared at that setting.

## Who writes (and why attribution lies on this stack)

- `/proc/<pid>/io` `write_bytes` **does not attribute** here: writeback is
  issued by `kcryptd`, a root-cgroup kernel thread, so the original writer
  disappears from every process's counter.
- **cgroup `io.stat` works** — but its keys are `major:minor` (`253:0` for
  `dm-0`, `259:0` for `nvme0n1`), not device names. Sum `wbytes` per
  service to get real attribution.
- Session numbers that motivated this investigation (2026-11-06, ~2.7 h
  uptime): `user.slice` 1.36 GB written (brave ≈ 1.2 GB across two
  processes), `systemd-journald.service` 147 MB, `udevd` 22 MB. The
  stutter trigger was one of the periodic brave/journald writeback bursts
  landing on a kyber-throttled queue.

## Reading PSI on this machine (three traps)

1. **Root PSI vs cgroup PSI**: `/proc/pressure/io` reads nonzero (`full`
   ~2%, sustained) while *every* service cgroup reads `full avg10=0.00`.
   The stalled tasks are root-cgroup kernel threads — `kcryptd`,
   btrfs-endio — which no service slice can see. A nonzero root `full`
   with all-zero children is a writeback-path artifact, not a user-facing
   stall; it becomes user-facing only when foreground tasks join it.
2. **`ps` D-state is not IO**: a D-state sampler catches `i915_flip`
   workers (vblank/scanline waits via uninterruptible `usleep_range`) and
   an NPU IRQ thread on a routine basis. Uninterruptible sleep ≠ disk IO;
   only tasks that went through `io_schedule()` count toward IO PSI.
3. **`/proc/<pid>/io` deltas under-count** by design here (see above).

First-response triage that worked, in order: `/proc/pressure/{cpu,io,io}`
(CPU vs IO vs memory in one look) → cgroup `io.stat` by major:minor for
the writer → the O_DIRECT probe for latency vs throughput (a mostly-idle
disk plus high PSI means latency, not bandwidth).

## Adjacent facts (checked, not problems)

- Writeback thresholds: `dirty_background_bytes` 64 MB, `dirty_expire` 3 s
  — sane; not the cause.
- Swap: zram at prio 100 above the btrfs swapfile; both 0 B used during
  the event, `pswpin/pswpout` 0 — not swapping.
- NVMe power states: no exit-latency outliers (max 4.2 ms under kyber was
  queueing; mq-deadline max 0.06 ms).
- The btrfs scrub/balance warning about swapfile extents at boot is
  informational.
