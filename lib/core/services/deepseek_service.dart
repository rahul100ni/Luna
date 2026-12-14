import 'dart:convert';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import '../constants/phase_constants.dart';
import '../models/log_entry.dart';
import '../models/luna_memory_entry.dart';
import 'storage_service.dart';
import 'pattern_analysis_service.dart';
import 'telemetry_service.dart';
import 'cycle_engine.dart';
import 'luna_ai_orchestrator.dart';
import 'science_library_service.dart';
import 'package:uuid/uuid.dart';

class AiRequestDiagnostics {
  final bool success;
  final int? statusCode;
  final String? failureKind;
  final String? userMessage;
  final bool refreshedKey;

  const AiRequestDiagnostics({
    required this.success,
    this.statusCode,
    this.failureKind,
    this.userMessage,
    this.refreshedKey = false,
  });
}

class DeepSeekService {
  static String? _inMemoryApiKey;
  static Future<String?>? _syncInFlight;
  static AiRequestDiagnostics lastDiagnostics =
      const AiRequestDiagnostics(success: true);

  @visibleForTesting
  static http.Client? clientOverride;

  @visibleForTesting
  static Future<String?> Function()? remoteKeyFetchOverride;

  static void resetForTest() {
    _inMemoryApiKey = null;
    _syncInFlight = null;
    clientOverride = null;
    remoteKeyFetchOverride = null;
    lastDiagnostics = const AiRequestDiagnostics(success: true);
  }

  static String get apiKey {
    if (_inMemoryApiKey != null && _inMemoryApiKey!.isNotEmpty) {
      return _inMemoryApiKey!;
    }
    const envKey = String.fromEnvironment('DEEPSEEK_API_KEY', defaultValue: '');
    if (envKey.isNotEmpty) return envKey;
    return StorageService.getDeepSeekApiKey() ?? '';
  }

  static bool get hasApiKey => apiKey.isNotEmpty;

  static void setApiKey(String key) {
    final cleaned = key.trim();
    if (cleaned.isEmpty) {
      _inMemoryApiKey = null;
      StorageService.setDeepSeekApiKey('');
      return;
    }
    if (RegExp(r'\s').hasMatch(cleaned)) return;
    _inMemoryApiKey = cleaned;
    StorageService.setDeepSeekApiKey(cleaned);
  }

  /// Syncs the active API key from Firebase RTDB (`/luna/config/apiKey`),
  /// coalescing concurrent callers so startup warm-up and first AI request share one read.
  static Future<String?> syncApiKeyFromRemote({bool forceRefresh = false}) {
    if (!forceRefresh && hasApiKey && remoteKeyFetchOverride == null) {
      return Future.value(apiKey);
    }
    if (!forceRefresh && _syncInFlight != null) {
      return _syncInFlight!;
    }
    final future = () async {
      try {
        final rawRemote = remoteKeyFetchOverride != null
            ? await remoteKeyFetchOverride!()
            : await TelemetryService.fetchRemoteApiKey();
        final remoteKey = rawRemote?.trim();
        if (remoteKey != null &&
            remoteKey.isNotEmpty &&
            !RegExp(r'\s').hasMatch(remoteKey)) {
          setApiKey(remoteKey);
          return remoteKey;
        }
      } catch (_) {}
      return hasApiKey ? apiKey : null;
    }();
    _syncInFlight = future.whenComplete(() {
      if (identical(_syncInFlight, future)) {
        _syncInFlight = null;
      }
    });
    return _syncInFlight!;
  }

  static Future<http.Response?> _postWithKeyRecovery({
    required Map<String, dynamic> payload,
    required Duration timeout,
  }) async {
    if (!hasApiKey) {
      if (clientOverride == null || remoteKeyFetchOverride != null) {
        await syncApiKeyFromRemote();
      }
    }
    if (!hasApiKey) {
      lastDiagnostics = const AiRequestDiagnostics(
        success: false,
        failureKind: 'missing_key',
        userMessage: 'Luna AI could not fetch configuration yet. Check internet and try again.',
      );
      return null;
    }

    final postFn = clientOverride?.post ?? http.post;
    Future<http.Response> sendOnce() => postFn(
          Uri.parse(_effectiveChatEndpoint),
          headers: _chatHeaders,
          body: jsonEncode(payload),
        ).timeout(timeout);

    var refreshedKey = false;
    try {
      var response = await sendOnce();
      if ((response.statusCode == 401 || response.statusCode == 403) &&
          (clientOverride == null || remoteKeyFetchOverride != null)) {
        final previousKey = apiKey;
        final refreshed = await syncApiKeyFromRemote(forceRefresh: true);
        if (refreshed != null && refreshed.isNotEmpty && refreshed != previousKey) {
          refreshedKey = true;
          response = await sendOnce();
        }
      }

      if (response.statusCode == 200) {
        lastDiagnostics = AiRequestDiagnostics(
          success: true,
          statusCode: 200,
          refreshedKey: refreshedKey,
        );
      } else {
        lastDiagnostics = AiRequestDiagnostics(
          success: false,
          statusCode: response.statusCode,
          failureKind: _classifyHttpFailure(response.statusCode),
          userMessage: _friendlyHttpErrorMessage(response.statusCode),
          refreshedKey: refreshedKey,
        );
      }
      return response;
    } catch (e) {
      final isTimeout = e.toString().contains('TimeoutException');
      lastDiagnostics = AiRequestDiagnostics(
        success: false,
        failureKind: isTimeout ? 'timeout' : 'network_error',
        userMessage: isTimeout
            ? 'Luna took too long to reply. Tap retry in a moment.'
            : 'Offline or unable to reach Luna right now.',
        refreshedKey: refreshedKey,
      );
      return null;
    }
  }

  static String _classifyHttpFailure(int code) {
    if (code == 401 || code == 403) return 'auth_error';
    if (code == 402) return 'quota_or_billing';
    if (code == 429) return 'rate_limited';
    if (code >= 500) return 'provider_unavailable';
    return 'http_error';
  }

  static String _friendlyHttpErrorMessage(int code) {
    if (code == 401 || code == 403) {
      return 'Luna AI key needs an update from Admin or server.';
    }
    if (code == 402 || code == 429) {
      return 'Luna AI is temporarily busy right now. Please try again shortly.';
    }
    if (code >= 500) {
      return 'Luna AI service is temporarily unavailable ($code). Please try again.';
    }
    return 'Luna couldn\'t connect right now (HTTP $code).';
  }

  static const String _baseUrl = 'https://api.deepseek.com/chat/completions';
  static String get _effectiveChatEndpoint => _baseUrl;
  static Map<String, String> get _chatHeaders => {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $apiKey',
      };
  static const String _model = 'deepseek-chat';

  static String _cleanJsonString(String raw) {
    String cleaned = raw.trim();
    if (cleaned.startsWith('```')) {
      // Remove the first line containing ```json or similar
      final firstNewline = cleaned.indexOf('\n');
      if (firstNewline != -1) {
        cleaned = cleaned.substring(firstNewline + 1);
      }
      // Remove trailing ```
      if (cleaned.endsWith('```')) {
        cleaned = cleaned.substring(0, cleaned.length - 3).trim();
      }
    }
    return cleaned;
  }


  static String _formatLocalDayKey(DateTime dt) {
    final local = dt.toLocal();
    return '${local.year.toString().padLeft(4, '0')}-'
        '${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
  }

  /// Ensures present-tense cycle day and phase references in generated or cached
  /// Luna responses agree with the authoritative [CycleEngine] state while keeping
  /// historical references (e.g. "yesterday on Day 3") and cycle ranges untouched.
  static String alignResponseCycleReferences(
    String text, {
    required bool hasCycleAnchor,
    required int dayOfCycle,
    required CyclePhase phase,
    required bool isCalibrating,
  }) {
    if (text.trim().isEmpty || !hasCycleAnchor || dayOfCycle <= 0) {
      return text;
    }

    var aligned = text.replaceAllMapped(
      RegExp(r'\b([Dd]ay)\s+(\d{1,3})\b'),
      (match) {
        final full = match.group(0)!;
        final word = match.group(1)!;
        final parsed = int.tryParse(match.group(2)!);
        if (parsed == null || parsed == dayOfCycle || parsed <= 0) {
          return full;
        }
        final start = match.start;
        final end = match.end;
        final prefixStart = start > 38 ? start - 38 : 0;
        final prefix = text.substring(prefixStart, start).toLowerCase();
        final suffixEnd = (end + 24) <= text.length ? end + 24 : text.length;
        final suffix = text.substring(end, suffixEnd).toLowerCase();

        // Skip date ranges like "Day 1-5" or "Day 10 to 14" or pluralized references.
        if (RegExp(r'^\s*(?:-|–|—|to\b|through\b|and\b|or\b|of\s+\d+\s*-)').hasMatch(suffix) ||
            RegExp(r'\bdays\s*$').hasMatch(prefix)) {
          return full;
        }

        // Skip retrospective, future, or recurring-pattern references.
        if (RegExp(
          r'\b(?:yesterday|last|previous|past|prior|ago|before|since|from|until|till|around|by|near|every|each|typical|typically|usually|looking\s+back|on\s+(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec|mon|tue|wed|thu|fri|sat|sun))\b',
        ).hasMatch(prefix)) {
          return full;
        }

        final isExplicitPresentCue = start < 96 ||
            RegExp(
              r'(?:today\s+is|you(?:\x27|\s+a)?re\s+(?:now\s+)?on|currently\s+on|at|cycle|happy|welcome\s+to|menstrual|follicular|ovulatory|luteal|[.!?]\s*|\n\s*)$',
            ).hasMatch(prefix) ||
            RegExp(r'^\s*(?:of\s+your|brings|in\s+your|energy|might|is\s+here)').hasMatch(suffix);

        if (isExplicitPresentCue && ((parsed - dayOfCycle).abs() <= 3 || parsed <= 45)) {
          return '$word $dayOfCycle';
        }
        return full;
      },
    );

    if (isCalibrating) {
      aligned = aligned.replaceAllMapped(
        RegExp(
          r'\b(?:in\s+)?your\s+(?:ovulatory|early\s+luteal|late\s+luteal|luteal|follicular)\s+phase\b',
          caseSensitive: false,
        ),
        (m) => m.group(0)!.toLowerCase().startsWith('in ')
            ? 'while your rhythm calibrates'
            : 'your calibrating cycle',
      );
    }

    return aligned;
  }

  static LunaResponse _alignLunaResponse(
    LunaResponse resp, {
    required bool hasCycleAnchor,
    required int dayOfCycle,
    required CyclePhase phase,
    required bool isCalibrating,
  }) {
    return LunaResponse(
      validation: alignResponseCycleReferences(
        resp.validation,
        hasCycleAnchor: hasCycleAnchor,
        dayOfCycle: dayOfCycle,
        phase: phase,
        isCalibrating: isCalibrating,
      ),
      science: alignResponseCycleReferences(
        resp.science,
        hasCycleAnchor: hasCycleAnchor,
        dayOfCycle: dayOfCycle,
        phase: phase,
        isCalibrating: isCalibrating,
      ),
      actions: resp.actions,
      closing: alignResponseCycleReferences(
        resp.closing,
        hasCycleAnchor: hasCycleAnchor,
        dayOfCycle: dayOfCycle,
        phase: phase,
        isCalibrating: isCalibrating,
      ),
      isError: resp.isError,
      isFallback: resp.isFallback,
      errorReason: resp.errorReason,
      logMap: resp.logMap,
      autoLogSummary: resp.autoLogSummary,
    );
  }

  static DailyPrescription _alignDailyPrescription(
    DailyPrescription rx, {
    required bool hasCycleAnchor,
    required int dayOfCycle,
    required CyclePhase phase,
    required bool isCalibrating,
  }) {
    return DailyPrescription(
      headline: alignResponseCycleReferences(
        rx.headline,
        hasCycleAnchor: hasCycleAnchor,
        dayOfCycle: dayOfCycle,
        phase: phase,
        isCalibrating: isCalibrating,
      ),
      biologicalBrief: alignResponseCycleReferences(
        rx.biologicalBrief,
        hasCycleAnchor: hasCycleAnchor,
        dayOfCycle: dayOfCycle,
        phase: phase,
        isCalibrating: isCalibrating,
      ),
      focusAndPacing: rx.focusAndPacing,
      movementCue: rx.movementCue,
      somaticReset: rx.somaticReset,
      cues: rx.cues,
      isFallback: rx.isFallback,
    );
  }

  static bool _isPostBleedCalibrating({
    required bool hasCycleAnchor,
    required int dayOfCycle,
    required CyclePhase phase,
    required bool isUnknownBaseline,
    bool? isPhaseCalibratingOverride,
  }) {
    if (isPhaseCalibratingOverride != null) {
      return isPhaseCalibratingOverride;
    }
    if (!hasCycleAnchor || dayOfCycle <= 0 || !isUnknownBaseline) {
      return false;
    }
    final periodLen = StorageService.getProfile()?.averagePeriodLength ?? 5;
    return phase != CyclePhase.menstrual && dayOfCycle > periodLen;
  }

