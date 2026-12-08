#!/bin/sh
# Boot an image in QEMU with OVMF and check that the harness runs end to end.
#
#   scripts/qemu-test.sh <mini2025-...img | .img.xz> [workdir]
#
# What this proves: the image boots under UEFI from a USB mass-storage
# device, GRUB reads boot-extra.cfg from the data partition, the harness
# starts by itself, parses the plan chosen in mini2025.conf, loads/unloads
# driver groups, goes through real suspend-to-idle cycles (woken by a key press
# injected from outside, see below), and writes a complete results tree to the data partition, which the
# report generator can read.
#
# What this does NOT prove: anything about S0i3. QEMU has no AMD PMC and no
# hardware sleep state; every cycle here is expected to report NOSTAT or FAIL.
set -eu
IMG=${1:?usage: qemu-test.sh IMAGE [workdir]}
TOP=$(cd "$(dirname "$0")/.." && pwd)
WORK=${2:-$(mktemp -d)}
TIMEOUT=${QEMU_TIMEOUT:-1500}
mkdir -p "$WORK"

case $IMG in
*.xz) xz -dc "$IMG" > "$WORK/test.img" ;;
*) cp "$IMG" "$WORK/test.img" ;;
esac

# Byte offset of GPT partition 2 (the M25DATA partition).
OFF=$(python3 - "$WORK/test.img" <<'PY'
import struct, sys
with open(sys.argv[1], "rb") as f:
    f.seek(512)
    hdr = f.read(92)
    assert hdr[:8] == b"EFI PART", "no GPT"
    entries_lba, = struct.unpack_from("<Q", hdr, 72)
    entry_size, = struct.unpack_from("<I", hdr, 84)
    f.seek(entries_lba * 512 + entry_size * 1)
    first_lba, = struct.unpack_from("<Q", f.read(entry_size), 32)
    print(first_lba * 512)
PY
)
DATA="$WORK/test.img@@$OFF"
export MTOOLS_SKIP_CHECK=1

# Select the self-test plan exactly the way the operator would: by editing
# the two text files on the data partition.
mtype -i "$DATA" ::mini2025.conf | sed 's/^plan=.*/plan=selftest/; s/^on_finish=.*/on_finish=poweroff/; s/^verbose_console=.*/verbose_console=1/' > "$WORK/mini2025.conf"
grep -q '^plan=selftest$' "$WORK/mini2025.conf"
mcopy -o -i "$DATA" "$WORK/mini2025.conf" ::mini2025.conf
# mem_sleep_default=s2idle makes the VM look like the real device (s2idle is
# its only sleep state); the kernel then arms the keyboard as a wake source.
printf 'set extra="console=ttyS0,115200 mem_sleep_default=s2idle %s"\nset timeout=1\n' "${QEMU_KARGS:-}" > "$WORK/boot-extra.cfg"
mcopy -o -i "$DATA" "$WORK/boot-extra.cfg" ::boot-extra.cfg

CODE=""
for c in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/edk2/ovmf/OVMF_CODE.fd /usr/share/edk2/x64/OVMF_CODE.4m.fd ${OVMF_CODE:-}; do
	[ -f "$c" ] && CODE=$c
done
[ -n "$CODE" ] || { echo "OVMF firmware not found (set OVMF_CODE and OVMF_VARS)" >&2; exit 2; }
VARS=${OVMF_VARS:-$(echo "$CODE" | sed 's/CODE/VARS/')}
cp "$VARS" "$WORK/vars.fd"

ACCEL="-cpu max"
if [ -w /dev/kvm ]; then ACCEL="-enable-kvm -cpu host"; fi

echo "qemu-test: booting (timeout ${TIMEOUT}s, serial log: $WORK/serial.log)"
set +e
# shellcheck disable=SC2086
timeout "$TIMEOUT" qemu-system-x86_64 -machine q35 $ACCEL -m 4096 -smp 2 \
	-drive if=pflash,format=raw,readonly=on,file="$CODE" \
	-drive if=pflash,format=raw,file="$WORK/vars.fd" \
	-device qemu-xhci,id=xhci \
	-drive if=none,id=stick,format=raw,file="$WORK/test.img" \
	-device usb-storage,bus=xhci.0,drive=stick,bootindex=0 \
	-display none -monitor unix:"$WORK/monitor.sock",server=on,wait=off -no-reboot \
	-serial file:"$WORK/serial.log" &
