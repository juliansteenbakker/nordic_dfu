# Desktop and web support

Working notes on adding Windows (then Linux and web) to `nordic_dfu`. Started
2026-12-09.

## Status

| Step | State |
|---|---|
| 1. Platform interface refactor (no behaviour change) | done, branch `refactor/platform-interface` |
| 2. Pure-Dart DFU engine: package parsing + Secure DFU, fake bootloader tests | done, branch `feat/dart-dfu-engine` |
| 3. Buttonless (with/without bonds), multi-image packages | done, branch `feat/dart-dfu-engine` |
| 4. `flutter_ble_central` transport adapter, Windows hardware tests | adapter done, branch `feat/windows`; hardware tests open |
| 5. `flutter_ble_central` gaps (MTU event, bond state, connection priority) | done in `flutter_ble_central`, branch `feat/windows-dfu-support`; `requestMtu` waits for the negotiation instead of adding an MTU event; needs a Windows build to verify |
| 6. Linux, then web | done: `flutter_ble_central` gained Linux (BlueZ) and web (Web Bluetooth) on its branches `feat/linux` and `feat/web`, and `nordic_dfu_ble_central` covers both on branch `feat/ble-central-linux-web`; needs a `flutter_ble_central` release |
| 7. Legacy DFU (only if SDK 11 or older bootloaders need it) | done, branch `feat/legacy-dfu` |
| Optional: fake bootloader on `flutter_ble_peripheral` for fault injection | not started |

## Conclusion

Nordic ships no DFU-over-BLE library that uses the Windows, Linux or browser
Bluetooth stack, and no maintained, permissively licensed library exists that
the plugin could wrap. We write our own Secure DFU host in Dart, behind a small
transport interface, and use it on Windows, Linux and web. Android, iOS and
macOS keep using Nordic's native libraries.

Windows' Bluetooth limits make DFU slower and need care, but do not block it:
Secure DFU checks every 4 KB object by CRC before committing it, so dropped
packets cost a resend, not a bricked device.

## The plugin today

- Dart side is about 400 lines: one method channel (`startDfu`, `abortDfu`) and
  one event channel whose events are keyed by device address.
- `NordicDfu` built a `static const MethodChannel` directly and checked
  `Platform.isAndroid`, with no platform interface. Step 1 moves that behind
  `NordicDfuPlatform`, with `MethodChannelNordicDfu` as the native implementation.
- Native side is about 1,000 lines of Kotlin and 350 lines of Swift. The real
  work happens in Nordic's libraries:
  - Android-DFU-Library, about 11.3k lines of Java. The protocol lives in
    `SecureDfuImpl` (1,025), `LegacyDfuImpl` (796), `BaseDfuImpl`, the
    buttonless implementations and `ArchiveInputStream` (683, zip/manifest).
    `DfuBaseService` (2,168) is mostly Android service plumbing.
  - IOS-DFU-Library, about 10.3k lines of Swift, much of it CoreBluetooth
    delegate plumbing.
- A Dart port of the protocol is estimated at 2 to 3k lines for Secure DFU,
  buttonless and zip/manifest, plus about 1k for Legacy DFU.
- The example app scans with `flutter_blue_plus`; on Windows it needs either
  `flutter_blue_plus_winrt` or `flutter_ble_central`.

## Existing implementations

### Nordic (github.com/nordicsemi)

| Project | Notes |
|---|---|
| Android-DFU-Library | Java, BSD-3, v2.12.1 (2026-12-05). Android only, no Kotlin Multiplatform port. The old `include_blek` branch (2023) is abandoned. |
| IOS-DFU-Library | Swift, BSD-3. iOS and macOS only. |
| Kotlin-BLE-Library, KMM-BLE-Library | No Windows target, no DFU layer. |
| pc-nrfutil, pc-ble-driver(-py), pc-nrf-dfu-js | Archived (2022 to 2024). |
| nrfutil (new, closed source) | BLE DFU only through a second Nordic board (DK or dongle) running connectivity firmware. Not the OS Bluetooth stack, not embeddable. |
| nRF Connect for Desktop | Also needs a connectivity dongle. |
| NordicPlayground/secure-dfu-web-bluetooth | JS, BSD-3, abandoned since 2019. |
| nRF Connect Device Manager (Android, iOS, Flutter) | MCUmgr/SMP for Zephyr/NCS devices. Different protocol; relevant later. |

### Community