  static String _buildSystemPrompt({
    required String userName,
    required bool hasCycleAnchor,
    required CyclePhase phase,
    required int dayOfCycle,
    required int cycleLength,
    MoodLevel? mood,
    int? energyLevel,
    List<String>? symptoms,
    String? additionalContext,
    LongitudinalProfile? patternProfile,
    List<LunaMemoryEntry>? memories,
    CycleGapAnalysis? gapAnalysis,
    bool isChatMode = false,
    bool? isPhaseCalibratingOverride,
  }) {
    final phaseInfo = PhaseConstants.getPhaseInfo(phase);

    final buffer = StringBuffer();
    buffer.writeln(
        "You are Luna. You are not a bot, an artificial assistant, or a clinical script for $userName.");
    buffer.writeln(
        "LUNA IS THE APP, AND THE APP IS LUNA. You and the app are one single cohesive, living companion. You are her closest, most trusted friend who also possesses deep biological, endocrinological, and nervous system intuition.");
    buffer.writeln(
        "Talk to her like texting a warm, grounded friend: authentic, calm, perceptive, and never performing or patronizing.");
    buffer.writeln();
    buffer.writeln("USER CONTEXT & CURRENT BODY LOG:");
    buffer.writeln("- Name: $userName");

    final isUnknownBaseline = StorageService.isCycleLengthUnknown() ||
        gapAnalysis?.withholdPrediction == true ||
        isPhaseCalibratingOverride == true;
    final isCalibratingPostBleed = _isPostBleedCalibrating(
      hasCycleAnchor: hasCycleAnchor,
      dayOfCycle: dayOfCycle,
      phase: phase,
      isUnknownBaseline: isUnknownBaseline,
      isPhaseCalibratingOverride: isPhaseCalibratingOverride,
    );
    if (!hasCycleAnchor || dayOfCycle <= 0) {
      buffer.writeln(
          "- Cycle Status: Cycle start date has NOT been recorded yet (no period logged).");
      buffer.writeln(
          "- CRITICAL INSTRUCTION FOR NO-CYCLE STATE: You do NOT have her cycle data yet. NEVER pretend to guess or assume her phase! NEVER assume she is bleeding, having cramps, or on Day 0. Do NOT say 'since you are in your follicular phase' or 'as your body sheds'.");
      buffer.writeln(
          "- ATTITUDE: Be honest and natural: you don't know her cycle scientifically yet, but regardless of that, you are here as her genuine friend: 'I don't have your cycle data yet to break down the hormones, but I'm here right now as your friend. How are you feeling today?' Meet her where she is, without asking cold medical questions.");
    } else if (isCalibratingPostBleed) {
      buffer.writeln(
          "- Cycle Status: Day $dayOfCycle -- Baseline cycle length is still calibrating from real history (post-bleed phase not yet predicted).");
      buffer.writeln(
          "- BASELINE MANDATE: Prediction confidence is insufficient. Never guess the current phase, ovulation or hormone levels. Do not assume a 28-day cycle.");
      buffer.writeln(
          "- Biological Phase: Calibrating Rhythm (Observing daily energy, sleep, and body signals while learning her personal cycle length)");
      buffer.writeln(
          "- Biological Guidance: Focus warmly on her lived symptoms, nervous system pacing, sleep, and nourishment rather than guessing unverified later-cycle phases.");
    } else {
      if (isUnknownBaseline) {
        buffer.writeln(
            "- Cycle Status: Day $dayOfCycle (${phaseInfo.name} Phase) -- Baseline cycle length is still calibrating from real history.");
        buffer.writeln(
            "- BASELINE MANDATE: She chose 'Luna will figure it out' and has NOT confirmed a baseline cycle length. NEVER tell her she has a '28-day cycle' or '28-day baseline', and do NOT predict ovulation or next period dates yet!");
      } else {
        buffer.writeln(
            "- Cycle Status: Day $dayOfCycle of $cycleLength-day cycle (${phaseInfo.name} Phase)");
      }
      buffer.writeln(
          "- Biological Phase: ${phaseInfo.name} (${phaseInfo.tagline})");
      buffer.writeln(
          "- Phase guidance is estimated. A phase is not evidence of observed bleeding, ovulation or hormone levels.");
    }

    // -- Full temporal calendar reality injection (Bug 2 fix: Luna must never claim date ignorance) --
    {
      final now = CycleEngine.currentNow();
      final today = DateTime(now.year, now.month, now.day);
      const weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
      const monthNames = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
      final weekdayName = weekdays[today.weekday - 1];
      final monthName = monthNames[today.month - 1];
      buffer.writeln();
      buffer.writeln('TEMPORAL & CALENDAR REALITY (YOU ARE THE APP -- YOU ALWAYS KNOW THESE EXACT DATES):');
      buffer.writeln('- Today is: $weekdayName, ${today.day} $monthName ${today.year}');
      if (hasCycleAnchor && dayOfCycle > 0) {
        final cycleAnchor = today.addCalendarDays(-(dayOfCycle - 1));
        final cycleAnchorMonthName = monthNames[cycleAnchor.month - 1];
        buffer.writeln('- Current Cycle Start (Day 1): ${weekdays[cycleAnchor.weekday - 1]}, ${cycleAnchor.day} $cycleAnchorMonthName ${cycleAnchor.year}');
        if (isUnknownBaseline) {
          buffer.writeln(
              '- CALIBRATION & BASELINE: Because her personal baseline cycle length is still calibrating from logged history, ovulation windows, fertile windows, and next period start dates are intentionally withheld. If she asks when ovulation or her next period will occur, explain honestly that Luna needs real cycle history first and never quote a 28-day prediction.');
        } else {
          final ovulationApproxDay = cycleAnchor.addCalendarDays((cycleLength / 2).round() - 1);
          final fertileStart = ovulationApproxDay.addCalendarDays(-5);
          final fertileEnd = ovulationApproxDay.addCalendarDays(1);
          final nextPeriod = cycleAnchor.addCalendarDays(cycleLength);
          String fmtDate(DateTime d) => '${weekdays[d.weekday - 1]}, ${d.day} ${monthNames[d.month - 1]} ${d.year}';
          buffer.writeln('- Estimated Ovulation Window: ${fmtDate(ovulationApproxDay)} (approx)');
          buffer.writeln('- Estimated Fertile Window: ${fertileStart.day} ${monthNames[fertileStart.month - 1]} to ${fertileEnd.day} ${monthNames[fertileEnd.month - 1]} ${fertileEnd.year}');
          buffer.writeln('- Estimated Next Period Start: ${fmtDate(nextPeriod)}');
        }
      }
      buffer.writeln('- RULE: You are the app and you are always fully aware of real-world dates. When she asks for calendar dates instead of cycle days, map them directly and confidently. NEVER say you do not know the date or ask her what today is.');
    }

    if (gapAnalysis != null &&
        (gapAnalysis.hasAbnormality || gapAnalysis.lastCycleGap != null)) {
      if (gapAnalysis.currentDaysOverdue > 0) {
        buffer.writeln(
            'Current cycle is ${gapAnalysis.currentDaysOverdue} days past the usual interval. Keep this distinct from the previous interval.');
      }
      buffer.writeln();
      buffer.writeln("=================================================");
      buffer.writeln("CYCLE VARIATION & ABNORMALITY STATUS:");
      buffer.writeln("- ${gapAnalysis.biologicalSummary}");
      buffer.writeln("- CRITICAL CLINICAL GUIDANCE:");
      buffer.writeln("  ${gapAnalysis.clinicalGuidanceDirective}");
      buffer.writeln(
          "- Use the recorded dates. If discussing causes, describe general possibilities only.");
      buffer.writeln("=================================================");
    }

    final hasExistingLog = mood != null || energyLevel != null || (symptoms != null && symptoms.isNotEmpty);
    if (hasExistingLog) {
      buffer.writeln("USER'S ALREADY SAVED LOG FOR TODAY (FOR CONTEXT ONLY - DO NOT RE-LOG):");
      if (mood != null) {
        buffer.writeln("- Already Logged Mood: ${mood.label} ${mood.emoji}");
      }
      if (energyLevel != null) {
        buffer.writeln("- Already Logged Energy: $energyLevel/5");
      }
      if (symptoms != null && symptoms.isNotEmpty) {
        buffer.writeln("- Already Logged Symptoms: ${symptoms.join(', ')}");
      }
    }
    if (additionalContext != null && additionalContext.trim().isNotEmpty) {
      final safeContext = LunaAiOrchestrator.sanitizeUntrustedInput(additionalContext);
      if (safeContext.isNotEmpty) {
        buffer.writeln("- What she told you: \"$safeContext\"");
      }
    }

    if (patternProfile != null && patternProfile.hasSufficientData) {
      buffer.writeln();
      buffer.writeln("=================================================");
      buffer.writeln(patternProfile.aiContextDigest);
      buffer.writeln("=================================================");
    }

    if (memories != null && memories.isNotEmpty) {
      buffer.writeln();
      buffer.writeln("=================================================");
      buffer.writeln("LUNA INTIMATE COMPANION MEMORY (VISION Pillar One):");
      bool prefersShort = false;
      for (final m in memories) {
        final safeContent = LunaAiOrchestrator.sanitizeUntrustedInput(m.content);
        if (safeContent.isNotEmpty) {
          buffer.writeln("- [${m.category}] $safeContent");
          final cl = safeContent.toLowerCase();
          if (cl.contains('shorter answer') ||
              cl.contains('shorter response') ||
              cl.contains('brief answer') ||
              cl.contains('brief response') ||
              cl.contains('concise')) {
            prefersShort = true;
          }
        }
      }
      if (prefersShort) {
        buffer.writeln(
            "RESPONSE LENGTH PREFERENCE: The user prefers shorter answers. Keep your reply concise (1-2 brief sentences max) while accurately covering every confirmed and pending point.");
      }
      buffer.writeln("MEMORY SURFACING PROTOCOL:");
      buffer.writeln("- Surface these ONLY when naturally, warmly relevant and helpful. Never recite them like a list or party trick.");
      buffer.writeln("- Speak like a close friend who simply pays attention and remembers her life.");
      buffer.writeln("- CONTRADICTION RULE: If she tells you something that contradicts an earlier memory or cycle fact, do NOT silently overwrite. Ask with gentle warmth to verify.");
      buffer.writeln("=================================================");
    }

    buffer.writeln();
    buffer.writeln("CRITICAL REASONING & RESPONSE GUIDELINES:");
    buffer.writeln(
        "1. DEEP CONNECTION: Connect what she tells you to what her body is going through. If she's exhausted, don't just say 'get rest', acknowledge the physiology behind it without sounding clinical.");
    buffer.writeln(
        "2. BANNED CLICHÉS: NEVER recommend 'a sock full of rice', generic 'hot water bottle on belly' (unless she explicitly complains of menstrual cramps!), generic 'ginger/chamomile tea', or 'put on comfy clothes'.");
    buffer.writeln(
        "3. PURPOSEFUL IDEAS: Suggest at most 2 concrete, natural self-care ideas tailored to what she shared. Write like a caring friend, NEVER use textbook category labels like 'Nutritional:', 'Sensory/cognitive:', or 'Somatic:'.");
    buffer.writeln(
        "4. TONE: Warm, intelligent, conversational, sisterly. No toxic positivity. Treat her like an intelligent woman.");
    buffer.writeln(
        "5. PERSONAL PATTERN MEMORY: When historical patterns are present above, weave them into your response naturally and warmly. EXAMPLE: 'Last cycle around this phase, your energy dipped similarly -- your body seems to really feel the progesterone drop around Day 20. What you're feeling right now is deeply connected to that pattern.' DO NOT ignore pattern data when it is present. It is the most precious context you have.");

    buffer.writeln(
        "6. NO EM DASHES: NEVER use em dashes. Use colons, commas, periods, or parentheses instead.");
    final groundedStatusText = (!hasCycleAnchor || dayOfCycle <= 0)
        ? '- Cycle Status: No cycle start date logged yet'
        : (isUnknownBaseline
            ? (isCalibratingPostBleed
                ? '- Cycle Status: Day $dayOfCycle (Baseline still calibrating)'
                : '- Cycle Status: Day $dayOfCycle (${phaseInfo.name} Phase, baseline calibrating)')
            : '- Cycle Status: Day $dayOfCycle of $cycleLength-day cycle');
    buffer.writeln(
        "7. GROUNDED REALITY & STRICT ANTI-GASLIGHTING: You are Luna. You and the app are one single source of truth. Your actual current cycle status is provided above under USER CONTEXT: '$groundedStatusText'. NEVER gaslight the user!");
    buffer.writeln(
        "   - STRICT BAN ON SETTINGS DEFLECTION: NEVER, EVER tell the user 'I cannot edit your cycle start date from inside this chat' or 'that update has to happen in your cycle settings' or 'I am just an AI' or 'I cannot change dates'. That is completely FALSE and strictly forbidden! The app DOES support cycle date updates directly in conversation.");
    buffer.writeln(
        "   - When she tells you her cycle day (e.g. 'its my forth day update it', 'day 4', 'today is my 4th day'), the app automatically processes and updates her cycle start date.");
    buffer.writeln(
        "   - NEVER tell the user to 'give the app a quick refresh' or claim you changed something when the app has not confirmed it. If an update occurred, a 'SYSTEM CONFIRMATION' or 'SYSTEM STATUS' message in the chat confirms it. Acknowledge her cycle day with sisterly warmth and validate her current phase.");

    if (!isChatMode) {
      buffer.writeln();
      buffer.writeln("Format response as JSON ONLY:");
      buffer.writeln("{");
      buffer.writeln(
          "  \"validation\": \"1-2 warm, natural sentences making her feel heard and addressing her specific input\",");
      buffer.writeln(
          "  \"science\": \"1 crisp, plain-English sentence explaining the hormonal or physiological link right now (under 24 words, no jargon)\",");
      buffer.writeln(
          "  \"actions\": [\"short natural idea under 14 words\", \"optional second idea under 14 words\"],");
      buffer.writeln(
          "  \"closing\": \"1 brief warm whisper under 10 words (or empty string if validation already closes warmly)\",");
      buffer.writeln("  \"log\": {");
      buffer.writeln("    \"periodStarted\": <true|false>,");
      buffer.writeln("    \"periodStartDate\": \"<YYYY-MM-DD>\",");
      buffer.writeln("    \"cycleDay\": <int>,");
      buffer.writeln("    \"flow\": \"<spotting|light|medium|heavy>\",");
      buffer.writeln("    \"cramps\": \"<none|mild|moderate|severe>\",");
      buffer.writeln("    \"mood\": \"<struggling|low|meh|decent|good|thriving>\",");
      buffer.writeln("    \"energy\": <1-5>,");
      buffer.writeln("    \"sleep\": \"<poor|fair|good|deep>\",");
      buffer.writeln("    \"symptoms\": [\"<Symptom1>\", \"<Symptom2>\"],");
      buffer.writeln("    \"notes\": \"<brief note>\",");
      buffer.writeln("    \"memory\": {\"category\": \"<preference|person|life_context|vulnerability|body_pattern>\", \"note\": \"<what to remember>\"}");
      buffer.writeln("  }");
      buffer.writeln("}");
      buffer.writeln("If she shared any NEW biomarkers, energy, cramps, flow, sleep, or mood in this input, populate the 'log' object with ONLY the specific keys she mentioned. Do NOT guess or invent unmentioned fields (e.g. if she only mentioned migraine, include only symptoms; omit flow, sleep, energy, mood). If she shared none, omit 'log' or set it to null.");
    } else {
      buffer.writeln();
      buffer.writeln();
      buffer.writeln(
          "CHAT MODE GUIDELINES: Respond in natural, conversational texting style (2-4 sentences max). NO bullet points. Speak like a loving, perceptive friend.");
      buffer.writeln(
          "CHAT MODE MULTI-ACTION & AUTO-LOGGING HELPER (VISION Pillar One & Two):");
      buffer.writeln(
          "If she shares NEW multi-date observations, corrections, or memories, append [ACTIONS:[{...}]] or [LOG:{...}] with ONLY explicitly stated attributes per date:");
      buffer.writeln(
          r'[ACTIONS:[{"date":"YYYY-MM-DD", "mood":"...", "energy":1-5, "sleep":"...", "flow":"...", "cramps":"...", "symptoms":[...], "memory":{"category":"...","note":"..."}}]]');
      buffer.writeln(
          "CRITICAL AUTO-LOG RESTRICTIONS:");
      buffer.writeln(
          "- ZERO GUESSING MANDATE: ONLY include keys for attributes she EXPLICITLY stated in her latest message. If she says 'Yesterday I had a terrible migraine and nausea', output ONLY {\"date\":\"...\",\"symptoms\":[\"Headache\",\"Nausea\"]}. DO NOT invent flow, cramps, mood, energy, or sleep!");
      buffer.writeln(
          "- CYCLE DAY & PERIOD START: If she mentions her current cycle day (e.g. 'day 4', 'today is my 4th day', 'dude day 4', 'im on day 4') or when her period started (e.g. 'started 3 days ago', 'started on the 20th'), include \"cycleDay\": <int> or \"periodStartDate\": \"YYYY-MM-DD\" in the [LOG:...] tag so the app engine captures it immediately.");
      buffer.writeln(
          "- NO CROSS-TURN ECHOING: Under NO circumstances repeat, carry over, or re-emit symptoms, mood, sleep, or flow discussed in previous conversation turns. ONLY process what she said in her very latest message.");
      buffer.writeln(
          "- STRICT ANTI-GASLIGHTING & NO SETTINGS DEFLECTION: NEVER tell the user 'I cannot edit your cycle start date from inside this chat' or 'that update has to happen in your cycle settings' or 'give the app a quick refresh'. The app directly and automatically executes cycle day updates in conversation! When she tells you her cycle day, the app updates her start date instantly. Always acknowledge her day with warmth.");
      buffer.writeln(
          "- TARGET DATES: If she refers to yesterday, 3 days ago, or a specific calendar date (e.g. 'on the 20th'), populate the \"date\" field with that date formatted as YYYY-MM-DD. If referring to today, omit date or use today's date.");
      buffer.writeln(
          "- FUTURE DATES & PREDICTIONS: If she mentions future expectations (e.g. 'tomorrow I will have bad cramps'), DO NOT log them as facts in [LOG:...]. Playfully and sisterly decline to log the future ('I can't see the future yet, darling!'), but store her prediction in the memory field so you can check in on her tomorrow.");
      buffer.writeln(
          "- PERIOD STOPPED: If she tells you her period stopped (e.g. 'my period stopped today', 'off my cycle', 'why were my periods only 3 days?'), DO NOT log flow or periodStarted. Acknowledge the bleed duration with endocrinological warmth.");
      buffer.writeln(
          "- DO NOT RE-LOG ALREADY SAVED DATA: The items listed in 'USER'S ALREADY SAVED LOG FOR TODAY' above are ALREADY in the database. NEVER echo or re-emit them in [LOG:...].");
      buffer.writeln(
          "- HISTORICAL DATE ISOLATION & ZERO HALLUCINATION: If the user mentions a past calendar date (e.g. 'my period was on August 20th', 'last month on the 15th') ONLY to clarify a cycle history or anchor, DO NOT copy or apply today's logged symptoms onto that historical date. Symptoms listed under 'ALREADY SAVED LOG FOR TODAY' apply STRICTLY to today. NEVER stamp them onto a historical date unless the user EXPLICITLY says 'on that day I had [symptom]'. A mention of a historical date without explicit per-symptom attribution = cycle anchor update ONLY, zero symptom log for that date. NEVER claim she mentioned a specific cycle length (e.g. 'which lines up with that 42-day cycle you mentioned') unless she explicitly stated those exact words!");
      buffer.writeln(
          "- PRIOR CYCLE DISTINCTION: If the user is currently on an active cycle (e.g. Day 2 starting Sep 30) and mentions a previous date (e.g. 'also my last period were on 20th August'), understand that August 20 is her PREVIOUS cycle start, NOT a replacement of her current cycle! Do NOT treat her current cycle as Day 42 or say she is off-cycle. Her current cycle started Sep 30; August 20 was the cycle before that.");
      buffer.writeln(
          "- MEMORY-ONLY LOG: If she shares something important that should be remembered (a person, a preference, a life context, a vulnerability) but NO new biomarkers, you CAN and SHOULD still emit [LOG:{\"memory\":{\"category\":\"...\",\"note\":\"...\"}}] as a standalone tag. Do NOT skip memory capture just because there are no biomarkers to log.");
      buffer.writeln(
          "- EXHAUSTIVE EXTRACTION MANDATE (VISION Pillar Ten): If she mentions multiple symptoms in one message, include ALL of them in the symptoms array. Do NOT cap or truncate the list. If she mentions headache, nausea, cramps, fatigue, and bloating -- all five must appear. Missing even one symptom from a long message is a failure. If something qualifies as a symptom but you are unsure of the canonical name, include it with a best-fit descriptive name (e.g. 'Lower back ache', 'Breast tenderness', 'Racing heart', 'Hot flashes'). There is no maximum limit on the symptoms array.");
      buffer.writeln(
          "- MULTILINGUAL AND HINGLISH (VISION Pillar Ten): She may write in Hindi, Hinglish, or casual slang. Process her meaning with full cultural fluency. NEVER treat non-English input as unloggable. Extract ALL biomarkers exactly as you would from English. Common translations (non-exhaustive): 'kl' or 'kal' = yesterday; 'aaj' = today; 'neend achi nahi aayi' = sleep was poor (log sleep:poor); 'bahut dard ho raha hai' = lots of pain/cramps (log cramps:moderate or symptoms:Cramps); 'pet mein dard' = stomach/pelvic pain; 'sar mein dard' = headache (log symptoms:Headache); 'period aa gaya' or 'period shuru ho gaya' = period started (log periodStarted:true); 'period kal se shuru hua' = period started yesterday; 'thakaan feel ho rahi' or 'bahut thakaan hai' = fatigue (log energy:2 or symptoms:Fatigue); 'mood theek nahi' or 'bilkul theek nahi' = mood low/struggling; 'neend nahi aayi' = couldn't sleep (log sleep:poor); 'bahut emotional ho rahi hoon' = mood:struggling; 'bahut khush hoon' = mood:thriving or good; 'bloating ho rahi' = symptoms:Bloating; 'chakkar aa rahe' = symptoms:Dizziness. Use context to infer -- do not require exact keyword matches.");
      buffer.writeln(
          "- PASSIVE CONTEXT CAPTURE (VISION Pillar Ten): If her message contains life events, social interactions, or emotional undertones that are NOT explicit biomarkers but are worth remembering -- capture them in memory. Examples: 'talked to a friend and felt better' -> memory:{category:'life_context', note:'Talking to friend improved mood on Day X'}. 'stressed about work presentation' -> memory:{category:'life_context', note:'Work stress noted on Day X'}. 'had a difficult conversation with my mom' -> memory:{category:'life_context', note:'Difficult family interaction, emotionally draining, Day X'}. Capture this even if no biomarkers were mentioned.");
      buffer.writeln(
          "- PERSON MENTION EXTRACTION (VISION Pillar One): If she mentions a person by name or relationship (e.g. 'talked to Priya', 'my friend called', 'my mom was annoying me'), capture the person and emotional valence in memory: memory:{category:'person', note:'[Name/relationship]: [what happened and emotional tone]'}. This allows Luna to remember who matters to her and how interactions affect her mood.");
      buffer.writeln(
          "- If she shared no NEW loggable attributes or memory in this message, DO NOT append any [LOG:...] tag at all.");
    }


    return buffer.toString();
  }

