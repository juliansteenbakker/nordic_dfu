# Fake DFU bootloader

An Android app that acts as a Nordic Secure DFU bootloader over Bluetooth, built on
[flutter_ble_peripheral](https://pub.dev/packages/flutter_ble_peripheral) and the
`SecureDfuBootloader` that `nordic_dfu`'s own tests use. It lets the Windows, Linux and web
implementations be tried against a real radio without a Nordic development kit.

```sh
flutter run
```

Press start, then update the device that advertises the Secure DFU service (`FE59`) with any
Secure DFU package from `nrfutil`. The advertisement has no name.
The app checks the transfer the way a bootloader does, by CRC per object, and shows the size
and CRC32 of each image it receives. It does not verify signatures or flash anything.

The state survives a stop and start, as a real bootloader's does, so pressing stop during an
update and starting again tests resuming. Phones advertise at a changing random address, so
use the address the scan reports, and test buttonless DFU on a real device instead.
