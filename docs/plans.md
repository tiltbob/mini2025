# Test plans

A plan is a list of configurations; each configuration is one row in the
report. Shipped plans live in `/usr/share/m25/plans` inside the image (source:
`external/board/mini2025/rootfs-overlay/usr/share/m25/plans`); your own go in
`plans/` on the M25DATA partition and need no rebuild.

## Selecting a plan

1. **Boot menu**: "Run a specific plan" (or the same with
   `acpi.ec_no_wakeup=1`) lists every shipped plan.
2. **`mini2025.conf`** on the M25DATA partition: `plan=NAME`, used by the
   default boot entry. Several plans: `plan=full,fan,hub`.
3. **Shell**: `m25-run --plan NAME`, `m25-run --list`, `m25-run --check NAME`.

The boot menu wins over the file. `plan=shell` (the default in a fresh image)
runs nothing and gives you a shell.

## What each plan does and what it needs from you

Times assume the default 60-second cycles; each cycle adds about 20 s of
capture. "Hands-off" means start it and walk away. Leave the charger
**unplugged** for anything whose drain figure you care about.

| plan | configurations | time | what you do |
|---|---|---|---|
| `full` | everything loaded like a desktop distribution would, 5 cycles | 7 min | hands-off |
| `baseline` | `usb-only` (only the stick's USB stack), then `min` (no modules at all, results buffered in RAM), 5 cycles each | 15 min | hands-off |
| `additive` | 14 steps, each adding one driver group (`usb`, `gpu`, `nvme`, `tb`, `platform`, `i2c`, `touchpad`, `hid`, `audio`, `wifi`, `bt`, `fan`, `imu`, `coldplug`), 3 cycles each | 60 min | hands-off |
| `subtractive` | everything loaded, then one group removed at a time, 3 cycles each | 45 min | hands-off |
| `kparam` | 5 timer cycles, 1 lid cycle, 1 power-button cycle. Boot it once from the normal entry and once from the `acpi.ec_no_wakeup=1` entry | 12 min per boot | close/open the lid once and press the power button twice when the yellow box says so |
| `fan` | gpd-fan unloaded / EC mode / manual mode (PWM 160), 3 cycles each | 13 min | hands-off; listen for whether the fan keeps spinning while the screen is dark |
| `hub` | internal hub active / unbound / its port disabled, 3 cycles each | 13 min | hands-off (gamepad is dead while the hub is off) |
| `trigger` | 2 timer, 2 lid, 2 power-button cycles | 12 min | follow the yellow prompts |
| `health` | 3 cycles of 30 s; after each resume you prove the devices work | 6 min | press Enter, touch the touchpad, press a gamepad button, tilt the device, each within 20 s |
| `soak` | one 90-minute sleep | 95 min | unplug the charger when asked, then leave it alone |
| `unattended` | `full` + `baseline` + `additive` + `subtractive` + `fan` + `hub` | about 2.5 h | hands-off |

### The manual prompts

- **Lid**: "Close the lid NOW (within 60 s)". The harness suspends when it
  sees the lid close. Leave it closed about a minute, then open it. If the
  screen stays dark for 10 s, press a key, then tap the power button. A
  safety alarm wakes the machine 4 minutes after the planned duration, so a
  failed lid wake cannot strand the run; the cycle is then recorded as
  `safety-alarm(...)`.
- **Power button**: tap it (do not hold) when asked; tap again after about a
  minute to wake. Same safety alarm.
- Nothing in the image reacts to the lid or the power button by itself:
  there is no logind/acpid, so a press never powers the machine off.

## Plan file format

```
title  Free text shown in the menu and on screen
set    key=value ...        defaults for the configurations below
config NAME key=value ...   one configuration; NAME is [A-Za-z0-9_+.-]
include OTHERPLAN           splice another plan in
# comment
```

| key | values | default | meaning |
|---|---|---|---|
| `modules` | groups separated by commas; `none`; `full`; `-group` removes one | `none` | driver groups to have loaded (exactly these) |
| `cycles` | number | 3 | suspend cycles |
| `duration` | seconds | 60 | time asleep (timer), or how long you are asked to wait (manual) |
| `trigger` | `rtc`, `lid`, `power` | `rtc` | what starts and ends the sleep |
| `fan` | `keep`, `unloaded`, `ec`, `manual` | `keep` | gpd-fan state during the cycles |
| `fan_pwm` | 0-255 | 160 | PWM for `fan=manual` |
| `hub` | `active`, `unbound`, `portoff` | `active` | internal hub 05e3:0606 |
| `wait` | seconds | 10 | pause between cycles |
| `health` | `auto`, `interactive`, `off` | `auto` | resume checks; `interactive` adds the operator prompts |
| `need_battery` | 0, 1 | 0 | ask for the charger to be unplugged first |

Driver groups are defined in `/etc/m25/groups.conf`. `gpu` and `coldplug`
cannot be unloaded without a reboot (the console lives on amdgpu once it has
taken over); a configuration that would need that is reported as skipped.

## What the resume checks test

Automatic (every cycle, compared with the state before the first suspend):

| device | "ok" means |
|---|---|
| display | amdgpu's eDP connector is connected and enabled (or, without amdgpu, the firmware framebuffer exists). It cannot see whether pixels are lit |
| keyboard | a keyboard input device is registered |
| touchpad | the touchpad input device exists and its I2C-HID device still has a driver |
| gamepad | 045e:028e (or 2f24:0137) is enumerated and has a driver bound |
| imu | reading the accelerometer through IIO succeeds |
| fan | reading RPM and `pwm1_enable` through gpd-fan succeeds |
| wifi | the interface comes up and a scan finds at least one network |
| hub | 05e3:0606 is enumerated |
| bluetooth | an HCI device exists |

Presence checks cannot prove that an input device still delivers events.
The `health` plan (or `health=interactive`) does: it waits for a real key
press, touch, button press and accelerometer change.
