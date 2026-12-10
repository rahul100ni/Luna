import 'package:uuid/uuid.dart';
import '../constants/phase_constants.dart';

class ScienceTopicCardData {
  final String id;
  final String question;
  final String tag;
  final String summary;
  final String mechanism;
  final String example;
  final String sourceNote;
  final bool isCustom;
  final DateTime? createdAt;

  const ScienceTopicCardData({
    required this.id,
    required this.question,
    required this.tag,
    required this.summary,
    this.mechanism = '',
    this.example = '',
    this.sourceNote = '',
    this.isCustom = false,
    this.createdAt,
  });

  factory ScienceTopicCardData.fromCustomMap(Map<String, dynamic> map) {
    return ScienceTopicCardData(
      id: map['id']?.toString() ?? const Uuid().v4(),
      question: map['question']?.toString() ?? '',
      tag: map['tag']?.toString() ?? 'Biology',
      summary: map['summary']?.toString() ?? '',
      mechanism: map['mechanism']?.toString() ?? '',
      example: map['example']?.toString() ?? '',
      sourceNote: map['sourceNote']?.toString() ?? '',
      isCustom: true,
      createdAt: map['createdAt'] != null
          ? DateTime.tryParse(map['createdAt'].toString())?.toUtc()
          : null,
    );
  }

  Map<String, dynamic> toCustomMap() => {
        'id': id,
        'question': question,
        'tag': tag,
        'summary': summary,
        if (mechanism.isNotEmpty) 'mechanism': mechanism,
        if (example.isNotEmpty) 'example': example,
        if (sourceNote.isNotEmpty) 'sourceNote': sourceNote,
        if (createdAt != null) 'createdAt': createdAt!.toUtc().toIso8601String(),
      };
}

class PhaseLessonCardData {
  final String question;
  final String mechanism;
  final String example;
  final String deeperDetail;
  final String sourceNote;

  const PhaseLessonCardData({
    required this.question,
    required this.mechanism,
    required this.example,
    required this.deeperDetail,
    required this.sourceNote,
  });
}

class ScienceExchange {
  final String question;
  final String answer;
  final String? neutralTitle;

  const ScienceExchange({
    required this.question,
    required this.answer,
    this.neutralTitle,
  });
}

class ScienceEligibilityResult {
  final bool isGeneralEducational;
  final bool isCycleOrBodyRelevant;
  final String? rejectionReason;
  final String neutralTitle;
  final String? duplicateOfTitle;

  const ScienceEligibilityResult({
    required this.isGeneralEducational,
    required this.isCycleOrBodyRelevant,
    this.rejectionReason,
    required this.neutralTitle,
    this.duplicateOfTitle,
  });

  bool get shouldSaveAsTile =>
      isGeneralEducational &&
      isCycleOrBodyRelevant &&
      duplicateOfTitle == null &&
      neutralTitle.isNotEmpty;
}