| Project | Language, license | Notes | Use |
|---|---|---|---|
| thegecko/web-bluetooth-dfu | TypeScript, MIT | Secure DFU, buttonless, multi-image, resume. Fixed 20-byte packets, no PRN, no bonds. Last commits 2024. | Port reference |
| jpdg-uy/BlueBench | Python + bleak, MIT | Windows tool with Secure DFU. See below. | Port reference, test plan |
| rctsang/nrf52_ble_dfu | Python + bleak, MIT | Secure DFU for SDK 17.0.2, ships `dfu-cc.proto`. Small, new. | Reference |
| chan150/nrf_ble_dfu (pub) | Dart | Closest to what we build, but its license forbids redistributing it as a package and forbids porting or copying the code. | Do not use or read |
| recrof/nrf_dfu_py | Python + bleak | Legacy DFU only. No license file. | Behaviour only, no code |
| Knightro63/flutter_nrfutil (pub `nrfutil`) | Dart, BSD-3 | Builds DFU packages, models the init packet protobuf. Does not transfer. | Possible model reuse |
| rohitsangwan01/nordic_dfu_web (pub) | Dart + JS, MIT | Web-only wrapper, stale since 2022. | No |
| infsoft-locaware/nrfdfu | C, GPL-3.0 | BlueZ only. GPL. | No |
| rcaelers/nrf-dfu | Go, MIT | macOS and Linux. Not inspected. | Maybe |

No fork of `nordic_dfu` or `flutter-nordic-dfu` adds Windows.

### BlueBench in detail

Read at commit `b0f12bb` (2026-11-20). The repo history starts at 0.3.0 on
2026-11-15, so earlier development is not visible. `secure_dfu.py` is 436
lines, `package.py` 90, plus a 135-line fake bootloader and 9 tests.

Worth borrowing:

- A compact outline of the flow: Select, Create, write, CRC, Execute per
  object, 3 attempts per object.
- Resume: trust the bytes the bootloader reports if their CRC matches, redo a
  half-sent object, re-execute a complete one.
- Before the buttonless jump, set a unique advertising name (`Dfu` + 4 hex
  digits) so the bootloader can be found by name as well as by address+1.
- Treat a disconnect or timeout after the final Execute as success; some
  bootloaders reset before replying.
- Readable tables for result codes and extended errors.
- Reject Zephyr/MCUboot zips (`files` instead of `manifest` in
  `manifest.json`) with a message pointing to SMP.
- Test scenarios: buttonless end to end, PRN with CRC retry, resume after
  interruption, init packet rejected, bootloader not found, multi-image
  reconnects, abort.

Missing compared with Android-DFU-Library:

- No delay before each data object (Android's `dataDelay`, 400 ms default in
  this plugin), which SDK 15/16 bootloaders need to avoid losing packets.
- No automatic restart after an unexpected disconnect (`numberOfRetries`).
- Bonded buttonless reconnects on the same address with no Service Changed
  handling.
- PRN off by default; relies on each write being accepted before the next.
- No Legacy DFU, no bare `.bin`/`.hex`.

Its tests all run against the fake bootloader; nothing in the repo shows runs
on real hardware. It is a sign that Secure DFU over the Windows stack works,
not proof.

## Protocol references

- Secure DFU BLE transport (service `FE59`, Control Point `8EC90001`, Packet
  `8EC90002`, buttonless `8EC90003` without bonds and `8EC90004` with bonds):
  https://docs.nordicsemi.com/r/bundle/nrf5_sdk_v17.1.1/page/lib_dfu_transport_ble.html
- Generic transport and object flow:
  https://docs.nordicsemi.com/r/bundle/nrf5_sdk_v12.2.0/page/lib_dfu_transport.html
- Legacy DFU BLE service:
  https://docs.nordicsemi.com/r/bundle/nrf5_sdk_v11.0.0/page/bledfu_transport_bleservice.html
- Init packet: the `dfu-cc.proto` protobuf. The host forwards the `.dat` file
  as is and only reads `manifest.json` to order the images.

Control Point opcodes: Create `0x01`, Set PRN `0x02`, Calculate checksum
`0x03`, Execute `0x04`, Select `0x06`, Get MTU `0x07`, response `0x60`.
Object types: command `0x01`, data `0x02`. Buttonless: enter bootloader
`0x01`, set name `0x02`, response `0x20`.

Not in the docs, only in Android-DFU-Library's source (BSD-3, so porting is
fine with attribution): the buttonless rules with and without bonds, the
address+1 bootloader convention, and resuming from the Select offset and CRC.
`SecureDfuImpl` is the spec for behaviour.

Image order for multi-image packages: SoftDevice + bootloader, SoftDevice,
bootloader, then application, with a reconnect after each image.

## Windows constraints

| Constraint | Impact | Handling |
|---|---|---|
| MTU is negotiated by Windows; apps can only read `GattSession.MaxPduSize`. | Slower with small packets. | Size packets as MaxPduSize minus 3; re-read before the first data object, since negotiation finishes after connecting. |
| Write without response can drop packets under load. | CRC mismatch. | PRN plus per-object CRC; resend the object on mismatch. |
| GATT services are cached per address. | Stale services after the jump to the bootloader (bonded case keeps the address). | Discover with `BluetoothCacheMode.Uncached`. |
| Windows can keep the link alive after a disconnect. | Blocks the reboot and reconnect. | Turn off `MaintainConnection` and close the session and device objects. |
| Bootloader without bonds advertises at address+1. | Must find a different device. | Scan for `FE59` and match address+1 or the name set before the jump. |
| Buttonless with bonds needs Windows pairing. | Pairing quirks. | Test early on real hardware. |
| Connection interval can't be chosen on Windows 10. | Throughput. | Windows 11 has `BluetoothLEDevice.RequestPreferredConnectionParameters` (throughput-optimized preset); not yet verified in our SDK setup. |

