# Contributing

Thanks for considering contributing to nordic_dfu!

## Getting started

There is no bootstrap step. Run `flutter pub get` in the package or example you work
on; `pubspec_overrides.yaml` files point `nordic_dfu_ble_central` and its example at
the `nordic_dfu` in this repository.

On Android, iOS and macOS the plugin wraps Nordic Semiconductor's official DFU
libraries: the
[Android DFU Library](https://github.com/NordicSemiconductor/Android-DFU-Library)
(pulled in by `android/build.gradle.kts`) and the
[iOS DFU Library](https://github.com/NordicSemiconductor/IOS-DFU-Library) (pulled in
as a Swift package by `darwin/nordic_dfu/Package.swift`). Bugs in the DFU protocol
on those platforms usually belong upstream.

Nordic has no DFU library for Windows, Linux or the web, so there `nordic_dfu` runs
its own Secure and Legacy DFU host written in Dart, over
[flutter_ble_central](https://pub.dev/packages/flutter_ble_central).

Layout:

* `lib/` is the public Dart API (`NordicDfu`), the platform interface and the
  per-platform parameter classes.
* `lib/src/dart/` is the Dart DFU engine. It talks to Bluetooth only through
  `DfuTransport`, so it has no native code and no dependency on a BLE plugin.
* `android/src/` is the Kotlin plugin implementation.
* `darwin/nordic_dfu/Sources/` is the Swift implementation shared by iOS and macOS.
* `packages/nordic_dfu_ble_central/` implements `DfuTransport` on
  `flutter_ble_central` for Windows, Linux and the web. It is a separate,
  non-endorsed package because `flutter_ble_central` contains Android and iOS code
  and declares Bluetooth permissions, which `nordic_dfu` leaves to the app.
* `example/` is the example app for Android, iOS and macOS;
  `packages/nordic_dfu_ble_central/example/` is the one for Windows, Linux and the
  web. Both double as manual test harnesses.
* `tool/fake_bootloader/` is an Android app that acts as a Secure DFU bootloader,
  for trying the Dart engine against a real radio without a Nordic development kit.

### Porting DFU code

Android-DFU-Library is BSD-3, so porting its behaviour to the Dart engine is fine
with attribution; its `SecureDfuImpl` and `LegacyDfuImpl` are the reference for
behaviour the Nordic docs leave out. Don't use or read the code of
`nrf_ble_dfu` on pub.dev: its license forbids porting or copying it.

## Testing changes

The Dart engine is tested against an in-memory fake bootloader in `test/dart/`, and
the `flutter_ble_central` transport in `packages/nordic_dfu_ble_central/test/`. Run
`flutter test` in the package you changed.

The native code can't be unit tested in a meaningful way: it needs a real Bluetooth
radio and a real Nordic device. For any change that affects a transfer, run the
example app against actual hardware and say so in the PR, including which
platform(s) you tested on and which nRF chip. A change that only compiles has not
been tested.

CI builds the example apps for Android, iOS, macOS, Windows, Linux and the web,
since `flutter analyze` never compiles the native sources.

## Pull requests

* Open feature/fix PRs against `develop`. Only hotfixes for an already-released
  version go against `master`.
* PR titles must follow [Conventional Commits](https://www.conventionalcommits.org/)
  (e.g. `feat: ...`, `fix: ...`, `chore: ...`) — this is enforced by CI, and the
  title is what ends up in the changelog, since PRs are squash-merged.
* Use a scope when the change is platform-specific: `fix(android): ...`,
  `feat(darwin): ...`.
* Before pushing, run:

  ```bash
  flutter analyze .
  dart format --set-exit-if-changed .
  ```

  Both run in CI. Analysis also runs against the minimum supported Flutter version
  and against downgraded dependency versions, so avoid APIs that are newer than the
  floor declared in `pubspec.yaml`.

## Versioning

Releases are handled automatically by
[Release Please](https://github.com/googleapis/release-please). **Please don't bump
the `pubspec.yaml` version or add a `CHANGELOG.md` entry yourself** — Release Please
generates both from the merged commit messages.

1. Once your PR lands on `develop`, Release Please opens a
   `chore(develop): release X.Y.Z` PR.
2. Merging that PR tags the release, publishes to pub.dev via CI, and promotes the
   release commit onto `master`.
3. `darwin/nordic_dfu.podspec` is version-bumped automatically as an extra file, so
   it doesn't need a manual edit either.

`nordic_dfu_ble_central` is a second Release Please component with its own
changelog, tagged `nordic_dfu_ble_central-v<version>` and published by
`publish-ble-central.yml`. pub.dev only allows automated publishing for a package
that already exists, so its first version has to be published by hand with
`dart pub publish`. After that, enable trusted publishing for it on pub.dev with the
tag pattern `nordic_dfu_ble_central-v{{version}}`.

For a hotfix on top of the latest release, branch from `master` and target `master`;
Release Please cuts the release there and opens a PR to sync it back into `develop`
(that one is merged manually, because the changelog can conflict with unreleased
work).
