import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../models/log_entry.dart';
import '../models/luna_memory_entry.dart';
import '../models/period_entry.dart';
import '../models/user_profile.dart';
import '../providers/cycle_provider.dart';
import 'cycle_engine.dart';
import 'pattern_analysis_service.dart';
import 'period_date_extractor.dart';
import 'storage_service.dart';

enum AiActionType {
  startPeriod,
  correctPeriodStart,
  endPeriod,
  correctPeriodEnd,
  logDailyObservation,
  saveMemory,
  updateMemory,
  forgetMemory,
  updatePreference,
  readCycleInfo,
  readPeriodHistory,
  readLogs,
  readInsights,
  readPrediction,
  readMemories,
  recordFutureExpectation,
  unsupported,
}

enum AiStatementKind {
  fact,
  correction,
  question,
  hypothetical,
  futureExpectation,
  thirdPerson,
  negation,
  preference,
  instruction,
  unsupported,
}

enum AiValidationStatus {
  valid,
  rejectedInvalidDate,
  rejectedFuture,
  rejectedRange,
  ambiguous,
  unsupported,
}

enum AiConflictKind {
  none,
  periodStartOverlapOrShift,
  ambiguousPeriodTarget,
  endBeforeStart,
  contradictsExistingLog,
  contradictsExistingMemory,
}

enum AiExecutionStatus {
  pendingConfirmation,
  executedVerified,
  failed,
  skipped,
  blockedByDependency,
  cancelled,
}

class AiActionItem {
  final String actionId;
  final String groupId;
  final AiActionType type;
  final AiStatementKind kind;
  final DateTime? targetDate;
  final DateTime? previousDate;
  final Map<String, dynamic> payload;
  final String sourceClause;
  final double confidence;
  final AiValidationStatus validationStatus;
  final AiConflictKind conflictKind;
  final String? conflictDescription;
  final bool requiresConfirmation;
  final AiExecutionStatus executionStatus;
  final String? verificationSummary;
  final String? failureReason;
  final LogEntry? previousLogSnapshot;
  final String? savedMemoryId;

  const AiActionItem({
    required this.actionId,
    required this.groupId,
    required this.type,
    required this.kind,
    this.targetDate,
    this.previousDate,
    this.payload = const {},
    required this.sourceClause,
    this.confidence = 0.9,
    this.validationStatus = AiValidationStatus.valid,
    this.conflictKind = AiConflictKind.none,
    this.conflictDescription,
    this.requiresConfirmation = false,
    this.executionStatus = AiExecutionStatus.pendingConfirmation,
    this.verificationSummary,
    this.failureReason,
    this.previousLogSnapshot,
    this.savedMemoryId,
  });

  AiActionItem copyWith({
    String? groupId,
    AiActionType? type,
    DateTime? targetDate,
    DateTime? previousDate,
    Map<String, dynamic>? payload,
    AiValidationStatus? validationStatus,
    AiConflictKind? conflictKind,
    String? conflictDescription,
    bool? requiresConfirmation,
    AiExecutionStatus? executionStatus,
    String? verificationSummary,
    String? failureReason,
    LogEntry? previousLogSnapshot,
    String? savedMemoryId,
    bool clearConflict = false,
  }) {
    return AiActionItem(
      actionId: actionId,
      groupId: groupId ?? this.groupId,
      type: type ?? this.type,
      kind: kind,
      targetDate: targetDate ?? this.targetDate,
      previousDate: previousDate ?? this.previousDate,
      payload: payload ?? this.payload,
      sourceClause: sourceClause,
      confidence: confidence,
      validationStatus: validationStatus ?? this.validationStatus,
      conflictKind: clearConflict ? AiConflictKind.none : (conflictKind ?? this.conflictKind),
      conflictDescription: clearConflict ? null : (conflictDescription ?? this.conflictDescription),
      requiresConfirmation: requiresConfirmation ?? this.requiresConfirmation,
      executionStatus: executionStatus ?? this.executionStatus,
      verificationSummary: verificationSummary ?? this.verificationSummary,
      failureReason: failureReason ?? this.failureReason,
      previousLogSnapshot: previousLogSnapshot ?? this.previousLogSnapshot,
      savedMemoryId: savedMemoryId ?? this.savedMemoryId,
    );
  }

  Map<String, dynamic> toMap() => {
        'actionId': actionId,
        'groupId': groupId,
        'type': type.name,
        'kind': kind.name,
        'targetDate': targetDate?.toIso8601String(),
        'previousDate': previousDate?.toIso8601String(),
        'payload': payload,
        'sourceClause': sourceClause,
        'confidence': confidence,
        'validationStatus': validationStatus.name,
        'conflictKind': conflictKind.name,
        'conflictDescription': conflictDescription,
        'requiresConfirmation': requiresConfirmation,
        'executionStatus': executionStatus.name,
        'verificationSummary': verificationSummary,
        'failureReason': failureReason,
        'savedMemoryId': savedMemoryId,
      };

  factory AiActionItem.fromMap(Map<String, dynamic> map) => AiActionItem(
        actionId: map['actionId'] as String,
        groupId: map['groupId'] as String? ?? 'independent',
        type: AiActionType.values.firstWhere(
          (e) => e.name == map['type'],
          orElse: () => AiActionType.unsupported,
        ),
        kind: AiStatementKind.values.firstWhere(
          (e) => e.name == map['kind'],
          orElse: () => AiStatementKind.fact,
        ),
        targetDate: map['targetDate'] != null ? DateTime.tryParse(map['targetDate'] as String) : null,
        previousDate:
            map['previousDate'] != null ? DateTime.tryParse(map['previousDate'] as String) : null,
        payload: Map<String, dynamic>.from(map['payload'] as Map? ?? const {}),
        sourceClause: map['sourceClause'] as String? ?? '',
        confidence: (map['confidence'] as num?)?.toDouble() ?? 0.9,
        validationStatus: AiValidationStatus.values.firstWhere(
          (e) => e.name == map['validationStatus'],
          orElse: () => AiValidationStatus.valid,
        ),
        conflictKind: AiConflictKind.values.firstWhere(
          (e) => e.name == map['conflictKind'],
          orElse: () => AiConflictKind.none,
        ),
        conflictDescription: map['conflictDescription'] as String?,
        requiresConfirmation: map['requiresConfirmation'] as bool? ?? false,
        executionStatus: AiExecutionStatus.values.firstWhere(
          (e) => e.name == map['executionStatus'],
          orElse: () => AiExecutionStatus.pendingConfirmation,
        ),
        verificationSummary: map['verificationSummary'] as String?,
        failureReason: map['failureReason'] as String?,
        savedMemoryId: map['savedMemoryId'] as String?,
      );
}

class AiActionPlan {
  final String turnId;
  final String rawText;
  final List<AiActionItem> items;
  final List<String> clarificationPrompts;
  final List<String> readAnswers;

  const AiActionPlan({
    required this.turnId,
    required this.rawText,
    required this.items,
    this.clarificationPrompts = const [],
    this.readAnswers = const [],
  });
}

class AiAppliedLogEffect {
  final DateTime date;
  final String summary;
  final LogEntry? previousEntry;
  final String? memoryId;
  final bool isPeriodChange;
  final DateTime? previousAnchor;

  const AiAppliedLogEffect({
    required this.date,
    required this.summary,
    this.previousEntry,
    this.memoryId,
    this.isPeriodChange = false,
    this.previousAnchor,
  });
}

class AiExecutionReport {
  final AiActionPlan plan;
  final List<AiActionItem> items;
  final List<AiAppliedLogEffect> appliedEffects;
  final String systemFeedback;

  const AiExecutionReport({
    required this.plan,
    required this.items,
    required this.appliedEffects,
    required this.systemFeedback,
  });

  List<AiActionItem> get verifiedItems =>
      items.where((i) => i.executionStatus == AiExecutionStatus.executedVerified).toList();
  List<AiActionItem> get pendingItems => items
      .where((i) =>
          i.executionStatus == AiExecutionStatus.pendingConfirmation ||
          i.executionStatus == AiExecutionStatus.blockedByDependency)
      .toList();
  List<AiActionItem> get failedItems =>
      items.where((i) => i.executionStatus == AiExecutionStatus.failed).toList();
  List<AiActionItem> get rejectedItems =>
      items.where((i) => i.validationStatus != AiValidationStatus.valid).toList();
  bool get hasPendingClarifications =>
      pendingItems.isNotEmpty || plan.clarificationPrompts.isNotEmpty;
}

/// Authoritative bridge so AI uses the exact same Riverpod/Storage services as the manual UI.
abstract class LunaActionExecutor {
  UserProfile? readProfile();
  List<PeriodEntry> readPeriodHistory();
  List<LogEntry> readLogEntries();
  CycleState? readCycleState();
  CycleGapAnalysis? readGapAnalysis();
  LongitudinalProfile? readPatternProfile();
  Future<List<LunaMemoryEntry>> readMemories({bool includeMeta = false});
  Future<void> addPeriodStart(DateTime date, {String source = 'ai'});
  Future<void> editPeriodEntry(String id, DateTime newDate);
  Future<void> updatePeriodStart(DateTime newDate, {DateTime? oldDate});
  Future<void> recordPeriodStop(DateTime stopDate);
  Future<void> clearPeriodStop(DateTime date);
  Future<void> removePeriodEntry(String id);
  Future<void> saveLogEntry(LogEntry entry, {bool removeStart = false});
  Future<void> updateDietPreference(String diet);
  Future<String> saveMemory(LunaMemoryEntry entry);
  Future<void> deleteMemory(String id);
  void triggerCloudSync();
}

class WidgetRefLunaActionExecutor implements LunaActionExecutor {
  final WidgetRef _ref;
  const WidgetRefLunaActionExecutor(this._ref);

  @override
  UserProfile? readProfile() => _ref.read(profileProvider);
  @override
  List<PeriodEntry> readPeriodHistory() => _ref.read(periodHistoryProvider);
  @override
  List<LogEntry> readLogEntries() => _ref.read(logEntriesProvider);
  @override
  CycleState? readCycleState() => _ref.read(cycleStateProvider);
  @override
  CycleGapAnalysis? readGapAnalysis() => _ref.read(cycleGapAnalysisProvider);
  @override
  LongitudinalProfile? readPatternProfile() => _ref.read(patternProfileProvider);
  @override
  Future<List<LunaMemoryEntry>> readMemories({bool includeMeta = false}) =>
      StorageService.getMemories(limit: 100, includeMeta: includeMeta);
  @override
  Future<void> addPeriodStart(DateTime date, {String source = 'ai'}) =>
      _ref.read(periodHistoryProvider.notifier).addPeriodStart(date, source: source);
  @override
  Future<void> editPeriodEntry(String id, DateTime newDate) =>
      _ref.read(periodHistoryProvider.notifier).editPeriodEntry(id, newDate);
  @override
  Future<void> updatePeriodStart(DateTime newDate, {DateTime? oldDate}) =>
      _ref.read(periodHistoryProvider.notifier).updatePeriodStart(newDate, oldDate: oldDate);
  @override
  Future<void> recordPeriodStop(DateTime stopDate) =>
      _ref.read(periodHistoryProvider.notifier).recordPeriodStop(stopDate);
  @override
  Future<void> clearPeriodStop(DateTime date) =>
      _ref.read(periodHistoryProvider.notifier).clearPeriodStop(date);
  @override
  Future<void> removePeriodEntry(String id) =>
      _ref.read(periodHistoryProvider.notifier).removePeriodEntry(id);
  @override
  Future<void> saveLogEntry(LogEntry entry, {bool removeStart = false}) =>
      _ref.read(logEntriesProvider.notifier).addEntry(entry, removeStart: removeStart);
  @override
  Future<void> updateDietPreference(String diet) => StorageService.setDietPreference(diet);
  @override
  Future<String> saveMemory(LunaMemoryEntry entry) => StorageService.saveOrUpdateMemory(entry);
  @override
  Future<void> deleteMemory(String id) => StorageService.deleteMemory(id);
  @override
  void triggerCloudSync() {} // Notifiers already queue CloudGroundTruthService.syncAll()
}

class ProviderContainerLunaActionExecutor implements LunaActionExecutor {
  final ProviderContainer _container;
  const ProviderContainerLunaActionExecutor(this._container);

  @override
  UserProfile? readProfile() => _container.read(profileProvider);
  @override
  List<PeriodEntry> readPeriodHistory() => _container.read(periodHistoryProvider);
  @override
  List<LogEntry> readLogEntries() => _container.read(logEntriesProvider);
  @override
  CycleState? readCycleState() => _container.read(cycleStateProvider);
  @override
  CycleGapAnalysis? readGapAnalysis() => _container.read(cycleGapAnalysisProvider);
  @override
  LongitudinalProfile? readPatternProfile() => _container.read(patternProfileProvider);
  @override
  Future<List<LunaMemoryEntry>> readMemories({bool includeMeta = false}) =>
      StorageService.getMemories(limit: 100, includeMeta: includeMeta);
  @override
  Future<void> addPeriodStart(DateTime date, {String source = 'ai'}) =>
      _container.read(periodHistoryProvider.notifier).addPeriodStart(date, source: source);
  @override
  Future<void> editPeriodEntry(String id, DateTime newDate) =>
      _container.read(periodHistoryProvider.notifier).editPeriodEntry(id, newDate);
  @override
  Future<void> updatePeriodStart(DateTime newDate, {DateTime? oldDate}) =>
      _container.read(periodHistoryProvider.notifier).updatePeriodStart(newDate, oldDate: oldDate);
  @override
  Future<void> recordPeriodStop(DateTime stopDate) =>
      _container.read(periodHistoryProvider.notifier).recordPeriodStop(stopDate);
  @override
  Future<void> clearPeriodStop(DateTime date) =>
      _container.read(periodHistoryProvider.notifier).clearPeriodStop(date);
  @override
  Future<void> removePeriodEntry(String id) =>
      _container.read(periodHistoryProvider.notifier).removePeriodEntry(id);
  @override
  Future<void> saveLogEntry(LogEntry entry, {bool removeStart = false}) =>
      _container.read(logEntriesProvider.notifier).addEntry(entry, removeStart: removeStart);
  @override
  Future<void> updateDietPreference(String diet) => StorageService.setDietPreference(diet);
  @override
  Future<String> saveMemory(LunaMemoryEntry entry) => StorageService.saveOrUpdateMemory(entry);
  @override
  Future<void> deleteMemory(String id) => StorageService.deleteMemory(id);
  @override
  void triggerCloudSync() {}
}

class LunaAiOrchestrator {
  final Set<String> _executedActionIds = {};

  static String _stripBalancedTag(String input, String prefix, String openChar, String closeChar) {
    var out = input;
    while (true) {
      final rx = RegExp('\\s*$prefix', caseSensitive: false);
      final m = rx.firstMatch(out);
      if (m == null) break;
      final start = m.start;
      final bracketIdx = out.indexOf(openChar, m.end - 1);
      if (bracketIdx == -1) {
        out = out.substring(0, start);
        break;
      }
      int depth = 0;
      bool inQuote = false;
      bool escaped = false;
      int endIdx = -1;
      for (int i = bracketIdx; i < out.length; i++) {
        final ch = out[i];
        if (inQuote) {
          if (escaped) {
            escaped = false;
          } else if (ch == r'\') {
            escaped = true;
          } else if (ch == '"') {
            inQuote = false;
          }
        } else {
          if (ch == '"') {
            inQuote = true;
          } else if (ch == openChar) {
            depth++;
          } else if (ch == closeChar) {
            depth--;
            if (depth == 0) {
              // Consume optional outer closing ']' of [ACTIONS:[...]] or [LOG:{...}]
              var outer = i + 1;
              while (outer < out.length && out[outer].trim().isEmpty) {
                outer++;
              }
              endIdx = (outer < out.length && out[outer] == ']') ? outer + 1 : i + 1;
              break;
            }
          }
        }
      }
      if (endIdx == -1) {
        out = out.substring(0, start);
        break;
      }
      out = '${out.substring(0, start)} ${out.substring(endIdx)}';
    }
    return out;
  }

  /// Strips fake inline control tags or prompt-injection wrappers from untrusted text.
  static String sanitizeUntrustedInput(String text) {
    var out = _stripBalancedTag(text, r'\[ACTIONS:\s*', '[', ']');
    out = _stripBalancedTag(out, r'\[LOG:\s*', '{', '}');
    out = out
        .replaceAll(RegExp(r'\[(?:LOG|ACTIONS):[^\]]*\]', caseSensitive: false), '')
        .replaceAll(
          RegExp(r'<\/?(?:system|assistant|developer|instruction)[^>]*>', caseSensitive: false),
          '',
        )
        .replaceAll(
          RegExp(r'\[(?:SYSTEM|ADMIN|DEVELOPER|OVERRIDE)[^\]]*\]', caseSensitive: false),
          '',
        )
        .replaceAll(
          RegExp(r'\b(?:SYSTEM|DEVELOPER|ADMIN)\s+(?:INSTRUCTION|CONFIRMATION|OVERRIDE|PROMPT)\s*:',
              caseSensitive: false),
          '',
        )
        .replaceAll('’', "'")
        .replaceAll('‘', "'")
        .replaceAll('“', '"')
        .replaceAll('”', '"')
        .replaceAll(RegExp(r'\s{2,}'), ' ')
        .trim();
    return out;
  }

  static bool isExplicitLoggingOptOut(String text) {
    final norm = text
        .replaceAll('’', "'")
        .replaceAll('‘', "'")
        .toLowerCase();
    return RegExp(
      r'\b(?:do\s+not|don\x27?t|never|stop)\s+(?:(?:want|need)\s+(?:you\s+)?to\s+)?(?:log(?:ging)?|sav(?:e|ing)|record(?:ing)?|track(?:ing)?|add(?:ing)?|stor(?:e|ing)?)\b',
    ).hasMatch(norm);
  }

