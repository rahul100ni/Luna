import 'dart:convert';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;

class TokenMetrics {
  final int todayTokens;
  final int weekTokens;
  final int totalTokens;
  final int todayRequests;
  final int weekRequests;
  final int totalRequests;
  final double estimatedCostUsd;
  final bool isAvailable;
  final String? unavailableReason;

  const TokenMetrics({
    required this.todayTokens,
    required this.weekTokens,
    required this.totalTokens,
    required this.todayRequests,
    this.weekRequests = 0,
    required this.totalRequests,
    required this.estimatedCostUsd,
    this.isAvailable = true,
    this.unavailableReason,
  });

  factory TokenMetrics.empty() => const TokenMetrics(
        todayTokens: 0,
        weekTokens: 0,
        totalTokens: 0,
        todayRequests: 0,
        weekRequests: 0,
        totalRequests: 0,
        estimatedCostUsd: 0.0,
        isAvailable: true,
      );

  factory TokenMetrics.unavailable([String? reason]) => TokenMetrics(
        todayTokens: 0,
        weekTokens: 0,
        totalTokens: 0,
        todayRequests: 0,
        weekRequests: 0,
        totalRequests: 0,
        estimatedCostUsd: 0.0,
        isAvailable: false,
        unavailableReason: reason ?? 'Telemetry unavailable',
      );
}

class TelemetryService {
  static const String _rtdbBase =
      'https://luna-8ce40-default-rtdb.asia-southeast1.firebasedatabase.app/luna';

  @visibleForTesting
  static http.Client? clientOverride;

  /// DeepSeek V3 blended rate per 1M tokens ($0.14 input / $0.28 output average).
  static const double _blendedRatePerMillionUsd = 0.20;

  static String _formatLocalDayKey(DateTime dt) {
    final local = dt.toLocal();
    return '${local.year.toString().padLeft(4, '0')}-'
        '${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
  }

  static String get _todayStr => _formatLocalDayKey(DateTime.now());

  static DateTime? _parseEventLocalDate(Map value) {
    final ts = (value['timestamp'] as num?)?.toInt();
    if (ts != null && ts > 0) {
      final dt = DateTime.fromMillisecondsSinceEpoch(ts, isUtc: true).toLocal();
      return DateTime(dt.year, dt.month, dt.day);
    }
    final rawDate = value['date']?.toString().trim() ?? '';
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(rawDate);
    if (m != null) {
      final y = int.tryParse(m.group(1)!);
      final mo = int.tryParse(m.group(2)!);
      final d = int.tryParse(m.group(3)!);
      if (y != null && mo != null && d != null) {
        return DateTime(y, mo, d);
      }
    }
    return null;
  }

  /// Computes accurate today, trailing 7-day, and all-time metrics from telemetry events.
  static TokenMetrics aggregateEvents(
    Map<dynamic, dynamic> data, {
    DateTime? nowOverride,
  }) {
    final now = (nowOverride ?? DateTime.now()).toLocal();
    final todayCal = DateTime(now.year, now.month, now.day);
    final weekStartCal = todayCal.subtract(const Duration(days: 6));
    final todayKey = _formatLocalDayKey(now);

    int todayTokens = 0;
    int weekTokens = 0;
    int totalTokens = 0;
    int todayRequests = 0;
    int weekRequests = 0;
    int totalRequests = 0;
    int splitPromptTokens = 0;
    int splitCompletionTokens = 0;
    int unsplitTokens = 0;

    data.forEach((_, value) {
      if (value is! Map) return;
      final rawTokens = (value['tokens'] as num?)?.toInt() ?? 0;
      final promptTokens = (value['promptTokens'] as num?)?.toInt() ?? 0;
      final completionTokens = (value['completionTokens'] as num?)?.toInt() ?? 0;
      final tokens = rawTokens > 0
          ? rawTokens
          : ((promptTokens > 0 || completionTokens > 0)
              ? (promptTokens + completionTokens)
              : 0);
      if (tokens <= 0) return;

      totalTokens += tokens;
      totalRequests++;

      if (promptTokens > 0 || completionTokens > 0) {
        final trackedSum = promptTokens + completionTokens;
        if (trackedSum == tokens || (promptTokens >= 0 && completionTokens >= 0)) {
          splitPromptTokens += promptTokens;
          splitCompletionTokens += completionTokens;
          if (tokens > trackedSum) {
            unsplitTokens += (tokens - trackedSum);
          }
        } else {
          unsplitTokens += tokens;
        }
      } else {
        unsplitTokens += tokens;
      }

      final eventDay = _parseEventLocalDate(value);
      final dateStr = value['date']?.toString().trim() ?? '';
      final isToday = eventDay != null
          ? (eventDay.year == todayCal.year &&
              eventDay.month == todayCal.month &&
              eventDay.day == todayCal.day)
          : dateStr == todayKey;

      if (isToday) {
        todayTokens += tokens;
        todayRequests++;
      }

      final inTrailingWeek = eventDay != null
          ? (!eventDay.isBefore(weekStartCal) && !eventDay.isAfter(todayCal))
          : dateStr == todayKey;
      if (inTrailingWeek) {
        weekTokens += tokens;
        weekRequests++;
      }
    });

    final estimatedCost = ((splitPromptTokens / 1000000.0) * 0.14) +
        ((splitCompletionTokens / 1000000.0) * 0.28) +
        ((unsplitTokens / 1000000.0) * _blendedRatePerMillionUsd);

    return TokenMetrics(
      todayTokens: todayTokens,
      weekTokens: weekTokens,
      totalTokens: totalTokens,
      todayRequests: todayRequests,
      weekRequests: weekRequests,
      totalRequests: totalRequests,
      estimatedCostUsd: estimatedCost,
      isAvailable: true,
    );
  }

