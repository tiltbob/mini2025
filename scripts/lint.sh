#!/bin/sh
# Run ShellCheck on every shell script in the repository.
set -eu
cd "$(dirname "$0")/.."
OVL=external/board/mini2025/rootfs-overlay
# SC3043: "local" is not POSIX; the target shell is busybox ash, which has it.
# SC1091: sourced files are checked on their own.
# SC2086/SC2046: intentional word splitting of space-separated lists.
exec shellcheck -s sh -S warning -e SC3043,SC1091,SC2086,SC2046,SC2015,SC3045,SC2166,SC2034,SC2164,SC2209 \
	scripts/*.sh tests/*.sh external/board/mini2025/*.sh \
	$OVL/usr/sbin/m25-run $OVL/usr/sbin/m25-console $OVL/usr/lib/m25/*.sh
