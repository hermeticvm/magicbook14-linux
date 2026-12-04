#!/bin/bash
# Build the MRA-XXX WMI keymap on the exact, supported linux-omarchy build.
set -euo pipefail

fail() { printf 'honor-modules: %s\n' "$*" >&2; exit 1; }
log() { printf 'honor-modules: %s\n' "$*"; }
usage() {
    echo "Usage: $0 --build-only OUTPUT_DIR [KERNEL_RELEASE] | --install [KERNEL_RELEASE]" >&2
    exit 2
}

mode=${1:-}
case "$mode" in
    --build-only) [[ $# -ge 2 && $# -le 3 ]] || usage; output=$2; requested=${3:-} ;;
    --install) [[ $# -le 2 ]] || usage; requested=${2:-}; [[ $(id -u) == 0 ]] || fail 'installation requires root' ;;
    *) usage ;;
esac

for command in pacman git curl sha256sum python3 patch make gcc modinfo tar xz; do
    command -v "$command" >/dev/null || fail "missing dependency: $command"
done

# Resolve the installed package, never the currently running kernel. Reject
# ambiguous or stale package/header combinations before fetching or building.
read -r _ pkgver < <(pacman -Q linux-omarchy) || fail 'linux-omarchy is not installed'
read -r _ hdrver < <(pacman -Q linux-omarchy-headers) || fail 'linux-omarchy-headers is not installed'
[[ $pkgver == "$hdrver" ]] || fail "kernel $pkgver and headers $hdrver do not match"
mapfile -t candidates < <(pacman -Ql linux-omarchy | while read -r _ path; do
    case "$path" in /usr/lib/modules/*/modules.builtin) printf '%s\n' "${path%/modules.builtin}" ;; esac
done)
[[ ${#candidates[@]} == 1 ]] || fail 'cannot determine a unique installed linux-omarchy release'
moddir=${candidates[0]}
kver=${moddir##*/}
[[ -z $requested || $requested == "$kver" ]] || fail "requested $requested but installed target is $kver"

[[ $pkgver =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?-[0-9]+$ && $kver == "$pkgver-omarchy" ]] || fail 'unsupported package version or release naming'
build=$moddir/build
shopt -s nullglob
stock_files=("$moddir"/kernel/drivers/platform/x86/huawei-wmi.ko*)
shopt -u nullglob
[[ ${#stock_files[@]} == 1 ]] || fail 'cannot determine a unique packaged WMI module'
stock=${stock_files[0]}
[[ -r $build/.config && -r $build/Module.symvers && -r $build/include/config/kernel.release && -r $stock ]] || fail 'target headers or stock module are missing'
[[ $(<"$build/include/config/kernel.release") == "$kver" ]] || fail 'header release differs from target'
# The installed pacman manifests record package file digests. Reject locally
# altered config, symbol versions, kernel release, or stock module.
python3 - "$pkgver" "$moddir" "$stock" <<'PY'
import gzip
import hashlib
from pathlib import Path
import sys
version, moddir, stock = sys.argv[1:]
files = {
    'linux-omarchy-headers': [moddir + '/build/.config', moddir + '/build/Module.symvers',
                              moddir + '/build/include/config/kernel.release'],
    'linux-omarchy': [stock, moddir + '/modules.builtin', moddir + '/pkgbase'],
}
for package, paths in files.items():
    manifest = Path('/var/lib/pacman/local') / (package + '-' + version) / 'mtree'
    wanted = {'./' + p.lstrip('/'): p for p in paths}
    found = {}
    with gzip.open(manifest, 'rt') as f:
        for line in f:
            fields = line.split()
            if fields and fields[0] in wanted:
                checksums = [x.removeprefix('sha256digest=') for x in fields[1:]
                             if x.startswith('sha256digest=')]
                if len(checksums) != 1 or fields[0] in found:
                    raise SystemExit('ambiguous package checksum for ' + fields[0])
                found[fields[0]] = checksums[0]
    for name, path in wanted.items():
        if name not in found or hashlib.sha256(Path(path).read_bytes()).hexdigest() != found[name]:
            raise SystemExit('package checksum mismatch or missing: ' + path)
PY
grep -qx 'CONFIG_HUAWEI_WMI=m' "$build/.config" || fail 'target config does not build huawei-wmi as a module'
stock_magic=$(modinfo -F vermagic "$stock")
[[ $stock_magic == "$kver "* ]] || fail 'stock module vermagic differs from target release'
stock_srcversion=$(modinfo -F srcversion "$stock")
[[ $stock_srcversion =~ ^[[:xdigit:]]{23,24}$ ]] || fail 'stock module lacks a usable srcversion'
IFS= read -r compiler < <(gcc --version)
config_compiler=$(python3 - "$build/.config" <<'PY'
from pathlib import Path
import re, sys
matches = re.findall(r'^CONFIG_CC_VERSION_TEXT="([^"\n]+)"$', Path(sys.argv[1]).read_text(), re.M)
if len(matches) != 1:
    raise SystemExit('cannot identify configured kernel compiler')
print(matches[0])
PY
)
[[ $compiler == "$config_compiler" ]] || fail "compiler does not match target kernel: $compiler"

if [[ $mode == --build-only ]]; then
    [[ $(id -u) != 0 ]] || fail 'build-only mode must be run as an unprivileged user'
    mkdir -p -- "$output"
    output=$(realpath -e -- "$output")
    [[ -d $output && -w $output ]] || fail 'output directory must be writable'
    work=$(mktemp -d "$output/.honor-wmi.XXXXXXXX")
else
    work=$(mktemp -d /var/tmp/honor-wmi.XXXXXXXX)
fi
trap 'rm -rf -- "$work"' EXIT

# Resolve a recipe by package version, reconstruct its ordered WMI changes,
# and compile the unmodified driver. Only the stock module's srcversion can
# establish which candidate is compatible; release numbers alone cannot.
python3 - "$work" "$pkgver" "$build" "$stock_srcversion" "$stock_magic" <<'PY'
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

work, package_version, build, stock_version, stock_magic = sys.argv[1:]
work = Path(work)
base_version, package_release = package_version.rsplit('-', 1)
repo_url = 'https://github.com/omacom/omarchy-pkgs'
repo = str(work / 'recipes')
subprocess.run(['git', 'clone', '--filter=blob:none', '--no-checkout', repo_url, repo], check=True)
if os.geteuid() == 0 and os.environ.get('HONOR_KERNEL_ARCHIVE'):
    raise SystemExit('HONOR_KERNEL_ARCHIVE is accepted only in non-root build-only mode')

def git(*args, check=True):
    result = subprocess.run(['git', '-C', repo, *args], stdout=subprocess.PIPE, check=check)
    return result.stdout

recipe_dir = 'pkgbuilds/linux-omarchy/'
commits = git('log', '--all', '--format=%H', '--', recipe_dir).decode().splitlines()
seen = set()
found_recipe = False
for commit in commits:
    raw = git('show', commit + ':' + recipe_dir + 'PKGBUILD', check=False)
    if not raw:
        continue
    recipe = raw.decode('utf-8')
    version = re.search(r'^pkgver=([0-9.]+)$', recipe, re.M)
    release = re.search(r'^pkgrel=([0-9]+)$', recipe, re.M)
    if not version or not release or (version.group(1), release.group(1)) != (base_version, package_release):
        continue
    found_recipe = True
    # Only the understood Arch-style recipe grammar is accepted. In
    # particular, do not execute PKGBUILD shell or guess at RC patches.
    source = re.search(r'^source=\(\n(.*?)^\)', recipe, re.M | re.S)
    sums = re.search(r'^sha256sums=\((.*?)\)\s*$', recipe, re.M | re.S)
    srcname = re.search(r'^_srcname=(.+)$', recipe, re.M)
    if (not source or not sums or not srcname or
        srcname.group(1) not in ('linux-' + base_version, 'linux-${pkgver}') or
        re.search(r'^_rcpatch=.+$', recipe, re.M) or
        '_major=${pkgver%%.*}' not in recipe or
        'for src in "${source[@]}"' not in recipe or
        'patch -Np1 --fuzz=0 < "../$src"' not in recipe):
        continue
    lines = [line.strip() for line in source.group(1).splitlines() if line.strip() and not line.lstrip().startswith('#')]
    expected_archive = 'https://cdn.kernel.org/pub/linux/kernel/v${_major}.x/${_srcname}.tar.{xz,sign}'
    if not lines or lines[0] != expected_archive:
        continue
    checksums = re.findall(r"'([^']*)'", sums.group(1))
    if len(checksums) < 2 or not re.fullmatch(r'[0-9a-f]{64}', checksums[0]) or checksums[1] != 'SKIP':
        continue
    patches = []
    idx = 2
    valid = True
    for line in lines[1:]:
        if line in ('${_rcpatch:+https://cdn.kernel.org/pub/linux/kernel/v${_major}.x/stable-review/${_rcpatch}.xz}',
                    '${_rcpatch:+https://cdn.kernel.org/pub/linux/kernel/v${_major}.x/stable-review/${_rcpatch}.sign}'):
            continue
        entry = re.fullmatch(r'([A-Za-z0-9_.+-]+\.patch)(\{,\.sig\})?', line)
        if not entry or idx >= len(checksums) or not re.fullmatch(r'[0-9a-f]{64}', checksums[idx]):
            valid = False
            break
        patches.append((entry.group(1), checksums[idx]))
        idx += 1
        if entry.group(2):
            if idx >= len(checksums) or checksums[idx] != 'SKIP':
                valid = False
                break
            idx += 1
    if not valid or idx != len(checksums) or len({p[0] for p in patches}) != len(patches):
        continue
    tracked = set(git('ls-tree', '-r', '--name-only', commit, '--', recipe_dir).decode().splitlines())
    if any(recipe_dir + name not in tracked for name, _ in patches):
        continue
    search = subprocess.run(['git', '-C', repo, 'grep', '-l', '-F', 'drivers/platform/x86/huawei-wmi.c',
                             commit, '--', recipe_dir + '*.patch'], stdout=subprocess.PIPE)
    if search.returncode not in (0, 1):
        raise SystemExit('cannot inspect recipe patches')
    touching = {line.split(':', 1)[1] for line in search.stdout.decode().splitlines()}
    selected = [(name, digest) for name, digest in patches if recipe_dir + name in touching]
    fingerprint = (checksums[0], tuple(selected))
    if fingerprint in seen:
        continue

    archive = os.environ.get('HONOR_KERNEL_ARCHIVE')
    if not archive:
        archive = str(work / ('linux-' + base_version + '-' + checksums[0] + '.tar.xz'))
        if not Path(archive).exists():
            url = 'https://cdn.kernel.org/pub/linux/kernel/v' + base_version.split('.')[0] + '.x/linux-' + base_version + '.tar.xz'
            subprocess.run(['curl', '--fail', '--location', '--silent', '--show-error', '--output', archive, url], check=True)
    h = hashlib.sha256()
    with open(archive, 'rb') as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b''):
            h.update(chunk)
    if h.hexdigest() != checksums[0]:
        print('honor-modules: archive checksum mismatch for recipe ' + commit, file=sys.stderr)
        continue
    candidate = work / ('candidate-' + commit)
    candidate.mkdir()
    source_data = subprocess.check_output(['tar', '-xOf', archive, 'linux-' + base_version + '/drivers/platform/x86/huawei-wmi.c'])
    (candidate / 'huawei-wmi.c').write_bytes(source_data)
    header = b'diff --git a/drivers/platform/x86/huawei-wmi.c b/drivers/platform/x86/huawei-wmi.c\n'
    valid = True
    for name, digest in selected:
        data = git('show', commit + ':' + recipe_dir + name)
        if hashlib.sha256(data).hexdigest() != digest or data.count(header) != 1:
            print('honor-modules: unverifiable WMI patch ' + name + ' in ' + commit, file=sys.stderr)
            valid = False
            break
        section = header + data.split(header, 1)[1].split(b'\ndiff --git ', 1)[0] + b'\n'
        result = subprocess.run(['patch', '--directory=' + str(candidate), '--strip=4', '--fuzz=0', '--batch', '--forward'], input=section)
        if result.returncode:
            valid = False
            break
    if not valid:
        continue
    seen.add(fingerprint)
    (candidate / 'Makefile').write_text('obj-m += huawei-wmi.o\n')
    print('honor-modules: checking stock WMI source from recipe ' + commit, flush=True)
    result = subprocess.run(['make', '-C', build, 'M=' + str(candidate), 'modules'])
    module = candidate / 'huawei-wmi.ko'
    if result.returncode or not module.is_file():
        continue
    candidate_version = subprocess.check_output(['modinfo', '-F', 'srcversion', str(module)], text=True).strip()
    candidate_magic = subprocess.check_output(['modinfo', '-F', 'vermagic', str(module)], text=True).rstrip('\n')
    if candidate_version.upper() != stock_version.upper() or candidate_magic != stock_magic:
        continue
    shutil.copyfile(candidate / 'huawei-wmi.c', work / 'huawei-wmi.c')
    print('honor-modules: matched stock srcversion using recipe ' + commit, flush=True)
    break
else:
    raise SystemExit('no verifiable matching WMI source recipe for ' + package_version +
                     ('' if found_recipe else ' (no matching package recipe found)'))
PY
python3 - "$work/huawei-wmi.c" <<'PY'
from pathlib import Path
import re
import sys
path = Path(sys.argv[1])
src = path.read_text()
match = re.search(r'(static const struct key_entry huawei_wmi_keymap\[\] = \{\n)(.*?)(\n\};)', src, re.S)
if not match:
    raise SystemExit('WMI keymap not found')
entries = [
    (0x283, 'KEY_TOUCHPAD_ON'), (0x2a3, 'KEY_TOUCHPAD_OFF'),
    (0x288, 'KEY_CAMERA_ACCESS_TOGGLE'),
    (0x2b1, 'KEY_KBDILLUMDOWN'), (0x2b2, 'KEY_KBDILLUMDOWN'),
    (0x2b3, 'KEY_KBDILLUMUP'), (0x2b4, 'KEY_KBDILLUMTOGGLE'),
    (0x2a0, 'KEY_PROG1'), (0x2a1, 'KEY_PROG1'), (0x2a6, 'KEY_PROG1'),
    (0x2a7, 'KEY_REFRESH_RATE_TOGGLE'),
    (0x2e0, 'KEY_CAMERA_ACCESS_ENABLE'), (0x2e1, 'KEY_CAMERA_ACCESS_DISABLE'),
]
body = match.group(2)
for code, _ in entries + [(0x2e5, ''), (0x2e6, '')]:
    if re.search(r'\b0x0*%x\b' % code, body, re.I):
        raise SystemExit('existing WMI keymap conflicts with requested code %#x' % code)
anchor = '\t{ KE_END,'
if body.count(anchor) != 1:
    raise SystemExit('WMI keymap end marker missing or ambiguous')
new = '\t/* HONOR MRA-XXX */\n'
new += ''.join('\t{ KE_KEY,    %#x, { %s } },\n' % entry for entry in entries)
new += ''.join('\t{ KE_IGNORE, %#x, { KEY_RESERVED } },\n' % code for code in (0x2e5, 0x2e6))
body = body.replace(anchor, new + anchor, 1)
path.write_text(src[:match.start(2)] + body + src[match.end(2):])
PY
printf 'obj-m += huawei-wmi.o\n' > "$work/Makefile"
log "building huawei-wmi for $kver"
make -C "$build" M="$work" modules
[[ -s $work/huawei-wmi.ko ]] || fail 'build produced no module'
[[ $(modinfo -F vermagic "$work/huawei-wmi.ko") == "$(modinfo -F vermagic "$stock")" ]] || fail 'built module vermagic differs from stock'

if [[ $mode == --build-only ]]; then
    install -m 0644 "$work/huawei-wmi.ko" "$work/result.ko"
    mv -fT -- "$work/result.ko" "$output/huawei-wmi.ko"
    log "built $output/huawei-wmi.ko; nothing installed"
    exit 0
fi

for command in depmod lsinitcpio objcopy; do
    command -v "$command" >/dev/null || fail "missing dependency: $command"
done
[[ -r /usr/lib/limine/limine-common-functions ]] || fail 'Limine integration is unavailable'
# Resolve the same configured UKI paths as the Limine package helper.
# shellcheck source=/dev/null
source /usr/lib/limine/limine-common-functions
initialize_header || fail 'cannot initialize Limine boot configuration'
[[ ${ENABLE_UKI:-} == yes ]] && is_uefi || fail 'automatic deployment supports Limine UEFI UKIs only'
# This overlay is unsigned; never install it under Secure Boot or lockdown.
secure_boot=/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c
[[ -r $secure_boot ]] || fail 'cannot determine Secure Boot state'
state=$(python3 - "$secure_boot" <<'PY'
from pathlib import Path
import sys
data = Path(sys.argv[1]).read_bytes()
if len(data) != 5 or data[4] not in (0, 1):
    raise SystemExit('invalid Secure Boot EFI variable')
print(data[4])
PY
) || fail 'cannot determine Secure Boot state'
[[ $state == 0 ]] || fail 'Secure Boot is enabled; unsigned module is unsupported'
if [[ -r /sys/kernel/security/lockdown ]]; then
    [[ $(</sys/kernel/security/lockdown) == *'[none]'* ]] || fail 'kernel lockdown may reject the unsigned module'
fi
prefix=${MACHINE_ID}
if [[ ${CUSTOM_UKI_NAME:-} =~ ^[a-z0-9]+$ ]]; then prefix=$CUSTOM_UKI_NAME; fi
image="$ESP_PATH/EFI/Linux/${prefix}_linux-omarchy.efi"
[[ -s $image ]] || fail "cannot inspect target UKI $image"
objcopy --dump-section .uname="$work/uki.uname" "$image" "$work/uki-copy.efi" || fail "cannot read $image kernel release"
python3 - "$work/uki.uname" "$kver" <<'PY'
from pathlib import Path
import sys
if Path(sys.argv[1]).read_bytes().rstrip(b'\0\n') != sys.argv[2].encode():
    raise SystemExit('UKI kernel release does not match target')
PY
lsinitcpio --list "$image" > "$work/uki.files" || fail "cannot inspect modules in $image"
if grep -Eq '(^|/)huawei[-_]wmi\.ko([.][^/]*)?$' "$work/uki.files"; then
    fail "target UKI embeds huawei-wmi; a target-specific UKI rebuild is required before activation"
fi
# The fallback remains untouched as a recovery image, but may contain an old
# copy. Tell the operator rather than claiming it uses the disk overlay.
fallback="$ESP_PATH/EFI/Linux/${prefix}_linux-omarchy-fallback.efi"
if [[ -f $fallback ]]; then
    lsinitcpio --list "$fallback" > "$work/fallback.files" || fail "cannot inspect fallback UKI $fallback"
    if grep -Eq '(^|/)huawei[-_]wmi\.ko([.][^/]*)?$' "$work/fallback.files"; then
        printf 'honor-modules: warning: fallback UKI embeds huawei-wmi and remains unchanged\n' >&2
    fi
fi

updates=$moddir/updates
mkdir -p "$updates"
old=$updates/huawei-wmi.ko
had_old=false
if [[ -e $old ]]; then cp -a -- "$old" "$work/previous.ko"; had_old=true; fi
rollback_module() {
    rm -f -- "$updates/.huawei-wmi.ko.new"
    if $had_old; then install -m 0644 "$work/previous.ko" "$old"; else rm -f -- "$old"; fi
    depmod "$kver" || true
}
trap 'status=$?; if (( status != 0 )); then rollback_module; fi; rm -rf -- "$work"' EXIT
install -m 0644 "$work/huawei-wmi.ko" "$updates/.huawei-wmi.ko.new"
mv -f -- "$updates/.huawei-wmi.ko.new" "$old"
depmod "$kver"
resolved=$(modinfo -k "$kver" -n huawei-wmi)
[[ $(realpath -e "$resolved") == $(realpath -e "$old") ]] || fail 'depmod does not select the overlay'

trap 'rm -rf -- "$work"' EXIT
log "installed huawei-wmi for $kver; UKIs unchanged; reboot to activate"