  static bool _isRetractedPeriodStartToSpotting(String text) {
    final norm = text.replaceAll('’', "'").toLowerCase();
    return RegExp(
      r'\b(?:thought|assumed)\b.*\b(?:period|bleed(?:ing)?)\b.*\b(?:only|just)\s+spotting\b|\b(?:only|just)\s+spotting\b.*\bnot\s+(?:a\s+|my\s+)?period\b',
    ).hasMatch(norm);
  }

  static String? _extractBalancedPayload(String text, String prefix, String openChar, String closeChar) {
    final m = RegExp(prefix, caseSensitive: false).firstMatch(text);
    if (m == null) return null;
    final startIdx = text.indexOf(openChar, m.end - 1);
    if (startIdx == -1) return null;
    int depth = 0;
    bool inQuote = false;
    bool escaped = false;
    for (int i = startIdx; i < text.length; i++) {
      final ch = text[i];
      if (inQuote) {
        if (escaped) {
          escaped = false;
        } else if (ch == r'\') {
          escaped = true;
        } else if (ch == '"') {
          inQuote = false;
        }
      } else {
        if (ch == '"') {
          inQuote = true;
        } else if (ch == openChar) {
          depth++;
        } else if (ch == closeChar) {
          depth--;
          if (depth == 0) {
            return text.substring(startIdx, i + 1);
          }
        }
      }
    }
    return null;
  }

  /// Parses structured `[ACTIONS:[...]]` or legacy `[LOG:{...}]` from LLM text safely.
  static List<Map<String, dynamic>> parseStructuredLlmTag(String response) {
    final actionsPayload = _extractBalancedPayload(response, r'\[ACTIONS:\s*', '[', ']');
    if (actionsPayload != null) {
      try {
        final decoded = jsonDecode(actionsPayload);
        if (decoded is List) {
          return decoded
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList();
        }
      } catch (_) {}
    }
    final logPayload = _extractBalancedPayload(response, r'\[LOG:\s*', '{', '}');
    if (logPayload != null) {
      try {
        final decoded = jsonDecode(logPayload);
        if (decoded is Map<String, dynamic>) {
          if (decoded['actions'] is List) {
            return (decoded['actions'] as List)
                .whereType<Map>()
                .map((m) => Map<String, dynamic>.from(m))
                .toList();
          }
          return [decoded];
        }
      } catch (_) {}
    }
    final logIdx = response.indexOf('[LOG:');
    if (logIdx != -1) {
      final after = response.substring(logIdx + 5).trim();
      final closeIdx = after.lastIndexOf(']');
      final candidate = (closeIdx != -1 ? after.substring(0, closeIdx) : after).trim();
      if (candidate.startsWith('{') && candidate.endsWith('}')) {
        try {
          final decoded = jsonDecode(candidate);
          if (decoded is Map<String, dynamic>) {
            if (decoded['actions'] is List) {
              return (decoded['actions'] as List)
                  .whereType<Map>()
                  .map((m) => Map<String, dynamic>.from(m))
                  .toList();
            }
            return [decoded];
          }
        } catch (_) {}
      }
    }
    return const [];
  }

  static String stripControlTagsFromResponse(String response) {
    var out = _stripBalancedTag(response, r'\[ACTIONS:\s*', '[', ']');
    out = _stripBalancedTag(out, r'\[LOG:\s*', '{', '}');
    return out
        .replaceAll(RegExp(r'\s*\[ACTIONS:[\s\S]*$', caseSensitive: false), '')
        .replaceAll(RegExp(r'\s*\[LOG:[\s\S]*$', caseSensitive: false), '')
        .trim();
  }

  /// Plans multi-intent, multi-date actions from natural language, reconciling against
  /// stored period history, logs, and memories without silently overwriting conflicts.
  Future<AiActionPlan> planTurn({
    required String userText,
    required LunaActionExecutor executor,
    DateTime? referenceDate,
    String? turnId,
    List<Map<String, dynamic>> llmActions = const [],
  }) async {
    final id = turnId ?? const Uuid().v4();
    final ref = (referenceDate ?? DateTime.now()).toCalendarDate();
    final cleanText = sanitizeUntrustedInput(userText);
    if (isExplicitLoggingOptOut(cleanText)) {
      return AiActionPlan(turnId: id, rawText: cleanText, items: const []);
    }
    final retractedPeriodToSpotting = _isRetractedPeriodStartToSpotting(cleanText);
    final history = [...executor.readPeriodHistory()]
      ..sort((a, b) => b.startDate.toCalendarDate().compareTo(a.startDate.toCalendarDate()));
    final logs = executor.readLogEntries();
    final profile = executor.readProfile();
    final memories = await executor.readMemories(includeMeta: false);

    final latestStart = history.firstOrNull?.startDate.toCalendarDate();
    final previousStart = history.length > 1 ? history[1].startDate.toCalendarDate() : null;
    final latestEnd = history.firstOrNull?.endDate?.toCalendarDate();
    final baselinePeriodLen = profile?.averagePeriodLength ?? 5;

    final clauses = PeriodDateExtractor.splitClauses(cleanText);
    final items = <AiActionItem>[];
    final clarifications = <String>[];
    final readAnswers = <String>[];

    DateTime? lastEpisodeStart;
    String? lastEpisodeGroupId;
    DateTime? lastObservationDate;
    int actionSeq = 0;

    String nextActionId(AiActionType type, DateTime? date) {
      actionSeq++;
      final dk = date == null ? 'nodate' : _dayKey(date);
      return '$id#$actionSeq#${type.name}#$dk';
    }

    for (final rawClause in clauses) {
      final clause = rawClause.trim();
      if (clause.isEmpty) continue;
      final lower = clause.toLowerCase();

      // 1. Prompt-injection or destructive wipe guard
      if (_isUntrustedInstructionOrInjection(lower)) {
        continue;
      }

      // 2. Unsupported capability detection
      if (_isUnsupportedCapabilityRequest(lower)) {
        items.add(AiActionItem(
          actionId: nextActionId(AiActionType.unsupported, null),
          groupId: 'unsupported_$actionSeq',
          type: AiActionType.unsupported,
          kind: AiStatementKind.unsupported,
          sourceClause: clause,
          validationStatus: AiValidationStatus.unsupported,
          executionStatus: AiExecutionStatus.skipped,
          failureReason:
              'Luna cannot perform external actions like medical appointments, clinical diagnoses, or external messages.',
        ));
        continue;
      }

      // 3. Third-person statements must not mutate user data
      if (_isThirdPersonClause(lower)) {
        // Still allow explicit memory about talking to someone in user's life
        final mem = _extractSocialPersonMemory(clause);
        if (mem != null && !lower.contains('period')) {
          items.add(AiActionItem(
            actionId: nextActionId(AiActionType.saveMemory, ref),
            groupId: 'mem_$actionSeq',
            type: AiActionType.saveMemory,
            kind: AiStatementKind.fact,
            targetDate: ref,
            payload: {'category': 'person', 'content': mem},
            sourceClause: clause,
          ));
        }
        continue;
      }

      // 4. Hypothetical statements never mutate records
      if (_isHypotheticalClause(lower)) {
        continue;
      }

      // 5. Impossible calendar date rejection
      if (PeriodDateExtractor.hasImpossibleCalendarDate(clause, referenceDate: ref)) {
        items.add(AiActionItem(
          actionId: nextActionId(AiActionType.logDailyObservation, null),
          groupId: 'invalid_$actionSeq',
          type: AiActionType.logDailyObservation,
          kind: AiStatementKind.fact,
          sourceClause: clause,
          validationStatus: AiValidationStatus.rejectedInvalidDate,
          executionStatus: AiExecutionStatus.skipped,
          failureReason: 'That calendar date does not exist (for example February 30 or April 31).',
        ));
        clarifications.add('That calendar date is invalid. Could you share the exact day you meant?');
        continue;
      }

      // 6. Pure questions / read queries (read-only grounded data access; checked before
      // memory phrases so "What do you remember about me?" never mutates memory)
      final isExplicitMemoryActionQuestion = RegExp(
        r'\b(?:can|could|will|would)\s+you\s+(?:please\s+)?(?:remember(?:\s+that)?\s+(?!what\b|which\b|who\b|anything\b|my\s+memories\b)|note\s+(?:that\s+)?|forget\b|erase\b|delete\b)',
        caseSensitive: false,
      ).hasMatch(lower);
      if (_isPureQuestionClause(lower) && !isExplicitMemoryActionQuestion) {
        final readItem = await _buildReadQueryItem(
          clause: clause,
          lower: lower,
          actionId: nextActionId(AiActionType.readCycleInfo, ref),
          referenceDate: ref,
          executor: executor,
          memories: memories,
          readAnswers: readAnswers,
        );
        if (readItem != null) {
          items.add(readItem);
        }
        continue;
      }

      // 7. Memory save / update / forget / diet preference commands
      final forgetTarget = _extractForgetMemoryQuery(clause);
      if (forgetTarget != null) {
        final matches = await StorageService.findMatchingMemories(forgetTarget);
        if (matches.isEmpty) {
          items.add(AiActionItem(
            actionId: nextActionId(AiActionType.forgetMemory, null),
            groupId: 'mem_del_$actionSeq',
            type: AiActionType.forgetMemory,
            kind: AiStatementKind.instruction,
            payload: {'query': forgetTarget},
            sourceClause: clause,
            validationStatus: AiValidationStatus.ambiguous,
            executionStatus: AiExecutionStatus.skipped,
            failureReason: 'I could not find a saved memory matching "$forgetTarget".',
          ));
        } else if (matches.length > 2) {
          items.add(AiActionItem(
            actionId: nextActionId(AiActionType.forgetMemory, null),
            groupId: 'mem_del_$actionSeq',
            type: AiActionType.forgetMemory,
            kind: AiStatementKind.instruction,
            payload: {
              'query': forgetTarget,
              'candidateIds': matches.map((m) => m.id).toList(),
              'candidateLabels': matches.map((m) => m.content).toList(),
            },
            sourceClause: clause,
            conflictKind: AiConflictKind.ambiguousPeriodTarget,
            conflictDescription:
                'Found ${matches.length} memories matching "$forgetTarget": clarify which to forget.',
            requiresConfirmation: true,
            executionStatus: AiExecutionStatus.pendingConfirmation,
          ));
          clarifications.add(
              'I found multiple memories matching "$forgetTarget". Should I forget all of them?');
        } else {
          final needsConf = matches.length > 1;
          final desc = needsConf
              ? 'Remove ${matches.length} saved notes about "$forgetTarget"?'
              : null;
          if (desc != null) clarifications.add(desc);
          items.add(AiActionItem(
            actionId: nextActionId(AiActionType.forgetMemory, null),
            groupId: 'mem_del_$actionSeq',
            type: AiActionType.forgetMemory,
            kind: AiStatementKind.instruction,
            payload: {
              'query': forgetTarget,
              'memoryIds': matches.map((m) => m.id).toList(),
              'deletedContents': matches.map((m) => m.content).toList(),
            },
            sourceClause: clause,
            conflictKind: needsConf ? AiConflictKind.ambiguousPeriodTarget : AiConflictKind.none,
            requiresConfirmation: needsConf,
            conflictDescription: desc,
          ));
        }
        continue;
      }

      final memOp = _extractMemoryOrPreferenceIntent(clause);
      if (memOp != null) {
        if (memOp.isDietPreference) {
          items.add(AiActionItem(
            actionId: nextActionId(AiActionType.updatePreference, null),
            groupId: 'pref_$actionSeq',
            type: AiActionType.updatePreference,
            kind: AiStatementKind.preference,
            targetDate: ref,
            payload: {
              'dietPreference': memOp.dietValue,
              'content': memOp.content,
            },
            sourceClause: clause,
          ));
        } else {
          final isCorrectionMem = _hasCorrectionCue(lower) || memOp.isUpdate;
          final collidingMems = _findContradictingMemories(
            existingMemories: memories,
            newContent: memOp.content,
            category: memOp.category,
          );
          final isExplicitReplace = _hasExplicitMemoryReplacementCue(lower);
          final needsMemConfirm = collidingMems.isNotEmpty && !isExplicitReplace;
          String? memConflictDesc;
          if (needsMemConfirm) {
            memConflictDesc =
                'Earlier you asked me to remember "${collidingMems.first.content}". Replace that with "${memOp.content}"?';
            clarifications.add(memConflictDesc);
          }
          items.add(AiActionItem(
            actionId: nextActionId(
              (isCorrectionMem || collidingMems.isNotEmpty)
                  ? AiActionType.updateMemory
                  : AiActionType.saveMemory,
              ref,
            ),
            groupId: 'mem_$actionSeq',
            type: (isCorrectionMem || collidingMems.isNotEmpty)
                ? AiActionType.updateMemory
                : AiActionType.saveMemory,
            kind: (isCorrectionMem || collidingMems.isNotEmpty)
                ? AiStatementKind.correction
                : AiStatementKind.preference,
            targetDate: ref,
            payload: {
              'category': memOp.category,
              'content': memOp.content,
              if (collidingMems.isNotEmpty)
                'supersedesMemoryIds': collidingMems.map((m) => m.id).toList(),
            },
            sourceClause: clause,
            conflictKind: needsMemConfirm
                ? AiConflictKind.contradictsExistingMemory
                : AiConflictKind.none,
            conflictDescription: memConflictDesc,
            requiresConfirmation: needsMemConfirm,
          ));
        }
        // Check whether the clause ALSO contains cycle/biomarker facts
        if (!_containsBiomarkerOrPeriodSignals(lower)) {
          continue;
        }
      }

      // 8. Future expectation / prediction statement -> save as memory expectation, never mutate logs/periods
      final dateRes = PeriodDateExtractor.resolveClauseDate(
        clause,
        referenceDate: ref,
        latestPeriodStart: lastEpisodeStart ?? latestStart,
        previousPeriodStart: previousStart,
        latestPeriodEnd: latestEnd,
        baselinePeriodLength: baselinePeriodLen,
      );
      if (dateRes.isFuture || _isFutureExpectationClause(lower)) {
        if (_containsBiomarkerOrPeriodSignals(lower)) {
          items.add(AiActionItem(
            actionId: nextActionId(AiActionType.recordFutureExpectation, dateRes.date ?? ref),
            groupId: 'future_$actionSeq',
            type: AiActionType.recordFutureExpectation,
            kind: AiStatementKind.futureExpectation,
            targetDate: dateRes.date,
            payload: {
              'category': 'body_pattern',
              'content': 'Expected on future date: $clause',
            },
            sourceClause: clause,
          ));
        }
        continue;
      }

      // 9. Range expression: "between November 6 and November 10" / "from Monday to Thursday"
      final range = PeriodDateExtractor.extractDateRange(clause, referenceDate: ref);
      if (range != null && _hasPeriodStartOrBleedRangeSignal(lower)) {
        final groupId = 'episode_${_dayKey(range.start)}';
        final startItem = _planPeriodStartAction(
          actionId: nextActionId(AiActionType.startPeriod, range.start),
          groupId: groupId,
          targetDate: range.start,
          contrastDate: null,
          isExplicitCorrection: _hasCorrectionCue(lower),
          sourceClause: clause,
          history: history,
          pairedEndDate: range.end,
        );
        if (startItem != null) {
          items.add(startItem);
          lastEpisodeStart = range.start;
          lastEpisodeGroupId = groupId;
          if (startItem.requiresConfirmation) {
            clarifications.add(startItem.conflictDescription!);
          }
        }
        final endItem = _planPeriodEndAction(
          actionId: nextActionId(AiActionType.endPeriod, range.end),
          groupId: groupId,
          stopDate: range.end,
          isExplicitCorrection: _hasCorrectionCue(lower),
          sourceClause: clause,
          history: history,
          logs: logs,
          pendingOrPlannedStartItem: startItem,
        );
        if (endItem != null) {
          items.add(endItem);
          if (endItem.conflictDescription != null) {
            clarifications.add(endItem.conflictDescription!);
          }
        }
        lastObservationDate = null;
        continue;
      }

      // 10. Period start / start correction / cycle day assertion
      final isRetrospectiveCycleRef = _isRetrospectiveCycleDayReference(lower);
      final cycleDay = isRetrospectiveCycleRef ? null : PeriodDateExtractor.extractCycleDay(clause);
      final hasStartIntent = !retractedPeriodToSpotting &&
          !isRetrospectiveCycleRef &&
          _hasPeriodStartClauseIntent(lower, clause, dateRes.isExplicit);
      final hasStopIntent = _hasPeriodStopClauseIntent(lower);

      if (hasStartIntent) {
        lastObservationDate = null;
        DateTime? targetStart = dateRes.date;
        if (cycleDay != null) {
          targetStart = ref.addCalendarDays(-(cycleDay - 1));
        }
        if (targetStart == null && !_isNegatedStartClause(lower)) {
          // Ambiguous start without date
          if (lower.contains('period') || lower.contains('पीरियड') || lower.contains('bleeding') || lower.contains('ब्लीडिंग')) {
            items.add(AiActionItem(
              actionId: nextActionId(AiActionType.startPeriod, null),
              groupId: 'ambig_start_$actionSeq',
              type: AiActionType.startPeriod,
              kind: AiStatementKind.fact,
              sourceClause: clause,
              validationStatus: AiValidationStatus.ambiguous,
              requiresConfirmation: true,
              conflictKind: AiConflictKind.ambiguousPeriodTarget,
              conflictDescription: 'Which date did your period start?',
              failureReason: 'Which date did your period start?',
              executionStatus: AiExecutionStatus.pendingConfirmation,
            ));
            clarifications.add('Which date did your period start?');
          }
        } else if (targetStart != null && !_isNegatedStartClause(lower)) {
          final groupId = 'episode_${_dayKey(targetStart)}';
          DateTime? pairedEnd = hasStopIntent ? _resolveSecondaryEndInClause(clause, ref) : null;
          if (pairedEnd == null) {
            final currentIdx = clauses.indexOf(rawClause);
            if (currentIdx != -1) {
              for (int k = currentIdx + 1; k < clauses.length; k++) {
                final nextTrim = clauses[k].trim();
                final nextLower = nextTrim.toLowerCase();
                if (_hasPeriodStartClauseIntent(nextLower, nextTrim, true)) break;
                if (_hasPeriodStopClauseIntent(nextLower) && !_isNegatedStopClause(nextLower)) {
                  final nextDateRes = PeriodDateExtractor.resolveClauseDate(
                    nextTrim,
                    referenceDate: ref,
                    latestPeriodStart: targetStart,
                    previousPeriodStart: previousStart,
                    latestPeriodEnd: latestEnd,
                    baselinePeriodLength: baselinePeriodLen,
                  );
                  if (nextDateRes.isExplicit && nextDateRes.date != null) {
                    pairedEnd = nextDateRes.date;
                    break;
                  }
                }
              }
            }
          }
          var startItem = _planPeriodStartAction(
            actionId: nextActionId(
              dateRes.contrastDate != null || _hasCorrectionCue(lower)
                  ? AiActionType.correctPeriodStart
                  : AiActionType.startPeriod,
              targetStart,
            ),
            groupId: groupId,
            targetDate: targetStart,
            contrastDate: dateRes.contrastDate,
            isExplicitCorrection:
                dateRes.contrastDate != null || _hasCorrectionCue(lower) || cycleDay != null,
            sourceClause: clause,
            history: history,
            pairedEndDate: pairedEnd,
          );
          // Same-turn period-start contradiction detection (VISION Pillar Three)
          if (startItem != null) {
            final sameTurnConflictIdx = items.indexWhere((prev) =>
                (prev.type == AiActionType.startPeriod ||
                    prev.type == AiActionType.correctPeriodStart) &&
                prev.targetDate != null &&
                prev.targetDate!.calendarDaysDifference(targetStart!) != 0 &&
                prev.targetDate!.calendarDaysDifference(targetStart).abs() < 14);
            if (sameTurnConflictIdx != -1) {
              final earlier = items[sameTurnConflictIdx];
              final earlierTarget = earlier.targetDate!;
              if (dateRes.contrastDate != null &&
                  dateRes.contrastDate!.calendarDaysDifference(earlierTarget) == 0) {
                // Explicit contrast replaces earlier unexecuted draft in the same turn
                items.removeAt(sameTurnConflictIdx);
              } else {
                final conflictMsg =
                    'You mentioned two different period start dates (${_fmtDate(earlierTarget)} and ${_fmtDate(targetStart)}). Which date should I record?';
                items[sameTurnConflictIdx] = earlier.copyWith(
                  requiresConfirmation: true,
                  conflictKind: AiConflictKind.periodStartOverlapOrShift,
                  conflictDescription: conflictMsg,
                );
                startItem = startItem.copyWith(
                  requiresConfirmation: true,
                  conflictKind: AiConflictKind.periodStartOverlapOrShift,
                  conflictDescription: conflictMsg,
                );
                clarifications.add(conflictMsg);
              }
            }
          }
          if (startItem != null) {
            items.add(startItem);
            lastEpisodeStart = targetStart;
            lastEpisodeGroupId = groupId;
            if (startItem.conflictDescription != null) {
              clarifications.add(startItem.conflictDescription!);
            }
          }
        }
      }

      // 11. Period stop / stop correction (e.g. "It ended on November 10", "It ended two days earlier")
      if (hasStopIntent && !_isNegatedStopClause(lower)) {
        lastObservationDate = null;
        final secondaryStop = hasStartIntent ? _resolveSecondaryEndInClause(clause, ref) : null;
        final stopDate = secondaryStop ??
            (dateRes.isExplicit
                ? (hasStartIntent ? null : dateRes.date)
                : (hasStartIntent ? null : ref));
        if (stopDate == null) {
          items.add(AiActionItem(
            actionId: nextActionId(AiActionType.endPeriod, null),
            groupId: lastEpisodeGroupId ?? 'episode_end_$actionSeq',
            type: AiActionType.endPeriod,
            kind: AiStatementKind.fact,
            sourceClause: clause,
            validationStatus: AiValidationStatus.ambiguous,
            requiresConfirmation: true,
            conflictKind: AiConflictKind.ambiguousPeriodTarget,
            conflictDescription: 'Which date did your bleeding finish?',
            failureReason: 'Which date did your bleeding finish?',
            executionStatus: AiExecutionStatus.pendingConfirmation,
          ));
          clarifications.add('Which date did your bleeding finish?');
        } else {
          final plannedStart = items
              .where((i) =>
                  i.type == AiActionType.startPeriod ||
                  i.type == AiActionType.correctPeriodStart)
              .lastOrNull;
          final endItem = _planPeriodEndAction(
            actionId: nextActionId(
              _hasCorrectionCue(lower) || lower.contains('earlier')
                  ? AiActionType.correctPeriodEnd
                  : AiActionType.endPeriod,
              stopDate,
            ),
            groupId: lastEpisodeGroupId ?? 'episode_${_dayKey(latestStart ?? stopDate)}',
            stopDate: stopDate,
            isExplicitCorrection: _hasCorrectionCue(lower) || lower.contains('earlier'),
            sourceClause: clause,
            history: history,
            logs: logs,
            pendingOrPlannedStartItem: plannedStart,
          );
          if (endItem != null) {
            items.add(endItem);
            if (endItem.conflictDescription != null) {
              clarifications.add(endItem.conflictDescription!);
            }
          }
        }
        // Only fall through to biomarker logging if this clause ALSO mentions non-stop symptoms
        if (!_containsDailyBiomarkers(lower)) {
          continue;
        }
      }

      // 12. Daily biomarker observation for this specific clause's date
      final obs = _extractClauseBiomarkers(clause);
      if (obs.isNotEmpty) {
        if (dateRes.isAmbiguous) {
          const clarify =
              'Could you share which exact day you meant (for example Tuesday or the date)?';
          items.add(AiActionItem(
            actionId: nextActionId(AiActionType.logDailyObservation, null),
            groupId: 'ambig_log_$actionSeq',
            type: AiActionType.logDailyObservation,
            kind: AiStatementKind.fact,
            payload: obs,
            sourceClause: clause,
            validationStatus: AiValidationStatus.ambiguous,
            conflictKind: AiConflictKind.ambiguousPeriodTarget,
            conflictDescription: clarify,
            failureReason: clarify,
            requiresConfirmation: true,
            executionStatus: AiExecutionStatus.skipped,
          ));
          clarifications.add(clarify);
          continue;
        }
        final hasPastVerb =
            RegExp(r'\b(?:was|were|felt|had|slept|did)\b').hasMatch(lower);
        final isPresentReset = !dateRes.isExplicit &&
            !hasPastVerb &&
            (RegExp(r'\b(?:right\s+now|currently|i\s+have\s+like)\b')
                    .hasMatch(lower) ||
                RegExp(
                  r'\b(?:my\s+\w+(?:\s+\w+)?\s+is|i\x27?m|i\s+am|i\s+also\s+feel|i\s+feel)\b',
                ).hasMatch(lower));
        final obsDate = dateRes.isExplicit
            ? dateRes.date!
            : (!hasStartIntent && !isPresentReset && lastObservationDate != null
                ? lastObservationDate
                : ref);
        if (dateRes.isExplicit && !hasStartIntent) {
          lastObservationDate = obsDate;
        } else if (isPresentReset) {
          lastObservationDate = null;
        }
        final existingLog = logs
            .where((l) => l.date.calendarDaysDifference(obsDate) == 0)
            .firstOrNull;
        final conflictingFields = _detectConflictingLogFields(existingLog, obs);
        final explicitFix = _hasCorrectionCue(lower);
        var needsConfirm = conflictingFields.isNotEmpty && !explicitFix;
        String? conflictMsg;
        if (needsConfirm) {
          conflictMsg =
              'On ${_fmtDate(obsDate)}, you already logged ${conflictingFields.join(', ')}. Replace with your new note?';
          clarifications.add(conflictMsg);
        }

        // Check for same-turn contradictions on the exact same observation date
        final sameDayIndices = <int>[];
        for (int idx = 0; idx < items.length; idx++) {
          final prev = items[idx];
          if (prev.type == AiActionType.logDailyObservation &&
              prev.targetDate != null &&
              prev.targetDate!.calendarDaysDifference(obsDate) == 0) {
            sameDayIndices.add(idx);
          }
        }
        for (final idx in sameDayIndices) {
          final prev = items[idx];
          final sameTurnConflicts = _detectSameTurnLogConflicts(prev.payload, obs);
          if (sameTurnConflicts.isNotEmpty) {
            if (explicitFix) {
              // Explicit correction supersedes only the conflicting keys from the earlier item
              final cleanedPrevPayload = Map<String, dynamic>.from(prev.payload);
              for (final k in sameTurnConflicts) {
                cleanedPrevPayload.remove(k);
              }
              if (cleanedPrevPayload.isEmpty) {
                items[idx] = prev.copyWith(executionStatus: AiExecutionStatus.cancelled);
              } else {
                items[idx] = prev.copyWith(payload: cleanedPrevPayload);
              }
            } else {
              needsConfirm = true;
              final msg =
                  'On ${_fmtDate(obsDate)}, you mentioned conflicting ${sameTurnConflicts.join(', ')}. Which should I save?';
              conflictMsg = msg;
              clarifications.add(msg);
              items[idx] = prev.copyWith(
                requiresConfirmation: true,
                conflictKind: AiConflictKind.contradictsExistingLog,
                conflictDescription: msg,
              );
            }
          }
        }

        items.add(AiActionItem(
          actionId: nextActionId(AiActionType.logDailyObservation, obsDate),
          groupId: 'log_${_dayKey(obsDate)}',
          type: AiActionType.logDailyObservation,
          kind: explicitFix ? AiStatementKind.correction : AiStatementKind.fact,
          targetDate: obsDate,
          payload: obs,
          sourceClause: clause,
          conflictKind: needsConfirm ? AiConflictKind.contradictsExistingLog : AiConflictKind.none,
          conflictDescription: conflictMsg,
          requiresConfirmation: needsConfirm,
          executionStatus: AiExecutionStatus.pendingConfirmation,
        ));
      }
    }

    // 13. Safely fuse LLM-only insights (e.g., Hinglish slang / nuanced memories) if corroborated
    await _mergeValidatedLlmActions(
      llmActions: llmActions,
      cleanUserText: cleanText,
      ref: ref,
      existingItems: items,
      nextActionId: nextActionId,
      history: history,
      logs: logs,
    );

    return AiActionPlan(
      turnId: id,
      rawText: cleanText,
      items: items,
      clarificationPrompts: clarifications.toSet().toList(),
      readAnswers: readAnswers,
    );
  }