class ScienceLibraryService {
  static const List<ScienceTopicCardData> builtInTopics = [
    ScienceTopicCardData(
      id: 'builtin_heat_relaxation',
      question: 'Why does warmth soothe lower belly tension during flow?',
      tag: 'Biology',
      summary:
          'Gentle surface heat increases local blood flow and encourages contracted uterine and pelvic muscles to relax.',
      mechanism:
          'Warmth activates heat-sensitive skin receptors that temporarily dampen pain nerve signaling while easing smooth muscle stiffness.',
      example:
          'A warm water bottle or bath for 15 minutes often provides noticeably calmer comfort alongside rest.',
      sourceNote: 'Cochrane / ACOG Non-pharmacological Comfort Reviews',
    ),
    ScienceTopicCardData(
      id: 'builtin_chocolate',
      question: 'Why do chocolate cravings rise before bleeding?',
      tag: 'Nutrition',
      summary:
          'Resting energy needs often tick upward slightly in the luteal phase, making calorie-dense and pleasurable foods more appealing.',
      mechanism:
          'Combined progesterone and fluctuating estrogen can subtly shift appetite signaling and reward sensitivity, while dark chocolate also pairs pleasant carbs, fat, and modest magnesium.',
      example:
          'Pairing a few squares of dark chocolate with protein or fruit usually satisfies the craving more steadily than sweets alone.',
      sourceNote: 'Endocrine & appetite physiology reviews',
    ),
    ScienceTopicCardData(
      id: 'builtin_mood_shifts',
      question: 'Why can mood feel steady one week and raw the next?',
      tag: 'Hormones',
      summary:
          'Rising estradiol tends to support dopamine and energy in the first half of the cycle, while shifting progesterone alters GABA responsiveness later on.',
      mechanism:
          'Neuroactive metabolites of progesterone (like allopregnanolone) interact with GABA-A brain receptors involved in calm and threat processing. Individual sensitivity to those shifts varies widely.',
      example:
          'The same busy email can feel manageable mid-cycle and disproportionately heavy in the days right before bleeding.',
      sourceNote: 'NIMH / Reproductive neuroendocrinology research',
    ),
    ScienceTopicCardData(
      id: 'builtin_luteal_sleep',
      question: 'Why can sleep feel lighter in the luteal phase?',
      tag: 'Sleep',
      summary:
          'After ovulation, progesterone elevates core basal body temperature by roughly 0.3 to 0.5°C, which can reduce deep sleep efficiency.',
      mechanism:
          'Natural sleep onset relies on a gentle drop in core body temperature. A warmer luteal baseline plus late-luteal progesterone decline can make waking at night more noticeable.',
      example:
          'A cooler room, lighter bedding, and consistent wind-down timing often offset luteal restlessness.',
      sourceNote: 'Sleep Medicine Reviews on menstrual thermoregulation',
    ),
    ScienceTopicCardData(
      id: 'builtin_stress_delay',
      question: 'Can illness or heavy stress delay ovulation?',
      tag: 'Hormones',
      summary:
          'Yes. The brain prioritizes energy availability and survival under acute strain, which can postpone the LH surge needed for ovulation.',
      mechanism:
          'Because ovulation happens before the fixed-length luteal phase, delaying ovulation by five days typically pushes the next period back by roughly five days rather than shortening the luteal phase.',
      example:
          'Starting a new job, travel across time zones, or a viral fever early in the month often shows up weeks later as a "late" period.',
      sourceNote: 'ACOG Patient Education: Abnormal Menstruation',
    ),
    ScienceTopicCardData(
      id: 'builtin_iron_fatigue',
      question: 'How does menstrual bleeding relate to iron and tiredness?',
      tag: 'Nutrition',
      summary:
          'Heavier or longer periods steadily draw down stored iron (ferritin), which is needed to carry oxygen and run cellular energy pathways.',
      mechanism:
          'Even before full anemia develops, low ferritin stores can contribute to daytime fatigue, shortness of breath during exertion, and foggy concentration.',
      example:
          'Combining iron sources like lentils, spinach, or meat with vitamin C (citrus or bell peppers) improves gut absorption.',
      sourceNote: 'WHO / NIH Office of Dietary Supplements: Iron Fact Sheet',
    ),
    ScienceTopicCardData(
      id: 'builtin_sensitive_pms',
      question: 'Why can emotional sensitivity peak before a period?',
      tag: 'Mental Health',
      summary:
          'Brain imaging shows heightened reactivity in emotional-processing regions like the amygdala for some people during the late luteal transition.',
      mechanism:
          'This reflects how an individual nervous system responds to normal hormone changes rather than necessarily having "abnormal" hormone blood levels.',
      example:
          'Recognizing the timing makes it easier to treat an unusually teary evening as temporary biology instead of a personal flaw.',
      sourceNote: 'Endocrine Reviews: Hormonal sensitivity in PMS/PMDD',
    ),
    ScienceTopicCardData(
      id: 'builtin_pms_pmdd',
      question: 'How does PMDD differ from everyday PMS?',
      tag: 'Health',
      summary:
          'PMS involves mild to moderate physical or mood symptoms, whereas PMDD causes severe cyclic distress that meaningfully disrupts work or relationships.',
      mechanism:
          'PMDD affects an estimated 3% to 8% of menstruating people and involves an atypical brain sensitivity to normal ovulation-to-bleed hormone swings, typically easing shortly after flow begins.',
      example:
          'Tracking symptoms across two cycles helps clinicians distinguish cyclic PMDD from ongoing anxiety or depression.',
      sourceNote: 'ACOG Premenstrual Syndrome Guidelines',
    ),
    ScienceTopicCardData(
      id: 'builtin_workouts',
      question: 'Why does the same workout feel harder at different times?',
      tag: 'Fitness',
      summary:
          'Elevated luteal core temperature, slightly higher resting heart rate, and fluid shifts can raise perceived exertion at equal pace or load.',
      mechanism:
          'Research shows large individual variation: some people feel strongest mid-follicular while others hit personal bests any day, so personal tracking beats rigid rules.',
      example:
          'Keeping weights steady while adding an extra 60 seconds of rest between sets often solves late-luteal workout sluggishness.',
      sourceNote: 'Sports Medicine systematic review on cycle & performance',
    ),
    ScienceTopicCardData(
      id: 'builtin_bloating',
      question: 'What causes pre-period bloating and water retention?',
      tag: 'Biology',
      summary:
          'Fluctuating estrogen and progesterone influence kidneys and blood vessels to retain mild amounts of sodium and fluid ahead of bleeding.',
      mechanism:
          'Progesterone also slows smooth-muscle contractions in the digestive tract slightly, which can add a feeling of fullness or sluggish digestion until bleeding starts.',
      example:
          'Steady hydration actually signals your body to release excess retained water more readily than restricting fluids.',
      sourceNote: 'Mayo Clinic: Water retention and PMS',
    ),
    ScienceTopicCardData(
      id: 'builtin_gut',
      question: 'Why do bathroom habits change during a period?',
      tag: 'Biology',
      summary:
          'The same prostaglandins that contract uterine muscle also travel locally to nearby smooth muscle in the bowel.',
      mechanism:
          'Early-luteal progesterone tends to slow bowel transit (causing constipation), while menstrual prostaglandins speed bowel contractions up right as flow begins.',
      example:
          'Staying hydrated and favoring gentle, cooked warm meals on Day 1 can settle cramping bowel urgency.',
      sourceNote: 'Gastroenterology clinical observations on prostaglandins',
    ),
    ScienceTopicCardData(
      id: 'builtin_cycle_normal',
      question: 'What counts as a typical cycle length range?',
      tag: 'Health',
      summary:
          'For adults not on hormonal contraception, typical menstrual cycles range anywhere from 21 to 35 days, with small variation from month to month.',
      mechanism:
          'A textbook "28-day" cycle is only a statistical average. Varying by a few days between cycles is normal physiology, though persistent large gaps merit medical review.',
      example:
          'Logging at least two or three cycle starts gives Luna far better signal than assuming 28 days for everyone.',
      sourceNote: 'FIGO / ACOG Normal Menstrual Cycle Consensus',
    ),
    ScienceTopicCardData(
      id: 'builtin_ovulation_signs',
      question: 'What is happening during ovulation?',
      tag: 'Biology',
      summary:
          'A brief surge of luteinizing hormone (LH) triggers the dominant follicle to release an egg while cervical fluid turns clearer and stretchier.',
      mechanism:
          'High estrogen right before ovulation thins cervical fluid to support motility; some people also notice brief one-sided pelvic twinges known as mittelschmerz.',
      example:
          'Calendar math alone can miss actual ovulation timing when stress or sleep shifts the LH surge by several days.',
      sourceNote: 'ASRM Patient Fact Sheet: Ovulation',
    ),
    ScienceTopicCardData(
      id: 'builtin_headaches',
      question: 'Why can headaches strike right around menstruation?',
      tag: 'Health',
      summary:
          'A sharp drop in estrogen immediately before bleeding is a well-documented trigger for hormone-related headaches in susceptible people.',
      mechanism:
          'Estrogen modulates serotonin receptors and pain pathways in the trigeminal nerve; its rapid withdrawal lowers headache threshold especially when paired with poor sleep or dehydration.',
      example:
          'Consistent meals, electrolytes, and dark-room rest help soften mild headaches, while recurring migraines should be evaluated by a doctor.',
      sourceNote: 'International Headache Society Menstrual Migraine criteria',
    ),
  ];

