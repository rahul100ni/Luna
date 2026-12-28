# Install or build Luna

## Install a published APK

Use the [GitHub release page](https://github.com/rahul100ni/Luna/releases/latest). Pick an APK from **Assets** using the [device guide](README.md#install-on-android). The ZIP and tar files contain source code.

For [v1.2.24.2](https://github.com/rahul100ni/Luna/releases/tag/v1.2.24.2), the minimum is Android 7.0 (API 24). `Luna-v1.2.24.2.apk` is another copy of the ARM64 file. `Luna-universal.apk` covers ARM64, 32-bit ARM and x86-64. There is no 32-bit x86 APK in this release.

To check the bytes on Windows, download `SHA256SUMS.txt` from the same release, then run this in the download folder for the ARM64 file.

```powershell
Get-FileHash -Algorithm SHA256 .\Luna-arm64-v8a.apk
Get-Content .\SHA256SUMS.txt
```

Compare the entire hash with the line for that exact filename. Stop on a mismatch. Matching hashes check the download against the release files. They cannot independently establish who signed the app.

Before updating, save a password-protected `.luna` export somewhere outside the app. Stay on the same APK variant. Android compares signing identities and internal version codes when replacing an installation. Switching from a split APK to the universal APK can look like a downgrade. If installation fails, check available space, Android version and the original variant. Avoid uninstalling or clearing storage to get past an error.

## Build the tagged app

Use **a disposable Android emulator with fictional data**. Local builds use the same package ID as the installed app. Do not test against a phone containing a real diary. The included client configuration can reach live services. Keep the emulator offline for local-only testing.

### Toolchain

- Git, Flutter **3.47.3** with Dart **3.13.3**, and JDK **17** for the Android build. The release [lockfile](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/pubspec.lock) requires at least Flutter 3.47 and Dart 3.13.
- Android SDK with platform 36, platform tools, build tools, an emulator image and NDK **30.0.16248370**. Use the Gradle wrapper in the repository. Check your setup with [Flutter's Android guide](https://docs.flutter.dev/platform-integration/android/setup).
- Node.js 18 or newer for the separate gateway tests. No running server is needed for those tests.

```sh
git clone https://github.com/rahul100ni/Luna.git
cd Luna
git switch --detach v1.2.24.2
flutter doctor -v
flutter pub get
flutter analyze --no-pub
flutter test --no-pub
node --test backend/admin_gateway/test/gateway.test.js
flutter build apk --debug --no-pub
```

The debug APK is `build/app/outputs/flutter-apk/app-debug.apk`. Start the test emulator and check `flutter devices`. With only that emulator connected, run `flutter run --no-pub`. Complete onboarding as a guest. Try a check-in, edit yesterday's date and reopen the app to check persistence.

The first build may need internet access on the **development computer** to fetch SDK components and dependencies. A debug build needs no production signing secrets. Avoid putting provider credentials, account files or signing material in the checkout.

### Which source am I running?

The published v1.2.24.2 source is [4c1e675](https://github.com/rahul100ni/Luna/commit/4c1e6754affa91fe165c49bf38b7146c522e0700). The tag's Dart package version is `1.2.24+1`. [Android build configuration](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/android/app/build.gradle.kts) sets the displayed patch version. A debug build and the downloaded APK can have different signatures.

Use a branch from the agreed base for contributions. See [contributing](CONTRIBUTING.md). On the earlier `454accd` base, `test/vault_ui_and_rules_test.dart` expects an absent `database.admin.rules.json`. Record the failure and revision if you encounter it. Leave production rules and assertions alone.

### Service boundaries

Local diary checks don't require Google sign-in, a DeepSeek key or a running gateway. A bundled Firebase client configuration doesn't grant admin access. Google sign-in also depends on the Android package, signing identity and provider configuration. AI, online backup, recovery and release administration need their respective services. Use fakes or an isolated environment for those paths. Never use production accounts or live database writes for tests.

If startup works but a remote action fails, verify local persistence first and record which action failed, the app revision and whether the emulator was offline. [Privacy](PRIVACY.md) covers requests the app can make automatically.
