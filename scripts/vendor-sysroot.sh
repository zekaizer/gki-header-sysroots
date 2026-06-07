#!/usr/bin/env bash
#
# Vendor a minimal-but-complete GKI header sysroot into the repo so the dbp
# module can be compile-checked with NO external kernel tree (see
# scripts/check-module.sh). This embeds the REAL kernel headers -- not a
# hand-written shim -- so the check sees the genuine KMI signatures, struct
# layouts and macros for each target.
#
# What goes in the sysroot (normalized to relative paths so it is portable):
#   <target>/include/...                       source headers   (kernels/<target>/include)
#   <target>/arch/arm64/include/...            source arch hdrs (kernels/<target>/arch/arm64/include)
#   <target>/include/generated/...            config-derived   (build/<target>/obj/include/generated)
#   <target>/arch/arm64/include/generated/... config-derived   (build/<target>/obj/arch/arm64/include/generated)
#
# The generated/ headers (autoconf.h, ...) come from `make modules_prepare`
# (run by scripts/build-module.sh) and pin the .config (gki_defconfig). They are
# version- AND config-specific, which is exactly why they must be captured here
# rather than regenerated on a stock runner.
#
# This script is the ONLY step that needs the external kernel tree + the matched
# toolchain's modules_prepare output. It is run rarely (on a kernel bump), then
# the compressed sysroot is committed and every build/CI run is hermetic.
#
# Usage:
#   scripts/build-module.sh <target>     # first: produce build/<target>/obj (modules_prepare)
#   scripts/vendor-sysroot.sh            # then: vendor all targets
#   scripts/vendor-sysroot.sh android16-6.12
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Archives are build artifacts to be PUBLISHED as GitHub release assets
# (scripts/publish-sysroot.sh), not committed -- so they land in a gitignored
# dist dir, never in the tree. The repo commits only ci/sysroot.lock (the pin).
OUT_DIR="$REPO_ROOT/build/sysroot-dist"
ALL_TARGETS=(android16-6.12 android17-6.18)

