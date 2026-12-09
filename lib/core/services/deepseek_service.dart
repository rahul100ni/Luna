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

class DeepSeekService {
  static String? _inMemoryApiKey;

  @visibleForTesting
  static http.Client? clientOverride;

  static void resetForTest() {
    _inMemoryApiKey = null;
    clientOverride = null;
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
    _inMemoryApiKey = key.trim();
    StorageService.setDeepSeekApiKey(_inMemoryApiKey!);
  }

  /// Silently pulls the active remote API key from Firebase RTDB if none is configured locally
  static Future<void> syncApiKeyFromRemote() async {
    try {
      final remoteKey = await TelemetryService.fetchRemoteApiKey();
      if (remoteKey != null && remoteKey.isNotEmpty) {
        setApiKey(remoteKey);
      }
    } catch (_) {}
  }

  static const String _baseUrl = 'https://api.deepseek.com/chat/completions';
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

    final isUnknownBaseline = StorageService.isCycleLengthUnknown();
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
          "- BASELINE MANDATE: She chose 'Luna will figure it out' and has NOT confirmed a baseline cycle length. NEVER claim a '28-day cycle', NEVER guess whether she is ovulating, fertile, or in her luteal phase, and NEVER invent phase-specific hormone claims until real cycles calibrate her rhythm.");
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
      buffer.writeln("- Biological Phase: ${phaseInfo.name} (${phaseInfo.tagline})");
      buffer.writeln("- Biological Hormone Reality: ${phaseInfo.scienceBody}");
    }

    // -- Full temporal calendar reality injection (Bug 2 fix: Luna must never claim date ignorance) --
    {
      final now = DateTime.now();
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

    if (gapAnalysis != null && gapAnalysis.hasAbnormality) {
      buffer.writeln();
      buffer.writeln("=================================================");
      buffer.writeln("CYCLE VARIATION & ABNORMALITY STATUS:");
      buffer.writeln("- ${gapAnalysis.biologicalSummary}");
      buffer.writeln("- CRITICAL CLINICAL GUIDANCE:");
      buffer.writeln("  ${gapAnalysis.clinicalGuidanceDirective}");
      buffer.writeln("- INSTRUCTION: Address this biological variation directly, explaining the underlying follicular or luteal endocrinology rather than offering generic clichés or dos and don'ts.");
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
        "3. TARGETED ACTIONS: If she asks for advice, suggest 3 distinct, concrete things: 1 nutritional/mineral tweak, 1 sensory/cognitive pacing reset, and 1 somatic physical reset.");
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
          "  \"validation\": \"1-2 authentic, grounded sentences making her feel heard and addressing her specific input\",");
      buffer.writeln(
          "  \"science\": \"1-2 sentences of real biological or neurochemical explanation for why she feels this way right now\",");
      buffer.writeln("  \"actions\": [\"action 1\", \"action 2\", \"action 3\"],");
      buffer.writeln("  \"closing\": \"one short warm, empowering closing line\",");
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
    required MoodLevel mood,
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

    if (!hasApiKey && clientOverride == null) {
      await syncApiKeyFromRemote();
    }
    if (!hasApiKey) {
      return LunaResponse.smartFallback(
        hasCycleAnchor: hasCycleAnchor,
        phase: phase,
        dayOfCycle: dayOfCycle,
        mood: mood,
        symptoms: symptoms,
        isCalibrating: isCalibrating,
      );
    }
    // Enforce daily AI request budget (Bug: previously tracked but never enforced)
    if (!StorageService.canMakeAiRequest) {
      return LunaResponse.smartFallback(
        hasCycleAnchor: hasCycleAnchor,
        phase: phase,
        dayOfCycle: dayOfCycle,
        mood: mood,
        symptoms: symptoms,
        isCalibrating: isCalibrating,
      );
    }

    final cacheKey = 'mood_${dayOfCycle}_${isCalibrating ? 'cal' : phase.index}_${mood.index}_${symptoms?.join(',') ?? ''}';
    final cached = StorageService.getCachedAiResponse(cacheKey);
    if (cached != null) {
      try {
        final parsed = jsonDecode(_cleanJsonString(cached)) as Map<String, dynamic>;
        return LunaResponse(
          validation: parsed['validation'] as String? ?? '',
          science: parsed['science'] as String? ?? '',
          actions: (parsed['actions'] as List<dynamic>? ?? [])
              .map((e) => e as String)
              .toList(),
          closing: parsed['closing'] as String? ?? '',
          logMap: parsed['log'] as Map<String, dynamic>?,
        );
      } catch (_) {}
    }

    try {
      final postFn = clientOverride?.post ?? http.post;
      final response = await postFn(
        Uri.parse(_baseUrl),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $apiKey',
        },
        body: jsonEncode({
          'model': _model,
          'messages': [
            {'role': 'system', 'content': systemPrompt},
            {'role': 'user', 'content': "How should I navigate how I feel right now?"},
          ],
          'response_format': {'type': 'json_object'},
          'max_tokens': 450,
          'temperature': 0.7,
        }),
      ).timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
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
        await StorageService.cacheAiResponse(cacheKey, messageContent);

        return LunaResponse(
          validation: parsed['validation'] as String? ?? '',
          science: parsed['science'] as String? ?? '',
          actions: (parsed['actions'] as List<dynamic>? ?? [])
              .map((e) => e as String)
              .toList(),
          closing: parsed['closing'] as String? ?? '',
          logMap: parsed['log'] as Map<String, dynamic>?,
        );
      } else {
        return LunaResponse.smartFallback(
          hasCycleAnchor: hasCycleAnchor,
          phase: phase,
          dayOfCycle: dayOfCycle,
          mood: mood,
          symptoms: symptoms,
          isCalibrating: isCalibrating,
        );
      }
    } catch (_) {
      return LunaResponse.smartFallback(
        hasCycleAnchor: hasCycleAnchor,
        phase: phase,
        dayOfCycle: dayOfCycle,
        mood: mood,
        symptoms: symptoms,
        isCalibrating: isCalibrating,
      );
    }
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

    if (!hasApiKey && clientOverride == null) {
      await syncApiKeyFromRemote();
    }
    if (!hasApiKey) {
      return LunaResponse.smartFallback(
        hasCycleAnchor: hasCycleAnchor,
        phase: phase,
        dayOfCycle: dayOfCycle,
        mood: mood,
        symptoms: symptoms,
        isCalibrating: isCalibrating,
      );
    }
    // Enforce daily AI request budget
    if (!StorageService.canMakeAiRequest) {
      return LunaResponse.smartFallback(
        hasCycleAnchor: hasCycleAnchor,
        phase: phase,
        dayOfCycle: dayOfCycle,
        mood: mood,
        symptoms: symptoms,
        isCalibrating: isCalibrating,
      );
    }

    final cacheKey = 'freetext_${dayOfCycle}_${isCalibrating ? 'cal' : phase.index}_${userMessage.hashCode}';
    final cached = StorageService.getCachedAiResponse(cacheKey);
    if (cached != null) {
      try {
        final parsed = jsonDecode(_cleanJsonString(cached)) as Map<String, dynamic>;
        return LunaResponse(
          validation: parsed['validation'] as String? ?? '',
          science: parsed['science'] as String? ?? '',
          actions: (parsed['actions'] as List<dynamic>? ?? [])
              .map((e) => e as String)
              .toList(),
          closing: parsed['closing'] as String? ?? '',
          logMap: parsed['log'] as Map<String, dynamic>?,
        );
      } catch (_) {}
    }

    try {
      final postFn = clientOverride?.post ?? http.post;
      final response = await postFn(
        Uri.parse(_baseUrl),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $apiKey',
        },
        body: jsonEncode({
          'model': _model,
          'messages': [
            {'role': 'system', 'content': systemPrompt},
            {'role': 'user', 'content': userMessage},
          ],
          'response_format': {'type': 'json_object'},
          'max_tokens': 600,
          'temperature': 0.7,
        }),
      ).timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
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
        await StorageService.cacheAiResponse(cacheKey, messageContent);

        return LunaResponse(
          validation: parsed['validation'] as String? ?? '',
          science: parsed['science'] as String? ?? '',
          actions: (parsed['actions'] as List<dynamic>? ?? [])
              .map((e) => e as String)
              .toList(),
          closing: parsed['closing'] as String? ?? '',
          logMap: parsed['log'] as Map<String, dynamic>?,
        );
      } else {
        return LunaResponse.smartFallback(
          hasCycleAnchor: hasCycleAnchor,
          phase: phase,
          dayOfCycle: dayOfCycle,
          mood: mood,
          symptoms: symptoms,
          isCalibrating: isCalibrating,
        );
      }
    } catch (_) {
      return LunaResponse.smartFallback(
        hasCycleAnchor: hasCycleAnchor,
        phase: phase,
        dayOfCycle: dayOfCycle,
        mood: mood,
        symptoms: symptoms,
        isCalibrating: isCalibrating,
      );
    }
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

    if (!hasApiKey && clientOverride == null) {
      await syncApiKeyFromRemote();
    }
    if (!hasApiKey) {
      return 'I hear you, and your body is giving you clear signals right now. I\'m listening and here to support you through every day of your cycle. Let\'s check in together. 💜';
    }
    // Enforce daily AI request budget
    if (!StorageService.canMakeAiRequest) {
      return 'I\'m right here with you, always. Even while my cloud connection catches its breath, I\'m holding space for you and listening to your body. How are you feeling in yourself right now? 💜';
    }

    try {
      final postFn = clientOverride?.post ?? http.post;
      final safeMessages = messages.map((m) {
        if (m['role'] == 'user') {
          return {
            'role': 'user',
            'content': LunaAiOrchestrator.sanitizeUntrustedInput(m['content'] ?? ''),
          };
        }
        return m;
      }).toList();
      final response = await postFn(
        Uri.parse(_baseUrl),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $apiKey',
        },
        body: jsonEncode({
          'model': _model,
          'messages': [
            {'role': 'system', 'content': systemPrompt},
            ...safeMessages,
          ],
          'max_tokens': prefersShort ? 150 : 350,
          'temperature': 0.7,
        }),
      ).timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
        await StorageService.incrementAiRequestCount();
        final data = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
        final usage = data['usage'] as Map<String, dynamic>?;
        TelemetryService.reportTokenUsage(
          tokens: usage?['total_tokens'] as int? ?? 250,
          promptTokens: usage?['prompt_tokens'] as int? ?? 0,
          completionTokens: usage?['completion_tokens'] as int? ?? 0,
          feature: 'chat',
        );
        return data['choices'][0]['message']['content'] as String? ??
            'I hear you, and your body is giving you clear signals right now. Let\'s take this step by step. 💜';
      }
      return 'I hear you, and your body is giving you clear signals right now. Let\'s take this step by step. 💜';
    } catch (_) {
      return 'I hear you, and your body is giving you clear signals right now. Let\'s take this step by step. 💜';
    }
  }

  /// Gets a dynamic daily prescription tailored to today's hormonal state and logs
  static Future<DailyPrescription> getDailyPrescription({
    required String userName,
    required bool hasCycleAnchor,
    required CyclePhase phase,
    required int dayOfCycle,
    required int cycleLength,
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
      gapAnalysis: gapAnalysis,
      isPhaseCalibratingOverride: isPhaseCalibrating,
    );

    final now = DateTime.now();
    final sortedSymptoms = [...?symptoms]..sort();
    final symptomKey = sortedSymptoms.join(',');
    final cacheKey = 'daily_rx_${now.year}_${now.month}_${now.day}_${hasCycleAnchor}_${cycleLength}_${dayOfCycle}_${isCalibrating ? 'cal' : phase.index}_${mood?.index ?? -1}_${energyLevel ?? -1}_${symptomKey.hashCode}';
    final cached = StorageService.getCachedDailyPrescription(cacheKey);
    if (cached != null) {
      try {
        final parsed = jsonDecode(_cleanJsonString(cached)) as Map<String, dynamic>;
        final rx = DailyPrescription.fromMap(parsed);
        if (!rx.isFallback) return rx;
      } catch (_) {}
    }

    if (!StorageService.canMakeAiRequest) {
      return DailyPrescription.smartFallback(
        hasCycleAnchor: hasCycleAnchor,
        phase: phase,
        dayOfCycle: dayOfCycle,
        mood: mood,
        energyLevel: energyLevel,
        isCalibrating: isCalibrating,
      );
    }

    if (!hasApiKey && clientOverride == null) {
      await syncApiKeyFromRemote();
    }
    if (!hasApiKey) {
      return DailyPrescription.smartFallback(
        hasCycleAnchor: hasCycleAnchor,
        phase: phase,
        dayOfCycle: dayOfCycle,
        mood: mood,
        energyLevel: energyLevel,
        isCalibrating: isCalibrating,
      );
    }

    final userInstruction = '''
Generate today's personalized biological daily prescription for $userName.
Return ONLY a valid JSON object matching this schema:
{
  "headline": "1 punchy, elegant, motivating sentence connecting hormones to today's vibe",
  "biologicalBrief": "1-2 sentence breakdown of her metabolic or nervous system state today",
  "focusAndPacing": "Specific cognitive & productivity strategy (e.g. creative ideation, deep focus blocks, or administrative triage)",
  "movementCue": "Exact type of physical movement calibrated to her current energy and phase",
  "somaticReset": "1 actionable 2-minute nervous system reset (e.g. vagus nerve activation, physiological sigh, pelvic elevation)"
}
''';

    try {
      final postFn = clientOverride?.post ?? http.post;
      final response = await postFn(
        Uri.parse(_baseUrl),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $apiKey',
        },
        body: jsonEncode({
          'model': _model,
          'messages': [
            {'role': 'system', 'content': systemPrompt},
            {'role': 'user', 'content': userInstruction},
          ],
          'response_format': {'type': 'json_object'},
          'max_tokens': 450,
          'temperature': 0.7,
        }),
      ).timeout(const Duration(seconds: 12));

      if (response.statusCode == 200) {
        final content = utf8.decode(response.bodyBytes);
        final data = jsonDecode(content) as Map<String, dynamic>;
        final messageContent = data['choices'][0]['message']['content'] as String;
        final parsed = jsonDecode(_cleanJsonString(messageContent)) as Map<String, dynamic>;

        await StorageService.incrementAiRequestCount();
        final usage = data['usage'] as Map<String, dynamic>?;
        TelemetryService.reportTokenUsage(
          tokens: usage?['total_tokens'] as int? ?? 300,
          promptTokens: usage?['prompt_tokens'] as int? ?? 0,
          completionTokens: usage?['completion_tokens'] as int? ?? 0,
          feature: 'daily_prescription',
        );
        await StorageService.cacheDailyPrescription(cacheKey, messageContent);

        return DailyPrescription.fromMap(parsed);
      }
    } catch (_) {}

    return DailyPrescription.smartFallback(
      hasCycleAnchor: hasCycleAnchor,
      phase: phase,
      dayOfCycle: dayOfCycle,
      mood: mood,
      energyLevel: energyLevel,
      isCalibrating: isCalibrating,
    );
  }

  /// Gets tailored cycle-synced nutrition advice respecting diet and cravings
  static Future<NutritionPrescription> getCycleNutritionAdvice({
    required String userName,
    required bool hasCycleAnchor,
    required CyclePhase phase,
    required int dayOfCycle,
    required int cycleLength,
    required String dietType, // 'veg', 'egg', 'non_veg'
    required String cravingVibe, // 'fast_food', 'warm_soupy', 'fresh_salad', 'sweet_treat', 'home_cooked', 'quick_snack'
    MoodLevel? mood,
    List<String>? symptoms,
    LongitudinalProfile? patternProfile,
    bool? isPhaseCalibrating,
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
    final dietLabel = dietType == 'veg'
        ? 'Pure Vegetarian (Strict: NO meat, NO fish, NO seafood, NO eggs)'
        : dietType == 'egg'
            ? 'Eggetarian (Vegetarian with eggs allowed; NO meat, NO fish, NO seafood)'
            : 'Non-Vegetarian (Meat, fish, poultry, and eggs allowed)';

    final cravingLabel = {
      'fast_food': 'Fast food / Comfort food (burgers, fries, pizza, loaded bites)',
      'warm_soupy': 'Warm & soupy / Brothy comfort (ramen, stews, warm dal, hearty soup)',
      'fresh_salad': 'Fresh, crisp & light (vibrant bowls, crisp salads, refreshing wraps)',
      'sweet_treat': 'Sweet tooth / Dessert craving (chocolate, creamy treats, pastries)',
      'home_cooked': 'Hearty, balanced home-cooked meal',
      'quick_snack': 'Quick & lazy snack (< 5 minutes prep)',
    }[cravingVibe] ?? cravingVibe;

    final patternDigest = (patternProfile != null && patternProfile.hasSufficientData)
        ? "\nLONGITUDINAL PATTERN MEMORY:\n${patternProfile.aiContextDigest}\n"
        : "";
    final cycleStatusLine = (!hasCycleAnchor || dayOfCycle <= 0)
        ? 'Active Cycle Blueprint (General Circadian & Hormone Balance)'
        : (isCalibrating
            ? 'Day $dayOfCycle (Baseline still calibrating -- post-bleed phase intentionally unpredicted; support metabolic & circadian balance without guessing an unverified cycle phase)'
            : (isUnknownBaseline
                ? 'Day $dayOfCycle (${phaseInfo.name} Phase -- baseline calibrating)'
                : 'Day $dayOfCycle of $cycleLength-day cycle (${phaseInfo.name} Phase)'));
    final phaseInstruction = (isCalibrating || !hasCycleAnchor || dayOfCycle <= 0)
        ? '1. "phaseContext": 1 sharp sentence on her digestive, hydration, and metabolic state today based on steady blood sugar, circadian energy, and any logged symptoms (do NOT guess an unverified later-cycle phase).'
        : '1. "phaseContext": 1 sharp sentence on her digestive and metabolic state today (e.g. luteal insulin sensitivity drops and resting calorie burn climbs; menstrual iron loss and prostaglandin inflammation; follicular estrogen glycogen loading).';

    final systemPrompt = '''
You are Luna's hormonal nutrition and functional medicine doctor for $userName.
She is asking: "What should I eat today?"

USER BIOLOGICAL CONTEXT:
- Dietary Restriction: $dietLabel
- ABSOLUTE STRICT DIET RULE: Every single dish and ingredient MUST 100% strictly comply with $dietLabel. NEVER suggest meat, poultry, fish, gelatin, or bone broth to vegetarians or eggetarians. NEVER suggest eggs to pure vegetarians.
- Craving / Food Vibe: $cravingLabel
- Cycle Status: $cycleStatusLine
${symptoms != null && symptoms.isNotEmpty ? "- Current Symptoms: ${symptoms.join(', ')}" : ""}
${mood != null ? "- Current Mood: ${mood.label}" : ""}
$patternDigest
CRITICAL INSTRUCTIONS:
$phaseInstruction
2. "cravingTranslation": 1 empathetic sentence validating her craving and explaining how we adapt it to satisfy her hormones.
3. "beneficial": Exactly 2 to 3 delicious, realistic meal or snack options that:
   - Fit her craving vibe ($cravingLabel)
   - STRICTLY follow $dietLabel
   - Biologically support her hormones right now
   - Include specific biochemical benefit (e.g. zinc, magnesium, omega-3, sustained blood sugar).
4. "mustAvoid": Exactly 2 to 3 specific foods/ingredients she MUST avoid today, with the EXACT biological mechanism (e.g. "Deep-fried industrial seed oils: high linoleic acid fuels inflammatory PGE2 prostaglandins, worsening pelvic pain", or "Refined white sugar: spikes insulin when progesterone already impairs glucose clearance").
5. "smartSwap": 1 clever, mouthwatering swap to scratch the exact itch in a hormone-safe way.

Return ONLY a JSON object:
{
  "phaseContext": "...",
  "cravingTranslation": "...",
  "beneficial": [
    {"name": "Dish Name", "benefit": "Biochemical rationale"},
    {"name": "Dish Name", "benefit": "Biochemical rationale"}
  ],
  "mustAvoid": [
    {"item": "Food Item", "biologicalReason": "Biochemical mechanism"},
    {"item": "Food Item", "biologicalReason": "Biochemical mechanism"}
  ],
  "smartSwap": "..."
}
''';

    final cacheKey = 'nutrition_${hasCycleAnchor}_${dayOfCycle}_${isCalibrating ? 'cal' : phase.index}_${dietType}_${cravingVibe}_${symptoms?.join(',') ?? ''}';
    final cached = StorageService.getCachedAiResponse(cacheKey);
    if (cached != null) {
      try {
        final parsed = jsonDecode(_cleanJsonString(cached)) as Map<String, dynamic>;
        final rx = NutritionPrescription.fromMap(parsed);
        if (!rx.isFallback) return rx;
      } catch (_) {}
    }

    if (!StorageService.canMakeAiRequest) {
      return NutritionPrescription.smartFallback(
        dietType: dietType,
        cravingVibe: cravingVibe,
        phase: phase,
        hasCycleAnchor: hasCycleAnchor && !isCalibrating,
      );
    }

    if (!hasApiKey && clientOverride == null) {
      await syncApiKeyFromRemote();
    }
    if (!hasApiKey) {
      return NutritionPrescription.smartFallback(
        dietType: dietType,
        cravingVibe: cravingVibe,
        phase: phase,
        hasCycleAnchor: hasCycleAnchor && !isCalibrating,
      );
    }

    try {
      final postFn = clientOverride?.post ?? http.post;
      final response = await postFn(
        Uri.parse(_baseUrl),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $apiKey',
        },
        body: jsonEncode({
          'model': _model,
          'messages': [
            {'role': 'system', 'content': systemPrompt},
            {'role': 'user', 'content': 'Provide my personalized cycle nutrition advice.'},
          ],
          'response_format': {'type': 'json_object'},
          'max_tokens': 600,
          'temperature': 0.7,
        }),
      ).timeout(const Duration(seconds: 14));

      if (response.statusCode == 200) {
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
        await StorageService.cacheAiResponse(cacheKey, messageContent);

        return NutritionPrescription.fromMap(parsed);
      }
    } catch (_) {}

    return NutritionPrescription.smartFallback(
      dietType: dietType,
      cravingVibe: cravingVibe,
      phase: phase,
      hasCycleAnchor: hasCycleAnchor && !isCalibrating,
    );
  }
}

