# Firmware that Buildroot's linux-firmware package has no option for.
# bmi260-init-data.fw: required by the bmi270 driver for the BMI260 IMU.
LINUX_FIRMWARE_FILES += bmi260-init-data.fw
LINUX_FIRMWARE_ALL_LICENSE_FILES += LICENSE.bmi260
