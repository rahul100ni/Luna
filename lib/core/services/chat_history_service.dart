import 'package:intl/intl.dart';
import 'cycle_engine.dart';
import 'luna_ai_orchestrator.dart';

/// A single local calendar day's grouped chat thread in Luna AI.
class ChatDayThread {
  final String dayKey;
  final DateTime localDate;
  final String dateLabel;
  final String topicTitle;
  final bool hasSpecificTopic;
  final List<Map<String, dynamic>> messages;
  final DateTime lastActivityLocal;
  final int userTurnCount;

  const ChatDayThread({
    required this.dayKey,
    required this.localDate,
    required this.dateLabel,
    required this.topicTitle,
    required this.hasSpecificTopic,
    required this.messages,
    required this.lastActivityLocal,
    required this.userTurnCount,
  });

  String get displayTitle => topicTitle;
}

/// Preview metadata used by Home and Luna AI "Continue conversation" surfaces.
class ChatResumePreview {
  final String dayKey;
  final String dateLabel;
  final String topicTitle;
  final String snippet;
  final DateTime lastTime;

  const ChatResumePreview({
    required this.dayKey,
    required this.dateLabel,
    required this.topicTitle,
    required this.snippet,
    required this.lastTime,
  });
}

/// Pure, deterministic day-wise chat grouping, migration, topic naming,
/// and genuine-turn filtering utilities.
class ChatHistoryService {
  static const int maxPersistedMessages = 300;

  static String localDayKey(DateTime dt) {
    final local = dt.toLocal();
    return '${local.year.toString().padLeft(4, '0')}-'
        '${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
  }

  static DateTime _localDateOnly(DateTime dt) {
    final local = dt.toLocal();
    return DateTime(local.year, local.month, local.day);
  }

  static String stripMessageTags(String raw) {
    return LunaAiOrchestrator.stripControlTagsFromResponse(raw).trim();
  }

  static bool isGenuineUserMessage(Map<String, dynamic> msg) {
    if (msg['isUser'] != true) return false;
    final state = msg['deliveryState']?.toString();
    if (state == 'sending') return false;
    final cleaned = stripMessageTags(msg['text']?.toString() ?? '');
    return cleaned.isNotEmpty;
  }

  static bool hasGenuineUserTurn(List<Map<String, dynamic>> raw) {
    return raw.any(isGenuineUserMessage);
  }

  static DateTime _parseLocalTime(
    dynamic rawTime, {
    required DateTime fallback,
  }) {
    if (rawTime is String && rawTime.trim().isNotEmpty) {
      final parsed = DateTime.tryParse(rawTime.trim());
      if (parsed != null) return parsed.toLocal();
    }
    return fallback.toLocal();
  }