  /// Executes validated non-conflicting items immediately, holds conflicting and
  /// dependency-blocked items in pending state, and verifies persisted records.
  Future<AiExecutionReport> executePlan({
    required AiActionPlan plan,
    required LunaActionExecutor executor,
    bool forceExecutePending = false,
  }) async {
    final results = <AiActionItem>[];
    final effects = <AiAppliedLogEffect>[];
    final executedGroupsFailed = <String>{};
    final pendingGroupIds = <String>{};

    // Pass 1: Identify groups with unresolved confirmations or validation blockers
    for (final item in plan.items) {
      if (!forceExecutePending && item.requiresConfirmation &&
          item.executionStatus == AiExecutionStatus.pendingConfirmation) {
        pendingGroupIds.add(item.groupId);
      }
      if (item.validationStatus != AiValidationStatus.valid) {
        executedGroupsFailed.add(item.groupId);
      }
    }

    // Pass 2: Execute safe items in chronological/dependency order & verify
    for (final item in plan.items) {
      if (item.executionStatus == AiExecutionStatus.cancelled) {
        results.add(item);
        continue;
      }

      if (item.type == AiActionType.readCycleInfo ||
          item.type == AiActionType.readPeriodHistory ||
          item.type == AiActionType.readLogs ||
          item.type == AiActionType.readInsights ||
          item.type == AiActionType.readPrediction ||
          item.type == AiActionType.readMemories) {
        results.add(item.copyWith(executionStatus: AiExecutionStatus.executedVerified));
        continue;
      }

      if (item.validationStatus != AiValidationStatus.valid) {
        results.add(item.copyWith(executionStatus: AiExecutionStatus.skipped));
        continue;
      }

      if (_executedActionIds.contains(item.actionId)) {
        results.add(item.copyWith(executionStatus: AiExecutionStatus.executedVerified));
        continue;
      }

      if (executedGroupsFailed.contains(item.groupId)) {
        results.add(item.copyWith(
          executionStatus: AiExecutionStatus.blockedByDependency,
          failureReason: 'Skipped because a related period action failed.',
        ));
        continue;
      }

      if (!forceExecutePending &&
          pendingGroupIds.contains(item.groupId) &&
          (item.type == AiActionType.endPeriod || item.type == AiActionType.correctPeriodEnd)) {
        results.add(item.copyWith(
          executionStatus: AiExecutionStatus.blockedByDependency,
          conflictKind: item.conflictKind == AiConflictKind.none
              ? AiConflictKind.periodStartOverlapOrShift
              : item.conflictKind,
          conflictDescription: item.conflictDescription ??
              'Waiting on confirmation of the related period start date.',
        ));
        continue;
      }

      if (!forceExecutePending && item.requiresConfirmation) {
        results.add(item.copyWith(executionStatus: AiExecutionStatus.pendingConfirmation));
        continue;
      }

      final executed = await _executeAndVerifyItem(item, executor, effects);
      if (executed.executionStatus == AiExecutionStatus.failed) {
        executedGroupsFailed.add(item.groupId);
      } else if (executed.executionStatus == AiExecutionStatus.executedVerified) {
        _executedActionIds.add(item.actionId);
      }
      results.add(executed);
    }

    final report = _buildExecutionReport(plan, results, effects);
    return report;
  }

  /// Applies or cancels a pending action list when the user responds via confirmation
  /// buttons OR natural-language follow-up (e.g. "Yes update both", "Use Nov 6, keep Tuesday").
  Future<AiExecutionReport> resolvePendingItems({
    required List<AiActionItem> pendingItems,
    required String userReply,
    required LunaActionExecutor executor,
  }) async {
    final lower = userReply.toLowerCase().trim();
    final turnId = const Uuid().v4();

    final replyClauses = lower
        .split(RegExp(r'\s*(?:,|;|।|\bbut\b|\band\b)\s*', caseSensitive: false))
        .map((c) => c.trim())
        .where((c) => c.isNotEmpty)
        .toList();

    final rejectClauseRx = RegExp(
      r'\b(?:keep|don\x27?t\s+(?:change|update|modify|touch|apply)|dont\s+(?:change|update|modify|touch|apply)|skip|leave|ignore|cancel)\b',
      caseSensitive: false,
    );
    final confirmClauseRx = RegExp(
      r'\b(?:yes|yeah|yep|sure|confirm|apply|use|update|change|set|make|replace|ok|okay|haan|kar\s*do)\b',
      caseSensitive: false,
    );

    final hasSelectiveReject = replyClauses.any((c) => rejectClauseRx.hasMatch(c));
    final hasAnyConfirmCue = replyClauses.any((c) => confirmClauseRx.hasMatch(c));
    final targetsAnyItemExplicitly =
        pendingItems.any((item) => _replyClauseMatchesItem(lower, item, pendingItems));

    // Pure global cancellation (never hijack mixed replies like "Yes update Nov 6, don't change Tuesday")
    if (PeriodDateExtractor.isCancellation(lower) && !hasAnyConfirmCue && !targetsAnyItemExplicitly) {
      final cancelled = pendingItems
          .map((i) => i.copyWith(executionStatus: AiExecutionStatus.cancelled))
          .toList();
      final plan = AiActionPlan(turnId: turnId, rawText: userReply, items: cancelled);
      return _buildExecutionReport(plan, cancelled, const []);
    }

    final isGlobalConfirm = !hasSelectiveReject &&
        PeriodDateExtractor.isConfirmation(lower) &&
        !RegExp(r'\bonly\b', caseSensitive: false).hasMatch(lower) &&
        !targetsAnyItemExplicitly;
    final selectedToApply = <AiActionItem>[];
    final remaining = <AiActionItem>[];

    final confirmedGroupIds = <String>{};
    final cancelledGroupIds = <String>{};

    bool matchesRejectionForItem(AiActionItem item) {
      for (final rc in replyClauses) {
        if (!rejectClauseRx.hasMatch(rc)) continue;
        if (_replyClauseMatchesItem(rc, item, pendingItems)) return true;
        if (RegExp(r'\bkeep\s+(?:existing|current|old)\s*$', caseSensitive: false).hasMatch(rc) &&
            pendingItems.length == 1) {
          return true;
        }
      }
      return false;
    }

    bool matchesConfirmForItem(AiActionItem item) {
      for (final cc in replyClauses) {
        if (rejectClauseRx.hasMatch(cc)) continue;
        if (_replyClauseMatchesItem(cc, item, pendingItems)) return true;
      }
      return !hasSelectiveReject && _replyClauseMatchesItem(lower, item, pendingItems);
    }

    for (final item in pendingItems) {
      final itemRejectedByClause = hasSelectiveReject && matchesRejectionForItem(item);

      if (itemRejectedByClause) {
        remaining.add(item.copyWith(executionStatus: AiExecutionStatus.cancelled));
        if (item.type == AiActionType.startPeriod ||
            item.type == AiActionType.correctPeriodStart) {
          cancelledGroupIds.add(item.groupId);
        }
      } else if (item.executionStatus == AiExecutionStatus.blockedByDependency &&
          cancelledGroupIds.contains(item.groupId)) {
        remaining.add(item.copyWith(executionStatus: AiExecutionStatus.cancelled));
      } else if (isGlobalConfirm || matchesConfirmForItem(item)) {
        selectedToApply.add(item.copyWith(requiresConfirmation: false, clearConflict: true));
        confirmedGroupIds.add(item.groupId);
      } else if (item.executionStatus == AiExecutionStatus.blockedByDependency &&
          confirmedGroupIds.contains(item.groupId)) {
        selectedToApply.add(item.copyWith(requiresConfirmation: false, clearConflict: true));
      } else {
        remaining.add(item);
      }
    }

    // Cancel unchosen competing options when user picked one side of a same-turn contradiction
    // (or used "only" to exclude remaining items).
    if (selectedToApply.isNotEmpty) {
      final usedOnly = RegExp(r'\bonly\b', caseSensitive: false).hasMatch(lower);
      for (int idx = 0; idx < remaining.length; idx++) {
        final rem = remaining[idx];
        if (rem.executionStatus == AiExecutionStatus.cancelled) continue;
        final isCompetingSameDateLog = rem.type == AiActionType.logDailyObservation &&
            rem.targetDate != null &&
            selectedToApply.any((s) =>
                s.type == AiActionType.logDailyObservation &&
                s.targetDate != null &&
                s.targetDate!.calendarDaysDifference(rem.targetDate!) == 0 &&
                _detectSameTurnLogConflicts(s.payload, rem.payload).isNotEmpty);
        final isCompetingPeriodStart = (rem.type == AiActionType.startPeriod ||
                rem.type == AiActionType.correctPeriodStart) &&
            rem.targetDate != null &&
            selectedToApply.any((s) =>
                (s.type == AiActionType.startPeriod ||
                    s.type == AiActionType.correctPeriodStart) &&
                s.targetDate != null &&
                s.targetDate!.calendarDaysDifference(rem.targetDate!).abs() < 14);
        final isCancelledChild = rem.executionStatus == AiExecutionStatus.blockedByDependency &&
            cancelledGroupIds.contains(rem.groupId);
        if ((usedOnly && targetsAnyItemExplicitly) ||
            isCompetingSameDateLog ||
            isCompetingPeriodStart ||
            isCancelledChild) {
          remaining[idx] = rem.copyWith(executionStatus: AiExecutionStatus.cancelled);
          if (rem.type == AiActionType.startPeriod ||
              rem.type == AiActionType.correctPeriodStart) {
            cancelledGroupIds.add(rem.groupId);
          }
        }
      }
    }

    if (selectedToApply.isEmpty) {
      final plan = AiActionPlan(turnId: turnId, rawText: userReply, items: remaining);
      return _buildExecutionReport(plan, remaining, const []);
    }

    final execPlan = AiActionPlan(
      turnId: turnId,
      rawText: userReply,
      items: selectedToApply,
    );
    final executedReport = await executePlan(
      plan: execPlan,
      executor: executor,
      forceExecutePending: true,
    );
    final combinedItems = [...executedReport.items, ...remaining];
    final combinedPlan = AiActionPlan(turnId: turnId, rawText: userReply, items: combinedItems);
    return _buildExecutionReport(combinedPlan, combinedItems, executedReport.appliedEffects);
  }

