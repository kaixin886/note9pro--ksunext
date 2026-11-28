#!/usr/bin/env bash
# gauguin (Redmi Note 9 Pro 5G, SM7225/lito) KernelSU-Next kernel
# builder for CI.
#
# This is a "slim" repository: it carries no kernel sources. The build
# downloads three commit-pinned tarballs, assembles the tree, compiles
# and packages:
#
#   1. Xiaomi gauguin-r-oss kernel source (4.19.113, the exact source
#      of the stock MIUI V14.0.2.0.SJSCNXM kernel)
#   2. patches/0001-ufs-crypto-restore.patch
#      Xiaomi's drop has its UFS inline-crypto support stripped (hba
#      struct fields, Makefile objects and two call sites removed)
#      while lito_defconfig enables it; this patch restores the
#      missing pieces so the tree builds as configured.
#   3. KernelSU-Next (legacy branch) vendored into drivers/kernelsu,
#      with kernel/include/uapi (a symlink in the KSU repo) replaced
#      by a real copy of the repo-root uapi/ headers.
#   4. patches/0002-ksunext-integration.patch
#      Manual-hook integration points: drivers/{Makefile,Kconfig},
#      fs/{exec,open,stat,read_write}.c, drivers/input/input.c,
#      kernel/reboot.c. KSU Kconfig symbols are enabled below via
#      scripts/config, not by patching the defconfig.
#   5. patches/0003-techpack-include-paths.patch
#      Many techpack camera/display Makefiles omit their own directory
#      from ccflags, so a header included from a sibling directory
#      cannot find its own-dir headers (e.g. cam_sensor_i2c.h asking
#      for cam_cci_dev.h); this patch adds the missing -I line to each.
#   6. patches/0004-lib-string-stpcpy.patch
#      4.19 lib/string.c has no stpcpy(), but Clang optimises
#      sprintf(p, "%s", s) / strcpy() calls whose return value is
#      used into stpcpy() (drivers/tty/tty_io.c tty_line_name);
#      the final link then fails with "undefined symbol: stpcpy".
#      This patch provides stpcpy() + its declaration.
#   7. patches/0005-path-umount-backport.patch
#      Backports the 5.9 path_umount() helper (thin wrapper over
#      the static do_umount()) + its declaration: 4.19 has none,
#      but KernelSU-Next's kernel_umount feature calls it, failing
#      the final vmlinux link with "undefined symbol: path_umount".
#   8. patches/0006-gsi-crc-fix.patch
#      genksyms silently drops the CRC for gsi_write_channel_scratch
#      (its prototype takes union __packed gsi_channel_scratch by
#      value, and the static helper __gsi_update_mhi_channel_scratch
#      in the same TU returns that union by value, which clobbers
#      the union's recorded expansion to UNKNOWN); modpost warns
#      "version generation failed" and ld.lld then fails the
#      vmlinux link on the ABS32 relocation against the undefined
#      weak __crc_gsi_write_channel_scratch. Fix: the helper writes
#      through an out-pointer instead of returning the union by
#      value (static, single call site, no ABI change; the exported
#      signatures are untouched, and the CRC now computes as
#      0x477d71bc, the same value genksyms gives the type in
#      isolation). Verified on the real preprocessed TU: 46/46 CRCs.
#      NOTE (red line): CONFIG_MODVERSIONS must stay enabled. AK3
#      only replaces the kernel Image; the stock vendor modules
#      load against it, and disabling MODVERSIONS changes vermagic
#      (drops "modversions"), so those modules would refuse to
#      load. The __crc_gsi_write_channel_scratch link error must
#      be fixed per-symbol, never by turning MODVERSIONS off.
#
# Defconfig choice: vendor/lito_defconfig. The device-specific
# vendor/gauguin_user_defconfig was evaluated and rejected: it leaves
# CONFIG_SCSI_UFS_CRYPTO unset (its Kconfig has no default y), which
# would silently drop the UFS crypto support the stock kernel ships.
# lito_defconfig enables BLK_INLINE_ENCRYPTION, SCSI_UFS_CRYPTO and
# SCSI_UFS_CRYPTO_QTI; CONFIG_LOCALVERSION is set to "-perf" below so
# the release string matches stock (4.19.113-perf).
#
# Outputs land in ./out :
#   gauguin-ksunext-ak3.zip  AnyKernel3 package: the kernel Image
#                            only. AK3 repacks the device's stock
#                            boot, reusing the stock ramdisk and dtb
#                            (this source drop ships no gauguin dts,
#                            hence no new dtb can or should be made).
#   Image                    raw kernel image (uncompressed; the
#                            defconfig sets
#                            CONFIG_BUILD_ARM64_UNCOMPRESSED_KERNEL)
#   .config                  configuration used for the build
#   utsrelease.txt           kernel release string (4.19.113-perf)
#   SHA256SUMS               checksums
set -euo pipefail

