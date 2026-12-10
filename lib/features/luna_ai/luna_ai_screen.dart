import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import '../../core/theme/luna_tokens.dart';
import '../../core/constants/phase_constants.dart';
import '../../core/models/log_entry.dart';
import '../../core/models/luna_memory_entry.dart';
import '../../core/models/period_entry.dart';
import '../../core/providers/cycle_provider.dart';
import '../../core/providers/theme_provider.dart';
import '../../core/services/cloud_ground_truth_service.dart';
import '../../core/services/chat_history_service.dart';
import '../../core/services/cycle_engine.dart';
import '../../core/services/deepseek_service.dart';
import '../../core/services/luna_ai_orchestrator.dart';
import '../../core/services/period_date_extractor.dart';
import '../../core/services/storage_service.dart';
import '../../shared/widgets/bottom_nav.dart';
import '../../shared/widgets/luna_dialogs.dart';

String _monthName(int m) {
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  if (m >= 1 && m <= 12) return months[m - 1];
  return '';
}

String _lunaAiDayKey(DateTime d) {
  final n = DateTime(d.year, d.month, d.day);
  return '${n.year.toString().padLeft(4, '0')}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')}';
}

String _formatPeriodDate(DateTime d) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final target = DateTime(d.year, d.month, d.day);
  final diff = today.calendarDaysDifference(target);
  if (diff == 0) return 'today (${_monthName(d.month)} ${d.day})';
  if (diff == 1) return 'yesterday (${_monthName(d.month)} ${d.day})';
  if (diff == 2) return '2 days ago (${_monthName(d.month)} ${d.day})';
  if (d.year == now.year) {
    return '${_monthName(d.month)} ${d.day}';
  }
  return '${_monthName(d.month)} ${d.day}, ${d.year}';
}

class LunaAiScreen extends ConsumerStatefulWidget {
  final String? resume;
  const LunaAiScreen({super.key, this.resume});

  @override
  ConsumerState<LunaAiScreen> createState() => _LunaAiScreenState();
}

class _LunaAiScreenState extends ConsumerState<LunaAiScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {

  @override
  Future<bool> didPopRoute() async {
    if (!mounted) return false;
    if (_chatMode) {
      setState(() {
        _chatMode = false;
        _chatLoading = false;
      });
      return true;
    }
    if (context.canPop()) {
      context.pop();
      return true;
    }
    context.go('/home');
    return true;
  }

  int _chatEpoch = 0;
  MoodLevel? _selectedMood;
  // Tracks the mood pre-populated from today's existing entry on load.
  // Used to detect whether the user actively changed their mood selection
  // (Bug 13 fix: pre-filled chip must not fire badge as a "new" log).
  MoodLevel? _prefillMood;
  final Set<String> _selectedSymptoms = {};

  final _textController = TextEditingController();
  final _chatController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  bool _awaitingReplyAutoScroll = false;
  bool _showScrollToLatest = false;
  LunaResponse? _response;
  bool _loading = false;
  bool _chatLoading = false;
  bool _chatMode = false;
  bool _showScienceCard = false;
  bool _showAllSymptoms = false;
  String? _lastAutoLogSummary;
  _AutoLogResult? _lastAutoLogResult;
  bool _isCheckInLogExpanded = false;
  final Set<int> _expandedChatLogIndices = {};
  List<_ChatMessage> _chatHistory = [];
  String? _activeDayKey;
  List<String> _dynamicChips = [];
  DateTime? _pendingPeriodDate;
  DateTime? _pendingStopDate;
  List<AiActionItem> _pendingAiItems = [];
  DateTime? _lastPreviousAnchor;
  LunaResponse? _seededCheckInResponse;
  _TurnRollback _lastCheckInRollback = const _TurnRollback();
  final LunaAiOrchestrator _orchestrator = LunaAiOrchestrator();
  // Midnight-boundary safety: locked at session start, never re-evaluated mid-conversation.
  // Prevents log dates drifting to the next day if user chats across midnight.
  DateTime _sessionDate = DateTime.now();
  late AnimationController _pulseController;

  static const List<String> _quickSymptoms = [
    'Headache',
    'Brain fog',
    'Fatigue',
    'Cramps',
    'Bloating',
    'Anxious',
    'Irritable',
    'Cravings',
    'Backache',
    'Tender',
  ];

  List<String> _orderedSymptoms(CyclePhase? phase) {
    final primary = (phase == CyclePhase.menstrual || phase == CyclePhase.lateLuteal)
        ? const ['Cramps', 'Fatigue', 'Headache', 'Bloating', 'Backache', 'Tender']
        : const ['Headache', 'Fatigue', 'Brain fog', 'Anxious', 'Irritable', 'Cravings'];
    final rest = _quickSymptoms.where((s) => !primary.contains(s));
    return [...primary, ...rest];
  }

  bool _isPersistingOwnChat = false;

  void _onExternalChatSessionChanged() {
    if (!mounted || _isPersistingOwnChat) return;
    _loadChatHistory(preferTodayWhenResumed: true);
    if (widget.resume == 'true' || widget.resume == '1') {
      if (!_chatMode) {
        setState(() => _chatMode = true);
      }
      _awaitingReplyAutoScroll = true;
      _scrollToBottom(force: true);
    }
  }

