# mini2025: sleep-characterisation harness for the GPD Win Mini 2025

A minimal, USB-bootable Buildroot image that runs from RAM and does one
thing: suspend a GPD Win Mini 2025 (G1617-02) under controlled conditions
and record whether it reaches S0i3, for how long, how much power it draws
while asleep, and what blocked or woke it. Drivers are modules, loaded one
group at a time, so a failure can be blamed on a specific driver or setting.

The end product is a table: per kernel version and per configuration, S0i3
reached or not, hardware-sleep residency, drain in mW, wake source, blocker,
and which devices were broken after resume.

> **Status.** The images boot and run end to end in QEMU. Nothing has run on
> the real device yet, and QEMU cannot enter S0i3. See
> [What is verified](#what-is-verified-and-what-is-not).

- [Get an image](#get-an-image) · [Write the stick](#write-the-stick) ·
  [Run it](#run-it) · [Pick a test plan](#pick-a-test-plan) ·
  [Generate the report](#generate-the-report) · [Build](#build)
- Reference: [docs/plans.md](docs/plans.md) (every plan and what it asks you
  to do), [docs/results-format.md](docs/results-format.md),
  [docs/hardware-assumptions.md](docs/hardware-assumptions.md) (what the
  first run should confirm, and the recommended order),
  [docs/kernel-notes.md](docs/kernel-notes.md),
  [docs/amd-s2idle-parity.md](docs/amd-s2idle-parity.md),
  [KNOWN_ISSUES.md](KNOWN_ISSUES.md)

## Get an image

Download from [GitHub Releases](https://github.com/tiltbob/mini2025/releases).
Each release has one image per kernel; the kernel version is in the file name:

```
mini2025-sleep-<tag>-linux-6.18.67.img.xz     6.18.y longterm
mini2025-sleep-<tag>-linux-7.2.5.img.xz       last version reported good for the internal hub
mini2025-sleep-<tag>-linux-7.3.8.img.xz       newest 7.3.y stable
mini2025-sleep-<tag>-linux-7.4-rc6.img.xz     mainline
SHA256SUMS
```

plus, per image, `.kernel.config`, `.buildroot.defconfig`,
`.kconfig-report.txt` and `.build-info.txt`.

```bash
sha256sum -c SHA256SUMS --ignore-missing
```

## Write the stick

Any stick of 2 GB or more. **This erases the stick.** Check the device name
with `lsblk` first.

```bash
xz -dc mini2025-sleep-<tag>-linux-7.3.8.img.xz | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress
```

The stick then has two FAT32 partitions, both readable on any OS:

| label | contents |
|---|---|
| `M25BOOT` | GRUB, kernel, initramfs. Never written to at run time |
| `M25DATA` | `mini2025.conf`, `boot-extra.cfg`, `plans/`, and `results/` |

One stick holds one kernel. To compare kernels, rewrite the stick (copy
`results/` off first) or use one stick per kernel.

## Run it

1. Secure Boot off. Plug the stick in (USB-A port preferred), power on, open
   the firmware's one-time boot menu and choose the stick.
2. The GRUB menu appears for 10 seconds:
   - **run the plan set in mini2025.conf** (default)
   - **Same, with acpi.ec_no_wakeup=1**
   - **Run a specific plan >** / **... with acpi.ec_no_wakeup=1 >**
   - **Shell only**
   - two entries to rotate the console if the text comes up sideways
3. The harness starts by itself on the internal display, lists the
   configurations it is about to run, counts down 10 seconds and goes.
   Each cycle prints one line, for example:

   ```
   [2/14] a01-gpu   modules: usb gpu   3x 60s rtc
       cycle 1: suspending (rtc, 60s) - the screen may go dark
       cycle 1: PASS  slept 60.4s  hw-sleep 97.8%  drain 412 mW  wake: rtc
   ```

   Steps that need you appear in a yellow box.
4. At the end a summary table is shown and everything is on the stick under
   `results/run-NNNN_<UTC time>_<kernel>_<plan>/`. Every boot that runs a
   plan gets its own directory.

**Shell.** Ctrl+C stops the plan (the fan and hub are restored, results are
saved) and leaves a root shell on the same screen. Alt+F2 and Alt+F3 are
root shells at any time. `poweroff` to finish.

**SSH (optional).** Set `ssh=1` in `mini2025.conf`, put your public key in
`authorized_keys` next to it, plug in a USB Ethernet adapter. Key login only;
DHCP, or `192.168.77.2/24` if there is no DHCP server. It loads network
drivers, which changes what is measured, so leave it off for real runs.

**If the machine hangs** during suspend or resume: hold the power button to
switch off. Results up to the cycle before are on the stick; `progress.log`
ends with the cycle that hung, and the report flags the run as unfinished.

## Pick a test plan

Either from the boot menu, or by editing `mini2025.conf` on the `M25DATA`
partition (plain text, no rebuild):

```
plan=full
```

| plan | purpose | needs you? |
|---|---|---|
| `full` | all drivers loaded, 5 cycles: the quick answer | no |
| `baseline` | minimum modules | no |
| `additive` | add one driver group at a time | no |
| `subtractive` | everything, then remove one group at a time | no |
| `kparam` | compare kernel parameters (boot it from both menu entries) | lid + power button, once each |
| `fan` | gpd-fan unloaded / EC mode / manual mode | no |
| `hub` | internal hub active / unbound / port disabled | no |
| `trigger` | timer vs lid vs power button | yes |
| `health` | you confirm each device works after resume | yes |
| `soak` | one 90-minute sleep on battery for the drain figure | unplug the charger |
| `unattended` | all the hands-off plans in one go, about 2.5 h | no |

What each plan asks you to do physically, how long it takes, and how to
write your own plan: [docs/plans.md](docs/plans.md). Recommended order for
the first session: [docs/hardware-assumptions.md](docs/hardware-assumptions.md).

## Generate the report

Copy `results/` from the stick (from all sticks/kernels into separate
directories if you like) and run, with nothing but Python 3:

```bash
tools/m25-report path/to/results -o report
```

Several results directories can be given at once. Output:

- `report/report.md`: runs and machine identity, the summary table, where
  hardware sleep changes between consecutive configurations, a
  kernel-by-configuration comparison, failing prerequisite checks
- `report/report.csv`: one row per kernel + kernel parameters + configuration
- `report/cycles.csv`: one row per suspend cycle

To see what it produces before the first real run:

```bash
python3 tests/make_synthetic.py /tmp/synthetic-results
```

```bash
tools/m25-report /tmp/synthetic-results -o /tmp/synthetic-report
```

The results format is documented and versioned in
[docs/results-format.md](docs/results-format.md).

## What the image will never do

- **Internal disk:** the only filesystem it mounts is a partition labelled
  `M25DATA` that sits on a USB device. The NVMe driver is a module that the
  plans load so the SSD's power state can be tested; nothing mounts, reads
  files from or writes to it. Hibernation is compiled out.
- **Firmware and boot order:** no flashing tools, no `efibootmgr`, efivarfs
  is never mounted, GRUB's `fwsetup` is not included.
- **EFI variables:** none are written, with one opt-in exception.
  `efi_pstore=1` in `mini2025.conf` loads `efi-pstore`, which stores a
  kernel oops/panic log in EFI variables so a crash leaves a trace. It is
  off by default because you asked both for EFI pstore and for no EFI
  variable writes; the choice is yours per run. Note that a *hang* (no
  panic) writes nothing to pstore either way; `progress.log` is what
  survives a hang.
- **Fan:** any test that puts the fan in manual mode hands it back to the EC
  right after each resume, when the configuration ends, on Ctrl+C, and if
  any sensor reaches `temp_limit_c` (default 85 °C; the configuration is
  then aborted). Before every suspend the fan is set to EC mode unless
  manual mode is the thing under test (`fan=manual`).
- **Lid / power button:** nothing reacts to them except the harness itself
  during the `trigger` and `kparam` plans.

## What is verified and what is not

Verified in CI for every image, by `scripts/qemu-test.sh` (QEMU + OVMF, the
image attached as a USB stick):

- UEFI boot through GRUB, including reading `boot-extra.cfg` from the data
  partition
- the harness starts unattended and takes its plan from `mini2025.conf`
- the plan parser (also tested separately, including malformed plans)
- driver groups load and unload, including a configuration with the whole
  USB stack removed whose results are written once USB is back
- real suspend-to-idle entry and resume through the harness's cycle code.
  The wake-up is a key press injected by the test, not the harness's RTC
  alarm: under QEMU the alarm did not wake a guest from suspend-to-idle, so
  **the RTC wake path is unverified until hardware**
- a complete results tree lands on the data partition and
  `tools/m25-report` reads it
- the report generator against synthetic results covering pass, flaky,
  fail, aborted suspend, on-AC, skipped and unfinished runs

Not verified until it runs on the device:

- **S0i3 detection, residency and drain.** QEMU has no AMD PMC, no
  low-power S0 and no battery; in QEMU every cycle reports `NOSTAT`.
- amdgpu, amd_pmc debugfs, gpd-fan, the internal hub, I2C-HID touchpad,
  IMU, Wi-Fi/Bluetooth, thunderbolt on real hardware
- lid and power-button triggers and their prompts
- fan manual mode, the temperature guard
- hub unbind and port disable
- the interactive resume checks
- console size and orientation on the panel

## What the kernel source says

Read from Linux 7.3.8 for this project; details, quotes and line numbers in
[docs/kernel-notes.md](docs/kernel-notes.md). The points that matter most:

Observations (what the code does):

- **gpd-fan** matches `G1617-02`, has no suspend/resume callbacks in any of
  the four kernels, and at probe sets "automatic" only in its own state
  without writing the EC. Switching to manual first forces PWM 255.
  Unbinding the driver writes "automatic" to the EC.
- **A PCI device with no driver is not put into D3** on suspend
  (`pci_pm_suspend_noirq` saves state and leaves it).
- **amd_pmc** covers Strix Point, warns "Last suspend didn't reach deepest
  state", and feeds `last_hw_sleep`. It sleeps 2.5 s on every wake-up check
  after the first, so each spurious wake costs at least 2.5 s awake.
- **xHCI suspend returning -16** comes from the USB core, not `xhci_suspend`:
  root hub not suspended, a wakeup pending, or a port resuming / connect
  change during bus suspend.
- **"can't set config #1, error -110"** is a 5-second SET_CONFIGURATION
  timeout with no retry, so a repeat every few seconds is a fresh
  enumeration each time.
- **`acpi.ec_no_wakeup=1`** disables the EC GPE during suspend-to-idle.
- **bmi270** has no system-sleep callbacks; it needs `bmi260-init-data.fw`
  (included).
- **NVMe** always takes the "simple suspend" path on Zen with low-power S0.
- **Panel orientation:** only `G1617-01` has a quirk.

Inferences (not confirmed on hardware):

- The `min` and `usb-only` configurations will not reach S0i3 because GPU,
  NVMe and USB4 stay in D0 without drivers. S0i3 probably needs at least
  `usb gpu nvme tb`. That is why there is a `subtractive` plan as well as
  the additive one you asked for.
- The hub re-enumeration loop can stop S0i3 in three ways: the suspend
  aborts with -16, the connect change wakes the machine, or the freezer is
  delayed. The cycle's `blocker` and `wake` fields distinguish them.
- If the fan runs through suspend in manual mode it is because nothing
  tells the EC otherwise; the harness records `pwm1_enable` at resume
  before touching it.
- With `acpi.ec_no_wakeup=1`, lid-open and power-button wake stop working
  if the firmware delivers them through the EC. The `kparam` plan tests it.

## Build

Normal builds happen in GitHub Actions: every pull request builds all four
images and boot-tests them; pushing a `v*` tag publishes a release.

Locally (Linux, about 15 GB of disk, an hour per kernel on 4 cores):

```bash
scripts/build.sh --list
```

```bash
scripts/build.sh stable
```

Variants are `lts`, `hubgood`, `stable`, `mainline` (see `kernels.conf`).
Everything stays inside the repository: Buildroot is unpacked into
`buildroot/`, downloads and ccache go to `.cache/`, build trees to
`output/<variant>/`, deliverables to `dist/`. Host packages needed (Debian /
Ubuntu names): `build-essential bc bison flex cpio rsync unzip file wget
xz-utils libelf-dev libssl-dev python3`, plus `qemu-system-x86 ovmf mtools`
for the boot test.

```bash
scripts/qemu-test.sh dist/mini2025-sleep-<version>-linux-7.3.8.img.xz
```

```bash
make test
```

### Pinned inputs

- Buildroot release and tarball hash: `buildroot.version`
- Kernel version and tarball hash per variant: `kernels.conf`
- Toolchain: Bootlin prebuilt x86-64 glibc (selected by the Buildroot release)
- GitHub Actions: pinned by commit in `.github/workflows/build.yml`

To move to newer kernels, edit `kernels.conf` (version and sha256 of the
tarball) and the `README` table above. The `hubgood` line stays at 7.2.5.

### Changing the kernel configuration

`external/board/mini2025/linux.fragment` is merged onto `x86_64_defconfig`.
`external/board/mini2025/kconfig-required.txt` lists what must come out
built in or modular; the build fails if a required option is missing (for
example renamed in a newer kernel) rather than silently dropping a driver.

### Repository layout

```
kernels.conf  buildroot.version      pinned inputs
scripts/build.sh                     build one variant
scripts/qemu-test.sh                 boot test
scripts/check-kconfig.sh             kernel option check
tools/m25-report                     results -> Markdown + CSV
tests/                               report and plan-parser tests
external/                            BR2_EXTERNAL tree
  configs/mini2025_defconfig
  board/mini2025/linux.fragment      kernel options
  board/mini2025/rootfs-overlay/     the harness (shell): usr/sbin/m25-run, usr/lib/m25/, plans
  board/mini2025/data-skel/          initial contents of the M25DATA partition
docs/
```

## Cutting a release

```bash
git tag v0.2.0
```

```bash
git push origin v0.2.0
```

The workflow builds every variant, boot-tests each, and publishes one
release with the compressed images, `SHA256SUMS`, and each image's kernel
config and Buildroot defconfig. If one variant fails, the release is not
published; the other variants' images are still available as workflow
artifacts.
