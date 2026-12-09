#!/bin/sh
# Verify a final kernel .config against kconfig-required.txt.
# usage: check-kconfig.sh <kernel .config> <requirements file> [report file]
# Exit 1 if any required symbol differs; best-effort ("?") mismatches only warn.
set -eu
config=$1
reqs=$2
report=${3:-/dev/null}
fail=0
: > "$report"
while IFS= read -r line; do
	case $line in ''|'#'*) continue ;; esac
	optional=0
	case $line in '?'*) optional=1; line=${line#?} ;; esac
	sym=${line%%=*}
	want=${line#*=}
	got=$(sed -n "s/^CONFIG_${sym}=//p" "$config")
	[ -n "$got" ] || got=n
	if [ "$got" = "$want" ]; then
		echo "ok       CONFIG_$sym=$got" >> "$report"
	elif [ "$optional" = 1 ]; then
		echo "WARNING  CONFIG_$sym is '$got', wanted '$want' (best effort)" | tee -a "$report" >&2
	else
		echo "ERROR    CONFIG_$sym is '$got', wanted '$want'" | tee -a "$report" >&2
		fail=1
	fi
done < "$reqs"
if [ "$fail" = 1 ]; then
	echo "check-kconfig: required kernel options are missing, see above" >&2
	exit 1
fi