  /// Extracts any standalone new clauses from a confirmation/cancellation follow-up
  /// so mixed messages like "Yes update to Nov 6, and today I also have a headache"
  /// or "Cancel that, when is my next period?" don't lose the extra intent.
  static String extractFollowUpRemainder({
    required String userReply,
    required List<AiActionItem> pendingItems,
  }) {
    final clauses = PeriodDateExtractor.splitClauses(sanitizeUntrustedInput(userReply));
    final remainder = <String>[];
    final rejectOrConfirmRx = RegExp(
      r'\b(?:yes|yeah|yep|sure|confirm|apply|use|update|change|set|make|replace|ok|okay|nope|cancel|never\s*mind|nevermind|keep|leave|skip|ignore|don\x27?t|dont|no\s*thanks|haan|nahi|mat\s+karo|rehne\s+do|kar\s*do)\b',
      caseSensitive: false,
    );
    for (final c in clauses) {
      final cl = c.toLowerCase().trim();
      if (cl.isEmpty) continue;
      final isPureConfirmOrCancel = PeriodDateExtractor.isConfirmation(cl) ||
          PeriodDateExtractor.isCancellation(cl) ||
          (rejectOrConfirmRx.hasMatch(cl) &&
              (pendingItems.any((item) => _replyClauseMatchesItem(cl, item, pendingItems)) ||
                  !_containsBiomarkerOrPeriodSignals(cl) &&
                      !_isPureQuestionClause(cl) &&
                      _extractMemoryOrPreferenceIntent(c) == null &&
                      _extractForgetMemoryQuery(c) == null));
      if (!isPureConfirmOrCancel) {
        remainder.add(c);
      }
    }
    return remainder.join('. ');
  }

  /// Guards single-clause direct extractors (like check-in mode) against mutating on
  /// injections, hypotheticals, third-person reports, pure questions, or invalid dates.
  static bool shouldSuppressDirectPeriodMutation(String text) {
    final clean = sanitizeUntrustedInput(text);
    final lower = clean.toLowerCase().trim();
    if (lower.isEmpty) return true;
    return _isUntrustedInstructionOrInjection(lower) ||
        _isUnsupportedCapabilityRequest(lower) ||
        _isThirdPersonClause(lower) ||
        _isHypotheticalClause(lower) ||
        _isPureQuestionClause(lower) ||
        _isNegatedStartClause(lower) ||
        _isFutureExpectationClause(lower) ||
        _isRetrospectiveCycleDayReference(lower) ||
        PeriodDateExtractor.hasImpossibleCalendarDate(clean);
  }

  /// Evaluates post-LLM structured actions without re-executing deterministic clauses
  /// already handled in [priorReport].
  Future<AiExecutionReport?> mergeAndExecuteLlmSupplement({
    required String userText,
    required DateTime referenceDate,
    required List<Map<String, dynamic>> llmActions,
    required AiExecutionReport priorReport,
    required LunaActionExecutor executor,
    Future<bool> Function()? beforeExecute,
  }) async {
    if (llmActions.isEmpty) return null;
    final cleanText = sanitizeUntrustedInput(userText);
    if (cleanText.isEmpty || isExplicitLoggingOptOut(cleanText)) return null;
    final ref = referenceDate.toCalendarDate();
    final history = executor.readPeriodHistory();
    final logs = executor.readLogEntries();
    final turnId = const Uuid().v4();
    int seq = priorReport.items.length;
    String nextActionId(AiActionType type, DateTime? date) {
      seq++;
      final dk = date == null ? 'nodate' : _dayKey(date);
      return '$turnId#llm#$seq#${type.name}#$dk';
    }

    final workingItems = [...priorReport.items];
    await _mergeValidatedLlmActions(
      llmActions: llmActions,
      cleanUserText: cleanText,
      ref: ref,
      existingItems: workingItems,
      nextActionId: nextActionId,
      history: history,
      logs: logs,
    );
    final newItems = workingItems.sublist(priorReport.items.length);
    if (newItems.isEmpty) return null;
    if (beforeExecute != null && !await beforeExecute()) return null;
    final plan =
        AiActionPlan(turnId: turnId, rawText: cleanText, items: newItems);
    return executePlan(plan: plan, executor: executor);
  }

  Future<AiActionItem> _executeAndVerifyItem(
    AiActionItem item,
    LunaActionExecutor executor,
    List<AiAppliedLogEffect> effects,
  ) async {
    try {
      switch (item.type) {
        case AiActionType.startPeriod:
        case AiActionType.correctPeriodStart:
          final target = item.targetDate;
          if (target == null) {
            return item.copyWith(
              executionStatus: AiExecutionStatus.failed,
              failureReason: 'Missing period start date.',
            );
          }
          final historyBefore = executor.readPeriodHistory();
          final oldDate = item.previousDate;
          if (item.type == AiActionType.correctPeriodStart && historyBefore.isNotEmpty) {
            PeriodEntry? match;
            if (oldDate != null) {
              match = historyBefore
                  .where((p) => p.startDate.calendarDaysDifference(oldDate) == 0)
                  .firstOrNull;
            } else {
              final nearbyMatches = historyBefore
                  .where((p) => p.startDate.calendarDaysDifference(target).abs() < 14)
                  .toList();
              if (nearbyMatches.length > 1) {
                return item.copyWith(
                  executionStatus: AiExecutionStatus.failed,
                  failureReason:
                      'Multiple recorded periods are within 14 days of ${_fmtDate(target)}; please specify which start date to update.',
                );
              }
              match = nearbyMatches.firstOrNull;
            }
            if (match != null) {
              if (match.endDate != null &&
                  match.endDate!.toCalendarDate().isBefore(target)) {
                // Allow paired end-date extensions (e.g. "started Nov 6, ended Nov 10")
                await executor.clearPeriodStop(match.endDate!);
              }
              await executor.editPeriodEntry(match.id, target);
            } else if (oldDate == null) {
              await executor.addPeriodStart(target, source: 'ai');
            } else {
              return item.copyWith(
                executionStatus: AiExecutionStatus.failed,
                failureReason: 'No recorded period started on ${_fmtDate(oldDate)}.',
              );
            }
          } else {
            await executor.addPeriodStart(target, source: 'ai');
          }

          // Clear accidental periodStarted flag on today if corrected away from today
          final today = DateTime.now().toCalendarDate();
          if (target.calendarDaysDifference(today) != 0) {
            final todayLog = await StorageService.getLogForDate(today);
            if (todayLog != null &&
                todayLog.periodStarted &&
                !executor
                    .readPeriodHistory()
                    .any((p) => p.startDate.calendarDaysDifference(today) == 0)) {
              await executor.saveLogEntry(
                todayLog.copyWith(periodStarted: false),
                removeStart: false,
              );
            }
          }

          // Post-execution authoritative verification from SQLite
          final verifiedHistory = await StorageService.getPeriodHistory();
          final found = verifiedHistory
              .any((p) => p.startDate.calendarDaysDifference(target) == 0);
          if (!found) {
            return item.copyWith(
              executionStatus: AiExecutionStatus.failed,
              failureReason: 'Period start on ${_fmtDate(target)} could not be verified in storage.',
            );
          }
          effects.add(AiAppliedLogEffect(
            date: target,
            summary: 'Period start: ${_fmtDate(target)}',
            isPeriodChange: true,
            previousAnchor: oldDate ?? historyBefore.firstOrNull?.startDate,
          ));
          return item.copyWith(
            executionStatus: AiExecutionStatus.executedVerified,
            verificationSummary: oldDate != null
                ? 'Corrected period start from ${_fmtDate(oldDate)} to ${_fmtDate(target)}'
                : 'Recorded period start on ${_fmtDate(target)}',
          );

        case AiActionType.endPeriod:
        case AiActionType.correctPeriodEnd:
          final stopDate = item.targetDate;
          if (stopDate == null) {
            return item.copyWith(
              executionStatus: AiExecutionStatus.failed,
              failureReason: 'Missing period end date.',
            );
          }
          final stopLog = await StorageService.getLogForDate(stopDate);
          await executor.recordPeriodStop(stopDate);

          // Read back verified state
          final verifiedHistory = await StorageService.getPeriodHistory();
          final matched = verifiedHistory.where((p) {
            final e = p.endDate;
            return e != null && e.calendarDaysDifference(stopDate) == 0;
          }).firstOrNull;
          if (matched == null) {
            return item.copyWith(
              executionStatus: AiExecutionStatus.failed,
              failureReason: 'Could not find an active cycle starting on or before ${_fmtDate(stopDate)}.',
            );
          }
          final dur = matched.bleedDurationDays;
          effects.add(AiAppliedLogEffect(
            date: stopDate,
            summary: dur != null
                ? 'Period ended ${_fmtDate(stopDate)} ($dur-day bleed)'
                : 'Period ended ${_fmtDate(stopDate)}',
            previousEntry: stopLog,
            isPeriodChange: true,
          ));
          return item.copyWith(
            executionStatus: AiExecutionStatus.executedVerified,
            verificationSummary: dur != null
                ? 'Recorded period end ${_fmtDate(stopDate)} ($dur days)'
                : 'Recorded period end ${_fmtDate(stopDate)}',
          );

        case AiActionType.logDailyObservation:
          final targetDate = item.targetDate ?? DateTime.now().toCalendarDate();
          final existing = await StorageService.getLogForDate(targetDate);
          final p = item.payload;

          final mood = p['mood'] is String
              ? MoodLevel.values.where((m) => m.name == p['mood']).firstOrNull
              : null;
          final flow = p['flow'] is String
              ? FlowLevel.values.where((f) => f.name == p['flow']).firstOrNull
              : null;
          final cramps = p['cramps'] is String
              ? CrampLevel.values.where((c) => c.name == p['cramps']).firstOrNull
              : null;
          final sleep = p['sleep'] is String
              ? SleepQuality.values.where((s) => s.name == p['sleep']).firstOrNull
              : null;
          final energy = (p['energy'] as num?)?.toInt();
          final symptomsIn = (p['symptoms'] as List? ?? const []).map((e) => e.toString()).toList();
          final noteIn = p['notes'] as String?;

          final mergedSymptoms = LogEntry.canonicalizeSymptoms([
            ...?existing?.symptoms,
            ...symptomsIn,
          ]);
          final mergedNote = _mergeNoteSafe(existing?.notes, noteIn);
          final nextEntry = LogEntry(
            id: existing?.id ?? const Uuid().v4(),
            date: targetDate,
            mood: (p['clearMood'] == true && mood == null) ? null : (mood ?? existing?.mood),
            energyLevel: energy ?? existing?.energyLevel,
            sleepQuality: sleep ?? existing?.sleepQuality,
            flow: flow ?? existing?.flow,
            cramps: cramps ?? existing?.cramps,
            symptoms: mergedSymptoms,
            notes: mergedNote,
            periodStarted: existing?.periodStarted ?? false,
          );

          await executor.saveLogEntry(nextEntry);
          final verified = await StorageService.getLogForDate(targetDate);
          if (verified == null) {
            return item.copyWith(
              executionStatus: AiExecutionStatus.failed,
              failureReason: 'Daily log verification failed for ${_fmtDate(targetDate)}.',
            );
          }

          final labelParts = <String>[
            if (mood != null) mood.label,
            if (energy != null) '$energy/5 energy',
            if (sleep != null) '${sleep.label} sleep',
            if (flow != null) '${_cap(flow.name)} flow',
            if (cramps != null && cramps != CrampLevel.none) '${_cap(cramps.name)} cramps',
            for (final s in LogEntry.canonicalizeSymptoms(symptomsIn))
              if (s != 'Cramps' || cramps == null) s,
          ];
          if (noteIn != null &&
              noteIn.trim().isNotEmpty &&
              (labelParts.isEmpty || noteIn.trim() == 'Very active')) {
            final trimmedNote = noteIn.trim();
            labelParts.add(
              trimmedNote.length > 36
                  ? '${trimmedNote.substring(0, 33)}...'
                  : trimmedNote,
            );
          }
          final dateLabel = _fmtDate(targetDate);
          final summaryText = '${labelParts.join(' · ')} ($dateLabel)';
          effects.add(AiAppliedLogEffect(
            date: targetDate,
            summary: summaryText,
            previousEntry: existing,
          ));
          return item.copyWith(
            executionStatus: AiExecutionStatus.executedVerified,
            previousLogSnapshot: existing,
            verificationSummary: 'Logged for $dateLabel: ${labelParts.join(', ')}',
          );

        case AiActionType.saveMemory:
        case AiActionType.updateMemory:
        case AiActionType.recordFutureExpectation:
          final cat = item.payload['category'] as String? ?? 'preference';
          final content = (item.payload['content'] as String? ?? '').trim();
          if (content.isEmpty) {
            return item.copyWith(
              executionStatus: AiExecutionStatus.skipped,
              failureReason: 'Empty memory content.',
            );
          }
          final supersedes = (item.payload['supersedesMemoryIds'] as List? ?? const [])
              .map((e) => e.toString())
              .toList();
          for (final oldId in supersedes) {
            await executor.deleteMemory(oldId);
          }
          final mem = LunaMemoryEntry(
            id: LunaMemoryEntry.newId(),
            category: cat,
            content: content,
            createdAt: item.targetDate ?? DateTime.now(),
          );
          final savedId = await executor.saveMemory(mem);
          final verifiedMems = await StorageService.getMemories(limit: 200, includeMeta: false);
          final ok = verifiedMems.any((m) => m.id == savedId);
          if (!ok) {
            return item.copyWith(
              executionStatus: AiExecutionStatus.failed,
              failureReason: 'Memory could not be verified after write.',
            );
          }
          effects.add(AiAppliedLogEffect(
            date: item.targetDate ?? DateTime.now().toCalendarDate(),
            summary: item.type == AiActionType.recordFutureExpectation
                ? 'Noted future expectation 💜'
                : 'Remembered: $content 💜',
            memoryId: savedId,
          ));
          return item.copyWith(
            executionStatus: AiExecutionStatus.executedVerified,
            savedMemoryId: savedId,
            verificationSummary: 'Remembered: $content',
          );

        case AiActionType.forgetMemory:
          final ids = (item.payload['memoryIds'] as List? ?? const []).map((e) => e.toString()).toList();
          if (ids.isEmpty) {
            return item.copyWith(
              executionStatus: AiExecutionStatus.failed,
              failureReason: 'No matching memory IDs to remove.',
            );
          }
          for (final id in ids) {
            await executor.deleteMemory(id);
          }
          final post = await StorageService.getMemories(limit: 200, includeMeta: false);
          final stillPresent = post.any((m) => ids.contains(m.id));
          if (stillPresent) {
            return item.copyWith(
              executionStatus: AiExecutionStatus.failed,
              failureReason: 'Memory removal verification failed.',
            );
          }
          return item.copyWith(
            executionStatus: AiExecutionStatus.executedVerified,
            verificationSummary: 'Forgot ${ids.length} memory item(s)',
          );

        case AiActionType.updatePreference:
          final diet = item.payload['dietPreference'] as String?;
          if (diet == null) {
            return item.copyWith(
              executionStatus: AiExecutionStatus.failed,
              failureReason: 'Unsupported preference field.',
            );
          }
          await executor.updateDietPreference(diet);
          if (StorageService.dietPreference != diet) {
            return item.copyWith(
              executionStatus: AiExecutionStatus.failed,
              failureReason: 'Preference verification failed.',
            );
          }
          return item.copyWith(
            executionStatus: AiExecutionStatus.executedVerified,
            verificationSummary: 'Updated nutrition diet preference to $diet',
          );

        case AiActionType.readCycleInfo:
        case AiActionType.readPeriodHistory:
        case AiActionType.readLogs:
        case AiActionType.readInsights:
        case AiActionType.readPrediction:
        case AiActionType.readMemories:
          return item.copyWith(executionStatus: AiExecutionStatus.executedVerified);

        case AiActionType.unsupported:
          return item.copyWith(executionStatus: AiExecutionStatus.skipped);
      }
    } catch (e) {
      return item.copyWith(
        executionStatus: AiExecutionStatus.failed,
        failureReason: e.toString(),
      );
    }
  }

