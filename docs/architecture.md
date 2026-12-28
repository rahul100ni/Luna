# Follow one check-in

This is a guide to [the v1.2.24.2 source](https://github.com/rahul100ni/Luna/tree/v1.2.24.2). Imagine someone editing yesterday's flow while leaving the energy field empty. Three things matter. The date belongs to the selected day, the missing value has to survive a save, and another profile must never receive the edit.

```text
  Log or Calendar             Chat
         |                      |
         |               action review
         |                      |
         +----------+-----------+
                    |
           Riverpod providers  ------>  cycle and pattern calculations
                    |                                |
             active profile                Home, Calendar, Insights
                    |
         +----------+-----------+
         |                      |
       SQLite             app preferences
   entries, periods,      profile, settings,
       memories           chat and caches
```

The diagram follows diary changes. A chat request may also send context to an external provider. See [privacy](../PRIVACY.md).

### 1. Identify the day and the profile

[main.dart](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/lib/main.dart) sets up storage, the Riverpod scope and navigation. [The provider layer](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/lib/core/providers/cycle_provider.dart) brings the active profile, selected records and period history together. Compare the date being edited with the local day. An open screen can outlive midnight or an account switch.

### 2. Separate bleeding from the cycle clock

[Period actions](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/lib/core/services/period_action_decision.dart) decide which actions apply to a date. [CycleEngine](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/lib/core/services/cycle_engine.dart) uses anchors and intervals to estimate day and phase. Ending a period changes bleeding duration. It doesn't start a new cycle. Spotting alone should never move the anchor. Check the one-day case as well as an ongoing fourth day.

### 3. Keep the parts the user didn't edit

[StorageService](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/lib/core/services/storage_service.dart) owns SQLite schema 5, profile-specific databases and preference keys. An empty energy reading must survive the trip through storage and [pattern analysis](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/lib/core/services/pattern_analysis_service.dart). Try the [period tests](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/test/luna_period_full_test.dart).

Chat adds a second path. The [orchestrator](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/lib/core/services/luna_ai_orchestrator.dart) interprets actions. A later manual edit must survive Undo. An offline retry must not duplicate the entry. See [Undo and Vault tests](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/test/v12241_blockers_regression_test.dart) and [offline chat tests](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/test/cycle_sync_and_offline_chat_test.dart).

### 4. Reconcile a second copy

[Google Vault](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/lib/core/services/google_vault_service.dart) handles account sessions and remote state. The [merge planner](https://github.com/rahul100ni/Luna/blob/v1.2.24.2/lib/core/services/vault_merge_planner.dart) compares records. A remote revision can change between preview and acceptance, so a stale preview must be reconsidered. A portable export is a separate, password-protected snapshot.

### Other entry points

[Feature screens](https://github.com/rahul100ni/Luna/tree/v1.2.24.2/lib/features) · [Models](https://github.com/rahul100ni/Luna/tree/v1.2.24.2/lib/core/models) · [Android host](https://github.com/rahul100ni/Luna/tree/v1.2.24.2/android) · [Admin gateway](https://github.com/rahul100ni/Luna/tree/v1.2.24.2/backend/admin_gateway)

The Node gateway handles administrative requests. The Android diary can run without a local gateway. Running the Node tests does not exercise a deployed backend.
