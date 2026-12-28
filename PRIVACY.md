# What Luna does with your data

Applies to the [Android v1.2.24.2 source](https://github.com/rahul100ni/Luna/tree/v1.2.24.2). This guide describes the app's behavior. It cannot establish how long an external service keeps requests or backups.

**You can keep a diary without a Google account.** You can record, edit and inspect entries without a connection. A guest profile can still make network requests when the phone is online. In particular, Home may request a daily note using personal information even if you never send a chat message. This version has no single switch that guarantees all processing stays on your device.

## On your phone

- SQLite databases hold dated entries, period history and saved memories. Entries can include flow, mood, sleep, energy, symptoms, cramps and free text.
- App preferences include profile and cycle settings, chat state and history, custom Science content, cached results and sync state. Luna separates the guest profile from account profiles. A copy can remain after disconnecting.
- Recovery files can contain earlier snapshots of personal records. Android's [backup rules](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/android/app/src/main/res/xml/backup_rules.xml) exclude the recovery folder. Other files may be eligible for system backup or transfer depending on the device.
- These files rely on Android's app storage boundaries and device protections. The diary database and ordinary preferences have no separate Luna password or application-level database encryption. Protect access to the phone.

### Reminders and visibility

Reminder preferences default to on, including a daily check-in at 8 pm local time. Delivery depends on notification and alarm permissions and device settings. Cycle reminders can reveal personal details on the lock screen. Review reminders in Luna's Settings and notification previews in Android.

## When Luna connects

| Trigger | Destination and data |
| --- | --- |
| Opening Luna | Startup can contact Firebase for service configuration, initialize sign-in and retry pending sync for a connected Vault. |
| Loading Home | On a cache miss the Daily Dispatch card can request a new note from DeepSeek in the background. A local fallback may appear first. |
| Chat, food, Science and other AI requests | The app can send questions and relevant context to DeepSeek. New generated replies require a connection and service availability. |
| AI usage reporting | When a response includes positive token usage, Luna can automatically post the feature name, date, timestamp and input, output and total token counts to Firebase Realtime Database. The event body omits chat text. There is no separate switch for these events in this version. |
| Connecting Google Vault | Google Sign-In and Firebase Authentication handle identity. Account identifiers, profile details and authentication tokens support access to the account's records in Firebase Realtime Database. |
| Legacy recovery | A configured Sync ID can be used to find and synchronize a backup. Keep this identifier private. |
| Version Manager | The app can fetch version metadata from Firebase and download an APK from the linked host, such as GitHub. Android handles installation. |
| Displaying text | The Google Fonts package can fetch fonts that are unavailable locally. |

Network services can also receive ordinary connection information such as your IP address. Local controls don't determine the retention policies of other services.

### What an AI request can contain

The context varies by feature. It can include your name, cycle dates, day and estimated phase, recent patterns, mood, energy, sleep, flow, cramps, symptoms, notes, food preferences, memories and conversation history. A question about a Science topic can carry the topic into chat. The usage counters above are separate from the actual prompt sent to the model.

Review saved memories in Settings and check any entries made through chat. Undo can affect the record on your phone. It cannot recall a request already sent to a service. Turning off cloud backup doesn't disable AI requests.

## Backup and recovery

**Google Vault is optional.** A backup can include profile and tracking data, history, memories, conversations, settings and saved Science items. Luna sends structured records over HTTPS. The service can process those records. A Vault snapshot does not use the password encryption described below. On another phone, check the selected account and review any restore or merge prompts before accepting.

**Portable exports are separate.** In Settings, export a `.luna` file with a strong, unique password. The app derives a key with PBKDF2-HMAC-SHA256 and encrypts and authenticates the backup with AES-256-GCM. Keep the password separately. A lost password can make the file unusable. A file you copy, share or save to another provider stays there until you remove it. Anyone with the file and password can read the exported contents.

## Removing information

1. For a correction, edit the affected date or manage a memory in Settings. Check the active profile before changing anything.
2. **Disconnect Google Vault** keeps phone history and leaves the cloud copy in place.
3. In Vault management, **Remove copy from this phone only** retains the remote backup. **Delete Cloud Vault only** keeps the phone copy. **Delete Phone & Cloud data** attempts cloud deletion first. Verify the result while connected.
4. **Reset Luna** can erase local history and recovery files across profiles on that device. Read the confirmation carefully. The cloud option covers the connected backup identified there. Other accounts, exported files and other devices need separate attention.

Deleting a Vault doesn't delete your Google account. A local reset doesn't retract prior AI requests or usage events. No retention period or self-service purge for those external records was verified in the client.

**Please keep private data out of GitHub.** Use fictional examples for support. See [sensitive reports](SECURITY.md).

## Check the implementation

[Storage](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/lib/core/services/storage_service.dart) · [Home requests](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/lib/features/home/widgets/daily_prescription_card.dart) · [AI requests](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/lib/core/services/deepseek_service.dart) · [Usage reporting](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/lib/core/services/telemetry_service.dart) · [Vault](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/lib/core/services/google_vault_service.dart) · [Portable backup](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/lib/core/services/portable_backup_service.dart) · [Reset options](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/lib/features/settings/settings_screen.dart)
