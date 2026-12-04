# Hotkeys, backlight, webcam

## WMI hotkeys

The existing experimental overlay adds the following codes to `huawei-wmi`;
the stock driver already maps other keys, including `0x287` (mic mute). These
are mappings, not proof that each physical key works correctly on this machine:

| WMI code | Overlay mapping |
|---|---|
| `0x283` / `0x2a3` | `KEY_TOUCHPAD_ON` / `KEY_TOUCHPAD_OFF` |
| `0x288` | `KEY_CAMERA_ACCESS_TOGGLE` |
| `0x2b1` / `0x2b2` | `KEY_KBDILLUMDOWN` |
| `0x2b3` / `0x2b4` | `KEY_KBDILLUMUP` / `KEY_KBDILLUMTOGGLE` |
| `0x2a0` / `0x2a1` / `0x2a6` | `KEY_PROG1` |
| `0x2a7` | `KEY_REFRESH_RATE_TOGGLE` |
| `0x2e0` / `0x2e1` | `KEY_CAMERA_ACCESS_ENABLE` / `KEY_CAMERA_ACCESS_DISABLE` |
| `0x2e5` / `0x2e6` | ignored EC backlight notifications |

### Source and target safety

`system/bin/honor-modules-rebuild.sh` builds only `huawei-wmi.ko`, not an audio
codec. It resolves the installed `linux-omarchy` package's module directory,
not `uname -r` (which may still be the old kernel during an upgrade). Matching
kernel and headers package versions, the header release and pacman's installed
SHA-256 manifests for the configuration, `Module.symvers`, release and stock
module are required. The compiler must match `CONFIG_CC_VERSION_TEXT`.

For each matching `linux-omarchy` package-version recipe in the Omarchy
packaging history, it checks the kernel archive SHA-256 and applies the WMI
sections of the recipe's distribution patches in order, checking their recipe
hashes. It builds that **unmodified** candidate and requires both its complete
vermagic and its nonempty `srcversion` to match the installed stock module
before adding any HONOR keys. For the known 7.2.8-9 recipe at commit
`cc664d884b8400accad0e02347c39d6b2cd6b688`, this includes both
`0800-platform-updates.patch` and `0803-acpi-battery-hook-api-acpi-prefix.patch`.
There is no vanilla fallback. `srcversion` is the kernel's normalized source
checksum, not a cryptographic signature or proof of all build inputs; installed
package metadata and headers remain trust prerequisites.

Newer versions are attempted using the same checks. Missing stock `srcversion`,
an unrecognized recipe format, source or patch changes that cannot be applied,
an unavailable candidate, or a build/hash mismatch fail closed. The pacman
transaction itself can already have succeeded when a post-transaction hook
fails; read its output and do not assume the overlay was rebuilt.

On 2026-11-02, `linux-omarchy` and its headers were upgraded to `7.2.15-1`.
The post-transaction hook matched stock WMI source from recipe
`326470ed1eca0141d687c701a4faf11694c3358d`, rebuilt the overlay, and `modinfo`
selected the result for `7.2.15-1-omarchy`. After reboot, the running module's
`srcversion` matched the installed overlay. Physical key presses remain untested.

### Non-root build-only check

Install matching headers and the GCC version named in their `.config`, `make`,
binutils, kmod, `python`, `git`, `curl`, `tar`, `xz`, `patch`, `pahole` and the
other kernel external-module build dependencies first. Network access to GitHub
and kernel.org is required. The script does not install dependencies. As the
regular user, from this repository, run:

```sh
mkdir -p "$HOME/honor-wmi-build"
system/bin/honor-modules-rebuild.sh --build-only "$HOME/honor-wmi-build"
modinfo "$HOME/honor-wmi-build/huawei-wmi.ko"
```