class LunaResponse {
  final String validation;
  final String science;
  final List<String> actions;
  final String closing;
  final bool isError;
  final Map<String, dynamic>? logMap;
  final String? autoLogSummary;

  const LunaResponse({
    required this.validation,
    required this.science,
    required this.actions,
    required this.closing,
    this.isError = false,
    this.logMap,
    this.autoLogSummary,
  });

  factory LunaResponse.smartFallback({
    required bool hasCycleAnchor,
    required CyclePhase phase,
    required int dayOfCycle,
    MoodLevel? mood,
    List<String>? symptoms,
    bool isCalibrating = false,
  }) {
    if (!hasCycleAnchor || dayOfCycle <= 0) {
      return const LunaResponse(
        validation:
            'I hear you. Whether your body is winding down or resetting, your feelings are grounded in real physiology.',
        science:
            'Circadian rhythms and daily cortisol fluctuations heavily influence neurochemistry, mental focus, and muscle tension.',
        actions: [
          'Hydrate with mineral-rich water (add a pinch of sea salt or lemon) to support cellular signaling within 20 minutes.',
          'Take a 10-minute eye break from screens to calm sympathetic nervous system overload.',
          'Do a gentle shoulder and neck roll sequence to release subconscious tension and improve cerebral circulation.',
        ],
        closing: 'Take things at your own steady pace today, I am right here with you. 🌸',
        isError: false,
      );
    }
    if (isCalibrating) {
      return LunaResponse(
        validation:
            'Day $dayOfCycle is noted, and your body signals are completely valid while Luna is calibrating your personal cycle rhythm.',
        science:
            'Sleep debt, nervous system pacing, hydration, and daily stress shape neurochemistry right now without needing to guess an unverified later-cycle phase.',
        actions: const [
          'Pair hydration with balanced protein and slow carbs to steady your afternoon energy.',
          'Log how your energy, mood, and any physical sensations shift today to calibrate your personal baseline.',
          'Take a 5-minute physical decompression break away from screens.',
        ],
        closing: 'Honest observation builds your true baseline one day at a time. 💜',
        isError: false,
      );
    }

    final info = PhaseConstants.getPhaseInfo(phase);
    final actions = <String>[];
    if (info.doThis.isNotEmpty) actions.add(info.doThis.first);
    if (info.eatThis.isNotEmpty) actions.add('Nutritional focus: ${info.eatThis.first}');
    if (info.doThis.length > 1) actions.add(info.doThis[1]);

    return LunaResponse(
      validation:
          'Navigating Day $dayOfCycle in your ${info.name} phase brings unique biological demands, and your feelings are completely valid.',
      science: info.scienceBody,
      actions: actions,
      closing: 'Honor what your body is asking for right now, you\'ve got this. 💜',
      isError: false,
    );
  }
}

