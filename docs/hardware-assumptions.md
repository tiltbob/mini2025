# Assumptions about the hardware

None of these were verified on a device. The first hardware run records the
evidence for each one; the file to look at is listed.

| # | assumption | if it is wrong | evidence after the first run |
|---|---|---|---|
| 1 | DMI product name is `G1617-02` (or `G1617-02-L`) | `gpd-fan` does not bind; every fan test reports "gpd_fan absent". It can be forced with the module's `gpd_fan_board` parameter | `run.env`, `sysinfo/dmi.txt` |
| 2 | CPU is the HX 370 (family 1Ah). An 8840U (family 19h) also works with the image; the IOMMU prerequisite check then does not apply | none for the harness | `run.env` `cpu`, `cpu_family_model` |
| 3 | The firmware advertises low-power S0 idle, so the kernel exposes `last_hw_sleep` | every cycle is `NOSTAT`; fall back to `amd_pmc_s0ix_stats.txt` in the snapshots | `prereq.txt` `fadt`, `before/suspend_stats.txt` |
| 4 | `amd_pmc` binds (ACPI `AMDI000x`) and creates its debugfs files | no idlemask, no SMU info; S0i3 detection still works through assumption 3 | `prereq.txt` `amd_pmc` |
| 5 | The panel is readable without rotation. Mainline has an orientation quirk only for `G1617-01` | text is sideways: use the "rotate console" boot entries | your eyes |
| 6 | The built-in keyboard is an i8042/AT keyboard or a USB HID device; both drivers are in the image, i8042 built in | no keyboard in configurations without the `hid` group if it is USB | `sysinfo/input-devices.txt` |
| 7 | The firmware's one-time boot menu boots `EFI/BOOT/BOOTX64.EFI` from USB with Secure Boot off | image does not boot | - |
| 8 | The battery reports `energy_now` (or `charge_now` + `voltage_now`) through ACPI and updates it within a few seconds of resume | drain is empty or lags by one cycle; the soak plan is long enough that a stale reading matters little | `before/power_supply.txt` |
| 9 | The RTC alarm wakes the machine from s2idle | timer cycles never wake by themselves: press the power button; cycles are then marked as woken by something else | `cycle.env` `wake_class` |
| 10 | Internal hub is 05e3:0606 with the gamepad 045e:028e / 2f24:0137 behind it; touchpad is 0911:5288 over I2C-HID | hub tests report "absent"; gamepad/touchpad health reports "absent" | `configs/*/lsusb-tree.txt`, `sysinfo/input-devices.txt` |
| 11 | The IMU appears as ACPI `BMI0160` and is a BMI260, driven by `bmi270_i2c` with `bmi260-init-data.fw` | IMU health is "absent" | `configs/*/health-baseline.txt`, kernel log |
| 12 | Wi-Fi is a PCI device (class 0280) supported by one of iwlwifi, mt7921e, mt7925e, rtw88, rtw89, ath11k, ath12k, with firmware in linux-firmware 20261019 | the `wifi` group loads nothing or the driver logs a firmware error | `sysinfo/wifi-bt-ident.txt`, `configs/*/lspci-k.txt` |
| 13 | Bluetooth is a USB device handled by `btusb` | `bluetooth` health is "absent" | `configs/*/lsusb.txt` |
| 14 | USB works on the port the stick is in without the `thunderbolt` driver | the stick disappears in configurations without `tb`; results stay in RAM until `tb` is loaded. Use the USB-A port | `progress.log` |
| 15 | gpd-fan's EC interface (ports 0x4E/0x4F) behaves on this BIOS as it does in the driver; writing `pwm1_enable=2` returns the fan to the EC | the harness removes the module, which makes the driver itself write "automatic" | `before/fan.txt`, `after/fan.txt` |
| 16 | The audio devices are an HDA controller and/or an AMD ACP device; no SOF firmware is shipped | audio drivers log firmware errors; recorded, does not stop a plan | kernel log |
| 17 | The RTC keeps UTC | run directory timestamps are off by your UTC offset; the run counter still orders them | directory names |

## Recommended order for the first session

1. **Shell only** (boot menu). Check the text is upright and the keyboard
   works. Nothing is run. `m25-run --list` shows the plans.
2. **`full`** (7 min, on battery). This answers "does it reach S0i3 with
   everything loaded on this kernel?" and confirms assumptions 1-13 in one
   go. Do this on each of the four images before anything longer; the
   kernel comparison alone may localise the hub regression.
3. **`health`** (6 min, needs you). Confirms resume leaves the devices
   usable, including the reported IMU failure.
4. **`fan`** then **`hub`** (13 min each). The two specific leads.
5. **`kparam`**, booted twice (normal entry, then the
   `acpi.ec_no_wakeup=1` entry).
6. **`trigger`** (needs you).
7. **`additive`** if `full` reached S0i3 at least sometimes (it shows which
   group makes it flaky), **`subtractive`** if `full` never did (it shows
   which group to remove). `baseline` is included in `unattended`; on its
   own it mostly confirms that an undriven SoC does not sleep.
8. **`soak`** last, on the kernel and configuration that looked best, for
   the drain number.

Bring back the whole `results/` directory after any of these.