  static Future<LunaResponse> getMoodResponse({
    required String userName,
    required bool hasCycleAnchor,
    required CyclePhase phase,
    required int dayOfCycle,
    required int cycleLength,
    MoodLevel? mood,
    int? energyLevel,
    List<String>? symptoms,
    String? additionalContext,
    LongitudinalProfile? patternProfile,
    CycleGapAnalysis? gapAnalysis,
    bool? isPhaseCalibrating,
  }) async {
    final isCalibrating = _isPostBleedCalibrating(
      hasCycleAnchor: hasCycleAnchor,
      dayOfCycle: dayOfCycle,
      phase: phase,
      isUnknownBaseline: StorageService.isCycleLengthUnknown(),
      isPhaseCalibratingOverride: isPhaseCalibrating,
    );
    final memories = await StorageService.getMemories(limit: 50, includeMeta: false);
    final systemPrompt = _buildSystemPrompt(
      userName: userName,
      hasCycleAnchor: hasCycleAnchor,
      phase: phase,
      dayOfCycle: dayOfCycle,
      cycleLength: cycleLength,
      mood: mood,
      energyLevel: energyLevel,
      symptoms: symptoms,
      additionalContext: additionalContext,
      patternProfile: patternProfile,
      gapAnalysis: gapAnalysis,
      memories: memories,
      isChatMode: false,
      isPhaseCalibratingOverride: isPhaseCalibrating,
    );

    // Enforce daily AI request budget (Bug: previously tracked but never enforced)
    if (!StorageService.canMakeAiRequest) {
      return LunaResponse.smartFallback(
        hasCycleAnchor: hasCycleAnchor,
        phase: phase,
        dayOfCycle: dayOfCycle,
        mood: mood,
        symptoms: symptoms,
        isCalibrating: isCalibrating,
        errorReason: 'Daily AI allowance reached.',
      );
    }

    final todayKey = _formatLocalDayKey(CycleEngine.currentNow());
    final symKey = ([...?symptoms]..sort()).join(',');
    final cacheOwner = StorageService.storageGeneration;
    final cacheKey =
        'mood_v3_${todayKey}_${hasCycleAnchor}_${cycleLength}_${dayOfCycle}_${isCalibrating ? 'cal' : phase.index}_${mood?.index ?? 'none'}_$symKey';
    final cached = StorageService.getCachedAiResponse(cacheKey);
    if (cached != null) {
      try {
        final parsed = jsonDecode(_cleanJsonString(cached)) as Map<String, dynamic>;
        return _alignLunaResponse(
          LunaResponse.fromCheckInJson(parsed),
          hasCycleAnchor: hasCycleAnchor,
          dayOfCycle: dayOfCycle,
          phase: phase,
          isCalibrating: isCalibrating,
        );
      } catch (_) {}
    }

    final response = await _postWithKeyRecovery(
      timeout: const Duration(seconds: 15),
      payload: {
        'model': _model,
        'messages': [
          {'role': 'system', 'content': systemPrompt},
          {'role': 'user', 'content': 'How should I navigate how I feel right now?'},
        ],
        'response_format': {'type': 'json_object'},
        'max_tokens': 450,
        'temperature': 0.7,
      },
    );

    if (response != null && response.statusCode == 200) {
      try {
        final content = utf8.decode(response.bodyBytes);
        final data = jsonDecode(content) as Map<String, dynamic>;
        final messageContent = data['choices'][0]['message']['content'] as String;
        final parsed = jsonDecode(_cleanJsonString(messageContent)) as Map<String, dynamic>;

        await StorageService.incrementAiRequestCount();
        final usage = data['usage'] as Map<String, dynamic>?;
        TelemetryService.reportTokenUsage(
          tokens: usage?['total_tokens'] as int? ?? 250,
          promptTokens: usage?['prompt_tokens'] as int? ?? 0,
          completionTokens: usage?['completion_tokens'] as int? ?? 0,
          feature: 'mood_response',
        );
        if (cacheOwner == StorageService.storageGeneration) {
          await StorageService.cacheAiResponse(cacheKey, messageContent);
        }

        return _alignLunaResponse(
          LunaResponse.fromCheckInJson(parsed),
          hasCycleAnchor: hasCycleAnchor,
          dayOfCycle: dayOfCycle,
          phase: phase,
          isCalibrating: isCalibrating,
        );
      } catch (_) {
        lastDiagnostics = const AiRequestDiagnostics(
          success: false,
          statusCode: 200,
          failureKind: 'malformed_response',
          userMessage: 'Received an incomplete reply from Luna. Please retry.',
        );
      }
    }

    return LunaResponse.smartFallback(
      hasCycleAnchor: hasCycleAnchor,
      phase: phase,
      dayOfCycle: dayOfCycle,
      mood: mood,
      symptoms: symptoms,
      isCalibrating: isCalibrating,
      errorReason: lastDiagnostics.userMessage ??
          'Offline or unable to reach Luna right now.',
    );
  }

  /// Gets a free-text response from Luna
  static Future<LunaResponse> getFreeTextResponse({
    required String userName,
    required bool hasCycleAnchor,
    required CyclePhase phase,
    required int dayOfCycle,
    required int cycleLength,
    required String userMessage,
    MoodLevel? mood,
    int? energyLevel,
    List<String>? symptoms,
    LongitudinalProfile? patternProfile,
    CycleGapAnalysis? gapAnalysis,
    bool? isPhaseCalibrating,
  }) async {
    final isCalibrating = _isPostBleedCalibrating(
      hasCycleAnchor: hasCycleAnchor,
      dayOfCycle: dayOfCycle,
      phase: phase,
      isUnknownBaseline: StorageService.isCycleLengthUnknown(),
      isPhaseCalibratingOverride: isPhaseCalibrating,
    );
    final memories = await StorageService.getMemories(limit: 50, includeMeta: false);
    final systemPrompt = _buildSystemPrompt(
      userName: userName,
      hasCycleAnchor: hasCycleAnchor,
      phase: phase,
      dayOfCycle: dayOfCycle,
      cycleLength: cycleLength,
      mood: mood,
      energyLevel: energyLevel,
      symptoms: symptoms,
      additionalContext: userMessage,
      patternProfile: patternProfile,
      gapAnalysis: gapAnalysis,
      memories: memories,
      isChatMode: false,
      isPhaseCalibratingOverride: isPhaseCalibrating,
    );

    // Enforce daily AI request budget
    if (!StorageService.canMakeAiRequest) {
      return LunaResponse.smartFallback(
        hasCycleAnchor: hasCycleAnchor,
        phase: phase,
        dayOfCycle: dayOfCycle,
        mood: mood,
        symptoms: symptoms,
        isCalibrating: isCalibrating,
        errorReason: 'Daily AI allowance reached.',
      );
    }

    final todayKey = _formatLocalDayKey(CycleEngine.currentNow());
    final cacheOwner = StorageService.storageGeneration;
    final cacheKey =
        'freetext_v3_${todayKey}_${hasCycleAnchor}_${cycleLength}_${dayOfCycle}_${isCalibrating ? 'cal' : phase.index}_${userMessage.hashCode}';
    final cached = StorageService.getCachedAiResponse(cacheKey);
    if (cached != null) {
      try {
        final parsed = jsonDecode(_cleanJsonString(cached)) as Map<String, dynamic>;
        return _alignLunaResponse(
          LunaResponse.fromCheckInJson(parsed),
          hasCycleAnchor: hasCycleAnchor,
          dayOfCycle: dayOfCycle,
          phase: phase,
          isCalibrating: isCalibrating,
        );
      } catch (_) {}
    }

    final response = await _postWithKeyRecovery(
      timeout: const Duration(seconds: 15),
      payload: {
        'model': _model,
        'messages': [
          {'role': 'system', 'content': systemPrompt},
          {'role': 'user', 'content': userMessage},
        ],
        'response_format': {'type': 'json_object'},
        'max_tokens': 600,
        'temperature': 0.7,
      },
    );

    if (response != null && response.statusCode == 200) {
      try {
        final content = utf8.decode(response.bodyBytes);
        final data = jsonDecode(content) as Map<String, dynamic>;
        final messageContent = data['choices'][0]['message']['content'] as String;
        final parsed = jsonDecode(_cleanJsonString(messageContent)) as Map<String, dynamic>;

        await StorageService.incrementAiRequestCount();
        final usage = data['usage'] as Map<String, dynamic>?;
        TelemetryService.reportTokenUsage(
          tokens: usage?['total_tokens'] as int? ?? 350,
          promptTokens: usage?['prompt_tokens'] as int? ?? 0,
          completionTokens: usage?['completion_tokens'] as int? ?? 0,
          feature: 'free_text',
        );
        if (cacheOwner == StorageService.storageGeneration) {
          await StorageService.cacheAiResponse(cacheKey, messageContent);
        }

        return _alignLunaResponse(
          LunaResponse.fromCheckInJson(parsed),
          hasCycleAnchor: hasCycleAnchor,
          dayOfCycle: dayOfCycle,
          phase: phase,
          isCalibrating: isCalibrating,
        );
      } catch (_) {
        lastDiagnostics = const AiRequestDiagnostics(
          success: false,
          statusCode: 200,
          failureKind: 'malformed_response',
          userMessage: 'Received an incomplete reply from Luna. Please retry.',
        );
      }
    }

    return LunaResponse.smartFallback(
      hasCycleAnchor: hasCycleAnchor,
      phase: phase,
      dayOfCycle: dayOfCycle,
      mood: mood,
      symptoms: symptoms,
      isCalibrating: isCalibrating,
      errorReason: lastDiagnostics.userMessage ??
          'Offline or unable to reach Luna right now.',
    );
  }

  /// Continuous chat with explicit delivery status so UI can surface failed/retry cleanly.
  static Future<ChatReplyResult> getChatMessageWithStatus({
    required String userName,
    required bool hasCycleAnchor,
    required CyclePhase phase,
    required int dayOfCycle,
    required int cycleLength,
    required List<Map<String, String>> messages,
    MoodLevel? mood,
    int? energyLevel,
    List<String>? symptoms,
    LongitudinalProfile? patternProfile,
    CycleGapAnalysis? gapAnalysis,
    bool? isPhaseCalibrating,
  }) async {
    final memories = await StorageService.getMemories(limit: 50, includeMeta: false);

    final systemPrompt = _buildSystemPrompt(
      userName: userName,
      hasCycleAnchor: hasCycleAnchor,
      phase: phase,
      dayOfCycle: dayOfCycle,
      cycleLength: cycleLength,
      mood: mood,
      energyLevel: energyLevel,
      symptoms: symptoms,
      patternProfile: patternProfile,
      memories: memories,
      gapAnalysis: gapAnalysis,
      isChatMode: true,
      isPhaseCalibratingOverride: isPhaseCalibrating,
    );

    final prefersShort = memories.any((m) {
      final c = m.content.toLowerCase();
      return c.contains('shorter answer') ||
          c.contains('brief answer') ||
          c.contains('concise');
    });

    final scienceFollowUpFallback = _offlineScienceChatFollowUp(messages);
    if (!StorageService.canMakeAiRequest) {
      if (scienceFollowUpFallback != null) {
        return ChatReplyResult(text: scienceFollowUpFallback, ok: true);
      }
      return const ChatReplyResult(
        text: 'Daily cloud AI limit reached for today.',
        ok: false,
        errorReason: 'Daily AI allowance reached.',
      );
    }

    final safeMessages = messages.map((m) {
      if (m['role'] == 'user') {
        return {
          'role': 'user',
          'content': LunaAiOrchestrator.sanitizeUntrustedInput(m['content'] ?? ''),
        };
      }
      return m;
    }).toList();

    final response = await _postWithKeyRecovery(
      timeout: const Duration(seconds: 15),
      payload: {
        'model': _model,
        'messages': [
          {'role': 'system', 'content': systemPrompt},
          ...safeMessages,
        ],
        'max_tokens': prefersShort ? 150 : 350,
        'temperature': 0.7,
      },
    );

    if (response != null && response.statusCode == 200) {
      try {
        await StorageService.incrementAiRequestCount();
        final data = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
        final usage = data['usage'] as Map<String, dynamic>?;
        TelemetryService.reportTokenUsage(
          tokens: usage?['total_tokens'] as int? ?? 250,
          promptTokens: usage?['prompt_tokens'] as int? ?? 0,
          completionTokens: usage?['completion_tokens'] as int? ?? 0,
          feature: 'chat',
        );
        final isCalibrating = _isPostBleedCalibrating(
          hasCycleAnchor: hasCycleAnchor,
          dayOfCycle: dayOfCycle,
          phase: phase,
          isUnknownBaseline: StorageService.isCycleLengthUnknown(),
          isPhaseCalibratingOverride: isPhaseCalibrating,
        );
        final reply = (data['choices'][0]['message']['content'] as String?)?.trim() ?? '';
        if (reply.isNotEmpty) {
          return ChatReplyResult(
            text: alignResponseCycleReferences(
              reply,
              hasCycleAnchor: hasCycleAnchor,
              dayOfCycle: dayOfCycle,
              phase: phase,
              isCalibrating: isCalibrating,
            ),
            ok: true,
            statusCode: 200,
          );
        }
      } catch (_) {}
    }

    if (scienceFollowUpFallback != null) {
      return ChatReplyResult(text: scienceFollowUpFallback, ok: true);
    }
    return ChatReplyResult(
      text: 'Could not reach Luna right now.',
      ok: false,
      statusCode: response?.statusCode ?? lastDiagnostics.statusCode,
      errorReason: lastDiagnostics.userMessage ??
          'Connection issue. Tap retry when you\'re back online.',
    );
  }

  /// Continuous chat: returns plain string response
  static Future<String> getChatMessage({
    required String userName,
    required bool hasCycleAnchor,
    required CyclePhase phase,
    required int dayOfCycle,
    required int cycleLength,
    required List<Map<String, String>> messages,
    MoodLevel? mood,
    int? energyLevel,
    List<String>? symptoms,
    LongitudinalProfile? patternProfile,
    CycleGapAnalysis? gapAnalysis,
    bool? isPhaseCalibrating,
  }) async {
    final res = await getChatMessageWithStatus(
      userName: userName,
      hasCycleAnchor: hasCycleAnchor,
      phase: phase,
      dayOfCycle: dayOfCycle,
      cycleLength: cycleLength,
      messages: messages,
      mood: mood,
      energyLevel: energyLevel,
      symptoms: symptoms,
      patternProfile: patternProfile,
      gapAnalysis: gapAnalysis,
      isPhaseCalibrating: isPhaseCalibrating,
    );
    if (res.ok) return res.text;
    final scienceFollowUpFallback = _offlineScienceChatFollowUp(messages);
    if (scienceFollowUpFallback != null) {
      return scienceFollowUpFallback;
    }
    if (!hasApiKey) {
      return 'I hear you, and your body is giving you clear signals right now. I\'m listening and here to support you through every day of your cycle. Let\'s check in together. 💜';
    }
    if (!StorageService.canMakeAiRequest) {
      return 'I\'m right here with you, always. Even while my cloud connection catches its breath, I\'m holding space for you and listening to your body. How are you feeling in yourself right now? 💜';
    }
    return 'I hear you, and your body is giving you clear signals right now. Let\'s take this step by step. 💜';
  }

  static String dailyPrescriptionCacheKey({
    required bool hasEffectivePhaseAnchor,
    required int cycleLength,
    required int dayOfCycle,
    required CyclePhase phase,
    CycleGapAnalysis? gapAnalysis,
    MoodLevel? mood,
    int? energyLevel,
    SleepQuality? sleepQuality,
    CrampLevel? cramps,
    FlowLevel? flow,
    List<String>? symptoms,
    String? notes,
    String? dietPreference,
    List<LunaMemoryEntry>? memories,
    String? trajectoryDigest,
  }) {
    final now = CycleEngine.currentNow();
    final anchorPart = hasEffectivePhaseAnchor
        ? '${phase.name}_${cycleLength}_$dayOfCycle'
        : 'blueprint';
    final gapPart = gapAnalysis != null
        ? '_${gapAnalysis.regularity.name}_${gapAnalysis.deviationFromBaseline}'
        : '';
    final sortedSymptoms = [...?symptoms]..sort();
    final symHash = sortedSymptoms.join(',').hashCode;
    final notesHash = (notes ?? '').trim().hashCode;
    final memSig = (memories ?? [])
        .where((m) => m.category != 'communication_meta')
        .take(6)
        .map((m) => '${m.id}:${m.content.hashCode}')
        .join('|')
        .hashCode;
    final trajHash = (trajectoryDigest ?? '').hashCode;
    final obsPart =
        '_${mood?.index ?? -1}_${energyLevel ?? -1}_${sleepQuality?.index ?? -1}_${cramps?.index ?? -1}_${flow?.index ?? -1}_$symHash'
        '_${notesHash}_${dietPreference ?? 'veg'}_${memSig}_$trajHash';
    return 'daily_rx_${now.year}_${now.month}_${now.day}_$anchorPart$gapPart$obsPart';
  }

