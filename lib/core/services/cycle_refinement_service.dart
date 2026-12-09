import 'package:shared_preferences/shared_preferences.dart';
import '../models/user_profile.dart';
import '../models/log_entry.dart';
import 'cycle_engine.dart';
import 'storage_service.dart';

/// Legacy helper kept aligned with calendar-day arithmetic and unknown-baseline safety.
/// Never overwrites explicitly user-configured cycle settings.
class CycleRefinementService {
  static const _refinementCountKey = 'cycle_refinement_count';
  static const _lastRefinedKey = 'last_refined_cycle_length';

  /// Returns a message to show the user if Luna calibrated an unknown baseline, or null if skipped.
  static Future<String?> checkAndRefine({
    required UserProfile profile,
    required List<LogEntry> allEntries,
    required Future<void> Function(int newCycleLength) onUpdateCycle,
    required Future<void> Function(int newPeriodLength) onUpdatePeriod,
  }) async {
    if (!StorageService.isCycleLengthUnknown()) {
      return null;
    }

    final periodStarts = allEntries
        .where((e) => e.periodStarted == true)
        .toList()
      ..sort((a, b) => a.date.toCalendarDate().compareTo(b.date.toCalendarDate()));

    if (periodStarts.length < 4) return null;

    final gaps = <int>[];
    for (int i = 1; i < periodStarts.length; i++) {
      final gap = periodStarts[i].date.calendarDaysDifference(periodStarts[i - 1].date);
      if (gap >= 21 && gap <= 45) gaps.add(gap);
    }

    if (gaps.length < 3) return null;

    final recent = gaps.sublist(gaps.length - 3);
    final avgCycle = (recent.reduce((a, b) => a + b) / recent.length).round();

    final currentCycle = profile.averageCycleLength;
    final diff = (avgCycle - currentCycle).abs();

    await StorageService.setCycleLengthCalibrated();
    if (diff < 2) return null;

    await onUpdateCycle(avgCycle);

    int count;
    if (StorageService.isInitialized) {
      count = (StorageService.getScopedInt(_refinementCountKey) ?? 0) + 1;
      await StorageService.setScopedInt(_refinementCountKey, count);
      await StorageService.setScopedInt(_lastRefinedKey, avgCycle);
    } else {
      final prefs = await SharedPreferences.getInstance();
      count = (prefs.getInt(_refinementCountKey) ?? 0) + 1;
      await prefs.setInt(_refinementCountKey, count);
      await prefs.setInt(_lastRefinedKey, avgCycle);
    }

    if (count >= 2) {
      return 'Luna noticed your cycle is about $avgCycle days 🌙 Updated your rhythm.';
    }
    return null;
  }
}