ROOT="$(pwd)"
OUT="$ROOT/out"
# Keep the work tree outside this git checkout when possible: the
# kernel's scripts/setlocalversion probes parent directories for a
# .git and would otherwise decorate the release string with the CI
# repo's SCM state.
if [ -n "${RUNNER_TEMP:-}" ]; then
  WORK="$RUNNER_TEMP/note9pro-ksunext-work"
else
  WORK="$ROOT/work"
fi
mkdir -p "$OUT" "$WORK"

# ------------------------------------------------------- pinned sources
XIAOMI_SHA="f205e61e363a47c2fd794556f6281a3008f8bedc"
XIAOMI_URL="https://github.com/MiCode/Xiaomi_Kernel_OpenSource/archive/${XIAOMI_SHA}.tar.gz"
KSU_SHA="e5f5ec998de88b9fc43c62cff8f7ae12d3f4800a"
KSU_URL="https://github.com/KernelSU-Next/KernelSU-Next/archive/${KSU_SHA}.tar.gz"
AK3_SHA="41f04bdb4ee30a44e429c2c1131d5e8bb32b15f1"
AK3_URL="https://github.com/osm0sis/AnyKernel3/archive/${AK3_SHA}.tar.gz"

DEFCONFIG="vendor/lito_defconfig"
CLANG_BRANCH="android-12.0.0_r1"   # Android 12 prebuilts release tag
CLANG_WANT="clang-r416183b"        # Clang 12.0.5, period-correct for 4.19
ZYCLANG_URL="https://github.com/ZyCromerZ/Clang/releases/download/14.0.6-20261022-release/Clang-14.0.6-20261022.tar.gz"
# KernelSU-Next legacy tip e5f5ec99 counts 3038 commits, so a genuine
# checkout reports KSU_VERSION = 30000 + 3038 + 289 = 33327. The KSU
# sources arrive as a tarball (no .git for Kbuild to count), so pin
# the same number explicitly.
KSU_VERSION_OVERRIDE="33327"
UTSRELEASE_WANT="4.19.113-perf"

step() { echo; echo "===== $* ====="; }

# ------------------------------------------------------------------ deps
step "install host dependencies"
sudo apt-get update -qq
sudo apt-get install -y -qq --no-install-recommends \
  bc bison flex libssl-dev libelf-dev libdw-dev dwarves \
  zip unzip python3 git curl wget xz-utils zstd patch \
  build-essential gcc-aarch64-linux-gnu gcc-arm-linux-gnueabi

# ------------------------------------------------------------- fetch tree
step "download pinned tarballs"
curl -fL -o "$WORK/xiaomi.tar.gz" "$XIAOMI_URL"
curl -fL -o "$WORK/ksu.tar.gz" "$KSU_URL"
curl -fL -o "$WORK/ak3.tar.gz" "$AK3_URL"

KSRC="$WORK/kernel-src"
KSUSRC="$WORK/ksu-src"
mkdir -p "$KSRC" "$KSUSRC"
tar -xzf "$WORK/xiaomi.tar.gz" -C "$KSRC" --strip-components=1
tar -xzf "$WORK/ksu.tar.gz" -C "$KSUSRC" --strip-components=1

step "apply patches/0001 (restore UFS inline crypto)"
( cd "$KSRC" && patch -p1 < "$ROOT/patches/0001-ufs-crypto-restore.patch" )

step "vendor KernelSU-Next into drivers/kernelsu"
cp -a "$KSUSRC/kernel" "$KSRC/drivers/kernelsu"
# kernel/include/uapi is a symlink to the repo-root uapi/ directory;
# replace it with a real copy so the vendored tree is self-contained.
rm "$KSRC/drivers/kernelsu/include/uapi"
cp -a "$KSUSRC/uapi" "$KSRC/drivers/kernelsu/include/uapi"

