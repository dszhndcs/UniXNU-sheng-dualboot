#!/usr/bin/env bash
# Codemagic step 2: build macOS 27.3 (26C5035r) images and the complete root storage.
# Equivalent to .github/workflows/macos-lab.yml with page_size=16k, ram=12gb, root_storage=true.
set -euo pipefail

# Ensure the Rust toolchain (installed in the previous step) is on PATH for the
# NativeMetal plugin build. Homebrew's rustup is keg-only, so the proxies live
# under $(brew --prefix rustup)/bin. Belt-and-braces with the Homebrew bin symlinks.
export PATH="$(brew --prefix rustup)/bin:$PATH"

DEVICE="$CM_BUILD_DIR"
CORE="$DEVICE/UniXNU"
WORK="$CORE/out/sheng/macos-27.3-26C5035r/sheng_macos"
export UNIXNU_ROOT="$CORE"
export UNIXNU_UNIQUE_CHIP_ID="${UNIXNU_UNIQUE_CHIP_ID:-}"
# Refuse the official default seed: a shared 00000001 collides across devices and
# gets the Apple ID locked. A unique per-device seed is required (see codemagic.yaml).
if [ -z "$UNIXNU_UNIQUE_CHIP_ID" ] || [ "$UNIXNU_UNIQUE_CHIP_ID" = "00000001" ]; then
  echo "FATAL: UNIXNU_UNIQUE_CHIP_ID must be a unique per-device seed, not the default 00000001" >&2
  exit 1
fi
: "${UNIXNU_LAB_PASSWORD:?UNIXNU_LAB_PASSWORD must be set (prepare-macos-install.py refuses to run without it)}"
export UNIXNU_LAB_PASSWORD

echo "=== defconfig + fetch ==="
cd "$CORE"
./unixnu defconfig sheng_macos_defconfig -D "$DEVICE" --os macos-27
./unixnu fetch --os macos-27

echo "=== prepare fresh macOS Data seed and signed root windows ==="
python3 "$DEVICE/scripts/prepare-macos-install.py"

echo "=== download + extract official firmware (fingerprint/Keymaster TAs) ==="
# The board.toml [firmware] preflight that runs download-sheng-firmware.py +
# extract-sheng-firmware.py is invoked by UniXNU's firmware.build() step, which
# runs AFTER runtime.prepare(). runtime.prepare() is what runs the board.toml
# firmware_tools (stage-video/stage-devauth/stage-fingerprint). So without this,
# stage-fingerprint-firmware.py runs before fpcsheng.mbn/keymint.mbn exist and
# fails the build. Run the download + extract once here (they are idempotent and
# the later firmware.build() preflight early-exits) so the TAs are present first.
cd "$DEVICE"
python3 scripts/download-sheng-firmware.py
python3 scripts/extract-sheng-firmware.py --delete-archive

echo "=== package boot / payload / kernel (12 GB RAM, 16 KiB pages, NativeMetal) ==="
cd "$DEVICE"
scripts/package.sh \
  --os macos-27 \
  --page-size 16k \
  --ram 12gb \
  --gpu-backend native \
  --unixnu "$CORE" \
  --uefi "$DEVICE/uefi-sheng"

echo "=== build root storage (verified root windows) ==="
cd "$CORE"
# Official build guide recommends a dry run before the large userdata step.
./unixnu build userdata -D "$DEVICE" --os macos-27 --dry-run
python3 - <<'PY'
import os, subprocess, sys
sys.path.insert(0, 'scripts')
from unixnu.cli import parser
from unixnu.config import Context
device = os.environ['CM_BUILD_DIR']
ctx = Context(parser().parse_args(['build', 'userdata', '-D', device, '--os', 'macos-27']))
objects = []
for window in ctx.board['userdata']['windows']:
    name = window['name']
    objects += ['--object', f'{name}.vroot={ctx.tree}/build/verified-root-{name}/hashes.bin']
subprocess.run(['./unixnu', 'build', 'userdata', '--os', 'macos-27', *objects], check=True)
PY

echo "=== built files ==="
ls -l "$WORK/boot/" "$WORK/payload/payload.img" "$WORK/userdata/"
