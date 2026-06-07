# gki-header-sysroots

Prebuilt **Android GKI external-module build kits** (arm64), packaged so an
out-of-tree kernel module can be **built into a real `.ko` with a stock `clang`**
— no multi-GB kernel tree, no Bazel/kleaf, no version-matched toolchain.

Each release ships, per GKI target, a `<target>.tar.zst` that is exactly what the
kernel's own `scripts/package/install-extmod-build` (the `linux-headers` packager)
produces:

```
<target>/
├── include/  arch/arm64/include/      real upstream headers (+ uapi)
├── include/generated/  …/generated/   CONFIG-derived (autoconf.h …) from gki_defconfig
├── Makefile  arch/arm64/Makefile      the kbuild entry points
├── scripts/                           kbuild Makefiles + PREBUILT host tools (modpost, fixdep) + module.lds
├── Module.symvers                     empty (no CRCs -> modpost warns, not fatal)
├── MANIFEST  NOTICE                    provenance + GPL-2.0 redistribution notice
```

## Why

AOSP only ships `kernel-uapi-headers` (the userspace UAPI subset), **not** the
internal + generated headers and kbuild glue a module build needs. Getting those
today means cloning the multi-GB tree and running `modules_prepare`, or going
through kleaf **DDK** (Bazel- and version-matched-clang-coupled). This artifact is
the lightweight alternative: one tarball + a stock-`clang` `make`, for a fast
per-PR `.ko` build / compile gate in any out-of-tree GKI module repo.

## Targets

| Target            | Kernel   | Source (kernel/common)  |
|-------------------|----------|-------------------------|
| `android16-6.12`  | 6.12.81  | branch `android16-6.12` |
| `android17-6.18`  | 6.18.17  | branch `android17-6.18` |

Exact source commit + `gki_defconfig` hash are in each archive's `MANIFEST`;
each release lists per-asset `sha256` (`SHA256SUMS`).

## Use it

```sh
# 1. fetch + verify + install a target (public repo: anonymous download)
curl -fSLO https://github.com/zekaizer/gki-header-sysroots/releases/download/<tag>/android16-6.12.tar.zst
sha256sum -c <(grep android16-6.12.tar.zst SHA256SUMS)
mkdir -p kit && tar --use-compress-program=unzstd -xf android16-6.12.tar.zst -C kit
KIT=$PWD/kit/android16-6.12

# 2. build your module into a .ko (objects stay out of your source dir)
make -C "$KIT" M=$PWD/mymod ARCH=arm64 LLVM=1 LLVM_IAS=1 KBUILD_MODPOST_WARN=1 modules
```

Needs on PATH: `clang`, `ld.lld` + `llvm-*` (LLVM=1), `make`, `zstd`
(Debian/Ubuntu: `apt-get install clang lld llvm make zstd`).

To keep your source tree clean, either build a symlink farm pointing at it, or on
kernels ≥ 6.13 pass `MO=<out>` for a native separate output directory.

## Scope & caveats

- **Builds a `.ko`, but not a loadable one.** With an empty `Module.symvers` there
  are no symbol CRCs / `vermagic` match / signing (`KBUILD_MODPOST_WARN=1` lets
  modpost warn on in-kernel symbols, which resolve at load time). It proves the
  module **builds** against each GKI target; for a device-loadable module use the
  full GKI build (kleaf, or `make -C <tree>` with the version-matched clang).
- **CONFIG is baked** to `gki_defconfig`. Correct only for a module targeting the
  production GKI KMI; a debug/custom-defconfig kernel changes struct layouts the
  baked `autoconf.h` cannot represent.
- **Sysroots/kits are NOT interchangeable across branches** (e.g.
  `CONFIG_DMABUF_SYSFS_STATS` differs 6.12 vs 6.18). Pick the kit matching your
  device kernel's branch + commit.
- **Stock vs matched clang**: AOSP officially supports only the branch-matched
  clang. A stock clang compiles+links the `.ko` fine at the object level; it does
  not guarantee the KMI/CFI ABI a shipped image needs. This is a build/compile
  gate, not a release toolchain.
- **arm64 only** (the GKI-dominant arch).

## Regenerate

`scripts/vendor-extmod-kit.sh` runs the kernel's `install-extmod-build` against a
`modules_prepare`d tree, normalizes `generated/compile.h`, and packages the kit.
See the script header for the expected inputs.

## License

The headers/scripts are Linux kernel source, **GPL-2.0-only** (per-file SPDX tags
preserved); see `LICENSE` and each archive's `NOTICE`.
