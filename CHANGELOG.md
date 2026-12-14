# Changelog

## [8.2.0](https://github.com/juliansteenbakker/nordic_dfu/compare/v8.1.1...v8.2.0) (2026-12-14)


### Features

* add a Dart Secure DFU engine for platforms without a native library ([#334](https://github.com/juliansteenbakker/nordic_dfu/issues/334)) ([a165c79](https://github.com/juliansteenbakker/nordic_dfu/commit/a165c79d48f5ce9089c5374999550f55a69e8538))
* add Windows support with nordic_dfu_ble_central ([#335](https://github.com/juliansteenbakker/nordic_dfu/issues/335)) ([b76b483](https://github.com/juliansteenbakker/nordic_dfu/commit/b76b48321ef440083d32875a40a0767b78ff29c4))
* **android:** expose executeInitDelay on AndroidParameters ([#360](https://github.com/juliansteenbakker/nordic_dfu/issues/360)) ([a36541c](https://github.com/juliansteenbakker/nordic_dfu/commit/a36541cb7688221e8a7ad015f5e4cf7f199d0073))
* run nordic_dfu_ble_central on Linux and the web ([#341](https://github.com/juliansteenbakker/nordic_dfu/issues/341)) ([0123593](https://github.com/juliansteenbakker/nordic_dfu/commit/0123593ce78da5da09aa457a5d5bda8f157cc1bc))
* support Legacy DFU in the Dart engine ([#336](https://github.com/juliansteenbakker/nordic_dfu/issues/336)) ([5e7a9fb](https://github.com/juliansteenbakker/nordic_dfu/commit/5e7a9fb506fdc11d0694e6cc2867a9a03da836b5))


### Dependencies

* bump no.nordicsemi.android:dfu from 2.11.0 to 2.12.0 in /android ([#358](https://github.com/juliansteenbakker/nordic_dfu/issues/358)) ([131b1d8](https://github.com/juliansteenbakker/nordic_dfu/commit/131b1d8a16bd77fa81bcf7968fb78121a57d45ec))

## [8.1.1](https://github.com/juliansteenbakker/nordic_dfu/compare/v8.1.0...v8.1.1) (2026-12-11)


### Bug Fixes

* **android:** apply numberOfPackets without packetReceiptNotificationsEnabled ([#350](https://github.com/juliansteenbakker/nordic_dfu/issues/350)) ([5d9ff65](https://github.com/juliansteenbakker/nordic_dfu/commit/5d9ff65322b2c2387cd1ee7696c635f9a46c0bf2))
* **android:** declare NotificationActivity so the DFU notification opens the app ([#351](https://github.com/juliansteenbakker/nordic_dfu/issues/351)) ([c17c180](https://github.com/juliansteenbakker/nordic_dfu/commit/c17c1804f092cd2d90cccd9c15bfd4748898d78a))
* **android:** don't attribute an earlier engine's DFU events to a new one ([#347](https://github.com/juliansteenbakker/nordic_dfu/issues/347)) ([6c46c71](https://github.com/juliansteenbakker/nordic_dfu/commit/6c46c71e2a259b3d63c0dff5f943ae6e50119985))
* **android:** don't drop bootloader events when retrying a device ([#346](https://github.com/juliansteenbakker/nordic_dfu/issues/346)) ([b2da0d8](https://github.com/juliansteenbakker/nordic_dfu/commit/b2da0d873b1d8cfba3dda9a89f022108741720a6))
* **android:** refuse a DFU on an address adjacent to a running one ([#348](https://github.com/juliansteenbakker/nordic_dfu/issues/348)) ([af90105](https://github.com/juliansteenbakker/nordic_dfu/commit/af90105f5713c018d73190cdcf9a10381ce5b040))
* **android:** resend an abort the DFU service missed while starting ([#352](https://github.com/juliansteenbakker/nordic_dfu/issues/352)) ([c255dbd](https://github.com/juliansteenbakker/nordic_dfu/commit/c255dbddd6d8ec709bdad616101e32b5931f26b5))
* **android:** validate the address and permission before starting ([#345](https://github.com/juliansteenbakker/nordic_dfu/issues/345)) ([a1fb2fd](https://github.com/juliansteenbakker/nordic_dfu/commit/a1fb2fd5d0c0f42682c6710f14ec07d0e3375b17))
* **apple:** raise minimum iOS version to 12.0 ([#349](https://github.com/juliansteenbakker/nordic_dfu/issues/349)) ([afe5c70](https://github.com/juliansteenbakker/nordic_dfu/commit/afe5c705babfcdf412f3cedab3aad048add8eae5))
* **apple:** reject packet receipt notification values out of range ([#354](https://github.com/juliansteenbakker/nordic_dfu/issues/354)) ([d5ccb97](https://github.com/juliansteenbakker/nordic_dfu/commit/d5ccb976d057c1b029956b0e1d761d94b2877bae))
* **apple:** report aborts that happen before the transfer starts ([#342](https://github.com/juliansteenbakker/nordic_dfu/issues/342)) ([f4c0c1b](https://github.com/juliansteenbakker/nordic_dfu/commit/f4c0c1bd6185304c85deef8b4031ec1036ed5828))
* **apple:** stop logging every data packet ([#353](https://github.com/juliansteenbakker/nordic_dfu/issues/353)) ([65ed608](https://github.com/juliansteenbakker/nordic_dfu/commit/65ed608042e5e019604d6c235aa84783f357d23f))
* refuse a second startDfu for a device that is already updating ([#344](https://github.com/juliansteenbakker/nordic_dfu/issues/344)) ([073ffcc](https://github.com/juliansteenbakker/nordic_dfu/commit/073ffccf349d344e6bdf8bed1a67ba196d440685))


### Dependencies

* bump gradle-wrapper from 9.7.1 to 9.8.1 in /android ([#325](https://github.com/juliansteenbakker/nordic_dfu/issues/325)) ([c0f5bd6](https://github.com/juliansteenbakker/nordic_dfu/commit/c0f5bd6106b8ab505cb548cf021ee795f0812bcb))
* bump gradle-wrapper from 9.8.1 to 9.9.3 in /android ([#332](https://github.com/juliansteenbakker/nordic_dfu/issues/332)) ([d341c39](https://github.com/juliansteenbakker/nordic_dfu/commit/d341c3963853c1222caeba70d5e16489c2a316dc))
* bump very_good_analysis from 10.3.0 to 11.0.0 ([#315](https://github.com/juliansteenbakker/nordic_dfu/issues/315)) ([c5f7e79](https://github.com/juliansteenbakker/nordic_dfu/commit/c5f7e79fa9ce8adc2ff59322e1621fe1763ffd4c))

## [8.1.0](https://github.com/juliansteenbakker/nordic_dfu/compare/v8.0.0...v8.1.0) (2026-09-07)


### Features

* **android:** expose disableMtuRequest on AndroidParameters ([#312](https://github.com/juliansteenbakker/nordic_dfu/issues/312)) ([db962be](https://github.com/juliansteenbakker/nordic_dfu/commit/db962beb5018afe2a38e5c4943ca645443eb7b1b))


### Bug Fixes

* **darwin:** apply numberOfPackets when no Darwin PRN is set ([#311](https://github.com/juliansteenbakker/nordic_dfu/issues/311)) ([5abd195](https://github.com/juliansteenbakker/nordic_dfu/commit/5abd1958bebe6e339adefce51b5f5400ff790139))


### Dependencies

* **deps:** bump gradle-wrapper from 9.7.0 to 9.7.1 in /android ([#301](https://github.com/juliansteenbakker/nordic_dfu/issues/301)) ([3f26ee0](https://github.com/juliansteenbakker/nordic_dfu/commit/3f26ee03c65df21e37f8eacc8cb352add6accdcb))

## [8.0.1](https://github.com/juliansteenbakker/nordic_dfu/compare/v8.0.0...v8.0.1) (2026-08-24)

### Bug Fixes

* **apple:** update nordic dfu cocoapod to 4.17.0

Other changes from v8.0.0:

### ⚠ BREAKING CHANGES

* The APIs deprecated during 7.x are removed. `startDfu` takes `androidParameters`, `darwinParameters` and `dfuEventHandler` instead of the special parameter classes and individual callbacks, and `DfuEventHandler.onFirmwareUploading` is replaced by `onDfuProcessStarted`. See the "Migrating to 8.0.0" section of the README.
* resolve assets on macOS and report firmware file errors accurately ([#296](https://github.com/juliansteenbakker/nordic_dfu/issues/296))
* **android:** Android apps must declare BLUETOOTH_SCAN and, if they scan on API 30 and below, ACCESS_FINE_LOCATION themselves. Apps relying on the plugin's declarations will stop receiving scan results until they do. See the "Android permissions" section of the README.

### Features

* **android:** stop declaring bluetooth permissions in plugin manifest ([8aa6ef2](https://github.com/juliansteenbakker/nordic_dfu/commit/8aa6ef2e414c3c15a85bc298f875179ff35ea282)), closes [#163](https://github.com/juliansteenbakker/nordic_dfu/issues/163)
* remove APIs deprecated in 7.x ([#298](https://github.com/juliansteenbakker/nordic_dfu/issues/298)) ([7e01f6b](https://github.com/juliansteenbakker/nordic_dfu/commit/7e01f6b1f9052064792c5be3444190fcffa9878d))


### Bug Fixes

* resolve assets on macOS and report firmware file errors accurately ([#296](https://github.com/juliansteenbakker/nordic_dfu/issues/296)) ([ccf5f1d](https://github.com/juliansteenbakker/nordic_dfu/commit/ccf5f1d035b3fc9b59f76f2849a4e706ae1893fa)), closes [#141](https://github.com/juliansteenbakker/nordic_dfu/issues/141)

## [8.0.0](https://github.com/juliansteenbakker/nordic_dfu/compare/v7.2.0...v8.0.0) (2026-08-18)


### ⚠ BREAKING CHANGES

* The APIs deprecated during 7.x are removed. `startDfu` takes `androidParameters`, `darwinParameters` and `dfuEventHandler` instead of the special parameter classes and individual callbacks, and `DfuEventHandler.onFirmwareUploading` is replaced by `onDfuProcessStarted`. See the "Migrating to 8.0.0" section of the README.
* resolve assets on macOS and report firmware file errors accurately ([#296](https://github.com/juliansteenbakker/nordic_dfu/issues/296))
* **android:** Android apps must declare BLUETOOTH_SCAN and, if they scan on API 30 and below, ACCESS_FINE_LOCATION themselves. Apps relying on the plugin's declarations will stop receiving scan results until they do. See the "Android permissions" section of the README.

### Features

* **android:** stop declaring bluetooth permissions in plugin manifest ([8aa6ef2](https://github.com/juliansteenbakker/nordic_dfu/commit/8aa6ef2e414c3c15a85bc298f875179ff35ea282)), closes [#163](https://github.com/juliansteenbakker/nordic_dfu/issues/163)
* remove APIs deprecated in 7.x ([#298](https://github.com/juliansteenbakker/nordic_dfu/issues/298)) ([7e01f6b](https://github.com/juliansteenbakker/nordic_dfu/commit/7e01f6b1f9052064792c5be3444190fcffa9878d))


### Bug Fixes

* resolve assets on macOS and report firmware file errors accurately ([#296](https://github.com/juliansteenbakker/nordic_dfu/issues/296)) ([ccf5f1d](https://github.com/juliansteenbakker/nordic_dfu/commit/ccf5f1d035b3fc9b59f76f2849a4e706ae1893fa)), closes [#141](https://github.com/juliansteenbakker/nordic_dfu/issues/141)

## [7.2.1](https://github.com/juliansteenbakker/nordic_dfu/compare/v7.2.0...v7.2.1) (2026-08-24)

### Bug Fixes

* **apple:** update nordic dfu cocoapod to 4.17.0


## [7.2.0](https://github.com/juliansteenbakker/nordic_dfu/compare/v7.1.3...v7.2.0) (2026-08-17)


### Features

* **android:** support for agp 9 ([f64f0d7](https://github.com/juliansteenbakker/nordic_dfu/commit/f64f0d770cf9251c70d1556f2340f71567dfb40b))


### Bug Fixes

* **android:** remove obsolete jetifier & raise gradle heap ([725dfac](https://github.com/juliansteenbakker/nordic_dfu/commit/725dfacdd12b931d0434929b2aaf6aa7e7a39e68))
* **android:** resolve original device address for DFU callbacks ([#283](https://github.com/juliansteenbakker/nordic_dfu/issues/283)) ([e3ee1d1](https://github.com/juliansteenbakker/nordic_dfu/commit/e3ee1d150130269c111412556a64163887a45fd4))

## 7.1.3
Improvements:
* [Darwin] Correct package identity for IOS-DFU-Library dependency.

## 7.1.2
Improvements:
* [Android] Updated Nordic DFU Library to version 2.11.0. 
  This update should fix onDeviceConnecting and onDeviceDisconnecting not being called.
* [Android] Updated Kotlin to version 2.3.10.

## 7.1.1
New features:
* Update address mapping so that it works with both the original address as the changed address.
* [Darwin] Support for Swift Package Manager.
* [Darwin] Adds PrivacyInfo.

## 7.1.0
New Features:
* Added address mapping logic to handle address changes during DFU process.
* Added increment UUID support to example app.
* [Android] Added mbrSize, scope and currentMtu parameters to callback.
* [Darwin] Callback can now be set in constructor.

Breaking Changes:
* [Darwin] Changed onFirmwareUploading to onDfuProcessStarted to match Android implementation.

Bug Fixes:
* Fixed deprecation warning.
* Fixed onFirmwareUploading calling wrong event.
* Fixed function not being awaited.
* [Android] Fixed missing .zip extension to temp asset file path.
* Separated DFU logic from Flutter logic.

Other Changes:
* Made dispose async, due to underlying events.cancel being async.
* [Android] Updated Nordic DFU Library to version 2.10.1.
* [Android] Updated Kotlin to version 2.2.21.
* [Android] Updated Gradle to version 8.13.1.
* [Android] Updated minSDK and compileSDK.
* [Darwin] Updated iOS files for latest Flutter version.
* Improved example app with DFU service selector, address mapping example, and event ordering.

## 7.0.0
New Features:
* Added parallel DFU support (thanks @Flasher-MS !)
* iOS and macOS implementation have been merged in one Darwin implementation, and now share the same functionality.

Other Changes:
* All callbacks in startDfu() have been moved to DfuEventHandler class.
* AndroidSpecialOption() and IosSpecialOption() have been deprecated in favor of AndroidOptions() and DarwinOptions().
* [Android] Updated Nordic DFU Library to version 2.8.0
* [Darwin] Updated Nordic DFU Library to version 4.16.0
* [Android] Updated compileSdk to 35.

## 6.2.0
* [Android] Updated Nordic DFU Library to version 2.5.0
* [iOS & macOS] Updated Nordic DFU Library to version 4.15.3

## 6.1.4+hotfix
* [Android] Updated Nordic DFU Library to version 2.4.2
* [iOS] Updated Nordic DFU Library to version 4.15.0
* [macOS] Updated Nordic DFU Library to version 4.15.0

## 6.1.4
* [Android] Updated Nordic DFU Library to version 2.4.2
* [iOS] Updated Nordic DFU Library to version 4.15.0

## 6.1.3
* [Android] Updated Nordic DFU Library to version 2.3.1
* [Android] Fix crash on Android 14

## 6.1.2
* [Android] Fixed an issue which caused DFU to not work.

## 6.1.1
* [Android] Fix rebootTime parameter to convert to Long from Int (thanks @rstewart22 !)
* [Android] Fix build for older AGP versions.

## 6.1.0
* [Android] Added rebootTime parameter.
* [Android] Upgraded to gradle 8.

## 6.0.1
[Android] Fixed an exception when starting DFU.

## 6.0.0
macOS is now supported! The configuration is the same as for iOS.

Other changes:
* [Android] Add dataDelay and numberOfRetries parameters to androidSpecialParameter.
* [iOS] packetReceiptNotificationParameter parameter is added. Set this to 1 if you get error 308.

## 5.2.1
[Android] revert kotlin 1.8.0 to 1.7.10 due to compatibility issues.

## 5.2.0
[Android] Updated Nordic DFU Library to version 2.3.0

## 5.1.2
* [Android] Updated Nordic DFU Library to version 2.2.2
* Updated example app dependencies.

## 5.1.1
* [iOS] Fixed build for iOS.

## 5.1.0
* [Android] Fixed an issue which caused the callback to fail.
* [Android] Upgraded Nordic DFU Library to version 2.2.0
* [iOS] Upgraded Nordic DFU POD to version 4.13.0

## 5.0.1
* [Android] Upgraded Nordic DFU Library to version 2.0.3
* Upgraded some dependencies

## 5.0.0
BREAKING CHANGES:
Callback is now handled through functions in the StartDfu() method. Please see the example app for an example.

Bugs fixed:
Fixed callback not being called on both Android and iOS.

## 4.0.0
BREAKING CHANGES:
NordiDfu now uses a Singelton! The notation changes from NordicDfu.startDfu() to NordicDfu().startDfu()

New Features:
* Upgraded Nordic-DFU-Library to 2.0.2
* Upgraded Android Bluetooth Permissions.
* Upgraded other minor dependencies.
* Upgraded flutter_lints to lint for stricter analyzer.

## 3.3.0
* Upgraded Android Dependency to 1.12.1-beta01
* Upgraded Android Gradle

## 3.2.0
* Upgraded iOS Pod to 4.11.1
* Upgraded Android Dependency to 1.12.0
* Applied flutter_lints suggestion
* Upgraded gradle

## 3.1.0
* Upgraded iOS Pod to 4.10.3
* Added api docs

## 3.0.0
* Upgraded to null-safety
* Upgraded to Android Embedding V2
* Update Android library to 1.11.1
* Migrated from java to kotlin
* Add pedantic and format accordingly
* Updated several other dependencies

# Changes from flutter_nordic_dfu
## 2.4.0
* Update Android library to 1.10.1

## 2.3.0
* Update iOS library to 4.5.1

## 2.2.1
* add android x depend

## 2.2.0
* Add example project
* Cancel notification when dfu complete

## 2.1.0
* Fix android 8+ notification error
* Add some android parameter to dfu lib
* Add forceDfu parameter to dfu lib

## 2.0.0
* Add asset file support

## 1.2.0
* Update iOS dependency to 4.4.2

## 1.1.0
* Convert android kotlin code to java

## 1.0.0
* Add DefaultDfuProgressListenerAdapter

## 0.5.0+2
* fix pod bug

## 0.5.0
* change dfu iOS dependency version
* this version has bug, do not use

## 0.4.0
* migrate to android x

## 0.3.0

* Down kotlin version to 1.2.71

## 0.2.1

* Update android kotlin version to 1.3.21
* Update com.android.tools.build:gradle to 3.3.1

## 0.2.0

* Finish iOS version

## 0.1.0

* Finish android version

## 0.0.1

* Init the package.
