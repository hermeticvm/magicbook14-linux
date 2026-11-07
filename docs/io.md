# IO: stutters are writeback bursts; kyber was exonerated after a retraction

Storage stack: YMTC PC300-1TB-B (firmware YM0500CC), LUKS on `nvme0n1p2` →
btrfs (`compress=zstd:3`, `ssd`), swap on zram + an (unused, 0 B) btrfs
swapfile. All writes pass through `dm-crypt`'s `kcryptd` — which matters
for every measurement method below.

## What actually happened (2026-11-06)

A felt desktop stutter with IO PSI `full` (all non-idle tasks IO-blocked)
spiking to 9.5% of a 10 s window. Cause: a writeback burst — `brave`
(1.36 GB cumulative, session) and `systemd-journald.service` (147 MB)
pushing data through btrfs → dm-crypt — briefly queueing foreground
reads. CPU and GPU (i915 journal clean) were uninvolved. This part stands.

## Retraction: the kyber claim was a measurement artifact

The first A/B on this machine reported omarchy's kyber scheduler (PR
#11653) taxing 4K reads at a **2.79 ms median vs 0.02 ms** for
mq-deadline — a claimed 140× regression, and a udev override was shipped
(both since removed). A controlled re-test demolished it:

| arm | cold 4K reads (fadvise-dropped per read) |
|---|---|
| mq-deadline | median 0.014 ms |
| kyber | median 0.016 ms |
| mq-deadline again (ABA) | median 0.014 ms |

Identical results under a concurrent direct-write flood, and the
original-style probe re-run under kyber read at 0.019 ms median — fast.
**Kyber's cost on this NVMe is ~2 µs. The 2.79 ms first-arm reading was a
transient** — it coincided with the actual writeback burst (the felt
stutter, PSI `full` 9.5%), while the comparison arm ran minutes later
against a quiet disk and a warm path. Two bad comparisons in one A/B:
different-in-time background load, and repeated offsets through the same
file.

The retraction was caught the right way: a second machine (different
board, AMD B550 + Samsung 970 EVO Plus, scheduler `none` — predating
omarchy's kyber rule) showed the same "elevated" median (1.43 ms under
*no scheduler*, on a loaded system), which made the original attribution
untenable and forced the controlled re-test. That report never went
upstream.

**Current state: stock omarchy — kyber, no override.** The udev override
was removed from `/etc` and from this repo.

## How to measure IO latency here (the playbook, paid for in embarrassment)

A 4K-read latency probe is only honest if all of these hold — each one
was violated by the first attempt:

1. **Evict the cache before every sample**: `os.posix_fadvise(fd, 0, 0,
   POSIX_FADV_DONTNEED)` before each `pread`. A 0.02 ms median for a 4K
   read is RAM speed — it means the probe measured the page cache, not
   the disk. This is the single easiest way to fake a scheduler "win".
2. **Incompressible data, freshly written**: on `compress=zstd:3` btrfs,
   compressible files can take the buffered-fallback DIO path. Probe a
   fresh `/dev/urandom` file (stored raw, true O_DIRECT).
3. **ABA arm order** (baseline → treatment → baseline): background
   writeback on this machine varies minute to minute; a two-arm A/B
   attributes that drift to the treatment. ABA cancels it.
4. **No repeated offsets across arms** unless cache is evicted anyway
   (rule 1 makes this moot, but know why).
5. **Sanity-check the floor**: anything at ~0.01–0.05 ms is
   page-cache/empty-queue territory; a busy queue shows ~1–3 ms. On a
   machine with active background IO (PSI nonzero), a "slow" arm can
   just mean "the disk was busy then".

The honest probe (this is the one that produced the ABA table):

```python
import os, time
f = os.open('/tmp/512MB-of-urandom', os.O_RDONLY | os.O_DIRECT)
size = os.fstat(f).st_size
lat = []
for i in range(40):
    os.posix_fadvise(f, 0, 0, os.POSIX_FADV_DONTNEED)
    t0 = time.perf_counter()
    os.pread(f, 4096, (i * 2027) % (size - 4096))
    lat.append((time.perf_counter() - t0) * 1000)
    time.sleep(0.1)
os.close(f); lat.sort(); print(lat[0], lat[20], lat[-1])   # min/median/max ms
```

## Attribution on this stack (still valid, checked twice)

- `/proc/<pid>/io` `write_bytes` **does not attribute**: writeback is
  issued by `kcryptd`, a root-cgroup kernel thread.
- **cgroup `io.stat` works** — keys are `major:minor` (`253:0` for
  `dm-0`, `259:0` for `nvme0n1`), not device names. Sum `wbytes` per
  service.
- **Root PSI vs cgroup PSI**: `/proc/pressure/io` reads nonzero (`full`
  ~2%, sustained) while every service cgroup reads `full avg10=0.00` —
  the stalled tasks are root-cgroup kernel threads (`kcryptd`,
  btrfs-endio). Nonzero root `full` with all-zero children is a
  writeback-path artifact; user-facing only when foreground tasks join
  it.
  - *Update 2026-11-07*: root-cgroup IO PSI has a second source that has
    nothing to do with storage — `i915_flip` workers' uninterruptible
    vblank waits are accounted as IO pressure, and **one flip worker
    alone holds root `io.full` near 10 % with the disk completely
    idle**. Before attributing root-cgroup IO PSI to writeback, check
    what is actually in D state (`ps -eo state,comm` in a tight loop)
    and whether the disk is doing work at all; see [cpu.md](cpu.md).
- **`ps` D-state is not IO**: D-state samplers routinely catch
  `i915_flip` workers (uninterruptible scanline waits) and an NPU IRQ
  thread. Uninterruptible ≠ IO PSI.

## Adjacent facts (checked, not problems)

- Writeback thresholds: `dirty_background_bytes` 64 MB, `dirty_expire`
  3 s — sane.
- Swap: zram prio 100 above the btrfs swapfile; 0 B used during the
  event, `pswpin/pswpout` 0.
- NVMe power states: no exit-latency outliers at ASPM `powersave`.