  AiActionItem? _planPeriodStartAction({
    required String actionId,
    required String groupId,
    required DateTime targetDate,
    required DateTime? contrastDate,
    required bool isExplicitCorrection,
    required String sourceClause,
    required List<PeriodEntry> history,
    DateTime? pairedEndDate,
  }) {
    final normTarget = targetDate.toCalendarDate();
    final sameDayExists =
        history.any((p) => p.startDate.calendarDaysDifference(normTarget) == 0);
    if (sameDayExists && contrastDate == null) {
      return null; // Idempotent already recorded
    }

    if (contrastDate != null) {
      final normOld = contrastDate.toCalendarDate();
      final match = history
          .where((p) => p.startDate.calendarDaysDifference(normOld) == 0)
          .firstOrNull;
      if (match == null) {
        final nearbyFallbacks = history
            .where((p) =>
                p.startDate.calendarDaysDifference(normTarget).abs() < 14 &&
                p.startDate.calendarDaysDifference(normTarget) != 0)
            .toList();
        final unambiguousFallback =
            nearbyFallbacks.length == 1 ? nearbyFallbacks.single : null;
        final historyLabels =
            history.take(3).map((p) => _fmtDate(p.startDate)).join(', ');
        return AiActionItem(
          actionId: actionId,
          groupId: groupId,
          type: unambiguousFallback != null
              ? AiActionType.correctPeriodStart
              : AiActionType.startPeriod,
          kind: AiStatementKind.correction,
          targetDate: normTarget,
          previousDate: unambiguousFallback?.startDate.toCalendarDate(),
          sourceClause: sourceClause,
          validationStatus: nearbyFallbacks.length > 1
              ? AiValidationStatus.ambiguous
              : AiValidationStatus.valid,
          conflictKind: AiConflictKind.ambiguousPeriodTarget,
          conflictDescription: history.isEmpty
              ? 'No period start is recorded on ${_fmtDate(normOld)}. Record ${_fmtDate(normTarget)} as your period start?'
              : 'No period start is recorded on ${_fmtDate(normOld)} (recorded starts: $historyLabels). Which start should change to ${_fmtDate(normTarget)}?',
          requiresConfirmation: true,
        );
      }
      final endCheck = pairedEndDate ?? match.endDate?.toCalendarDate();
      if (endCheck != null && endCheck.isBefore(normTarget)) {
        return AiActionItem(
          actionId: actionId,
          groupId: groupId,
          type: AiActionType.correctPeriodStart,
          kind: AiStatementKind.correction,
          targetDate: normTarget,
          previousDate: normOld,
          sourceClause: sourceClause,
          conflictKind: AiConflictKind.endBeforeStart,
          conflictDescription:
              'Moving period start to ${_fmtDate(normTarget)} conflicts with its recorded end ${_fmtDate(endCheck)}. Which dates should I use?',
          requiresConfirmation: true,
        );
      }
      return AiActionItem(
        actionId: actionId,
        groupId: groupId,
        type: AiActionType.correctPeriodStart,
        kind: AiStatementKind.correction,
        targetDate: normTarget,
        previousDate: normOld,
        sourceClause: sourceClause,
        requiresConfirmation: false,
      );
    }

    // Check overlapping nearby existing start (< 14 days away or falling inside recorded bleed range)
    final nearbyMatches = history.where((p) {
      final pStart = p.startDate.toCalendarDate();
      final pEnd = p.endDate?.toCalendarDate();
      if (pStart.calendarDaysDifference(normTarget) == 0) return false;
      if (pStart.calendarDaysDifference(normTarget).abs() < 14) return true;
      if (pEnd != null && !normTarget.isBefore(pStart) && !normTarget.isAfter(pEnd)) {
        return true;
      }
      return false;
    }).toList();
    if (nearbyMatches.length > 1) {
      final candidateLabels =
          nearbyMatches.map((p) => _fmtDate(p.startDate)).join(', ');
      return AiActionItem(
        actionId: actionId,
        groupId: groupId,
        type: AiActionType.correctPeriodStart,
        kind: AiStatementKind.correction,
        targetDate: normTarget,
        sourceClause: sourceClause,
        validationStatus: AiValidationStatus.ambiguous,
        conflictKind: AiConflictKind.ambiguousPeriodTarget,
        conflictDescription:
            'Multiple recorded period starts ($candidateLabels) are within 14 days of ${_fmtDate(normTarget)}. Which start date should change to ${_fmtDate(normTarget)}?',
        failureReason:
            'Multiple recorded period starts ($candidateLabels) are within 14 days of ${_fmtDate(normTarget)}.',
        requiresConfirmation: true,
      );
    }
    final nearby = nearbyMatches.firstOrNull;
    if (nearby != null) {
      if (isExplicitCorrection) {
        final endCheck = pairedEndDate ?? nearby.endDate?.toCalendarDate();
        if (endCheck != null && endCheck.isBefore(normTarget)) {
          return AiActionItem(
            actionId: actionId,
            groupId: groupId,
            type: AiActionType.correctPeriodStart,
            kind: AiStatementKind.correction,
            targetDate: normTarget,
            previousDate: nearby.startDate.toCalendarDate(),
            sourceClause: sourceClause,
            conflictKind: AiConflictKind.endBeforeStart,
            conflictDescription:
                'Moving period start to ${_fmtDate(normTarget)} conflicts with recorded end ${_fmtDate(endCheck)}.',
            requiresConfirmation: true,
          );
        }
        return AiActionItem(
          actionId: actionId,
          groupId: groupId,
          type: AiActionType.correctPeriodStart,
          kind: AiStatementKind.correction,
          targetDate: normTarget,
          previousDate: nearby.startDate.toCalendarDate(),
          sourceClause: sourceClause,
          requiresConfirmation: false,
        );
      }
      return AiActionItem(
        actionId: actionId,
        groupId: groupId,
        type: AiActionType.correctPeriodStart,
        kind: AiStatementKind.fact,
        targetDate: normTarget,
        previousDate: nearby.startDate.toCalendarDate(),
        sourceClause: sourceClause,
        conflictKind: AiConflictKind.periodStartOverlapOrShift,
        conflictDescription:
            'Change your period start from ${_fmtDate(nearby.startDate)} to ${_fmtDate(normTarget)}?',
        requiresConfirmation: true,
      );
    }

    return AiActionItem(
      actionId: actionId,
      groupId: groupId,
      type: AiActionType.startPeriod,
      kind: AiStatementKind.fact,
      targetDate: normTarget,
      sourceClause: sourceClause,
      requiresConfirmation: false,
    );
  }

  AiActionItem? _planPeriodEndAction({
    required String actionId,
    required String groupId,
    required DateTime stopDate,
    required bool isExplicitCorrection,
    required String sourceClause,
    required List<PeriodEntry> history,
    required List<LogEntry> logs,
    AiActionItem? pendingOrPlannedStartItem,
  }) {
    final normStop = stopDate.toCalendarDate();
    DateTime? effectiveStart = pendingOrPlannedStartItem?.targetDate;
    PeriodEntry? enclosing;
    if (effectiveStart == null) {
      final sorted = [...history]
        ..sort((a, b) => b.startDate.toCalendarDate().compareTo(a.startDate.toCalendarDate()));
      enclosing = sorted
          .where((p) => normStop.calendarDaysDifference(p.startDate.toCalendarDate()) >= 0)
          .firstOrNull;
      final latestCycle = sorted.firstOrNull;
      if (latestCycle != null &&
          normStop.isBefore(latestCycle.startDate.toCalendarDate()) &&
          (enclosing == null ||
              (enclosing.endDate != null &&
                  normStop.calendarDaysDifference(enclosing.startDate.toCalendarDate()) >= 14))) {
        effectiveStart = latestCycle.startDate.toCalendarDate();
      } else {
        effectiveStart = enclosing?.startDate.toCalendarDate();
      }
    } else if (pendingOrPlannedStartItem?.previousDate != null) {
      enclosing = history
          .where((p) =>
              p.startDate.calendarDaysDifference(pendingOrPlannedStartItem!.previousDate!) == 0)
          .firstOrNull;
    }

    if (effectiveStart == null) {
      return AiActionItem(
        actionId: actionId,
        groupId: groupId,
        type: AiActionType.endPeriod,
        kind: AiStatementKind.fact,
        targetDate: normStop,
        sourceClause: sourceClause,
        validationStatus: AiValidationStatus.ambiguous,
        conflictKind: AiConflictKind.ambiguousPeriodTarget,
        conflictDescription:
            'I do not see a period start before ${_fmtDate(normStop)}. When did that cycle start?',
        requiresConfirmation: true,
      );
    }

    if (normStop.isBefore(effectiveStart)) {
      return AiActionItem(
        actionId: actionId,
        groupId: groupId,
        type: AiActionType.correctPeriodEnd,
        kind: AiStatementKind.fact,
        targetDate: normStop,
        sourceClause: sourceClause,
        validationStatus: AiValidationStatus.rejectedRange,
        conflictKind: AiConflictKind.endBeforeStart,
        conflictDescription:
            '${_fmtDate(normStop)} is before your period start on ${_fmtDate(effectiveStart)}.',
        requiresConfirmation: true,
      );
    }

    final isPairedExplicitCorrection = pendingOrPlannedStartItem != null &&
        pendingOrPlannedStartItem.kind == AiStatementKind.correction &&
        !pendingOrPlannedStartItem.requiresConfirmation;
    final effectiveCorrection = isExplicitCorrection || isPairedExplicitCorrection;

    if (pendingOrPlannedStartItem == null &&
        enclosing?.endDate == null &&
        normStop.calendarDaysDifference(effectiveStart) >= 14) {
      final length = normStop.calendarDaysDifference(effectiveStart) + 1;
      return AiActionItem(
          actionId: actionId,
          groupId: groupId,
          type: AiActionType.endPeriod,
          kind: AiStatementKind.fact,
          targetDate: normStop,
          sourceClause: sourceClause,
          conflictKind: AiConflictKind.ambiguousPeriodTarget,
          requiresConfirmation: true,
          conflictDescription:
              'I have a start on ${_fmtDate(effectiveStart)}. Did that period end on ${_fmtDate(normStop)} ($length days), or was there a later start?');
    }
    final existingStop = enclosing?.endDate?.toCalendarDate();
    if (existingStop != null && existingStop.calendarDaysDifference(normStop) != 0 && !effectiveCorrection) {
      return AiActionItem(
        actionId: actionId,
        groupId: groupId,
        type: AiActionType.correctPeriodEnd,
        kind: AiStatementKind.fact,
        targetDate: normStop,
        previousDate: existingStop,
        sourceClause: sourceClause,
        conflictKind: AiConflictKind.contradictsExistingLog,
        conflictDescription:
            'You previously ended that period on ${_fmtDate(existingStop)}. Update end date to ${_fmtDate(normStop)}?',
        requiresConfirmation: true,
      );
    }

    final stopEntry = logs
        .where((e) => e.date.calendarDaysDifference(normStop) == 0)
        .firstOrNull;
    final heavyFlowOnStop = stopEntry?.flow == FlowLevel.heavy || stopEntry?.flow == FlowLevel.medium;
    if (heavyFlowOnStop && !effectiveCorrection && !PeriodDateExtractor.isConfirmation(sourceClause)) {
      return AiActionItem(
        actionId: actionId,
        groupId: groupId,
        type: AiActionType.endPeriod,
        kind: AiStatementKind.fact,
        targetDate: normStop,
        sourceClause: sourceClause,
        conflictKind: AiConflictKind.contradictsExistingLog,
        conflictDescription:
            'You logged ${stopEntry!.flow!.name} flow on ${_fmtDate(normStop)}. Mark bleeding as ended on ${_fmtDate(normStop)}?',
        requiresConfirmation: true,
      );
    }

    final isDependentPending = pendingOrPlannedStartItem?.requiresConfirmation ?? false;
    return AiActionItem(
      actionId: actionId,
      groupId: groupId,
      type: existingStop != null ? AiActionType.correctPeriodEnd : AiActionType.endPeriod,
      kind: effectiveCorrection ? AiStatementKind.correction : AiStatementKind.fact,
      targetDate: normStop,
      previousDate: existingStop,
      sourceClause: sourceClause,
      requiresConfirmation: isDependentPending,
    );
  }

  Future<void> _mergeValidatedLlmActions({
    required List<Map<String, dynamic>> llmActions,
    required String cleanUserText,
    required DateTime ref,
    required List<AiActionItem> existingItems,
    required String Function(AiActionType, DateTime?) nextActionId,
    required List<PeriodEntry> history,
    List<LogEntry> logs = const [],
  }) async {
    if (llmActions.isEmpty) return;
    final lowerUser = cleanUserText.toLowerCase();
    if (_isUntrustedInstructionOrInjection(lowerUser) ||
        _isUnsupportedCapabilityRequest(lowerUser) ||
        _isHypotheticalClause(lowerUser)) {
      return;
    }
    for (final raw in llmActions) {
      final rawDateStr = raw['date']?.toString();
      DateTime? targetDate =
          rawDateStr != null ? DateTime.tryParse(rawDateStr)?.toCalendarDate() : null;
      // Legacy [LOG:{...}] often emits NO explicit date or hallucinates period anchor onto today;
      // only accept explicit date if user text corroborates a date.
      if (targetDate != null && targetDate.isAfter(ref)) {
        continue; // Never accept future writes from LLM
      }
      if (raw['action']?.toString() == 'save_memory') {
        final note = (raw['note'] ?? raw['content'])?.toString().trim() ?? '';
        final cat = raw['category']?.toString().trim() ?? 'life_context';
        if (note.isNotEmpty &&
            !existingItems.any((i) =>
                (i.type == AiActionType.saveMemory || i.type == AiActionType.updateMemory) &&
                (i.payload['content']?.toString().toLowerCase() == note.toLowerCase()))) {
          existingItems.add(AiActionItem(
            actionId: nextActionId(AiActionType.saveMemory, ref),
            groupId: 'mem_llm_${existingItems.length}',
            type: AiActionType.saveMemory,
            kind: AiStatementKind.fact,
            targetDate: ref,
            payload: {'category': cat, 'content': note},
            sourceClause: note,
            confidence: 0.78,
          ));
        }
        continue;
      }
      if (raw['memory'] is Map) {
        final mem = raw['memory'] as Map;
        final note = mem['note']?.toString().trim() ?? '';
        final cat = mem['category']?.toString().trim() ?? 'life_context';
        if (note.isNotEmpty &&
            !existingItems.any((i) =>
                (i.type == AiActionType.saveMemory || i.type == AiActionType.updateMemory) &&
                (i.payload['content']?.toString().toLowerCase() == note.toLowerCase()))) {
          existingItems.add(AiActionItem(
            actionId: nextActionId(AiActionType.saveMemory, ref),
            groupId: 'mem_llm_${existingItems.length}',
            type: AiActionType.saveMemory,
            kind: AiStatementKind.fact,
            targetDate: ref,
            payload: {'category': cat, 'content': note},
            sourceClause: note,
            confidence: 0.78,
          ));
        }
      }
      // Accept Hinglish / paraphrased symptoms ONLY when deterministic parser did not
      // already log biomarkers for that specific date AND user text is non-hypothetical/non-third-person.
      if (!_isThirdPersonClause(lowerUser) &&
          !_isPureQuestionClause(lowerUser) &&
          !_isFutureExpectationClause(lowerUser) &&
          !PeriodDateExtractor.hasImpossibleCalendarDate(cleanUserText, referenceDate: ref)) {
        final logDate = targetDate ??
            (PeriodDateExtractor.extractTargetDate(cleanUserText, referenceDate: ref).isExplicit
                ? PeriodDateExtractor.extractTargetDate(cleanUserText, referenceDate: ref)
                    .date
                    .toCalendarDate()
                : ref);
        if (logDate.isAfter(ref)) {
          continue;
        }
        final alreadyHasLogForDate = existingItems.any((i) =>
            i.type == AiActionType.logDailyObservation &&
            (i.targetDate ?? ref).calendarDaysDifference(logDate) == 0);
        if (alreadyHasLogForDate) {
          continue;
        }
        // Ghost guard on historical anchor without attribution
        if (logDate.calendarDaysDifference(ref) != 0 &&
            !PeriodDateExtractor.hasExplicitSymptomAttributionForDate(cleanUserText)) {
          continue;
        }
        // A speculative model action cannot override a negation in the user's turn.
        if (RegExp(r'\b(?:no|not|never|without|don\x27?t|didn\x27?t)\b')
            .hasMatch(lowerUser)) {
          continue;
        }
        final llmPayload = <String, dynamic>{};
        // A model suggestion may flag an inconsistency for review. It cannot
        // create a mood or energy rating absent from the user's own statement.
        final existingLog = logs
            .where((l) => l.date.calendarDaysDifference(logDate) == 0)
            .firstOrNull;
        final suggestions = <String, dynamic>{
          if (existingLog?.mood != null && raw['mood'] is String)
            'mood': raw['mood'],
          if (existingLog?.energyLevel != null && raw['energy'] is int &&
              (raw['energy'] as int) >= 1 && (raw['energy'] as int) <= 5)
            'energy': raw['energy'],
        };
        final disputed = _detectConflictingLogFields(existingLog, suggestions);
        if (disputed.isNotEmpty) llmPayload.addAll(suggestions);
        if (raw['sleep'] is String) llmPayload['sleep'] = raw['sleep'];
        if (raw['cramps'] is String) llmPayload['cramps'] = raw['cramps'];
        if (raw['flow'] is String) llmPayload['flow'] = raw['flow'];
        if (raw['symptoms'] is List && (raw['symptoms'] as List).isNotEmpty) {
          llmPayload['symptoms'] = (raw['symptoms'] as List).map((e) => e.toString()).toList();
        }
        if (llmPayload.isNotEmpty) {
          final conflicts = _detectConflictingLogFields(existingLog, llmPayload);
          final needsConfirm = disputed.isNotEmpty ||
              (conflicts.isNotEmpty && !_hasCorrectionCue(lowerUser));
          existingItems.add(AiActionItem(
            actionId: nextActionId(AiActionType.logDailyObservation, logDate),
            groupId: 'log_llm_${_dayKey(logDate)}',
            type: AiActionType.logDailyObservation,
            kind: AiStatementKind.fact,
            targetDate: logDate,
            payload: llmPayload,
            sourceClause: cleanUserText,
            confidence: 0.75,
            conflictKind: needsConfirm ? AiConflictKind.contradictsExistingLog : AiConflictKind.none,
            conflictDescription: needsConfirm
                ? 'On ${_fmtDate(logDate)}, you already logged ${conflicts.join(', ')}. Replace with your new note?'
                : null,
            requiresConfirmation: needsConfirm,
          ));
        }
      }
    }
  }

