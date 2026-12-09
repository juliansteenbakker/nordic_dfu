# nordic_dfu_linux

The Linux implementation of [nordic_dfu](https://pub.dev/packages/nordic_dfu). It runs Nordic
DFU in Dart over BlueZ, the Linux Bluetooth stack, through D-Bus.

## Usage

Add it next to `nordic_dfu`, then use `NordicDfu` as on the other platforms:

```yaml
dependencies:
  nordic_dfu: ^8.2.0
  nordic_dfu_linux: ^0.1.0
```

```dart
await NordicDfu().startDfu(
  'AA:BB:CC:DD:EE:FF',
  '/home/me/app_dfu_package.zip',
  dfuEventHandler: DfuEventHandler(
    onProgressChanged: (address, percent, speed, avgSpeed, part, parts) {},
  ),
);
```

`BlueZDfuTransport.scan` lists nearby devices if your app has no scanner of its own; see the
[example](example).

## Requirements

- BlueZ 5.50 or later, running as `bluetoothd`, and an adapter that is powered on.
- The user running the app needs access to BlueZ on the system bus. Desktop sessions have it;
  elsewhere add the user to the `bluetooth` group.
- In a Snap, connect the `bluetooth-control` interface.

## What works

- Secure DFU from the nRF5 SDK 12 on, and Legacy DFU for older bootloaders.
- Buttonless DFU with and without bond sharing, and the experimental buttonless service of SDK
  12 when `enableUnsafeExperimentalButtonlessServiceInSecureDfu` is set.
- Packages with a SoftDevice and bootloader as well as an application.
- Resuming an interrupted Secure DFU update, and retrying after a disconnection.

## Notes

- BlueZ negotiates the MTU and connection interval itself. Versions before 5.62 do not report
  the MTU, in which case packets are sent at the minimum size of 20 bytes.
- BlueZ connects only to devices it has seen advertise, so the update scans briefly when the
  device is unknown to it.