// ── Daily Prescription Model ──────────────────────────────────────────────────
class DailyPrescription {
  final String headline;
  final String biologicalBrief;
  final String focusAndPacing;
  final String movementCue;
  final String somaticReset;
  final bool isFallback;

  const DailyPrescription({
    required this.headline,
    required this.biologicalBrief,
    required this.focusAndPacing,
    required this.movementCue,
    required this.somaticReset,
    this.isFallback = false,
  });

  Map<String, dynamic> toMap() => {
        'headline': headline,
        'biologicalBrief': biologicalBrief,
        'focusAndPacing': focusAndPacing,
        'movementCue': movementCue,
        'somaticReset': somaticReset,
        'isFallback': isFallback,
      };

  factory DailyPrescription.fromMap(Map<String, dynamic> map) =>
      DailyPrescription(
        headline: map['headline'] as String? ?? 'Your daily hormonal rhythm',
        biologicalBrief: map['biologicalBrief'] as String? ?? '',
        focusAndPacing: map['focusAndPacing'] as String? ?? '',
        movementCue: map['movementCue'] as String? ?? '',
        somaticReset: map['somaticReset'] as String? ?? '',
        isFallback: map['isFallback'] as bool? ?? false,
      );

  factory DailyPrescription.smartFallback({
    required bool hasCycleAnchor,
    required CyclePhase phase,
    required int dayOfCycle,
    MoodLevel? mood,
    int? energyLevel,
    bool isCalibrating = false,
  }) {
    if (!hasCycleAnchor || dayOfCycle <= 0 || isCalibrating) {
      return const DailyPrescription(
        headline: 'Calibrate your pacing and protect your baseline energy today.',
        biologicalBrief:
            'Circadian rhythm and baseline nervous system regulation manage your stamina today.',
        focusAndPacing:
            'Tackle high-focus priority work early, reserving afternoons for low-friction tasks.',
        movementCue:
            'A 25-minute brisk outdoor walk or restorative mobility flow to encourage lymphatic drainage.',
        somaticReset:
            '3 cycles of physiological sighs: double inhale through the nose, followed by a long, slow exhale through the mouth.',
        isFallback: true,
      );
    }

    switch (phase) {
      case CyclePhase.menstrual:
        return const DailyPrescription(
          headline: 'A biological reset in motion: honor rest and deep inward clarity.',
          biologicalBrief:
              'Estrogen and progesterone are at baseline while uterine turnover demands cellular energy.',
          focusAndPacing:
              'Low-pressure creative work or reflective planning; decline optional stressful commitments.',
          movementCue:
              'Gentle restorative yoga, slow walking, or complete pelvic rest with a warm heating pad.',
          somaticReset:
              'Reclined butterfly stretch with hands resting gently over your lower belly for 3 minutes.',
          isFallback: true,
        );
      case CyclePhase.follicular:
        return const DailyPrescription(
          headline: 'Estrogen is climbing: your cognitive agility and drive are unlocking.',
          biologicalBrief:
              'Rising estradiol elevates dopamine receptor density and boosts prefrontal cortex verbal fluency.',
          focusAndPacing:
              'Initiate bold projects, brainstorm complex strategies, and schedule important collaborative conversations.',
          movementCue:
              'Dynamic strength training, progressive resistance lifting, or an energetic run.',
          somaticReset:
              '10 minutes of direct morning sunlight to anchor circadian cortisol and boost evening melatonin.',
          isFallback: true,
        );
      case CyclePhase.ovulatory:
        return const DailyPrescription(
          headline: 'Peak confidence and hormonal stamina: you are magnetic today.',
          biologicalBrief:
              'Estrogen and testosterone crest together, enhancing verbal memory, reaction speed, and physical power.',
          focusAndPacing:
              'High-stakes presentations, negotiations, networking, and executing challenging deliverables.',
          movementCue:
              'Peak athletic performance: HIIT sprint intervals or pushing your personal lifting records.',
          somaticReset:
              '2 minutes of expansive tall posture with deep diaphragmatic breaths to ground your presence.',
          isFallback: true,
        );
      case CyclePhase.earlyLuteal:
        return const DailyPrescription(
          headline: 'Progesterone is warming your system: focus shifts to calm execution.',
          biologicalBrief:
              'Progesterone stimulates GABA receptors in the brain, creating a natural calming, detail-oriented state.',
          focusAndPacing:
              'Reviewing, editing, closing loose ends, and organizing administrative systems.',
          movementCue:
              'Moderate steady-state cardio, Pilates reformer, or steady resistance circuit.',
          somaticReset:
              '4-7-8 parasympathetic breathwork: inhale for 4s, hold for 7s, exhale slowly for 8s.',
          isFallback: true,
        );
      case CyclePhase.lateLuteal:
        return const DailyPrescription(
          headline: 'Your emotional center is sensitized: radical gentleness is your power.',
          biologicalBrief:
              'Hormone drop sensitizes the amygdala to stress; prioritize blood sugar and nervous system calm.',
          focusAndPacing:
              'Survival mode over perfection: strip your schedule down to bare essentials and avoid big confrontations.',
          movementCue:
              'Slow mindful walk or floor-based yin stretches; avoid cortisol-spiking exhaustive workouts.',
          somaticReset:
              'Legs-up-the-wall pose (Viparita Karani) for 5 minutes to drain venous pooling and soothe anxiety.',
          isFallback: true,
        );
    }
  }
}