  static List<PhaseLessonCardData> lessonsForPhase(CyclePhase phase) {
    switch (phase) {
      case CyclePhase.menstrual:
        return const [
          PhaseLessonCardData(
            question: 'Why can Day 1 exhaustion feel completely physical?',
            mechanism:
                'Both estrogen and progesterone drop to cycle lows as endometrial shedding begins, while inflammatory prostaglandins trigger uterine contractions.',
            example:
                'Notice how quiet tasks or warm rest feel restoring right now whereas forcing high-intensity output feels draining.',
            deeperDetail:
                'Uterine contractions temporarily reduce local tissue blood flow, and heavier bleeding also draws down iron stores over time. Symptoms vary widely from person to person.',
            sourceNote: 'ACOG Dysmenorrhea & Menstrual Physiology',
          ),
          PhaseLessonCardData(
            question: 'Why do cramps and gut urgency happen together?',
            mechanism:
                'Local prostaglandins stimulate smooth muscle fibers not just in the uterus, but also in adjacent bowel tissue.',
            example:
                'Warm heating pads, hydration, and light digestible meals settle both uterine and digestive spasms together.',
            deeperDetail:
                'Over-the-counter NSAIDs (when medically appropriate for you) work specifically by slowing prostaglandin synthesis rather than merely numbing nerves.',
            sourceNote: 'Prostaglandin physiology overview',
          ),
        ];
      case CyclePhase.follicular:
        return const [
          PhaseLessonCardData(
            question: 'Why does mental fog often clear after bleeding ends?',
            mechanism:
                'As bleeding winds down, growing ovarian follicles gradually raise estradiol, which supports dopamine signaling and cellular energy.',
            example:
                'Mornings often feel more resilient for planning, focused problem-solving, or picking up heavier workouts.',
            deeperDetail:
                'Most cycle length variation happens right in the follicular phase: stress, illness, or under-fueling can lengthen this phase without necessarily indicating an illness.',
            sourceNote: 'FIGO / Endocrine Society Follicular Overview',
          ),
          PhaseLessonCardData(
            question: 'Why does training recovery often feel smoother now?',
            mechanism:
                'Lower resting body temperature and steadier insulin sensitivity allow efficient glycogen use and cooler thermoregulation during exertion.',
            example:
                'Notice whether equal running pace or strength sets feel less taxing now than they did a week before bleeding.',
            deeperDetail:
                'Individual response varies noticeably across athletes, so noticing your own logged energy pattern stays more reliable than rigid phase rules.',
            sourceNote: 'Sports Medicine menstrual physiology review',
          ),
        ];
      case CyclePhase.ovulatory:
        return const [
          PhaseLessonCardData(
            question: 'What shifts in your body right around ovulation?',
            mechanism:
                'Estradiol peaks briefly and triggers an LH surge from the pituitary gland, causing an egg release while thinning cervical fluid.',
            example:
                'Some people notice mild one-sided lower belly twinges or a short boost in social ease and alertness for a day or two.',
            deeperDetail:
                'Calendar dates estimate ovulation only loosely because follicular timing varies cycle to cycle. Physical signs like cervical fluid or temperature shifts are more direct cues.',
            sourceNote: 'ASRM Ovulation & Cervical Fluid Guide',
          ),
          PhaseLessonCardData(
            question: 'Why might evening restlessness tick up slightly?',
            mechanism:
                'High mid-cycle estrogen followed by early luteinization causes the first subtle step up in basal metabolic rate and body temperature.',
            example:
                'Even on energetic days, giving yourself 15 unhurried minutes away from bright screens helps transitions into deeper sleep.',
            deeperDetail:
                'Luteinizing follicles begin secreting progesterone almost immediately after egg release, shifting recovery into luteal physiology.',
            sourceNote: 'Reproductive Sleep Physiology Research',
          ),
        ];
      case CyclePhase.earlyLuteal:
        return const [
          PhaseLessonCardData(
            question: 'Why do warmth and slower digestion appear mid-cycle?',
            mechanism:
                'Progesterone dominates after ovulation, elevating core temperature by ~0.3–0.5°C and relaxing smooth muscle throughout the gut.',
            example:
                'Extra water, cooked fiber, and slightly earlier bedtimes prevent constipation and night-time overheating.',
            deeperDetail:
                'Higher progesterone also gently raises resting metabolic demand for some people, explaining subtle appetite increases without it being "poor willpower."',
            sourceNote: 'Endocrine & Digestive Smooth Muscle Reviews',
          ),
          PhaseLessonCardData(
            question: 'Why does sustained calm sometimes replace restless energy?',
            mechanism:
                'Progesterone breaks down into allopregnanolone, a calming neurosteroid acting at GABA receptors when its level sits steady.',
            example:
                'Early luteal days often favor steady solo finishing work or moderate resistance training over erratic sprints.',
            deeperDetail:
                'If the corpus luteum output varies or life stress climbs, emotional steadiness can still fluctuate day to day.',
            sourceNote: 'Neurosteroid & GABA-A Physiology Overview',
          ),
        ];
      case CyclePhase.lateLuteal:
        return const [
          PhaseLessonCardData(
            question: 'Why do emotions and cravings sharpen right before flow?',
            mechanism:
                'If pregnancy does not occur, progesterone and estrogen both decline steeply, removing calming GABA modulation while raising brain threat sensitivity.',
            example:
                'Small sensory irritations, skipped lunches, or thin sleep hit twice as hard on days 25–28 than on day 9.',
            deeperDetail:
                'Evidence suggests symptom severity comes primarily from individual nervous-system sensitivity to rapid hormone shifts rather than hormone deficiency itself.',
            sourceNote: 'NIMH & ACOG Premenstrual Mood Research',
          ),
          PhaseLessonCardData(
            question: 'Why do late-luteal workouts and sleep feel heavier?',
            mechanism:
                'Elevated core temperature alongside declining progesterone can fragment REM/deep sleep and push heart rate higher at moderate workloads.',
            example:
                'Choosing walks, stretching, or lighter effort protects energy instead of layering extra stress onto an already sensitive nervous system.',
            deeperDetail:
                'If pre-period distress routinely disrupts work or relationships, tracking across 2+ cycles provides clear clinical evidence to share with a doctor regarding PMDD.',
            sourceNote: 'ACOG / Sleep & Thermoregulation Reviews',
          ),
        ];
    }
  }

