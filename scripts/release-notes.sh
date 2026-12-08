#!/bin/sh
# Print release notes (Markdown) for a tag from the build-info files in dist/.
#   scripts/release-notes.sh <tag> <dist dir>
set -eu
TAG=$1
DIST=$2
TOP=$(cd "$(dirname "$0")/.." && pwd)
get() { sed -n "s/^$2=//p" "$1"; }

echo "USB images of the GPD Win Mini 2025 sleep-characterisation harness, one per kernel."
echo
echo "- Commit: \`$(git -C "$TOP" rev-parse HEAD)\`"
echo "- Buildroot: $(sed -n 's/^BUILDROOT_VERSION=//p' "$TOP/buildroot.version"), Bootlin prebuilt x86-64 glibc toolchain"
echo
echo "## Kernels"
echo
echo "| variant | kernel | image | compressed | written to the stick |"
echo "|---|---|---|---|---|"
for v in $(grep -v '^[[:space:]]*\(#\|$\)' "$TOP/kernels.conf" | awk '{print $1}'); do
	info=$(grep -l "^variant=$v$" "$DIST"/*.build-info.txt 2>/dev/null | head -n 1 || true)
	if [ -z "$info" ]; then echo "| $v | - | **missing from this release** | | |"; continue; fi
	base=$(basename "$info" .build-info.txt)
	echo "| $v | $(get "$info" kernel) | \`$base.img.xz\` | $(( $(get "$info" image_xz_bytes) / 1048576 )) MiB | $(( $(get "$info" image_bytes) / 1048576 )) MiB |"
done
echo
echo "Each image comes with the exact kernel config (\`.kernel.config\`), the Buildroot"
echo "defconfig (\`.buildroot.defconfig\`), the kernel-option check (\`.kconfig-report.txt\`)"
echo "and \`.build-info.txt\`. Verify downloads with \`sha256sum -c SHA256SUMS --ignore-missing\`."
echo
echo "Write an image: \`xz -dc mini2025-sleep-$TAG-linux-<version>.img.xz | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress\`"
echo
echo "## Checked in CI for this release"
echo
echo "Every image above booted in QEMU (OVMF, USB mass storage), started the harness,"
echo "ran the self-test plan through real suspend-to-idle cycles and wrote results to"
echo "the data partition; the report generator passed its synthetic-data test."
echo "**QEMU cannot enter S0i3: nothing about hardware sleep on the real device is verified by CI.**"
echo
echo "## Known to be broken or unverified in this build"
echo
warn=0
for info in "$DIST"/*.build-info.txt; do
	[ -f "$info" ] || continue
	rep=${info%.build-info.txt}.kconfig-report.txt
	if grep -q '^WARNING' "$rep" 2>/dev/null; then
		warn=1
		echo "- Linux $(get "$info" kernel): best-effort kernel options not available:"
		grep '^WARNING' "$rep" | sed 's/^WARNING *//; s/^/  - /'
	fi
done
[ "$warn" = 1 ] || echo "- All requested kernel options are present in every image."
sed -n '/^## Known issues/,$p' "$TOP/KNOWN_ISSUES.md" | sed '1d'