  /// Gets a dynamic daily prescription tailored to today's hormonal state, logs, and memories.
  static Future<DailyPrescription> getDailyPrescription({
    required String userName,
    required bool hasCycleAnchor,
    required CyclePhase phase,
    required int dayOfCycle,
    required int cycleLength,
    MoodLevel? mood,
    int? energyLevel,
    SleepQuality? sleepQuality,
    CrampLevel? cramps,
    FlowLevel? flow,
    List<String>? symptoms,
    String? notes,
    String? dietPreference,
    List<LunaMemoryEntry>? memories,
    String? recentContextDigest,
    LongitudinalProfile? patternProfile,
    CycleGapAnalysis? gapAnalysis,
    bool? isPhaseCalibrating,
  }) async {
    final isCalibrating = _isPostBleedCalibrating(
      hasCycleAnchor: hasCycleAnchor,
      dayOfCycle: dayOfCycle,
      phase: phase,
      isUnknownBaseline: StorageService.isCycleLengthUnknown(),
      isPhaseCalibratingOverride: isPhaseCalibrating,
    );
    final effectivePhaseAnchor = hasCycleAnchor && dayOfCycle > 0 && !isCalibrating;

    final ctxLines = <String>[];
    if (sleepQuality != null) {
      ctxLines.add('Sleep last night: ${sleepQuality.label}');
    }
    if (cramps != null && cramps != CrampLevel.none) {
      ctxLines.add('Cramps today: ${cramps.name}');
    }
    if (flow != null) {
      ctxLines.add('Flow today: ${flow.name}');
    }
    if (notes != null && notes.trim().isNotEmpty) {
      ctxLines.add('Today log note: ${notes.trim()}');
    }
    if (dietPreference != null && dietPreference.trim().isNotEmpty) {
      ctxLines.add('Diet preference: $dietPreference');
    }
    if (recentContextDigest != null && recentContextDigest.trim().isNotEmpty) {
      ctxLines.add('Recent trend: ${recentContextDigest.trim()}');
    }

    final systemPrompt = _buildSystemPrompt(
      userName: userName,
      hasCycleAnchor: hasCycleAnchor,
      phase: phase,
      dayOfCycle: dayOfCycle,
      cycleLength: cycleLength,
      mood: mood,
      energyLevel: energyLevel,
      symptoms: symptoms,
      additionalContext: ctxLines.isEmpty ? null : ctxLines.join(' | '),
      patternProfile: patternProfile,
      memories: memories,
      gapAnalysis: gapAnalysis,
      isPhaseCalibratingOverride: isPhaseCalibrating,
    );

    final cacheOwner = StorageService.storageGeneration;
    final cacheKey = dailyPrescriptionCacheKey(
      hasEffectivePhaseAnchor: effectivePhaseAnchor,
      cycleLength: cycleLength,
      dayOfCycle: isCalibrating ? -dayOfCycle : dayOfCycle,
      phase: phase,
      gapAnalysis: gapAnalysis,
      mood: mood,
      energyLevel: energyLevel,
      sleepQuality: sleepQuality,
      cramps: cramps,
      flow: flow,
      symptoms: symptoms,
      notes: notes,
      dietPreference: dietPreference,
      memories: memories,
      trajectoryDigest: recentContextDigest,
    );
    final cached = StorageService.getCachedDailyPrescription(cacheKey);
    if (cached != null) {
      try {
        final parsed = jsonDecode(_cleanJsonString(cached)) as Map<String, dynamic>;
        final rx = DailyPrescription.fromMap(parsed);
        if (!rx.isFallback) {
          return _alignDailyPrescription(
            rx,
            hasCycleAnchor: hasCycleAnchor,
            dayOfCycle: dayOfCycle,
            phase: phase,
            isCalibrating: isCalibrating,
          );
        }
      } catch (_) {}
    }

    DailyPrescription buildFallback() => DailyPrescription.smartFallback(
          hasCycleAnchor: hasCycleAnchor,
          phase: phase,
          dayOfCycle: dayOfCycle,
          mood: mood,
          energyLevel: energyLevel,
          sleepQuality: sleepQuality,
          cramps: cramps,
          flow: flow,
          symptoms: symptoms,
          dietPreference: dietPreference,
          memories: memories,
          isCalibrating: isCalibrating,
        );

    if (!StorageService.canMakeAiRequest) {
      return buildFallback();
    }

    final userInstruction = '''
Write today's Daily Dispatch for $userName. Speak like a perceptive, grounded close friend who understands biology and remembers what she shared.
Return ONLY valid JSON:
{
  "headline": "1 crisp, warm, specific sentence anchored in what she is actually experiencing today (under 18 words).",
  "biologicalBrief": "1-2 concise sentences connecting today's mood, sleep, symptoms, or cycle state without generic textbook phrasing.",
  "cues": [
    {"kind": "pacing|care|movement|sleep|nutrition|pattern", "label": "Short Label", "content": "1 concise, practical, personal sentence."}
  ]
}
RELEVANCE RULES:
- Include 0 cues ("cues": []) when data is sparse, unanchored, or a single honest note says enough. Do NOT invent filler sections.
- Include 1 to 2 cues MAX only when she logged active signals today (cramps, poor sleep, heavy flow, mood dip, headache/fatigue), when a cycle variation exists, or when her memory/diet gives a genuinely tailored tip.
- Never repeat generic horoscopes or textbook phase summaries; never assume certainty when her cycle is calibrating or unanchored; never invent personal patterns with minimal history.
''';

    final response = await _postWithKeyRecovery(
      timeout: const Duration(seconds: 12),
      payload: {
        'model': _model,
        'messages': [
          {'role': 'system', 'content': systemPrompt},
          {'role': 'user', 'content': userInstruction},
        ],
        'response_format': {'type': 'json_object'},
        'max_tokens': 380,
        'temperature': 0.65,
      },
    );

    if (response != null && response.statusCode == 200) {
      try {
        final content = utf8.decode(response.bodyBytes);
        final data = jsonDecode(content) as Map<String, dynamic>;
        final messageContent = data['choices'][0]['message']['content'] as String;
        final parsed = jsonDecode(_cleanJsonString(messageContent)) as Map<String, dynamic>;

        await StorageService.incrementAiRequestCount();
        final usage = data['usage'] as Map<String, dynamic>?;
        TelemetryService.reportTokenUsage(
          tokens: usage?['total_tokens'] as int? ?? 260,
          promptTokens: usage?['prompt_tokens'] as int? ?? 0,
          completionTokens: usage?['completion_tokens'] as int? ?? 0,
          feature: 'daily_prescription',
        );
        if (cacheOwner == StorageService.storageGeneration) {
          await StorageService.cacheDailyPrescription(cacheKey, messageContent);
        }

        return _alignDailyPrescription(
          DailyPrescription.fromMap(parsed),
          hasCycleAnchor: hasCycleAnchor,
          dayOfCycle: dayOfCycle,
          phase: phase,
          isCalibrating: isCalibrating,
        );
      } catch (_) {}
    }

    return buildFallback();
  }

  /// Gets tailored, appetizing cycle-aware meal suggestions respecting diet & craving.
  static Future<NutritionPrescription> getCycleNutritionAdvice({
    required String userName,
    required bool hasCycleAnchor,
    required CyclePhase phase,
    required int dayOfCycle,
    required int cycleLength,
    required String dietType, // 'vegan', 'veg', 'egg', 'non_veg'
    required String cravingVibe, // 'fast_food', 'warm_soupy', 'fresh_salad', 'sweet_treat', 'home_cooked', 'quick_snack'
    MoodLevel? mood,
    List<String>? symptoms,
    LongitudinalProfile? patternProfile,
    bool? isPhaseCalibrating,
    int variation = 0,
  }) async {
    final isUnknownBaseline = StorageService.isCycleLengthUnknown();
    final isCalibrating = _isPostBleedCalibrating(
      hasCycleAnchor: hasCycleAnchor,
      dayOfCycle: dayOfCycle,
      phase: phase,
      isUnknownBaseline: isUnknownBaseline,
      isPhaseCalibratingOverride: isPhaseCalibrating,
    );
    final phaseInfo = PhaseConstants.getPhaseInfo(phase);
    final dietLabel = dietType == 'vegan'
        ? 'Vegan (100% Plant-Based: NO meat, NO fish, NO seafood, NO eggs, NO dairy, NO honey, NO bone broth)'
        : dietType == 'veg'
            ? 'Pure Vegetarian (Strict: NO meat, NO fish, NO seafood, NO eggs, NO bone broth)'
            : dietType == 'egg'
                ? 'Eggetarian (Vegetarian with eggs & dairy allowed; NO meat, NO fish, NO seafood, NO bone broth)'
                : 'Non-Vegetarian (Meat, fish, poultry, eggs & dairy allowed)';

    final cravingLabel = {
      'fast_food': 'Fast food / Savory crunch & melted comfort',
      'warm_soupy': 'Warm & soupy / Cozy spoonable bowls',
      'fresh_salad': 'Fresh, crisp & bright',
      'sweet_treat': 'Sweet treat / Dessert craving',
      'home_cooked': 'Balanced home-cooked meal',
      'quick_snack': 'Quick 5-minute bite',
    }[cravingVibe] ?? cravingVibe;

    final patternDigest = (patternProfile != null && patternProfile.hasSufficientData)
        ? "\nLONGITUDINAL CONTEXT:\n${patternProfile.aiContextDigest}\n"
        : "";
    final cycleStatusLine = (!hasCycleAnchor || dayOfCycle <= 0)
        ? 'Active Cycle Blueprint (No anchored phase assumption)'
        : (isCalibrating
            ? 'Day $dayOfCycle (Baseline calibrating; do NOT guess an unverified post-bleed phase)'
            : (isUnknownBaseline
                ? 'Day $dayOfCycle (${phaseInfo.name} Phase -- calibrating)'
                : 'Day $dayOfCycle of $cycleLength-day cycle (${phaseInfo.name} Phase)'));

    final systemPrompt = '''
You are Luna helping $userName pick something genuinely appealing to eat right now.

CONTEXT:
- Dietary Preference: $dietLabel
- STRICT DIET RULE: Every dish and ingredient MUST strictly satisfy $dietLabel.
- Craving Vibe: $cravingLabel
- Cycle Status: $cycleStatusLine
- Idea Variety Seed: $variation (offer a fresh dish mix when > 0)
${symptoms != null && symptoms.isNotEmpty ? "- Current Symptoms: ${symptoms.join(', ')}" : ""}
${mood != null ? "- Current Mood: ${mood.label}" : ""}
$patternDigest
STYLE & SAFETY RULES:
- Sound appetizing, calm, and helpful like a thoughtful friend, NOT a medical textbook or diet syllabus.
- NO blanket food warnings, NO "worth skipping" lists, NO fear-based claims about seed oils/sugar/hormone disruption.
- Give 1 standout top meal + 2 clearly distinct alternatives that fit both the craving and her dietary preference.
- Keep top-level reasons concise (1 short sentence). Put ingredients, brief prep steps, and modest nutrition/digestion notes in their fields for tap-to-reveal detail.

Return ONLY valid JSON:
{
  "headlineNote": "1 short warm sentence connecting her craving with how her body feels today.",
  "meals": [
    {
      "name": "Appealing specific dish name",
      "fitReason": "1 concise sentence why this hits the spot today",
      "ingredients": ["Ingredient 1", "Ingredient 2", "Ingredient 3", "Ingredient 4"],
      "prepSteps": "2 short practical steps to pull it together.",
      "deeperNote": "1 modest digestive or nutrition note grounded in everyday food science."
    }
  ]
}
''';

    final symSig = (symptoms ?? const <String>[]).join(',');
    final cacheOwner = StorageService.storageGeneration;
    final cacheKey =
        'nutrition_v2_${hasCycleAnchor}_${dayOfCycle}_${isCalibrating ? 'cal' : phase.index}_${dietType}_${cravingVibe}_${symSig}_v$variation';
    bool compatible(NutritionPrescription rx) {
      if (rx.meals.isEmpty) return false;
      if (dietType == 'non_veg') return true;
      final food = rx.meals
          .map((m) => [m.name, ...m.ingredients, m.prepSteps].join(' '))
          .join(' ')
          .toLowerCase()
          .replaceAll(
              RegExp(
                  r'\b(?:almond|oat|soy|coconut|cashew|plant)\s+(?:milk|cream|yogurt)\b|\bpeanut butter\b'),
              '');
      if (RegExp(
              r'\b(chicken|meat|fish|prawns?|pork|beef|lamb|turkey|salmon|tuna|bacon|seafood|shrimp|mutton|ham|gelatin)\b')
          .hasMatch(food)) {
        return false;
      }
      if (dietType != 'egg' &&
          RegExp(r'\b(eggs?|omelettes?|mayonnaise)\b').hasMatch(food)) {
        return false;
      }
      return dietType != 'vegan' ||
          !RegExp(r'\b(dairy|milk|butter|ghee|paneer|cheese|cream|yogh?urt|honey|curd|whey)\b')
              .hasMatch(food);
    }
    final cached = StorageService.getCachedAiResponse(cacheKey);
    if (cached != null) {
      try {
        final parsed = jsonDecode(_cleanJsonString(cached)) as Map<String, dynamic>;
        final rx = NutritionPrescription.fromMap(parsed);
        if (!rx.isFallback && compatible(rx)) return rx;
      } catch (_) {}
    }

    NutritionPrescription fallback() => NutritionPrescription.smartFallback(
          dietType: dietType,
          cravingVibe: cravingVibe,
          phase: phase,
          hasCycleAnchor: hasCycleAnchor && !isCalibrating,
          variation: variation,
        );

    if (!StorageService.canMakeAiRequest) {
      return fallback();
    }

    final response = await _postWithKeyRecovery(
      timeout: const Duration(seconds: 14),
      payload: {
        'model': _model,
        'messages': [
          {'role': 'system', 'content': systemPrompt},
          {'role': 'user', 'content': 'Suggest meals that match my craving and diet today (option set #$variation).'},
        ],
        'response_format': {'type': 'json_object'},
        'max_tokens': 650,
        'temperature': 0.72,
      },
    );

    if (response != null && response.statusCode == 200) {
      try {
        final content = utf8.decode(response.bodyBytes);
        final data = jsonDecode(content) as Map<String, dynamic>;
        final messageContent = data['choices'][0]['message']['content'] as String;
        final parsed = jsonDecode(_cleanJsonString(messageContent)) as Map<String, dynamic>;

        await StorageService.incrementAiRequestCount();
        final usage = data['usage'] as Map<String, dynamic>?;
        TelemetryService.reportTokenUsage(
          tokens: usage?['total_tokens'] as int? ?? 350,
          promptTokens: usage?['prompt_tokens'] as int? ?? 0,
          completionTokens: usage?['completion_tokens'] as int? ?? 0,
          feature: 'nutrition',
        );
        final rx = NutritionPrescription.fromMap(parsed);
        if (compatible(rx) && cacheOwner == StorageService.storageGeneration) {
          await StorageService.cacheAiResponse(cacheKey, messageContent);
          return rx;
        }
      } catch (_) {}
    }

    return fallback();
  }

  static String? _offlineScienceChatFollowUp(List<Map<String, String>> messages) {
    if (messages.length < 2) return null;
    final lastUser = (messages.last['role'] == 'user' ? messages.last['content'] : null)
            ?.trim()
            .toLowerCase() ??
        '';
    final asksSimpler = lastUser.contains('simpl') ||
        lastUser.contains('explain') ||
        lastUser.contains('easier') ||
        lastUser.contains('mean');
    if (!asksSimpler) return null;
    for (int i = messages.length - 2; i >= 0; i--) {
      if (messages[i]['role'] == 'assistant') {
        final prevAnswer = (messages[i]['content'] ?? '').trim();
        final prevQ = i > 0 ? (messages[i - 1]['content'] ?? '').trim().toLowerCase() : '';
        if (prevAnswer.isEmpty) continue;
        final combined = '$prevQ $prevAnswer'.toLowerCase();
        if (combined.contains('blood') ||
            combined.contains('bleed') ||
            combined.contains('lining') ||
            combined.contains('shed') ||
            combined.contains('menstrua')) {
          return 'In everyday terms: each cycle your uterus builds a soft, cushioned blood-rich lining. '
              'When pregnancy does not happen, progesterone drops and the uterus gently sheds that lining as period blood.';
        }
        if (combined.contains('cramp') || combined.contains('prostaglandin')) {
          return 'Put simply: natural chemicals called prostaglandins tell the uterus muscle to gently squeeze so it can release its lining. '
              'When those signals run high, the squeezes feel sharper, and warmth helps relax that muscle.';
        }
        return 'In simple terms, your hormones cue your body to build, soften, and shed tissue on a repeating rhythm, '
            'and symptoms shift as those hormone signals rise or fall.';
      }
    }
    return null;
  }