vendor_one() {
	local key="$1"
	local ksrc="$REPO_ROOT/kernels/$key"          # source tree (gitignored symlink)
	local obj="$REPO_ROOT/build/$key/obj"          # modules_prepare output (gitignored)

	[[ -d "$ksrc/include" ]]                || { echo "error: source headers missing: $ksrc/include (link kernels/$key)" >&2; return 2; }
	[[ -d "$obj/include/generated" ]]      || { echo "error: generated headers missing: $obj/include/generated (run scripts/build-module.sh $key first)" >&2; return 2; }

	local stage; stage="$(mktemp -d)"
	local root="$stage/$key"

	echo "=== vendoring $key ==="
	# Source headers (arch-neutral include/ + arm64 arch headers).
	mkdir -p "$root/arch/arm64"
	cp -a "$ksrc/include"            "$root/include"
	cp -a "$ksrc/arch/arm64/include" "$root/arch/arm64/include"
	# Config-derived generated headers, merged into the same roots the kernel
	# build searches (source include/ has no generated/ subdir, so no collision).
	cp -a "$obj/include/generated"            "$root/include/generated"
	cp -a "$obj/arch/arm64/include/generated" "$root/arch/arm64/include/generated"

	# Normalize generated/compile.h: it bakes the producer's username/hostname
	# (LINUX_COMPILE_BY/HOST), which would leak PII into a PUBLIC artifact and
	# break byte-reproducibility. It is not pulled by an out-of-tree module
	# compile, so pinning it to stable values is safe.
	local comph="$root/include/generated/compile.h"
	if [[ -f "$comph" ]]; then
		sed -i -e 's/^#define LINUX_COMPILE_BY.*/#define LINUX_COMPILE_BY "gki-header-sysroots"/' \
		       -e 's/^#define LINUX_COMPILE_HOST.*/#define LINUX_COMPILE_HOST "reproducible"/' "$comph"
	fi

	local sha ver dchash
	sha="$(git -C "$(readlink -f "$ksrc")" rev-parse HEAD 2>/dev/null || echo unknown)"
	ver="$(make -s -C "$ksrc" kernelversion 2>/dev/null || echo '?')"
	dchash="$(sha256sum "$obj/.config" 2>/dev/null | cut -c1-16 || echo unknown)"

	# Ship the consumer contract INSIDE the artifact (the eval's top reuse fix):
	# a clang response file with an @SYSROOT@ placeholder, so other projects do
	# not reverse-engineer the ~25-flag invocation. -O2 is MANDATORY (arm64
	# asm-goto / ALTERNATIVE() need it to fold 'i'/'%c' immediate operands).
	# NOTE: clang response files (@file) do NOT support '#' comments -- every line
	# must be a flag. Usage docs live in MANIFEST, not here.
	cat > "$root/sysroot.cflags" <<-'CFLAGS'
		--target=aarch64-linux-gnu
		-nostdinc
		-I@SYSROOT@/arch/arm64/include
		-I@SYSROOT@/arch/arm64/include/generated
		-I@SYSROOT@/include
		-I@SYSROOT@/include/generated
		-I@SYSROOT@/arch/arm64/include/uapi
		-I@SYSROOT@/arch/arm64/include/generated/uapi
		-I@SYSROOT@/include/uapi
		-I@SYSROOT@/include/generated/uapi
		-include @SYSROOT@/include/linux/compiler-version.h
		-include @SYSROOT@/include/linux/kconfig.h
		-include @SYSROOT@/include/linux/compiler_types.h
		-D__KERNEL__
		-DMODULE
		-std=gnu11
		-O2
		-mlittle-endian
		-mgeneral-regs-only
		-fno-PIE
		-fshort-wchar
		-funsigned-char
		-fno-strict-aliasing
		-DKASAN_SHADOW_SCALE_SHIFT=
		-DCONFIG_CC_HAS_K_CONSTRAINT=1
		-DARM64_ASM_ARCH='"armv8.5-a"'
		-Wno-psabi
	CFLAGS

	cat > "$root/MANIFEST" <<-EOF
		# gki-header-sysroot -- provenance + reuse contract
		target           = $key
		arch             = arm64
		kernel_version   = $ver
		source_tree      = android.googlesource.com/kernel/common
		source_branch    = $key
		source_commit    = $sha
		config           = gki_defconfig
		config_sha256_16 = $dchash
		contents         = include/ + arch/arm64/include/ + generated/ (config-derived) + sysroot.cflags
		scope            = compile-check to .o with a stock clang; NO Module.symvers/CRC/vermagic, NOT loadable
		# Reuse: sed 's|@SYSROOT@|<abs path to this dir>|g' sysroot.cflags > r.cflags
		#   clang @r.cflags -DKBUILD_MODNAME='"mymod"' -D__KBUILD_MODNAME=kmod_mymod \\
		#         -DKBUILD_BASENAME='"foo"' -I<your/module/include> -c foo.c -o foo.o
		#   (-O2 in the fragment is MANDATORY for arm64 asm-goto / ALTERNATIVE())
		license          = GPL-2.0-only (see NOTICE); per-file SPDX tags preserved
		# CONFIG is BAKED: every CONFIG_* answers as gki_defconfig. Reuse ONLY for
		# modules targeting the production GKI KMI on a gki_defconfig-derived kernel.
		# Sysroots for different GKI branches are NOT interchangeable.
	EOF

	cat > "$root/NOTICE" <<-EOF
		Linux kernel headers from the Android Generic Kernel Image (GKI), branch
		$key, commit $sha (android.googlesource.com/kernel/common), plus headers
		emitted by 'make modules_prepare' with gki_defconfig (arm64).

		Licensed GPL-2.0-only (per-file SPDX tags preserved). This is a
		redistribution of GPL-2.0 source so out-of-tree GKI modules can be
		compile-checked without the full kernel tree. No warranty.
	EOF

	mkdir -p "$OUT_DIR"
	local archive="$OUT_DIR/$key.tar.zst"
	# Reproducible tar (sorted names, zeroed owner/mtime) so re-vendoring
	# identical headers yields identical bytes (stable sha256 across machines).
	tar --sort=name --mtime='@0' --owner=0 --group=0 --numeric-owner \
	    -C "$stage" -cf - "$key" \
	    | zstd -19 -q -f -o "$archive"

	local count arckb
	count="$(find "$root" -type f | wc -l)"
	arckb="$(du -k "$archive" | cut -f1)"
	rm -rf "$stage"
	echo ">>> wrote $archive ($((arckb / 1024)) MiB, $count files, kernel $ver @ ${sha:0:12}, cfg $dchash)"
}

main() {
	local -a targets
	if [[ $# -eq 0 || "${1:-}" == "all" ]]; then targets=("${ALL_TARGETS[@]}"); else targets=("$@"); fi
	for t in "${targets[@]}"; do vendor_one "$t"; done
}

main "$@"
