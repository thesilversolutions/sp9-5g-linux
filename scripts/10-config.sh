#!/bin/bash
# Kernel config: install config/kernel.config (the fully resolved config of the daily kernel) as .config, run
# olddefconfig, and report any symbol that olddefconfig changed (none expected on the v7.3 + patches/series tree).
set -euo pipefail
WORK=${WORK:-/work}   # the repository checkout (mounted at /work in the builder VM; set WORK for another path)
KDIR=${KDIR:-$WORK/linux}   # kernel tree: v7.3 with patches/series applied
cd "$KDIR"
export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-
cp "$WORK/config/kernel.config" .config
make -s olddefconfig
norm() { grep -E '^CONFIG_|^# CONFIG_' "$1" | sed -E 's/^# (CONFIG_[A-Z0-9_]+) is not set/\1=n/' | sort; }
# Symbols that Kconfig probes from the build machine's toolchain (compiler/assembler/linker/rustc versions and
# features), not settings: they differ between machines and are left out of the comparison. A real consequence
# (e.g. Rust support appearing) still shows up as a change of an ordinary symbol.
probe='^[<>] CONFIG_((CC|GCC|CLANG|LD|LLD|AS|RUSTC|BINDGEN|PAHOLE)_VERSION(_TEXT)?|RUSTC_[A-Z0-9_]+|(CC|AS|LD|TOOLCHAIN)_HAS_[A-Z0-9_]+|(CC|LD|AS)_IS_[A-Z0-9_]+|CC_CAN_[A-Z0-9_]+|RUST_IS_AVAILABLE)='
diffs=$(diff <(norm "$WORK/config/kernel.config") <(norm .config) | grep -E '^[<>]' || true)
probes=$(echo "$diffs" | grep -E "$probe" | sed -E 's/^[<>] (CONFIG_[A-Z0-9_]+)=.*/\1/' | sort -u | paste -sd' ' || true)
[ -n "$probes" ] && echo "config: toolchain probes differ from the reference machine (ignored): $probes"
changed=$(echo "$diffs" | grep -vE "$probe" | grep -E '^[<>]' || true)
if [ -n "$changed" ]; then
	echo "olddefconfig changed these symbols (config/kernel.config is for another tree?):"
	echo "$changed"
	exit 1
fi
echo "config: config/kernel.config applied unchanged"
