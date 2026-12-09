# nordic_dfu_web

The web implementation of [nordic_dfu](https://pub.dev/packages/nordic_dfu). It runs Nordic DFU
in Dart over Web Bluetooth.

## Usage

Add it next to `nordic_dfu`:

```yaml
dependencies:
  nordic_dfu: ^8.2.0
  nordic_dfu_web: ^0.1.0
```

Browsers only let a page talk to a device the user picked, so the address is the id
`requestDevice` returns, and the firmware is a URL:

```dart
// In a button's onPressed: the browser shows its picker only for a user gesture.
final id = await NordicDfuWeb.transport.requestDevice();

await NordicDfu().startDfu(
  id,
  url, // e.g. URL.createObjectURL for a file the user picked, or an asset path
  fileInAsset: false,
);
```

### Buttonless DFU at a new address

After buttonless DFU without bond sharing, the bootloader advertises at a new address, which
the user has to pick too. Set `pickBootloader` to show them a button that calls
`requestDevice(bootloader: true)` and returns its id:

```dart
NordicDfuWeb.transport.pickBootloader = () => showDialog<String>(
  context: context,
  builder: (context) => AlertDialog(
    title: const Text('Select the device in DFU mode'),
    actions: [
      FilledButton(
        onPressed: () async => Navigator.pop(
          context,
          await NordicDfuWeb.transport.requestDevice(bootloader: true),
        ),
        child: const Text('Select'),
      ),
    ],
  ),
);
```

Buttonless DFU with bond sharing, Legacy DFU and devices already in DFU mode need no second
pick.

## Requirements

- A browser with Web Bluetooth, such as Chrome or Edge on desktop and Android. Safari and
  Firefox do not support it.
- A secure context: `https://` or `localhost`.

## Notes

- Web Bluetooth does not report the MTU, so packets are 20 bytes by default. Create a
  `WebBluetoothDfuTransport(mtu: ...)` for devices known to negotiate more, and register it
  with `NordicDfuPlatform.instance = DartNordicDfu(...)`.
- Updates are slower than on mobile: browsers do not let a page choose the connection
  interval.