  /// Idempotently normalizes persisted chat maps (including pre-day-grouping
  /// lists lacking `turnId` or `deliveryState`, or interrupted `sending` turns),
  /// deduplicating exact/turnId-matched entries and sorting chronologically.
  static List<Map<String, dynamic>> migrateAndNormalize(
    List<Map<String, dynamic>> raw, {
    DateTime? nowOverride,
  }) {
    if (raw.isEmpty) return const [];
    final rawAnchor = (nowOverride ?? CycleEngine.currentNow()).toLocal();
    final fallbackNow = nowOverride != null
        ? rawAnchor
        : DateTime(rawAnchor.year, rawAnchor.month, rawAnchor.day);
    final indexByTurnKey = <String, int>{};
    final out = <Map<String, dynamic>>[];

    for (final item in raw) {
      final map = Map<String, dynamic>.from(item);
      final isUser = map['isUser'] == true ||
          map['role']?.toString().toLowerCase() == 'user';
      final text = map['text']?.toString() ?? '';
      if (text.trim().isEmpty && map['deliveryState'] != 'failed') continue;

      final rawTimeValue = map['time'] ??
          map['timestamp'] ??
          map['createdAt'] ??
          map['created_at'];
      final localTime = _parseLocalTime(rawTimeValue, fallback: fallbackNow);
      map['time'] = localTime.toIso8601String();
      map['isUser'] = isUser;

      // Never resume a stuck spinner from an interrupted app kill: mark failed so Retry is safe.
      if (map['deliveryState'] == 'sending') {
        map['deliveryState'] = 'failed';
        map['errorText'] ??= 'Message interrupted before Luna answered.';
      }

      final turnId = map['turnId']?.toString().trim();
      final roleTag = isUser ? 'u' : 'a';
      final dedupKey = (turnId != null && turnId.isNotEmpty)
          ? '$roleTag|tid:$turnId'
          : '$roleTag|${localTime.toUtc().toIso8601String()}|${text.trim()}';
      final existingIdx = indexByTurnKey[dedupKey];
      if (existingIdx != null) {
        final existingState =
            out[existingIdx]['deliveryState']?.toString() ?? 'sent';
        final newState = map['deliveryState']?.toString() ?? 'sent';
        // Reconcile failed vs sent for the same (turnId, role): sent always wins.
        if (existingState == 'failed' && newState != 'failed') {
          out[existingIdx] = map;
        }
        continue;
      }

      indexByTurnKey[dedupKey] = out.length;
      out.add(map);
    }

    out.sort((a, b) {
      final ta = DateTime.parse(a['time'] as String).toUtc();
      final tb = DateTime.parse(b['time'] as String).toUtc();
      return ta.compareTo(tb);
    });

    return out;
  }

  static Map<String, String> _turnDays(List<Map<String, dynamic>> messages) => {
        for (final m in messages)
          if (m['isUser'] == true &&
              m['turnId'] is String &&
              (m['turnId'] as String).isNotEmpty)
            m['turnId'] as String: localDayKey(
                _parseLocalTime(m['time'], fallback: CycleEngine.currentNow()))
      };

  /// Trims normalized chat history cleanly by whole local calendar days so old
  /// days drop cleanly without splitting mid-conversation across midnight.
  static List<Map<String, dynamic>> trimPreservingWholeDays(
    List<Map<String, dynamic>> normalized, {
    int maxMessages = maxPersistedMessages,
  }) {
    if (normalized.length <= maxMessages) return normalized;
    final turnDays = _turnDays(normalized);
    final byDay = <String, List<Map<String, dynamic>>>{};
    final orderedKeys = <String>[];
    for (final msg in normalized) {
      final dt =
          _parseLocalTime(msg['time'], fallback: CycleEngine.currentNow());
      final dk = turnDays[msg['turnId']] ?? localDayKey(dt);
      if (!byDay.containsKey(dk)) {
        orderedKeys.add(dk);
      }
      byDay.putIfAbsent(dk, () => []).add(msg);
    }
    orderedKeys.sort(); // oldest day first
    var remainingCount = normalized.length;
    var startIdx = 0;
    while (remainingCount > maxMessages && startIdx < orderedKeys.length - 1) {
      remainingCount -= byDay[orderedKeys[startIdx]]!.length;
      startIdx++;
    }
    final kept = <Map<String, dynamic>>[];
    for (int i = startIdx; i < orderedKeys.length; i++) {
      kept.addAll(byDay[orderedKeys[i]]!);
    }
    if (kept.length > maxMessages) {
      return kept.sublist(kept.length - maxMessages);
    }
    return kept;
  }

  static String formatDayLabel(DateTime localDay, {DateTime? nowOverride}) {
    final now = _localDateOnly(nowOverride ?? CycleEngine.currentNow());
    final day = _localDateOnly(localDay);
    final diff = now.difference(day).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    if (diff > 1 && diff < 7) {
      return DateFormat('EEEE, MMM d').format(day);
    }
    if (day.year == now.year) {
      return DateFormat('MMM d').format(day);
    }
    return DateFormat('MMM d, y').format(day);
  }

