<img src=".github/assets/luna.svg" alt="Luna" width="100%">

**Luna is a free period tracker and cycle companion for Android.** Record a date, check in about how you feel, or look back over several months. You can start without an account and keep logging offline.

**[Download Luna](https://github.com/rahul100ni/Luna/releases/latest)** · [Choose an APK](#install-on-android) · [Privacy](PRIVACY.md) · [Build from source](SETUP.md) · [Changes](CHANGELOG.md)

> **Before you start** · Your diary is stored on your phone. Google Vault is optional. Even without signing in, Home can send personal context to DeepSeek to prepare a daily note. [See what can leave your phone](PRIVACY.md#when-luna-connects).

## A day in Luna

<p align="center">
  <a href="docs/screens/today.png"><img src="docs/screens/today.png" width="23%" alt="Home on cycle day 20 with a Daily Dispatch and shortcuts to chat and logging"></a>
  <a href="docs/screens/logging.png"><img src="docs/screens/logging.png" width="23%" alt="Check-in with mood, energy, symptoms and optional period dates"></a>
  <a href="docs/screens/dates.png"><img src="docs/screens/dates.png" width="23%" alt="December calendar with period dates and an estimated phase for the selected day"></a>
  <a href="docs/screens/patterns.png"><img src="docs/screens/patterns.png" width="23%" alt="Insights comparing a saved cycle length with the recent average"></a>
</p>

[Home](docs/screens/today.png) · [Log](docs/screens/logging.png) · [Calendar](docs/screens/dates.png) · [Insights](docs/screens/patterns.png)

*Full-size screens from v1.2.24.2 with fictional entries.*

Some months you remember the first day of your period and little else. Other months you want to know whether the headaches you wrote down keep turning up together. Both are good reasons to keep a diary.

- **Mark what happened.** Start or end a period, correct a past date or record spotting on its own. You can add symptoms without choosing a mood.
- **Look ahead.** Calendar puts recorded days alongside estimates. Insights can compare recent cycle lengths with the length you set. A missing energy entry stays unknown.
- **Talk it through.** Chat can use your cycle context, record a check-in and offer Undo. Review what Luna remembers in Settings.
- **Read or take a break.** Explore a Science topic, bring a question into chat or open Comfort for a short pause.

Predictions are estimates. Luna is a diary and an educational tool. Don't rely on a phase label, predicted date or AI reply for diagnosis or contraception.

## Install on Android

Open the [latest release](https://github.com/rahul100ni/Luna/releases/latest) on **Android 7.0 or newer**. Expand **Assets** and select one APK. There is no iOS download here.

| For v1.2.24.2 | File |
| --- | --- |
| Most modern Android phones | `Luna-arm64-v8a.apk` |
| Older 32-bit ARM devices | `Luna-armeabi-v7a.apk` |
| x86-64 devices or emulators | `Luna-x86_64.apk` |
| Unsure which of those three to use | `Luna-universal.apk` |

Open the file and follow Android's installer prompts. If needed, allow installs from the app that opened it, then turn that permission back off. The release includes `SHA256SUMS.txt` for checking the download. [Installation and troubleshooting](SETUP.md#install-a-published-apk)

**Updating?** Export an encrypted `.luna` backup first and keep using the same APK variant. If Android refuses the update, keep the installed app and its data in place.

## For developers

The Android app is written in Dart and Flutter. Riverpod exposes the current cycle and diary to the screens. SQLite holds dated records, while preferences hold profile and conversation state. [Follow a check-in through the code](docs/architecture.md).

**Source for the screenshots and downloads** · [v1.2.24.2](https://github.com/rahul100ni/Luna/tree/v1.2.24.2). The default branch and a published APK can differ. Use the tag when reproducing release behavior.

[Set up a disposable emulator](SETUP.md#build-the-tagged-app) · [Contribute](CONTRIBUTING.md) · [Report a bug with fictional data](https://github.com/rahul100ni/Luna/issues/new/choose) · [Report sensitive issues](SECURITY.md)

## License

[MIT](LICENSE) · © 2026 Luna Contributors. Dependencies retain their own licenses. See [the dependency manifest](pubspec.yaml) and [locked versions](pubspec.lock).