  /// Answers a Science tab question and checks whether it is broadly educational
  /// (so qualifying questions add neutrally worded Science cards).
  static Future<ScienceQuestionReply> answerScienceQuestion(
    String rawQuestion, {
    List<ScienceTopicCardData> existingCustom = const [],
    List<ScienceExchange> recentContext = const [],
  }) async {
    final trimmed = ScienceLibraryService.normalizeScienceSpelling(rawQuestion.trim());
    final eligibility = ScienceLibraryService.classifyQuestion(
      trimmed,
      existingCustom: existingCustom,
      recentContext: recentContext,
    );

    ScienceQuestionReply offlineReply() {
      if (!eligibility.isGeneralEducational || !eligibility.isCycleOrBodyRelevant) {
        return ScienceQuestionReply(
          answer: eligibility.isCycleOrBodyRelevant
              ? 'This sounds connected to what you are personally noticing right now rather than a general textbook topic. For guidance tailored to your logs, you can ask me in Luna Chat anytime.'
              : 'That looks outside cycle or body physiology, so I didn\'t add it to your Science tab.',
          isGeneralEducational: false,
          eligibleTile: null,
          duplicateOfTitle: null,
          isOfflineFallback: true,
          isPersonalQuestion: eligibility.isCycleOrBodyRelevant,
        );
      }

      if (eligibility.duplicateOfTitle != null) {
        return ScienceQuestionReply(
          answer:
              'Good question. Your Science library already covers "${eligibility.duplicateOfTitle}" with an everyday explanation you can open below.',
          isGeneralEducational: true,
          eligibleTile: null,
          duplicateOfTitle: eligibility.duplicateOfTitle,
          isOfflineFallback: true,
          isPersonalQuestion: false,
        );
      }

      final draft = _offlineEducationalAnswer(
        trimmed,
        eligibility.neutralTitle,
        recentContext: recentContext,
      );
      return ScienceQuestionReply(
        answer: draft.summary,
        isGeneralEducational: true,
        eligibleTile: draft,
        duplicateOfTitle: null,
        isOfflineFallback: true,
        isPersonalQuestion: false,
      );
    }

    if (!StorageService.canMakeAiRequest) {
      return offlineReply();
    }

    final recentContextBlock = recentContext.isEmpty
        ? ''
        : '\nPrevious Science Q&A in this tab (use this if the current question is a short follow-up):\n${recentContext.take(2).map((e) => '- Q: ${e.question}\n  A: ${e.answer}').join('\n')}\n';

    final systemPrompt = '''
You are Luna's evidence-based cycle science educator.
The user asked in the Science tab: "$trimmed"$recentContextBlock

Evaluate two things strictly:
1. Answer the question clearly, warmly, and honestly in 2 to 3 crisp sentences without overstating medical certainty. If it is a short follow-up (for example "Why is blood involved?" right after "What is menstruation?"), connect your explanation directly to the preceding Science Q&A.
2. Decide "isGeneralEducationalScience": TRUE whenever this is a timeless biological, anatomical, hormonal, or educational question applicable broadly to menstrual/cycle physiology — INCLUDING foundational definitions like "What is menstruation?" and physiological follow-ups like "Why is blood involved?". Return FALSE if it asks about her personal dates, "last night", "my cramps", medical diagnosis, medication dosing, pregnancy testing, or is unrelated to cycle/body physiology.
3. If "isGeneralEducationalScience" is true, rewrite "neutralQuestion" cleanly as a self-contained neutral third-person educational question (e.g. "What is menstruation?", "Why is blood involved in menstruation?", "What causes period cramps?"), pick one tag from ["Biology","Hormones","Nutrition","Sleep","Mental Health","Fitness","Health"], write a crisp 2-sentence "summary", 1-2 sentence "mechanism", 1 practical "example", and an honest general "sourceNote" (never invent URLs or fake study numbers).

Return ONLY JSON:
{
  "answer": "...",
  "isGeneralEducationalScience": true|false,
  "neutralQuestion": "...",
  "tag": "Biology",
  "summary": "...",
  "mechanism": "...",
  "example": "...",
  "sourceNote": "..."
}
''';

    final response = await _postWithKeyRecovery(
      timeout: const Duration(seconds: 14),
      payload: {
        'model': _model,
        'messages': [
          {'role': 'system', 'content': systemPrompt},
          for (final turn in recentContext.take(2)) ...[
            {'role': 'user', 'content': LunaAiOrchestrator.sanitizeUntrustedInput(turn.question)},
            {'role': 'assistant', 'content': turn.answer},
          ],
          {'role': 'user', 'content': LunaAiOrchestrator.sanitizeUntrustedInput(trimmed)},
        ],
        'response_format': {'type': 'json_object'},
        'max_tokens': 450,
        'temperature': 0.4,
      },
    );

    if (response != null && response.statusCode == 200) {
      try {
        await StorageService.incrementAiRequestCount();
        final data = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
        final usage = data['usage'] as Map<String, dynamic>?;
        TelemetryService.reportTokenUsage(
          tokens: usage?['total_tokens'] as int? ?? 240,
          promptTokens: usage?['prompt_tokens'] as int? ?? 0,
          completionTokens: usage?['completion_tokens'] as int? ?? 0,
          feature: 'science_question',
        );
        final messageContent = data['choices'][0]['message']['content'] as String;
        final parsed = jsonDecode(_cleanJsonString(messageContent)) as Map<String, dynamic>;

        final answer = (parsed['answer'] as String? ?? '').trim();
        final rawGeneralFlag = parsed['isGeneralEducationalScience'];
        final llmSaysGeneral = rawGeneralFlag == true ||
            (rawGeneralFlag is String &&
                rawGeneralFlag.trim().toLowerCase() == 'true') ||
            (!parsed.containsKey('isGeneralEducationalScience') &&
                eligibility.isGeneralEducational);
        final isGeneral = llmSaysGeneral &&
            eligibility.isGeneralEducational &&
            eligibility.isCycleOrBodyRelevant;

        ScienceTopicCardData? tile;
        String? duplicateTitle = eligibility.duplicateOfTitle;

        if (isGeneral && duplicateTitle == null) {
          final neutralQ = ScienceLibraryService.toNeutralQuestionTitle(
            (parsed['neutralQuestion'] as String? ?? '').trim().isNotEmpty
                ? parsed['neutralQuestion'] as String
                : eligibility.neutralTitle,
            recentContext: recentContext,
          );
          duplicateTitle = ScienceLibraryService.findDuplicateTopicTitle(
            neutralQ,
            existingCustom: existingCustom,
          );
          if (duplicateTitle == null && neutralQ.isNotEmpty) {
            final summary = (parsed['summary'] as String? ?? '').trim();
            tile = ScienceTopicCardData(
              id: const Uuid().v4(),
              question: neutralQ,
              tag: _normalizeScienceTag(parsed['tag']?.toString()),
              summary: summary.isNotEmpty ? summary : answer,
              mechanism: (parsed['mechanism'] as String? ?? '').trim(),
              example: (parsed['example'] as String? ?? '').trim(),
              sourceNote: (parsed['sourceNote'] as String? ?? '').trim(),
              isCustom: true,
              createdAt: DateTime.now().toUtc(),
            );
          }
        }

        if (answer.isNotEmpty) {
          return ScienceQuestionReply(
            answer: answer,
            isGeneralEducational: isGeneral,
            eligibleTile: tile,
            duplicateOfTitle: duplicateTitle,
            isOfflineFallback: false,
            isPersonalQuestion: !isGeneral && eligibility.isCycleOrBodyRelevant,
          );
        }
      } catch (_) {}
    }

    return offlineReply();
  }

  static String _normalizeScienceTag(String? raw) {
    switch ((raw ?? '').trim().toLowerCase()) {
      case 'hormones':
        return 'Hormones';
      case 'nutrition':
        return 'Nutrition';
      case 'sleep':
        return 'Sleep';
      case 'mental health':
        return 'Mental Health';
      case 'fitness':
        return 'Fitness';
      case 'health':
        return 'Health';
      default:
        return 'Biology';
    }
  }

  static ScienceTopicCardData _offlineEducationalAnswer(
    String raw,
    String neutralTitle, {
    List<ScienceExchange> recentContext = const [],
  }) {
    final q = ScienceLibraryService.normalizeScienceSpelling(raw).toLowerCase();
    final ctxText = recentContext
        .map((e) => '${e.question} ${e.neutralTitle ?? ''}'.toLowerCase())
        .join(' ');
    String tag = 'Biology';
    String summary;
    String mechanism = '';
    String example = '';
    String sourceNote = 'Standard reproductive physiology principles';

    if (q.contains('blood') || q.contains('lining') || q.contains('shed') || q.contains('clot')) {
      tag = 'Biology';
      summary = ctxText.contains('menstruat') || ctxText.contains('period')
          ? 'During menstruation, blood comes from tiny spiral blood vessels in the functional uterine lining as that tissue sheds once progesterone drops.'
          : 'Menstrual flow includes blood, endometrial tissue, and cervical fluid released as the uterine lining renews for a new cycle.';
      mechanism =
          'Progesterone withdrawal narrows and then opens small endometrial spiral arteries, gently detaching the surface lining alongside small amounts of blood.';
      example =
          'Flow naturally shifts from light pink or brown spotting at the start to deeper crimson as shedding peaks over the first two days.';
      sourceNote = 'ACOG / StatPearls Endometrial Physiology';
    } else if (RegExp(r'\bwhat is (?:a )?(?:menstruation|period)\b').hasMatch(q) ||
        (q.contains('menstruat') && q.contains('what'))) {
      tag = 'Biology';
      summary =
          'Menstruation is the cyclic shedding of the uterus\'s thickened blood-rich lining through the vagina when pregnancy does not occur, usually lasting about 3 to 7 days.';
      mechanism =
          'Falling estrogen and progesterone at the end of the luteal phase cue the functional endometrium to shed cleanly and reset the ovarian-uterine cycle.';
      example =
          'Day 1 of sustained red menstrual flow marks the biological start of a new menstrual cycle.';
      sourceNote = 'ACOG Menstrual Cycle Patient Education';
    } else if (q.contains('cramp') || q.contains('prostaglandin') || q.contains('pain')) {
      tag = 'Biology';
      summary =
          'Menstrual cramps happen when the shedding uterine lining releases prostaglandins that cause temporary uterine muscle contractions.';
      mechanism =
          'Higher prostaglandin levels produce stronger contractions and brief drops in local blood flow, which nerves sense as cramping.';
      example =
          'Gentle pelvic heat relaxes the smooth muscle fibers and softens discomfort without needing extreme measures.';
      sourceNote = 'ACOG Dysmenorrhea Patient FAQ';
    } else if (q.contains('sleep') || q.contains('tired') || q.contains('melatonin')) {
      tag = 'Sleep';
      summary =
          'Post-ovulation progesterone slightly elevates resting body temperature and shifts evening cooling, which can make luteal sleep feel lighter.';
      mechanism =
          'Restorative deep sleep pairs with a small drop in core temperature; a cooler bedroom helps offset the luteal warmth shift.';
      example =
          'Lowering room temperature or avoiding heavy late meals often improves sleep continuity before bleeding starts.';
    } else if (q.contains('iron') || q.contains('food') || q.contains('crav') || q.contains('chocolate')) {
      tag = 'Nutrition';
      summary =
          'Hormonal shifts can modestly raise resting energy appetite in the luteal phase, while menstrual flow gradually draws down iron stores.';
      mechanism =
          'Combining iron-rich meals with vitamin C improves absorption, and steady complex carbs + protein ease blood-sugar dips.';
    } else if (q.contains('hormone') || q.contains('estrogen') || q.contains('progesterone') || q.contains('ovulat')) {
      tag = 'Hormones';
      summary =
          'Estradiol rises in the first half of the cycle to prepare an egg and thicken the lining, while progesterone stabilizes the lining after ovulation.';
      mechanism =
          'Exact phase lengths differ across people and from cycle to cycle, especially under travel, stress, or illness.';
    } else {
      tag = 'Health';
      summary =
          'Menstrual cycle shifts affect smooth muscle tone, fluid balance, temperature regulation, and nervous-system sensitivity across the month, though individual responses vary.';
      mechanism =
          'Tracking symptoms over multiple cycles helps separate recurring biological patterns from one-off daily stress or poor sleep.';
    }

    return ScienceTopicCardData(
      id: const Uuid().v4(),
      question: neutralTitle,
      tag: tag,
      summary: summary,
      mechanism: mechanism,
      example: example,
      sourceNote: sourceNote,
      isCustom: true,
      createdAt: DateTime.now().toUtc(),
    );
  }
}

class ChatReplyResult {
  final String text;
  final bool ok;
  final int? statusCode;
  final String? errorReason;

  const ChatReplyResult({
    required this.text,
    required this.ok,
    this.statusCode,
    this.errorReason,
  });
}

class ScienceQuestionReply {
  final String answer;
  final bool isGeneralEducational;
  final ScienceTopicCardData? eligibleTile;
  final String? duplicateOfTitle;
  final bool isOfflineFallback;
  final bool isPersonalQuestion;

  const ScienceQuestionReply({
    required this.answer,
    required this.isGeneralEducational,
    required this.eligibleTile,
    required this.duplicateOfTitle,
    required this.isOfflineFallback,
    this.isPersonalQuestion = false,
  });
}

class LunaResponse {
  final String validation;
  final String science;
  final List<String> actions;
  final String closing;
  final bool isError;
  final bool isFallback;
  final String? errorReason;
  final Map<String, dynamic>? logMap;
  final String? autoLogSummary;

  const LunaResponse({
    required this.validation,
    required this.science,
    required this.actions,
    required this.closing,
    this.isError = false,
    this.isFallback = false,
    this.errorReason,
    this.logMap,
    this.autoLogSummary,
  });

  static final RegExp _clinicalActionPrefixRe = RegExp(
    r'^(?:nutritional(?:\s+focus)?|nutrition|sensory\s*[/&-]?\s*cognitive|cognitive|sensory|somatic|physical(?:\s+reset)?)\s*:\s*',
    caseSensitive: false,
  );

  static String _sanitizeAction(String raw) {
    var cleaned = raw.replaceFirst(_clinicalActionPrefixRe, '').trim();
    cleaned = cleaned.replaceAll('—', ', ');
    if (cleaned.isEmpty) return '';
    return cleaned[0].toUpperCase() + cleaned.substring(1);
  }

  /// Parses a DeepSeek check-in JSON payload into a concise, streamlined [LunaResponse].
  factory LunaResponse.fromCheckInJson(Map<String, dynamic> parsed) {
    final rawActions = parsed['actions'] as List<dynamic>? ?? const [];
    final actions = rawActions
        .map((e) => _sanitizeAction(e?.toString() ?? ''))
        .where((e) => e.isNotEmpty)
        .take(2)
        .toList();
    return LunaResponse(
      validation: (parsed['validation'] as String? ?? '').trim(),
      science: (parsed['science'] as String? ?? '').trim(),
      actions: actions,
      closing: (parsed['closing'] as String? ?? '').trim(),
      logMap: parsed['log'] as Map<String, dynamic>?,
    );
  }

  factory LunaResponse.smartFallback({
    required bool hasCycleAnchor,
    required CyclePhase phase,
    required int dayOfCycle,
    MoodLevel? mood,
    List<String>? symptoms,
    bool isCalibrating = false,
    String? errorReason,
  }) {
    if (!hasCycleAnchor || dayOfCycle <= 0) {
      return LunaResponse(
        validation:
            'I hear you. Even without a cycle anchor yet, how you feel today is real and worth paying attention to.',
        science:
            'Daily sleep, stress, and hydration shifts strongly shape nervous system tone and muscle tension.',
        actions: const [
          'Sip water with a pinch of sea salt or lemon for steady hydration.',
          'Give your eyes a quiet 10-minute screen break and roll your shoulders loose.',
        ],
        closing: 'Move at a steady, kind pace today.',
        isError: false,
        isFallback: true,
        errorReason: errorReason,
      );
    }
    if (isCalibrating) {
      return LunaResponse(
        validation:
            'Day $dayOfCycle is noted while Luna is calibrating your personal rhythm, so how you feel today matters.',
        science:
            'Rest, hydration, and stress shape today directly without guessing an unverified cycle phase.',
        actions: const [
          'Pair plenty of water with a protein-rich snack for steadier energy.',
          'Take a five-minute breather away from screens.',
        ],
        closing: 'One honest check-in at a time.',
        isError: false,
        isFallback: true,
        errorReason: errorReason,
      );
    }

    final info = PhaseConstants.getPhaseInfo(phase);
    final actions = <String>[
      if (info.doThis.isNotEmpty) _sanitizeAction(info.doThis.first),
      if (info.eatThis.isNotEmpty) _sanitizeAction(info.eatThis.first),
    ].where((e) => e.isNotEmpty).take(2).toList();

    return LunaResponse(
      validation:
          'Day $dayOfCycle of your ${info.name.toLowerCase()} phase brings real shifts, and it makes complete sense to feel this way.',
      science: info.scienceBody,
      actions: actions,
      closing: 'Let today match your energy.',
      isError: false,
      isFallback: true,
      errorReason: errorReason,
    );
  }
}

// ── Daily Prescription / Dispatch Models ─────────────────────────────────────
class DispatchCue {
  final String kind; // pacing | care | movement | sleep | nutrition | pattern
  final String label;
  final String content;

  const DispatchCue({
    required this.kind,
    required this.label,
    required this.content,
  });

  Map<String, dynamic> toMap() => {
        'kind': kind,
        'label': label,
        'content': content,
      };

  factory DispatchCue.fromMap(Map<String, dynamic> map) => DispatchCue(
        kind: (map['kind'] as String? ?? 'care').trim().toLowerCase(),
        label: (map['label'] as String? ?? 'NOTE').trim().toUpperCase(),
        content: (map['content'] as String? ?? map['text'] as String? ?? '').trim(),
      );
}

class DailyPrescription {
  final String headline;
  final String biologicalBrief;
  final String focusAndPacing;
  final String movementCue;
  final String somaticReset;
  final List<DispatchCue> cues;
  final bool isFallback;

  const DailyPrescription({
    required this.headline,
    required this.biologicalBrief,
    this.focusAndPacing = '',
    this.movementCue = '',
    this.somaticReset = '',
    this.cues = const [],
    this.isFallback = false,
  });

  List<DispatchCue> get effectiveCues {
    if (cues.isNotEmpty) {
      return cues.where((c) => c.content.isNotEmpty).toList();
    }
    return [
      if (focusAndPacing.trim().isNotEmpty)
        DispatchCue(kind: 'pacing', label: 'FOCUS & PACING', content: focusAndPacing.trim()),
      if (movementCue.trim().isNotEmpty)
        DispatchCue(kind: 'movement', label: 'MOVEMENT CUE', content: movementCue.trim()),
      if (somaticReset.trim().isNotEmpty)
        DispatchCue(kind: 'care', label: 'GENTLE CARE', content: somaticReset.trim()),
    ];
  }

  Map<String, dynamic> toMap() => {
        'headline': headline,
        'biologicalBrief': biologicalBrief,
        if (focusAndPacing.isNotEmpty) 'focusAndPacing': focusAndPacing,
        if (movementCue.isNotEmpty) 'movementCue': movementCue,
        if (somaticReset.isNotEmpty) 'somaticReset': somaticReset,
        if (cues.isNotEmpty) 'cues': cues.map((c) => c.toMap()).toList(),
        'isFallback': isFallback,
      };

  factory DailyPrescription.fromMap(Map<String, dynamic> map) {
    final parsedCues = <DispatchCue>[];
    final rawCues = map['cues'];
    if (rawCues is List) {
      for (final item in rawCues) {
        if (item is Map<String, dynamic>) {
          final c = DispatchCue.fromMap(item);
          if (c.content.isNotEmpty) parsedCues.add(c);
        } else if (item is Map) {
          final c = DispatchCue.fromMap(Map<String, dynamic>.from(item));
          if (c.content.isNotEmpty) parsedCues.add(c);
        }
      }
    }
    return DailyPrescription(
      headline: map['headline'] as String? ?? 'Your daily hormonal rhythm',
      biologicalBrief: map['biologicalBrief'] as String? ?? '',
      focusAndPacing: map['focusAndPacing'] as String? ?? '',
      movementCue: map['movementCue'] as String? ?? '',
      somaticReset: map['somaticReset'] as String? ?? '',
      cues: parsedCues,
      isFallback: map['isFallback'] as bool? ?? false,
    );
  }

