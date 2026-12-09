#!/bin/sh
# Plan-parser test: every shipped plan must parse, and broken plans must be
# rejected. Runs the on-device parser on the host (busybox ash if available).
set -u
TOP=$(cd "$(dirname "$0")/.." && pwd)
OVL=$TOP/external/board/mini2025/rootfs-overlay
if [ -z "${M25_TEST_INNER:-}" ]; then
	sh=sh
	command -v busybox >/dev/null 2>&1 && sh="busybox sh"
	M25_TEST_INNER=1 exec $sh "$0" "$@"
fi

export M25_ETC=$OVL/etc/m25 M25_SHARE=$OVL/usr/share/m25
M25_RUN=$(mktemp -d)
export M25_RUN
mkdir -p "$M25_RUN/plans"
trap 'rm -rf "$M25_RUN"' EXIT
. "$OVL/usr/lib/m25/lib.sh"
. "$OVL/usr/lib/m25/modules.sh"
. "$OVL/usr/lib/m25/plan.sh"

fails=0
check() { # description, command...
	_desc=$1; shift
	if "$@"; then echo "ok   $_desc"; else echo "FAIL $_desc"; fails=$((fails + 1)); fi
}
count() { wc -l < "$M25_RUN/out.list" | tr -d ' '; }

for f in "$M25_SHARE"/plans/*.plan; do
	n=${f##*/}; n=${n%.plan}
	check "plan '$n' parses" plan_parse "$n" "$M25_RUN/out.list"
done

plan_parse baseline "$M25_RUN/out.list"
check "baseline has 2 configurations" [ "$(count)" = 2 ]
check "defaults are merged into each configuration" [ "$(cfg_get "$(sed -n '2p' "$M25_RUN/out.list" | cut -f2)" cycles)" = 5 ]
check "later value overrides the default" [ "$(cfg_get 'cycles=5 duration=60 cycles=1' cycles)" = 1 ]

plan_parse additive "$M25_RUN/out.list"
check "additive has 14 configurations" [ "$(count)" = 14 ]

plan_parse unattended "$M25_RUN/out.list"
check "unattended = full+baseline+additive+subtractive+fan+hub (34)" [ "$(count)" = 34 ]

plan_parse baseline,fan "$M25_RUN/out.list"
check "comma-chained plans concatenate (2+3)" [ "$(count)" = 5 ]

check "modules=full expands in groups.conf order" [ "$(expand_modules full | cut -d' ' -f1-3)" = "usb gpu nvme" ]
check "a -group is removed" [ "$(expand_modules usb,gpu,nvme,-gpu)" = "usb nvme" ]
check "none expands to nothing" [ -z "$(expand_modules none)" ]

bad() { # name, body: must be rejected
	printf '%b' "$2" > "$M25_RUN/plans/$1.plan"
	if plan_parse "$1" "$M25_RUN/out.list" 2>/dev/null; then return 1; fi
	return 0
}
check "unknown key is rejected" bad b1 'config x bogus=1\n'
check "unknown group is rejected" bad b2 'config x modules=usb,warpdrive\n'
check "bad trigger is rejected" bad b3 'config x trigger=magic\n'
check "non-numeric cycles is rejected" bad b4 'config x cycles=many\n'
check "duplicate configuration name is rejected" bad b5 'config x cycles=1\nconfig x cycles=2\n'
check "shell metacharacters in a value are rejected" bad b6 'config x modules=usb;reboot\n'
check "bad configuration name is rejected" bad b7 'config ../x cycles=1\n'
check "missing include is rejected" bad b8 'include nosuchplan\n'
check "unknown keyword is rejected" bad b9 'run x\n'
check "empty plan is rejected" bad b10 '# nothing\n'
check "unknown plan name is rejected" sh -c '! false' 
if plan_parse nosuchplan "$M25_RUN/out.list" 2>/dev/null; then echo "FAIL unknown plan accepted"; fails=$((fails + 1)); fi

printf 'title user\r\nset cycles=2 duration=5\r\nconfig crlf modules=usb\r\n' > "$M25_RUN/plans/crlf.plan"
check "CRLF line endings (Windows editors) are accepted" plan_parse crlf "$M25_RUN/out.list"
check "CRLF plan yields clean values" [ "$(cfg_get "$(cut -f2 "$M25_RUN/out.list")" duration)" = 5 ]
printf 'title override\nconfig mine modules=usb' > "$M25_RUN/plans/baseline.plan"
plan_parse baseline "$M25_RUN/out.list"
check "a plan on the data partition overrides the shipped one; last line without newline is read" [ "$(cut -f1 "$M25_RUN/out.list")" = mine ]

[ "$fails" = 0 ] && echo "test_plans: OK" || { echo "test_plans: $fails FAILED"; exit 1; }
