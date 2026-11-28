# note9pro--ksunext

KernelSU-Next kernel for the Redmi Note 9 Pro 5G (gauguin, SM7225/lito),
built entirely in CI. This repository is intentionally "slim": it holds
only the build script, two patches and the AnyKernel3 installer script.
The kernel sources are downloaded at build time from commit-pinned
tarballs, so what gets built is exactly reproducible from this repo.

## Build flow (build.sh)

1. Download the three pinned tarballs below.
2. Apply `patches/0001-ufs-crypto-restore.patch` — Xiaomi's source drop
   has its UFS inline-crypto support stripped (struct fields, Makefile
   objects, two call sites) while the defconfig enables it; the patch
   restores the missing pieces.
3. Vendor KernelSU-Next's `kernel/` as `drivers/kernelsu`, replacing
   the `include/uapi` symlink with a real copy of the repo-root `uapi/`.
4. Apply `patches/0002-ksunext-integration.patch` — the manual-hook
   integration points in `drivers/{Makefile,Kconfig}`, `fs/*.c`,
   `drivers/input/input.c` and `kernel/reboot.c`.
5. Configure with `vendor/lito_defconfig` (the device-specific
   `gauguin_user_defconfig` leaves `CONFIG_SCSI_UFS_CRYPTO` unset and
   was rejected), enable `CONFIG_KSU` / `CONFIG_KSU_MANUAL_HOOK` and
   set `CONFIG_LOCALVERSION="-perf"` via `scripts/config`, then build
   `Image` with Clang.
6. Package an AnyKernel3 zip: upstream AK3 contents with this repo's
   `ak3/anykernel.sh` overlaid (device check: gauguin), plus the Image.
   Flashing repacks the stock boot, reusing the stock ramdisk and dtb.

Outputs in `out/`: `gauguin-ksunext-ak3.zip`, `Image`, `.config`,
`utsrelease.txt` (must read `4.19.113-perf`; the build fails if not),
`SHA256SUMS`.

## Pinned versions

| Component | Source | Commit |
|---|---|---|
| Kernel source | MiCode/Xiaomi_Kernel_OpenSource (gauguin-r-oss) | `f205e61e363a47c2fd794556f6281a3008f8bedc` |
| KernelSU-Next | KernelSU-Next/KernelSU-Next (legacy branch) | `e5f5ec998de88b9fc43c62cff8f7ae12d3f4800a` |
| AnyKernel3 | osm0sis/AnyKernel3 (master) | `41f04bdb4ee30a44e429c2c1131d5e8bb32b15f1` |
| Compiler (primary) | AOSP prebuilts clang, branch android-12.0.0_r1 | `clang-r416183b` (Clang 12.0.5) |
| Compiler (fallback) | ZyCromerZ Clang release | 14.0.6-20261022 |

`KSU_VERSION_OVERRIDE=33327` is passed to the build: the pinned
KernelSU-Next legacy tip is 3038 commits deep, and 30000 + 3038 + 289
= 33327 is what a genuine git checkout would report; the tarball has
no `.git` for Kbuild to count.