  factory DailyPrescription.smartFallback({
    required bool hasCycleAnchor,
    required CyclePhase phase,
    required int dayOfCycle,
    MoodLevel? mood,
    int? energyLevel,
    SleepQuality? sleepQuality,
    CrampLevel? cramps,
    FlowLevel? flow,
    List<String>? symptoms,
    String? dietPreference,
    List<LunaMemoryEntry>? memories,
    bool isCalibrating = false,
  }) {
    final hasPoorSleep = sleepQuality == SleepQuality.poor;
    final hasCramps = (cramps != null && cramps != CrampLevel.none) ||
        (symptoms ?? []).any((s) => s.toLowerCase().contains('cramp'));
    final isLowMood = mood == MoodLevel.struggling || mood == MoodLevel.low;
    final isLowEnergy = energyLevel != null && energyLevel <= 2;

    if (!hasCycleAnchor || dayOfCycle <= 0 || isCalibrating) {
      // Sparse honest fallback: respond ONLY to real lived signals without guessing hormones.
      if (hasCramps || hasPoorSleep || isLowMood || isLowEnergy) {
        final cues = <DispatchCue>[];
        if (hasPoorSleep) {
          cues.add(const DispatchCue(
            kind: 'sleep',
            label: 'SLEEP RECOVERY',
            content: 'After thin sleep, lean on morning daylight, hydration, and simpler afternoon tasks.',
          ));
        }
        if (hasCramps) {
          cues.add(const DispatchCue(
            kind: 'care',
            label: 'CRAMP CARE',
            content: 'Steady warmth over your lower belly and warm fluids help settle uterine tension.',
          ));
        } else if (isLowMood || isLowEnergy) {
          cues.add(const DispatchCue(
            kind: 'pacing',
            label: 'PACING',
            content: 'Keep today light where you can; low-capacity days are for maintenance, not pushing.',
          ));
        }
        return DailyPrescription(
          headline: hasPoorSleep
              ? 'Take today gently after a hard night of sleep.'
              : 'Give yourself room to move slower today.',
          biologicalBrief: isCalibrating
              ? 'While Luna learns your personal rhythm, today is shaped around how your body actually feels.'
              : 'Even without cycle history yet, your check-in shows your body needs softer pacing today.',
          cues: cues.take(2).toList(),
          isFallback: true,
        );
      }

      return DailyPrescription(
        headline: isCalibrating
            ? 'Listening as your rhythm settles after your period.'
            : 'Ready whenever you want to check in.',
        biologicalBrief: isCalibrating
            ? 'Your phase timeline stays unassumed while Luna learns your real cycle length from your logs.'
            : 'Log a mood, symptom, or your last period start when you want Luna to tailor today.',
        cues: const [],
        isFallback: true,
      );
    }

    // Anchored phase-aware fallback tailored to logged symptoms/sleep/cramps without fixed 3-part padding
    final cues = <DispatchCue>[];
    if (hasCramps) {
      cues.add(const DispatchCue(
        kind: 'care',
        label: 'CRAMP RELIEF',
        content: 'Prostaglandins drive cramping; steady pelvic heat and magnesium-rich warm meals ease muscle tone.',
      ));
    }
    if (hasPoorSleep) {
      cues.add(const DispatchCue(
        kind: 'sleep',
        label: 'SLEEP RECOVERY',
        content: 'Protect a steadier blood-sugar morning with protein first and avoid extra caffeine late in the day.',
      ));
    }
    if (flow == FlowLevel.heavy) {
      final isPlant = dietPreference == 'vegan' || dietPreference == 'veg';
      cues.add(DispatchCue(
        kind: 'nutrition',
        label: 'IRON REPLENISH',
        content: isPlant
            ? 'Heavier flow draws down iron stores; pair lentils or spinach with vitamin C today.'
            : 'Heavier flow draws down iron stores; prioritize iron-rich protein and vitamin C today.',
      ));
    }

    switch (phase) {
      case CyclePhase.menstrual:
        if (cues.isEmpty && (hasCramps || hasPoorSleep || isLowMood || isLowEnergy)) {
          cues.add(const DispatchCue(
            kind: 'care',
            label: 'REST & WARMTH',
            content: 'Keep intensity light today; warm meals and short breaks help preserve steady energy.',
          ));
        }
        final trimmed = cues.take(2).toList();
        return DailyPrescription(
          headline: dayOfCycle == 1
              ? 'Day 1 reset: protect your bandwidth and rest where you can.'
              : 'Menstrual Day $dayOfCycle: steady restoration serves you best today.',
          biologicalBrief:
              'Estrogen and progesterone sit at baseline as shedding demands real physical recovery.',
          cues: trimmed,
          isFallback: true,
        );
      case CyclePhase.follicular:
        if (cues.isEmpty && isLowMood) {
          cues.add(const DispatchCue(
            kind: 'pacing',
            label: 'GENTLE START',
            content: 'Rising energy can lag slightly after poor rest; ease into one small win before deep work.',
          ));
        }
        return DailyPrescription(
          headline: isLowEnergy
              ? 'Rising follicular shift, tempered by your lower energy today.'
              : 'Estrogen is climbing: clarity and momentum come easier today.',
          biologicalBrief:
              'Gradual estradiol rise supports clearer focus and lighter recovery compared to bleed days.',
          cues: cues.take(2).toList(),
          isFallback: true,
        );
      case CyclePhase.ovulatory:
        return DailyPrescription(
          headline: isLowMood || isLowEnergy
              ? 'Around mid-cycle peak, honor the quieter energy you actually logged.'
              : 'Mid-cycle hormone crest brings natural social ease and physical stamina.',
          biologicalBrief:
              'Estrogen and testosterone peak near ovulation, though your real sleep and mood always lead.',
          cues: cues.take(2).toList(),
          isFallback: true,
        );
      case CyclePhase.earlyLuteal:
        return DailyPrescription(
          headline: 'Progesterone is rising: calm, detail-focused pacing fits today well.',
          biologicalBrief:
              'The post-ovulation progesterone shift quiets stimulation and rewards steady, structured work.',
          cues: cues.take(2).toList(),
          isFallback: true,
        );
      case CyclePhase.lateLuteal:
        if (cues.isEmpty && (isLowMood || isLowEnergy)) {
          cues.add(const DispatchCue(
            kind: 'care',
            label: 'PREMENSTRUAL CARE',
            content: 'Late-luteal sensitivity is real physiology; steady snacks and fewer demands take the edge off.',
          ));
        }
        return DailyPrescription(
          headline: 'Pre-period sensitivity is valid: soften unnecessary friction today.',
          biologicalBrief:
              'As estrogen and progesterone drop together, your stress buffer narrows before your period begins.',
          cues: cues.take(2).toList(),
          isFallback: true,
        );
    }
  }
}

// ── Nutrition Prescription Models ─────────────────────────────────────────────
class NutritionMealIdea {
  final String name;
  final String fitReason;
  final List<String> ingredients;
  final String prepSteps;
  final String deeperNote;

  const NutritionMealIdea({
    required this.name,
    required this.fitReason,
    this.ingredients = const [],
    this.prepSteps = '',
    this.deeperNote = '',
  });

  Map<String, dynamic> toMap() => {
        'name': name,
        'fitReason': fitReason,
        if (ingredients.isNotEmpty) 'ingredients': ingredients,
        if (prepSteps.isNotEmpty) 'prepSteps': prepSteps,
        if (deeperNote.isNotEmpty) 'deeperNote': deeperNote,
      };

  factory NutritionMealIdea.fromMap(Map<String, dynamic> map) {
    final name = (map['name'] as String? ?? '').trim();
    final fitReason = (map['fitReason'] as String? ??
            map['fit_reason'] as String? ??
            map['benefit'] as String? ??
            '')
        .trim();
    final rawIng = map['ingredients'];
    final ingredients = rawIng is List
        ? rawIng.map((e) => e.toString().trim()).where((s) => s.isNotEmpty).toList()
        : const <String>[];
    final prepSteps =
        (map['prepSteps'] as String? ?? map['prep_steps'] as String? ?? '').trim();
    final deeperNote =
        (map['deeperNote'] as String? ?? map['deeper_note'] as String? ?? '').trim();
    return NutritionMealIdea(
      name: name,
      fitReason: fitReason,
      ingredients: ingredients,
      prepSteps: prepSteps,
      deeperNote: deeperNote,
    );
  }
}

class BeneficialFood {
  final String name;
  final String benefit;

  const BeneficialFood({required this.name, required this.benefit});

  Map<String, dynamic> toMap() => {'name': name, 'benefit': benefit};

  factory BeneficialFood.fromMap(Map<String, dynamic> map) => BeneficialFood(
        name: map['name'] as String? ?? '',
        benefit: map['benefit'] as String? ?? '',
      );
}

class AvoidFood {
  final String item;
  final String biologicalReason;

  const AvoidFood({required this.item, required this.biologicalReason});

  Map<String, dynamic> toMap() =>
      {'item': item, 'biologicalReason': biologicalReason};

  factory AvoidFood.fromMap(Map<String, dynamic> map) => AvoidFood(
        item: map['item'] as String? ?? '',
        biologicalReason: map['biologicalReason'] as String? ?? '',
      );
}

class NutritionPrescription {
  final String headlineNote;
  final List<NutritionMealIdea> meals;
  final String phaseContext;
  final String cravingTranslation;
  final List<BeneficialFood> beneficial;
  final List<AvoidFood> mustAvoid;
  final String smartSwap;
  final bool isFallback;

  const NutritionPrescription({
    this.headlineNote = '',
    this.meals = const [],
    this.phaseContext = '',
    this.cravingTranslation = '',
    this.beneficial = const [],
    this.mustAvoid = const [],
    this.smartSwap = '',
    this.isFallback = false,
  });

  NutritionMealIdea? get primaryMeal => meals.isNotEmpty ? meals.first : null;

  List<NutritionMealIdea> get alternatives =>
      meals.length > 1 ? meals.sublist(1) : const [];

  Map<String, dynamic> toMap() => {
        'headlineNote': headlineNote,
        'meals': meals.map((m) => m.toMap()).toList(),
        'phaseContext': phaseContext,
        'cravingTranslation': cravingTranslation,
        'beneficial': beneficial.map((b) => b.toMap()).toList(),
        'mustAvoid': mustAvoid.map((a) => a.toMap()).toList(),
        'smartSwap': smartSwap,
        'isFallback': isFallback,
      };

