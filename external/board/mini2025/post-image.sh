#!/bin/sh
# Buildroot post-image hook: assemble the USB image.
#   partition 1  M25BOOT  FAT32 ESP: GRUB, kernel, initramfs
#   partition 2  M25DATA  FAT32: mini2025.conf, extra plans, results
set -eu
BOARD=$(dirname "$0")
cd "$BINARIES_DIR"

KCONFIG=$(ls -d "$BUILD_DIR"/linux-[0-9c]*/.config | head -n 1)
cp "$KCONFIG" kernel.config
"$BOARD/../../../scripts/check-kconfig.sh" kernel.config "$BOARD/kconfig-required.txt" kconfig-report.txt

# ---- GRUB menu: one entry per shipped plan --------------------------------------
PLANS=$(cd "$TARGET_DIR/usr/share/m25/plans" && ls *.plan | sed 's/\.plan$//' | grep -v '^selftest$')
entries() { # extra kernel args
	for p in $PLANS; do
		t=$(sed -n 's/^title[[:space:]]*//p' "$TARGET_DIR/usr/share/m25/plans/$p.plan" | head -n 1 | cut -c1-58 | tr -d '"')
		printf '\tmenuentry "%-12s %s" {\n\t\tlinux /bzImage $base $rotate $extra %s m25.plan=%s\n\t\tinitrd /rootfs.cpio.zst\n\t}\n' "$p" "$t" "$1" "$p"
	done
}
{
	sed '/@PLAN_ENTRIES@/,$d' "$BOARD/grub.cfg.in"
	echo 'submenu "Run a specific plan  >" {'
	entries ""
	echo '}'
	echo 'submenu "Run a specific plan with acpi.ec_no_wakeup=1  >" {'
	entries "acpi.ec_no_wakeup=1"
	echo '}'
	sed '1,/@PLAN_ENTRIES@/d' "$BOARD/grub.cfg.in"
} | sed "s/@VERSION@/${M25_VERSION:-dev}/; s/@KERNEL@/$(basename "$(dirname "$KCONFIG")" | sed 's/^linux-//')/" > efi-part/EFI/BOOT/grub.cfg

# ---- data partition contents -------------------------------------------------------
rm -rf data-part
mkdir -p data-part
cp -r "$BOARD/data-skel/." data-part/
mkdir -p data-part/plans

# ---- image ---------------------------------------------------------------------------
boot_kb=$(du -kc efi-part bzImage rootfs.cpio.zst | tail -n 1 | cut -f1)
boot_mb=$(( (boot_kb / 1024 + 48 + 15) / 16 * 16 ))
sed "s/@BOOT_MB@/$boot_mb/" "$BOARD/genimage.cfg.in" > genimage.cfg
rm -rf genimage.tmp
genimage --rootpath "$(mktemp -d)" --tmppath "$BINARIES_DIR/genimage.tmp" \
	--inputpath "$BINARIES_DIR" --outputpath "$BINARIES_DIR" --config genimage.cfg
rm -rf genimage.tmp
ls -l "$BINARIES_DIR/mini2025.img"