  static final RegExp _personalPronounRe = RegExp(
    r'\b(my|mine|me|i am|i m|im|i feel|did i|am i|should i|have i|will i|why am i|why did i|why was i|why were my|why is my|was my)\b',
    caseSensitive: false,
  );

  static final RegExp _temporalEventRe = RegExp(
    r'\b(last night|yesterday|today|tonight|this morning|last week|last month|right now|on day \d+|cycle day \d+|earlier today|this week|this cycle|started today|ended yesterday)\b',
    caseSensitive: false,
  );

  static final RegExp _clinicalOrDiagnosisRe = RegExp(
    r'\b(diagnose|diagnosis|prescribe|prescription|dosage|mg|ibuprofen|advil|tylenol|naproxen|am i pregnant|could i be pregnant|miscarriage|abortion|emergency|bleeding through|go to er|hospital)\b',
    caseSensitive: false,
  );

  static final RegExp _cycleBodyRelevanceRe = RegExp(
    r'\b(period|menstrua|mensurat|blood|bleed|clot|clots|lining|endometri|shed|shedding|discharge|mucus|flow|cycle|cramp|ovulat|fertile|fertility|luteal|follicular|follicle|corpus luteum|egg|ovum|estrogen|progesterone|pms|pmdd|hormone|hormonal|prostaglandin|spotting|bloat|craving|chocolate|iron|ferritin|sleep|melatonin|temperature|cortisol|stress|mood|serotonin|dopamine|headache|migraine|thyroid|pcos|gut|digestion|workout|exercise|fatigue|tired|breast|libido|cervical|uterus|uterine|ovary|pelvic)\w*\b',
    caseSensitive: false,
  );

