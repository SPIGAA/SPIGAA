#!/bin/bash
# Local emulator helper only: builds an obfuscated APK and installs it on the
# fixed `emulator-5554` adb target. This is not a signed production release flow.
flutter build apk --release --obfuscate --split-debug-info=.debug/android
adb -s emulator-5554 install build/app/outputs/flutter-apk/app-release.apk
