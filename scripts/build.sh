#!/bin/sh
# Build one kernel variant of the mini2025 image.
#
#   scripts/build.sh <variant> [buildroot make target...]
#   scripts/build.sh --list
#
# Everything stays inside the repository:
#   buildroot/           the pinned Buildroot release (downloaded on first use)
#   .cache/dl            Buildroot download cache
#   .cache/ccache        compiler cache
#   output/<variant>/    Buildroot output tree
#   dist/                the named deliverables
set -eu
TOP=$(cd "$(dirname "$0")/.." && pwd)
cd "$TOP"
. ./buildroot.version

if [ "${1:-}" = --list ] || [ -z "${1:-}" ]; then
	grep -v '^[[:space:]]*\(#\|$\)' kernels.conf | awk '{ printf "%-10s linux %s\n", $1, $2 }'
	exit 0
fi
VARIANT=$1; shift
LINE=$(grep -v '^[[:space:]]*#' kernels.conf | awk -v v="$VARIANT" '$1 == v')
[ -n "$LINE" ] || { echo "unknown variant '$VARIANT' (see scripts/build.sh --list)" >&2; exit 2; }
KVER=$(echo "$LINE" | awk '{print $2}')
KSHA=$(echo "$LINE" | awk '{print $3}')
M25_VERSION=${M25_VERSION:-$(git describe --tags --always --dirty 2>/dev/null || echo dev)}
export M25_VERSION

# ---- pinned Buildroot -------------------------------------------------------------
if [ ! -f buildroot/.m25-version ] || [ "$(cat buildroot/.m25-version)" != "$BUILDROOT_VERSION" ]; then
	mkdir -p .cache
	tb=.cache/buildroot-$BUILDROOT_VERSION.tar.xz
	[ -f "$tb" ] || wget -nv -O "$tb" "https://buildroot.org/downloads/buildroot-$BUILDROOT_VERSION.tar.xz"
	echo "$BUILDROOT_SHA256  $tb" | sha256sum -c -
	rm -rf buildroot
	mkdir buildroot
	tar -xf "$tb" -C buildroot --strip-components=1
	echo "$BUILDROOT_VERSION" > buildroot/.m25-version
fi

# ---- defconfig = base + kernel version ----------------------------------------------
O=$TOP/output/$VARIANT
mkdir -p "$O"
DEF=$O/mini2025_${VARIANT}_defconfig
cp external/configs/mini2025_defconfig "$DEF"
case $KVER in
*-rc*)
	KFILE=linux-$KVER.tar.gz
	{ echo 'BR2_LINUX_KERNEL_CUSTOM_TARBALL=y'
	  echo "BR2_LINUX_KERNEL_CUSTOM_TARBALL_LOCATION=\"https://git.kernel.org/torvalds/t/$KFILE\""; } >> "$DEF" ;;
*)
	KFILE=linux-$KVER.tar.xz
	{ echo 'BR2_LINUX_KERNEL_CUSTOM_VERSION=y'
	  echo "BR2_LINUX_KERNEL_CUSTOM_VERSION_VALUE=\"$KVER\""; } >> "$DEF" ;;
esac

export BR2_DL_DIR=${BR2_DL_DIR:-$TOP/.cache/dl}
br() { make -C "$TOP/buildroot" O="$O" BR2_EXTERNAL="$TOP/external" "$@"; }

br defconfig BR2_DEFCONFIG="$DEF"
if [ $# -gt 0 ]; then
	br "$@"
	exit 0
fi

# Fetch and verify the kernel source before spending an hour compiling.
br linux-source
echo "$KSHA  $BR2_DL_DIR/linux/$KFILE" | sha256sum -c - || {
	echo "kernel tarball $KFILE does not match the hash pinned in kernels.conf" >&2; exit 1; }

# Configure the kernel first and fail early if a required option is missing.
br linux-configure
scripts/check-kconfig.sh "$(ls -d "$O"/build/linux-[0-9c]*/.config | head -n 1)" \
	external/board/mini2025/kconfig-required.txt "$O/kconfig-report.txt"

br

# ---- deliverables ---------------------------------------------------------------------
mkdir -p dist
BASE=mini2025-sleep-$M25_VERSION-linux-$KVER
cp "$O/images/mini2025.img" "dist/$BASE.img"
xz -T0 -6 -f "dist/$BASE.img"
cp "$O/images/kernel.config" "dist/$BASE.kernel.config"
cp "$O/images/kconfig-report.txt" "dist/$BASE.kconfig-report.txt"
br savedefconfig BR2_DEFCONFIG="$TOP/dist/$BASE.buildroot.defconfig"
{
	echo "variant=$VARIANT"
	echo "kernel=$KVER"
	echo "kernel_sha256=$KSHA"
	echo "buildroot=$BUILDROOT_VERSION"
	echo "harness=$M25_VERSION"
	echo "commit=$(git rev-parse HEAD 2>/dev/null || echo unknown)"
	echo "image_bytes=$(stat -c %s "$O/images/mini2025.img")"
	echo "image_xz_bytes=$(stat -c %s "dist/$BASE.img.xz")"
	echo "initramfs_bytes=$(stat -c %s "$O/images/rootfs.cpio.zst")"
	echo "kconfig_warnings=$(grep -c '^WARNING' "$O/images/kconfig-report.txt" || true)"
} > "dist/$BASE.build-info.txt"
ls -l dist/"$BASE".*