  /// Normalizes common reproductive spelling typos (e.g. "mensuration" -> "menstruation").
  static String normalizeScienceSpelling(String raw) {
    return raw
        .replaceAllMapped(
          RegExp(r'\bmensuration\b', caseSensitive: false),
          (m) => m.group(0)![0] == 'M' ? 'Menstruation' : 'menstruation',
        )
        .replaceAllMapped(
          RegExp(r'\b(mensturation|menstrul|menstural)\b', caseSensitive: false),
          (m) => m.group(0)![0] == 'M' ? 'Menstruation' : 'menstruation',
        );
  }

  static const Set<String> _stopwords = {
    'a', 'an', 'and', 'are', 'as', 'at', 'be', 'because', 'before', 'body',
    'can', 'cause', 'causes', 'do', 'does', 'during', 'feel', 'feeling', 'for',
    'from', 'get', 'getting', 'happen', 'happening', 'happens', 'have', 'how',
    'i', 'in', 'into', 'is', 'it', 'its', 'like', 'make', 'makes', 'me', 'month',
    'more', 'much', 'my', 'of', 'on', 'or', 'our', 'people', 'person', 'really',
    'relate', 'right', 'some', 'something', 'than', 'that', 'the', 'their', 'them',
    'this', 'to', 'we', 'what', 'when', 'where', 'which', 'why', 'with', 'work',
    'works', 'you', 'your', 'actually',
  };