The non-root command can reuse an existing kernel archive, for example
`HONOR_KERNEL_ARCHIVE=/path/to/linux-7.2.15.tar.xz` for a 7.2.15 target;
its SHA-256 must match the candidate recipe. Without it the archive is
downloaded into the output directory. The packaging repository is cloned
there as well. Root install mode does not accept a caller-supplied archive.

This writes the module and temporary build files only under the designated
directory and does not run `depmod`, alter modules, or rebuild the UKI. It must
not be run as root. A successful compilation is not a hardware test.

### Installation, boot and rollback

Install mode requires root, the build dependencies above, `lsinitcpio`, `objcopy`,
a mounted FAT ESP, and Limine configured for UEFI UKIs. The overlay is unsigned;
enabled Secure Boot or kernel lockdown is unsupported. Keep an independent
backup of your UKIs and boot entries and a bootable recovery medium. With a
verified build and recovery path:

```sh
sudo install -Dm755 system/bin/honor-modules-rebuild.sh /usr/local/bin/honor-modules-rebuild.sh
sudo install -Dm755 system/bin/honor-modules-deferred.sh /usr/local/bin/honor-modules-deferred.sh
sudo install -Dm644 system/hooks/95-honor-modules.hook /etc/pacman.d/hooks/95-honor-modules.hook
sudo /usr/local/bin/honor-modules-rebuild.sh --install
```

The builder reads the Secure Boot EFI variable sequentially because seeking
inside an efivar can fail. Install the current repository copy before relying
on the hook; an older deployed copy can still use the seek-based read.

The hook runs synchronously after install or upgrade of the kernel or headers;
it does not run pacman or schedule a timer. The script checks the default UKI
for the target release. If it does **not** contain WMI, the script installs the
module in `/usr/lib/modules/<release>/updates/` and runs `depmod`; WMI can then
load from the root filesystem after switch-root. The default UKI and fallback are
not modified. If the fallback embeds WMI, the script warns; that fallback keeps
its embedded copy, not the overlay. No module is live-reloaded: reboot after a
successful install to activate it.

For an upgrade, preserve independent copies of the current ESP and boot entries
and confirm a bootable recovery path first. Omarchy's update and Limine's
earlier `90-mkinitcpio-install` hook can regenerate the default and configured
fallback UKIs before this `95-honor-modules` hook runs; the overlay script's
promise not to modify UKIs does not protect those images from the transaction.
Omarchy's update also prunes cached packages and may clean up old snapshots,
so preserve any required old kernel packages and snapshots independently.
The hook may fail after packages have been upgraded: inspect its output and
the target UKIs rather than treating the pacman transaction as proof of an
overlay or a working recovery entry.

On this machine the configured `linux-omarchy` fallback omits the xe force-probe
arguments to select i915, but the upgrade hook is configured to rebuild it for
the new kernel; it is not automatically a preserved old-kernel recovery image.
Separately verify any old-stock and snapshot entries and the files they reference.

If the default UKI embeds WMI, the script fails before installing anything,
because its embedded module would override the disk copy. Rebuilding that UKI
with the intended module is a separate manual operation. Back up both UKIs and
Limine entries first: the supported `sudo limine-mkinitcpio linux-omarchy`
rebuilds configured target images, potentially including the fallback. Verify
its output and the contents of each rebuilt image; the Limine helper can report
per-kernel errors while returning success. Do not reboot based solely on its
exit code. The automatic script does not perform this boot-file operation.

To roll back the disk overlay in the WMI-free default-UKI case, remove only
`/usr/lib/modules/<installed-release>/updates/huawei-wmi.ko`, run
`sudo depmod <installed-release>`, and reboot to load the stock module. If WMI
was embedded by a separate manual UKI rebuild, restore the saved UKI and entries
or rebuild and verify them with the stock module first. Disable the hook if the
overlay must not be recreated. Audio configuration and keyboard hwdb are
independent.

## Keyboard backlight timeout