  /// Discreetly reports token usage for an AI interaction to Firebase Realtime Database.
  /// Runs asynchronously in fire-and-forget mode so it never blocks or interrupts the user.
  static void reportTokenUsage({
    required int tokens,
    int promptTokens = 0,
    int completionTokens = 0,
    String feature = 'ai',
  }) {
    if (tokens <= 0) return;

    // Fire and forget: never awaits on UI thread
    () async {
      try {
        final now = DateTime.now();
        final body = jsonEncode({
          'date': _todayStr,
          'timestamp': now.millisecondsSinceEpoch,
          'tokens': tokens,
          'promptTokens': promptTokens,
          'completionTokens': completionTokens,
          'feature': feature,
        });

        final postFn = clientOverride?.post ?? http.post;
        await postFn(
              Uri.parse('$_rtdbBase/telemetry/events.json'),
              headers: {'Content-Type': 'application/json'},
              body: body,
            )
            .timeout(const Duration(seconds: 8));
      } catch (_) {
        // Silently ignore telemetry network glitches: never disturb the user
      }
    }();
  }

  /// Fetches aggregate token telemetry across all devices for the Admin Dashboard.
  static Future<TokenMetrics> fetchTokenMetrics() async {
    try {
      final getFn = clientOverride?.get ?? http.get;
      final res = await getFn(Uri.parse('$_rtdbBase/telemetry/events.json'))
          .timeout(const Duration(seconds: 10));

      if (res.statusCode != 200) {
        return TokenMetrics.unavailable(
          res.statusCode == 401 || res.statusCode == 403
              ? 'Usage telemetry requires central Admin gateway access (HTTP ${res.statusCode}).'
              : 'Unable to load usage telemetry (HTTP ${res.statusCode}).',
        );
      }

      if (res.body.isEmpty || res.body == 'null') {
        return TokenMetrics.empty();
      }

      final data = jsonDecode(res.body);
      if (data is! Map) {
        return TokenMetrics.unavailable('Unexpected usage telemetry response.');
      }
      return aggregateEvents(data);
    } catch (_) {
      return TokenMetrics.unavailable('Unable to load usage telemetry offline.');
    }
  }

  /// Updates the remote DeepSeek API key stored in Firebase Realtime Database
  /// so all distributed devices automatically receive and use it.
  static Future<bool> updateRemoteApiKey(String newKey) async {
    try {
      final res = await http
          .put(
            Uri.parse('$_rtdbBase/config/apiKey.json'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(newKey.trim()),
          )
          .timeout(const Duration(seconds: 10));

      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Fetches the remote DeepSeek API key from Firebase Realtime Database.
  static Future<String?> fetchRemoteApiKey() async {
    try {
      final getFn = clientOverride?.get ?? http.get;
      final res = await getFn(Uri.parse('$_rtdbBase/config/apiKey.json'))
          .timeout(const Duration(seconds: 8));

      if (res.statusCode == 200 && res.body.isNotEmpty && res.body != 'null') {
        final key = jsonDecode(res.body);
        if (key is String && key.trim().isNotEmpty) {
          return key.trim();
        }
      }
    } catch (_) {
      // Offline / network failure
    }
    return null;
  }
}
