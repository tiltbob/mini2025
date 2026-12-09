# amd-s2idle: why it is not in the image, and what replaces it

AMD's `amd-debug-tools` (`amd-s2idle`) was read at commit `f0b24b0`. It is
**not packaged**. Reasons:

- Even `amd-s2idle --version` imports `pandas` (and so `numpy`), `jinja2`,
  `tabulate`, `pyudev` (needs libudev and a udev database) and `packaging`.
  That is a Python scientific stack several times the size of the rest of
  the image, for a tool whose checks are sysfs reads.
- Without systemd it reads the kernel log through `dmesg`, and in that mode
  it reads the buffer once before suspending and never again, so its
  post-resume log analysis sees no new lines.
- Several checks rely on udev properties that do not exist without udevd.

The checks were reimplemented in `usr/lib/m25/prereq.sh` (prerequisites,
written to `prereq.txt` in every configuration directory) and
`usr/lib/m25/capture.sh` (per-cycle capture and verdict).

## Prerequisite checks

| amd-s2idle check | here | notes |
|---|---|---|
| ASPM policy / `pcie_aspm=off` | yes | |
| I2C HID devices, `IDEA5002` quirk | yes | all I2C ACPI devices are listed |
| pinctrl-amd bound, `WAKE_INT_MASTER_REG` | yes | full `/sys/kernel/debug/gpio` is not parsed for unserviced interrupts |
| amd_pmc bound, SMU program/firmware version | yes | |
| PCIe hotplug driver | yes | also accepts the built-in driver |
| USB3 controllers bound to xhci_hcd | yes | |
| USB4 controllers bound to thunderbolt | yes | |
| s2idle selected in `mem_sleep` | yes | |
| amdgpu bound, `ppfeaturemask`, firmware load errors | yes | |
| DMCUB firmware version (DMU 3.5.0, no USB4) | yes | |
| CPU model supports s2idle | yes | |
| SMT enabled | yes | |
| FADT low-power S0 flag (offset 0x70 bit 21) | yes | |
| LPS0 `_DSM` enabled (`sleep_no_lps0`) | yes | |
| WLAN device has a driver | yes | warning, as upstream |
| kernel taint | yes | |
| kernel log not wrapped | yes | warning instead of failure |
| IOMMU: MSFT0201 device, IVRS pre-boot DMA flag | partly | **skipped:** the IVHD/IVMD mapping parse used when the flag is clear; the IVRS table is saved in `sysinfo/acpi-tables/` for manual inspection |
| CPU core limit (CPUID 0x80000026 vs `kernel_max`) | **skipped** | present/online CPU lists are recorded instead |
| SMU-version quirks (HPET timer wake, `pcie_port_pm`) | not applicable | defined for family 17h/19h parts only |
| NVMe `StorageD3Enable` log line | not applicable | upstream skips it on kernels >= 6.10; NVMe power state is recorded |
| amd_hsmp conflict | not applicable | kernels < 6.10 only |
| amdxdna NPU, ROG Ally MCU, ISP4 camera, NVIDIA, SATA/AHCI DevSlp, WCN6855 firmware, r8169 wake-on-LAN, fwupd device firmware, logind | not applicable / **skipped** | hardware or services that are not on this device or not in this image |
| ACPI table disassembly (`iasl`) | replaced | raw tables are copied to `sysinfo/acpi-tables/`; disassemble them on a desktop |

## Per-cycle capture

Everything amd-s2idle captures per cycle is captured (battery energy, GPE
counts, `last_hw_sleep`, thermal zones, PCI runtime state, wake IRQ), plus
what the task asked for and amd-s2idle does not read: all of
`/sys/power/suspend_stats`, the three `amd_pmc` debugfs files,
`/sys/kernel/debug/wakeup_sources`, a `/proc/interrupts` diff, fan state and
the full kernel log of the cycle.

Differences in method:

- amd-s2idle enables ACPICA tracing (`trace_state`); this harness instead
  enables `pm_debug_messages` and dynamic debug for the files listed in
  `/etc/m25/dyndbg.conf`.
- Pass threshold is the same idea (hardware sleep >= 90 % of the time
  asleep) but is applied to cycles of any length, not only >= 60 s.
- Not captured: cpuidle state counters and the amdgpu IPS debugfs file.
