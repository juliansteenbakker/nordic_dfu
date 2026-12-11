# nordic_dfu_ble_central

Runs [nordic_dfu](https://pub.dev/packages/nordic_dfu) where Nordic has no native DFU library:
Windows, Linux and the web. It runs Nordic DFU in Dart over
[flutter_ble_central](https://pub.dev/packages/flutter_ble_central).

## Usage

Add it next to `nordic_dfu`, then use `NordicDfu` as on the other platforms:

```yaml
dependencies:
  nordic_dfu: ^8.2.0
  nordic_dfu_ble_central: ^0.1.0
```

```dart
await NordicDfu().startDfu(
  address, // as flutter_ble_central reports it
  'C:\\firmware\\app_dfu_package.zip',
  dartParameters: const DartParameters(packetReceiptNotificationParameter: 12),
  dfuEventHandler: DfuEventHandler(
    onProgressChanged: (address, percent, speed, avgSpeed, part, parts) {},
  ),
);
```

Windows addresses are decimal numbers and Linux addresses `AA:BB:CC:DD:EE:FF`; either platform
accepts the other form too.

`nordic_dfu_ble_central` is not endorsed by `nordic_dfu`, because `flutter_ble_central` also
contains Android and iOS code and declares Bluetooth permissions, which `nordic_dfu` leaves to
your app. Depending on it brings `flutter_ble_central` into your app on those platforms as well.

### Web

Pages cannot scan, so the user picks the device, and the file path is a URL; a `blob:` URL works
for a file the user picked:

```dart
final address = await NordicDfuBleCentral.transport.requestDevice(); // on a button press

// A bootloader without bond sharing comes up as a new device, which the user picks too.
NordicDfuBleCentral.transport.pickBootloader = (services, name) async {
  // Show a dialog with a button that calls:
  return NordicDfuBleCentral.transport.requestDevice(
    services: name == null ? services : const [],
    namePrefix: name,
  );
};

await NordicDfu().startDfu(address!, blobUrl);
```

Web Bluetooth needs a Chromium-based browser and a secure context, and does not tell the MTU,
so packets are sent at 20 bytes.

## What works

- Secure DFU, from the nRF5 SDK 12 on, and Legacy DFU for older bootloaders. A Legacy DFU
  update that is interrupted starts over rather than resuming.
- Buttonless DFU with and without bond sharing. With bond sharing, pair the device with the
  computer first. The experimental buttonless service of SDK 12 is used when
  `enableUnsafeExperimentalButtonlessServiceInSecureDfu` is set.
- Packages with a SoftDevice and bootloader as well as an application.
- Resuming an update that was interrupted, and retrying after a disconnection.
- Updating several devices at once; they share one scan.

## Notes

- None of these platforms lets an app choose the connection interval, and Windows and Linux
  negotiate the MTU themselves, so updates are slower than on Android.
- The update scans for the bootloader with `flutter_ble_central`. Don't scan with it yourself
  while an update runs.
- The update takes over the device's connection: a `flutter_ble_central` connection your app
  holds to it is closed when the update starts.
- Linux caches a device's services. Before connecting to a device again, the update removes it
  from BlueZ unless it is bonded, so a bootloader at the application's address shows its own
  services. A bonded bootloader that keeps the address, as with bond sharing, must send Service
  Changed.
