# Luna for Android

Selected changes by published tag. Dates are UTC. For installation use the [current stable release](https://github.com/rahul100ni/Luna/releases/latest). Historical links retain the original tag names.

## [v1.2.24.2](https://github.com/rahul100ni/Luna/releases/tag/v1.2.24.2) · 2026-12-14

An early end, a longer period and an edit to yesterday’s note no longer have to compete for the same date.

- Calendar and Log keep a confirmed end date when you edit another field. Adding flow after that date prompts you to review the change.
- Insights distinguish missing readings from recorded values. The cycle estimate accounts for uncertain dates and variable intervals.
- Chat handles dates, negation and interrupted messages more carefully. Undo preserves later edits. Vault checks which profile owns the operation and compares conflicting fields before applying a merge.
- Reminder timing and layouts with larger text also received fixes.

## [v1.2.24.1](https://github.com/rahul100ni/Luna/releases/tag/v1.2.24.1) · 2026-12-13

You can undo a chat or check-in change without discarding a more recent edit to the same day.

- Retrying an interrupted message keeps its original wording. Google Vault checks whether the other copy changed while you reviewed a merge.
- Calendar and Log clarify period dates, spotting and flow. Insights leave gaps for missing energy readings.
- Home fixes the blank area below the meal guide. Day-by-day chat history, Science links and large-text layouts also received fixes.

## [stable-v1.2.24](https://github.com/rahul100ni/Luna/releases/tag/stable-v1.2.24) · 2026-12-11

The stable build carries the new check-in, history and backup tools from the 1.2.24 preview.

- Review period dates and flow together, return to conversations by day and inspect saved memories in Settings.
- Google Vault is optional. You can also export a password-protected `.luna` file and retain it separately.
- Compared with the preview, the final source changes concern Android signing configuration and an administrator field. Both stable tags point to the same source.

The second [stable-1.2.24 listing](https://github.com/rahul100ni/Luna/releases/tag/stable-1.2.24) has the same source commit.

## [v1.2.24](https://github.com/rahul100ni/Luna/releases/tag/v1.2.24) · 2026-12-10

This preview introduced an optional account backup alongside the local diary and legacy recovery path.

- Connect Google Vault to review a cloud copy, or export a `.luna` backup protected by a password.
- Home includes Daily Dispatch. Chat history is organized by day and Science topics can carry context into a conversation.
- Online AI requests can include personal context even with Vault disconnected. Use fictional records when evaluating this preview.

## [v1.1.24.61](https://github.com/rahul100ni/Luna/releases/tag/v1.1.24.61) · 2026-10-01

Luna distinguishes a separate historical period from a correction to the most recent one.

## [v1.1.24.61-beta-1](https://github.com/rahul100ni/Luna/releases/tag/v1.1.24.61-beta-1) · 2026-10-01

Settings gives you a place to find, edit and delete what Luna remembers.

## [v1.1.24.60](https://github.com/rahul100ni/Luna/releases/tag/v1.1.24.60) · 2026-10-01

An ordinary sentence containing “started” can refer to many things. Chat now looks for period context before treating it as a date entry.

## [v1.1.24.55](https://github.com/rahul100ni/Luna/releases/tag/v1.1.24.55) · 2026-09-23

A period can now have an explicit end date that you can revisit.

The database moves to schema 5 and adds end dates, bleeding duration and whether the duration was specified. Keep a separate copy before changing versions.

## [v1.1.24.54](https://github.com/rahul100ni/Luna/releases/tag/v1.1.24.54) · 2026-09-21

Recording another day of bleeding is less likely to move the start of the same period forward.

## [v1.1.24.53](https://github.com/rahul100ni/Luna/releases/tag/v1.1.24.53) · 2026-09-21

Luna can recognize a period-date correction in chat and ask you to confirm or cancel it.

## [v1.1.24.5](https://github.com/rahul100ni/Luna/releases/tag/v1.1.24.5) · 2026-09-20

Luna keeps a sequence of period starts so the calendar can work with more than the most recent date.

This version adds persistent memory records. The local database moves from schema 2 to 4 with new period history and memory tables. Preserve your data before installing an older build.

## [v1.1.24](https://github.com/rahul100ni/Luna/releases/tag/v1.1.24) · 2026-09-19

You can log other details without choosing a mood.

## [v1.0.24](https://github.com/rahul100ni/Luna/releases/tag/v1.0.24) · 2026-09-18

Version Manager offers a browser route alongside the in-app APK installer.

## [v1.0.24.5-beta](https://github.com/rahul100ni/Luna/releases/tag/v1.0.24.5-beta) · 2026-09-18

This preview let maintainers adjust Luna’s conversation instructions remotely.

## [v1.0.3](https://github.com/rahul100ni/Luna/releases/tag/v1.0.3) · 2026-09-18

You can record sleep quality alongside the other details of a check-in.

The local database moves to schema 2 to store sleep quality. This version also adds remote AI configuration and usage counters.

## [v1.0.0](https://github.com/rahul100ni/Luna/releases/tag/v1.0.0) · 2026-09-14

The first published Android version brings a daily diary and cycle calendar together.