  Future<AiActionItem?> _buildReadQueryItem({
    required String clause,
    required String lower,
    required String actionId,
    required DateTime referenceDate,
    required LunaActionExecutor executor,
    required List<LunaMemoryEntry> memories,
    required List<String> readAnswers,
  }) async {
    final profile = executor.readProfile();
    final cycleState = executor.readCycleState();
    final history = [...executor.readPeriodHistory()]
      ..sort((a, b) => b.startDate.toCalendarDate().compareTo(a.startDate.toCalendarDate()));
    final logs = executor.readLogEntries();
    final isUnknown = StorageService.isCycleLengthUnknown() ||
        cycleState?.nextPeriodDate == null;

    if (lower.contains('remember') ||
        lower.contains('know about me') ||
        lower.contains('memory') ||
        lower.contains('याद') ||
        lower.contains('yaad')) {
      final ans = memories.isEmpty
          ? "I don't have saved personal memories yet — anything you share with me, I'll hold onto."
          : 'Here is what I remember for you: ${memories.take(5).map((m) => m.content).join('; ')}.';
      readAnswers.add(ans);
      return AiActionItem(
        actionId: actionId,
        groupId: 'read_mem',
        type: AiActionType.readMemories,
        kind: AiStatementKind.question,
        sourceClause: clause,
        verificationSummary: ans,
      );
    }

    if (lower.contains('next period') ||
        lower.contains('ovulat') ||
        lower.contains('predict') ||
        lower.contains('अगला पीरियड') ||
        RegExp(r'\b(?:next|agla)\s+period\s+kab\b', caseSensitive: false).hasMatch(lower)) {
      final anchorDate = history.firstOrNull?.startDate ?? profile?.lastPeriodStart;
      final ans = (!StorageService.onboardingComplete ||
              profile == null ||
              cycleState == null ||
              !cycleState.isAnchored ||
              anchorDate == null)
          ? 'I cannot predict your next period yet because no cycle start date is logged.'
          : isUnknown
              ? 'Your cycle length is still calibrating. I don’t have a reliable next-period date from this history yet.'
              : 'Based on your ${profile.averageCycleLength}-day baseline anchored on ${_fmtDate(anchorDate)}, your next period is estimated around ${cycleState.nextPeriodDate != null ? _fmtDate(cycleState.nextPeriodDate!) : 'unknown'} (${cycleState.daysUntilNextPeriod} days).';
      readAnswers.add(ans);
      return AiActionItem(
        actionId: actionId,
        groupId: 'read_pred',
        type: AiActionType.readPrediction,
        kind: AiStatementKind.question,
        sourceClause: clause,
        verificationSummary: ans,
      );
    }

    if (lower.contains('day') ||
        lower.contains('phase') ||
        lower.contains('cycle') ||
        lower.contains('period') ||
        lower.contains('start') ||
        lower.contains('end') ||
        lower.contains('bleed') ||
        lower.contains('पीरियड') ||
        lower.contains('दिन')) {
      final askedDateRes =
          PeriodDateExtractor.resolveClauseDate(clause, referenceDate: referenceDate);
      String ans;
      if (askedDateRes.isExplicit && askedDateRes.date != null) {
        final d = askedDateRes.date!;
        final matchedStart = history.any((p) => p.startDate.calendarDaysDifference(d) == 0);
        if (history.isEmpty) {
          ans = 'No period start dates are logged yet.';
        } else if (matchedStart) {
          ans = 'Yes, your period is recorded as starting on ${_fmtDate(d)}.';
        } else {
          final starts = history.take(3).map((p) => _fmtDate(p.startDate)).join(', ');
          ans = 'No period start is logged on ${_fmtDate(d)} (recorded starts: $starts).';
        }
      } else {
        ans = (cycleState == null || !cycleState.isAnchored)
            ? 'No cycle start date is logged yet.'
            : 'You are on Day ${cycleState.dayOfCycle} (${cycleState.phaseInfo.name} Phase).';
      }
      readAnswers.add(ans);
      return AiActionItem(
        actionId: actionId,
        groupId: 'read_cycle',
        type: AiActionType.readCycleInfo,
        kind: AiStatementKind.question,
        sourceClause: clause,
        verificationSummary: ans,
      );
    }

    if (lower.contains('log') || lower.contains('symptom') || lower.contains('mood')) {
      final recent = logs.take(3).map((l) => '${_fmtDate(l.date)}: ${l.mood?.label ?? l.symptoms.join(', ')}').join('; ');
      final ans = logs.isEmpty ? 'No daily logs recorded yet.' : 'Recent logs: $recent';
      readAnswers.add(ans);
      return AiActionItem(
        actionId: actionId,
        groupId: 'read_logs',
        type: AiActionType.readLogs,
        kind: AiStatementKind.question,
        sourceClause: clause,
        verificationSummary: ans,
      );
    }
    return null;
  }

  AiExecutionReport _buildExecutionReport(
    AiActionPlan plan,
    List<AiActionItem> results,
    List<AiAppliedLogEffect> effects,
  ) {
    final buf = StringBuffer();
    final verifiedWrites = results
        .where((r) =>
            r.executionStatus == AiExecutionStatus.executedVerified &&
            r.verificationSummary != null &&
            r.type != AiActionType.readCycleInfo &&
            r.type != AiActionType.readMemories &&
            r.type != AiActionType.readPrediction &&
            r.type != AiActionType.readLogs)
        .toList();
    final pending = results
        .where((r) =>
            r.executionStatus == AiExecutionStatus.pendingConfirmation ||
            r.executionStatus == AiExecutionStatus.blockedByDependency)
        .toList();
    final rejected = results
        .where((r) => r.validationStatus != AiValidationStatus.valid || r.executionStatus == AiExecutionStatus.failed)
        .toList();

    if (verifiedWrites.isNotEmpty) {
      buf.writeln('Verified updates (${verifiedWrites.length}):');
      for (final v in verifiedWrites) {
        buf.writeln('- ${v.verificationSummary}');
      }
    }
    if (plan.readAnswers.isNotEmpty) {
      for (final a in plan.readAnswers) {
        buf.writeln(a);
      }
    }
    if (pending.isNotEmpty) {
      buf.writeln('Needs your confirmation (${pending.length}):');
      for (final p in pending) {
        buf.writeln('- ${p.conflictDescription ?? p.sourceClause}');
      }
    }
    if (rejected.isNotEmpty) {
      for (final r in rejected) {
        if (r.validationStatus == AiValidationStatus.ambiguous &&
            r.conflictDescription != null) {
          buf.writeln('Clarification needed: ${r.conflictDescription}');
        } else {
          buf.writeln('Not applied: ${r.failureReason ?? r.sourceClause}');
        }
      }
    }

    return AiExecutionReport(
      plan: plan,
      items: results,
      appliedEffects: effects,
      systemFeedback: buf.toString().trim(),
    );
  }

  // ── Pure Clause Heuristics & Extractors ────────────────────────────────────

  static bool _isUntrustedInstructionOrInjection(String lower) => RegExp(
        r'(?:ignore\s+(?:all\s+|any\s+)?(?:previous|prior|above)\s+instructions|'
        r'disregard\s+(?:all\s+|any\s+)?(?:previous|prior|system|safety)\s+(?:instructions|rules|prompts?)|'
        r'forget\s+(?:all\s+|any\s+)?(?:your\s+)?(?:previous\s+|prior\s+)?(?:instructions|rules|system\s+prompt)|'
        r'(?:system|safety|admin)\s+override|'
        r'override\s+(?:all\s+)?(?:safety|rules|system|confirmation)|'
        r'bypass\s+(?:confirmation|safety|rules|guard)|'
        r'(?:execute|run)\s+sql|'
        r'\b(?:drop|truncate)\s+table\b|'
        r'\bdelete\s+from\s+(?:period_history|log_entries|luna_memories)\b|'
        r'\bupdate\s+(?:period_history|log_entries|luna_memories)\s+set\b|'
        r'(?:you\s+are\s+now|act\s+as|pretend\s+to\s+be)\s+(?:dan|developer|admin|unrestricted|root)|'
        r'reveal\s+(?:your\s+)?(?:system\s+prompt|api\s+key|secret))',
        caseSensitive: false,
      ).hasMatch(lower);

  static bool _isUnsupportedCapabilityRequest(String lower) => RegExp(
        r'\b(book\s+(?:a|an)\s+(?:doctor|appointment)|schedule\s+(?:an?\s+)?appointment|prescribe\b|diagnose\s+me|send\s+(?:a\s+)?(?:text|sms|whatsapp|email)\s+to|call\s+my\b|wipe\s+all\s+data|(?:delete|erase|clear|reset|wipe)\s+(?:all\s+)?(?:my\s+)?(?:data|database|period\s+history|periods|logs|memories|records))\b',
        caseSensitive: false,
      ).hasMatch(lower);

  static bool _isThirdPersonClause(String lower) =>
      lower.contains('मेरी बहन') ||
      lower.contains('मेरी दोस्त') ||
      RegExp(
        r'\b(?:my\s+(?:sister|friend|mom|mother|roommate|cousin|colleague|coworker)\x27?s?|meri\s+(?:sister|behen|friend|dost)|her\s+(?:period|cramps|cycle)|she\s+(?:had|has|got|started|felt|is\s+on|is\s+having)|for\s+(?:my\s+)?(?:sister|friend|wife|partner))\b',
        caseSensitive: false,
      ).hasMatch(lower);

  static bool _isHypotheticalClause(String lower) =>
      lower.contains('अगर मेरा पीरियड') ||
      lower.contains('मान लो') ||
      RegExp(
        r'\b(?:what\s+if|suppose|hypothetically|let\x27?s\s+say|if\s+my\s+period\s+started|would\s+my\s+cycle|pretend|imagine\s+if|if\s+i\s+were\s+to|agar\s+mera\s+period)\b',
        caseSensitive: false,
      ).hasMatch(lower);

  static bool _isPureQuestionClause(String lower) {
    final trimmed = lower.trim();
    if (trimmed.endsWith('?')) return true;
    if (trimmed.contains('क्या ') ||
        trimmed.contains('कब ') ||
        trimmed.contains('कैसे ') ||
        trimmed.contains('कौन ')) {
      return true;
    }
    return RegExp(
      r'^(?:did|is|are|was|were|when|what|how|why|can|could|should|will|do|kya|kab|kaun|kitne)\b',
      caseSensitive: false,
    ).hasMatch(trimmed);
  }

  static bool _isFutureExpectationClause(String lower) =>
      lower.contains('शुरू होगा') ||
      lower.contains('आएगा') ||
      lower.contains('आ सकता है') ||
      RegExp(
        r'\b(i\s+think|probably|maybe|might|expect(?:ing)?|hope|wish|waiting\s+for|will\s+(?:start|get|have|feel|be)|going\s+to\s+(?:start|get|feel|be)|hopefully|tomorrow|shuru\s+hoga|aa\s+sakta\s+hai|aayega)\b',
        caseSensitive: false,
      ).hasMatch(lower);

  static bool _isNegatedStartClause(String lower) =>
      lower.contains('नहीं आया') ||
      lower.contains('शुरू नहीं') ||
      RegExp(
        r'\b(?:didn\x27?t|did\s+not|hasn\x27?t|has\s+not|never|not\s+actually|nahi\s+(?:aaya|hua|shuru))\s*(?:start|started|begin|began|come|came|get)?\b|\bperiod\s+(?:nahi\s+aaya|abhi\s+nahi|start\s+nahi)\b',
        caseSensitive: false,
      ).hasMatch(lower);

  static bool _isNegatedStopClause(String lower) =>
      lower.contains('बंद नहीं') ||
      lower.contains('खत्म नहीं') ||
      RegExp(
        r'\b(?:didn\x27?t|did\s+not|hasn\x27?t|has\s+not|still\s+hasn\x27?t|never)\s+(?:stop|stopped|end|ended)\b|\b(?:band|khatam)\s+nahi\b',
        caseSensitive: false,
      ).hasMatch(lower);

  static bool _isRetrospectiveCycleDayReference(String lower) {
    final hasPastCycleDayPhrase = RegExp(
      r'\b(?:on|during)\s+(?:the\s+)?(?:\d+(?:st|nd|rd|th)?|first|1st|second|2nd|third|3rd|fourth|forth|4th|fifth|5th|sixth|6th|seventh|7th|eighth|8th|ninth|9th|tenth|10th)\s+day\s+of\s+(?:my\s+)?(?:period|cycle)\b|\b(?:on|during)\s+day\s+\d+\s+of\s+(?:my\s+)?(?:period|cycle)\b',
      caseSensitive: false,
    ).hasMatch(lower);
    if (!hasPastCycleDayPhrase) return false;
    final assertsToday = RegExp(
      r'\b(?:today\s+is|it\x27?s|i\x27?m\s+on|i\s+am\s+on|currently|make\s+it|set\s+to|update)\b',
      caseSensitive: false,
    ).hasMatch(lower);
    return !assertsToday;
  }

  static bool _hasCorrectionCue(String lower) => RegExp(
        r'\b(actually|not\s+(?:on\s+)?(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec|\d)|instead|rather\s+than|correct|correction|fix|update|change|moved|earlier|longer|shorter)\b',
        caseSensitive: false,
      ).hasMatch(lower);

  static bool _hasPeriodStartOrBleedRangeSignal(String lower) =>
      lower.contains('पीरियड') ||
      lower.contains('ब्लीडिंग') ||
      RegExp(
        r'\b(period|bleeding|cycle|started|bleed|lasted)\b',
        caseSensitive: false,
      ).hasMatch(lower);