  static const Map<String, String> _synonymMap = {
    'cramps': 'cramp',
    'cramping': 'cramp',
    'dysmenorrhea': 'cramp',
    'painful': 'pain',
    'periods': 'period',
    'menstrual': 'period',
    'menstruation': 'period',
    'mensuration': 'period',
    'menses': 'period',
    'bleeding': 'bleed',
    'blood': 'bleed',
    'lining': 'endometrium',
    'endometrial': 'endometrium',
    'shedding': 'shed',
    'chocolates': 'chocolate',
    'cravings': 'craving',
    'crave': 'craving',
    'hormones': 'hormone',
    'hormonal': 'hormone',
    'moods': 'mood',
    'emotions': 'mood',
    'emotional': 'mood',
    'sensitive': 'sensitivity',
    'sleepless': 'sleep',
    'sleepy': 'sleep',
    'insomnia': 'sleep',
    'restless': 'sleep',
    'sleeping': 'sleep',
    'bloated': 'bloat',
    'bloating': 'bloat',
    'retained': 'retention',
    'workouts': 'workout',
    'exercise': 'workout',
    'exercising': 'workout',
    'fitness': 'workout',
    'training': 'workout',
    'headaches': 'headache',
    'migraines': 'migraine',
    'ovulating': 'ovulation',
    'ferritin': 'iron',
    'anemia': 'iron',
    'tiredness': 'fatigue',
    'exhausted': 'fatigue',
    'tired': 'fatigue',
    'bathroom': 'gut',
    'bowel': 'gut',
    'poop': 'gut',
    'digestion': 'gut',
    'cycles': 'cycle',
  };

  static Set<String> _canonicalTokens(String input) {
    final words = input
        .toLowerCase()
        .replaceAll("'", '')
        .split(RegExp(r'[^a-z0-9]+'))
        .where((w) => w.isNotEmpty);
    final tokens = <String>{};
    for (final w in words) {
      if (_stopwords.contains(w)) continue;
      final mapped = _synonymMap[w] ?? w;
      if (!_stopwords.contains(mapped)) {
        tokens.add(mapped);
      }
    }
    return tokens;
  }

  static final RegExp _explanatoryFollowUpRe = RegExp(
    r'\b(why|how|what|explain|involve|involved|mean|cause|happen|happens|during|instead)\b',
    caseSensitive: false,
  );

  static final RegExp _explicitNonCycleContextRe = RegExp(
    r'\b(menstrua|period|cycle|ovulat|luteal|follicular|pms|pmdd|uterus|uterine|endometri)\w*\b',
    caseSensitive: false,
  );

  /// Normalizes a general educational question into clean third-person phrasing.
  static String toNeutralQuestionTitle(
    String rawQuestion, {
    List<ScienceExchange> recentContext = const [],
  }) {
    var cleaned = normalizeScienceSpelling(
      rawQuestion.trim().replaceAll(RegExp(r'\s+'), ' '),
    );
    if (cleaned.isEmpty) return '';
    // Gently neutralize casual generic first-person general science questions if needed.
    cleaned = cleaned
        .replaceAll(RegExp(r'\bWhy do I\b', caseSensitive: false), 'Why do people')
        .replaceAll(RegExp(r'\bwhen I have my period\b', caseSensitive: false), 'during a period')
        .replaceAll(RegExp(r'\bon my period\b', caseSensitive: false), 'during a period')
        .replaceAll(RegExp(r'\bmy period\b', caseSensitive: false), 'a period')
        .replaceAll(RegExp(r'\bmy cycle\b', caseSensitive: false), 'a cycle');

    if (recentContext.isNotEmpty && !_explicitNonCycleContextRe.hasMatch(cleaned)) {
      final lastTopic =
          '${recentContext.last.question} ${recentContext.last.neutralTitle ?? ''}'.toLowerCase();
      final body = cleaned.replaceFirst(RegExp(r'[?.!]+$'), '').trim();
      if (lastTopic.contains('menstruat') || lastTopic.contains('period')) {
        if (RegExp(r'\binvolved\b', caseSensitive: false).hasMatch(body) &&
            !body.toLowerCase().contains(' in ')) {
          cleaned = '$body in menstruation';
        }
      }
    }

    if (cleaned.length > 1) {
      cleaned = '${cleaned[0].toUpperCase()}${cleaned.substring(1)}';
    }
    if (!cleaned.endsWith('?') && !cleaned.endsWith('.') && !cleaned.endsWith('!')) {
      cleaned = '$cleaned?';
    } else if (cleaned.endsWith('.')) {
      cleaned = '${cleaned.substring(0, cleaned.length - 1)}?';
    }
    return cleaned;
  }

