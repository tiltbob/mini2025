Put your own test plans here as NAME.plan, then set plan=NAME in
mini2025.conf. A plan with the same name as a shipped one replaces it.

Example (three 2-minute cycles with everything except Wi-Fi and Bluetooth):

    title My plan
    set cycles=3 duration=120 trigger=rtc
    config no-radio modules=full,-coldplug,-wifi,-bt

Keys: modules cycles duration trigger(rtc|lid|power) fan(keep|unloaded|ec|manual)
      fan_pwm hub(active|unbound|portoff) wait health(auto|interactive|off)
      need_battery(0|1)
Driver groups: usb gpu nvme tb platform i2c touchpad hid audio wifi bt fan imu
      coldplug, or "none" / "full"; prefix a group with - to remove it.
