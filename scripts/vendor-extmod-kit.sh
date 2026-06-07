#!/usr/bin/env bash
#
# Vendor a minimal-but-complete GKI **external-module build kit** so an
# out-of-tree kernel module can be built into a real .ko with a stock clang --
# NO multi-GB kernel tree and NO version-matched toolchain.
#
# Unlike a bare header sysroot, this kit is what the kernel's own
# `scripts/package/install-extmod-build` produces for the linux-headers package:
# the headers PLUS the kbuild Makefiles, the (prebuilt, host-arch) scripts host
# tools (modpost, fixdep), arch/<a>/Makefile, scripts/module.lds, the
# config-derived generated/ headers and an (empty) Module.symvers. With it,
#
#     make -C <kit> M=<module> ARCH=arm64 LLVM=1 KBUILD_MODPOST_WARN=1 modules
#
# runs the full Kbuild pipeline (compile -> modpost -> .mod.c -> link) and emits
# a <module>.ko. The .ko is a compile artifact: with no real Module.symvers there
# are no symbol CRCs and it is not loadable on a device (same as a non-KMI build);
# it validates that the module BUILDS against each GKI target.
#
# Inputs (producer side, has the GKI trees):
#   KSRC  - kernel source tree           (default: $PWD/kernels/<target>)
#   OBJ   - its `modules_prepare` output  (default: $PWD/build/<target>/obj)
#   CC/HOSTCC - the clang the tree was prepared with (default: clang)
#
# Output: $OUT_DIR/<target>.tar.zst (default OUT_DIR: $PWD/build/sysroot-dist).
#
# Usage:
#   scripts/vendor-extmod-kit.sh                 # all targets
#   scripts/vendor-extmod-kit.sh android16-6.12
#
set -euo pipefail

CWD="$PWD"
KERNELS_ROOT="${KERNELS_ROOT:-$CWD/kernels}"
BUILD_ROOT="${BUILD_ROOT:-$CWD/build}"
OUT_DIR="${OUT_DIR:-$CWD/build/sysroot-dist}"
CC="${CC:-clang}"
HOSTCC="${HOSTCC:-clang}"
ALL_TARGETS=(android16-6.12 android17-6.18)

vendor_one() {
	local key="$1"
	local ksrc="${KSRC:-$KERNELS_ROOT/$key}"
	local obj="${OBJ:-$BUILD_ROOT/$key/obj}"
	local installer="$ksrc/scripts/package/install-extmod-build"

	[[ -d "$ksrc/include" ]]   || { echo "error: source headers missing: $ksrc/include" >&2; return 2; }
	[[ -d "$obj/include/generated" ]] || { echo "error: no modules_prepare output: $obj (run a modules_prepare first)" >&2; return 2; }
	[[ -x "$installer" || -f "$installer" ]] || { echo "error: $installer not found (kernel too old?)" >&2; return 2; }

	local stage; stage="$(mktemp -d)"
	local kit="$stage/$key"

	echo "=== vendoring extmod kit: $key ==="
	# The kernel's own packager for the external-module build kit. Run from the
	# objtree with srctree/SRCARCH/CC/HOSTCC set, as the packaging Makefile does.
	( cd "$obj" && srctree="$ksrc" SRCARCH=arm64 CC="$CC" HOSTCC="$HOSTCC" \
	    sh "$installer" "$kit" ) >/dev/null 2>&1 || true   # tolerate the missing-Module.symvers stat

	# A modules_prepare-only tree has no Module.symvers; an empty one lets modpost
	# warn on (rather than fail) unresolved in-kernel symbols, exactly like
	# scripts/build-module.sh. Without it `make M=` errors at modpost.
	[[ -f "$kit/Module.symvers" ]] || : > "$kit/Module.symvers"

	# Normalize generated/compile.h (it bakes LINUX_COMPILE_BY/HOST -> the
	# producer's user/host); not load-bearing, strip the PII for a public artifact.
	local comph="$kit/include/generated/compile.h"
	if [[ -f "$comph" ]]; then
		sed -i -e 's/^#define LINUX_COMPILE_BY.*/#define LINUX_COMPILE_BY "gki-header-sysroots"/' \
		       -e 's/^#define LINUX_COMPILE_HOST.*/#define LINUX_COMPILE_HOST "reproducible"/' "$comph"
	fi

	local sha ver dchash
	sha="$(git -C "$(readlink -f "$ksrc")" rev-parse HEAD 2>/dev/null || echo unknown)"
	ver="$(cat "$kit/include/config/kernel.release" 2>/dev/null || echo '?')"
	dchash="$(sha256sum "$obj/.config" 2>/dev/null | cut -c1-16 || echo unknown)"

	cat > "$kit/MANIFEST" <<-EOF
		# gki extmod build kit -- provenance + usage
		target           = $key
		arch             = arm64
		kernel_release   = $ver
		source_tree      = android.googlesource.com/kernel/common
		source_branch    = $key
		source_commit    = $sha
		config           = gki_defconfig
		config_sha256_16 = $dchash
		contents         = headers + kbuild Makefiles + prebuilt host tools (modpost/fixdep) + module.lds + (empty) Module.symvers
		scope            = builds an out-of-tree module into a .ko with a STOCK clang; no symbol CRCs / not device-loadable
		license          = GPL-2.0-only (see NOTICE); per-file SPDX tags preserved
		# Build:  make -C <this dir> M=<module> ARCH=arm64 LLVM=1 LLVM_IAS=1 KBUILD_MODPOST_WARN=1 modules
		# Needs on PATH: clang, ld.lld, llvm-* (LLVM=1). CONFIG is baked to gki_defconfig.
	EOF
	cat > "$kit/NOTICE" <<-EOF
		Linux kernel external-module build kit from the Android GKI branch $key,
		commit $sha (android.googlesource.com/kernel/common), assembled by the
		kernel's scripts/package/install-extmod-build with gki_defconfig (arm64).
		GPL-2.0-only (per-file SPDX preserved). No warranty.
	EOF

	mkdir -p "$OUT_DIR"
	local archive="$OUT_DIR/$key.tar.zst"
	tar --sort=name --mtime='@0' --owner=0 --group=0 --numeric-owner \
	    -C "$stage" -cf - "$key" | zstd -19 -q -f -o "$archive"

	local count arckb
	count="$(find "$kit" -type f | wc -l)"
	arckb="$(du -k "$archive" | cut -f1)"
	rm -rf "$stage"
	echo ">>> wrote $archive ($((arckb / 1024)) MiB, $count files, $ver @ ${sha:0:12}, cfg $dchash)"
}

main() {
	local -a targets
	if [[ $# -eq 0 || "${1:-}" == "all" ]]; then targets=("${ALL_TARGETS[@]}"); else targets=("$@"); fi
	for t in "${targets[@]}"; do KSRC="" OBJ="" vendor_one "$t"; done
}

main "$@"
