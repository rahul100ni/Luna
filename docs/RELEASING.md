# Preparing Android release notes

Use this checklist before writing a GitHub release. It doesn't publish or sign a build.

1. Record the exact commit, previous public tag and channel. Check ancestry and read the source diff and migrations. Match the Android display version, architecture codes and filenames to the actual packages.
2. Run the [contributor checks](../CONTRIBUTING.md) and record the toolchain, failures and skipped tests. Verify the signing certificate against a trusted prior installation, package ID, minimum SDK and supported architectures for every APK.
3. On disposable profiles, check fresh install, same-variant upgrade, restart, offline logging and preservation of dates, memories, chats, settings and Science items. Test downgrade separately before making a compatibility claim. Verify backup recovery and account separation.
4. Generate checksums for the files being offered. Download the staged assets and verify their hashes again. Confirm the version shown inside Android matches the release title.
5. Describe the visible change, migration implications and any unresolved limitations. Omit unused sections. Match any in-app listing to the right channel and files. Review the release and listing separately before publication.
6. Update [the changelog](../CHANGELOG.md), [setup](../SETUP.md), links, privacy notes and screenshots when behavior changes. Keep historical tags and artifacts intact.

## Copyable notes

Use the title **Luna vX.Y.Z · Short description of the change**. Name the preview channel explicitly when relevant.

```markdown
A sentence about the task someone can now complete or the problem this fixes.

## What changed

- Describe the previous behavior and the new outcome.
- Explain a second distinct change if there is one.

## Before updating

State the minimum Android version, any required backup or migration,
and what happens to existing records. List known limitations and untested paths.

## Downloads

Name the APK for common phones, then list only the alternatives attached.
Identify the checksum file when available. Explain which variant to keep on update.

[Compare changes](https://github.com/rahul100ni/Luna/compare/PREVIOUS...CURRENT)
```