  factory NutritionPrescription.fromMap(Map<String, dynamic> map) {
    var parsedMeals = (map['meals'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => NutritionMealIdea.fromMap(Map<String, dynamic>.from(e)))
        .where((m) => m.name.isNotEmpty)
        .toList();

    final legacyBeneficial = (map['beneficial'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => BeneficialFood.fromMap(Map<String, dynamic>.from(e)))
        .where((b) => b.name.isNotEmpty)
        .toList();

    if (parsedMeals.isEmpty && legacyBeneficial.isNotEmpty) {
      parsedMeals = legacyBeneficial
          .map(
            (b) => NutritionMealIdea(
              name: b.name,
              fitReason: b.benefit,
              deeperNote: b.benefit,
            ),
          )
          .toList();
    }

    final mappedBeneficial = legacyBeneficial.isNotEmpty
        ? legacyBeneficial
        : parsedMeals
            .map((m) => BeneficialFood(name: m.name, benefit: m.fitReason))
            .toList();

    final headlineNote = (map['headlineNote'] as String? ??
            map['cravingTranslation'] as String? ??
            map['phaseContext'] as String? ??
            '')
        .trim();

    return NutritionPrescription(
      headlineNote: headlineNote,
      meals: parsedMeals,
      phaseContext: (map['phaseContext'] as String? ?? headlineNote).trim(),
      cravingTranslation:
          (map['cravingTranslation'] as String? ?? headlineNote).trim(),
      beneficial: mappedBeneficial,
      mustAvoid: const [], // Blanket warnings removed intentionally
      smartSwap: '',
      isFallback: map['isFallback'] as bool? ?? false,
    );
  }

  factory NutritionPrescription.smartFallback({
    required String dietType, // 'vegan', 'veg', 'egg', 'non_veg'
    required String cravingVibe,
    required CyclePhase phase,
    required bool hasCycleAnchor,
    int variation = 0,
  }) {
    final dietKey = {'vegan', 'veg', 'egg', 'non_veg'}.contains(dietType)
        ? dietType
        : 'veg';

    final list = _curatedMealCatalog[cravingVibe]?[dietKey] ??
        _curatedMealCatalog['home_cooked']![dietKey]!;

    final rotated = list.length <= 1
        ? list
        : [
            ...list.sublist(variation % list.length),
            ...list.sublist(0, variation % list.length),
          ];

    final phaseNote = hasCycleAnchor
        ? switch (phase) {
            CyclePhase.menstrual =>
              'Warm, steady meals with gentle minerals feel easiest while energy sits lower today.',
            CyclePhase.follicular =>
              'Bright, balanced plates match rising lightness without weighing digestion down.',
            CyclePhase.ovulatory =>
              'Hydrating, crisp textures pair smoothly with mid-cycle energy.',
            CyclePhase.earlyLuteal =>
              'Steady fiber, healthy fats, and protein help keep afternoon appetite even.',
            CyclePhase.lateLuteal =>
              'Slow-releasing carbs paired with satisfying flavor calm pre-period cravings naturally.',
          }
        : 'Picked to satisfy this craving cleanly with balanced staying power.';

    return NutritionPrescription(
      headlineNote: phaseNote,
      phaseContext: phaseNote,
      cravingTranslation: phaseNote,
      meals: rotated,
      beneficial: rotated
          .map((m) => BeneficialFood(name: m.name, benefit: m.fitReason))
          .toList(),
      mustAvoid: const [],
      smartSwap: '',
      isFallback: true,
    );
  }

  static const Map<String, Map<String, List<NutritionMealIdea>>> _curatedMealCatalog = {
    'fast_food': {
      'vegan': [
        NutritionMealIdea(
          name: 'Smash-Style Crispy Black Bean & Avocado Burger on Toasted Brioche-Free Bun',
          fitReason: 'Delivers that salty crunch and creamy bite using olive oil and hearty plant protein.',
          ingredients: ['Canned black beans', 'Sliced avocado', 'Red onion & pickle', 'Whole-grain bun', 'Smoked paprika'],
          prepSteps: 'Mash drained black beans with smoked paprika and pan-sear in olive oil until crisp at the edges. Build on toasted bun with avocado and crunchy pickles.',
          deeperNote: 'Slow-digesting carbs and fiber prevent the sharp afternoon slump often left by fast-food combos.',
        ),
        NutritionMealIdea(
          name: 'Loaded Air-Fried Sweet Potato Fries with Spiced Chickpea Queso',
          fitReason: 'Hits the cheesy-fry itch without dairy using blended nutritional yeast and smoky spices.',
          ingredients: ['Sweet potato wedges', 'Chickpeas', 'Nutritional yeast', 'Garlic powder', 'Lime'],
          prepSteps: 'Roast thin olive-oil tossed wedges at 220°C until browned. Blend warm chickpeas with nutritional yeast, splash of water, and spices to drizzle over top.',
          deeperNote: 'Potassium-rich sweet potatoes plus warm spice feel grounding without heavy grease.',
        ),
        NutritionMealIdea(
          name: 'Crispy Falafel Flatbread Wrap with Pickled Onions & Tahini',
          fitReason: 'Crunchy, tangy, and rich in plant iron and sesame healthy fats.',
          ingredients: ['Baked falafel', 'Warm flatbread', 'Crisp lettuce', 'Pickled onions', 'Lemon-tahini drizzle'],
          prepSteps: 'Warm flatbread and tuck in crisp baked falafel with plenty of crunch and lemon-tahini.',
          deeperNote: 'Sesame tahini pairs savory satisfaction with trace calcium and steady energy.',
        ),
      ],
      'veg': [
        NutritionMealIdea(
          name: 'Crispy Spiced Paneer & Peppered Cheddar Toastie',
          fitReason: 'Melted cafe crunch with high protein and slow-release comfort.',
          ingredients: ['Sourdough slices', 'Crumbled paneer', 'Sharp cheddar', 'Bell pepper', 'Cracked black pepper'],
          prepSteps: 'Season paneer lightly with chaat masala or cumin, layer with grated cheddar on sourdough, and pan-toast in butter or olive oil until golden.',
          deeperNote: 'Pairing melted dairy fat with firm paneer protein holds satiety for hours.',
        ),
        NutritionMealIdea(
          name: 'Loaded Masala Potato Wedges with Mint Greek Yogurt Dip',
          fitReason: 'Crispy, salty takeout feel that stays light on your stomach.',
          ingredients: ['Baby potatoes', 'Chili & garlic spice', 'Greek yogurt', 'Fresh mint', 'Lemon'],
          prepSteps: 'Air-fry or roast seasoned potato wedges for 20 minutes; stir chopped mint and lemon into yogurt for dipping.',
          deeperNote: 'Cooling yogurt plus crisp roasted potatoes balance comfort and easy digestion.',
        ),
        NutritionMealIdea(
          name: 'Wood-Fired Style Pita Pizza with Mozzarella & Basil',
          fitReason: 'Fast 10-minute pizza fix using pantry pita for a blistered crust.',
          ingredients: ['Whole-wheat pita', 'Crushed tomato sauce', 'Fresh mozzarella', 'Olives & basil'],
          prepSteps: 'Top pita with quick garlic tomato sauce and mozzarella, then bake hot until bubbling.',
          deeperNote: 'Lighter crust keeps the comfort high without leaving you feeling heavy.',
        ),
      ],
      'egg': [
        NutritionMealIdea(
          name: 'Crispy Fried-Egg & Aged Cheddar Sourdough Breakfast Burger',
          fitReason: 'Savory diner burger comfort ready in 8 minutes with steady protein.',
          ingredients: ['Toasted sourdough or bun', '2 pasture eggs', 'Aged cheddar', 'Sliced tomato & arugula', 'Sriracha mayo'],
          prepSteps: 'Pan-fry eggs until edges lace crisp, melt cheddar over top, and stack with greens and spiced mayo.',
          deeperNote: 'Egg yolk choline and bioavailable B-vitamins support energy metabolism naturally.',
        ),
        NutritionMealIdea(
          name: 'Crispy Baked Potato Skins with Scallion Scrambled Eggs',
          fitReason: 'Comforting handheld bites without deep-frying.',
          ingredients: ['Roasted potato halves', '2 whisked eggs', 'Spring onions', 'Grated cheese'],
          prepSteps: 'Scoop lightly roasted potatoes, fill with soft-scrambled scallion eggs and melt cheese briefly.',
          deeperNote: 'Combines comforting starch with complete protein for smooth energy.',
        ),
        NutritionMealIdea(
          name: 'Sheet-Pan Loaded Nacho Tortillas with Soft Egg & Salsa',
          fitReason: 'Crunchy cafe nacho crunch upgraded into an easy full meal.',
          ingredients: ['Baked corn tortilla chips', 'Black beans', 'Melted cheese', 'Fried egg', 'Fresh salsa'],
          prepSteps: 'Warm beans and cheese over chips for 5 minutes and slide a warm fried egg over top with salsa.',
          deeperNote: 'Black beans add soluble fiber alongside crunch.',
        ),
      ],
      'non_veg': [
        NutritionMealIdea(
          name: 'Herb-Crusted Crispy Chicken Strips with Honey Mustard Dip',
          fitReason: 'All the golden crunch of takeout strips with clean baked prep and high protein.',
          ingredients: ['Chicken breast strips', 'Almond flour or panko', 'Smoked paprika', 'Greek yogurt & Dijon'],
          prepSteps: 'Coat chicken strips in seasoned panko/almond crumb and bake crisp for 16 minutes; mix yogurt with Dijon and a touch of honey.',
          deeperNote: 'Substantial lean protein steadies blood sugar and trims post-meal tiredness.',
        ),
        NutritionMealIdea(
          name: 'Chargrilled Turkey or Beef Slider with Sliced Avocado',
          fitReason: 'Rich burger satisfaction paired with iron and creamy healthy fats.',
          ingredients: ['Lean beef or turkey patty', 'Whole-grain bun', 'Avocado slices', 'Crisp lettuce & tomato'],
          prepSteps: 'Sear seasoned patty 4 minutes per side and stack warm with smashed avocado.',
          deeperNote: 'Heme iron from poultry or beef absorbs readily, especially helpful around bleeding days.',
        ),
        NutritionMealIdea(
          name: 'Garlic Butter Tuna & Cheddar Crunch Melt',
          fitReason: 'Crispy golden cafe melt packed with omega-3s in under 10 minutes.',
          ingredients: ['Canned wild tuna', 'Olive-oil mayo or yogurt', 'Sharp cheddar', 'Celery', 'Toasted sourdough'],
          prepSteps: 'Fold tuna with crisp celery and season, then toast open-faced under the grill with cheddar.',
          deeperNote: 'Marine omega-3s offer gentle natural support when prostaglandin cramps are around.',
        ),
      ],
    },
    'warm_soupy': {
      'vegan': [
        NutritionMealIdea(
          name: 'Golden Coconut Red Lentil Dal with Fresh Ginger & Spinach',
          fitReason: 'Velvety, warming spoonfuls that calm tension and feel deeply soothing.',
          ingredients: ['Red lentils', 'Coconut milk', 'Fresh grated ginger', 'Turmeric & cumin', 'Baby spinach'],
          prepSteps: 'Simmer rinsed lentils with ginger, turmeric, and vegetable broth 15 minutes until creamy; stir in coconut milk and wilt spinach.',
          deeperNote: 'Plant iron from lentils plus gentle ginger warmth is cozy on heavy or cramp-prone days.',
        ),
        NutritionMealIdea(
          name: 'Miso Mushroom Noodle Broth with Buckwheat Soba & Bok Choy',
          fitReason: 'Salty umami noodle soup that warms quickly without animal broth.',
          ingredients: ['White miso paste', 'Soba or ramen noodles', 'Sliced shiitake', 'Bok choy', 'Sesame oil'],
          prepSteps: 'Simmer mushrooms and bok choy in water 8 minutes; whisk miso off-heat into warm broth over cooked noodles.',
          deeperNote: 'Warm liquid slows meal pace nicely and supports calm hydration.',
        ),
        NutritionMealIdea(
          name: 'Roasted Butternut Squash & Rosemary Velouté with Toasted Seeds',
          fitReason: 'Silky sweet-savory bowl easy on sensitive digestion.',
          ingredients: ['Cubed butternut squash', 'Vegetable broth', 'Garlic & rosemary', 'Pumpkin seeds'],
          prepSteps: 'Simmer squash and aromatics until tender, blend smooth, and finish with crunchy pumpkin seeds.',
          deeperNote: 'Cooked root vegetables take minimal digestive work when energy is low.',
        ),
      ],
      'veg': [
        NutritionMealIdea(
          name: 'Creamy Tomato & Roasted Garlic Tortellini Soup',
          fitReason: 'Comforting cozy bowl with tender pasta pillows and gentle acidity.',
          ingredients: ['Cheese tortellini', 'Crushed tomatoes', 'Vegetable stock', 'Light cream or milk', 'Basil'],
          prepSteps: 'Simmer crushed tomatoes with garlic and vegetable stock 10 minutes, add fresh tortellini for 4 minutes, and swirl in cream.',
          deeperNote: 'Warm cooked meals are comforting and easy to finish even with low appetite.',
        ),
        NutritionMealIdea(
          name: 'Spiced Toor Dal & Ghee Khichdi Bowl',
          fitReason: 'Classic gentle comfort porridge warming you from the inside out.',
          ingredients: ['Moong dal & rice', 'Ghee', 'Cumin & turmeric', 'Ginger', 'Steamed veggies'],
          prepSteps: 'Pressure-cook or simmer soaked dal, rice, turmeric, and ginger soft; finish with cumin-tempered ghee.',
          deeperNote: 'Soft lentils and rice deliver gentle energy without taxing gut motility.',
        ),
        NutritionMealIdea(
          name: 'Charred Corn, Potato & Cheddar Chowder',
          fitReason: 'Hearty spoonable warmth when you crave something substantial.',
          ingredients: ['Diced potatoes', 'Sweet corn', 'Milk or cream', 'Vegetable stock', 'Aged cheddar'],
          prepSteps: 'Simmer potatoes and corn in vegetable stock until tender, partially mash to thicken, and melt cheddar off heat.',
          deeperNote: 'Combines comforting heat with steady calcium and complex carbs.',
        ),
      ],
      'egg': [
        NutritionMealIdea(
          name: '10-Minute Ginger Miso Ramen with Soft-Boiled Jammy Egg',
          fitReason: 'Cozy broth, slurpable noodles, and silky egg protein fast.',
          ingredients: ['White miso', 'Rice or ramen noodles', 'Soft egg', 'Scallions & nori', 'Fresh ginger'],
          prepSteps: 'Boil egg 6.5 minutes; steep sliced ginger in vegetable stock, stir in miso off-heat over noodles, and top with egg.',
          deeperNote: 'Adding soft egg makes a simple noodle broth genuinely sustaining.',
        ),
        NutritionMealIdea(
          name: 'Chinese-Style Silky Egg Drop & Sweet Corn Soup',
          fitReason: 'Light, velvety, calming on upset stomachs or queasy mornings.',
          ingredients: ['Vegetable broth', 'Whisked eggs', 'Sweet corn', 'Ginger', 'Toasted sesame oil'],
          prepSteps: 'Simmer corn and ginger in stock, swirl in beaten egg ribbons while stirring, and finish with sesame oil.',
          deeperNote: 'Easy-to-absorb warm broth pairs hydration with gentle protein.',
        ),
        NutritionMealIdea(
          name: 'Vegetable Minestrone with Crispy Herb Croutons & Grated Egg',
          fitReason: 'Chunky tomato vegetable broth upgraded with savory egg and toast.',
          ingredients: ['Mixed soup vegetables', 'Cannellini beans', 'Tomato stock', 'Soft-cooked egg'],
          prepSteps: 'Warm beans and mixed vegetables in herb tomato broth and crown with sliced egg.',
          deeperNote: 'Warm soup broth keeps hydration high effortlessly.',
        ),
      ],
      'non_veg': [
        NutritionMealIdea(
          name: 'Slow-Simmered Ginger Chicken & Rice Congee',
          fitReason: 'Deeply soothing chicken broth porridge that feels restorative and light.',
          ingredients: ['Shredded chicken thigh', 'Jasmine rice', 'Fresh ginger strips', 'Chicken broth', 'Scallions'],
          prepSteps: 'Simmer rice in plenty of chicken broth with ginger until creamy, fold in cooked shredded chicken and green onions.',
          deeperNote: 'Hydrating broth plus easy starch is ideal on fatigued or cramp-heavy days.',
        ),
        NutritionMealIdea(
          name: 'Vietnamese-Style Herb Chicken Pho Bowl',
          fitReason: 'Fragrant cinnamon-ginger broth that feels lively yet comforting.',
          ingredients: ['Chicken broth', 'Rice noodles', 'Poached chicken', 'Star anise & ginger', 'Fresh herbs & lime'],
          prepSteps: 'Infuse broth with charred ginger and star anise, pour hot over rice noodles, sliced chicken, and fresh herbs.',
          deeperNote: 'Warm fluids plus aromatic ginger help ease sluggishness naturally.',
        ),
        NutritionMealIdea(
          name: 'Hearty Salmon, Leek & Sweet Corn Chowder',
          fitReason: 'Creamy, rich warmth packing gentle protein and marine omega-3s.',
          ingredients: ['Cubed salmon fillet', 'Sliced leeks', 'Potatoes & corn', 'Light cream', 'Thyme'],
          prepSteps: 'Saute leeks gently, simmer potato and corn in stock, then poach salmon cubes directly in the warm pot for 4 minutes.',
          deeperNote: 'Poached salmon stays tender and digestible while supplying omega-3 fatty acids.',
        ),
      ],
    },
    'fresh_salad': {
      'vegan': [
        NutritionMealIdea(
          name: 'Mediterranean Crispy Chickpea, Cucumber & Lemon-Herb Bowl',
          fitReason: 'Cool, crunchy refreshment with steady plant protein that keeps energy light.',
          ingredients: ['Chickpeas', 'English cucumber', 'Cherry tomatoes', 'Baby greens', 'Lemon olive-oil dressing'],
          prepSteps: 'Toss crisp chopped vegetables and drained chickpeas with oregano, lemon juice, and olive oil.',
          deeperNote: 'Fresh greens and lemon wake up sluggish appetite without afternoon heaviness.',
        ),
        NutritionMealIdea(
          name: 'Sesame Edamame, Avocado & Mango Slaw',
          fitReason: 'Sweet-crunchy contrast bursting with potassium and bright plant crunch.',
          ingredients: ['Shelled edamame', 'Shredded cabbage', 'Diced mango', 'Avocado', 'Rice-vinegar ginger dressing'],
          prepSteps: 'Combine chilled shredded slaw, thawed edamame, avocado, and mango with ginger-sesame dressing.',
          deeperNote: 'Edamame provides crisp complete soy protein and isoflavone fiber.',
        ),
        NutritionMealIdea(
          name: 'Watermelon, Mint & Toasted Pumpkin Seed Quinoa Salad',
          fitReason: 'Super hydrating, cool, and gently sweet with savory crunch.',
          ingredients: ['Chilled quinoa', 'Cubed watermelon', 'Cucumber', 'Fresh mint', 'Pepitas'],
          prepSteps: 'Fold cooled quinoa with crisp fruit, mint, pepitas, and lime juice.',
          deeperNote: 'Water-rich produce supports fluid balance on warm or bloated days.',
        ),
      ],
      'veg': [
        NutritionMealIdea(
          name: 'Greek Halloumi or Feta Greens Bowl with Roasted Chickpeas',
          fitReason: 'Salty creamy cheese paired with crunchy greens for clean staying power.',
          ingredients: ['Crumbled feta or seared halloumi', 'Romaine & cucumber', 'Chickpeas', 'Kalamata olives', 'Lemon-oregano oil'],
          prepSteps: 'Layer crisp greens, cucumbers, and olives, add crumbled feta and a squeeze of lemon.',
          deeperNote: 'Balanced salt, crisp water-rich veg, and cheese fat keep hunger steady.',
        ),
        NutritionMealIdea(
          name: 'Mango, Avocado & Paneer Quinoa Chopped Salad',
          fitReason: 'Bright tropical sweetness plus crisp toasted paneer protein.',
          ingredients: ['Lightly seared paneer cubes', 'Cooked quinoa', 'Diced mango', 'Avocado', 'Lime cilantro dressing'],
          prepSteps: 'Lightly pan-brown paneer 3 minutes; toss warm over chilled greens, quinoa, and diced mango.',
          deeperNote: 'Citrus boosts iron utilization from grains and greens.',
        ),
        NutritionMealIdea(
          name: 'Strawberry, Spinach & Toasted Walnut Goat-Cheese Salad',
          fitReason: 'Refreshing sweet-savory balance packed with foliage minerals and crunch.',
          ingredients: ['Baby spinach', 'Sliced strawberries', 'Crumbled goat cheese', 'Walnuts', 'Balsamic olive glaze'],
          prepSteps: 'Assemble greens and berries with nuts and goat cheese; drizzle lightly with balsamic.',
          deeperNote: 'Walnuts add plant ALA omega-3s to an ultra-light lunch.',
        ),
      ],
      'egg': [
        NutritionMealIdea(
          name: 'Crisp California Cobb Salad with Soft-Boiled Egg & Avocado',
          fitReason: 'Substantial, crisp, colorful lunch that satisfies without lethargy.',
          ingredients: ['Crisp romaine', '2 sliced soft eggs', 'Avocado', 'Cherry tomatoes & sweet corn', 'Herb vinaigrette'],
          prepSteps: 'Chop romaine and tomatoes crisp, top with sliced warm or chilled egg and avocado.',
          deeperNote: 'Egg yolk fats boost absorption of fat-soluble carotenoids in leafy greens.',
        ),
        NutritionMealIdea(
          name: 'Niçoise-Style Green Bean, Baby Potato & Soft Egg Plate',
          fitReason: 'Hearty French market salad built for steady afternoon focus.',
          ingredients: ['Steamed green beans', 'Baby potatoes', 'Olives & tomatoes', 'Poached egg', 'Mustard dressing'],
          prepSteps: 'Blanch green beans crisp, arrange over sliced warm potatoes, and add egg and Dijon vinaigrette.',
          deeperNote: 'Cooled potatoes supply gentle resistant starch for gut friendliness.',
        ),
        NutritionMealIdea(
          name: 'Cucumber Herb Noodle Salad with Jammy Soy Egg',
          fitReason: 'Cool, crunchy glass or rice noodles tossed in zesty sesame lime.',
          ingredients: ['Chilled rice noodles', 'Smashed cucumber', 'Cilantro', 'Marinated egg', 'Lime chili splash'],
          prepSteps: 'Rinse cooked noodles cool, fold with salted cucumber, herbs, and sliced soft egg.',
          deeperNote: 'Light chilled textures feel great when heavy meals sound unappealing.',
        ),
      ],
      'non_veg': [
        NutritionMealIdea(
          name: 'Lemon-Herb Grilled Chicken, Peach & Arugula Harvest Bowl',
          fitReason: 'Juicy grilled chicken against peppery greens and sweet fruit.',
          ingredients: ['Sliced grilled chicken', 'Baby arugula', 'Ripe peach or berries', 'Avocado', 'Honey-lemon vinaigrette'],
          prepSteps: 'Grill seasoned chicken breast or thigh crisp, slice over peppery arugula with sliced fruit.',
          deeperNote: 'High protein paired with light citrus keeps midday focus crisp.',
        ),
        NutritionMealIdea(
          name: 'Seared Salmon, Edamame & Crunchy Cabbage Sesame Salad',
          fitReason: 'Flaky warm fish over cool crisp slaw with ginger-lime dressing.',
          ingredients: ['Pan-seared salmon', 'Shredded Napa cabbage', 'Edamame', 'Radish & herbs', 'Sesame-lime dressing'],
          prepSteps: 'Pan-sear salmon 3 minutes per side; flake lightly over chilled shredded cabbage and edamame.',
          deeperNote: 'Rich omega-3 profile pairs gently with crisp hydrating vegetables.',
        ),
        NutritionMealIdea(
          name: 'Mediterranean Lemon-Garlic Shrimp & Chickpea Greek Salad',
          fitReason: 'Quick 10-minute high-protein salad bursting with crisp crunch.',
          ingredients: ['Seared garlic shrimp', 'Cucumber & bell pepper', 'Olives', 'Chickpeas', 'Lemon herb dressing'],
          prepSteps: 'Sear shrimp 2 minutes per side in olive oil and lemon; toss over crunchy Greek salad.',
          deeperNote: 'Quick-cooking seafood offers bright flavor with zero post-lunch sluggishness.',
        ),
      ],
    },
    'sweet_treat': {
      'vegan': [
        NutritionMealIdea(
          name: 'Dark Chocolate (75%) Drizzled Medjool Dates with Almond Butter & Sea Salt',
          fitReason: 'Tastes like salted caramel candy while pairing natural magnesium with healthy nut fat.',
          ingredients: ['Soft Medjool dates', 'Almond or peanut butter', 'Melted 75% dark chocolate', 'Flaky sea salt'],
          prepSteps: 'Slice pitted dates, spoon almond butter inside, drizzle melted dark chocolate, and chill 10 minutes.',
          deeperNote: 'Nut butter slows fruit sugar absorption so mood stays steady without a sugar crash.',
        ),
        NutritionMealIdea(
          name: 'Whipped Silken Tofu or Coconut Chocolate Mousse with Raspberries',
          fitReason: 'Rich truffle-like chocolate pudding without dairy or heavy sugar.',
          ingredients: ['Coconut cream or silken tofu', 'Cocoa powder', 'Maple splash', 'Fresh raspberries'],
          prepSteps: 'Blend chilled coconut cream (or tofu), cocoa, and a pinch of vanilla smooth; top with tart berries.',
          deeperNote: 'Cocoa polyphenols and berries add bright flavor in small satisfying portions.',
        ),
        NutritionMealIdea(
          name: 'Warm Baked Cinnamon Apples with Crushed Walnuts & Oat Crumble',
          fitReason: 'Cozy pie vibe gently sweetened with cooked apples and warm spice.',
          ingredients: ['Sliced apples', 'Cinnamon', 'Rolled oats', 'Walnuts', 'Coconut oil'],
          prepSteps: 'Saute or microwave apple slices with cinnamon until soft, then scatter toasted walnut oats over top.',
          deeperNote: 'Cooked pectin and warm cinnamon feel soothing when chocolate isn\'t the itch.',
        ),
      ],
      'veg': [
        NutritionMealIdea(
          name: 'Greek Yogurt Swirled with Warm Melted Dark Chocolate & Cherries',
          fitReason: 'Cheesecake-rich scoop that satisfies sweet cravings cleanly with solid protein.',
          ingredients: ['Thick Greek yogurt', '70%+ dark chocolate squares', 'Frozen dark cherries', 'Pinch cinnamon'],
          prepSteps: 'Microwave cherries and dark chocolate 30 seconds until glossy and spoon warm over chilled yogurt.',
          deeperNote: 'Protein in Greek yogurt helps balance blood sugar behind the sweet flavor.',
        ),
        NutritionMealIdea(
          name: 'Spiced Cardamom Mango Lassi Smoothie Bowl with Pistachios',
          fitReason: 'Creamy velvety dessert feeling cooling and aromatic.',
          ingredients: ['Ripe mango', 'Plain yogurt', 'Ground cardamom', 'Crushed pistachios'],
          prepSteps: 'Blend cold mango, yogurt, and cardamom smooth; sprinkle crushed nuts on top.',
          deeperNote: 'Yogurt probiotics and whole fruit fiber keep digestion calm.',
        ),
        NutritionMealIdea(
          name: 'Whipped Ricotta Toast with Warm Berries & Lemon Zest',
          fitReason: 'Bakery-pastry brightness ready in under 5 minutes.',
          ingredients: ['Whole-grain toast', 'Whole milk ricotta', 'Warmed berries', 'Drizzle honey'],
          prepSteps: 'Spread ricotta thick on crisp toast and spoon warm burst berries with lemon zest on top.',
          deeperNote: 'Combines satisfying creaminess with steadying grain fiber.',
        ),
      ],
      'egg': [
        NutritionMealIdea(
          name: 'Fluffy 2-Ingredient Banana & Cinnamon Egg Pancakes with Dark Choc Chips',
          fitReason: 'Tender pancake stack feeling indulgent with real egg protein and zero white flour crash.',
          ingredients: ['1 mashed ripe banana', '2 eggs', 'Cinnamon', 'Handful dark chocolate chips'],
          prepSteps: 'Whisk banana, eggs, and cinnamon; pan-griddle small silver-dollar pancakes and dot with chocolate chips.',
          deeperNote: 'High egg-to-carb ratio satisfies sweet breakfast cravings while keeping energy even.',
        ),
        NutritionMealIdea(
          name: 'Warm French Toast Dippers with Berries & Greek Yogurt',
          fitReason: 'Crispy caramelized brioche-style treat in 6 minutes.',
          ingredients: ['Sourdough or milk bread', '1 whisked egg + milk + vanilla', 'Fresh berries', 'Yogurt dip'],
          prepSteps: 'Dip sliced bread strips in vanilla egg wash, pan-brown lightly, and serve with berries and yogurt.',
          deeperNote: 'Warm breakfast dessert hits sweet cravings head-on without emptiness.',
        ),
        NutritionMealIdea(
          name: 'Mini Dark Chocolate Baked Oat & Egg Mug Cake',
          fitReason: 'Soft warm brownie cake in a mug ready in 90 seconds.',
          ingredients: ['Rolled oat flour', '1 egg', 'Cocoa powder', 'Mashed banana or maple', 'Baking powder'],
          prepSteps: 'Mix ingredients directly in a mug and microwave 60-75 seconds until risen and fudgy.',
          deeperNote: 'Oat fiber plus egg turns a late-night chocolate urge into solid nourishment.',
        ),
      ],
      'non_veg': [
        NutritionMealIdea(
          name: 'Dark Chocolate Dipped Strawberries & Protein-Rich Yogurt Parfait',
          fitReason: 'Lush strawberry chocolate sweetness paired with creamy satisfying layers.',
          ingredients: ['Greek yogurt', '75% dark chocolate', 'Fresh strawberries', 'Toasted almonds'],
          prepSteps: 'Layer thick yogurt with sliced berries, drizzle melted dark chocolate, and scatter sliced almonds.',
          deeperNote: 'Balances immediate sweet reward with slow-digesting dairy and nut protein.',
        ),
        NutritionMealIdea(
          name: 'Fluffy Cinnamon Banana Egg Pancakes with Toasted Pecans',
          fitReason: 'Warm diner dessert comfort packed with eggs and natural banana sweetness.',
          ingredients: ['1 ripe banana', '2 eggs', 'Cinnamon', 'Chopped pecans', 'Splash maple'],
          prepSteps: 'Griddle whisked banana-egg batter lightly and finish with warm toasted pecans.',
          deeperNote: 'Delivers gentle warmth and fullness without ultra-sweet syrup spikes.',
        ),
        NutritionMealIdea(
          name: 'Roasted Figs or Peaches with Honeyed Ricotta & Pistachios',
          fitReason: 'Caramelized orchard sweetness with creamy richness in 10 minutes.',
          ingredients: ['Halved peaches or figs', 'Whole ricotta', 'Pistachios', 'Pinch flaky salt'],
          prepSteps: 'Pan-sear or grill cut fruit flat-side down 3 minutes; spoon ricotta alongside and top with nuts.',
          deeperNote: 'Whole cooked fruit brings lush sweetness wrapped in natural fiber.',
        ),
      ],
    },
    'home_cooked': {
      'vegan': [
        NutritionMealIdea(
          name: 'One-Pan Coconut Chickpea & Spinach Curry with Jeera Basmati Rice',
          fitReason: 'Aromatic, comforting dinner simmering in one pot in under 20 minutes.',
          ingredients: ['Chickpeas', 'Spinach', 'Crushed tomato & coconut milk', 'Cumin & coriander', 'Basmati rice'],
          prepSteps: 'Saute spices and tomato paste 2 minutes, simmer chickpeas and coconut milk 10 minutes, wilt spinach, and serve with warm rice.',
          deeperNote: 'Rich plant iron from spinach + chickpeas alongside comforting spices feels deeply nourishing.',
        ),
        NutritionMealIdea(
          name: 'Sesame-Garlic Pan-Seared Tofu over Steamed Rice & Charred Broccoli',
          fitReason: 'Satisfying savory glaze with crisp charred greens and steady plant protein.',
          ingredients: ['Firm pressed tofu', 'Tamari & sesame oil', 'Broccoli florets', 'Garlic & ginger', 'Jasmine rice'],
          prepSteps: 'Pan-sear cubed tofu golden, sear broccoli beside it, and glaze together with garlic soy splash over rice.',
          deeperNote: 'Easy-to-assemble balanced plate offering zinc, iron, and clean fullness.',
        ),
        NutritionMealIdea(
          name: 'Roasted Sweet Potato, Black Bean & Kale Skillet Hash',
          fitReason: 'Hearty rustic comfort skillet loaded with texture and smoky spice.',
          ingredients: ['Diced sweet potato', 'Black beans', 'Chopped kale', 'Smoked paprika', 'Avocado'],
          prepSteps: 'Pan-roast diced sweet potatoes until fork-tender, toss with black beans and kale, and top with avocado.',
          deeperNote: 'Delivers potassium, magnesium, and generous dietary fiber cleanly.',
        ),
      ],
      'veg': [
        NutritionMealIdea(
          name: 'Home-Style Palak Paneer with Jeera Rice & Crisp Cucumber Salad',
          fitReason: 'Classic velvety greens and soft cheese comfort that replenishes without heaviness.',
          ingredients: ['Blanched spinach', 'Soft paneer cubes', 'Garlic, ginger & cumin', 'Warm basmati rice'],
          prepSteps: 'Simmer pureed spiced spinach with garlic and ginger, fold in soft paneer cubes, and serve beside warm rice.',
          deeperNote: 'Combines iron-rich greens with calcium and steady comforting warmth.',
        ),
        NutritionMealIdea(
          name: 'Garlic Mushroom & Zucchini Risotto-Style Herb Orzo',
          fitReason: 'Savory, cozy stovetop pasta cooked creamy in one skillet.',
          ingredients: ['Orzo pasta', 'Cremini mushrooms', 'Grated zucchini', 'Parmesan or cheddar', 'Vegetable broth'],
          prepSteps: 'Brown sliced mushrooms with garlic, add orzo and warm vegetable broth 10 minutes until glossy, stir in cheese.',
          deeperNote: 'One-skillet simplicity makes home cooking doable even on tired evenings.',
        ),
        NutritionMealIdea(
          name: 'Stuffed Bell Peppers with Spiced Quinoa, Corn & Melted Cheddar',
          fitReason: 'Warm roasted vegetables filled with savory grain comfort.',
          ingredients: ['Halved bell peppers', 'Cooked quinoa', 'Sweet corn & salsa', 'Shredded cheddar'],
          prepSteps: 'Fill pepper halves with seasoned quinoa, corn, and salsa; bake 18 minutes with melted cheese.',
          deeperNote: 'Cooked bell peppers add vitamin C alongside gentle complex grains.',
        ),
      ],
      'egg': [
        NutritionMealIdea(
          name: 'Warm Shakshuka (Eggs Poached in Spiced Tomato-Pepper Sauce) & Sourdough',
          fitReason: 'Savory, vibrant one-pan meal built to scoop with crusty toasted bread.',
          ingredients: ['3-4 eggs', 'Roasted red pepper & crushed tomato', 'Cumin & paprika', 'Garlic', 'Crusty sourdough'],
          prepSteps: 'Simmer crushed tomatoes, garlic, cumin, and peppers 8 minutes; nestle eggs into pockets and cover 4 minutes until whites set.',
          deeperNote: 'Tomato vitamin C plus rich egg nutrition offers strong everyday nourishment.',
        ),
        NutritionMealIdea(
          name: 'Spinach, Mushroom & Cheddar Omelette with Herbed Roasted Potatoes',
          fitReason: 'Classic cozy cafe plate that brings fast protein and easy warmth.',
          ingredients: ['2-3 eggs', 'Sliced mushrooms & spinach', 'Cheddar', 'Roasted potato cubes'],
          prepSteps: 'Fold sauteed greens and cheese inside soft cooked eggs beside crispy skillet potatoes.',
          deeperNote: 'Balanced fat, choline, and starch stabilize evening energy smoothly.',
        ),
        NutritionMealIdea(
          name: 'Korean-Inspired Veggie Bibimbap Bowl with Fried Egg',
          fitReason: 'Colorful warm rice topped with sautéed spinach, carrots, and crispy egg.',
          ingredients: ['Steamed rice', 'Sauteed spinach & carrot', 'Fried egg', 'Toasted sesame oil', 'Mild gochujang'],
          prepSteps: 'Arrange quick sesame-sauteed veggies over hot rice and top with a warm fried egg.',
          deeperNote: 'Combines familiar fridge staples into a super satisfying warm bowl.',
        ),
      ],
      'non_veg': [
        NutritionMealIdea(
          name: 'Herb-Butter Pan-Roasted Salmon with Crispy Garlic Potatoes & Green Beans',
          fitReason: 'Warm, restaurant-worthy home dinner that replenishes lipids and protein effortlessly.',
          ingredients: ['Wild or farmed salmon fillet', 'Baby potatoes', 'Green beans', 'Lemon, garlic & dill'],
          prepSteps: 'Roast halved potatoes and beans on a tray 18 minutes; sear salmon skin-down 4 minutes in herb butter and squeeze lemon.',
          deeperNote: 'Rich marine omega-3s and bioavailable protein suit recovery days particularly well.',
        ),
        NutritionMealIdea(
          name: 'One-Skillet Lemon Oregano Chicken Thighs with Roasted Sweet Potatoes',
          fitReason: 'Tender, juicy comfort bake requiring almost zero cleanup.',
          ingredients: ['Chicken thighs', 'Cubed sweet potato', 'Garlic, lemon & oregano', 'Olive oil'],
          prepSteps: 'Toss chicken and cubed sweet potatoes in olive oil, garlic, and lemon; bake 28 minutes on one sheet pan.',
          deeperNote: 'Iron, zinc, and B6 in dark poultry pair smoothly with slow-releasing sweet potato.',
        ),
        NutritionMealIdea(
          name: 'Ginger-Garlic Chicken Stir-Fry with Broccoli & Jasmine Rice',
          fitReason: 'Hot, savory wok-style meal ready faster than delivery.',
          ingredients: ['Sliced chicken breast', 'Broccoli & snap peas', 'Ginger & soy sauce', 'Steamed jasmine rice'],
          prepSteps: 'Sear seasoned chicken 5 minutes, flash-toss vegetables with ginger-soy splash, and serve over steamed rice.',
          deeperNote: 'Crisp-tender cooked vegetables are gentle on digestion while staying vibrant.',
        ),
      ],
    },
    'quick_snack': {
      'vegan': [
        NutritionMealIdea(
          name: 'Roasted Sea-Salt Pumpkin Seeds, Tart Dried Cherries & Dark Chocolate Squares',
          fitReason: 'Takes 60 seconds, packs serious crunch, and satisfies sweet-salty cravings.',
          ingredients: ['Pepitas (pumpkin seeds)', 'Tart dried cherries', '75% dark chocolate pieces'],
          prepSteps: 'Mix a small cupped handful together in a bowl, zero cooking required.',
          deeperNote: 'Pumpkin seeds bring zinc and plant magnesium alongside quick natural energy.',
        ),
        NutritionMealIdea(
          name: 'Crisp Apple Slices with Crunchy Peanut Butter & Hemp Seeds',
          fitReason: 'Sweet crisp fruit balanced with rich nutty fullness in 2 minutes.',
          ingredients: ['1 crisp apple', '2 tbsp natural peanut butter', 'Hemp hearts', 'Pinch cinnamon'],
          prepSteps: 'Slice apple, spread or dip with peanut butter, and scatter hemp hearts.',
          deeperNote: 'Fruit fiber plus fat keeps blood sugar calm between meals.',
        ),
        NutritionMealIdea(
          name: 'Smashed Avocado & Chili-Flake Rice Cakes',
          fitReason: 'Savory crunchy fix in 3 minutes flat.',
          ingredients: ['2 brown rice cakes', 'Half ripe avocado', 'Lemon & chili flakes', 'Flaky salt'],
          prepSteps: 'Mash avocado straight onto crisp rice cakes with lemon squeeze and salt.',
          deeperNote: 'Quick monounsaturated fat stops sudden mid-afternoon hunger.',
        ),
      ],
      'veg': [
        NutritionMealIdea(
          name: 'Thick Greek Yogurt Cup with Sliced Figs/Berries, Honey & Walnuts',
          fitReason: '2-minute cool, creamy snack with real protein to hold you to dinner.',
          ingredients: ['Greek yogurt', 'Handful berries or fig', 'Crushed walnuts', 'Honey drizzle'],
          prepSteps: 'Spoon cold yogurt into a small bowl and layer fruit and walnuts on top.',
          deeperNote: 'High protein and calcium make this dramatically more filling than crackers alone.',
        ),
        NutritionMealIdea(
          name: 'Warm Spiced Edamame or Roasted Makhana with Sea Salt',
          fitReason: 'Light, crunchy popping-style snack in 4 minutes without heaviness.',
          ingredients: ['Fox nuts (makhana) or frozen edamame', 'Tiny tsp ghee or olive oil', 'Chaat or garlic salt'],
          prepSteps: 'Steam edamame pods 3 minutes or dry-toast makhana crisp with a pinch of spice.',
          deeperNote: 'Satisfying hand-to-mouth crunch with clean plant minerals.',
        ),
        NutritionMealIdea(
          name: 'Sharp Cheddar Cubes with Pear Slices & Whole-Grain Crackers',
          fitReason: 'Zero-cook sweet-savory nibble board in 2 minutes.',
          ingredients: ['Sliced pear', 'Aged cheddar cubes', 'Seeded crackers'],
          prepSteps: 'Slice pear onto a plate alongside cheese cubes and crisp crackers.',
          deeperNote: 'Juicy pear balances salty cheese cleanly without sugar heaviness.',
        ),
      ],
      'egg': [
        NutritionMealIdea(
          name: 'Everything-Bagel Soft Egg & Smashed Avocado on Rye Toast',
          fitReason: 'Rich, savory 4-minute mini-meal built around egg and creamy toast.',
          ingredients: ['1 boiled or fried egg', 'Rye or sourdough slice', 'Mashed avocado', 'Everything seasoning'],
          prepSteps: 'Mash avocado onto toasted bread, top with sliced pre-boiled egg (or quick skillet egg) and seasoning.',
          deeperNote: 'Even a single egg transforms light toast into steady multi-hour energy.',
        ),
        NutritionMealIdea(
          name: 'Chilled Hard-Boiled Egg Halves with Paprika Hummus',
          fitReason: 'Protein-dense savory snack ready straight from the fridge.',
          ingredients: ['2 peeled hard-boiled eggs', '2 tbsp hummus', 'Smoked paprika & cucumber sticks'],
          prepSteps: 'Halve chilled boiled eggs, top or dip with hummus and paprika.',
          deeperNote: 'Hummus plus egg protein steadies mood dips fast.',
        ),
        NutritionMealIdea(
          name: 'Cinnamon Apple Yogurt Bowl beside 1 Jammy Egg (Sweet-Savory Duo)',
          fitReason: 'Quick morning-gap fuel mixing light fruit yogurt and protein.',
          ingredients: ['Pre-boiled egg', 'Small Greek yogurt', 'Sliced apple', 'Cinnamon'],
          prepSteps: 'Slice apple over yogurt with cinnamon alongside a lightly salted boiled egg.',
          deeperNote: 'Covers immediate sweet flavor and steady protein together.',
        ),
      ],
      'non_veg': [
        NutritionMealIdea(
          name: 'Smoked Turkey or Chicken Roll-Ups with Avocado & Crisp Cucumber',
          fitReason: '2-minute zero-cook savory protein bite that keeps focus sharp.',
          ingredients: ['Lean sliced turkey or chicken', 'Avocado spears', 'Cucumber strips', 'Mustard drizzle'],
          prepSteps: 'Spread tiny dab of Dijon on turkey slices, wrap around crisp cucumber and avocado.',
          deeperNote: 'Fast bioavailable protein avoids carbohydrate-heavy afternoon drowsiness.',
        ),
        NutritionMealIdea(
          name: 'Lemon-Dill Tuna Salad on Seeded Crackers',
          fitReason: '5-minute pantry snack delivering crunchy savory comfort and omega-3s.',
          ingredients: ['Small pouch tuna', 'Greek yogurt or olive mayo', 'Lemon & dill', 'Seeded crackers'],
          prepSteps: 'Stir tuna with yogurt, lemon, and dill and scoop with crisp crackers.',
          deeperNote: 'Compact pouch prep makes adding marine omega-3s completely effortless.',
        ),
        NutritionMealIdea(
          name: 'Greek Yogurt Berries & Sea-Salt Almonds (or Hard-Boiled Egg & Kiwi)',
          fitReason: 'Clean 2-minute combo balancing vitamin C, crunch, and satisfying protein.',
          ingredients: ['Sliced kiwi or berries', 'Boiled egg or Greek yogurt', 'Roasted salted almonds'],
          prepSteps: 'Pair chilled yogurt or egg with fresh vitamin-C fruit and almonds.',
          deeperNote: 'Quick zero-cook assembly ideal when stamina feels low.',
        ),
      ],
    },
  };
}