On MRA-XXX with BIOS 3.05 (2026-11-25), the installed driver exposes neither
a keyboard LED class device nor `kbdlight_timeout`. The firmware provides
timeout commands, although readback alone does not prove the light follows them.
The machine's own DSDT and WMI dispatch table show:

- `0x1206` calls `GKBT`: response bytes 1–2 contain seconds, little-endian.
- `0x1106 | (seconds << 16)` calls `SKBT`: argument bytes 2–3 carry seconds.
- `0x1306` calls `GKBM`: response byte 1 contains the backlight mode.

Using the existing root-only `/sys/kernel/debug/huawei-wmi/{arg,call}`
interface, changed **15 → 120 seconds** and confirmed the firmware getter
returned 120. Debug calls can need a second evaluation if firmware returns a
nonzero status; restore the previous debug argument afterward.

The timeout readback is global across the tested off, low, high and auto modes.
The firmware sometimes returns it to 15 without a service activation or
suspend. In high mode one observed idle timeout was approximately 120 seconds;
in auto mode the light went out after approximately 30–35 seconds despite a
120-second readback. Neither getter success nor reapplying the setting proves
the optical timeout is 120 seconds.

### Persistence at boot, resume and during use

`system/bin/honor-kbdlight-timeout` applies 120 seconds only on HONOR MRA-XXX,
leaves mode and brightness alone, restores the previous debug argument, and
fails if firmware rejects the command or readback differs. It avoids rewriting
an already-correct timeout.

`system/systemd/honor-kbdlight-timeout.service` mounts debugfs and loads
`huawei_wmi` before running the helper at boot and after the standard sleep
targets. It is a one-shot without `RemainAfterExit`, so it can run again.
`honor-kbdlight-timeout.timer` also runs the helper approximately ten seconds
after each completion. Resets can persist until the next run. Frequent firmware
calls may themselves affect the backlight or idle behavior; the timer enforces
the reported setting, not a verified optical timeout. It does not change modes
or prevent the hardware from switching the light off.

```sh
sudo install -Dm755 system/bin/honor-kbdlight-timeout /usr/local/bin/honor-kbdlight-timeout
sudo install -Dm644 system/systemd/honor-kbdlight-timeout.service /etc/systemd/system/honor-kbdlight-timeout.service
sudo install -Dm644 system/systemd/honor-kbdlight-timeout.timer /etc/systemd/system/honor-kbdlight-timeout.timer
sudo systemctl daemon-reload
sudo systemctl enable --now honor-kbdlight-timeout.service honor-kbdlight-timeout.timer
```

Inspect failures with `systemctl status honor-kbdlight-timeout.service` or
`journalctl -u honor-kbdlight-timeout.service`; inspect scheduling with
`systemctl list-timers honor-kbdlight-timeout.timer`. To stop all future
reapplication, run `sudo systemctl disable --now honor-kbdlight-timeout.timer`
and `sudo systemctl disable honor-kbdlight-timeout.service`. This does not
restore the original 15-second firmware value.

## Hardware database (hwdb): silencing atkbd noise

The FN row also emits an atkbd `0xf7` scancode. Preserve the machine's existing
`/etc/udev/hwdb.d/61-honor-keyboard.hwdb` (not shipped here):

    evdev:atkbd:dmi:bvn*:bvr*:bd*:svnHONOR:pnMRA-XXX:pvrM1010:rvnHONOR:rnMRA-XXX-PCB:rvrM1010:*
     KEYBOARD_KEY_f7=unknown

## Webcam: magnetic, hot-pluggable, notifying

The FHD camera is a detachable magnetic puck (USB `3277:00a8`, fixed port
`3-4`). `system/udev/95-magicbook-webcam.rules` fires on add/remove →
`system/bin/magicbook-webcam-notify` → desktop notification. Verified
single-fire per plug event.

No driver needed - uvcvideo handles it; the rule exists purely for UX
(attached/detached feedback).
