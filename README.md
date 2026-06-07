# gki-header-sysroots

Prebuilt **Android GKI kernel header sysroots** (arm64), packaged so an
**out-of-tree kernel module can be compile-checked with a stock `clang` — no
multi-GB kernel tree, no Bazel/kleaf, no version-matched toolchain.**

Each release ships, per GKI target, a `<target>.tar.zst` containing the *real*
upstream kernel headers needed to compile a module:

```
<target>/
├── include/                        full source include/        (~6.3k headers, arch-neutral)
├── arch/arm64/include/             arm64 source arch headers
├── include/generated/              CONFIG-derived (autoconf.h …) from `make modules_prepare` + gki_defconfig
├── arch/arm64/include/generated/   CONFIG-derived arm64 generated headers
├── sysroot.cflags                  the clang invocation contract (response file, @SYSROOT@ placeholder)
├── MANIFEST                        provenance + reuse contract
└── NOTICE                          GPL-2.0 redistribution notice
```

## Why

The only header package AOSP routinely ships is `kernel-uapi-headers` — the
*userspace* UAPI subset, **not** the internal `include/` + generated headers a
module compile needs. Getting those today means cloning the multi-GB kernel tree
and running `modules_prepare`, or going through **kleaf DDK** (`all_headers_aarch64`),
which is Bazel- and version-matched-clang-coupled.

This artifact is the lightweight alternative: a single tarball + a stock-`clang`
one-liner, for a fast **per-PR compile gate** in any out-of-tree GKI module repo.

## Targets

| Target            | Kernel   | Source (kernel/common)            |
|-------------------|----------|-----------------------------------|
| `android16-6.12`  | 6.12.81  | branch `android16-6.12`           |
| `android17-6.18`  | 6.18.17  | branch `android17-6.18`           |

Exact source commit + `gki_defconfig` hash are in each archive's `MANIFEST`, and
each release lists per-asset `sha256` (`SHA256SUMS`).

## Use it

```sh
# 1. fetch + verify a target (public repo: anonymous download)
curl -fSLO https://github.com/zekaizer/gki-header-sysroots/releases/download/<tag>/android16-6.12.tar.zst
sha256sum -c <(grep android16-6.12.tar.zst SHA256SUMS)
mkdir -p sysroot && tar --use-compress-program=unzstd -xf android16-6.12.tar.zst -C sysroot
sr=$PWD/sysroot/android16-6.12

# 2. compile-check your module against it (the contract is shipped in the tarball)
sed "s|@SYSROOT@|$sr|g" "$sr/sysroot.cflags" > r.cflags
clang @r.cflags -DKBUILD_MODNAME='"mymod"' -D__KBUILD_MODNAME=kmod_mymod \
      -DKBUILD_BASENAME='"mymod"' -I path/to/your/uapi -c mymod.c -o mymod.o
```

## Scope & caveats (read before trusting a green check)

- **Compile-check only, to `.o`.** No `Module.symvers` / KMI symbol CRCs /
  `vermagic` / signing — it catches struct-layout / signature / macro drift
  (the high-value GKI churn), **not** unexported-symbol or loadability problems.
  For a loadable `.ko` use the full GKI build (kleaf, or `make -C <tree> M=…`
  with the version-matched clang).
- **CONFIG is baked.** Every `CONFIG_*` answers as `gki_defconfig`. This is
  correct **only** for a module targeting the production GKI KMI on a
  `gki_defconfig`-derived kernel. A debug kernel (LOCKDEP/KASAN debug variants)
  or a custom defconfig changes struct layouts the baked `autoconf.h` cannot
  represent. The source headers are generic; only the thin `generated/` layer is
  config-specific — regenerate it from your own `.config` if you differ.
- **Sysroots are NOT cross-interchangeable.** e.g. `CONFIG_DMABUF_SYSFS_STATS`
  differs between 6.12 and 6.18, changing `struct dma_buf`'s layout. Pick the
  target that matches your device kernel's branch+commit.
- **`-O2` is mandatory** in `sysroot.cflags`: arm64 `asm goto` / `ALTERNATIVE()`
  need the optimizer to fold `'i'`/`'%c'` immediate operands; at `-O0` clang
  errors on the constraint.
- **arm64 only** (the GKI-dominant arch). x86_64 (Cuttlefish/GSI) is not shipped.

## Regenerate

`scripts/vendor-sysroot.sh` produces the archives from a prepared kernel tree
(`kernels/<target>` = a `kernel/common` checkout) plus its `modules_prepare`
output (`build/<target>/obj`, ARCH=arm64, `gki_defconfig`). It normalizes
`generated/compile.h` (strips the producer's host/user), bakes `sysroot.cflags`
+ `MANIFEST` + `NOTICE`, and writes a reproducible `tar … | zstd -19`.

## License

The headers are Linux kernel source, **GPL-2.0-only** (per-file SPDX tags
preserved); see `LICENSE` and each archive's `NOTICE`. This repository
redistributes them for compile-checking out-of-tree GKI modules.
