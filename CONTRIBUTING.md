# Contributing to Luna

A useful contribution can be as small as showing that an incorrect date appears on one screen and the right date on another. You can help without sharing anything about your own cycle.

## Start with a small case

[Open a bug or suggest a change](https://github.com/rahul100ni/Luna/issues/new/choose). Include the version, Android version, screen and steps using invented records. For example, “Add a period on April 3, end it on April 3 and open April 4. I expected cycle day two with no recorded flow.”

Issues and pull requests are public. Keep names, cycle history, chat, screenshots from real accounts, exports, Sync IDs, logs with identifiers and credentials out of them. For a possible vulnerability, [read the private reporting guidance](SECURITY.md) first.

Be kind. Avoid diagnosing another person, assuming a typical cycle or asking anyone to prove a bug with personal information.

## Places to help

- **Android and Flutter** · Trace a correction from Calendar to Insights using the [code guide](docs/architecture.md). Reproduce a bug before changing the code.
- **Design and accessibility** · Try larger text, TalkBack, a small screen and both light and dark system settings. Report where labels disappear or controls become hard to reach.
- **Writing and translation** · Suggest a clearer label or a worked example. Discuss terminology and language support before undertaking a translation.
- **Subject expertise** · Flag ambiguous educational wording with a primary source and suggested revision. Avoid individual medical advice.
- **Testing** · Try an offline restart, a one-day period, a date correction after midnight or Undo after a manual edit. Use disposable profiles for recovery and merge tests.

## From a fork to a pull request

1. Fork Luna. Check which revision contains the issue. [Setup](SETUP.md) explains the difference between a release tag and the default branch. For code that exists only on a release tag, agree on a base before opening a large diff.
2. Clone your fork, create a topic branch from the intended base and run `flutter pub get`. Reproduce the problem with fictional data. Record pre-existing failures on that revision.
3. Keep the change focused. Include a regression test for a behavior fix. Format only the Dart files you touched. Update the relevant guide if a user action, data flow or build step changes.
4. Run the checks below from the repository root. Run the gateway command for changes that touch it. For visual work, inspect the result on Android and use only synthetic screenshots.
5. Open a pull request against the agreed base. Describe the previous behavior, new behavior, how to verify it and any remaining limitations. Report failed and skipped checks as well as passes.

```sh
flutter analyze --no-pub
flutter test --no-pub
node --test backend/admin_gateway/test/gateway.test.js
git diff --check
```

Changes affecting storage need a before-and-after comparison of populated profiles. Include the old-to-new upgrade, what happens on return to an older build, and how a failed restore recovers. Never use live accounts or weaken a test to hide missing setup.

Maintainers preparing a release can start with the [release checklist and notes template](docs/RELEASING.md).
