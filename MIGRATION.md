# Migration guide

## Migrating to 8.0.0

Version 8.0.0 removes the API that was deprecated during 7.x. Nothing was replaced in this release,
every removal has had its replacement available since the version that deprecated it.

| Removed | Replacement |
| --- | --- |
| `startDfu(androidSpecialParameter: ...)` and the `AndroidSpecialParameter` class | `startDfu(androidParameters: AndroidParameters(...))` |
| `startDfu(iosSpecialParameter: ...)` and the `IosSpecialParameter` class | `startDfu(darwinParameters: DarwinParameters(...))` |
| The individual callback arguments on `startDfu` (`onDeviceConnected`, `onDfuCompleted`, `onProgressChanged`, and the rest) | `startDfu(dfuEventHandler: DfuEventHandler(...))` with the same callback names |
| `DfuEventHandler.onFirmwareUploading` | `DfuEventHandler.onDfuProcessStarted` |
| `setAddressMapping`, `getTranslatedAddress`, `removeAddressMapping`, `clearAddressMappings` | None needed, see [Address mapping](#address-mapping) |

`AndroidParameters` and `DarwinParameters` take the same arguments as the classes they replace, so
migrating those is a rename.

### Address mapping

`setAddressMapping`, `getTranslatedAddress`, `removeAddressMapping` and `clearAddressMappings` were
deprecated in 7.2.0 and are removed in 8.0.0. Every event is now reported with the address you
passed to `startDfu`, even after a buttonless update moves the device to its bootloader address.
Delete your calls to them, along with any bootloader scanning that existed only to feed them; no
replacement is needed.

### Android permissions

Previously the plugin declared `BLUETOOTH_SCAN`, `ACCESS_FINE_LOCATION` and
`ACCESS_COARSE_LOCATION` (the last two via `uses-permission-sdk-23`, so on every API level from 23
up). If your app relies on those and does not declare them itself, add them as shown in the
[Android setup](README.md#android), or scanning stops working after upgrading. Apps that were
fighting the old declarations with `tools:maxSdkVersion` or `tools:node="remove"` can delete those
workarounds.

## Migrating to 7.0.0

`abortDfu` takes an optional `address`. Without one it still aborts every running DFU, so existing
calls keep working. See [Parallel DFU](README.md#parallel-dfu) for how it behaves on each platform.
