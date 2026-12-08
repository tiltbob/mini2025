#!/bin/sh
# Buildroot post-build hook: final touches to the target root.
set -eu
TARGET=$1
BOARD=$(dirname "$0")

mkdir -p "$TARGET/etc/m25"
printf '%s\n' "${M25_VERSION:-dev}" > "$TARGET/etc/m25/version"
chmod 0755 "$TARGET/usr/sbin/m25-run" "$TARGET/usr/sbin/m25-console"

# SSH is opt-in (ssh=1 in mini2025.conf); never start it from init.
rm -f "$TARGET/etc/init.d/S50dropbear"
# No network configuration at boot: nothing may bring an interface up unasked.
rm -f "$TARGET/etc/init.d/S40network"

# Every group in groups.conf must name modules that exist in this kernel,
# otherwise a plan would silently test less than it claims.
KVER=$(ls "$TARGET/lib/modules" | head -n 1)
missing=""
for m in $(sed -n 's/^[a-z0-9]*[[:space:]]*=[[:space:]]*//p' "$BOARD/rootfs-overlay/etc/m25/groups.conf"); do
	case $m in @*) continue ;; esac
	f=$(echo "$m" | tr '_' '-')
	if ! find "$TARGET/lib/modules/$KVER" -name "$m.ko*" -o -name "$f.ko*" | grep -q .; then
		missing="$missing $m"
	fi
done
if [ -n "$missing" ]; then
	echo "post-build: modules named in groups.conf are missing from kernel $KVER:$missing" >&2
	exit 1
fi