QPID=$!
# Wake-up: under QEMU the RTC alarm did not wake the guest from
# suspend-to-idle (observed with TCG; it sat idle until the timeout), so the
# harness's timer wake is NOT covered by this test. Each time the guest enters
# suspend, wait past the 6 s alarm and press a key instead.
python3 - "$WORK/serial.log" "$WORK/monitor.sock" "$QPID" <<'PY' &
import os, socket, sys, time
log, sock, pid = sys.argv[1], sys.argv[2], int(sys.argv[3])
seen = 0
while os.path.exists(f"/proc/{pid}"):
    try:
        data = open(log, "rb").read()
    except OSError:
        data = b""
    count = data.count(b"PM: suspend entry")
    if b"results partition (M25DATA) not usable" in data:
        # No point in waiting for the timeout: the checks below will fail.
        time.sleep(5)
        os.kill(pid, 15)
        break
    if count > seen:
        seen = count
        time.sleep(9)
        try:
            s = socket.socket(socket.AF_UNIX)
            s.connect(sock)
            s.sendall(b"sendkey ret\n")
            time.sleep(0.5)
            s.close()
            print(f"qemu-test: suspend {seen}: sent wake key", flush=True)
        except OSError as exc:
            print(f"qemu-test: could not send wake key: {exc}", flush=True)
    time.sleep(1)
PY
wait "$QPID"
QRC=$?
set -e

fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
check() { _d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$_d"; else bad "$_d"; fi; }

[ "$QRC" = 0 ] && ok "QEMU exited by itself (harness powered the machine off)" || bad "QEMU exit status $QRC (124 = timeout)"
check "kernel booted and the harness announced itself on the serial console" grep -q 'm25: == PLAN selftest' "$WORK/serial.log"
check "harness reported completion" grep -q 'm25: RUN COMPLETE' "$WORK/serial.log"

rm -rf "$WORK/results"
mcopy -s -n -i "$DATA" ::results "$WORK/" 2>/dev/null || bad "could not read results/ from the data partition"
RUN=$(ls -d "$WORK"/results/run-0001_*_selftest 2>/dev/null | head -n 1)
if [ -z "$RUN" ]; then
	bad "no run directory on the data partition"
else
	ok "run directory: ${RUN##*/}"
	check "run.env says completed" grep -q '^exit_reason=completed$' "$RUN/run.env"
	check "kernel version recorded" grep -q '^kernel=.*-m25' "$RUN/run.env"
	check "sysinfo captured (kernel config, DMI, lspci, ACPI tables)" test -s "$RUN/sysinfo/kernel.config" -a -s "$RUN/sysinfo/dmi.txt" -a -s "$RUN/sysinfo/lspci-nn.txt" -a -s "$RUN/sysinfo/acpi-tables/FACP"
	check "plan parsed into 3 configurations" test "$(wc -l < "$RUN/plan.list")" = 3
	for want in "01_st-usb 2" "02_st-min 1" "03_st-groups 1"; do
		c=${want% *}; n=${want#* }
		got=$(ls "$RUN/configs/$c"/cycle-*/cycle.env 2>/dev/null | wc -l)
		[ "$got" = "$n" ] && ok "$c: $n cycle(s) recorded" || bad "$c: expected $n cycle(s), found $got"
		check "$c: prerequisite report and health baseline written" test -s "$RUN/configs/$c/prereq.txt" -a -s "$RUN/configs/$c/health-baseline.txt"
	done
	for e in "$RUN"/configs/*/cycle-*/cycle.env; do
		[ -f "$e" ] || continue
		d=$(dirname "$e"); l=${d#"$RUN"/configs/}
		check "$l: suspend returned 0" grep -q '^suspend_rc=0$' "$e"
		s=$(sed -n 's/^slept_s=//p' "$e")
		check "$l: machine slept and resumed (${s}s; woken by the injected key)" awk -v s="$s" 'BEGIN { exit !(s >= 5 && s < 60) }'
		check "$l: before/after snapshots and cycle dmesg present" test -s "$d/before/proc_interrupts.txt" -a -s "$d/after/suspend_stats.txt" -a -s "$d/dmesg.txt" -a -s "$d/health.txt"
	done
	check "st-min ran with the USB stack unloaded (results were buffered in RAM, then written)" sh -c "! grep -q '^usb_storage ' '$RUN/configs/02_st-min/cycle-01/before/modules.txt' && grep -q '^usb_storage ' '$RUN/configs/01_st-usb/cycle-01/before/modules.txt'"
	check "st-groups loaded the nvme and hid groups" sh -c "grep -q '^nvme ' '$RUN/configs/03_st-groups/cycle-01/before/modules.txt' && grep -q '^usbhid ' '$RUN/configs/03_st-groups/cycle-01/before/modules.txt'"
	if python3 "$TOP/tools/m25-report" "$WORK/results" -o "$WORK/report" > "$WORK/report.log" 2>&1 && grep -q 'st-groups' "$WORK/report/report.md"; then
		ok "report generator reads the results produced by the image"
	else
		bad "report generator failed on these results"; cat "$WORK/report.log"
	fi
fi

if [ "$fail" = 0 ]; then
	echo "qemu-test: PASS (boot, harness, plan parser, suspend/resume loop, results, report)."
	echo "qemu-test: S0i3 itself cannot be validated in QEMU and was not."
else
	echo "qemu-test: FAILED - last 60 lines of the serial log:"
	tail -n 60 "$WORK/serial.log" 2>/dev/null || true
	exit 1
fi