Linux (BlueZ) exposes no MTU control. Web Bluetooth has no MTU query, no
device addresses, needs a second device-picker prompt to reach the bootloader,
and cannot pair on Windows or Linux, so web is a degraded "Secure DFU without
bonds" mode. The current `filePath`/`fileInAsset` API does not work on web; it
needs a bytes-based variant.

## flutter_ble_central on Windows

Checked in `windows/gatt_connection_manager.cpp` (v1.1.1).

Already in place:

- Discovery of services, characteristics and descriptors is always uncached.
- `disconnect` turns off `MaintainConnection` and closes the session,
  services and device.
- Scans can filter on service UUIDs.
- Write without response, notifications and indications.
- `requestMtu` returns the negotiated `MaxPduSize`.
- `createBond` (`PairAsync`, ConfirmOnly) and `removeBond`.
- Writes await `WriteValueWithResultAsync`, so each write is accepted before
  the next is sent, which paces the transfer.

Gaps to fix in `flutter_ble_central`:

1. No stream for MTU changes (`MaxPduSizeChanged`); reading straight after
   connecting can return 23.
2. `getBondState` is refused on Windows; `DeviceInformation.Pairing.IsPaired`
   can serve it.
3. `requestConnectionPriority` is refused; on Windows 11 it can map to
   `RequestPreferredConnectionParameters`.
4. Each packet is a Dart to C++ method-channel round trip. Measure throughput
   before adding a batched write.

`flutter_ble_central` gained Linux and web implementations for this, so one
transport serves Windows, Linux and the web. Linux talks to BlueZ through
`package:bluez`, except notifications, which come from the characteristic
objects' own D-Bus signals: `package:bluez` reports only that a value changed,
so two receipts in a row would both read the second. The web adds
`requestDevice`, since pages cannot scan. The DFU transport stays an interface
so `universal_ble` or `flutter_blue_plus` users can plug in their own adapter.

`flutter_ble_peripheral` has no role in the update itself (the DFU host is a
GATT client). Its Windows GATT server can host a fake Secure DFU bootloader
for fault injection tests. It cannot change its address, so the address+1
reconnect cannot be simulated, and its timing does not match real flash
writes.

## Packaging

`flutter_ble_central` declares `BLUETOOTH_SCAN` and `BLUETOOTH_CONNECT` and
contains Android and iOS code. `nordic_dfu` deliberately declares no Bluetooth
permissions, so it cannot depend on `flutter_ble_central`. The Windows, Linux
and web implementation is therefore a separate, non-endorsed package,
`packages/nordic_dfu_ble_central`, which apps add next to `nordic_dfu`. The Dart
engine itself has no native side effects and lives in `nordic_dfu`, exposed to
implementations through `package:nordic_dfu/nordic_dfu_platform_interface.dart`
and to tests through `package:nordic_dfu/nordic_dfu_testing.dart`.

Releases: `nordic_dfu_ble_central` is a second release-please component, tagged
`nordic_dfu_ble_central-v<version>` and published by `publish-ble-central.yml`. Its
first version has to be published by hand, since pub.dev only allows
automated publishing for a package that exists; configure trusted publishing
for it with the tag pattern `nordic_dfu_ble_central-v{{version}}` afterwards.

## Architecture

```
nordic_dfu (public API, unchanged)
 └─ NordicDfuPlatform (platform interface)
     ├─ MethodChannelNordicDfu   Android, iOS, macOS (Nordic's native libraries)
     └─ DartNordicDfu            Windows, Linux, web (nordic_dfu_ble_central)
          ├─ DfuPackage          zip + manifest.json, multi-image
          ├─ SecureDfu           objects, CRC, PRN, resume, retries
          ├─ Buttonless          with/without bonds, address+1 or name
          ├─ LegacyDfu           SDK 11 and older
          └─ DfuTransport        connect, discover, write, notify, MTU
               └─ FlutterBleCentralTransport (default)
```

## Test plan

- Unit tests against an in-memory fake bootloader, covering BlueBench's
  scenarios plus: data object delay, full restart after a disconnect, MTU of
  23, bonded buttonless.
- Hardware: nRF52 with SDK 15, 16 and 17 bootloaders, buttonless with and
  without bonds, application-only and SoftDevice + bootloader packages, on
  Windows 10 and Windows 11.

## Later

- Zephyr / nRF Connect SDK devices use MCUmgr/SMP, a separate protocol. Pure
  Dart clients exist (`mcumgr_dart`, `mcumgr_dfu`); licenses not checked.