  static String formatNeutralDateFallback(DateTime localDay, {DateTime? nowOverride}) {
    final now = _localDateOnly(nowOverride ?? CycleEngine.currentNow());
    final day = _localDateOnly(localDay);
    if (day.year == now.year) {
      return DateFormat('EEEE, MMM d').format(day);
    }
    return DateFormat('MMM d, y').format(day);
  }

  static final RegExp _sensitiveOrRevealingRe = RegExp(
    r'\b(sex|sexual|intercourse|unprotected|pregnant|pregnancy|miscarriage|abort|self[- ]?harm|suicid|depress|trauma|assault|bleeding heavily|hemorrhag|emergency|pill|iud|plan b|contracept|orgasm|libido|intimacy|partner|boyfriend|husband)\b',
    caseSensitive: false,
  );

  static final RegExp _trivalGreetingRe = RegExp(
    r'^(hi|hey|hello|heya|hey luna|hi luna|ok|okay|yes|yeah|yep|no|nope|nah|thanks|thank you|hmm+|good|fine|noted|sure)[!?. ]*$',
    caseSensitive: false,
  );

  static final List<(RegExp, String)> _topicPatterns = [
    (
      RegExp(r'\b(cramp\w*|pelvic pain|belly ache|backache\w*|aching)\b',
          caseSensitive: false),
      'Cramps & relief',
    ),
    (
      RegExp(
          r'\b(period\w*|menstruat\w*|spotting|heavy flow|light flow|cycle day|late period|bleed\w*)\b',
          caseSensitive: false),
      'Cycle & period timing',
    ),
    (
      RegExp(r'\b(sleep\w*|insomnia|awake|tired\w*|exhaust\w*|fatigue\w*|nap\w*|drained)\b',
          caseSensitive: false),
      'Sleep & energy',
    ),
    (
      RegExp(
          r'\b(craving\w*|chocolate|food\w*|eat\w*|hungry|snack\w*|breakfast|lunch|dinner|tea|coffee|caffeine)\b',
          caseSensitive: false),
      'Food & cravings',
    ),
    (
      RegExp(r'\b(headache\w*|migraine\w*|bloat\w*|nausea|tender\w*|acne|skin|brain fog)\b',
          caseSensitive: false),
      'Body symptoms',
    ),
    (
      RegExp(r'\b(anxious|anxiety|stress\w*|overwhelm\w*|sad|cry\w*|irritable|mood\w*|sensitiv\w*|calm|breathe)\b',
          caseSensitive: false),
      'Mood & calm',
    ),
    (
      RegExp(r'\b(workout\w*|exercise\w*|gym|yoga|walk\w*|run\w*|pilates|strength|training)\b',
          caseSensitive: false),
      'Movement & pacing',
    ),
    (
      RegExp(
          r'\b(hormon\w*|estrogen|progesterone|ovulat\w*|fertile|luteal|follicular|pmdd|pms|prostaglandin\w*)\b',
          caseSensitive: false),
      'Cycle science',
    ),
  ];

  /// Builds a concise, stable, privacy-safe day topic title. Falls back to
  /// a neutral calendar date string whenever a title would be generic,
  /// speculative, or overly revealing.
  static ({String title, bool isSpecific}) buildTopicTitle(
    List<Map<String, dynamic>> dayMessages,
    DateTime localDay, {
    DateTime? nowOverride,
  }) {
    final neutral = formatNeutralDateFallback(localDay, nowOverride: nowOverride);
    final userTexts = dayMessages
        .where(isGenuineUserMessage)
        .map((m) => stripMessageTags(m['text']?.toString() ?? ''))
        .where((t) => t.isNotEmpty)
        .toList();

    if (userTexts.isEmpty) {
      return (title: neutral, isSpecific: false);
    }

    final joined = userTexts.join(' ');
    if (_sensitiveOrRevealingRe.hasMatch(joined)) {
      return (title: neutral, isSpecific: false);
    }

    // Ignore trivial single greetings or emoji-only check-in seeds when judging specificity.
    final substantive = userTexts.where((t) {
      final clean = t.replaceAll(RegExp(r'[^\w\s]'), '').trim();
      if (clean.length < 6) return false;
      if (_trivalGreetingRe.hasMatch(clean)) return false;
      return true;
    }).toList();

    if (substantive.isEmpty) {
      return (title: neutral, isSpecific: false);
    }

    final matchedLabels = <String>[];
    final joinedSubstantive = substantive.join(' ');
    for (final (pattern, label) in _topicPatterns) {
      if (pattern.hasMatch(joinedSubstantive) && !matchedLabels.contains(label)) {
        matchedLabels.add(label);
        if (matchedLabels.length == 2) break;
      }
    }

    if (matchedLabels.isNotEmpty) {
      return (title: matchedLabels.join(' & '), isSpecific: true);
    }

    return (title: neutral, isSpecific: false);
  }