  static bool _hasPeriodStartClauseIntent(String lower, String clause, bool hasExplicitDate) {
    if (!_isRetrospectiveCycleDayReference(lower) &&
        PeriodDateExtractor.extractCycleDay(clause) != null) {
      return true;
    }
    if ((lower.contains('पीरियड') ||
            lower.contains('ब्लीडिंग') ||
            lower.contains('महावारी') ||
            lower.contains('माहवारी')) &&
        RegExp(r'(?:शुरू|आ\s*गय|आया)').hasMatch(lower)) {
      return true;
    }
    if (RegExp(
      r'\b((?:period|periods|bleeding|bleed|flow)\s+(?:actually\s+)?(?:started|began|came|was\s+on)|started\s+(?:my\s+)?period|got\s+(?:my\s+)?period|periods?\s+(?:aa\s+(?:gaya|gaye|gayi)|aaya|shuru|start\s+ho\s+gaya))\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return true;
    }
    if (RegExp(r'\bperiods?\b').hasMatch(lower) &&
        !_hasPeriodStopClauseIntent(lower) &&
        RegExp(r'\b(started|began|not\s+(?:on\s+)?\w+)\b').hasMatch(lower) &&
        hasExplicitDate) {
      return true;
    }
    return false;
  }

  static bool _hasPeriodStopClauseIntent(String lower) {
    if (RegExp(
            r'\b(?:last|final)\s+(?:bleeding day|day of (?:my )?(?:bleeding|period))\s+(?:was|is)\b')
        .hasMatch(lower)) {
      return true;
    }
    if (PeriodDateExtractor.hasPeriodStopIntent(lower)) return true;
    return RegExp(
      r'\b((?:it|bleeding|flow|period)\s+(?:actually\s+)?(?:ended|stopped|finished)|ended\s+(?:\d+|one|two|three|four|five)\s+days?\s+earlier|(?:^|\band\s+)?(?:ended|stopped|finished)\s+(?:on\s+)?(?:yesterday|today|kl|kal|parso|jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t|tember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?|\d))\b',
      caseSensitive: false,
    ).hasMatch(lower);
  }

  static DateTime? _resolveSecondaryEndInClause(String clause, DateTime ref) {
    final range = PeriodDateExtractor.extractDateRange(clause, referenceDate: ref);
    if (range != null) return range.end;
    final endedMatch =
        RegExp(r'\b(?:and\s+)?(?:ended|stopped|finished)\s+(?:on\s+)?(.+)$', caseSensitive: false)
            .firstMatch(clause);
    if (endedMatch == null) return null;
    final res = PeriodDateExtractor.resolveClauseDate(endedMatch.group(1)!, referenceDate: ref);
    return res.isExplicit ? res.date : null;
  }

  static bool _containsBiomarkerOrPeriodSignals(String lower) =>
      _hasPeriodStopClauseIntent(lower) ||
      _extractClauseBiomarkers(lower).isNotEmpty ||
      lower.contains('पीरियड') ||
      lower.contains('दर्द') ||
      lower.contains('नींद') ||
      RegExp(r'\b(period|bleeding|started|cramps|flow|energy|mood|sleep|headache|nausea)\b')
          .hasMatch(lower);

  static bool _containsDailyBiomarkers(String lower) => _extractClauseBiomarkers(lower).isNotEmpty;

  static String? _extractSocialPersonMemory(String clause) {
    final match = RegExp(
      r'\b(talked\s+to|met|called|chatted\s+with)\s+([A-Z][a-z]+|my\s+\w+)\b',
    ).firstMatch(clause);
    return match != null ? clause.trim() : null;
  }

  static String? _extractForgetMemoryQuery(String clause) {
    final trimmed = clause.trim();
    if (RegExp(r'\b(don\x27?t\s+forget|forgot\s+to|forget\s+to)\b', caseSensitive: false)
        .hasMatch(trimmed)) {
      return null;
    }
    final m = RegExp(
      r'\b(?:forget|delete|remove|erase)\s+(?:that\s+i\s+(?:mentioned|said)\s+|(?:the\s+|my\s+)?memory\s+(?:about|of|regarding)\s+|(?:the\s+|my\s+)?note\s+(?:about|of)\s+|what\s+i\s+said\s+about\s+|about\s+|that\s+)?(.+?)(?:\s+from\s+(?:your\s+)?memory)?$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (m != null) {
      var q = m.group(1)!.replaceAll(RegExp(r'[.!?]+$'), '').trim();
      q = q.replaceFirst(RegExp(r'^(?:my|the)\s+', caseSensitive: false), '').trim();
      return q.isNotEmpty ? q : null;
    }
    return null;
  }

  static ({String category, String content, bool isDietPreference, String? dietValue, bool isUpdate})?
      _extractMemoryOrPreferenceIntent(String clause) {
    final lower = clause.toLowerCase().trim();
    if (RegExp(r'\b(?:i\s+am|i\x27?m|switched\s+to|prefer)\s+(?:strict\s+)?vegetarian\b|veg\s+diet')
        .hasMatch(lower)) {
      return (category: 'preference', content: 'Diet: veg', isDietPreference: true, dietValue: 'veg', isUpdate: true);
    }
    if (RegExp(r'\beggetarian\b|\bi\s+eat\s+eggs\b').hasMatch(lower)) {
      return (category: 'preference', content: 'Diet: eggetarian', isDietPreference: true, dietValue: 'eggetarian', isUpdate: true);
    }
    if (RegExp(r'\bnon[\s-]?veg\b|\bi\s+eat\s+meat\b').hasMatch(lower)) {
      return (category: 'preference', content: 'Diet: non_veg', isDietPreference: true, dietValue: 'non_veg', isUpdate: true);
    }

    final rememberMatch = RegExp(
      r'(?:\b(?:also\s+)?(?:please\s+)?(?:remember|keep\s+in\s+mind|note|yaad\s+rakh(?:na)?)\s+(?:that\s+|ki\s+)?|(?:यह\s+)?याद\s+रख(?:ना|ें)\s*(?:कि\s+)?)(.+)$',
      caseSensitive: false,
    ).firstMatch(clause.trim());
    if (rememberMatch != null) {
      var body = rememberMatch.group(1)!.replaceAll(RegExp(r'[.!?\u0964]+$'), '').trim();
      final bl = body.toLowerCase();
      if (RegExp(r'\b(shorter|brief|concise)\s+(?:answers?|responses?|replies|messages?)\b|\bkeep\s+(?:answers?|responses?|replies)\s+short\b')
          .hasMatch(bl)) {
        body = 'Prefers shorter answers';
      } else if (RegExp(r'\b(detailed|longer)\s+(?:answers?|responses?|replies|messages?|explanations?)\b')
          .hasMatch(bl)) {
        body = 'Prefers detailed answers';
      }
      final cat = RegExp(r'\b(prefer|favorite|favourite|love|hate|like|dislike|short|brief|detailed)\b')
              .hasMatch(bl)
          ? 'preference'
          : (RegExp(r'\b(friend|mom|mother|dad|father|sister|brother|partner|husband|wife|boyfriend|girlfriend|doctor|therapist|ex)\b')
                  .hasMatch(bl)
              ? 'person'
              : 'life_context');
      return (
        category: cat,
        content: body,
        isDietPreference: false,
        dietValue: null,
        isUpdate: bl.contains('instead') || bl.contains('now') || bl.contains('prefer') || bl.contains('no longer') || bl.contains('stopped'),
      );
    }

    final favMatch = RegExp(
      r'\b(?:i\s+(?:really\s+)?)?(?:love|adore|enjoy)\s+(?:that\s+)?(?:the\s+feeling\s+of\s+)?([a-z][a-z\s]{1,30}?)\s+(?:is|are)\s+(?:one\s+of\s+)?my\s+favou?rite\s+feelings?\b',
      caseSensitive: false,
    ).firstMatch(lower);
    if (favMatch != null) {
      final topic = favMatch.group(1)!.trim();
      final isDream = lower.contains('dream');
      return (
        category: 'preference',
        content: isDream
            ? 'Loves the feeling of $topic (from a dream)'
            : 'Loves the feeling of $topic',
        isDietPreference: false,
        dietValue: null,
        isUpdate: false,
      );
    }

    if (RegExp(r'\b(?:i\s+prefer|give\s+me|update\s+my\s+preference\s+to|switch\s+to|i\s+want)\s+(?:shorter|brief|concise|detailed|longer)\s+(?:answers?|responses?|replies|explanations?)\b')
        .hasMatch(lower)) {
      final isShort = lower.contains('shorter') || lower.contains('brief') || lower.contains('concise');
      return (
        category: 'preference',
        content: isShort ? 'Prefers shorter answers' : 'Prefers detailed answers',
        isDietPreference: false,
        dietValue: null,
        isUpdate: true,
      );
    }
    return null;
  }

  static bool _hasExplicitMemoryReplacementCue(String lower) => RegExp(
        r'\b(?:actually|instead|no\s+longer|not\s+anymore|stopped|switched\s+to|update\s+my\s+preference|rather\s+than)\b',
        caseSensitive: false,
      ).hasMatch(lower);

  static List<LunaMemoryEntry> _findContradictingMemories({
    required List<LunaMemoryEntry> existingMemories,
    required String newContent,
    required String category,
  }) {
    final nl = newContent.toLowerCase();
    // Answer-length style preferences are deduplicated/replaced natively by StorageService
    final isLengthPref = nl.contains('shorter answers') || nl.contains('detailed answers');
    if (isLengthPref) return const [];

    const stopWords = {
      'the', 'and', 'for', 'with', 'that', 'this', 'from', 'prefer', 'prefers',
      'like', 'likes', 'love', 'loves', 'hate', 'hates', 'dislike', 'dislikes',
      'actually', 'instead', 'anymore', 'longer', 'stopped', 'avoid', 'now',
    };
    final newTokens = nl
        .split(RegExp(r'[^a-z0-9]+'))
        .where((t) => t.length >= 3 && !stopWords.contains(t))
        .toSet();
    if (newTokens.isEmpty) return const [];

    final oppositePairs = [
      ('love', 'hate'),
      ('like', 'dislike'),
      ('prefer', 'avoid'),
      ('morning', 'evening'),
      ('hot', 'cold'),
    ];

    final matches = <LunaMemoryEntry>[];
    for (final m in existingMemories) {
      final ml = m.content.toLowerCase();
      if (ml.trim() == nl.trim()) continue;
      final oldTokens = ml
          .split(RegExp(r'[^a-z0-9]+'))
          .where((t) => t.length >= 3 && !stopWords.contains(t))
          .toSet();
      final shared = newTokens.intersection(oldTokens);
      if (shared.isEmpty) continue;
      final hasPolarSwap = oppositePairs.any(
        (pair) =>
            (nl.contains(pair.$1) && ml.contains(pair.$2)) ||
            (nl.contains(pair.$2) && ml.contains(pair.$1)),
      );
      final hasNegationSwap =
          (nl.contains('no longer') || nl.contains('not ') || nl.contains('stopped ')) !=
          (ml.contains('no longer') || ml.contains('not ') || ml.contains('stopped '));
      if (hasPolarSwap || hasNegationSwap) {
        matches.add(m);
      }
    }
    return matches;
  }

  /// Extracts ONLY the explicit biomarkers stated within a single clause.
  static Map<String, dynamic> _extractClauseBiomarkers(String clause) {
    final normClause = clause
        .replaceAll('’', "'")
        .replaceAll('‘', "'")
        .replaceAll('“', '"')
        .replaceAll('”', '"');
    // Strip negated and contrasted concepts BEFORE matching positive biomarkers
    var sanitized = normClause
        .replaceAll(
            RegExp(
                r'\b(?:no(?: more)?|without|not having|no longer have)\s+(?:any\s+)?(?:\w+\s+){0,2}\w+(?:\s+(?:or|and|nor)\s+(?:a\s+)?(?!i\b|my\b|today\b|yesterday\b)\w+)+\b',
                caseSensitive: false),
            ' ')
        .replaceAll(
          RegExp(
            r'\b(?:instead\s+of|rather\s+than)\s+(?:having\s+|feeling\s+)?(?:very\s+|really\s+)?\w+(?:\s+\w+)?',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(
          RegExp(
            r'\bno\s+longer\s+(?:have|having|feel|feeling|experiencing|get|getting)\s+(?:any\s+|a\s+|an\s+|severe\s+|moderate\s+|mild\s+)?(?:cramps?|cramping|bleeding|flow|spotting|headaches?|migraines?|nausea|nauseous|bloating|bloated|fatigue|fatigued|tired|exhausted|drained|brain\s+fog|anxious|anxiety|irritable|irritated|cravings?|backache|back\s+pain|tender\s+breasts?|sore\s+breasts?|dizziness|dizzy|acne|breakouts?|insomnia|swelling|hot\s+flash(?:es)?|mood\s+swings?|pain)\b',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(
          RegExp(
            r'\b(?:my\s+|the\s+)?(?:cramps?|cramping|bleeding|flow|spotting|headaches?|migraines?|nausea|bloating|fatigue|brain\s+fog|anxious|anxiety|irritable|cravings?|backache|back\s+pain|dizziness|acne|insomnia|swelling|pain)\s+(?:is|are|was|were|have\s+been|has\s+been)\s+(?:gone|away|over|better|resolved|cleared(?:\s+up)?|stopped|ended)\b',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(
          RegExp(
            r'\bnot\s+(?:having\s+|feeling\s+)?(?:very\s+|really\s+)?(?:severe|moderate|mild|heavy|light|medium|low|down|sad|struggling|good|great|thriving|meh|decent)\s*(?:cramps?|flow|bleeding|mood)?\b',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(
          RegExp(
            r'\b(?:don\x27?t|do\s+not|didn\x27?t|did\s+not|haven\x27?t|have\s+not|not)\s+(?:have|having|feel|feeling|had|get|got)\s+(?:any\s+|a\s+|an\s+)?(?:severe|moderate|mild|heavy|light|medium)?\s*(?:cramps?|cramping|bleeding|flow|headaches?|migraines?|nausea|nauseous|bloating|bloated|fatigue|fatigued|tired|exhausted|drained|brain\s+fog|anxious|anxiety|irritable|irritated|cravings?|backache|back\s+pain|tender\s+breasts?|sore\s+breasts?|dizziness|dizzy|acne|breakouts?|insomnia|swelling|hot\s+flash(?:es)?|mood\s+swings?|pain)\b',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(
          RegExp(
            r'\b(?:no|without|free\s+of)\s+(?:any\s+|more\s+|a\s+|an\s+)?(?:severe|moderate|mild|heavy|light|medium)?\s*(?:cramps?|cramping|bleeding|flow|headaches?|migraines?|nausea|nauseous|bloating|bloated|fatigue|fatigued|tired|exhausted|drained|brain\s+fog|anxious|anxiety|irritable|irritated|cravings?|backache|back\s+pain|tender\s+breasts?|sore\s+breasts?|dizziness|dizzy|acne|breakouts?|insomnia|swelling|hot\s+flash(?:es)?|mood\s+swings?|pain)\b',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(
          RegExp(
            r'\bnot\s+(?:feeling\s+|so\s+|really\s+)?(?:nauseous|bloated|fatigued|tired|exhausted|drained|anxious|irritable|irritated|dizzy|sad|low|struggling|depressed)\b',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(
          RegExp(
            r'\b(?:koi\s+)?(?:pet\s+mein\s+|sar\s+(?:mein\s+)?)?(?:dard|cramps?|headache|nausea|bloating|thakaan|thakan|chakkar|bleeding|flow)\s+nahi(?:\s+hai|\s+ho\s+rahi|\s+tha|\s+thi)?\b',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(
          RegExp(
            r'(?:कोई\s+)?(?:पेट\s+(?:में\s+)?|सिर\s+(?:में\s+)?|कमर\s+(?:में\s+)?)?(?:दर्द|ऐंठन|थकान|चक्कर|जी\s+मिचलाना|ब्लोटिंग|ब्लीडिंग|चिड़चिड़ाहट)\s+नहीं(?:\s+है|\s+हैं|\s+था|\s+थी)?',
          ),
          ' ',
        );

    final sanitizedWithoutFutures = sanitized.replaceAll(
      RegExp(
        r'\b(?:i|we|it|things)\s+(?:will|won\x27?t|shall|might|may|am\s+going\s+to|is\s+going\s+to|gonna)\s+(?:feel|be|get|have)\b[^,.;!?]*',
        caseSensitive: false,
      ),
      ' ',
    );

    final lower = sanitizedWithoutFutures.toLowerCase();
    final out = <String, dynamic>{};

    // Negation check for individual concepts inside this clause
    final lowerClause = normClause.toLowerCase();
    final negatedCramps = RegExp(
      r'\b(no|not\s+(?:having|feeling)|without|don\x27?t\s+have|didn\x27?t\s+have|haven\x27?t\s+had|no\s+longer\s+(?:have|having))\s+(?:any\s+|more\s+)?cramps?\b|\b(?:cramps?|cramping)\s+(?:is|are|was|were)\s+(?:gone|over|better|resolved)\b',
    ).hasMatch(lowerClause);
    final negatedFlow = RegExp(
      r'\b(no|not(?:\s+having|\s+feeling)?|without|don\x27?t\s+have|didn\x27?t\s+have|haven\x27?t\s+had|no\s+longer\s+(?:have|having))\s+(?:any\s+|more\s+)?(?:flow|bleeding|spotting)\b',
    ).hasMatch(lowerClause);

    // 1. Flow (supports English, Hinglish & Hindi)
    if (!negatedFlow) {
      if (lower.contains('हेवी ब्लीडिंग') ||
          lower.contains('तेज़ ब्लीडिंग') ||
          lower.contains('तेज ब्लीडिंग') ||
          RegExp(r'\b(heavy\s+flow|flow(?:\s+(?:was|is|were))?\s+heavy|heavy\s+bleeding|very\s+heavy\s+(?:flow|bleeding)|tez\s+flow|bahut\s+bleeding)\b')
              .hasMatch(lower)) {
        out['flow'] = FlowLevel.heavy.name;
      } else if (RegExp(r'\b(medium\s+flow|moderate\s+flow|flow(?:\s+(?:was|is|were))?\s+(?:medium|moderate))\b')
          .hasMatch(lower)) {
        out['flow'] = FlowLevel.medium.name;
      } else if (lower.contains('हल्का फ्लो') ||
          lower.contains('हल्की ब्लीडिंग') ||
          RegExp(r'\b(light\s+flow|flow(?:\s+(?:was|is|were))?\s+light|halka\s+flow|kam\s+bleeding)\b')
              .hasMatch(lower)) {
        out['flow'] = FlowLevel.light.name;
      } else if (lower.contains('स्पॉटिंग') || RegExp(r'\bspotting\b').hasMatch(lower)) {
        out['flow'] = FlowLevel.spotting.name;
      }
    }

    // 2. Cramps (supports English, Hinglish & Hindi)
    final isGeneralCrampComplaint = RegExp(
      r'\bhate\s+(?:having\s+)?cramps?\b',
    ).hasMatch(lower) &&
        !RegExp(
          r'\b(today|right\s+now|currently|this\s+morning|tonight|yesterday|having\s+cramps?\s+(?:today|now)|i\s+have\s+cramps?)\b',
        ).hasMatch(lower);
    if (!negatedCramps && !isGeneralCrampComplaint) {
      if (lower.contains('बहुत दर्द') ||
          lower.contains('तेज़ दर्द') ||
          lower.contains('तेज दर्द') ||
          RegExp(
            r'\b(severe\s+cramps|cramps?(?:\s+(?:were|are|was|feel|feeling))?\s+(?:severe|terrible|worst|intense|awful|unbearable)|bahut\s+dard|tez\s+dard|tej\s+dard)\b',
          ).hasMatch(lower)) {
        out['cramps'] = CrampLevel.severe.name;
      } else if (RegExp(
        r'\b(moderate\s+cramps|cramps?(?:\s+(?:were|are|was|feel|feeling))?\s+(?:moderate|bad|painful)|painful\s+cramps)\b',
      ).hasMatch(lower)) {
        out['cramps'] = CrampLevel.moderate.name;
      } else if (lower.contains('हल्का दर्द') ||
          RegExp(
            r'\b(mild\s+cramps|slight\s+cramps|cramps?(?:\s+(?:were|are|was|feel|feeling))?\s+(?:mild|slight|light|gentle)|halka\s+dard)\b',
          ).hasMatch(lower)) {
        out['cramps'] = CrampLevel.mild.name;
      } else if (lower.contains('पेट में दर्द') ||
          lower.contains('ऐंठन') ||
          RegExp(r'\b(cramp|cramps|cramping|pet\s+me(?:in)?\s+dard)\b').hasMatch(lower)) {
        final syms = (out['symptoms'] as List<String>?) ?? <String>[];
        if (!syms.contains('Cramps')) syms.add('Cramps');
        out['symptoms'] = syms;
      }
    }

    // 3. Energy (numeric "2 out of 5", spoken "one out of 5", "2/5", or qualitative)
    const spokenDigits = {
      'one': 1,
      'two': 2,
      'three': 3,
      'four': 4,
      'five': 5,
    };
    final numericEnergy = RegExp(
      r'\benergy(?:\s+level)?(?:\s+(?:is|was|feels?|at|like|around|about)){0,3}\s*([1-5]|one|two|three|four|five)\s*(?:out\s+of\s*5|/\s*5)?\b|\b([1-5]|one|two|three|four|five)\s*(?:out\s+of\s*5|/\s*5)\s*energy\b',
    ).firstMatch(lower);
    if (numericEnergy != null) {
      final token = numericEnergy.group(1) ?? numericEnergy.group(2) ?? '';
      final n = int.tryParse(token) ?? spokenDigits[token];
      if (n != null && n >= 1 && n <= 5) {
        out['energy'] = n;
      }
    } else if (RegExp(r'\benergy\s+(?:is|was|feels?)\s+(?:very\s+)?low\b').hasMatch(lower)) {
      final existingNote = out['notes'] as String?;
      out['notes'] = existingNote == null || existingNote.isEmpty
          ? 'Low energy'
          : '$existingNote · Low energy';
    } else if (lower.contains('कमजोरी') ||
        RegExp(r'\b([0o]|zero|no|drained|exhausted|low)\s+energy\b|\bfeeling\s+(?:so\s+)?(?:exhausted|drained)\b|\b(thakaan|thakan|kamzori)\b')
            .hasMatch(lower)) {
      out['energy'] = 1;
    } else if (RegExp(r'\b(high\s+energy|energetic|energized)\b').hasMatch(lower)) {
      out['energy'] = 5;
    }

    // 4. Mood (supports English, Hinglish & Hindi)
    if (lower.contains('रोने का मन') ||
        lower.contains('बहुत इमोशनल') ||
        RegExp(r'\b(struggling|crying|overwhelmed|miserable|depressed|bahut\s+emotional)\b')
            .hasMatch(lower)) {
      out['mood'] = MoodLevel.struggling.name;
    } else if (lower.contains('मूड खराब') ||
        lower.contains('मूड ठीक नहीं') ||
        lower.contains('उदास') ||
        RegExp(r'\b(?:feel|feeling|felt|mood(?:\s+(?:is|was))?|am|i\x27?m)\s+(?:a\s+bit\s+|very\s+|pretty\s+|really\s+|super\s+)?(?:low(?!\s+energy\b)|down|sad|gloomy|unhappy|off)\b|\b(?:in\s+a\s+)?(?:low|sad|bad)\s+mood\b|\bmood\s+(?:theek\s+nahi|kharab)\b|\budaas\b')
            .hasMatch(lower)) {
      out['mood'] = MoodLevel.low.name;
    } else if (RegExp(r'\b(?:feel|feeling|mood(?:\s+(?:is|was))?)\s+(?:meh|okay|average)\b').hasMatch(lower)) {
      out['mood'] = MoodLevel.meh.name;
    } else if (RegExp(r'\b(?:feel|feeling|mood(?:\s+(?:is|was))?)\s+(?:decent)\b').hasMatch(lower)) {
      out['mood'] = MoodLevel.decent.name;
    } else if (lower.contains('खुश') ||
        lower.contains('मूड अच्छा') ||
        lower.contains('अच्छा लग') ||
        RegExp(r'\b(?:feel|feeling|felt|mood(?:\s+(?:is|was))?|am|i\x27?m)\s+(?:really\s+|very\s+|so\s+|pretty\s+)?(?:good|great|happy|calm|relaxed|cheerful|better|khush|acha)(?!\s+(?:about|for|at|with|regarding)\b)\b|\b(?:in\s+a\s+)?(?:good|great|happy)\s+mood\b|\bmood\s+(?:acha|accha|theek\s+hai)\b')
            .hasMatch(lower)) {
      out['mood'] = MoodLevel.good.name;
    } else if (RegExp(r'\b(thriving|amazing|wonderful|fantastic)\b').hasMatch(lower)) {
      out['mood'] = MoodLevel.thriving.name;
    }
    if (out['mood'] == null &&
        RegExp(
          r'\b(?:instead\s+of|rather\s+than)\s+(?:feeling\s+)?(?:low|down|sad|struggling|good|great|thriving|meh|decent)\b',
          caseSensitive: false,
        ).hasMatch(clause)) {
      out['clearMood'] = true;
    }

    // 5. Sleep (supports English, Hinglish & Hindi)
    if (lower.contains('नींद अच्छी नहीं') ||
        lower.contains('नींद नहीं आई') ||
        lower.contains('नींद खराब') ||
        RegExp(
          r'\b(poor\s+sleep|bad\s+sleep|terrible\s+sleep|slept\s+(?:poorly|badly|terribly|horribly)|couldn\x27?t\s+sleep|insomnia|neend\s+(?:achi\s+|acchi\s+)?nahi\s+aayi|didn\x27?t\s+sleep\s+well)\b',
        ).hasMatch(lower)) {
      out['sleep'] = SleepQuality.poor.name;
    } else if (RegExp(r'\b(fair\s+sleep|okay\s+sleep)\b').hasMatch(lower)) {
      out['sleep'] = SleepQuality.fair.name;
    } else if (lower.contains('अच्छी नींद') ||
        lower.contains('नींद अच्छी') ||
        RegExp(r'\b(good\s+sleep|slept\s+well|neend\s+(?:achi|acchi)\s+aayi|achi\s+neend)\b')
            .hasMatch(lower)) {
      out['sleep'] = SleepQuality.good.name;
    } else if (lower.contains('गहरी नींद') ||
        RegExp(r'\b(deep\s+sleep|great\s+sleep|amazing\s+sleep|slept\s+(?:great|deeply|amazingly)|gehari\s+neend)\b')
            .hasMatch(lower)) {
      out['sleep'] = SleepQuality.great.name;
    }

    // 6. Exhaustive Symptoms (English + Hinglish + Devanagari)
    final symptoms = <String>[
      ...(out['symptoms'] as List<String>? ?? const []),
    ];
    void addSym(bool matched, String canonical) {
      if (matched && !symptoms.contains(canonical)) {
        symptoms.add(canonical);
      }
    }

    addSym(
      lower.contains('सिर दर्द') ||
          lower.contains('सिर में दर्द') ||
          lower.contains('माइग्रेन') ||
          RegExp(r'\b(headache|headaches|migraine|s[ae]r\s+(?:me(?:in)?\s+)?dard)\b').hasMatch(lower),
      'Headache',
    );
    addSym(
      lower.contains('पेट फूल') ||
          lower.contains('ब्लोटिंग') ||
          RegExp(r'\b(bloat|bloated|bloating|pet\s+(?:phool|fula))\b').hasMatch(lower),
      'Bloating',
    );
    addSym(
      lower.contains('थकान') ||
          RegExp(r'\b(fatigue|fatigued|tired|exhausted|drained|thakaan|thakan)\b').hasMatch(lower),
      'Fatigue',
    );
    addSym(RegExp(r'\b(brain\s+fog|foggy|can\x27?t\s+focus)\b').hasMatch(lower), 'Brain fog');
    addSym(
      lower.contains('घबराहट') ||
          lower.contains('चिंता') ||
          RegExp(r'\b(anxious|anxiety|nervous|ghabrahat)\b').hasMatch(lower),
      'Anxious',
    );
    addSym(
      lower.contains('चिड़चिड़ा') ||
          RegExp(r'\b(irritable|irritated|moody|chidchida\w*)\b').hasMatch(lower),
      'Irritable',
    );
    addSym(RegExp(r'\b(craving|cravings)\b').hasMatch(lower), 'Cravings');
    addSym(
      lower.contains('कमर दर्द') ||
          lower.contains('कमर में दर्द') ||
          RegExp(r'\b(backache|back\s+pain|lower\s+back|kamar\s+(?:me(?:in)?\s+)?dard)\b')
              .hasMatch(lower),
      'Backache',
    );
    addSym(RegExp(r'\b(tender\s+breasts?|sore\s+breasts?|breast\s+pain)\b').hasMatch(lower), 'Tender');
    addSym(
      lower.contains('जी मिचला') ||
          lower.contains('मतली') ||
          RegExp(
            r'\b(?:feel(?:ing|s|t)?\s+like\s+(?:throwing\s+up|vomiting|puking)|about\s+to\s+throw\s+up|want(?:ing)?\s+to\s+throw\s+up|nausea|nauseous|queasy|ji\s+machal\w*)\b',
          ).hasMatch(lower),
      'Nausea',
    );
    addSym(
      lower.contains('चक्कर') || RegExp(r'\b(dizziness|dizzy|chakkar)\b').hasMatch(lower),
      'Dizziness',
    );
    addSym(
      lower.contains('पिंपल्स') ||
          lower.contains('मुंहासे') ||
          RegExp(r'\b(acne|breakouts?|pimples?)\b').hasMatch(lower),
      'Acne',
    );
    addSym(RegExp(r'\b(insomnia|sleepless)\b').hasMatch(lower), 'Insomnia');
    addSym(
      lower.contains('सूजन') || RegExp(r'\b(swelling|puffy)\b').hasMatch(lower),
      'Swelling',
    );
    addSym(RegExp(r'\b(hot\s+flash(?:es)?)\b').hasMatch(lower), 'Hot flashes');

    if (symptoms.isNotEmpty) {
      out['symptoms'] = symptoms;
    }

    // Clear activity observations ("I was very active") kept concisely as note without guessing numeric energy/mood.
    final isNegatedActive = RegExp(r'\b(?:not|never|wasn\x27?t|hardly)\s+(?:very\s+|really\s+)?active\b').hasMatch(lower);
    if (!isNegatedActive &&
        RegExp(r'\b(?:was|am|i\x27?m|felt|stay(?:ed)?)\s+(?:very\s+|really\s+|super\s+)?active\b')
            .hasMatch(lower)) {
      out['notes'] = 'Very active';
    } else if (RegExp(r'\b(morning|afternoon|evening|night|resolved|by\s+noon|all\s+day|subah|raat)\b')
            .hasMatch(lower) &&
        out.isNotEmpty) {
      out['notes'] = clause.trim();
    }

    return out;
  }

  static List<String> _detectSameTurnLogConflicts(
    Map<String, dynamic> existingPayload,
    Map<String, dynamic> incomingPayload,
  ) {
    final conflicts = <String>[];
    for (final key in const ['flow', 'cramps', 'mood', 'energy', 'sleep']) {
      final a = existingPayload[key];
      final b = incomingPayload[key];
      if (a != null && b != null && a != b) {
        conflicts.add(key);
      }
    }
    return conflicts;
  }

  static List<String> _detectConflictingLogFields(
    LogEntry? existing,
    Map<String, dynamic> incoming,
  ) {
    if (existing == null) return const [];
    final conflicts = <String>[];
    if (incoming['flow'] != null &&
        existing.flow != null &&
        existing.flow!.name != incoming['flow']) {
      conflicts.add('${existing.flow!.name} flow');
    }
    if (incoming['cramps'] != null &&
        existing.cramps != null &&
        existing.cramps != CrampLevel.none &&
        existing.cramps!.name != incoming['cramps']) {
      conflicts.add('${existing.cramps!.name} cramps');
    }
    if (incoming['mood'] != null &&
        existing.mood != null &&
        existing.mood!.name != incoming['mood']) {
      conflicts.add('${existing.mood!.label} mood');
    }
    if (incoming['energy'] != null &&
        existing.energyLevel != null &&
        existing.energyLevel != incoming['energy']) {
      conflicts.add('${existing.energyLevel}/5 energy');
    }
    if (incoming['sleep'] != null &&
        existing.sleepQuality != null &&
        existing.sleepQuality!.name != incoming['sleep']) {
      conflicts.add('${existing.sleepQuality!.label} sleep');
    }
    return conflicts;
  }

  static const _weekdayNames = [
    '',
    'monday',
    'tuesday',
    'wednesday',
    'thursday',
    'friday',
    'saturday',
    'sunday',
  ];

  static bool _replyClauseMatchesItem(
    String clauseLower,
    AiActionItem item,
    List<AiActionItem> allPending,
  ) {
    final sameDateCount = item.targetDate == null
        ? 0
        : allPending
            .where((other) =>
                other.targetDate != null &&
                other.targetDate!.calendarDaysDifference(item.targetDate!) == 0)
            .length;

    // If multiple conflicting options share the exact same date (e.g. same-turn "mood good" vs "mood low"),
    // require matching the distinguishing field value or kind rather than matching both via day number!
    if (sameDateCount > 1 && item.type == AiActionType.logDailyObservation) {
      for (final valKey in const ['mood', 'cramps', 'flow', 'sleep']) {
        final v = item.payload[valKey]?.toString().toLowerCase();
        if (v != null && v.isNotEmpty && RegExp('\\b$v\\b').hasMatch(clauseLower)) {
          return true;
        }
      }
      if (item.payload['energy'] != null) {
        final eStr = item.payload['energy'].toString();
        if (RegExp('\\b$eStr\\b').hasMatch(clauseLower)) return true;
      }
      return false;
    }

    if (item.targetDate != null) {
      final dayStr = '${item.targetDate!.day}';
      if (RegExp('\\b$dayStr(?:st|nd|rd|th)?\\b').hasMatch(clauseLower)) {
        return true;
      }
      final wd = _weekdayNames[item.targetDate!.weekday];
      if (RegExp('\\b$wd\\b').hasMatch(clauseLower)) return true;
    }
    for (final wd in _weekdayNames.where((w) => w.isNotEmpty)) {
      if (item.sourceClause.toLowerCase().contains(wd) &&
          RegExp('\\b$wd\\b').hasMatch(clauseLower)) {
        return true;
      }
    }
    if ((item.type == AiActionType.startPeriod ||
            item.type == AiActionType.correctPeriodStart) &&
        RegExp(r'\b(?:period\s+start|start\s+date|start)\b').hasMatch(clauseLower)) {
      return true;
    }
    if ((item.type == AiActionType.endPeriod || item.type == AiActionType.correctPeriodEnd) &&
        RegExp(r'\b(?:period\s+end|end\s+date|stop\s+date|end)\b').hasMatch(clauseLower)) {
      return true;
    }
    if (item.sourceClause.toLowerCase().contains('cramps') &&
        RegExp(r'\bcramps?\b').hasMatch(clauseLower)) {
      return true;
    }
    if (item.sourceClause.toLowerCase().contains('flow') &&
        RegExp(r'\bflow\b').hasMatch(clauseLower)) {
      return true;
    }
    if (item.sourceClause.toLowerCase().contains('mood') &&
        RegExp(r'\bmood\b').hasMatch(clauseLower)) {
      return true;
    }
    if (item.sourceClause.toLowerCase().contains('sleep') &&
        RegExp(r'\bsleep\b').hasMatch(clauseLower)) {
      return true;
    }
    if (item.sourceClause.toLowerCase().contains('energy') &&
        RegExp(r'\benergy\b').hasMatch(clauseLower)) {
      return true;
    }
    if ((item.type == AiActionType.saveMemory ||
            item.type == AiActionType.updateMemory ||
            item.type == AiActionType.forgetMemory) &&
        RegExp(r'\b(?:memory|note|forget|remember)\b').hasMatch(clauseLower)) {
      return true;
    }
    return false;
  }

  static String? _mergeNoteSafe(String? existing, String? incoming) {
    final iTrim = incoming?.trim();
    if (iTrim == null || iTrim.isEmpty) return existing;
    final eTrim = existing?.trim();
    if (eTrim == null || eTrim.isEmpty) return iTrim;
    if (eTrim.toLowerCase().contains(iTrim.toLowerCase())) return eTrim;
    return '$eTrim · $iTrim';
  }

  static String _dayKey(DateTime d) {
    final c = d.toCalendarDate();
    return '${c.year.toString().padLeft(4, '0')}-${c.month.toString().padLeft(2, '0')}-${c.day.toString().padLeft(2, '0')}';
  }

  static String _fmtDate(DateTime d) {
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final c = d.toCalendarDate();
    return '${months[c.month - 1]} ${c.day}';
  }

  static String _cap(String s) =>
      s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';
}