step "apply patches/0002 (KernelSU manual-hook integration)"
( cd "$KSRC" && patch -p1 < "$ROOT/patches/0002-ksunext-integration.patch" )

step "apply patches/0003 (techpack include paths: own-dir -I for camera/display Makefiles)"
( cd "$KSRC" && patch -p1 < "$ROOT/patches/0003-techpack-include-paths.patch" )

step "apply patches/0004 (lib/string: provide stpcpy for Clang)"
( cd "$KSRC" && patch -p1 < "$ROOT/patches/0004-lib-string-stpcpy.patch" )

step "apply patches/0005 (backport path_umount for KernelSU kernel_umount)"
( cd "$KSRC" && patch -p1 < "$ROOT/patches/0005-path-umount-backport.patch" )

step "apply patches/0006 (msm gsi: fix missing __crc_gsi_write_channel_scratch)"
( cd "$KSRC" && patch -p1 < "$ROOT/patches/0006-gsi-crc-fix.patch" )

# An empty .scmversion makes scripts/setlocalversion report no SCM
# version at all, keeping the release string exactly
# "4.19.113-perf" regardless of the surrounding checkout state.
: > "$KSRC/.scmversion"

# ------------------------------------------------------------------ clang
step "fetch AOSP clang ($CLANG_WANT, branch $CLANG_BRANCH)"
TOOLBIN="$WORK/toolchain/bin"
mkdir -p "$TOOLBIN"
CLANG_HOME=""
if git clone --depth 1 --filter=blob:none --sparse --branch "$CLANG_BRANCH" \
      https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86 \
      "$WORK/clang-prebuilts" 2>"$WORK/clang-clone.log"; then
  git -C "$WORK/clang-prebuilts" sparse-checkout set "$CLANG_WANT" || true
  if [ -x "$WORK/clang-prebuilts/$CLANG_WANT/bin/clang" ]; then
    CLANG_HOME="$WORK/clang-prebuilts/$CLANG_WANT"
  fi
else
  echo "googlesource sparse clone failed, see work/clang-clone.log"
fi