  /// Groups messages by local calendar day, newest day first. Multiple visits
  /// on the same local day merge into one entry; midnight-spanning sessions
  /// split cleanly across calendar days.
  static List<ChatDayThread> groupByLocalDay(
    List<Map<String, dynamic>> raw, {
    DateTime? nowOverride,
    bool genuineOnly = true,
  }) {
    final normalized = migrateAndNormalize(raw, nowOverride: nowOverride);
    if (normalized.isEmpty) return const [];

    final turnDays = _turnDays(normalized);
    final byDay = <String, List<Map<String, dynamic>>>{};
    for (final msg in normalized) {
      final dt =
          _parseLocalTime(msg['time'], fallback: CycleEngine.currentNow());
      final dk = turnDays[msg['turnId']] ?? localDayKey(dt);
      byDay.putIfAbsent(dk, () => []).add(msg);
    }

    final threads = <ChatDayThread>[];
    for (final entry in byDay.entries) {
      final msgs = entry.value;
      final userCount = msgs.where(isGenuineUserMessage).length;
      if (genuineOnly && userCount == 0) continue;

      final firstDt = _parseLocalTime(msgs.first['time'], fallback: CycleEngine.currentNow());
      final lastDt = _parseLocalTime(msgs.last['time'], fallback: CycleEngine.currentNow());
      final localDay = _localDateOnly(firstDt);
      final topic = buildTopicTitle(msgs, localDay, nowOverride: nowOverride);

      threads.add(
        ChatDayThread(
          dayKey: entry.key,
          localDate: localDay,
          dateLabel: formatDayLabel(localDay, nowOverride: nowOverride),
          topicTitle: topic.title,
          hasSpecificTopic: topic.isSpecific,
          messages: msgs,
          lastActivityLocal: lastDt,
          userTurnCount: userCount,
        ),
      );
    }

    threads.sort((a, b) => b.dayKey.compareTo(a.dayKey));
    return threads;
  }

  /// Returns a unified resume preview ONLY when at least one genuine user
  /// exchange exists; returns null for empty, loading, or greeting-only lists.
  static ChatResumePreview? getResumablePreview(
    List<Map<String, dynamic>> raw, {
    DateTime? nowOverride,
  }) {
    final threads = groupByLocalDay(
      raw,
      nowOverride: nowOverride,
      genuineOnly: true,
    );
    if (threads.isEmpty) return null;

    final latest = threads.first;
    String snippet = '';
    DateTime? lastTime;
    for (int i = latest.messages.length - 1; i >= 0; i--) {
      final msg = latest.messages[i];
      if (msg['deliveryState'] == 'sending') continue;
      final cleaned = stripMessageTags(msg['text']?.toString() ?? '');
      if (cleaned.isNotEmpty) {
        snippet = cleaned;
        lastTime = _parseLocalTime(msg['time'], fallback: latest.lastActivityLocal);
        break;
      }
    }

    if (snippet.isEmpty) return null;

    return ChatResumePreview(
      dayKey: latest.dayKey,
      dateLabel: latest.dateLabel,
      topicTitle: latest.displayTitle,
      snippet: snippet,
      lastTime: lastTime ?? latest.lastActivityLocal,
    );
  }
}