  void _handleChatScroll() {
    if (!mounted || !_scrollController.hasClients) return;
    final nearBottom = _isNearBottom();
    if (!nearBottom && _awaitingReplyAutoScroll) {
      _awaitingReplyAutoScroll = false;
    }
    if (_showScrollToLatest != !nearBottom) {
      setState(() => _showScrollToLatest = !nearBottom);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scrollController.addListener(_handleChatScroll);
    StorageService.chatSessionVersion.addListener(_onExternalChatSessionChanged);
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !LunaMotion.isReduced(context)) {
        _pulseController.repeat(reverse: true);
      }
    });

    if (widget.resume == 'true' || widget.resume == '1') {
      _chatMode = true;
    }

    // Bug 10 fix: restore last chat session from persistence
    _loadChatHistory(
      notify: false,
      preferTodayWhenResumed: widget.resume == 'true' || widget.resume == '1',
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      final todayEntry = ref.read(todayLogProvider);
      if (todayEntry != null && mounted) {
        setState(() {
          // Bug 13 fix: record what was pre-filled so _checkIn can detect
          // whether the user actually changed the mood chip vs. it being
          // auto-populated from an existing entry.
          _selectedMood ??= todayEntry.mood;
          _prefillMood = todayEntry.mood;
          _selectedSymptoms.addAll(todayEntry.symptoms);
        });
      }
      // Proactive future-date recall (Bug 6 fix):
      // If yesterday she said "I know I'll have cramps tomorrow", Luna should
      // proactively open the conversation today -- not wait passively.
      _checkForTimeBoundExpectations();
      _updateDynamicChips();
    });
  }

  /// Scans luna_memories for any 'Expected to experience' entries created yesterday.
  /// If found and the chat is empty, Luna opens with a proactive warm message.
  Future<void> _checkForTimeBoundExpectations() async {
    if (_chatHistory.isNotEmpty) return; // Don't interrupt existing sessions
    final memories = await StorageService.getMemories(limit: 100);
    final now = DateTime.now();
    final yesterday = DateTime(now.year, now.month, now.day).addCalendarDays(-1);
    final expectationMemories = memories.where((m) {
      final sameDay = m.createdAt.year == yesterday.year &&
          m.createdAt.month == yesterday.month &&
          m.createdAt.day == yesterday.day;
      return sameDay && m.content.toLowerCase().startsWith('expected to experience:');
    }).toList();

    if (expectationMemories.isEmpty || !mounted) return;

    // Build a soft, natural recall message from the first expectation
    final snippet = expectationMemories.first.content
        .replaceFirst('Expected to experience: ', '')
        .replaceFirst('Expected to experience:', '');

    final profile = ref.read(profileProvider);
    final greeting = profile?.name != null
        ? 'Hey -- yesterday you mentioned you were expecting ${snippet.toLowerCase().trimRight()}. How are you actually feeling today?'
        : 'Hey -- you mentioned yesterday that you expected to feel ${snippet.toLowerCase().trimRight()}. How did that go?';

    final nowDt = DateTime.now();
    if (mounted) {
      setState(() {
        _chatHistory.add(_ChatMessage(
          text: greeting,
          isUser: false,
          time: nowDt,
        ));
        _activeDayKey ??= ChatHistoryService.localDayKey(nowDt);
      });
      _persistChatHistory(markDirty: false);
    }
  }

  String _getLastChatSnippet() {
    for (int i = _chatHistory.length - 1; i >= 0; i--) {
      final msg = _chatHistory[i];
      final text = LunaAiOrchestrator.stripControlTagsFromResponse(msg.text);
      if (text.isNotEmpty) {
        return text;
      }
    }
    return 'Tap to continue chatting with Luna';
  }

  Future<void> _updateDynamicChips() async {
    final chips = <String>[];
    final now = DateTime.now();

    // 0. Active conversation context from recent messages in _chatHistory (Phase 4 UX fix)
    if (_chatHistory.isNotEmpty) {
      final recentTurns = _chatHistory.reversed.take(4).map((m) => m.text.toLowerCase()).join(' ');
      if (recentTurns.contains('safe') ||
          recentTurns.contains('intimat') ||
          recentTurns.contains('partner') ||
          recentTurns.contains('ovulat') ||
          recentTurns.contains('fertile') ||
          recentTurns.contains('window')) {
        chips.add('When is my peak fertile window this cycle?');
        chips.add('Can stress delay my ovulation date?');
        chips.add('How do hormone shifts affect libido?');
      }
      if (recentTurns.contains('cramp') ||
          recentTurns.contains('pain') ||
          recentTurns.contains('ache') ||
          recentTurns.contains('pelvic') ||
          recentTurns.contains('hurts')) {
        chips.add('What herbal teas reduce prostaglandins?');
        chips.add('Should I try magnesium glycinate for cramps?');
        chips.add('Gentle pelvic stretches that bring relief');
      }
      if (recentTurns.contains('food') ||
          recentTurns.contains('crav') ||
          recentTurns.contains('eat') ||
          recentTurns.contains('chocolate') ||
          recentTurns.contains('sweet')) {
        chips.add('Healthy alternatives for sugar cravings');
        chips.add('Iron-rich snacks for bleeding days');
        chips.add('Does caffeine worsen cramps?');
      }
      if (recentTurns.contains('sleep') ||
          recentTurns.contains('tired') ||
          recentTurns.contains('exhaust') ||
          recentTurns.contains('insomnia') ||
          recentTurns.contains('drained')) {
        chips.add('Why do progesterone drops disrupt sleep?');
        chips.add('A calming bedtime wind-down for this phase');
        chips.add('Should I take a gentle nap today?');
      }
      if (recentTurns.contains('anxious') ||
          recentTurns.contains('cry') ||
          recentTurns.contains('sensitiv') ||
          recentTurns.contains('mood') ||
          recentTurns.contains('stress') ||
          recentTurns.contains('overwhelm') ||
          recentTurns.contains('irrita')) {
        chips.add('How to explain my mood to my partner');
        chips.add('Is this hormonal or just life stress?');
        chips.add('A gentle 5-minute breathing reset');
      }
      if (recentTurns.contains('date') ||
          recentTurns.contains('calendar') ||
          recentTurns.contains('cycle') ||
          recentTurns.contains('history') ||
          recentTurns.contains('period')) {
        chips.add('How does Luna track my rhythm over time?');
        chips.add('What is normal cycle variation?');
        chips.add('When should I expect my next phase transition?');
      }
    }

    // 1. Time-bound / expectation memories from recent interactions
    try {
      final memories = await StorageService.getMemories(limit: 25);
      for (final mem in memories) {
        final lower = mem.content.toLowerCase();
        if (now.difference(mem.createdAt).inHours <= 48) {
          if (lower.contains('cramp') || lower.contains('pain')) {
            if (!chips.contains('I have cramps as I mentioned yesterday')) {
              chips.add('I have cramps as I mentioned yesterday');
            }
          } else if (lower.contains('headache') || lower.contains('migraine')) {
            if (!chips.contains('How can I soothe this headache today?')) {
              chips.add('How can I soothe this headache today?');
            }
          } else if (lower.contains('tired') || lower.contains('exhausted') || lower.contains('fatigue')) {
            if (!chips.contains('Still feeling low energy like yesterday')) {
              chips.add('Still feeling low energy like yesterday');
            }
          }
        }
      }
    } catch (_) {}

    if (!mounted) return;

    // 2. Today's logged symptoms / biomarkers
    dynamic todayEntry;
    dynamic cycleState;
    try {
      todayEntry = ref.read(todayLogProvider);
      cycleState = ref.read(cycleStateProvider);
    } catch (_) {
      return;
    }
    if (todayEntry != null) {
      if (todayEntry.cramps != null && todayEntry.cramps != CrampLevel.none) {
        chips.add('Any relief tips for my cramps?');
      }
      if (todayEntry.symptoms.contains('Headache')) {
        chips.add('Natural ways to soothe a headache right now');
      }
      if (todayEntry.symptoms.contains('Bloating')) {
        chips.add('What helps with cycle bloating?');
      }
      if (todayEntry.symptoms.contains('Brain fog')) {
        chips.add('Why do I have brain fog today?');
      }
    }

    // 3. Cycle phase context
    if (cycleState?.isPhaseCalibrating == true) {
      chips.add('How does Luna learn my rhythm?');
      chips.add('What patterns should I track while calibrating?');
      chips.add('How can I support steady energy today?');
    } else {
      final phase = cycleState?.phase ?? CyclePhase.follicular;
      switch (phase) {
        case CyclePhase.menstrual:
          chips.add('What gentle foods are best right now?');
          chips.add('Comfort stretch ideas for cramps');
          chips.add('Why is my body so exhausted today?');
          break;
        case CyclePhase.follicular:
          chips.add('Best ways to channel this rising energy');
          chips.add('What workouts work best in follicular phase?');
          chips.add('Why does estrogen boost my mood?');
          break;
        case CyclePhase.ovulatory:
          chips.add('Why do I feel so confident today?');
          chips.add('What are my peak fertile signs right now?');
          chips.add('Best nutrition for ovulation phase');
          break;
        case CyclePhase.earlyLuteal:
          chips.add('Why am I craving comforting foods?');
          chips.add('How to keep energy steady in early luteal');
          chips.add('Tips for focusing on detailed tasks today');
          break;
        case CyclePhase.lateLuteal:
          chips.add('Why am I feeling so sensitive today?');
          chips.add('Cozy ways to handle PMS emotional dips');
          chips.add('Is it normal to crave sweets right now?');
          break;
      }
    }

    // 4. Default fallbacks if empty
    if (chips.isEmpty) {
      chips.addAll([
        'Why does this phase affect my focus?',
        'What should I eat right now?',
        'Can I do a tough workout today?',
      ]);
    }

    final unique = chips.toSet().toList();
    if (mounted) {
      setState(() {
        _dynamicChips = unique.take(6).toList();
      });
    }
  }

  @override
  void didUpdateWidget(covariant LunaAiScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final resumingNow = widget.resume == 'true' || widget.resume == '1';
    if (resumingNow && (oldWidget.resume != widget.resume || !_chatMode)) {
      _loadChatHistory(preferTodayWhenResumed: true);
      setState(() => _chatMode = true);
      _awaitingReplyAutoScroll = true;
      _scrollToBottom(force: true);
    }
  }

  void _loadChatHistory({
    bool notify = true,
    bool preferTodayWhenResumed = false,
  }) {
    final raw = StorageService.getLastChatSession();
    final todayKey = ChatHistoryService.localDayKey(DateTime.now());
    if (raw.isNotEmpty) {
      try {
        final messages = raw.map(_ChatMessage.fromMap).toList();
        DateTime? pending;
        List<AiActionItem> pendingActions = [];
        for (int i = messages.length - 1; i >= 0; i--) {
          if (messages[i].pendingPeriodDate != null &&
              messages[i].periodDateConfirmed == null) {
            pending = messages[i].pendingPeriodDate;
            break;
          }
        }
        for (int i = messages.length - 1; i >= 0; i--) {
          if (messages[i].pendingActions.isNotEmpty &&
              messages[i].pendingActionsResolved == null) {
            pendingActions = messages[i].pendingActions;
            break;
          }
        }
        final resumable = ChatHistoryService.getResumablePreview(raw);
        final hasTodayMsgs = messages.any(
          (m) => ChatHistoryService.localDayKey(m.time) == todayKey,
        );
        final lastDayKey = (preferTodayWhenResumed && hasTodayMsgs)
            ? todayKey
            : (resumable?.dayKey ??
                (messages.isNotEmpty
                    ? ChatHistoryService.localDayKey(messages.last.time)
                    : todayKey));
        void applyLoaded() {
          _chatHistory = messages;
          _activeDayKey = lastDayKey;
          _pendingPeriodDate = pending;
          _pendingAiItems = pendingActions;
        }
        if (notify && mounted) {
          setState(applyLoaded);
        } else {
          applyLoaded();
        }
      } catch (_) {}
    } else {
      _activeDayKey = todayKey;
    }
  }

  void _persistChatHistory({bool? markDirty}) {
    final rawList = _chatHistory.map((m) => m.toMap()).toList();
    final hasUserTurn = ChatHistoryService.hasGenuineUserTurn(rawList);
    _isPersistingOwnChat = true;
    try {
      StorageService.saveLastChatSession(
        rawList,
        markDirty: markDirty ?? hasUserTurn,
      );
    } finally {
      _isPersistingOwnChat = false;
    }
  }

  List<ChatDayThread> get _dayThreads {
    final rawList = _chatHistory.map((m) => m.toMap()).toList();
    return ChatHistoryService.groupByLocalDay(rawList, genuineOnly: true);
  }

  bool get _hasResumableHistory {
    final rawList = _chatHistory.map((m) => m.toMap()).toList();
    return ChatHistoryService.hasGenuineUserTurn(rawList);
  }

  List<({int globalIndex, _ChatMessage msg})> get _visibleChatItems {
    final todayKey = ChatHistoryService.localDayKey(DateTime.now());
    final activeKey = _activeDayKey ?? todayKey;
    final items = <({int globalIndex, _ChatMessage msg})>[];
    for (int i = 0; i < _chatHistory.length; i++) {
      final m = _chatHistory[i];
      if (ChatHistoryService.localDayKey(m.time) == activeKey) {
        items.add((globalIndex: i, msg: m));
      }
    }
    return items;
  }

  @override
  void dispose() {
    StorageService.chatSessionVersion.removeListener(_onExternalChatSessionChanged);
    WidgetsBinding.instance.removeObserver(this);
    _textController.dispose();
    _chatController.dispose();
    _scrollController.dispose();
    _pulseController.dispose();
    super.dispose();
  }

  Future<void> _checkIn() async {
    if (_selectedMood == null && _textController.text.trim().isEmpty) return;
    if (_loading) return;

    // Lock session date at check-in start -- prevents midnight drift
    _sessionDate = DateTime.now();
    setState(() {
      // NOTE: We intentionally DO NOT clear _chatHistory here.
      // Chat history is preserved across check-ins so the user can review past conversations.
      // New check-in exchanges are appended to the stream in _enterChatMode.
      _lastAutoLogSummary = null;
      _lastAutoLogResult = null;
      _seededCheckInResponse = null;
      _lastCheckInRollback = const _TurnRollback();
      _isCheckInLogExpanded = false;
      _expandedChatLogIndices.clear();
    });

    final userText = _textController.text.trim();
    setState(() {
      _loading = true;
      _response = null;
    });

    final beforeCheckInTurn = await _captureTurnStorageSnapshot();

    // Check if check-in text asserts period start or cycle day (guarded against injections, hypotheticals, 3rd-person, negations, questions)
    final suppressTextMutation =
        userText.isNotEmpty && LunaAiOrchestrator.shouldSuppressDirectPeriodMutation(userText);
    final targetDateResult = PeriodDateExtractor.extractTargetDate(
      userText,
      referenceDate: _sessionDate,
    );
    final requestedPeriodDate = (targetDateResult.isFuture || suppressTextMutation)
        ? null
        : PeriodDateExtractor.extractDate(userText, referenceDate: _sessionDate);
    DateTime? previousAnchorForCheckIn;
    DateTime? pendingPeriodDateForCheckIn;
    if (requestedPeriodDate != null) {
      final history = ref.read(periodHistoryProvider);
      final alreadyExists = history.any(
        (p) => p.startDate.calendarDaysDifference(requestedPeriodDate) == 0,
      );
      if (!alreadyExists) {
        final conflict = CycleEngine.inspectStartCandidate(requestedPeriodDate, history);
        final resolvedClause = PeriodDateExtractor.resolveClauseDate(
          userText,
          referenceDate: _sessionDate,
        );
        final explicitContrast = resolvedClause.contrastDate;
        final isExplicitCmd =
            PeriodDateExtractor.isDirectCorrectionCommand(userText) ||
                explicitContrast != null;

        if (!conflict.hasConflict) {
          previousAnchorForCheckIn = ref.read(profileProvider)?.lastPeriodStart;
          await ref.read(periodHistoryProvider.notifier).addPeriodStart(
                requestedPeriodDate,
                source: 'checkin',
              );
        } else {
          final conflictingEntries = <PeriodEntry>{
            if (conflict.overlappingPeriod != null) conflict.overlappingPeriod!,
            if (conflict.nearbyEarlierPeriod != null) conflict.nearbyEarlierPeriod!,
            if (conflict.nearbyLaterPeriod != null) conflict.nearbyLaterPeriod!,
          }.toList();
          final matchedContrast = explicitContrast == null
              ? null
              : history
                  .where((p) => p.startDate.calendarDaysDifference(explicitContrast) == 0)
                  .firstOrNull;
          final PeriodEntry? unambiguousTarget = matchedContrast ??
              (conflictingEntries.length == 1 ? conflictingEntries.single : null);

          if (isExplicitCmd && unambiguousTarget != null) {
            previousAnchorForCheckIn = unambiguousTarget.startDate;
            await ref.read(periodHistoryProvider.notifier).updatePeriodStart(
                  requestedPeriodDate,
                  oldDate: unambiguousTarget.startDate,
                );
            final currentToday = ref.read(todayLogProvider);
            final now = _sessionDate;
            final isToday = requestedPeriodDate.year == now.year &&
                requestedPeriodDate.month == now.month &&
                requestedPeriodDate.day == now.day;
            if (!isToday && currentToday?.periodStarted == true) {
              final updatedToday = currentToday!.copyWith(periodStarted: false);
              await ref.read(logEntriesProvider.notifier).addEntry(updatedToday);
            }
          } else {
            // VISION Pillar Three & Nine: hold conflicting/ambiguous period shift for explicit user confirmation
            pendingPeriodDateForCheckIn = requestedPeriodDate;
          }
        }
      }
    }
    _lastPreviousAnchor = previousAnchorForCheckIn;
    _pendingPeriodDate = pendingPeriodDateForCheckIn;


    final profile = ref.read(profileProvider);
    final cycleState = ref.read(cycleStateProvider);
    final todayEntry = ref.read(todayLogProvider);
    final patternProfile = ref.read(patternProfileProvider);
    final gapAnalysis = ref.read(cycleGapAnalysisProvider);
    if (profile == null || cycleState == null) {
      setState(() => _loading = false);
      return;
    }

    final hasCycleAnchor = cycleState.isAnchored && cycleState.dayOfCycle > 0;
    final allSymptoms =
        {..._selectedSymptoms, ...?todayEntry?.symptoms}.toList();

    LunaResponse response;
    if (userText.isNotEmpty) {
      response = await DeepSeekService.getFreeTextResponse(
        userName: profile.name,
        hasCycleAnchor: hasCycleAnchor,
        phase: cycleState.phase,
        dayOfCycle: cycleState.dayOfCycle,
        cycleLength: profile.averageCycleLength,
        userMessage: userText,
        mood: _selectedMood ?? todayEntry?.mood,
        energyLevel: todayEntry?.energyLevel,
        symptoms: allSymptoms,
        patternProfile: patternProfile,
        gapAnalysis: gapAnalysis,
        isPhaseCalibrating: cycleState.isPhaseCalibrating,
      );
    } else {
      response = await DeepSeekService.getMoodResponse(
        userName: profile.name,
        hasCycleAnchor: hasCycleAnchor,
        phase: cycleState.phase,
        dayOfCycle: cycleState.dayOfCycle,
        cycleLength: profile.averageCycleLength,
        mood: _selectedMood!,
        energyLevel: todayEntry?.energyLevel,
        symptoms: allSymptoms,
        patternProfile: patternProfile,
        gapAnalysis: gapAnalysis,
        isPhaseCalibrating: cycleState.isPhaseCalibrating,
      );
    }

    // Auto-log immediately on check-in from the Luna Home Screen Phase!
    // Bug 13 fix: only pass fallbackMood if the user actively changed it
    // from the pre-filled value (or there was no pre-fill at all).
    final userChangedMood = _selectedMood != null && _selectedMood != _prefillMood;
    final autoLogResult = targetDateResult.isFuture
        ? null
        : await _processAutoLog(
      logMap: suppressTextMutation ? null : response.logMap,
      userText: suppressTextMutation ? '' : userText,
      fallbackMood: userChangedMood ? _selectedMood : null,
      fallbackSymptoms: _selectedSymptoms.toList(),
      sessionDate: _sessionDate,
      suppressPeriodStartWrite:
          pendingPeriodDateForCheckIn != null || requestedPeriodDate != null,
    );
    final checkInRollback = await _computeTurnRollback(beforeCheckInTurn);

    // Store the user message text before we clear for check-in history seeding
    _lastUserText = userText;
    setState(() {
      _response = response;
      _lastAutoLogSummary = autoLogResult?.summary ??
          (checkInRollback.periodRestore.isNotEmpty ||
                  checkInRollback.periodDeleteIds.isNotEmpty
              ? checkInRollback.periodSummary
              : null);
      _lastAutoLogResult = autoLogResult;
      _lastCheckInRollback = checkInRollback;
      _loading = false;
    });
  }

  /// Holds the user message text used in the check-in, for seeding chat history
  String _lastUserText = '';

  void _enterChatMode() {
    if (_chatMode || _loading || _response == null) return;
    if (_seededCheckInResponse == _response) {
      setState(() {
        _chatMode = true;
      });
      _updateDynamicChips();
      _scrollToBottom();
      return;
    }
    _seededCheckInResponse = _response;

    final userMsg = _lastUserText.isNotEmpty
        ? _lastUserText
        : _selectedMood != null
            ? '${_selectedMood!.emoji} ${_selectedMood!.label}'
            : 'Hey Luna';

    final now = DateTime.now();
    final turnId = const Uuid().v4();
    setState(() {
      // Append new check-in exchange under today's local day thread.
      _activeDayKey = ChatHistoryService.localDayKey(now);
      _chatHistory = [
        ..._chatHistory,
        _ChatMessage(
          text: userMsg,
          isUser: true,
          time: now,
          turnId: turnId,
          deliveryState: 'sent',
          actionsExecuted: true,
        ),
        _ChatMessage(
          text: _response!.validation,
          isUser: false,
          time: now,
          turnId: turnId,
          deliveryState: 'sent',
          actionsExecuted: true,
          autoLogNote: _lastAutoLogSummary,
          autoLogDate: _lastAutoLogResult?.date ?? _lastCheckInRollback.primaryDate,
          autoLogPreviousEntry: _lastAutoLogResult?.previousEntry,
          pendingPeriodDate: _pendingPeriodDate,
          previousPeriodDate: _lastPreviousAnchor,
          memoryId: _lastAutoLogResult?.memoryId,
          periodRollbackRestore: _lastCheckInRollback.periodRestore,
          periodRollbackDeleteIds: _lastCheckInRollback.periodDeleteIds,
          logRollbacks: _lastCheckInRollback.logRollbacks,
        ),
      ];
      _chatMode = true;
    });

    _updateDynamicChips();

    // Persist the initial conversation seed
    _persistChatHistory();

    _awaitingReplyAutoScroll = true;
    _scrollToBottom(force: true);
  }

  Future<_TurnStorageSnapshot> _captureTurnStorageSnapshot() async {
    final periods = await StorageService.getPeriodHistory();
    final logs = await StorageService.getLogEntries();
    final logsByDayKey = <String, LogEntry>{};
    for (final log in logs) {
      logsByDayKey[_lunaAiDayKey(log.date)] = log;
    }
    return _TurnStorageSnapshot(periods: periods, logsByDayKey: logsByDayKey);
  }

  static bool _periodEntriesDiffer(PeriodEntry a, PeriodEntry b) {
    if (a.startDate.calendarDaysDifference(b.startDate) != 0) return true;
    if ((a.endDate == null) != (b.endDate == null)) return true;
    if (a.endDate != null &&
        b.endDate != null &&
        a.endDate!.calendarDaysDifference(b.endDate!) != 0) {
      return true;
    }
    return a.bleedDurationDays != b.bleedDurationDays ||
        a.isUserSpecifiedDuration != b.isUserSpecifiedDuration ||
        a.actualCycleLength != b.actualCycleLength ||
        a.source != b.source;
  }

  static bool _logEntriesDiffer(LogEntry? a, LogEntry? b) {
    if (a == null && b == null) return false;
    if (a == null || b == null) return true;
    if (a.id != b.id ||
        a.mood != b.mood ||
        a.energyLevel != b.energyLevel ||
        a.sleepQuality != b.sleepQuality ||
        a.flow != b.flow ||
        a.cramps != b.cramps ||
        a.notes != b.notes ||
        a.periodStarted != b.periodStarted) {
      return true;
    }
    if (a.symptoms.length != b.symptoms.length) return true;
    for (int i = 0; i < a.symptoms.length; i++) {
      if (a.symptoms[i] != b.symptoms[i]) return true;
    }
    return false;
  }

  Future<_TurnRollback> _computeTurnRollback(_TurnStorageSnapshot before) async {
    final afterPeriods = await StorageService.getPeriodHistory();
    final afterLogs = await StorageService.getLogEntries();

    final beforePeriodById = {for (final p in before.periods) p.id: p};
    final afterPeriodById = {for (final p in afterPeriods) p.id: p};

    final periodDeleteIds = <String>[];
    final periodRestore = <PeriodEntry>[];
    String? periodSummary;
    DateTime? primaryDate;

    for (final afterP in afterPeriods) {
      if (!beforePeriodById.containsKey(afterP.id)) {
        periodDeleteIds.add(afterP.id);
        primaryDate ??= afterP.startDate;
        periodSummary ??= 'Period start: ${_monthName(afterP.startDate.month)} ${afterP.startDate.day}';
      }
    }
    for (final beforeP in before.periods) {
      final afterP = afterPeriodById[beforeP.id];
      if (afterP == null || _periodEntriesDiffer(beforeP, afterP)) {
        periodRestore.add(beforeP);
        if (afterP != null) {
          primaryDate ??= afterP.startDate;
          if (beforeP.startDate.calendarDaysDifference(afterP.startDate) != 0) {
            periodSummary ??= 'Period start: ${_monthName(afterP.startDate.month)} ${afterP.startDate.day}';
          } else if (afterP.endDate != null) {
            periodSummary ??= 'Period ended ${_monthName(afterP.endDate!.month)} ${afterP.endDate!.day}';
          }
        } else {
          primaryDate ??= beforeP.startDate;
        }
      }
    }

    final afterByDay = <String, LogEntry>{};
    for (final log in afterLogs) {
      afterByDay[_lunaAiDayKey(log.date)] = log;
    }
    final allKeys = <String>{...before.logsByDayKey.keys, ...afterByDay.keys};
    final logRollbacks = <_LogDateRollback>[];
    for (final dk in allKeys) {
      final bLog = before.logsByDayKey[dk];
      final aLog = afterByDay[dk];
      if (_logEntriesDiffer(bLog, aLog)) {
        final date = (aLog?.date ?? bLog!.date).toCalendarDate();
        logRollbacks.add(_LogDateRollback(date: date, previousEntry: bLog));
        primaryDate ??= date;
      }
    }

    return _TurnRollback(
      periodRestore: periodRestore,
      periodDeleteIds: periodDeleteIds,
      logRollbacks: logRollbacks,
      periodSummary: periodSummary,
      primaryDate: primaryDate,
    );
  }

  /// Ensures Chat Mode never silently overwrites an existing confirmed `period_history`
  /// start date unless the user explicitly acknowledged both the old and new dates
  /// in a two-sided contrast (VISION.md:51-53, 126-128).
  AiActionPlan _enforcePeriodOverwriteConfirmation(
    AiActionPlan plan, {
    required DateTime referenceDate,
    required List<PeriodEntry> history,
  }) {
    if (history.isEmpty || plan.items.isEmpty) return plan;
    final updatedItems = <AiActionItem>[];
    final clarifications = List<String>.from(plan.clarificationPrompts);
    var changed = false;

    for (final item in plan.items) {
      final isPeriodStartMutation =
          item.type == AiActionType.correctPeriodStart ||
          item.type == AiActionType.startPeriod;
      if (!isPeriodStartMutation ||
          item.requiresConfirmation ||
          item.validationStatus != AiValidationStatus.valid ||
          item.targetDate == null) {
        updatedItems.add(item);
        continue;
      }

      final normTarget = item.targetDate!.toCalendarDate();
      PeriodEntry? existingToOverwrite;
      if (item.previousDate != null) {
        final normPrev = item.previousDate!.toCalendarDate();
        existingToOverwrite = history
            .where((p) => p.startDate.calendarDaysDifference(normPrev) == 0)
            .firstOrNull;
      }
      existingToOverwrite ??= history.where((p) {
        final pStart = p.startDate.toCalendarDate();
        final pEnd = p.endDate?.toCalendarDate();
        if (pStart.calendarDaysDifference(normTarget) == 0) return false;
        if (pStart.calendarDaysDifference(normTarget).abs() < 14) return true;
        if (pEnd != null && !normTarget.isBefore(pStart) && !normTarget.isAfter(pEnd)) {
          return true;
        }
        return false;
      }).firstOrNull;

      if (existingToOverwrite == null ||
          existingToOverwrite.startDate.calendarDaysDifference(normTarget) == 0) {
        updatedItems.add(item);
        continue;
      }

      final resolved = PeriodDateExtractor.resolveClauseDate(
        item.sourceClause,
        referenceDate: referenceDate,
      );
      final prevStart = existingToOverwrite.startDate.toCalendarDate();
      final hasExplicitTwoSidedContrast =
          resolved.contrastDate != null &&
          resolved.contrastDate!.calendarDaysDifference(prevStart) == 0;
      if (hasExplicitTwoSidedContrast) {
        updatedItems.add(item);
        continue;
      }

      final prompt =
          'Just checking: you already logged your period starting ${_formatPeriodDate(prevStart)}. '
          "You're saying ${_formatPeriodDate(normTarget)} now. Should I update it to ${_formatPeriodDate(normTarget)}?";
      changed = true;
      if (!clarifications.contains(prompt)) {
        clarifications.add(prompt);
      }
      updatedItems.add(
        item.copyWith(
          type: AiActionType.correctPeriodStart,
          previousDate: prevStart,
          requiresConfirmation: true,
          conflictKind: AiConflictKind.periodStartOverlapOrShift,
          conflictDescription: prompt,
          executionStatus: AiExecutionStatus.pendingConfirmation,
        ),
      );
    }

    if (!changed) return plan;
    return AiActionPlan(
      turnId: plan.turnId,
      rawText: plan.rawText,
      items: updatedItems,
      clarificationPrompts: clarifications,
      readAnswers: plan.readAnswers,
    );
  }

  Future<void> _restoreTurnRollback(_ChatMessage msg) async {
    final hasPeriodSnapshot =
        msg.periodRollbackDeleteIds.isNotEmpty ||
        msg.periodRollbackRestore.isNotEmpty;

    if (hasPeriodSnapshot) {
      for (final id in msg.periodRollbackDeleteIds) {
        await StorageService.deletePeriodEntry(id);
      }
      if (msg.periodRollbackRestore.isNotEmpty) {
        final currentPeriods = await StorageService.getPeriodHistory();
        for (final oldEntry in msg.periodRollbackRestore) {
          final currentMatch =
              currentPeriods.where((p) => p.id == oldEntry.id).firstOrNull;
          final movedDate = currentMatch != null &&
              currentMatch.startDate.calendarDaysDifference(oldEntry.startDate) != 0;
          await StorageService.savePeriodEntry(
            oldEntry,
            markStart: movedDate,
            previousStart: movedDate ? currentMatch.startDate : null,
          );
        }
      }
      await ref.read(periodHistoryProvider.notifier).refresh();
    } else if (msg.previousPeriodDate != null) {
      try {
        final prevNorm = msg.previousPeriodDate!.toCalendarDate();
        final currentHistory = ref.read(periodHistoryProvider);
        if (!currentHistory.any((p) => p.startDate.calendarDaysDifference(prevNorm) == 0)) {
          await ref
              .read(periodHistoryProvider.notifier)
              .undoPeriodStartUpdate(msg.previousPeriodDate!);
        }
      } catch (_) {}
    }

    final restoredDayKeys = <String>{};
    for (final rb in msg.logRollbacks) {
      restoredDayKeys.add(_lunaAiDayKey(rb.date));
      await ref
          .read(logEntriesProvider.notifier)
          .restoreSnapshot(rb.date, rb.previousEntry);
    }

    if (msg.autoLogDate != null &&
        !restoredDayKeys.contains(_lunaAiDayKey(msg.autoLogDate!))) {
      await ref
          .read(logEntriesProvider.notifier)
          .restoreSnapshot(msg.autoLogDate!, msg.autoLogPreviousEntry);
    }

    if (hasPeriodSnapshot) {
      if (msg.periodRollbackRestore.isNotEmpty) {
        final currentPeriods = await StorageService.getPeriodHistory();
        for (final oldEntry in msg.periodRollbackRestore) {
          final current =
              currentPeriods.where((p) => p.id == oldEntry.id).firstOrNull;
          if (current == null || _periodEntriesDiffer(current, oldEntry)) {
            await StorageService.savePeriodEntry(oldEntry, markStart: false);
          }
        }
      }
      await StorageService.invalidateDailyAiCaches();
      await ref.read(periodHistoryProvider.notifier).refresh();
      await ref.read(logEntriesProvider.notifier).refresh();
    }

    if (msg.memoryId != null) {
      await StorageService.deleteMemory(msg.memoryId!);
    }

    if (hasPeriodSnapshot || msg.memoryId != null || msg.previousPeriodDate != null) {
      unawaited(CloudGroundTruthService.syncIfConnected());
    }
  }

  Future<void> _confirmPeriodDateUpdate(DateTime date, [int? msgIndex]) async {
    if (msgIndex != null &&
        msgIndex < _chatHistory.length &&
        _chatHistory[msgIndex].periodDateConfirmed != null) {
      return;
    }
    final beforeTurn = await _captureTurnStorageSnapshot();
    final previousAnchor = ref.read(profileProvider)?.lastPeriodStart;
    await ref.read(periodHistoryProvider.notifier).updatePeriodStart(date);

    final currentToday = ref.read(todayLogProvider);
    final now = DateTime.now();
    final isToday =
        date.year == now.year && date.month == now.month && date.day == now.day;
    if (!isToday && currentToday?.periodStarted == true) {
      final updatedToday = currentToday!.copyWith(periodStarted: false);
      await ref.read(logEntriesProvider.notifier).addEntry(updatedToday);
    }
    final rollback = await _computeTurnRollback(beforeTurn);

    setState(() {
      if (msgIndex != null && msgIndex < _chatHistory.length) {
        _chatHistory[msgIndex] = _chatHistory[msgIndex].copyWith(
          periodDateConfirmed: true,
          previousPeriodDate: previousAnchor,
          periodRollbackRestore: rollback.periodRestore,
          periodRollbackDeleteIds: rollback.periodDeleteIds,
          logRollbacks: rollback.logRollbacks,
        );
      } else {
        for (int i = _chatHistory.length - 1; i >= 0; i--) {
          if (_chatHistory[i].pendingPeriodDate != null &&
              _chatHistory[i].periodDateConfirmed == null) {
            _chatHistory[i] = _chatHistory[i].copyWith(
              periodDateConfirmed: true,
              previousPeriodDate: previousAnchor,
              periodRollbackRestore: rollback.periodRestore,
              periodRollbackDeleteIds: rollback.periodDeleteIds,
              logRollbacks: rollback.logRollbacks,
            );
            break;
          }
        }
      }
      final dateStr = _formatPeriodDate(date);
      _chatHistory.add(
        _ChatMessage(
          text:
              'Done! I\'ve updated your period start date to $dateStr. Your cycle days and phase calculations are now aligned 🌙',
          isUser: false,
          time: DateTime.now(),
          previousPeriodDate: previousAnchor,
          periodRollbackRestore: rollback.periodRestore,
          periodRollbackDeleteIds: rollback.periodDeleteIds,
          logRollbacks: rollback.logRollbacks,
        ),
      );
      _pendingPeriodDate = null;
      _pendingAiItems = [];
    });

    _persistChatHistory();
    _scrollToBottom();
  }

  Future<void> _undoPeriodDateUpdate(DateTime previousDate, int msgIndex) async {
    if (msgIndex >= 0 && msgIndex < _chatHistory.length) {
      final msg = _chatHistory[msgIndex];
      if (msg.periodDateUndone) return;
      if (msg.periodRollbackRestore.isNotEmpty ||
          msg.periodRollbackDeleteIds.isNotEmpty ||
          msg.logRollbacks.isNotEmpty) {
        await _restoreTurnRollback(msg);
      } else {
        await ref.read(periodHistoryProvider.notifier).undoPeriodStartUpdate(previousDate);
      }
    } else {
      await ref.read(periodHistoryProvider.notifier).undoPeriodStartUpdate(previousDate);
    }
    setState(() {
      if (msgIndex < _chatHistory.length) {
        _chatHistory[msgIndex] = _chatHistory[msgIndex].copyWith(
          periodDateUndone: true,
          autoLogUndone: _chatHistory[msgIndex].autoLogNote != null ? true : null,
        );
      }
      _chatHistory.add(
        _ChatMessage(
          text: 'I\'ve reverted your period start date back to ${_formatPeriodDate(previousDate)} ↺',
          isUser: false,
          time: DateTime.now(),
        ),
      );
    });
    _persistChatHistory();
    _scrollToBottom();
  }

  Future<void> _undoAutoLog(int msgIndex) async {
    if (msgIndex < 0 || msgIndex >= _chatHistory.length) return;
    final msg = _chatHistory[msgIndex];
    if (msg.autoLogUndone) return;
    await _restoreTurnRollback(msg);
    setState(() {
      _chatHistory[msgIndex] = _chatHistory[msgIndex].copyWith(
        autoLogUndone: true,
        periodDateUndone: msg.periodDateConfirmed == true ? true : null,
      );
    });
    _persistChatHistory();
    if (mounted) {
      final label = msg.autoLogDate != null
          ? 'Reverted log for ${_formatPeriodDate(msg.autoLogDate!)}'
          : 'Reverted changes';
      showLunaSnackBar(
        context,
        colors: ref.read(phaseColorsProvider),
        message: label,
        margin: _chatMode ? const EdgeInsets.fromLTRB(16, 0, 16, 80) : null,
      );
    }
  }

  Future<void> _rejectPeriodDateUpdate([int? msgIndex]) async {
    setState(() {
      if (msgIndex != null && msgIndex < _chatHistory.length) {
        _chatHistory[msgIndex] =
            _chatHistory[msgIndex].copyWith(periodDateConfirmed: false);
      } else {
        for (int i = _chatHistory.length - 1; i >= 0; i--) {
          if (_chatHistory[i].pendingPeriodDate != null &&
              _chatHistory[i].periodDateConfirmed == null) {
            _chatHistory[i] =
                _chatHistory[i].copyWith(periodDateConfirmed: false);
            break;
          }
        }
      }
      _chatHistory.add(
        _ChatMessage(
          text: 'Understood, I\'ve kept your cycle dates as they were.',
          isUser: false,
          time: DateTime.now(),
        ),
      );
      _pendingPeriodDate = null;
      _pendingAiItems = [];
    });

    _persistChatHistory();
    _scrollToBottom();
  }

  Future<void> _confirmPeriodStop(DateTime stopDate) async {
    final beforeTurn = await _captureTurnStorageSnapshot();
    await ref.read(periodHistoryProvider.notifier).recordPeriodStop(stopDate);
    final rollback = await _computeTurnRollback(beforeTurn);

    final profile = ref.read(profileProvider);
    final history = ref.read(periodHistoryProvider);
    final anchor = profile != null ? CycleEngine.findCycleStart(stopDate, profile, history) : null;
    int? durationDays;
    if (anchor != null) {
      durationDays = stopDate.calendarDaysDifference(anchor) + 1;
    }

    final stopStr = _formatPeriodDate(stopDate);
    setState(() {
      _chatHistory.add(
        _ChatMessage(
          text: durationDays != null
              ? 'Recorded: bleeding has ended on $stopStr ($durationDays-day duration). I\'ve updated your cycle tracking 🌸'
              : 'Recorded: bleeding has ended on $stopStr. I\'ve updated your cycle tracking 🌸',
          isUser: false,
          time: DateTime.now(),
          autoLogNote: rollback.hasChanges
              ? (durationDays != null
                  ? 'Period ended ${_monthName(stopDate.month)} ${stopDate.day} ($durationDays-day bleed)'
                  : 'Period ended ${_monthName(stopDate.month)} ${stopDate.day}')
              : null,
          autoLogDate: rollback.hasChanges ? stopDate : null,
          periodRollbackRestore: rollback.periodRestore,
          periodRollbackDeleteIds: rollback.periodDeleteIds,
          logRollbacks: rollback.logRollbacks,
        ),
      );
      _pendingStopDate = null;
    });

    _persistChatHistory();
    _scrollToBottom();
  }

  Future<void> _rejectPeriodStop() async {
    setState(() {
      _chatHistory.add(
        _ChatMessage(
          text: 'Understood, I\'ve kept your bleeding logs as they were.',
          isUser: false,
          time: DateTime.now(),
        ),
      );
      _pendingStopDate = null;
    });
    _persistChatHistory();
    _scrollToBottom();
  }

  Future<void> _captureMessageMeta(String text) async {
    if (text.trim().isEmpty) return;
    final len = text.trim().length;
    final bucket = len < 80 ? 'short' : len < 250 ? 'medium' : 'long';
    final cycleState = ref.read(cycleStateProvider);
    final day = cycleState?.dayOfCycle;
    final label = day != null ? 'Day $day' : 'no-cycle';
    await StorageService.saveCommunicationMeta(
      dayLabel: label,
      bucket: bucket,
      length: len,
      at: DateTime.now(),
    );
  }

  Future<void> _resolvePendingActionCard(int msgIndex, {required bool accept}) async {
    if (msgIndex >= _chatHistory.length) return;
    if (_chatHistory[msgIndex].pendingActionsResolved != null) return;
    final pending = _chatHistory[msgIndex].pendingActions;
    if (pending.isEmpty) return;
    final executor = WidgetRefLunaActionExecutor(ref);
    final beforeTurn = await _captureTurnStorageSnapshot();
    final report = await _orchestrator.resolvePendingItems(
      pendingItems: pending,
      userReply: accept ? 'yes confirm all' : 'cancel keep as is',
      executor: executor,
    );
    final rollback = await _computeTurnRollback(beforeTurn);
    if (!mounted) return;
    final effects = report.appliedEffects;
    final primaryEffect =
        effects.where((e) => !e.isPeriodChange && e.memoryId == null).firstOrNull ??
            effects.firstOrNull;
    final periodEffect = effects.where((e) => e.isPeriodChange).firstOrNull;
    final memId = effects.where((e) => e.memoryId != null).firstOrNull?.memoryId;
    setState(() {
      _chatHistory[msgIndex] = _chatHistory[msgIndex].copyWith(
        pendingActionsResolved: accept,
      );
      _pendingAiItems = report.pendingItems;
      final summaryText = report.systemFeedback.isNotEmpty
          ? report.systemFeedback
          : (accept ? 'Updated your records as requested 🌙' : 'Understood, I kept your existing records.');
      _chatHistory.add(_ChatMessage(
        text: summaryText,
        isUser: false,
        time: DateTime.now(),
        autoLogNote: effects.isNotEmpty
            ? effects.map((e) => e.summary).toSet().join(' · ')
            : (rollback.hasChanges ? rollback.periodSummary : null),
        autoLogDate: primaryEffect?.date ?? rollback.primaryDate,
        autoLogPreviousEntry: primaryEffect?.previousEntry,
        previousPeriodDate: periodEffect?.previousAnchor,
        memoryId: memId,
        pendingActions: report.pendingItems,
        periodRollbackRestore: rollback.periodRestore,
        periodRollbackDeleteIds: rollback.periodDeleteIds,
        logRollbacks: rollback.logRollbacks,
      ));
    });
    _persistChatHistory();
    _scrollToBottom();
  }

  Future<void> _retryFailedTurn(int failedIndex) async {
    if (_chatLoading || failedIndex < 0 || failedIndex >= _chatHistory.length) {
      return;
    }
    final failedMsg = _chatHistory[failedIndex];
    if (failedMsg.isUser || failedMsg.deliveryState != 'failed') return;

    // Locate the paired user message immediately preceding (or matching turnId).
    _ChatMessage? pairedUser;
    for (int i = failedIndex - 1; i >= 0; i--) {
      final candidate = _chatHistory[i];
      if (candidate.isUser &&
          (failedMsg.turnId == null || candidate.turnId == failedMsg.turnId)) {
        pairedUser = candidate;
        break;
      }
    }
    if (pairedUser == null) return;

    final profile = ref.read(profileProvider);
    final cycleState = ref.read(cycleStateProvider);
    final todayEntry = ref.read(todayLogProvider);
    final patternProfile = ref.read(patternProfileProvider);
    final gapAnalysis = ref.read(cycleGapAnalysisProvider);
    if (profile == null || cycleState == null) return;

    final conversationMessages = <Map<String, String>>[];
    for (int i = 0; i < failedIndex; i++) {
      final m = _chatHistory[i];
      if (m.deliveryState == 'failed') continue;
      conversationMessages.add({
        'role': m.isUser ? 'user' : 'assistant',
        'content': m.text,
      });
    }

    final shouldScroll = _isNearBottom();
    _awaitingReplyAutoScroll = shouldScroll;
    setState(() {
      _chatLoading = true;
      _chatHistory[failedIndex] = failedMsg.copyWith(
        deliveryState: 'sending',
        errorText: '',
      );
    });
    if (shouldScroll) _scrollToBottom(force: true);

    final hasCycleAnchor = cycleState.isAnchored && cycleState.dayOfCycle > 0;
    final allSymptoms = {..._selectedSymptoms, ...?todayEntry?.symptoms}.toList();

    final replyRes = await DeepSeekService.getChatMessageWithStatus(
      userName: profile.name,
      hasCycleAnchor: hasCycleAnchor,
      phase: cycleState.phase,
      dayOfCycle: cycleState.dayOfCycle,
      cycleLength: profile.averageCycleLength,
      mood: _selectedMood ?? todayEntry?.mood,
      energyLevel: todayEntry?.energyLevel,
      symptoms: allSymptoms,
      patternProfile: patternProfile,
      gapAnalysis: gapAnalysis,
      messages: conversationMessages,
      isPhaseCalibrating: cycleState.isPhaseCalibrating,
    );

    if (!mounted) return;
    final currentIdx = (failedMsg.turnId != null)
        ? _chatHistory.indexWhere(
            (m) => !m.isUser && m.turnId == failedMsg.turnId,
          )
        : failedIndex;
    if (currentIdx < 0 || currentIdx >= _chatHistory.length) {
      setState(() => _chatLoading = false);
      return;
    }

    if (!replyRes.ok) {
      setState(() {
        _chatHistory[currentIdx] = _chatHistory[currentIdx].copyWith(
          deliveryState: 'failed',
          errorText: replyRes.errorReason ?? 'Still couldn\'t reach Luna. Tap retry.',
        );
        _chatLoading = false;
      });
      _persistChatHistory();
      return;
    }

    final cleanResponse =
        LunaAiOrchestrator.stripControlTagsFromResponse(replyRes.text);

    // Note: deterministic actions already executed on first send (`actionsExecuted == true`),
    // so retry NEVER replays auto-log, period mutations, or memories!
    setState(() {
      _chatHistory[currentIdx] = _chatHistory[currentIdx].copyWith(
        text: cleanResponse.isNotEmpty
            ? cleanResponse
            : 'I\'m right here with you. How are you feeling now?',
        time: DateTime.now(),
        deliveryState: 'sent',
        errorText: '',
        actionsExecuted: true,
      );
      _chatLoading = false;
    });
    _persistChatHistory();
    if (_awaitingReplyAutoScroll || _isNearBottom()) _scrollToBottom(force: true);
    _awaitingReplyAutoScroll = false;
    await _updateDynamicChips();
  }

  Future<void> _sendChatMessage([String? prefilledText]) async {
    final text = prefilledText ?? _chatController.text.trim();
    if (text.isEmpty || _chatLoading) return;
    final sendEpoch = _chatEpoch;
    if (prefilledText == null) {
      _chatController.clear();
    }

    final nowSend = DateTime.now();
    final todayKey = ChatHistoryService.localDayKey(nowSend);
    final viewingOlderDay = _activeDayKey != null && _activeDayKey != todayKey;
    // Always preserve context of the thread the user was actively reading when
    // asking a follow-up, then record the new exchange under today's local date.
    final contextMessagesSnapshot = viewingOlderDay
        ? _visibleChatItems
            .map((item) => item.msg)
            .where((m) => m.deliveryState != 'failed')
            .toList()
        : _chatHistory.where((m) => m.deliveryState != 'failed').toList();

    // Lock session date for today's follow-ups cleanly.
    if (!viewingOlderDay && _chatHistory.isEmpty) {
      _sessionDate = nowSend;
    } else if (viewingOlderDay) {
      _sessionDate = nowSend;
    }
    final sessionDate = _sessionDate;
    final turnId = const Uuid().v4();
    final executor = WidgetRefLunaActionExecutor(ref);

    // ── Legacy Pending Stop / Period Confirmation Interception ─────────────
    if (_pendingStopDate != null) {
      if (PeriodDateExtractor.isConfirmation(text)) {
        setState(() {
          _chatHistory.add(
              _ChatMessage(text: text, isUser: true, time: DateTime.now()));
        });
        await _confirmPeriodStop(_pendingStopDate!);
        return;
      } else if (PeriodDateExtractor.isCancellation(text)) {
        setState(() {
          _chatHistory.add(
              _ChatMessage(text: text, isUser: true, time: DateTime.now()));
        });
        await _rejectPeriodStop();
        return;
      }
    }

    if (_pendingPeriodDate != null) {
      final isConfirm = PeriodDateExtractor.isConfirmation(text) ||
          (PeriodDateExtractor.extractCycleDay(text) != null &&
              PeriodDateExtractor.extractDate(text)?.day ==
                  _pendingPeriodDate!.day);
      if (isConfirm) {
        setState(() {
          _chatHistory.add(
              _ChatMessage(text: text, isUser: true, time: DateTime.now()));
        });
        await _confirmPeriodDateUpdate(_pendingPeriodDate!);
        return;
      } else if (PeriodDateExtractor.isCancellation(text)) {
        setState(() {
          _chatHistory.add(
              _ChatMessage(text: text, isUser: true, time: DateTime.now()));
        });
        await _rejectPeriodDateUpdate();
        return;
      }
    }

    // ── Unified Pending Multi-Action Resolution Interception ───────────────
    if (_pendingAiItems.isNotEmpty) {
      final beforePendingTurn = await _captureTurnStorageSnapshot();
      final remainderText = LunaAiOrchestrator.extractFollowUpRemainder(
        userReply: text,
        pendingItems: _pendingAiItems,
      );
      final pendingReport = await _orchestrator.resolvePendingItems(
        pendingItems: _pendingAiItems,
        userReply: text,
        executor: executor,
      );
      final didCancel = PeriodDateExtractor.isCancellation(text);
      final didResolve = didCancel ||
          pendingReport.verifiedItems.isNotEmpty ||
          pendingReport.items
              .any((i) => i.executionStatus == AiExecutionStatus.cancelled);
      if (didResolve) {
        AiExecutionReport? extraReport;
        if (remainderText.isNotEmpty) {
          var extraPlan = await _orchestrator.planTurn(
            userText: remainderText,
            referenceDate: sessionDate,
            executor: executor,
          );
          extraPlan = _enforcePeriodOverwriteConfirmation(
            extraPlan,
            referenceDate: sessionDate,
            history: executor.readPeriodHistory(),
          );
          extraReport = await _orchestrator.executePlan(
            plan: extraPlan,
            executor: executor,
          );
        }
        final pendingTurnRollback = await _computeTurnRollback(beforePendingTurn);
        final mergedPending = [
          ...pendingReport.pendingItems,
          ...?extraReport?.pendingItems,
        ];
        final mergedEffects = [
          ...pendingReport.appliedEffects,
          ...?extraReport?.appliedEffects,
        ];
        final combinedFeedback = [
          if (pendingReport.systemFeedback.isNotEmpty) pendingReport.systemFeedback,
          if (extraReport != null && extraReport.systemFeedback.isNotEmpty)
            extraReport.systemFeedback,
        ].join('\n');

        setState(() {
          _chatHistory.add(
              _ChatMessage(text: text, isUser: true, time: DateTime.now()));
          for (int i = 0; i < _chatHistory.length; i++) {
            if (_chatHistory[i].pendingActions.isNotEmpty &&
                _chatHistory[i].pendingActionsResolved == null) {
              _chatHistory[i] = _chatHistory[i].copyWith(
                pendingActionsResolved: pendingReport.verifiedItems.isNotEmpty,
              );
            }
          }
          _pendingAiItems = mergedPending;
          _chatLoading = true;
        });
        _scrollToBottom();

        final profile = ref.read(profileProvider);
        final cycleState = ref.read(cycleStateProvider);
        final todayEntry = ref.read(todayLogProvider);
        final allVerifiedSummaries = [
          ...pendingReport.verifiedItems
              .map((v) => v.verificationSummary)
              .whereType<String>(),
          ...?extraReport?.verifiedItems
              .map((v) => v.verificationSummary)
              .whereType<String>(),
        ];
        String replyText = (didCancel && extraReport == null)
            ? 'Got it, I kept your existing records just as they are.'
            : (allVerifiedSummaries.isNotEmpty
                ? '${allVerifiedSummaries.join('. ')}.'
                : (extraReport?.plan.readAnswers.join(' ').isNotEmpty == true
                    ? extraReport!.plan.readAnswers.join(' ')
                    : 'Updated your records as requested.'));
        if (profile != null && cycleState != null) {
          final hasCycleAnchor = cycleState.isAnchored && cycleState.dayOfCycle > 0;
          final allSymptoms =
              {..._selectedSymptoms, ...?todayEntry?.symptoms}.toList();
          final msgs = _chatHistory
              .map((m) => {
                    'role': m.isUser ? 'user' : 'assistant',
                    'content': m.text,
                  })
              .toList();
          if (combinedFeedback.isNotEmpty) {
            msgs.add({
              'role': 'system',
              'content': combinedFeedback,
            });
          }
          final rawReply = await DeepSeekService.getChatMessage(
            userName: profile.name,
            hasCycleAnchor: hasCycleAnchor,
            phase: cycleState.phase,
            dayOfCycle: cycleState.dayOfCycle,
            cycleLength: profile.averageCycleLength,
            mood: _selectedMood ?? todayEntry?.mood,
            energyLevel: todayEntry?.energyLevel,
            symptoms: allSymptoms,
            patternProfile: ref.read(patternProfileProvider),
            gapAnalysis: ref.read(cycleGapAnalysisProvider),
            messages: msgs,
            isPhaseCalibrating: cycleState.isPhaseCalibrating,
          );
          final cleaned =
              LunaAiOrchestrator.stripControlTagsFromResponse(rawReply);
          if (cleaned.isNotEmpty &&
              !cleaned.startsWith('I hear you, and your body is giving you clear signals right now.') &&
              !cleaned.startsWith("I'm right here with you, always. Even while my cloud connection")) {
            replyText = cleaned;
          }
        }
        final primaryEffect =
            mergedEffects.where((e) => !e.isPeriodChange && e.memoryId == null).firstOrNull ??
                mergedEffects.firstOrNull;
        final periodEffect = mergedEffects.where((e) => e.isPeriodChange).firstOrNull;
        final memId = mergedEffects.where((e) => e.memoryId != null).firstOrNull?.memoryId;
        if (!mounted || sendEpoch != _chatEpoch) return;
        setState(() {
          _chatHistory.add(_ChatMessage(
            text: replyText,
            isUser: false,
            time: DateTime.now(),
            autoLogNote: mergedEffects.isNotEmpty
                ? mergedEffects.map((e) => e.summary).toSet().join(' · ')
                : (pendingTurnRollback.hasChanges
                    ? pendingTurnRollback.periodSummary
                    : null),
            autoLogDate: primaryEffect?.date ?? pendingTurnRollback.primaryDate,
            autoLogPreviousEntry: primaryEffect?.previousEntry,
            previousPeriodDate: periodEffect?.previousAnchor,
            memoryId: memId,
            pendingActions: mergedPending,
            periodRollbackRestore: pendingTurnRollback.periodRestore,
            periodRollbackDeleteIds: pendingTurnRollback.periodDeleteIds,
            logRollbacks: pendingTurnRollback.logRollbacks,
          ));
          _chatLoading = false;
        });
        _persistChatHistory();
        _scrollToBottom();
        await _updateDynamicChips();
        return;
      }
    }

    // ── Discrepancy Interception (e.g. "it shows day 1 here", "it's still day 1") ──
    if (PeriodDateExtractor.isDiscrepancyReport(text)) {
      final userMsgs =
          _chatHistory.where((m) => m.isUser).map((m) => m.text).toList();
      int? targetDay = PeriodDateExtractor.extractCycleDay(text);
      targetDay ??= PeriodDateExtractor.findRecentCycleDay(userMsgs);

      if (targetDay != null) {
        final now = DateTime.now();
        final targetDate =
            DateTime(now.year, now.month, now.day).addCalendarDays(-(targetDay - 1));
        final beforeTurn = await _captureTurnStorageSnapshot();
        final previousAnchor = ref.read(profileProvider)?.lastPeriodStart;
        await executor.updatePeriodStart(targetDate);

        final currentToday = ref.read(todayLogProvider);
        final isToday = targetDate.year == now.year &&
            targetDate.month == now.month &&
            targetDate.day == now.day;
        if (!isToday && currentToday?.periodStarted == true) {
          final updatedToday = currentToday!.copyWith(periodStarted: false);
          await executor.saveLogEntry(updatedToday);
        }
        final rollback = await _computeTurnRollback(beforeTurn);

        final dateStr = _formatPeriodDate(targetDate);
        setState(() {
          _chatHistory.add(
              _ChatMessage(text: text, isUser: true, time: DateTime.now()));
          _chatHistory.add(_ChatMessage(
            text:
                'I see! I have corrected your cycle anchor to $dateStr right now. Your tracker is now showing Day $targetDay · Menstrual 🌸',
            isUser: false,
            time: DateTime.now(),
            autoLogNote: rollback.hasChanges ? 'Period start: $dateStr' : null,
            autoLogDate: targetDate,
            previousPeriodDate: previousAnchor,
            periodRollbackRestore: rollback.periodRestore,
            periodRollbackDeleteIds: rollback.periodDeleteIds,
            logRollbacks: rollback.logRollbacks,
          ));
          _pendingPeriodDate = null;
        });
        _persistChatHistory();
        _scrollToBottom();
        return;
      } else {
        setState(() {
          _chatHistory.add(
              _ChatMessage(text: text, isUser: true, time: DateTime.now()));
          _chatHistory.add(_ChatMessage(
            text:
                'I understand, let\'s get that fixed right now. What day of your cycle or period are you on today? Just tell me (for example, "Day 4" or "started 3 days ago") and I will set it immediately.',
            isUser: false,
            time: DateTime.now(),
          ));
          _pendingPeriodDate = null;
        });
        _persistChatHistory();
        _scrollToBottom();
        return;
      }
    }

    // VISION Pillar Ten: Passive single-row daily communication telemetry.
    // Never consumes real companion memory slots.
    await _captureMessageMeta(text);

    final userMsgTime = DateTime.now();
    setState(() {
      _activeDayKey = ChatHistoryService.localDayKey(userMsgTime);
      _chatHistory.add(
        _ChatMessage(
          text: text,
          isUser: true,
          time: userMsgTime,
          turnId: turnId,
          deliveryState: 'sent',
          actionsExecuted: true,
        ),
      );
      _chatLoading = true;
    });
    _awaitingReplyAutoScroll = true;
    _scrollToBottom(force: true);

    // Stage A: Deterministic multi-intent, multi-date planning & verified execution.
    final beforeChatTurn = await _captureTurnStorageSnapshot();
    var prePlan = await _orchestrator.planTurn(
      userText: text,
      referenceDate: sessionDate,
      executor: executor,
    );
    prePlan = _enforcePeriodOverwriteConfirmation(
      prePlan,
      referenceDate: sessionDate,
      history: executor.readPeriodHistory(),
    );
    final preReport = await _orchestrator.executePlan(
      plan: prePlan,
      executor: executor,
    );

    final profile = ref.read(profileProvider);
    final cycleState = ref.read(cycleStateProvider);
    final todayEntry = ref.read(todayLogProvider);
    final patternProfile = ref.read(patternProfileProvider);
    final gapAnalysis = ref.read(cycleGapAnalysisProvider);
    if (profile == null || cycleState == null) {
      if (mounted) setState(() => _chatLoading = false);
      return;
    }

    final hasCycleAnchor = cycleState.isAnchored && cycleState.dayOfCycle > 0;
    final allSymptoms =
        {..._selectedSymptoms, ...?todayEntry?.symptoms}.toList();

    final conversationMessages = [
      ...contextMessagesSnapshot.map((m) => {
            'role': m.isUser ? 'user' : 'assistant',
            'content': m.text,
          }),
      {'role': 'user', 'content': text},
    ];

    if (preReport.systemFeedback.isNotEmpty) {
      conversationMessages.add({
        'role': 'system',
        'content': preReport.systemFeedback,
      });
    }

    final replyRes = await DeepSeekService.getChatMessageWithStatus(
      userName: profile.name,
      hasCycleAnchor: hasCycleAnchor,
      phase: cycleState.phase,
      dayOfCycle: cycleState.dayOfCycle,
      cycleLength: profile.averageCycleLength,
      mood: _selectedMood ?? todayEntry?.mood,
      energyLevel: todayEntry?.energyLevel,
      symptoms: allSymptoms,
      patternProfile: patternProfile,
      gapAnalysis: gapAnalysis,
      messages: conversationMessages,
      isPhaseCalibrating: cycleState.isPhaseCalibrating,
    );
    final response = replyRes.text;

    // Stage B: Safely corroborate & apply non-conflicting LLM-only supplements (e.g. Hinglish).
    final llmActions = replyRes.ok
        ? LunaAiOrchestrator.parseStructuredLlmTag(response)
        : const <Map<String, dynamic>>[];
    var cleanResponse = replyRes.ok
        ? LunaAiOrchestrator.stripControlTagsFromResponse(response)
        : '';
    final postReport = replyRes.ok
        ? await _orchestrator.mergeAndExecuteLlmSupplement(
            userText: text,
            referenceDate: sessionDate,
            llmActions: llmActions,
            priorReport: preReport,
            executor: executor,
          )
        : null;
    final chatTurnRollback = await _computeTurnRollback(beforeChatTurn);

    final allEffects = <AiAppliedLogEffect>[
      ...preReport.appliedEffects,
      ...?postReport?.appliedEffects,
    ];
    final allPending = <AiActionItem>[
      ...preReport.pendingItems,
      ...?postReport?.pendingItems,
    ];

    final hasDeterministicOutcome = prePlan.readAnswers.isNotEmpty ||
        allEffects.isNotEmpty ||
        allPending.isNotEmpty ||
        preReport.rejectedItems.isNotEmpty;

    // If AI reply genuinely failed AND no deterministic action/read satisfied the turn,
    // surface a clear Retry state rather than faking a delivered conversational reply.
    if (!replyRes.ok && !hasDeterministicOutcome) {
      if (!mounted || sendEpoch != _chatEpoch) return;
      setState(() {
        _chatHistory.add(
          _ChatMessage(
            text: replyRes.errorReason ?? 'Could not reach Luna right now.',
            isUser: false,
            time: DateTime.now(),
            turnId: turnId,
            deliveryState: 'failed',
            errorText: replyRes.errorReason ?? 'Connection issue. Tap retry.',
            actionsExecuted: true,
          ),
        );
        _chatLoading = false;
      });
      _persistChatHistory();
      if (_awaitingReplyAutoScroll || _isNearBottom()) {
        _scrollToBottom(force: true);
      }
      _awaitingReplyAutoScroll = false;
      return;
    }

    final isGenericFallback = cleanResponse.isEmpty ||
        cleanResponse.startsWith('I hear you, and your body is giving you clear signals right now.') ||
        cleanResponse.startsWith("I'm right here with you, always. Even while my cloud connection");
    if ((isGenericFallback || !replyRes.ok) && hasDeterministicOutcome) {
      final parts = <String>[
        if (prePlan.readAnswers.isNotEmpty) prePlan.readAnswers.join(' '),
        if (allEffects.isNotEmpty)
          'Got it, I saved: ${allEffects.map((e) => e.summary).toSet().join('; ')}.',
        if (preReport.rejectedItems.isNotEmpty)
          preReport.rejectedItems
              .map((r) => r.failureReason)
              .whereType<String>()
              .join(' '),
      ];
      if (parts.isNotEmpty) {
        cleanResponse = parts.join('\n\n').trim();
      } else if (allPending.isNotEmpty && prePlan.clarificationPrompts.isNotEmpty) {
        cleanResponse = prePlan.clarificationPrompts.join(' ').trim();
      }
    }
    if (allPending.isNotEmpty && !cleanResponse.contains('?') &&
        prePlan.clarificationPrompts.isNotEmpty) {
      cleanResponse =
          '$cleanResponse\n\n${prePlan.clarificationPrompts.join(' ')}'.trim();
    }

    if (allPending.isNotEmpty) {
      for (int i = 0; i < _chatHistory.length; i++) {
        if (_chatHistory[i].pendingActions.isNotEmpty &&
            _chatHistory[i].pendingActionsResolved == null) {
          _chatHistory[i] =
              _chatHistory[i].copyWith(pendingActionsResolved: false);
        }
      }
      _pendingAiItems = allPending;
    }

    final primaryLogEffect =
        allEffects.where((e) => !e.isPeriodChange && e.memoryId == null).firstOrNull ??
            allEffects.firstOrNull;
    final memId =
        allEffects.where((e) => e.memoryId != null).firstOrNull?.memoryId;
    final periodEffect =
        allEffects.where((e) => e.isPeriodChange).firstOrNull;
    final noteSummary = allEffects.isEmpty
        ? (chatTurnRollback.hasChanges ? chatTurnRollback.periodSummary : null)
        : allEffects.map((e) => e.summary).toSet().join(' · ');

    if (!mounted || sendEpoch != _chatEpoch) return;
    setState(() {
      _chatHistory.add(
        _ChatMessage(
          text: cleanResponse,
          isUser: false,
          time: DateTime.now(),
          turnId: turnId,
          deliveryState: 'sent',
          actionsExecuted: true,
          autoLogNote: noteSummary,
          autoLogDate: primaryLogEffect?.date ?? chatTurnRollback.primaryDate,
          autoLogPreviousEntry: primaryLogEffect?.previousEntry,
          previousPeriodDate: periodEffect?.previousAnchor,
          memoryId: memId,
          pendingActions: allPending,
          periodRollbackRestore: chatTurnRollback.periodRestore,
          periodRollbackDeleteIds: chatTurnRollback.periodDeleteIds,
          logRollbacks: chatTurnRollback.logRollbacks,
        ),
      );
      _chatLoading = false;
    });
    _persistChatHistory();
    // Preserve reading position if the user scrolled up to read older history while waiting.
    if (_awaitingReplyAutoScroll || _isNearBottom()) {
      _scrollToBottom(force: true);
    }
    _awaitingReplyAutoScroll = false;
    await _updateDynamicChips();
  }

  /// Robust memory extractor that handles nested braces, newlines, escaped quotes,
  /// and complex punctuation (Loophole 7 fix).
  static Map<String, String>? _parseMemoryFromRawLog(String rawLog) {
    if (rawLog.isEmpty) return null;
    final memIdx = rawLog.indexOf('"memory"');
    if (memIdx == -1) return null;
    final braceStart = rawLog.indexOf('{', memIdx);
    if (braceStart == -1) return null;

    int depth = 0;
    bool inQuote = false;
    bool isEscaped = false;
    int braceEnd = -1;

    for (int i = braceStart; i < rawLog.length; i++) {
      final char = rawLog[i];
      if (inQuote) {
        if (isEscaped) {
          isEscaped = false;
        } else if (char == r'\') {
          isEscaped = true;
        } else if (char == '"') {
          inQuote = false;
        }
      } else {
        if (char == '"') {
          inQuote = true;
        } else if (char == '{') {
          depth++;
        } else if (char == '}') {
          depth--;
          if (depth == 0) {
            braceEnd = i;
            break;
          }
        }
      }
    }

    if (braceEnd != -1) {
      final memSubstring = rawLog.substring(braceStart, braceEnd + 1);
      try {
        final decoded = jsonDecode(memSubstring) as Map<String, dynamic>;
        final cat = decoded['category']?.toString().trim();
        final note = decoded['note']?.toString().trim();
        if (note != null && note.isNotEmpty) {
          return {'category': cat ?? 'preference', 'note': note};
        }
      } catch (_) {}
    }

    // Fallback extraction across newlines and escaped quotes
    final remainder = rawLog.substring(memIdx);
    final catMatch = RegExp(r'"category"\s*:\s*"([^"\\]*(?:\\.[^"\\]*)*)"').firstMatch(remainder);
    final noteMatch = RegExp(r'"note"\s*:\s*"((?:[^"\\]|\\.)*)"', dotAll: true).firstMatch(remainder);
    if (noteMatch != null) {
      final cat = catMatch?.group(1)?.replaceAll(r'\"', '"');
      final note = noteMatch.group(1)?.replaceAll(r'\"', '"').replaceAll(r'\n', '\n');
      if (note != null && note.trim().isNotEmpty) {
        return {'category': cat ?? 'preference', 'note': note.trim()};
      }
    }
    return null;
  }

  bool _hasExplicitSymptomAttributionForDate(String text) =>
      PeriodDateExtractor.hasExplicitSymptomAttributionForDate(text);

  bool _isSymptomCorroborated(String symptom, String lowerText) {
    final sLower = symptom.toLowerCase().trim();
    switch (sLower) {
      case 'headache':
      case 'migraine':
        return RegExp(r'\b(headache|headaches|migraine|migraines|head\s+hurts|head\s+pain)\b').hasMatch(lowerText);
      case 'nausea':
        return RegExp(r'\b(nausea|nauseous|nauseated|sick\s+to\s+my\s+stomach|vomit|throwing\s+up|queasy)\b').hasMatch(lowerText);
      case 'cramps':
      case 'cramp':
        return RegExp(r'\b(cramp|cramps|cramping|period\s+pain|pelvic\s+pain)\b').hasMatch(lowerText);
      case 'bloating':
      case 'bloat':
        return RegExp(r'\b(bloat|bloated|bloating|puffy|water\s+retention)\b').hasMatch(lowerText);
      case 'fatigue':
        return RegExp(r'\b(fatigue|fatigued|tired|exhausted|drained|no\s+energy|weary|wiped\s+out)\b').hasMatch(lowerText);
      case 'brain fog':
      case 'brainfog':
        return RegExp(r'\b(brain\s+fog|foggy|can\x27?t\s+focus|unfocused|hazy)\b').hasMatch(lowerText);
      case 'anxious':
      case 'anxiety':
        return RegExp(r'\b(anxious|anxiety|panic|worried|nervous|on\s+edge)\b').hasMatch(lowerText);
      case 'irritable':
      case 'irritability':
        return RegExp(r'\b(irritable|irritated|irritability|angry|cranky|moody|short\s+tempered)\b').hasMatch(lowerText);
      case 'cravings':
      case 'craving':
        return RegExp(r'\b(craving|cravings|hungry|snack|chocolate|sweet|salty)\b').hasMatch(lowerText);
      case 'backache':
      case 'back pain':
        return RegExp(r'\b(backache|back\s+pain|lower\s+back)\b').hasMatch(lowerText);
      case 'tender':
      case 'tender breasts':
      case 'breast tenderness':
        return RegExp(r'\b(tender|sore\s+breasts?|breast\s+pain|breasts?\s+hurt)\b').hasMatch(lowerText);
      case 'acne':
      case 'breakouts':
        return RegExp(r'\b(acne|breakout|breakouts|pimple|pimples|skin)\b').hasMatch(lowerText);
      case 'insomnia':
        return RegExp(r'\b(insomnia|can\x27?t\s+sleep|trouble\s+sleeping|sleepless)\b').hasMatch(lowerText);
      case 'period':
        return RegExp(r'\b(period|bleeding|started\s+bleeding|got\s+my\s+period)\b').hasMatch(lowerText);
      default:
        return lowerText.contains(sLower);
    }
  }

  /// Unified multi-layer auto-logging engine:
  /// Combines AI structured JSON log, tag parsing, and deterministic text heuristics.
  ///
  /// MULTILINGUAL FIX (Bugs 2+5): We track two provenance pools:
  ///   - aiEmitted*: values extracted from AI JSON/[LOG:...] -- trusted regardless of userText language
  ///   - heuristic*: values detected by English-only Dart scanner -- require English corroboration
  /// The final merged value uses aiEmitted if available, otherwise heuristic (if corroborated).
  Future<_AutoLogResult?> _processAutoLog({
    String? rawAiLog,
    Map<String, dynamic>? logMap,
    required String userText,
    MoodLevel? fallbackMood,
    List<String>? fallbackSymptoms,
    bool hasSpecificDateRequest = false,
    DateTime? sessionDate,
    bool suppressPeriodStartWrite = false,
  }) async {
    // AI-emitted provenance (language-agnostic, from DeepSeek structured output)
    bool? aiEmittedPeriodStarted;
    FlowLevel? aiEmittedFlow;
    CrampLevel? aiEmittedCramps;
    MoodLevel? aiEmittedMood;
    int? aiEmittedEnergy;
    SleepQuality? aiEmittedSleep;
    String? aiEmittedNotes;
    String? aiEmittedMemoryCategory;
    String? aiEmittedMemoryNote;
    final aiEmittedSymptoms = <String>[];

    // Heuristic provenance (English-only Dart scanner -- corroboration required)
    bool? heuristicPeriodStarted;
    FlowLevel? heuristicFlow;
    CrampLevel? heuristicCramps;
    MoodLevel? heuristicMood = fallbackMood;
    int? heuristicEnergy;
    SleepQuality? heuristicSleep;
    final heuristicSymptoms = <String>[...?fallbackSymptoms];

    // Convenience: populate detectedSymptoms from fallback (for backwards compat)
    final detectedSymptoms = <String>[...?fallbackSymptoms];

    // 1. Process logMap (from AI JSON response in check-in mode)
    // Values go into aiEmitted* -- trusted regardless of userText language
    if (logMap != null) {
      if (logMap['periodStarted'] is bool) {
        aiEmittedPeriodStarted = logMap['periodStarted'] as bool;
      } else if (logMap['periodStarted'] is String) {
        aiEmittedPeriodStarted =
            (logMap['periodStarted'] as String).toLowerCase() == 'true';
      }

      if (logMap['flow'] is String) {
        final fStr = (logMap['flow'] as String).toLowerCase().trim();
        aiEmittedFlow = FlowLevel.values.cast<FlowLevel?>().firstWhere(
              (f) => f?.name.toLowerCase() == fStr,
              orElse: () => null,
            );
      }

      if (logMap['cramps'] is String) {
        final cStr = (logMap['cramps'] as String).toLowerCase().trim();
        aiEmittedCramps = CrampLevel.values.cast<CrampLevel?>().firstWhere(
              (c) => c?.name.toLowerCase() == cStr,
              orElse: () => null,
            );
      }

      if (logMap['mood'] is String) {
        final mStr = (logMap['mood'] as String).toLowerCase().trim();
        aiEmittedMood = MoodLevel.values.cast<MoodLevel?>().firstWhere(
              (m) => m?.name.toLowerCase() == mStr,
              orElse: () => null,
            );
      }

      if (logMap['energy'] is num) {
        aiEmittedEnergy = (logMap['energy'] as num).toInt();
      } else if (logMap['energy'] is String) {
        aiEmittedEnergy = int.tryParse(logMap['energy'] as String);
      }

      if (logMap['sleep'] is String) {
        final sStr = (logMap['sleep'] as String).toLowerCase().trim();
        aiEmittedSleep = SleepQuality.values.cast<SleepQuality?>().firstWhere(
              (s) => s?.name.toLowerCase() == sStr,
              orElse: () => null,
            );
      }

      if (logMap['notes'] is String) {
        final nStr = (logMap['notes'] as String).trim();
        if (nStr.isNotEmpty) aiEmittedNotes = nStr;
      }

      if (logMap['memory'] is Map) {
        final mem = logMap['memory'] as Map;
        final cat = mem['category']?.toString().trim() ?? 'preference';
        final note = mem['note']?.toString().trim() ?? '';
        if (note.isNotEmpty) {
          aiEmittedMemoryCategory = cat;
          aiEmittedMemoryNote = note;
        }
      }

      if (logMap['symptoms'] is List) {
        for (final s in (logMap['symptoms'] as List)) {
          final sStr = s.toString().trim();
          if (sStr.isNotEmpty && !aiEmittedSymptoms.contains(sStr)) {
            aiEmittedSymptoms.add(sStr);
          }
        }
      }
    }


    // 2. Process rawAiLog string (from [LOG:...] in chat mode)
    // Values go into aiEmitted* -- trusted regardless of userText language
    if (rawAiLog != null && rawAiLog.trim().isNotEmpty) {
      String trimmedLog = rawAiLog.trim();
      if (trimmedLog.endsWith(']')) {
        trimmedLog = trimmedLog.substring(0, trimmedLog.length - 1).trim();
      }

      bool parsedAsJson = false;
      if (trimmedLog.startsWith('{') && trimmedLog.endsWith('}')) {
        try {
          final map = jsonDecode(trimmedLog) as Map<String, dynamic>;
          parsedAsJson = true;

          if (map['periodStarted'] is bool) {
            aiEmittedPeriodStarted = map['periodStarted'] as bool;
          } else if (map['periodStarted'] is String) {
            aiEmittedPeriodStarted =
                (map['periodStarted'] as String).toLowerCase() == 'true';
          }

          if (map['flow'] is String) {
            final fStr = (map['flow'] as String).toLowerCase().trim();
            aiEmittedFlow = FlowLevel.values.cast<FlowLevel?>().firstWhere(
                  (f) => f?.name.toLowerCase() == fStr,
                  orElse: () => aiEmittedFlow,
                );
          }

          if (map['cramps'] is String) {
            final cStr = (map['cramps'] as String).toLowerCase().trim();
            aiEmittedCramps = CrampLevel.values.cast<CrampLevel?>().firstWhere(
                  (c) => c?.name.toLowerCase() == cStr,
                  orElse: () => aiEmittedCramps,
                );
          }

          if (map['mood'] is String) {
            final mStr = (map['mood'] as String).toLowerCase().trim();
            aiEmittedMood = MoodLevel.values.cast<MoodLevel?>().firstWhere(
                  (m) => m?.name.toLowerCase() == mStr,
                  orElse: () => aiEmittedMood,
                );
          }

          if (map['energy'] is num) {
            aiEmittedEnergy = (map['energy'] as num).toInt();
          } else if (map['energy'] is String) {
            aiEmittedEnergy = int.tryParse(map['energy'] as String) ?? aiEmittedEnergy;
          }

          if (map['sleep'] is String) {
            final sStr = (map['sleep'] as String).toLowerCase().trim();
            aiEmittedSleep = SleepQuality.values.cast<SleepQuality?>().firstWhere(
                  (s) => s?.name.toLowerCase() == sStr,
                  orElse: () => aiEmittedSleep,
                );
          }

          if (map['notes'] is String) {
            final nStr = (map['notes'] as String).trim();
            if (nStr.isNotEmpty) aiEmittedNotes = nStr;
          }

          if (map['memory'] is Map) {
            final mem = map['memory'] as Map;
            final cat = mem['category']?.toString().trim() ?? 'preference';
            final note = mem['note']?.toString().trim() ?? '';
            if (note.isNotEmpty) {
              aiEmittedMemoryCategory = cat;
              aiEmittedMemoryNote = note;
            }
          }

          if (map['symptoms'] is List) {
            for (final s in (map['symptoms'] as List)) {
              final sStr = s.toString().trim();
              if (sStr.isNotEmpty && !aiEmittedSymptoms.contains(sStr)) {
                aiEmittedSymptoms.add(sStr);
              }
            }
          }
        } catch (_) {}
      }

      if (!parsedAsJson) {
        // Regex fallback for malformed JSON -- still treated as AI-emitted
        final pMatch = RegExp(r'periodStarted\s*[:=]\s*(true|false)',
                caseSensitive: false)
            .firstMatch(trimmedLog);
        if (pMatch != null) {
          aiEmittedPeriodStarted = pMatch.group(1)?.toLowerCase() == 'true';
        }

        final flowMatch = RegExp(r'flow\s*[:=]\s*(\w+)', caseSensitive: false)
            .firstMatch(trimmedLog);
        if (flowMatch != null) {
          final fStr = flowMatch.group(1)?.toLowerCase();
          aiEmittedFlow = FlowLevel.values.cast<FlowLevel?>().firstWhere(
                (f) => f?.name.toLowerCase() == fStr,
                orElse: () => aiEmittedFlow,
              );
        }

        final crampsMatch =
            RegExp(r'cramps\s*[:=]\s*(\w+)', caseSensitive: false)
                .firstMatch(trimmedLog);
        if (crampsMatch != null) {
          final cStr = crampsMatch.group(1)?.toLowerCase();
          aiEmittedCramps = CrampLevel.values.cast<CrampLevel?>().firstWhere(
                (c) => c?.name.toLowerCase() == cStr,
                orElse: () => aiEmittedCramps,
              );
        }

        final moodMatch = RegExp(r'mood\s*[:=]\s*(\w+)', caseSensitive: false)
            .firstMatch(trimmedLog);
        if (moodMatch != null) {
          final moodStr = moodMatch.group(1)?.toLowerCase();
          aiEmittedMood = MoodLevel.values.cast<MoodLevel?>().firstWhere(
                (m) => m?.name.toLowerCase() == moodStr,
                orElse: () => aiEmittedMood,
              );
        }

        final energyMatch =
            RegExp(r'energy\s*[:=]\s*(\d+)', caseSensitive: false)
                .firstMatch(trimmedLog);
        if (energyMatch != null) {
          aiEmittedEnergy = int.tryParse(energyMatch.group(1) ?? '') ?? aiEmittedEnergy;
        }

        final sleepMatch =
            RegExp(r'sleep\s*[:=]\s*(\w+)', caseSensitive: false)
                .firstMatch(trimmedLog);
        if (sleepMatch != null) {
          final sStr = sleepMatch.group(1)?.toLowerCase();
          aiEmittedSleep = SleepQuality.values.cast<SleepQuality?>().firstWhere(
                (s) => s?.name.toLowerCase() == sStr,
                orElse: () => aiEmittedSleep,
              );
        }

        final notesMatch =
            RegExp(r'notes\s*[:=]\s*["\\x27]([^"\\x27]+)["\\x27]', caseSensitive: false)
                .firstMatch(trimmedLog);
        if (notesMatch != null) {
          aiEmittedNotes = notesMatch.group(1)?.trim();
        }

        final symptomsMatch =
            RegExp(r'symptoms\s*[:=]\s*\[([^\]]*)\]', caseSensitive: false)
                .firstMatch(trimmedLog);
        if (symptomsMatch != null) {
          final rawList = symptomsMatch.group(1)?.split(',') ?? [];
          for (final item in rawList) {
            final trimmed =
                item.replaceAll('"', '').replaceAll("'", '').trim();
            if (trimmed.isNotEmpty && !aiEmittedSymptoms.contains(trimmed)) {
              aiEmittedSymptoms.add(trimmed);
            }
          }
        }

        // Robust fallback for memory nested object (handles malformed JSON, nested braces, newlines, escaped quotes)
        if (aiEmittedMemoryNote == null) {
          final mem = _parseMemoryFromRawLog(rawAiLog);
          if (mem != null) {
            aiEmittedMemoryCategory = mem['category'];
            aiEmittedMemoryNote = mem['note'];
          }
        }
      }
    }


    // 3. Intelligent Heuristic Scanner on userText (English-only -- for corroboration only)
    // Results go into heuristic* variables. Corroboration guard ONLY nullifies heuristic values.
    // AI-emitted values are NEVER nullified here.
    if (userText.trim().isNotEmpty &&
        !LunaAiOrchestrator.shouldSuppressDirectPeriodMutation(userText)) {
      final lower = userText
          .toLowerCase()
          .replaceAll(
            RegExp(
              r'\b(?:no|without|don\x27?t\s+have|not\s+having|not\s+feeling)\s+(?:any\s+|more\s+)?(?:cramps?|cramping|bleeding|flow|spotting|headaches?|migraines?|nausea|bloating|fatigue|tired|exhausted|anxious|irritable|backache|dizziness|acne|insomnia)\b',
            ),
            ' ',
          );

      // Flow scanner (heuristic) -- map spotting (e.g. "light spotting", "spotting") cleanly before light flow
      if (RegExp(r'\b(high\s+flow|heavy\s+flow|heavy\s+bleeding)\b').hasMatch(lower)) {
        heuristicFlow = FlowLevel.heavy;
      } else if (RegExp(r'\b(medium\s+flow|moderate\s+flow)\b').hasMatch(lower)) {
        heuristicFlow = FlowLevel.medium;
      } else if (RegExp(r'\bspotting\b').hasMatch(lower)) {
        heuristicFlow = FlowLevel.spotting;
      } else if (RegExp(r'\b(light\s+flow)\b').hasMatch(lower)) {
        heuristicFlow = FlowLevel.light;
      }

      // Period start scanner (heuristic)
      if (RegExp(r'\b(period\s+started|got\s+my\s+period|started\s+my\s+period|started\s+bleeding|my\s+period\s+came|period\s+is\s+here)\b').hasMatch(lower)) {
        heuristicPeriodStarted = true;
      }

      // Cramps scanner (heuristic)
      if (RegExp(r'\b(max\s+cramps|severe\s+cramps|terrible\s+cramps|worst\s+cramps|awful\s+cramps|intense\s+cramps)\b').hasMatch(lower)) {
        heuristicCramps = CrampLevel.severe;
      } else if (RegExp(r'\b(bad\s+cramps|moderate\s+cramps|painful\s+cramps|cramping\s+badly)\b').hasMatch(lower)) {
        heuristicCramps = CrampLevel.moderate;
      } else if (RegExp(r'\b(mild\s+cramps|slight\s+cramps|little\s+cramps)\b').hasMatch(lower)) {
        heuristicCramps = CrampLevel.mild;
      } else if (RegExp(r'\b(cramp|cramps|cramping)\b').hasMatch(lower)) {
        heuristicCramps = CrampLevel.moderate;
      }

      // Energy scanner (heuristic)
      if (RegExp(r'\b([o0]|zero|no)\s+energy\b').hasMatch(lower)) {
        heuristicEnergy = 1;
      } else if (RegExp(r'\b(low\s+energy|exhausted|drained|no\s+stamina)\b').hasMatch(lower)) {
        heuristicEnergy = 1;
      } else if (RegExp(r'\b(high\s+energy|energized|energetic)\b').hasMatch(lower)) {
        heuristicEnergy = 5;
      }

      // Sleep scanner (heuristic)
      if (RegExp(r'\b(worst\s+sleep|poor\s+sleep|terrible\s+sleep|awful\s+sleep|bad\s+sleep|couldn\x27?t\s+sleep|insomnia)\b').hasMatch(lower)) {
        heuristicSleep = SleepQuality.poor;
      } else if (RegExp(r'\b(deep\s+sleep|great\s+sleep|amazing\s+sleep|best\s+sleep)\b').hasMatch(lower)) {
        heuristicSleep = SleepQuality.great;
      }

      // Mood scanner (heuristic)
      if (RegExp(r'\b(day\s+is\s+ruined|struggling|crying|depressed|can\x27?t\s+take\s+this|miserable|overwhelmed)\b').hasMatch(lower)) {
        heuristicMood = MoodLevel.struggling;
      } else if (RegExp(r'\b(sad|down|low|gloomy|unhappy)\b').hasMatch(lower)) {
        heuristicMood = MoodLevel.low;
      } else if (RegExp(r'\b(amazing|thriving|fantastic|wonderful)\b').hasMatch(lower)) {
        heuristicMood = MoodLevel.thriving;
      }

      // Symptoms scanner (heuristic) -- expanded list (Bug 6 fix)
      void checkHeuristicSymptom(RegExp reg, String name) {
        if (reg.hasMatch(lower) && !heuristicSymptoms.contains(name)) {
          heuristicSymptoms.add(name);
        }
      }
      checkHeuristicSymptom(RegExp(r'\b(headache|headaches|migraine)\b'), 'Headache');
      checkHeuristicSymptom(RegExp(r'\b(cramp|cramps|cramping)\b'), 'Cramps');
      checkHeuristicSymptom(RegExp(r'\b(bloat|bloated|bloating)\b'), 'Bloating');
      checkHeuristicSymptom(RegExp(r'\b(fatigue|fatigued|tired|exhausted)\b'), 'Fatigue');
      checkHeuristicSymptom(RegExp(r'\b(brain\s+fog|foggy|cant\s+focus|cant\s+think)\b'), 'Brain fog');
      checkHeuristicSymptom(RegExp(r'\b(anxious|anxiety|panic|panicking)\b'), 'Anxious');
      checkHeuristicSymptom(RegExp(r'\b(irritable|irritated|angry|moody|snappy)\b'), 'Irritable');
      checkHeuristicSymptom(RegExp(r'\b(craving|cravings|craved)\b'), 'Cravings');
      checkHeuristicSymptom(RegExp(r'\b(backache|back\s+pain|lower\s+back)\b'), 'Backache');
      checkHeuristicSymptom(RegExp(r'\b(tender|breast\s+pain|sore\s+breasts?)\b'), 'Tender');
      checkHeuristicSymptom(RegExp(r'\b(nausea|nauseous|nauseated|queasy)\b'), 'Nausea');
      checkHeuristicSymptom(RegExp(r'\b(dizziness|dizzy|lightheaded)\b'), 'Dizziness');
      checkHeuristicSymptom(RegExp(r'\b(acne|breakout|breakouts|pimple|pimples)\b'), 'Acne');
      checkHeuristicSymptom(RegExp(r'\b(insomnia|can\x27?t\s+sleep|sleepless)\b'), 'Insomnia');
      checkHeuristicSymptom(RegExp(r'\b(swollen|swelling|puffy|edema)\b'), 'Swelling');
      checkHeuristicSymptom(RegExp(r'\b(hot\s+flash|hot\s+flashes|flushes|sweating)\b'), 'Hot flashes');
      checkHeuristicSymptom(RegExp(r'\b(constipat|diarrhea|loose\s+stool|stomach\s+pain|gut|digestion)\b'), 'Digestive issues');

      // Corroboration guards: ONLY nullify heuristic-detected values.
      // AI-emitted values are protected and never touched here.
      final hasFlowMention = RegExp(
        r'\b(flow|bleeding|bleed|bled|spotting|heavy|light|medium|moderate\s+flow|period\s+blood|blood|tampon|pad|cup)\b',
      ).hasMatch(lower);
      if (!hasFlowMention) {
        heuristicFlow = null; // only nullify heuristic, not aiEmittedFlow
      }

      final hasSleepMention = RegExp(
        r'\b(sleep|slept|sleeping|insomnia|restless|woke\s+up|awake|nightmare|rested)\b',
      ).hasMatch(lower);
      if (!hasSleepMention) {
        heuristicSleep = null;
      }

      final hasEnergyMention = RegExp(
        r'\b(energy|tired|exhausted|fatigue|fatigued|drained|stamina|sluggish|lethargic|energetic|weary|wiped\s+out)\b',
      ).hasMatch(lower);
      if (!hasEnergyMention) {
        heuristicEnergy = null;
      }

      final hasMoodMention = RegExp(
        r'\b(mood|feeling|felt|feel|sad|happy|anxious|crying|depressed|angry|calm|thriving|miserable|low|overwhelmed|struggling|okay|great|good|irritated|irritable|emotional|stressed)\b',
      ).hasMatch(lower);
      if (!hasMoodMention && fallbackMood == null) {
        heuristicMood = null;
      }

      final hasCrampsMention = RegExp(
        r'\b(cramp|cramps|cramping|uterine|pelvic\s+pain|period\s+pain)\b',
      ).hasMatch(lower);
      if (!hasCrampsMention) {
        heuristicCramps = null;
      }

      // Symptom corroboration: only keep heuristic symptoms that are confirmed in userText
      final corroborated = <String>[];
      for (final s in heuristicSymptoms) {
        if (_isSymptomCorroborated(s, lower)) {
          if (!corroborated.contains(s)) corroborated.add(s);
        }
      }
      heuristicSymptoms.clear();
      heuristicSymptoms.addAll(corroborated);
    }

    // Resolve target date from text or AI output
    final targetResult = PeriodDateExtractor.extractTargetDate(
      userText,
      referenceDate: sessionDate,
    );
    if (targetResult.isFuture) {
      // Future dates are stored in companion memory, NEVER logged to database.
      return null;
    }

    final now = sessionDate ?? DateTime.now();
    final todayMidnight = DateTime(now.year, now.month, now.day);
    DateTime targetDate;
    if (targetResult.isExplicit) {
      targetDate = DateTime(targetResult.date.year, targetResult.date.month, targetResult.date.day);
    } else {
      // CRITICAL BIOLOGICAL FIX: Never trust AI's `detectedDateStr` if the user didn't explicitly
      // state a target date. The AI often hallucinates the period start date (e.g. 3 days ago)
      // as the symptom log date. If user just says "Day 4, I have a headache", the headache is TODAY.
      targetDate = todayMidnight;
    }

    final isToday = targetDate.year == now.year &&
        targetDate.month == now.month &&
        targetDate.day == now.day;

    // GHOST SYMPTOM GUARD (Bug 1 fix):
    // If the user is referencing a past date WITHOUT explicitly attributing symptoms to it
    // (e.g. "my last period was on Aug 20" -- purely an anchor mention), do NOT stamp today's
    // already-logged symptoms onto that historical date. Clear all non-period biomarkers.
    if (!isToday && !_hasExplicitSymptomAttributionForDate(userText)) {
      aiEmittedSymptoms.clear();
      // Keep aiEmittedPeriodStarted and aiEmittedFlow -- those ARE date-specific.
      // Clear subjective biomarkers that belong to today's context, not the historical date.
      aiEmittedCramps = null;
      aiEmittedMood = null;
      aiEmittedSleep = null;
      aiEmittedEnergy = null;
      aiEmittedNotes = null;
      heuristicCramps = null;
      heuristicMood = null;
      heuristicSleep = null;
      heuristicEnergy = null;
      heuristicSymptoms.clear();
      detectedSymptoms.clear();
    }

    // 3b. MERGE STEP: Resolve final values.
    // Rule: aiEmitted wins when available (language-agnostic, trusted).
    // Otherwise use corroborated heuristic value.
    // Fallback mood (from UI chip) is lowest priority.
    final bool? detectedPeriodStarted = aiEmittedPeriodStarted ?? heuristicPeriodStarted;
    final FlowLevel? detectedFlow = aiEmittedFlow ?? heuristicFlow;
    final CrampLevel? detectedCramps = (!isToday && !_hasExplicitSymptomAttributionForDate(userText))
        ? null
        : (aiEmittedCramps ?? heuristicCramps);
    final MoodLevel? detectedMood = (!isToday && !_hasExplicitSymptomAttributionForDate(userText))
        ? null
        : (aiEmittedMood ?? heuristicMood); // heuristicMood includes fallbackMood
    final int? detectedEnergy = (!isToday && !_hasExplicitSymptomAttributionForDate(userText))
        ? null
        : (aiEmittedEnergy ?? heuristicEnergy);
    final SleepQuality? detectedSleep = (!isToday && !_hasExplicitSymptomAttributionForDate(userText))
        ? null
        : (aiEmittedSleep ?? heuristicSleep);
    final String? detectedNotes = (!isToday && !_hasExplicitSymptomAttributionForDate(userText))
        ? null
        : aiEmittedNotes;
    final String? detectedMemoryCategory = aiEmittedMemoryCategory;
    final String? detectedMemoryNote = aiEmittedMemoryNote;

    // Merge symptoms: AI-emitted symptoms + corroborated heuristic symptoms (deduplicated)
    if (isToday || _hasExplicitSymptomAttributionForDate(userText)) {
      for (final s in aiEmittedSymptoms) {
        if (!detectedSymptoms.contains(s)) detectedSymptoms.add(s);
      }
      for (final s in heuristicSymptoms) {
        if (!detectedSymptoms.contains(s)) detectedSymptoms.add(s);
      }
    } else {
      detectedSymptoms.clear();
    }

    // If the log is for a past date, or user specified a specific period date,
    // or check-in held a conflicting shift for confirmation, NEVER auto-anchor periodStarted!
    bool? resolvedPeriodStarted = detectedPeriodStarted;
    FlowLevel? resolvedFlow = detectedFlow;
    if (suppressPeriodStartWrite) {
      resolvedPeriodStarted = false;
    } else if (resolvedPeriodStarted == true) {
      final history = ref.read(periodHistoryProvider);
      final alreadyStart = history.any(
        (p) => p.startDate.calendarDaysDifference(targetDate) == 0,
      );
      if (!alreadyStart &&
          CycleEngine.inspectStartCandidate(targetDate, history).hasConflict) {
        resolvedPeriodStarted = false;
      }
    }
    if (!isToday || hasSpecificDateRequest) {
      if (isToday) {
        resolvedPeriodStarted = false;
        resolvedFlow = null;
      }
    }

    // The dated log and its explicit start are committed together by addEntry.

    // 6. Persist memory if captured
    String? savedMemoryId;
    if (detectedMemoryNote != null && detectedMemoryNote.isNotEmpty) {
      savedMemoryId = LunaMemoryEntry.newId();
      await StorageService.saveMemory(
        LunaMemoryEntry(
          id: savedMemoryId,
          category: detectedMemoryCategory ?? 'preference',
          content: detectedMemoryNote,
          createdAt: now,  // Use session-anchored now
        ),
      );
      // Immediately sync explicit memories to cloud (user's data, not meta)
      unawaited(CloudGroundTruthService.syncIfConnected());
    }


    // 7. DIFFING ENGINE (VISION Pillar One, Two & Three):
    // Only treat biomarkers as NEW if they actually differ from what was ALREADY logged on targetDate!
    final allEntries = ref.read(logEntriesProvider);
    final targetEntry = allEntries.where((e) =>
        e.date.year == targetDate.year &&
        e.date.month == targetDate.month &&
        e.date.day == targetDate.day).firstOrNull;

    final isNewMood = detectedMood != null && detectedMood != targetEntry?.mood;
    final isNewEnergy = detectedEnergy != null && detectedEnergy != targetEntry?.energyLevel;
    final isNewSleep = detectedSleep != null && detectedSleep != targetEntry?.sleepQuality;
    final isNewFlow = resolvedFlow != null && resolvedFlow != targetEntry?.flow;
    final isNewCramps = detectedCramps != null &&
        detectedCramps != CrampLevel.none &&
        detectedCramps != targetEntry?.cramps;
    final isNewPeriodStarted = resolvedPeriodStarted == true &&
        (targetEntry?.periodStarted != true);


    final existingSymptoms =
        LogEntry.canonicalizeSymptoms(targetEntry?.symptoms ?? []);
    final newSymptoms = <String>[];
    for (final s in LogEntry.canonicalizeSymptoms(detectedSymptoms)) {
      if (!existingSymptoms.contains(s) && !newSymptoms.contains(s)) {
        newSymptoms.add(s);
      }
    }

    final isNewNotes = detectedNotes != null &&
        detectedNotes.isNotEmpty &&
        !(targetEntry?.notes?.contains(detectedNotes) ?? false);

    final isNewMemory = detectedMemoryNote != null && detectedMemoryNote.isNotEmpty;

    final hasNewData = isNewMood ||
        isNewEnergy ||
        isNewSleep ||
        isNewFlow ||
        isNewCramps ||
        isNewPeriodStarted ||
        newSymptoms.isNotEmpty ||
        isNewNotes;

    // Save to LogEntry ONLY if there is genuinely new biomarker data
    if (hasNewData) {
      final entryId = targetEntry?.id ?? const Uuid().v4();
      final updatedSymptoms = LogEntry.canonicalizeSymptoms({
        ...?targetEntry?.symptoms,
        ...newSymptoms,
      });

      final updatedNotes = isNewNotes
          ? (targetEntry?.notes != null && targetEntry!.notes!.isNotEmpty
              ? '${targetEntry.notes} · $detectedNotes'
              : detectedNotes)
          : targetEntry?.notes;

      final newEntry = LogEntry(
        id: entryId,
        date: targetEntry?.date ?? targetDate,
        mood: detectedMood ?? targetEntry?.mood,
        energyLevel: detectedEnergy ?? targetEntry?.energyLevel,
        sleepQuality: detectedSleep ?? targetEntry?.sleepQuality,
        flow: resolvedFlow ?? targetEntry?.flow,
        cramps: detectedCramps ?? targetEntry?.cramps,
        symptoms: updatedSymptoms,
        notes: updatedNotes,
        periodStarted: isNewPeriodStarted || (targetEntry?.periodStarted ?? false),
      );


      await ref.read(logEntriesProvider.notifier).addEntry(newEntry);
    }

    // 8. Generate summary badge ONLY with items that were newly captured in this interaction
    final parts = <String>[];
    if (isNewPeriodStarted) {
      parts.add('Period started 🩸');
    }
    if (isNewFlow) {
      parts.add(
          '${resolvedFlow.name[0].toUpperCase()}${resolvedFlow.name.substring(1)} flow');
    }


    if (isNewCramps) {
      parts.add(
          '${detectedCramps.name[0].toUpperCase()}${detectedCramps.name.substring(1)} cramps');
    }
    if (isNewMood) parts.add(detectedMood.label);
    if (isNewEnergy) parts.add('$detectedEnergy/5 energy');
    if (isNewSleep) parts.add('${detectedSleep.label} sleep');

    // Individual, deduplicated canonical symptoms that are newly captured
    for (final s in newSymptoms) {
      if (s == 'Cramps' && isNewCramps) continue;
      if (s == 'Period' && isNewPeriodStarted) continue;
      parts.add(s);
    }

    // Discreet memory note indicator (never dump raw paragraphs into chips)
    if (isNewMemory) {
      parts.add('Remembered 💜');
    }

    if (parts.isEmpty) return null;

    final summary = parts.join(' · ');
    String fullSummary = summary;
    if (!isToday) {
      final dateLabel = '${_monthName(targetDate.month)} ${targetDate.day}';
      fullSummary = '$summary ($dateLabel)';
    }

    return _AutoLogResult(
      summary: fullSummary,
      date: targetDate,
      previousEntry: targetEntry,
      memoryId: savedMemoryId,
    );
  }

  bool _isNearBottom() {
    if (!_scrollController.hasClients) return true;
    final pos = _scrollController.position;
    return pos.pixels >= pos.maxScrollExtent - 96;
  }

  void _scrollToBottom({bool force = false}) {
    final shouldFollow = force || _isNearBottom();
    if (!shouldFollow) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final target = _scrollController.position.maxScrollExtent;
      final dur = LunaMotion.duration(context, LunaMotion.standard);
      if (dur == Duration.zero) {
        _scrollController.jumpTo(target);
      } else {
        _scrollController.animateTo(
          target,
          duration: dur,
          curve: LunaMotion.easeOut,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = ref.watch(phaseColorsProvider);
    final profile = ref.watch(profileProvider);
    final cycleState = ref.watch(cycleStateProvider);
    final patternProfile = ref.watch(patternProfileProvider);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
          if (didPop) return;
          if (_chatMode) {
            setState(() {
              _chatMode = false;
              _chatLoading = false;
            });
            return;
          }
          if (context.canPop()) {
            context.pop();
          } else {
            context.go('/home');
          }
        },
        child: AnimatedSwitcher(
          duration: LunaMotion.duration(context, LunaMotion.standard),
          switchInCurve: LunaMotion.easeOut,
          switchOutCurve: LunaMotion.easeIn,
          child: _chatMode
              ? KeyedSubtree(
                  key: const ValueKey('luna_chat_mode'),
                  child: _buildChatMode(context, colors, profile, cycleState),
                )
              : KeyedSubtree(
                  key: const ValueKey('luna_checkin_mode'),
                  child: Scaffold(
                    backgroundColor: colors.background,
                    resizeToAvoidBottomInset: true,
                    bottomNavigationBar: MediaQuery.of(context).viewInsets.bottom > 0
                        ? null
                        : const LunaBottomNav(currentIndex: 2),
                    body: Stack(
                children: [
                  // Ambient glow top-right
                  Positioned(
                    top: -80, right: -60,
                    child: Container(
                      width: 280, height: 280,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(colors: [
                          colors.primary.withValues(alpha: 0.18), Colors.transparent,
                        ]),
                      ),
                    ),
                  ),
                  // Ambient glow bottom-left
                  Positioned(
                    bottom: 100, left: -80,
                    child: Container(
                      width: 220, height: 220,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(colors: [
                          colors.secondary.withValues(alpha: 0.12), Colors.transparent,
                        ]),
                      ),
                    ),
                  ),

                  SafeArea(
                    bottom: false,
                    child: LayoutBuilder(
                      builder: (context, viewportConstraints) {
                        final gutter = LunaTokens.pageGutter(context);
                        final compactW = viewportConstraints.maxWidth < 340;
                        final compactH = viewportConstraints.maxHeight < 580;
                        final textScale =
                            MediaQuery.textScalerOf(context).scale(14) / 14.0;
                        final moodCols = (textScale >= 1.25 || compactW) ? 2 : 3;
                        final moodRatio = moodCols == 2
                            ? (textScale >= 1.35 ? 2.55 : 2.85)
                            : (compactH ? 1.88 : 1.62);
                        final orbSize = compactH ? 42.0 : 48.0;
                        final navClearance = LunaTokens.navBottomClearance(context);
                        final availH = (viewportConstraints.maxHeight -
                                navClearance -
                                (compactH ? 8 : 14))
                            .clamp(0.0, double.infinity);
                        final keyboardOpen =
                            MediaQuery.viewInsetsOf(context).bottom > 0;
                        final hasHistoryCard =
                            _getLastChatSnippet().isNotEmpty;
                        final extraBreath = (compactH || keyboardOpen)
                            ? 0.0
                            : (availH - (hasHistoryCard ? 600.0 : 510.0))
                                .clamp(0.0, 56.0);
                        final playCheckInEntrance =
                            LunaMotion.claimFirstEntrance(context, 'luna_checkin');
                        final contextLine = (cycleState != null &&
                                cycleState.isAnchored &&
                                cycleState.dayOfCycle > 0)
                            ? (cycleState.isPhaseCalibrating
                                ? 'Day ${cycleState.dayOfCycle} · Calibrating Rhythm'
                                : 'Day ${cycleState.dayOfCycle} · ${cycleState.phaseInfo.name} · ${cycleState.phaseInfo.tagline}')
                            : (StorageService.isCycleLengthUnknown()
                                ? 'Cycle Blueprint Pending'
                                : '${profile?.averageCycleLength ?? 28}-day baseline active');

                        return SingleChildScrollView(
                          padding: EdgeInsets.fromLTRB(
                            gutter,
                            compactH ? 8 : 14,
                            gutter,
                            navClearance,
                          ),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minHeight: (viewportConstraints.maxHeight -
                                      navClearance -
                                      (compactH ? 8 : 14))
                                  .clamp(0.0, double.infinity),
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.start,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                              // Unified compact companion header (keeps mood/composer above the fold)
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  if ((GoRouter.maybeOf(context)?.canPop() ??
                                      Navigator.of(context).canPop())) ...[
                                    Semantics(
                                      button: true,
                                      label: 'Back',
                                      child: InkWell(
                                        onTap: () {
                                          final router = GoRouter.maybeOf(context);
                                          if (router != null && router.canPop()) {
                                            router.pop();
                                          } else {
                                            Navigator.of(context).maybePop();
                                          }
                                        },
                                        borderRadius: BorderRadius.circular(12),
                                        child: Padding(
                                          padding: const EdgeInsets.all(6),
                                          child: Icon(
                                            Icons.arrow_back_ios_new_rounded,
                                            color: colors.onSurface.withValues(alpha: 0.6),
                                            size: 18,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                  ],
                                  AnimatedBuilder(
                                    animation: _pulseController,
                                    builder: (context, child) {
                                      return Container(
                                        width: orbSize,
                                        height: orbSize,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          gradient: RadialGradient(colors: [
                                            colors.primary.withValues(alpha: 0.9),
                                            colors.secondary.withValues(alpha: 0.5),
                                          ]),
                                          boxShadow: [
                                            BoxShadow(
                                              color: colors.primary.withValues(
                                                alpha: 0.28 + _pulseController.value * 0.16,
                                              ),
                                              blurRadius: 16 + _pulseController.value * 8,
                                              spreadRadius: 1,
                                            ),
                                          ],
                                        ),
                                        child: const Icon(
                                          Icons.nights_stay_rounded,
                                          size: 20,
                                          color: Colors.white,
                                        ),
                                      );
                                    },
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'Hey ${_formatDisplayName(profile?.name)}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: LunaTypography.displaySerif(
                                            colors.onSurface,
                                            fontSize: (compactW || moodCols == 2) ? 21 : 25,
                                            height: 1.05,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          contextLine,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: LunaTypography.label(
                                            colors.onSurface.withValues(alpha: 0.56),
                                            fontSize: 12,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Semantics(
                                    button: true,
                                    label: 'Open chat',
                                    child: InkWell(
                                      onTap: () {
                                        setState(() {
                                          _chatMode = true;
                                          _activeDayKey ??= ChatHistoryService.localDayKey(DateTime.now());
                                        });
                                        _awaitingReplyAutoScroll = true;
    _scrollToBottom(force: true);
                                      },
                                      borderRadius: BorderRadius.circular(12),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 6,
                                        ),
                                        decoration: BoxDecoration(
                                          color: colors.surface.withValues(alpha: 0.72),
                                          borderRadius: BorderRadius.circular(12),
                                          border: Border.all(
                                            color: colors.onSurface.withValues(alpha: 0.08),
                                            width: 1.0,
                                          ),
                                        ),
                                        child: Text(
                                          'Chat',
                                          style: LunaTypography.label(
                                            colors.accent,
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ).lunaEntrance(
                                context,
                                play: playCheckInEntrance,
                                duration: LunaMotion.standard,
                              ),

                              if (patternProfile.hasSufficientData) ...[
                                const SizedBox(height: 10),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 4.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: colors.primary.withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
                                    border: Border.all(
                                      color: colors.primary.withValues(alpha: 0.28),
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.psychology_alt_outlined,
                                        size: 13,
                                        color: colors.accent,
                                      ),
                                      const SizedBox(width: 6),
                                      Flexible(
                                        child: Text(
                                          'Pattern Memory · ${patternProfile.totalLogsAnalyzed} check-ins',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: LunaTypography.label(
                                            colors.accent,
                                            fontSize: 11,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],

                              if (_hasResumableHistory &&
                                  _response == null &&
                                  !_loading) ...[
                                const SizedBox(height: 12),
                                Material(
                                  color: Colors.transparent,
                                  child: InkWell(
                                    onTap: () {
                                      final preview = ChatHistoryService.getResumablePreview(
                                        _chatHistory.map((m) => m.toMap()).toList(),
                                      );
                                      setState(() {
                                        if (preview != null) {
                                          _activeDayKey = preview.dayKey;
                                        }
                                        _chatMode = true;
                                      });
                                      _awaitingReplyAutoScroll = true;
    _scrollToBottom(force: true);
                                    },
                                    borderRadius: BorderRadius.circular(16),
                                    child: Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 11,
                                      ),
                                      decoration: LunaTokens.cardSurface(
                                        colors,
                                        borderColor:
                                            colors.primary.withValues(alpha: 0.22),
                                        radius: 16,
                                      ),
                                      child: Row(
                                        crossAxisAlignment: moodCols == 2
                                            ? CrossAxisAlignment.start
                                            : CrossAxisAlignment.center,
                                        children: [
                                          Padding(
                                            padding: EdgeInsets.only(
                                              top: moodCols == 2 ? 2 : 0,
                                            ),
                                            child: Icon(
                                              Icons.chat_bubble_outline_rounded,
                                              size: 17,
                                              color: colors.accent,
                                            ),
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  'Continue conversation',
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: LunaTypography.label(
                                                    colors.accent,
                                                    fontSize: 11.5,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                                const SizedBox(height: 2),
                                                Text(
                                                  _getLastChatSnippet(),
                                                  maxLines: moodCols == 2 ? 2 : 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: LunaTypography.label(
                                                    colors.onSurface.withValues(alpha: 0.78),
                                                    fontSize: 12.5,
                                                    fontWeight: FontWeight.w400,
                                                  ),
                                                ),
                                                if (moodCols == 2) ...[
                                                  const SizedBox(height: 4),
                                                  Text(
                                                    'Jump back in →',
                                                    style: LunaTypography.label(
                                                      colors.accent,
                                                      fontSize: 11.5,
                                                      fontWeight: FontWeight.w600,
                                                    ),
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ),
                                          if (moodCols != 2) ...[
                                            const SizedBox(width: 8),
                                            Text(
                                              'Jump back in →',
                                              style: LunaTypography.label(
                                                colors.accent,
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                ).lunaEntrance(
                                  context,
                                  play: playCheckInEntrance,
                                  delay: const Duration(milliseconds: 50),
                                ),
                              ],
                            ],
                          ),

                          SizedBox(
                            height: (compactH ? 14.0 : 18.0) + extraBreath * 0.42,
                          ),

                              AnimatedSwitcher(
                                duration: LunaMotion.duration(context, LunaMotion.gentle),
                                reverseDuration: LunaMotion.duration(context, LunaMotion.fast),
                                switchInCurve: LunaMotion.easeOut,
                                switchOutCurve: LunaMotion.easeIn,
                                layoutBuilder: (currentChild, previousChildren) => Stack(
                                  alignment: Alignment.topCenter,
                                  children: [
                                    ...previousChildren,
                                    if (currentChild != null) currentChild,
                                  ],
                                ),
                                child: switch ((_loading, _response != null)) {
                                  (false, false) => KeyedSubtree(
                                      key: const ValueKey('checkin_form'),
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            'How are you feeling right now?',
                                            style: LunaTypography.cardTitle(
                                              colors.onSurface,
                                              fontSize: compactW ? 19.5 : 21,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ).lunaEntrance(
                                            context,
                                            play: playCheckInEntrance,
                                            delay: const Duration(milliseconds: 50),
                                          ),
                                          const SizedBox(height: 3),
                                          Text(
                                            'Be honest: Luna is here for you.',
                                            style: LunaTypography.label(
                                              colors.onSurface.withValues(alpha: 0.5),
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w400,
                                            ),
                                          ).lunaEntrance(
                                            context,
                                            play: playCheckInEntrance,
                                            delay: const Duration(milliseconds: 70),
                                          ),
                                const SizedBox(height: 12),

                                // Expressive Mood Grid (sleek horizontal pills at 2-col compact/large font, crisp 3x2 otherwise)
                                GridView.count(
                                  crossAxisCount: moodCols,
                                  shrinkWrap: true,
                                  physics: const NeverScrollableScrollPhysics(),
                                  crossAxisSpacing: compactW ? 8 : 10,
                                  mainAxisSpacing: compactW ? 8 : 10,
                                  childAspectRatio: moodRatio,
                                  children: MoodLevel.values.map((m) {
                                    final sel = _selectedMood == m;
                                    return Semantics(
                                      button: true,
                                      selected: sel,
                                      label: m.label,
                                      child: GestureDetector(
                                        onTap: () => setState(() {
                                          _selectedMood = sel ? null : m;
                                        }),
                                        child: AnimatedContainer(
                                          duration: const Duration(milliseconds: 200),
                                          padding: EdgeInsets.symmetric(
                                            horizontal: moodCols == 2 ? 10 : 6,
                                            vertical: 6,
                                          ),
                                          decoration: BoxDecoration(
                                            color: sel
                                                ? colors.primary.withValues(alpha: 0.24)
                                                : colors.surface.withValues(alpha: 0.72),
                                            borderRadius: BorderRadius.circular(14),
                                            border: Border.all(
                                              color: sel
                                                  ? colors.primary
                                                  : colors.onSurface.withValues(alpha: 0.08),
                                              width: 1.25,
                                            ),
                                          ),
                                          child: moodCols == 2
                                              ? Row(
                                                  children: [
                                                    Text(
                                                      m.emoji,
                                                      style: const TextStyle(fontSize: 18),
                                                    ),
                                                    const SizedBox(width: 6),
                                                    Expanded(
                                                      child: Text(
                                                        m.label,
                                                        maxLines: 2,
                                                        overflow: TextOverflow.ellipsis,
                                                        style: LunaTypography.label(
                                                          sel
                                                              ? colors.accent
                                                              : colors.onSurface.withValues(alpha: 0.8),
                                                          fontSize: 11.5,
                                                          fontWeight: FontWeight.w600,
                                                          height: 1.15,
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                )
                                              : Column(
                                                  mainAxisAlignment: MainAxisAlignment.center,
                                                  children: [
                                                    Text(
                                                      m.emoji,
                                                      style: const TextStyle(fontSize: 20),
                                                    ),
                                                    const SizedBox(height: 4),
                                                    Flexible(
                                                      child: Text(
                                                        m.label,
                                                        textAlign: TextAlign.center,
                                                        maxLines: 1,
                                                        overflow: TextOverflow.ellipsis,
                                                        style: LunaTypography.label(
                                                          sel
                                                              ? colors.accent
                                                              : colors.onSurface.withValues(alpha: 0.72),
                                                          fontSize: 11,
                                                          fontWeight: FontWeight.w600,
                                                          height: 1.15,
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                        ),
                                      ),
                                    );
                                  }).toList(),
                                ).lunaEntrance(
                                  context,
                                  play: playCheckInEntrance,
                                  delay: const Duration(milliseconds: 90),
                                ),

                                SizedBox(
                                  height: (compactH ? 14.0 : 18.0) + extraBreath * 0.16,
                                ),

                                Text(
                                  'Any specific symptoms today?',
                                  style: LunaTypography.label(
                                    colors.onSurface.withValues(alpha: 0.62),
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Builder(builder: (context) {
                                  final ordered = _orderedSymptoms(cycleState?.phase);
                                  final visible = _showAllSymptoms
                                      ? ordered
                                      : ordered
                                          .where((s) =>
                                              ordered.indexOf(s) < 6 ||
                                              _selectedSymptoms.contains(s))
                                          .toList();
                                  final hiddenCount = ordered.length - visible.length;
                                  return Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      ...visible.map((s) {
                                        final isSelected = _selectedSymptoms.contains(s);
                                        return GestureDetector(
                                          onTap: () {
                                            setState(() {
                                              if (isSelected) {
                                                _selectedSymptoms.remove(s);
                                              } else {
                                                _selectedSymptoms.add(s);
                                              }
                                            });
                                          },
                                          child: Semantics(
                                            button: true,
                                            selected: isSelected,
                                            label: s,
                                            child: AnimatedContainer(
                                              duration: const Duration(milliseconds: 150),
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 10,
                                                vertical: 5,
                                              ),
                                              decoration: BoxDecoration(
                                                color: isSelected
                                                    ? colors.accent.withValues(alpha: 0.18)
                                                    : colors.surface.withValues(alpha: 0.56),
                                                borderRadius: BorderRadius.circular(11),
                                                border: Border.all(
                                                  color: isSelected
                                                      ? colors.accent.withValues(alpha: 0.55)
                                                      : colors.onSurface.withValues(alpha: 0.08),
                                                  width: 1.2,
                                                ),
                                              ),
                                              child: Text(
                                                s,
                                                style: LunaTypography.label(
                                                  isSelected
                                                      ? colors.accent
                                                      : colors.onSurface.withValues(alpha: 0.72),
                                                  fontSize: 11.5,
                                                  fontWeight: FontWeight.w500,
                                                ),
                                              ),
                                            ),
                                          ),
                                        );
                                      }),
                                      if (hiddenCount > 0 || _showAllSymptoms)
                                        GestureDetector(
                                          onTap: () => setState(
                                            () => _showAllSymptoms = !_showAllSymptoms,
                                          ),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 10,
                                              vertical: 5,
                                            ),
                                            decoration: BoxDecoration(
                                              color: colors.primary.withValues(alpha: 0.1),
                                              borderRadius: BorderRadius.circular(11),
                                              border: Border.all(
                                                color: colors.primary.withValues(alpha: 0.24),
                                              ),
                                            ),
                                            child: Text(
                                              _showAllSymptoms
                                                  ? 'Less'
                                                  : '+ $hiddenCount more',
                                              style: LunaTypography.label(
                                                colors.accent,
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  );
                                }).lunaEntrance(
                                  context,
                                  play: playCheckInEntrance,
                                  delay: const Duration(milliseconds: 110),
                                ),

                                SizedBox(
                                  height: (compactH ? 16.0 : 20.0) + extraBreath * 0.42,
                                ),
                                // Grounded Companion Composer + Primary CTA Dock
                                Container(
                                  padding: EdgeInsets.all(compactH ? 10 : 12),
                                  decoration: LunaTokens.cardSurface(
                                    colors,
                                    elevated: true,
                                    borderColor: _textController.text.trim().isNotEmpty
                                        ? colors.accent.withValues(alpha: 0.35)
                                        : colors.onSurface.withValues(alpha: 0.09),
                                    radius: 18,
                                  ),
                                  child: Column(
                                    children: [
                                      TextField(
                                        controller: _textController,
                                        minLines: 2,
                                        maxLines: 3,
                                        textInputAction: TextInputAction.send,
                                        onChanged: (v) => setState(() {}),
                                        onSubmitted: (_) {
                                          if ((_selectedMood != null ||
                                                  _textController.text.trim().isNotEmpty) &&
                                              !_loading) {
                                            HapticFeedback.mediumImpact();
                                            _checkIn();
                                          }
                                        },
                                        style: LunaTypography.body(colors.onSurface, fontSize: 14),
                                        decoration: InputDecoration(
                                          filled: false,
                                          border: InputBorder.none,
                                          enabledBorder: InputBorder.none,
                                          focusedBorder: InputBorder.none,
                                          hintText:
                                              'Share what you\'re experiencing or ask Luna...',
                                          hintStyle: TextStyle(
                                            color: colors.onSurface.withValues(alpha: 0.44),
                                            fontSize: 13.5,
                                          ),
                                          contentPadding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 6,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      Builder(builder: (context) {
                                        final hasCheckInInput = _selectedMood != null ||
                                            _textController.text.trim().isNotEmpty;
                                        return GestureDetector(
                                          onTap: hasCheckInInput && !_loading
                                              ? () {
                                                  HapticFeedback.mediumImpact();
                                                  _checkIn();
                                                }
                                              : null,
                                          child: AnimatedContainer(
                                            duration: const Duration(milliseconds: 200),
                                            width: double.infinity,
                                            padding: const EdgeInsets.symmetric(vertical: 13),
                                            decoration: BoxDecoration(
                                              gradient: hasCheckInInput
                                                  ? LinearGradient(
                                                      colors: [colors.primary, colors.secondary],
                                                    )
                                                  : null,
                                              color: hasCheckInInput
                                                  ? null
                                                  : colors.primary.withValues(alpha: 0.2),
                                              borderRadius: BorderRadius.circular(13),
                                              border: hasCheckInInput
                                                  ? null
                                                  : Border.all(
                                                      color: colors.primary.withValues(alpha: 0.36),
                                                    ),
                                              boxShadow: hasCheckInInput
                                                  ? [
                                                      BoxShadow(
                                                        color:
                                                            colors.primary.withValues(alpha: 0.32),
                                                        blurRadius: 14,
                                                        offset: const Offset(0, 4),
                                                      ),
                                                    ]
                                                  : [],
                                            ),
                                            child: _loading
                                                ? const Center(
                                                    child: SizedBox(
                                                      width: 20,
                                                      height: 20,
                                                      child: CircularProgressIndicator(
                                                        strokeWidth: 2.5,
                                                        valueColor: AlwaysStoppedAnimation<Color>(
                                                            Colors.white),
                                                      ),
                                                    ),
                                                  )
                                                : Row(
                                                    mainAxisAlignment: MainAxisAlignment.center,
                                                    children: [
                                                      Icon(
                                                        Icons.nights_stay_rounded,
                                                        size: 17,
                                                        color: hasCheckInInput
                                                            ? Colors.white
                                                            : colors.accent,
                                                      ),
                                                      const SizedBox(width: 8),
                                                      Flexible(
                                                        child: Text(
                                                          'Talk to Luna',
                                                          maxLines: 1,
                                                          overflow: TextOverflow.ellipsis,
                                                          style: LunaTypography.label(
                                                            hasCheckInInput
                                                                ? Colors.white
                                                                : colors.accent,
                                                            fontSize: 14.5,
                                                            fontWeight: FontWeight.w700,
                                                          ),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                          ),
                                        );
                                      }),
                                    ],
                                  ),
                                ).lunaEntrance(
                                  context,
                                  play: playCheckInEntrance,
                                  delay: const Duration(milliseconds: 130),
                                ),
                              ],
                            ),
                          ),
                          (true, _) => KeyedSubtree(
                              key: const ValueKey('checkin_loading'),
                              child: Container(
                                  padding: const EdgeInsets.only(top: 52, bottom: 24),
                                  alignment: Alignment.center,
                                  child: Column(children: [
                                    AnimatedBuilder(
                                      animation: _pulseController,
                                      builder: (context, child) {
                                        return Container(
                                          width: 70, height: 70,
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            gradient: RadialGradient(colors: [
                                              colors.primary.withValues(alpha: 0.8),
                                              colors.secondary.withValues(alpha: 0.3),
                                            ]),
                                            boxShadow: [BoxShadow(
                                              color: colors.primary.withValues(alpha: 0.3 + _pulseController.value * 0.3),
                                              blurRadius: 20 + _pulseController.value * 20,
                                              spreadRadius: 2,
                                            )],
                                          ),
                                          child: const Center(child: Text('🌙', style: TextStyle(fontSize: 30))),
                                        );
                                      },
                                    ),
                                    const SizedBox(height: 20),
                                    Text('Luna is thinking...',
                                        style: GoogleFonts.dmSans(fontSize: 15, color: colors.onSurface.withValues(alpha: 0.5))),
                                    const SizedBox(height: 6),
                                    Text('Writing something just for you',
                                        style: GoogleFonts.dmSans(fontSize: 12, color: colors.onSurface.withValues(alpha: 0.3))),
                                  ]),
                                ),
                              ),
                          (false, true) => KeyedSubtree(
                              key: ValueKey('checkin_reply_${_response.hashCode}'),
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
                            decoration: BoxDecoration(
                              border: Border(
                                left: BorderSide(
                                  color: colors.accent.withValues(alpha: 0.45),
                                  width: 2.0,
                                ),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      width: 24,
                                      height: 24,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: colors.primary.withValues(alpha: 0.22),
                                      ),
                                      child: Icon(
                                        Icons.nights_stay_rounded,
                                        size: 13,
                                        color: colors.accent,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      'LUNA',
                                      style: LunaTypography.eyebrow(
                                        colors.accent,
                                        fontSize: 10.5,
                                        letterSpacing: 1.0,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                _buildParagraphText(
                                  _response!.validation,
                                  style: GoogleFonts.cormorantGaramond(
                                    fontSize: 22,
                                    fontWeight: FontWeight.w600,
                                    color: colors.onSurface,
                                    height: 1.48,
                                    fontFeatures: LunaTypography.liningDigits,
                                  ),
                                  paragraphSpacing: 10,
                                ),
                                if (_response!.closing.trim().isNotEmpty &&
                                    !_response!.validation
                                        .trim()
                                        .toLowerCase()
                                        .contains(_response!.closing
                                            .trim()
                                            .toLowerCase())) ...[
                                  const SizedBox(height: 10),
                                  Text(
                                    _response!.closing.trim(),
                                    style: GoogleFonts.cormorantGaramond(
                                      fontSize: 16,
                                      fontStyle: FontStyle.italic,
                                      color: colors.onSurface
                                          .withValues(alpha: 0.68),
                                      height: 1.44,
                                      fontFeatures:
                                          LunaTypography.liningDigits,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),

                          if (_lastAutoLogSummary != null &&
                              _lastAutoLogSummary!.isNotEmpty) ...[
                            const SizedBox(height: 14),
                            _buildAutoLogCard(_lastAutoLogSummary!, colors),
                          ],

                          if (_response!.science.trim().isNotEmpty ||
                              _response!.actions.isNotEmpty) ...[
                            const SizedBox(height: 16),
                            Builder(builder: (context) {
                              final hasScience =
                                  _response!.science.trim().isNotEmpty;
                              final visibleActions = _response!.actions
                                  .where((a) => a.trim().isNotEmpty)
                                  .take(2)
                                  .toList();
                              final hasActions = visibleActions.isNotEmpty;
                              final disclosureLabel = hasScience && hasActions
                                  ? 'Context & gentle ideas'
                                  : hasScience
                                      ? 'Why your body feels this way'
                                      : 'Gentle ideas for right now';
                              final reduceMotion =
                                  MediaQuery.disableAnimationsOf(context);
                              return Container(
                                width: double.infinity,
                                decoration: BoxDecoration(
                                  color:
                                      colors.surface.withValues(alpha: 0.54),
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                    color: colors.onSurface
                                        .withValues(alpha: 0.08),
                                  ),
                                ),
                                child: Semantics(
                                  button: true,
                                  expanded: _showScienceCard,
                                  label: disclosureLabel,
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(16),
                                    onTap: () => setState(
                                      () =>
                                          _showScienceCard = !_showScienceCard,
                                    ),
                                    child: AnimatedSize(
                                      duration: reduceMotion
                                          ? Duration.zero
                                          : const Duration(milliseconds: 220),
                                      curve: Curves.easeOutCubic,
                                      alignment: Alignment.topCenter,
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 15,
                                          vertical: 12,
                                        ),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              children: [
                                                Icon(
                                                  Icons.spa_outlined,
                                                  size: 16,
                                                  color: colors.accent
                                                      .withValues(alpha: 0.9),
                                                ),
                                                const SizedBox(width: 9),
                                                Expanded(
                                                  child: Text(
                                                    disclosureLabel,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: LunaTypography.label(
                                                      colors.onSurface
                                                          .withValues(
                                                              alpha: 0.86),
                                                      fontSize: 13,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 8),
                                                Icon(
                                                  _showScienceCard
                                                      ? Icons
                                                          .keyboard_arrow_up_rounded
                                                      : Icons
                                                          .keyboard_arrow_down_rounded,
                                                  color: colors.onSurface
                                                      .withValues(alpha: 0.5),
                                                  size: 19,
                                                ),
                                              ],
                                            ),
                                            if (_showScienceCard) ...[
                                              const SizedBox(height: 11),
                                              Divider(
                                                height: 1,
                                                color: colors.onSurface
                                                    .withValues(alpha: 0.07),
                                              ),
                                              const SizedBox(height: 11),
                                              if (hasScience)
                                                _buildParagraphText(
                                                  _response!.science,
                                                  style: LunaTypography.body(
                                                    colors.onSurface
                                                        .withValues(
                                                            alpha: 0.78),
                                                    fontSize: 13,
                                                    height: 1.52,
                                                  ),
                                                  paragraphSpacing: 8,
                                                ),
                                              if (hasScience && hasActions)
                                                const SizedBox(height: 11),
                                              for (int i = 0;
                                                  i < visibleActions.length;
                                                  i++) ...[
                                                if (i > 0)
                                                  const SizedBox(height: 8),
                                                Row(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Container(
                                                      width: 5,
                                                      height: 5,
                                                      margin:
                                                          const EdgeInsets.only(
                                                        top: 7,
                                                        right: 10,
                                                      ),
                                                      decoration: BoxDecoration(
                                                        color: colors.accent
                                                            .withValues(
                                                                alpha: 0.85),
                                                        shape: BoxShape.circle,
                                                      ),
                                                    ),
                                                    Expanded(
                                                      child: Text(
                                                        visibleActions[i],
                                                        style:
                                                            LunaTypography.body(
                                                          colors.onSurface
                                                              .withValues(
                                                                  alpha: 0.84),
                                                          fontSize: 13,
                                                          height: 1.46,
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ],
                                            ],
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            }),
                          ],

                          const SizedBox(height: 18),

                          SizedBox(
                            width: double.infinity,
                            child: Semantics(
                              button: true,
                              label: 'Keep talking with Luna in chat',
                              child: Material(
                                color: Colors.transparent,
                                borderRadius: BorderRadius.circular(16),
                                child: InkWell(
                                  onTap: _enterChatMode,
                                  borderRadius: BorderRadius.circular(16),
                                  child: Ink(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 18,
                                      vertical: 13,
                                    ),
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        colors: [
                                          colors.primary,
                                          colors.secondary,
                                        ],
                                      ),
                                      borderRadius: BorderRadius.circular(16),
                                    ),
                                    child: Row(
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      children: [
                                        const Icon(
                                          Icons.chat_bubble_outline_rounded,
                                          size: 16,
                                          color: Colors.white,
                                        ),
                                        const SizedBox(width: 8),
                                        Flexible(
                                          child: Text(
                                            'Keep talking',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: LunaTypography.label(
                                              Colors.white,
                                              fontSize: 14.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        const Icon(
                                          Icons.arrow_forward_rounded,
                                          size: 16,
                                          color: Colors.white,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),

                          const SizedBox(height: 4),

                          Center(
                            child: TextButton(
                              onPressed: () => setState(() {
                                _response = null;
                                _selectedMood = null;
                                _selectedSymptoms.clear();
                                _textController.clear();
                                _showScienceCard = false;
                                _lastUserText = '';
                                _lastAutoLogSummary = null;
                                _lastAutoLogResult = null;
                                _seededCheckInResponse = null;
                                _lastCheckInRollback = const _TurnRollback();
                                _isCheckInLogExpanded = false;
                                _expandedChatLogIndices.clear();
                              }),
                              child: Text(
                                'Check in again',
                                style: LunaTypography.label(
                                  colors.onSurface.withValues(alpha: 0.58),
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ),

                          const SizedBox(height: 16),
                        ],
                      ),
                    ),
                  },
                ),
                ],
              ),
            ),
          );
                },
              ),
            ),
          ],
        ),
      ),
    ),
  ),
);
}

  Widget _buildParagraphText(
    String text, {
    required TextStyle style,
    double paragraphSpacing = 8,
  }) {
    final cleaned = text.trim();
    if (cleaned.isEmpty) return const SizedBox.shrink();
    final parts = cleaned
        .split(RegExp(r'\n{2,}'))
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.length <= 1) {
      return Text(cleaned, style: style);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (int i = 0; i < parts.length; i++) ...[
          Text(parts[i], style: style),
          if (i < parts.length - 1) SizedBox(height: paragraphSpacing),
        ],
      ],
    );
  }

  void _openDayHistorySheet(dynamic colors) {
    final threads = _dayThreads;
    final todayKey = ChatHistoryService.localDayKey(DateTime.now());
    final activeKey = _activeDayKey ?? todayKey;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        return SafeArea(
          child: Container(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetCtx).height * 0.72,
            ),
            decoration: BoxDecoration(
              color: colors.background,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
              border: Border.all(color: colors.onSurface.withValues(alpha: 0.08)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: colors.onSurface.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 14, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Chat History',
                              style: LunaTypography.cardTitle(
                                colors.onSurface,
                                fontSize: 20,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Conversations grouped by local day',
                              style: LunaTypography.label(
                                colors.onSurface.withValues(alpha: 0.52),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w400,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (activeKey != todayKey)
                        TextButton(
                          onPressed: () {
                            Navigator.of(sheetCtx).pop();
                            setState(() => _activeDayKey = todayKey);
                            _awaitingReplyAutoScroll = true;
    _scrollToBottom(force: true);
                          },
                          child: Text(
                            'Today',
                            style: LunaTypography.label(
                              colors.accent,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      IconButton(
                        icon: Icon(
                          Icons.close_rounded,
                          size: 20,
                          color: colors.onSurface.withValues(alpha: 0.5),
                        ),
                        onPressed: () => Navigator.of(sheetCtx).pop(),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: colors.onSurface.withValues(alpha: 0.08)),
                if (threads.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
                    child: Text(
                      'No past conversations yet. Each day you talk with Luna will appear here automatically.',
                      textAlign: TextAlign.center,
                      style: LunaTypography.body(
                        colors.onSurface.withValues(alpha: 0.58),
                        fontSize: 13,
                        height: 1.5,
                      ),
                    ),
                  )
                else
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                      itemCount: threads.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (ctx, i) {
                        final t = threads[i];
                        final isSelected = t.dayKey == activeKey;
                        return Semantics(
                          button: true,
                          selected: isSelected,
                          label: '${t.dateLabel} ${t.displayTitle}',
                          child: InkWell(
                            borderRadius: BorderRadius.circular(16),
                            onTap: () {
                              Navigator.of(sheetCtx).pop();
                              setState(() => _activeDayKey = t.dayKey);
                              _awaitingReplyAutoScroll = true;
    _scrollToBottom(force: true);
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 12,
                              ),
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? colors.primary.withValues(alpha: 0.16)
                                    : colors.surface.withValues(alpha: 0.65),
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: isSelected
                                      ? colors.accent.withValues(alpha: 0.45)
                                      : colors.onSurface.withValues(alpha: 0.07),
                                  width: 1.2,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Text(
                                              t.dateLabel,
                                              style: LunaTypography.eyebrow(
                                                colors.accent,
                                                fontSize: 10.5,
                                                letterSpacing: 0.4,
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              '${t.userTurnCount} ${t.userTurnCount == 1 ? 'note' : 'notes'}',
                                              style: LunaTypography.label(
                                                colors.onSurface.withValues(alpha: 0.44),
                                                fontSize: 10.5,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          t.displayTitle == t.dateLabel
                                              ? 'Check-in & chat notes'
                                              : t.displayTitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: LunaTypography.label(
                                            colors.onSurface,
                                            fontSize: 14,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Icon(
                                    isSelected
                                        ? Icons.check_circle_rounded
                                        : Icons.chevron_right_rounded,
                                    size: 18,
                                    color: isSelected
                                        ? colors.accent
                                        : colors.onSurface.withValues(alpha: 0.4),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildChatMode(BuildContext context, dynamic colors, dynamic profile, dynamic cycleState) {
    final todayKey = ChatHistoryService.localDayKey(DateTime.now());
    final activeKey = _activeDayKey ?? todayKey;
    final visibleItems = _visibleChatItems;
    final allThreads = _dayThreads;
    final viewingOlderDay = activeKey != todayKey;
    ChatDayThread? activeThread;
    for (final t in allThreads) {
      if (t.dayKey == activeKey) {
        activeThread = t;
        break;
      }
    }

    return Scaffold(
      backgroundColor: colors.background,
      resizeToAvoidBottomInset: true,
      body: Stack(
        children: [
          // Ambient glow
          Positioned(
            top: -60, right: -40,
            child: Container(
              width: 200, height: 200,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(colors: [
                  colors.primary.withValues(alpha: 0.12), Colors.transparent,
                ]),
              ),
            ),
          ),

          SafeArea(
            child: Column(
              children: [
                // Chat header
                Container(
                  padding: const EdgeInsets.fromLTRB(6, 8, 8, 10),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(color: colors.onSurface.withValues(alpha: 0.06)),
                    ),
                  ),
                  child: Row(
                    children: [
                      Semantics(
                        button: true,
                        label: 'Back to check-in',
                        child: IconButton(
                          icon: Icon(Icons.arrow_back_ios_rounded,
                              color: colors.onSurface.withValues(alpha: 0.65), size: 19),
                          onPressed: () => setState(() {
                            _chatMode = false;
                            _chatLoading = false;
                          }),
                        ),
                      ),
                      // Small Luna orb
                      AnimatedBuilder(
                        animation: _pulseController,
                        builder: (context, child) {
                          return Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: RadialGradient(colors: [
                                colors.primary.withValues(alpha: 0.9),
                                colors.secondary.withValues(alpha: 0.5),
                              ]),
                              boxShadow: [
                                BoxShadow(
                                  color: colors.primary.withValues(
                                    alpha: 0.25 + _pulseController.value * 0.14,
                                  ),
                                  blurRadius: 12 + _pulseController.value * 6,
                                  spreadRadius: 1,
                                ),
                              ],
                            ),
                            child: const Icon(
                              Icons.nights_stay_rounded,
                              size: 17,
                              color: Colors.white,
                            ),
                          );
                        },
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Luna',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: LunaTypography.cardTitle(colors.onSurface, fontSize: 19.5),
                            ),
                            Text(
                              viewingOlderDay && activeThread != null
                                  ? '${activeThread.dateLabel} · ${activeThread.displayTitle}'
                                  : ((cycleState != null && cycleState.isAnchored && cycleState.dayOfCycle > 0)
                                      ? (cycleState.isPhaseCalibrating
                                          ? 'Day ${cycleState.dayOfCycle} · Calibrating Rhythm'
                                          : 'Day ${cycleState.dayOfCycle} · ${cycleState.phaseInfo.name}')
                                      : 'Active Blueprint · Your companion'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: LunaTypography.label(
                                colors.onSurface.withValues(alpha: 0.54),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: Icon(Icons.history_rounded,
                            color: colors.onSurface.withValues(alpha: 0.68), size: 21),
                        tooltip: 'Chat history',
                        onPressed: () => _openDayHistorySheet(colors),
                      ),
                      IconButton(
                        icon: Icon(Icons.refresh_rounded,
                            color: colors.onSurface.withValues(alpha: 0.55), size: 20),
                        tooltip: 'New conversation',
                        onPressed: () async {
                          final hasUserTurn = _hasResumableHistory;
                          _chatEpoch++;
                          setState(() {
                            _chatLoading = false;
                            _chatHistory = [];
                            _activeDayKey = ChatHistoryService.localDayKey(DateTime.now());
                            _pendingPeriodDate = null;
                            _pendingStopDate = null;
                            _pendingAiItems = [];
                            _lastAutoLogSummary = null;
                            _expandedChatLogIndices.clear();
                          });
                          await StorageService.clearLastChatSession(
                            markDirty: hasUserTurn,
                          );
                        },
                      ),
                    ],
                  ),
                ),

                if (viewingOlderDay && activeThread != null)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: colors.primary.withValues(alpha: 0.1),
                      border: Border(
                        bottom: BorderSide(color: colors.primary.withValues(alpha: 0.16)),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.calendar_today_rounded, size: 13, color: colors.accent),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Viewing ${activeThread.dateLabel} · A follow-up saves under Today',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: LunaTypography.label(
                              colors.onSurface.withValues(alpha: 0.78),
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        InkWell(
                          onTap: () {
                            setState(() => _activeDayKey = todayKey);
                            _awaitingReplyAutoScroll = true;
    _scrollToBottom(force: true);
                          },
                          borderRadius: BorderRadius.circular(10),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                            decoration: BoxDecoration(
                              color: colors.surface.withValues(alpha: 0.8),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              'Today',
                              style: LunaTypography.label(
                                colors.accent,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                // Message list or empty companion state
                Expanded(
                  child: visibleItems.isEmpty && !_chatLoading
                      ? Center(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 56,
                                  height: 56,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: colors.primary.withValues(alpha: 0.16),
                                    border: Border.all(
                                      color: colors.primary.withValues(alpha: 0.3),
                                    ),
                                  ),
                                  child: Icon(
                                    Icons.nights_stay_rounded,
                                    size: 26,
                                    color: colors.accent,
                                  ),
                                ),
                                const SizedBox(height: 16),
                                Text(
                                  'What\'s on your mind today?',
                                  textAlign: TextAlign.center,
                                  style: LunaTypography.displaySerif(
                                    colors.onSurface,
                                    fontSize: 24,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  'Log symptoms, update period dates, or ask about your cycle rhythm naturally.',
                                  textAlign: TextAlign.center,
                                  style: LunaTypography.body(
                                    colors.onSurface.withValues(alpha: 0.62),
                                    fontSize: 13.5,
                                    height: 1.5,
                                  ),
                                ),
                                if (allThreads.isNotEmpty) ...[
                                  const SizedBox(height: 16),
                                  TextButton.icon(
                                    onPressed: () => _openDayHistorySheet(colors),
                                    icon: Icon(Icons.history_rounded, size: 16, color: colors.accent),
                                    label: Text(
                                      'Browse ${allThreads.length} past ${allThreads.length == 1 ? 'day' : 'days'}',
                                      style: LunaTypography.label(
                                        colors.accent,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        )
                      : Stack(
                          children: [
                            NotificationListener<UserScrollNotification>(
                              onNotification: (notification) {
                                if (notification.direction == ScrollDirection.forward ||
                                    !_isNearBottom()) {
                                  _awaitingReplyAutoScroll = false;
                                }
                                return false;
                              },
                              child: ListView.builder(
                                controller: _scrollController,
                                padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
                                itemCount: visibleItems.length + (_chatLoading ? 1 : 0),
                                itemBuilder: (context, index) {
                                  if (index == visibleItems.length && _chatLoading) {
                                    return _buildTypingIndicator(colors);
                                  }
                                  final item = visibleItems[index];
                                  return _buildMessageBubble(
                                    item.msg,
                                    colors,
                                    item.globalIndex,
                                  );
                                },
                              ),
                            ),
                            if (_showScrollToLatest && visibleItems.isNotEmpty)
                              Positioned(
                                right: 16,
                                bottom: 10,
                                child: Material(
                                  color: colors.surface.withValues(alpha: 0.94),
                                  borderRadius: BorderRadius.circular(999),
                                  elevation: 2,
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(999),
                                    onTap: () => _scrollToBottom(force: true),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 11,
                                        vertical: 7,
                                      ),
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(999),
                                        border: Border.all(
                                          color: colors.primary.withValues(alpha: 0.35),
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.arrow_downward_rounded,
                                            size: 13,
                                            color: colors.accent,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            'Latest',
                                            style: LunaTypography.label(
                                              colors.accent,
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                ),

                // Dynamic memory-aware suggestion chips
                if (_dynamicChips.isNotEmpty)
                  Container(
                    height: 36,
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      itemCount: _dynamicChips.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 8),
                      itemBuilder: (context, index) {
                        return _buildChatChip(_dynamicChips[index], colors);
                      },
                    ),
                  ),

                // Input row
                Container(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                  decoration: BoxDecoration(
                    color: colors.background,
                    border: Border(top: BorderSide(color: colors.onSurface.withValues(alpha: 0.06))),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _chatController,
                          minLines: 1,
                          maxLines: 4,
                          textInputAction: TextInputAction.send,
                          onSubmitted: (_) {
                            if (_chatController.text.trim().isNotEmpty && !_chatLoading) {
                              HapticFeedback.mediumImpact();
                              _sendChatMessage();
                            }
                          },
                          onChanged: (_) => setState(() {}),
                          style: GoogleFonts.dmSans(fontSize: 14, color: colors.onSurface),
                          decoration: InputDecoration(
                            filled: true,
                            fillColor: colors.surface,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(22),
                              borderSide: BorderSide.none,
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(22),
                              borderSide: BorderSide(color: colors.accent, width: 1.5),
                            ),
                            hintText: viewingOlderDay
                                ? 'Ask a follow-up (saves under Today)...'
                                : 'Say anything...',
                            hintStyle: TextStyle(
                                color: colors.onSurface.withValues(alpha: 0.36), fontSize: 14),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      GestureDetector(
                        onTap: (_chatController.text.trim().isNotEmpty && !_chatLoading)
                            ? () {
                                HapticFeedback.mediumImpact();
                                _sendChatMessage();
                              }
                            : null,
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: (_chatController.text.trim().isNotEmpty && !_chatLoading)
                                ? LinearGradient(colors: [colors.primary, colors.accent])
                                : null,
                            color: (_chatController.text.trim().isNotEmpty && !_chatLoading)
                                ? null
                                : colors.surface.withValues(alpha: 0.6),
                            boxShadow: (_chatController.text.trim().isNotEmpty && !_chatLoading)
                                ? [
                                    BoxShadow(
                                      color: colors.primary.withValues(alpha: 0.4),
                                      blurRadius: 10,
                                      offset: const Offset(0, 3),
                                    ),
                                  ]
                                : [],
                          ),
                          child: _chatLoading
                              ? Center(
                                  child: SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      valueColor: AlwaysStoppedAnimation<Color>(colors.accent),
                                    ),
                                  ),
                                )
                              : Icon(
                                  Icons.arrow_upward_rounded,
                                  color: (_chatController.text.trim().isNotEmpty && !_chatLoading)
                                      ? Colors.white
                                      : colors.onSurface.withValues(alpha: 0.3),
                                  size: 22,
                                ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _formatDisplayName(String? raw) {
    final cleaned = (raw ?? 'Beautiful').replaceAll(r'\', '').trim();
    if (cleaned.isEmpty) return 'Beautiful';
    if (cleaned == cleaned.toLowerCase()) {
      return '${cleaned[0].toUpperCase()}${cleaned.substring(1)}';
    }
    return cleaned;
  }

  Widget _buildMessageBubble(_ChatMessage msg, dynamic colors, int messageIndex) {
    final timeStr = DateFormat('h:mm a').format(msg.time.toLocal());
    final isFailed = !msg.isUser && msg.deliveryState == 'failed';
    final isTurnSending = !msg.isUser && msg.deliveryState == 'sending';

    if (msg.isUser) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 14, left: 36),
        child: Align(
          alignment: Alignment.centerRight,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11.5),
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.28),
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(20),
                    topRight: Radius.circular(20),
                    bottomLeft: Radius.circular(20),
                    bottomRight: Radius.circular(6),
                  ),
                  border: Border.all(color: colors.accent.withValues(alpha: 0.28)),
                ),
                child: _buildParagraphText(
                  msg.text,
                  style: LunaTypography.body(Colors.white, fontSize: 14.5, height: 1.48),
                  paragraphSpacing: 8,
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 4, right: 4),
                child: Text(
                  timeStr,
                  style: LunaTypography.label(
                    colors.onSurface.withValues(alpha: 0.42),
                    fontSize: 10.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (isTurnSending) {
      return _buildTypingIndicator(colors);
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 16, right: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(colors: [
                    colors.primary.withValues(alpha: 0.85),
                    colors.secondary.withValues(alpha: 0.45),
                  ]),
                ),
                child: const Icon(
                  Icons.nights_stay_rounded,
                  size: 12,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 7),
              Text(
                'Luna · $timeStr',
                style: LunaTypography.label(
                  colors.accent.withValues(alpha: 0.85),
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13.5),
            decoration: BoxDecoration(
              color: isFailed
                  ? colors.surface.withValues(alpha: 0.55)
                  : colors.surface.withValues(alpha: 0.9),
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(6),
                topRight: Radius.circular(20),
                bottomLeft: Radius.circular(20),
                bottomRight: Radius.circular(20),
              ),
              border: Border.all(
                color: isFailed
                    ? const Color(0xFFE07070).withValues(alpha: 0.35)
                    : colors.primary.withValues(alpha: 0.2),
              ),
            ),
            child: isFailed
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: Text(
                          msg.errorText?.isNotEmpty == true
                              ? msg.errorText!
                              : msg.text,
                          style: LunaTypography.body(
                            colors.onSurface.withValues(alpha: 0.78),
                            fontSize: 13.5,
                            height: 1.45,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Semantics(
                        button: true,
                        label: 'Retry sending message',
                        child: TextButton.icon(
                          onPressed: _chatLoading ? null : () => _retryFailedTurn(messageIndex),
                          icon: Icon(Icons.refresh_rounded, size: 15, color: colors.accent),
                          label: Text(
                            'Retry',
                            style: LunaTypography.label(
                              colors.accent,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ],
                  )
                : _buildParagraphText(
                    msg.text,
                    style: LunaTypography.body(
                      colors.onSurface.withValues(alpha: 0.92),
                      fontSize: 14.5,
                      height: 1.56,
                    ),
                    paragraphSpacing: 10,
                  ),
          ),
          if (!isFailed && msg.autoLogNote != null) ...[
            _buildChatLogBadge(msg, messageIndex, colors),
          ],
          if (!isFailed && msg.pendingPeriodDate != null) ...[
            _buildPeriodDateConfirmationCard(msg, messageIndex, colors),
          ],
          if (!isFailed && msg.pendingActions.isNotEmpty) ...[
            _buildPendingActionsCard(msg, messageIndex, colors),
          ],
        ],
      ),
    );
  }

  Widget _buildChatLogBadge(_ChatMessage msg, int messageIndex, dynamic colors) {
    final summary = msg.autoLogNote ?? '';
    final items = summary
        .split(' · ')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (items.isEmpty) return const SizedBox.shrink();

    final isExpanded = _expandedChatLogIndices.contains(messageIndex);

    if (msg.autoLogUndone) {
      return Container(
        margin: const EdgeInsets.only(top: 6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
        decoration: BoxDecoration(
          color: colors.surface.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: colors.onSurface.withValues(alpha: 0.08)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.undo_rounded, size: 12, color: colors.onSurface.withValues(alpha: 0.5)),
            const SizedBox(width: 5),
            Text(
              'Log entry reverted ↺',
              style: GoogleFonts.dmSans(
                fontSize: 10.5,
                fontWeight: FontWeight.w500,
                color: colors.onSurface.withValues(alpha: 0.5),
              ),
            ),
          ],
        ),
      );
    }

    return GestureDetector(
      onTap: () {
        setState(() {
          if (isExpanded) {
            _expandedChatLogIndices.remove(messageIndex);
          } else {
            _expandedChatLogIndices.add(messageIndex);
          }
        });
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeInOut,
        margin: const EdgeInsets.only(top: 6),
        padding: EdgeInsets.symmetric(
          horizontal: 10,
          vertical: isExpanded ? 8 : 4.5,
        ),
        decoration: BoxDecoration(
          color: colors.surface.withValues(alpha: isExpanded ? 0.8 : 0.45),
          borderRadius: BorderRadius.circular(isExpanded ? 14 : 20),
          border: Border.all(
            color: colors.primary.withValues(alpha: isExpanded ? 0.24 : 0.14),
            width: 0.8,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('✨', style: TextStyle(fontSize: 10)),
                const SizedBox(width: 5),
                Text(
                  isExpanded ? 'Noted in log' : 'Noted in log (${items.length})',
                  style: GoogleFonts.dmSans(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: colors.accent.withValues(alpha: 0.85),
                    letterSpacing: 0.1,
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  isExpanded
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                  size: 14,
                  color: colors.accent.withValues(alpha: 0.6),
                ),
                if (msg.canUndoAutoLog) ...[
                  const SizedBox(width: 8),
                  GestureDetector(
                    onTap: () => _undoAutoLog(messageIndex),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: colors.primary.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.undo_rounded, size: 10, color: colors.accent),
                          const SizedBox(width: 3),
                          Text(
                            'Undo',
                            style: GoogleFonts.dmSans(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: colors.accent,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
            if (isExpanded) ...[
              const SizedBox(height: 7),
              Wrap(
                spacing: 5,
                runSpacing: 5,
                children: items
                    .map((item) => Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 3),
                          decoration: BoxDecoration(
                            color: colors.primary.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: colors.accent.withValues(alpha: 0.2),
                              width: 0.7,
                            ),
                          ),
                          child: Text(
                            item,
                            style: GoogleFonts.dmSans(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: colors.accent,
                            ),
                          ),
                        ))
                    .toList(),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildPeriodDateConfirmationCard(
      _ChatMessage msg, int messageIndex, dynamic colors) {
    final date = msg.pendingPeriodDate;
    if (date == null) return const SizedBox.shrink();
    final dateStr = _formatPeriodDate(date);

    if (msg.periodDateConfirmed == true) {
      if (msg.periodDateUndone == true) {
        return Container(
          margin: const EdgeInsets.only(top: 8),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: colors.surface.withValues(alpha: 0.4),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: colors.onSurface.withValues(alpha: 0.08)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.undo_rounded, size: 14, color: colors.onSurface.withValues(alpha: 0.5)),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  msg.previousPeriodDate != null
                      ? 'Reverted to ${_formatPeriodDate(msg.previousPeriodDate!)} ↺'
                      : 'Date update reverted ↺',
                  style: GoogleFonts.dmSans(
                    fontSize: 11,
                    color: colors.onSurface.withValues(alpha: 0.5),
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        );
      }

      return Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: colors.primary.withValues(alpha: 0.15),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: colors.primary.withValues(alpha: 0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.check_circle_rounded, size: 15, color: colors.accent),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                'Period start: $dateStr',
                style: GoogleFonts.dmSans(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: colors.onSurface,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (msg.previousPeriodDate != null ||
                msg.periodRollbackDeleteIds.isNotEmpty ||
                msg.periodRollbackRestore.isNotEmpty) ...[
              const SizedBox(width: 8),
              GestureDetector(
                onTap: () => _undoPeriodDateUpdate(
                  msg.previousPeriodDate ?? date,
                  messageIndex,
                ),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.undo_rounded, size: 11, color: colors.accent),
                      const SizedBox(width: 3),
                      Text(
                        'Undo',
                        style: GoogleFonts.dmSans(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: colors.accent,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      );
    }

    if (msg.periodDateConfirmed == false) {
      return Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: colors.surface.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: colors.onSurface.withValues(alpha: 0.08)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.close_rounded,
                size: 15, color: colors.onSurface.withValues(alpha: 0.4)),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                'Date update cancelled',
                style: GoogleFonts.dmSans(
                  fontSize: 11,
                  color: colors.onSurface.withValues(alpha: 0.45),
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      );
    }

    // Pending confirmation card with interactive buttons
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.accent.withValues(alpha: 0.35)),
        boxShadow: [
          BoxShadow(
            color: colors.primary.withValues(alpha: 0.08),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text('📅', style: TextStyle(fontSize: 16)),
              const SizedBox(width: 8),
              Expanded(
                child: Builder(
                  builder: (_) {
                    final now = DateTime.now();
                    final todayMidnight = DateTime(now.year, now.month, now.day);
                    final targetMidnight = DateTime(date.year, date.month, date.day);
                    final dayNum = todayMidnight.calendarDaysDifference(targetMidnight) + 1;
                    final dayStr = (dayNum >= 1 && dayNum <= 60) ? ' (Day $dayNum)' : '';
                    return Text(
                      'Update cycle start to $dateStr$dayStr?',
                      style: GoogleFonts.dmSans(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: colors.onSurface,
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'This will adjust your current cycle day and recalibrate phase timings.',
            style: GoogleFonts.dmSans(
              fontSize: 11,
              color: colors.onSurface.withValues(alpha: 0.55),
              height: 1.4,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: GestureDetector(
                  onTap: () => _confirmPeriodDateUpdate(date, messageIndex),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                          colors: [colors.primary, colors.secondary]),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Center(
                      child: Builder(
                        builder: (_) {
                          final now = DateTime.now();
                          final todayMidnight = DateTime(now.year, now.month, now.day);
                          final targetMidnight = DateTime(date.year, date.month, date.day);
                          final dayNum = todayMidnight.calendarDaysDifference(targetMidnight) + 1;
                          final label = (dayNum >= 1 && dayNum <= 60)
                              ? 'Yes, set Day $dayNum'
                              : 'Yes, update';
                          return Text(
                            label,
                            style: GoogleFonts.dmSans(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: GestureDetector(
                  onTap: () => _rejectPeriodDateUpdate(messageIndex),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    decoration: BoxDecoration(
                      color: colors.surface.withValues(alpha: 0.8),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: colors.onSurface.withValues(alpha: 0.12)),
                    ),
                    child: Center(
                      child: Text(
                        'Keep current',
                        style: GoogleFonts.dmSans(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: colors.onSurface.withValues(alpha: 0.6),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPendingActionsCard(
      _ChatMessage msg, int messageIndex, dynamic colors) {
    final pending = msg.pendingActions;
    if (pending.isEmpty) return const SizedBox.shrink();

    if (msg.pendingActionsResolved == true) {
      return Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: colors.primary.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: colors.primary.withValues(alpha: 0.28)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.check_circle_rounded, size: 15, color: colors.accent),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                'Confirmed & verified updates',
                style: GoogleFonts.dmSans(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: colors.onSurface,
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (msg.pendingActionsResolved == false) {
      return Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: colors.surface.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: colors.onSurface.withValues(alpha: 0.08)),
        ),
        child: Text(
          'Kept existing records',
          style: GoogleFonts.dmSans(
            fontSize: 11,
            color: colors.onSurface.withValues(alpha: 0.5),
          ),
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.accent.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Confirm updates (${pending.length})',
            style: GoogleFonts.dmSans(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: colors.onSurface,
            ),
          ),
          const SizedBox(height: 6),
          for (final item in pending)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                '• ${item.conflictDescription ?? item.sourceClause}',
                style: GoogleFonts.dmSans(
                  fontSize: 11.5,
                  color: colors.onSurface.withValues(alpha: 0.78),
                  height: 1.35,
                ),
              ),
            ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: GestureDetector(
                  onTap: () => _resolvePendingActionCard(messageIndex, accept: true),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(colors: [colors.primary, colors.secondary]),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Center(
                      child: Text(
                        'Apply updates',
                        style: GoogleFonts.dmSans(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: GestureDetector(
                  onTap: () => _resolvePendingActionCard(messageIndex, accept: false),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    decoration: BoxDecoration(
                      color: colors.surface.withValues(alpha: 0.8),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: colors.onSurface.withValues(alpha: 0.14)),
                    ),
                    child: Center(
                      child: Text(
                        'Keep existing',
                        style: GoogleFonts.dmSans(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: colors.onSurface.withValues(alpha: 0.65),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTypingIndicator(dynamic colors) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Container(
            width: 28, height: 28,
            margin: const EdgeInsets.only(right: 8, bottom: 2),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(colors: [
                colors.primary.withValues(alpha: 0.8),
                colors.secondary.withValues(alpha: 0.4),
              ]),
            ),
            child: const Center(child: Text('🌙', style: TextStyle(fontSize: 14))),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(18),
                topRight: Radius.circular(18),
                bottomLeft: Radius.circular(4),
                bottomRight: Radius.circular(18),
              ),
              border: Border.all(color: colors.onSurface.withValues(alpha: 0.05)),
            ),
            child: Row(children: [
              _DotPulse(color: colors.accent),
              const SizedBox(width: 4),
              _DotPulse(color: colors.accent, delay: 150),
              const SizedBox(width: 4),
              _DotPulse(color: colors.accent, delay: 300),
            ]),
          ),
        ],
      ),
    ).animate().fadeIn(duration: 300.ms);
  }

  Widget _buildChatChip(String text, dynamic colors) {
    return GestureDetector(
      onTap: _chatLoading
          ? null
          : () {
              HapticFeedback.lightImpact();
              setState(() {
                _dynamicChips.remove(text);
              });
              _sendChatMessage(text);
              if (_dynamicChips.length < 3) {
                _updateDynamicChips();
              }
            },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: colors.surface.withValues(alpha: 0.8),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: colors.onSurface.withValues(alpha: 0.1)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.15),
              blurRadius: 4,
              offset: const Offset(0, 1),
            ),
          ],
        ),
        child: Center(
          child: Text(
            text,
            style: GoogleFonts.dmSans(
              fontSize: 12,
              color: colors.accent.withValues(alpha: 0.95),
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAutoLogCard(String summary, dynamic colors) {
    final items = summary
        .split(' · ')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (items.isEmpty) return const SizedBox.shrink();

    return GestureDetector(
      onTap: () => setState(() => _isCheckInLogExpanded = !_isCheckInLogExpanded),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeInOut,
        width: double.infinity,
        padding: EdgeInsets.symmetric(
          horizontal: 14,
          vertical: _isCheckInLogExpanded ? 12 : 9,
        ),
        decoration: BoxDecoration(
          color: colors.surface.withValues(alpha: _isCheckInLogExpanded ? 0.75 : 0.5),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: colors.primary.withValues(alpha: _isCheckInLogExpanded ? 0.25 : 0.16),
            width: 0.9,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      const Text('✨', style: TextStyle(fontSize: 12)),
                      const SizedBox(width: 7),
                      Flexible(
                        child: Text(
                          'Noted in your daily log',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.dmSans(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: colors.accent,
                            letterSpacing: 0.1,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: colors.primary.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          '${items.length}',
                          style: GoogleFonts.dmSans(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: colors.accent,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  _isCheckInLogExpanded ? 'Hide' : 'View details',
                  style: GoogleFonts.dmSans(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: colors.onSurface.withValues(alpha: 0.5),
                  ),
                ),
                const SizedBox(width: 3),
                Icon(
                  _isCheckInLogExpanded
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                  size: 16,
                  color: colors.onSurface.withValues(alpha: 0.5),
                ),
              ],
            ),
            if (_isCheckInLogExpanded) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: items
                    .map((item) => Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 9, vertical: 4),
                          decoration: BoxDecoration(
                            color: colors.primary.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(9),
                            border: Border.all(
                              color: colors.accent.withValues(alpha: 0.22),
                              width: 0.8,
                            ),
                          ),
                          child: Text(
                            item,
                            style: GoogleFonts.dmSans(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: colors.accent,
                            ),
                          ),
                        ))
                    .toList(),
              ),
            ],
          ],
        ),
      ),
    ).animate().fadeIn(delay: 100.ms);
  }
}

/// Animated dot for typing indicator
class _DotPulse extends StatefulWidget {
  final Color color;
  final int delay;
  const _DotPulse({required this.color, this.delay = 0});

  @override
  State<_DotPulse> createState() => _DotPulseState();
}

class _DotPulseState extends State<_DotPulse> with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;
  late Animation<double> _anim;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 600))
      ..repeat(reverse: true);
    _anim = Tween<double>(begin: 0.3, end: 1.0).animate(_ctrl);
    Future.delayed(Duration(milliseconds: widget.delay), () {
      if (mounted) _ctrl.forward();
    });
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _anim,
      child: Container(
        width: 7, height: 7,
        decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle),
      ),
    );
  }
}

class _AutoLogResult {
  final String summary;
  final DateTime date;
  final LogEntry? previousEntry;
  final String? memoryId;
  const _AutoLogResult({required this.summary, required this.date, this.previousEntry, this.memoryId});
}

class _TurnStorageSnapshot {
  final List<PeriodEntry> periods;
  final Map<String, LogEntry> logsByDayKey;
  const _TurnStorageSnapshot({
    required this.periods,
    required this.logsByDayKey,
  });
}

class _TurnRollback {
  final List<PeriodEntry> periodRestore;
  final List<String> periodDeleteIds;
  final List<_LogDateRollback> logRollbacks;
  final String? periodSummary;
  final DateTime? primaryDate;

  const _TurnRollback({
    this.periodRestore = const [],
    this.periodDeleteIds = const [],
    this.logRollbacks = const [],
    this.periodSummary,
    this.primaryDate,
  });

  bool get hasChanges =>
      periodRestore.isNotEmpty ||
      periodDeleteIds.isNotEmpty ||
      logRollbacks.isNotEmpty;
}

class _LogDateRollback {
  final DateTime date;
  final LogEntry? previousEntry;

  const _LogDateRollback({
    required this.date,
    this.previousEntry,
  });

  Map<String, dynamic> toMap() => {
        'date': date.toIso8601String(),
        'previousEntry': previousEntry?.toMap(),
      };

  factory _LogDateRollback.fromMap(Map<String, dynamic> map) => _LogDateRollback(
        date: DateTime.parse(map['date'] as String),
        previousEntry: map['previousEntry'] != null
            ? LogEntry.fromMap(
                Map<String, dynamic>.from(map['previousEntry'] as Map),
              )
            : null,
      );
}

/// Chat message model
class _ChatMessage {
  final String text;
  final bool isUser;
  final DateTime time;
  final String? turnId;
  final String deliveryState;
  final String? errorText;
  final bool actionsExecuted;
  final String? autoLogNote;
  final DateTime? autoLogDate;
  final LogEntry? autoLogPreviousEntry;
  final bool autoLogUndone;
  final DateTime? pendingPeriodDate;
  final bool? periodDateConfirmed;
  final DateTime? previousPeriodDate;
  final bool periodDateUndone;
  final String? memoryId;
  final List<AiActionItem> pendingActions;
  final bool? pendingActionsResolved;
  final List<PeriodEntry> periodRollbackRestore;
  final List<String> periodRollbackDeleteIds;
  final List<_LogDateRollback> logRollbacks;
  final bool scienceSeed;

  const _ChatMessage({
    required this.text,
    required this.isUser,
    required this.time,
    this.turnId,
    this.deliveryState = 'sent',
    this.errorText,
    this.actionsExecuted = true,
    this.autoLogNote,
    this.autoLogDate,
    this.autoLogPreviousEntry,
    this.autoLogUndone = false,
    this.pendingPeriodDate,
    this.periodDateConfirmed,
    this.previousPeriodDate,
    this.periodDateUndone = false,
    this.memoryId,
    this.pendingActions = const [],
    this.pendingActionsResolved,
    this.periodRollbackRestore = const [],
    this.periodRollbackDeleteIds = const [],
    this.logRollbacks = const [],
    this.scienceSeed = false,
  });

  bool get canUndoAutoLog =>
      autoLogDate != null ||
      memoryId != null ||
      periodRollbackRestore.isNotEmpty ||
      periodRollbackDeleteIds.isNotEmpty ||
      logRollbacks.isNotEmpty ||
      previousPeriodDate != null;

  _ChatMessage copyWith({
    String? text,
    bool? isUser,
    DateTime? time,
    String? turnId,
    String? deliveryState,
    String? errorText,
    bool? actionsExecuted,
    String? autoLogNote,
    DateTime? autoLogDate,
    LogEntry? autoLogPreviousEntry,
    bool? autoLogUndone,
    DateTime? pendingPeriodDate,
    bool? periodDateConfirmed,
    DateTime? previousPeriodDate,
    bool? periodDateUndone,
    String? memoryId,
    List<AiActionItem>? pendingActions,
    bool? pendingActionsResolved,
    List<PeriodEntry>? periodRollbackRestore,
    List<String>? periodRollbackDeleteIds,
    List<_LogDateRollback>? logRollbacks,
    bool clearPendingPeriodDate = false,
  }) {
    return _ChatMessage(
      text: text ?? this.text,
      isUser: isUser ?? this.isUser,
      time: time ?? this.time,
      turnId: turnId ?? this.turnId,
      deliveryState: deliveryState ?? this.deliveryState,
      errorText: errorText ?? this.errorText,
      actionsExecuted: actionsExecuted ?? this.actionsExecuted,
      autoLogNote: autoLogNote ?? this.autoLogNote,
      autoLogDate: autoLogDate ?? this.autoLogDate,
      autoLogPreviousEntry: autoLogPreviousEntry ?? this.autoLogPreviousEntry,
      autoLogUndone: autoLogUndone ?? this.autoLogUndone,
      pendingPeriodDate: clearPendingPeriodDate
          ? null
          : (pendingPeriodDate ?? this.pendingPeriodDate),
      periodDateConfirmed: periodDateConfirmed ?? this.periodDateConfirmed,
      previousPeriodDate: previousPeriodDate ?? this.previousPeriodDate,
      periodDateUndone: periodDateUndone ?? this.periodDateUndone,
      memoryId: memoryId ?? this.memoryId,
      pendingActions: pendingActions ?? this.pendingActions,
      pendingActionsResolved: pendingActionsResolved ?? this.pendingActionsResolved,
      periodRollbackRestore: periodRollbackRestore ?? this.periodRollbackRestore,
      periodRollbackDeleteIds: periodRollbackDeleteIds ?? this.periodRollbackDeleteIds,
      logRollbacks: logRollbacks ?? this.logRollbacks,
      scienceSeed: scienceSeed,
    );
  }

  Map<String, dynamic> toMap() => {
        'text': text,
        'isUser': isUser,
        'time': time.toIso8601String(),
        if (turnId != null) 'turnId': turnId,
        if (scienceSeed) 'scienceSeed': true,
        if (deliveryState != 'sent') 'deliveryState': deliveryState,
        if (errorText != null && errorText!.isNotEmpty) 'errorText': errorText,
        if (!actionsExecuted) 'actionsExecuted': actionsExecuted,
        'autoLogNote': autoLogNote,
        'autoLogDate': autoLogDate?.toIso8601String(),
        'autoLogPreviousEntry': autoLogPreviousEntry?.toMap(),
        'autoLogUndone': autoLogUndone,
        'pendingPeriodDate': pendingPeriodDate?.toIso8601String(),
        'periodDateConfirmed': periodDateConfirmed,
        'previousPeriodDate': previousPeriodDate?.toIso8601String(),
        'periodDateUndone': periodDateUndone,
        'memoryId': memoryId,
        if (pendingActions.isNotEmpty)
          'pendingActions': pendingActions.map((a) => a.toMap()).toList(),
        'pendingActionsResolved': pendingActionsResolved,
        if (periodRollbackRestore.isNotEmpty)
          'periodRollbackRestore':
              periodRollbackRestore.map((p) => p.toMap()).toList(),
        if (periodRollbackDeleteIds.isNotEmpty)
          'periodRollbackDeleteIds': periodRollbackDeleteIds,
        if (logRollbacks.isNotEmpty)
          'logRollbacks': logRollbacks.map((r) => r.toMap()).toList(),
      };

  factory _ChatMessage.fromMap(Map<String, dynamic> map) => _ChatMessage(
        text: map['text'] as String? ?? '',
        isUser: map['isUser'] == true,
        time: DateTime.tryParse(map['time']?.toString() ?? '') ?? DateTime.now(),
        turnId: map['turnId'] as String?,
        deliveryState: map['deliveryState']?.toString() ?? 'sent',
        errorText: map['errorText'] as String?,
        actionsExecuted: map['actionsExecuted'] as bool? ?? true,
        autoLogNote: map['autoLogNote'] as String?,
        autoLogDate: map['autoLogDate'] != null
            ? DateTime.tryParse(map['autoLogDate'] as String)
            : null,
        autoLogPreviousEntry: map['autoLogPreviousEntry'] != null
            ? LogEntry.fromMap(map['autoLogPreviousEntry'] as Map<String, dynamic>)
            : null,
        autoLogUndone: map['autoLogUndone'] as bool? ?? false,
        pendingPeriodDate: map['pendingPeriodDate'] != null
            ? DateTime.tryParse(map['pendingPeriodDate'] as String)
            : null,
        periodDateConfirmed: map['periodDateConfirmed'] as bool?,
        previousPeriodDate: map['previousPeriodDate'] != null
            ? DateTime.tryParse(map['previousPeriodDate'] as String)
            : null,
        periodDateUndone: map['periodDateUndone'] as bool? ?? false,
        memoryId: map['memoryId'] as String?,
        pendingActions: (map['pendingActions'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => AiActionItem.fromMap(Map<String, dynamic>.from(e)))
            .toList(),
        pendingActionsResolved: map['pendingActionsResolved'] as bool?,
        periodRollbackRestore:
            (map['periodRollbackRestore'] as List<dynamic>? ?? const [])
                .whereType<Map>()
                .map((e) => PeriodEntry.fromMap(Map<String, dynamic>.from(e)))
                .toList(),
        periodRollbackDeleteIds:
            (map['periodRollbackDeleteIds'] as List<dynamic>? ?? const [])
                .map((e) => e.toString())
                .toList(),
        logRollbacks: (map['logRollbacks'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => _LogDateRollback.fromMap(Map<String, dynamic>.from(e)))
            .toList(),
        scienceSeed: map['scienceSeed'] == true,
      );
}