if [ -z "$CLANG_HOME" ]; then
  step "fallback: ZyCromerZ Clang 14"
  mkdir -p "$WORK/zyclang"
  curl -sL "$ZYCLANG_URL" | tar -xz -C "$WORK/zyclang"
  ZBIN="$(find "$WORK/zyclang" -maxdepth 3 -name clang -type f -path "*/bin/*" | head -1 || true)"
  if [ -n "$ZBIN" ]; then
    CLANG_HOME="$(dirname "$(dirname "$ZBIN")")"
  fi
fi

if [ -z "$CLANG_HOME" ] || [ ! -x "$CLANG_HOME/bin/clang" ]; then
  echo "ERROR: no usable clang toolchain" >&2
  exit 1
fi
# AOSP clang ships `clang` as a wrapper that execs a sibling
# `clang-real`; link the whole bin directory so every sibling stays
# resolvable.
for f in "$CLANG_HOME/bin/"*; do
  [ -e "$f" ] && ln -sf "$f" "$TOOLBIN/$(basename "$f")"
done
export PATH="$TOOLBIN:$PATH"
clang --version | head -2

# ---------------------------------------------------------- gcc tc shim
step "prepare GNU cross-toolchain shim for clang"
# This tree's top Makefile has two clang blocks that between them pass
# -no-integrated-as unconditionally, plus --gcc-toolchain values derived
# from `which aarch64-linux-gnu-elfedit` and from `which $(LD)` -- the
# latter resolves to ld.lld, i.e. the clang tree itself, which contains
# no GNU assembler. Clang then cannot find aarch64-linux-gnu-as and
# falls back to the host /usr/bin/as, which rejects the -EL flag and
# kills the build at scripts/mod/empty.o. Give clang a classic GCC
# toolchain root holding the apt cross tools under both layouts it
# searches (<root>/bin/<triple>-as and <root>/<triple>/bin/as), and pin
# both make variables on the command line, which overrides the
# Makefile's own := derivations.
GCCTC="$WORK/gcctc"
mkdir -p "$GCCTC/bin" "$GCCTC/aarch64-linux-gnu/bin"
for t in as ld ar nm objcopy objdump strip readelf elfedit ranlib; do
  src="$(command -v "aarch64-linux-gnu-$t" || true)"
  if [ -n "$src" ]; then
    ln -sf "$src" "$GCCTC/bin/aarch64-linux-gnu-$t"
    ln -sf "$src" "$GCCTC/aarch64-linux-gnu/bin/$t"
  fi
done
if [ ! -e "$GCCTC/aarch64-linux-gnu/bin/as" ]; then
  echo "ERROR: aarch64-linux-gnu-as not found (gcc-aarch64-linux-gnu missing?)" >&2
  exit 1
fi

# ------------------------------------------------------------------ build
# HOSTCFLAGS is appended to KBUILD_HOSTCFLAGS by the top Makefile;
# -fcommon works around the duplicate yylloc definition in this
# tree's old scripts/dtc, which modern host GCC (>= 10, -fno-common
# by default) refuses to link.
# Passing CC on the command line also bypasses the tree's Python-2
# scripts/gcc-wrapper.py, which the top Makefile would otherwise
# wrap around the compiler.
MAKE_ARGS=(
  ARCH=arm64
  CC=clang
  HOSTCC=gcc
  HOSTCFLAGS="-fcommon"
  CLANG_TRIPLE=aarch64-linux-gnu-
  CROSS_COMPILE=aarch64-linux-gnu-
  CROSS_COMPILE_ARM32=arm-linux-gnueabi-
  GCC_TOOLCHAIN="$GCCTC"
  GCC_TOOLCHAIN_DIR="$GCCTC/bin"
  LD=ld.lld
  AR=llvm-ar
  NM=llvm-nm
  OBJCOPY=llvm-objcopy
  OBJDUMP=llvm-objdump
  STRIP=llvm-strip
  KSU_VERSION_OVERRIDE="$KSU_VERSION_OVERRIDE"
)

step "defconfig ($DEFCONFIG) + KernelSU/localversion config"
( cd "$KSRC" && make "${MAKE_ARGS[@]}" "$DEFCONFIG" )
# KSU defaults to y in its Kconfig, but KSU_MANUAL_HOOK defaults to
# y only when KPROBES is off; set both explicitly for determinism.
# MODVERSIONS stays on (see header note): the stock vendor modules
# load against this Image and need matching vermagic.
"$KSRC/scripts/config" --file "$KSRC/.config" \
  --enable KSU \
  --enable KSU_MANUAL_HOOK \
  --set-str LOCALVERSION "-perf"
( cd "$KSRC" && make "${MAKE_ARGS[@]}" olddefconfig )

step "verify .config"
for sym in CONFIG_KSU=y CONFIG_KSU_MANUAL_HOOK=y \
           CONFIG_BLK_INLINE_ENCRYPTION=y \
           CONFIG_SCSI_UFS_CRYPTO=y CONFIG_SCSI_UFS_CRYPTO_QTI=y \
           'CONFIG_LOCALVERSION="-perf"'; do
  if ! grep -qx "$sym" "$KSRC/.config"; then
    echo "ERROR: expected '$sym' in .config" >&2
    exit 1
  fi
done
echo ".config checks passed"

step "build Image"
( cd "$KSRC" && make "${MAKE_ARGS[@]}" -j"$(nproc --all)" Image )

cp "$KSRC/arch/arm64/boot/Image" "$OUT/Image"
cp "$KSRC/.config" "$OUT/.config"
( cd "$KSRC" && make "${MAKE_ARGS[@]}" -s kernelrelease ) > "$OUT/utsrelease.txt"
cat "$OUT/utsrelease.txt"
if [ "$(cat "$OUT/utsrelease.txt")" != "$UTSRELEASE_WANT" ]; then
  echo "ERROR: utsrelease is not $UTSRELEASE_WANT" >&2
  exit 1
fi

# ---------------------------------------------------------------- package
step "package AnyKernel3 zip"
AK3_STAGE="$WORK/ak3-stage"
rm -rf "$AK3_STAGE"
mkdir -p "$AK3_STAGE"
tar -xzf "$WORK/ak3.tar.gz" -C "$AK3_STAGE" --strip-components=1
cp "$ROOT/ak3/anykernel.sh" "$AK3_STAGE/anykernel.sh"
cp "$OUT/Image" "$AK3_STAGE/Image"
( cd "$AK3_STAGE" && zip -r -q "$OUT/gauguin-ksunext-ak3.zip" . )
ls -lh "$OUT/gauguin-ksunext-ak3.zip"

( cd "$OUT" && sha256sum Image gauguin-ksunext-ak3.zip .config > SHA256SUMS )
ls -lh "$OUT"
step "done"