  static String? findDuplicateTopicTitle(
    String question, {
    List<ScienceTopicCardData> existingCustom = const [],
  }) {
    final qTokens = _canonicalTokens(question);
    if (qTokens.isEmpty) return null;

    for (final existing in [...builtInTopics, ...existingCustom]) {
      final eTokens = _canonicalTokens(existing.question);
      if (eTokens.isEmpty) continue;
      final intersection = qTokens.intersection(eTokens).length;
      if (intersection == 0) continue;
      final union = qTokens.union(eTokens).length;
      final jaccard = intersection / union;
      final containment =
          intersection / (qTokens.length < eTokens.length ? qTokens.length : eTokens.length);
      if (jaccard >= 0.62 || (containment >= 0.85 && intersection >= 2)) {
        return existing.question;
      }
    }
    return null;
  }

  /// Deterministic classification gate: distinguishes broad educational cycle
  /// science from personal event queries, ambiguous fragments, or clinical triage.
  static ScienceEligibilityResult classifyQuestion(
    String rawQuestion, {
    List<ScienceTopicCardData> existingCustom = const [],
    List<ScienceExchange> recentContext = const [],
  }) {
    final trimmed = normalizeScienceSpelling(rawQuestion.trim());
    final words = trimmed.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (trimmed.length < 8 || words.length < 2) {
      return const ScienceEligibilityResult(
        isGeneralEducational: false,
        isCycleOrBodyRelevant: false,
        rejectionReason: 'Too brief or ambiguous to add as a reference topic.',
        neutralTitle: '',
      );
    }

    if (_clinicalOrDiagnosisRe.hasMatch(trimmed)) {
      return const ScienceEligibilityResult(
        isGeneralEducational: false,
        isCycleOrBodyRelevant: true,
        rejectionReason: 'Clinical or medication question, answered privately.',
        neutralTitle: '',
      );
    }

    if (_temporalEventRe.hasMatch(trimmed)) {
      return const ScienceEligibilityResult(
        isGeneralEducational: false,
        isCycleOrBodyRelevant: true,
        rejectionReason: 'Personal day-specific question, kept private.',
        neutralTitle: '',
      );
    }

    // Any "why were my / why did I / am I / should I / my pain ..." personal question stays private.
    if (_personalPronounRe.hasMatch(trimmed)) {
      return const ScienceEligibilityResult(
        isGeneralEducational: false,
        isCycleOrBodyRelevant: true,
        rejectionReason: 'Personal check-in question, kept private.',
        neutralTitle: '',
      );
    }

    final hasKeywordMatch = _cycleBodyRelevanceRe.hasMatch(trimmed);
    final isContextualFollowUp = recentContext.isNotEmpty &&
        _explanatoryFollowUpRe.hasMatch(trimmed) &&
        !RegExp(r'\b(weather|python|java|recipe|capital|movie|president|football)\b',
                caseSensitive: false)
            .hasMatch(trimmed);

    if (!hasKeywordMatch && !isContextualFollowUp) {
      return const ScienceEligibilityResult(
        isGeneralEducational: false,
        isCycleOrBodyRelevant: false,
        rejectionReason: 'Not clearly related to cycle or body physiology.',
        neutralTitle: '',
      );
    }

    final neutralTitle = toNeutralQuestionTitle(
      trimmed,
      recentContext: recentContext,
    );
    final dup = findDuplicateTopicTitle(
      neutralTitle,
      existingCustom: existingCustom,
    );

    return ScienceEligibilityResult(
      isGeneralEducational: true,
      isCycleOrBodyRelevant: true,
      neutralTitle: neutralTitle,
      duplicateOfTitle: dup,
    );
  }
}