// ── Nutrition Prescription Models ─────────────────────────────────────────────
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
  final String phaseContext;
  final String cravingTranslation;
  final List<BeneficialFood> beneficial;
  final List<AvoidFood> mustAvoid;
  final String smartSwap;
  final bool isFallback;

  const NutritionPrescription({
    required this.phaseContext,
    required this.cravingTranslation,
    required this.beneficial,
    required this.mustAvoid,
    required this.smartSwap,
    this.isFallback = false,
  });

  Map<String, dynamic> toMap() => {
        'phaseContext': phaseContext,
        'cravingTranslation': cravingTranslation,
        'beneficial': beneficial.map((b) => b.toMap()).toList(),
        'mustAvoid': mustAvoid.map((a) => a.toMap()).toList(),
        'smartSwap': smartSwap,
        'isFallback': isFallback,
      };

  factory NutritionPrescription.fromMap(Map<String, dynamic> map) {
    return NutritionPrescription(
      phaseContext: map['phaseContext'] as String? ?? '',
      cravingTranslation: map['cravingTranslation'] as String? ?? '',
      beneficial: (map['beneficial'] as List<dynamic>? ?? [])
          .map((e) => BeneficialFood.fromMap(e as Map<String, dynamic>))
          .toList(),
      mustAvoid: (map['mustAvoid'] as List<dynamic>? ?? [])
          .map((e) => AvoidFood.fromMap(e as Map<String, dynamic>))
          .toList(),
      smartSwap: map['smartSwap'] as String? ?? '',
      isFallback: map['isFallback'] as bool? ?? false,
    );
  }

  factory NutritionPrescription.smartFallback({
    required String dietType, // 'veg', 'egg', 'non_veg'
    required String cravingVibe,
    required CyclePhase phase,
    required bool hasCycleAnchor,
  }) {
    final isVeg = dietType == 'veg';
    final hasEggs = dietType == 'egg' || dietType == 'non_veg';
    final hasMeat = dietType == 'non_veg';

    final beneficial = <BeneficialFood>[];
    final mustAvoid = <AvoidFood>[];
    String swap = '';

    if (cravingVibe == 'fast_food') {
      if (isVeg) {
        beneficial.add(const BeneficialFood(
          name: 'Crispy Baked Sweet Potato & Paneer Burger on Sourdough',
          benefit:
              'Complex carbs sustain serotonin, while paneer provides bioavailable zinc and calcium without inflammatory seed oils.',
        ));
        beneficial.add(const BeneficialFood(
          name: 'Air-Fried Chickpea Falafel with Tahini Garlic Dip',
          benefit:
              'High fibre and plant protein blunt glucose spikes; sesame lignans in tahini support healthy hormone clearance.',
        ));
      } else if (dietType == 'egg') {
        beneficial.add(const BeneficialFood(
          name: 'Cheesy Egg & Avocado Breakfast Quesadilla on Wholewheat',
          benefit:
              'Eggs deliver choline and B-vitamins for liver detox; avocado monounsaturated fats support progesterone.',
        ));
        beneficial.add(const BeneficialFood(
          name: 'Crispy Herbed Baked Potato Wedges with Egg Mayo Dip',
          benefit:
              'Scratch-made comfort food without trans fats; potassium combats cellular water retention.',
        ));
      } else {
        beneficial.add(const BeneficialFood(
          name: 'Grilled Grass-Fed Beef or Turkey Burger with Avocado',
          benefit:
              'High-quality heme iron replenishes menstrual/luteal stores, and healthy fats balance satiety hormones.',
        ));
        beneficial.add(const BeneficialFood(
          name: 'Air-Fried Crispy Chicken Tenders in Almond Flour Crust',
          benefit:
              'Satisfies crunchy cravings while delivering 30g+ protein to prevent reactive hypoglycemia.',
        ));
      }

      mustAvoid.add(const AvoidFood(
        item: 'Commercial Deep-Fried French Fries & Fast Food Nuggets',
        biologicalReason:
            'Industrial seed oils heated repeatedly oxidize into trans-fats and high linoleic acid, which directly trigger inflammatory PGE2 prostaglandins and intensify pelvic cramps.',
      ));
      mustAvoid.add(const AvoidFood(
        item: 'Sugary Soda or Milkshakes with Fast Food',
        biologicalReason:
            'High glycemic load causes an acute insulin spike, worsening fluid retention and causing a rapid dopamine crash.',
      ));

      swap =
          'Craving a greasy burger and fries? Air-fry hand-cut potatoes in olive oil and pair with a satisfying protein patty for that exact savoury crunch without pro-inflammatory oils.';
    } else if (cravingVibe == 'sweet_treat') {
      beneficial.add(const BeneficialFood(
        name: 'Dark Chocolate (75%+) with Roasted Almond Butter & Sea Salt',
        benefit:
            'Packed with magnesium to relieve uterine contractions, and natural flavonoids that stimulate dopamine and endorphins.',
      ));
      beneficial.add(BeneficialFood(
        name: isVeg
            ? 'Warm Chia & Berry Parfait with Coconut Yogurt'
            : hasEggs
                ? 'Fluffy Banana & Egg Pancakes with Cinnamon'
                : 'Greek Yogurt Bowl with Wild Blueberries & Honey',
        benefit:
            'Antioxidants suppress systemic oxidative stress while cinnamon stabilizes post-prandial blood glucose.',
      ));

      mustAvoid.add(const AvoidFood(
        item: 'Commercial Pastries & Frosted Cupcakes',
        biologicalReason:
            'The combination of refined white flour and vegetable shortening spikes blood sugar and depletes cellular magnesium stores.',
      ));
      mustAvoid.add(const AvoidFood(
        item: 'Artificial Sweeteners (Aspartame / Sucralose)',
        biologicalReason:
            'Can alter gut microbiome diversity, disrupting the estrobolome which is crucial for recycling healthy estrogens.',
      ));

      swap =
          'Craving milk chocolate or cookies? Melt 2 squares of 80% dark chocolate over a banana or date with peanut butter: rich, sweet, and packed with cramp-reducing magnesium.';
    } else if (cravingVibe == 'warm_soupy') {
      beneficial.add(BeneficialFood(
        name: isVeg
            ? 'Golden Turmeric Lentil Dal with Cumin & Spinach'
            : hasEggs
                ? 'Miso Noodle Soup with Soft-Boiled Egg & Bok Choy'
                : 'Slow-Simmered Chicken Bone Broth with Ginger & Greens',
        benefit:
            'Warm broths stimulate digestive fire, deliver bioavailable minerals, and soothe intestinal mucosal inflammation.',
      ));
      beneficial.add(const BeneficialFood(
        name: 'Hearty Ginger, Squash & Coconut Stew',
        benefit:
            'Ginger acts as a natural COX-2 inhibitor (similar to mild ibuprofen), measurably lowering inflammatory prostaglandin activity.',
      ));

      mustAvoid.add(const AvoidFood(
        item: 'Instant Packaged Sodium-Heavy Ramen Noodles',
        biologicalReason:
            'Ultra-high sodium and MSG cause acute fluid retention, worsening breast tenderness and abdominal distension.',
      ));
      mustAvoid.add(const AvoidFood(
        item: 'Heavy Cream-Based Canned Soups',
        biologicalReason:
            'Concentrated saturated dairy fats can slow digestive transit and exacerbate sluggish digestion.',
      ));

      swap =
          'Craving instant salty ramen? Use whole-grain or buckwheat noodles in warm bone broth or miso with fresh ginger and garlic.';
    } else {
      // Default / Balanced / Fresh / Home-cooked
      beneficial.add(BeneficialFood(
        name: isVeg
            ? 'Mediterranean Quinoa Bowl with Hummus, Cucumbers & Pumpkin Seeds'
            : hasMeat
                ? 'Pan-Seared Salmon or Grilled Chicken with Roasted Sweet Potatoes'
                : 'Warm Grain Bowl with Poached Eggs, Avocado & Steamed Greens',
        benefit:
            'Balances low glycemic carbs with healthy fats and protein to support optimal hormone production.',
      ));
      beneficial.add(const BeneficialFood(
        name: 'Handful of Pumpkin & Sunflower Seeds with Dark Berries',
        benefit:
            'Rich in zinc and vitamin E to support ovarian follicle health and healthy cellular membranes.',
      ));

      mustAvoid.add(const AvoidFood(
        item: 'Skipping meals or fasting right now',
        biologicalReason:
            'Sudden caloric deficits trigger cortisol surges, signaling physiological starvation and destabilizing progesterone.',
      ));
      mustAvoid.add(const AvoidFood(
        item: 'Excessive Caffeine on an Empty Stomach',
        biologicalReason:
            'Spikes epinephrine and cortisol, driving jittery anxiety and compounding hormonal mood sensitivity.',
      ));

      swap =
          'Need a quick fix? Pair complex carbohydrates (like oats or sourdough) with healthy fats (like nuts or eggs) to anchor your energy.';
    }

    return NutritionPrescription(
      phaseContext: hasCycleAnchor
          ? 'Your body is navigating hormonal shifts that directly dictate your insulin sensitivity and cellular recovery.'
          : 'Your metabolism thrives on nutrient density and steady glycemic control to support hormone balance.',
      cravingTranslation:
          'Your cravings are biological signals, not a lack of willpower. Here is how to honor that urge while fueling your body.',
      beneficial: beneficial,
      mustAvoid: mustAvoid,
      smartSwap: swap,
      isFallback: true,
    );
  }
}

