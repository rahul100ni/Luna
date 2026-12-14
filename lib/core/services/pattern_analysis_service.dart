import '../constants/phase_constants.dart';
import '../models/log_entry.dart';
import '../models/user_profile.dart';
import '../models/period_entry.dart';
import 'cycle_engine.dart';

/// Represents a single biomarker pattern discovered from historical logs
class DiscoveredPattern {
  final String id;
  final String title;
  final String category; // 'Energy', 'Mood', 'Symptoms', 'Nutrition', 'Rhythm'
  final String emoji;
  final String description;
  final String clinicalInsight;
  final String confidence; // 'Emerging', 'Confirmed', 'High Confidence'
  final List<int> cycleDays;
  final CyclePhase? associatedPhase;

  const DiscoveredPattern({
    required this.id,
    required this.title,
    required this.category,
    required this.emoji,
    required this.description,
    required this.clinicalInsight,
    required this.confidence,
    this.cycleDays = const [],
    this.associatedPhase,
  });
}

enum PatternEvaluationStatus {
  insufficientData,
  analyzedNoPattern,
  patternFound,
}

/// Comprehensive longitudinal intelligence profile built from user logs
class LongitudinalProfile {
  final int totalLogsAnalyzed;
  final int estimatedCyclesTracked;
  final int distinctPhasesWithData;
  final int energyLogsAnalyzed;
  final bool isCycleLengthUnknown;
  final double averageEnergy;
  final Map<CyclePhase, double> phaseEnergyAverages;
  final Map<CyclePhase, List<String>> dominantPhaseSymptoms;
  final List<DiscoveredPattern> patterns;
  final List<String> missingRequirements;
  final String aiContextDigest;

  const LongitudinalProfile({
    required this.totalLogsAnalyzed,
    required this.estimatedCyclesTracked,
    this.distinctPhasesWithData = 0,
    this.energyLogsAnalyzed = 0,
    this.isCycleLengthUnknown = false,
    required this.averageEnergy,
    required this.phaseEnergyAverages,
    required this.dominantPhaseSymptoms,
    required this.patterns,
    this.missingRequirements = const [],
    required this.aiContextDigest,
  });

  bool get hasSufficientData =>
      totalLogsAnalyzed >= 7 &&
      distinctPhasesWithData >= 2 &&
      !(isCycleLengthUnknown && estimatedCyclesTracked < 2);
  bool get hasPatterns => patterns.isNotEmpty;
  PatternEvaluationStatus get status {
    if (patterns.isNotEmpty) return PatternEvaluationStatus.patternFound;
    if (!hasSufficientData) return PatternEvaluationStatus.insufficientData;
    return PatternEvaluationStatus.analyzedNoPattern;
  }

  int get calibrationTarget => 7;
  double get calibrationProgress => (totalLogsAnalyzed / 7).clamp(0.0, 1.0);
}

class PatternAnalysisService {
  /// Analyzes all recorded logs against user cycle profile to extract longitudinal patterns
  static LongitudinalProfile analyze({
    required List<LogEntry> logs,
    required UserProfile profile,
    List<PeriodEntry>? periodHistory,
    DateTime? asOf,
    bool isCycleLengthUnknown = false,
  }) {
    // Only analyze logs that contain actual biomarker observations (mood, energy, sleep, flow, cramps, symptoms, notes).
    // Bare period anchor records (with only periodStarted = true) do NOT count as health check-ins.
    final biomarkerLogs = logs.where((e) => e.hasBiomarkerData).toList();
    if (biomarkerLogs.isEmpty) {
      return _emptyProfile(isCycleLengthUnknown: isCycleLengthUnknown);
    }

    final cycleLength = profile.averageCycleLength > 0 ? profile.averageCycleLength : 28;
    final totalLogs = biomarkerLogs.length;

    // 1. Group biomarker logs by phase
    final phaseLogs = <CyclePhase, List<LogEntry>>{
      CyclePhase.menstrual: [],
      CyclePhase.follicular: [],
      CyclePhase.ovulatory: [],
      CyclePhase.earlyLuteal: [],
      CyclePhase.lateLuteal: [],
    };
    final logCycleDay = <String, int>{};
    final logCycleStart = <String, DateTime>{};

    double energySum = 0;
    int energyCount = 0;
    for (final log in biomarkerLogs) {
      if (log.energyLevel != null) {
        energySum += log.energyLevel!;
        energyCount++;
      }
      final phase = CycleEngine.phaseForDate(
        log.date,
        profile,
        asOf: asOf,
        periodHistory: periodHistory,
        isCycleLengthUnknown: isCycleLengthUnknown,
      );
      if (phase != null) {
        phaseLogs[phase]?.add(log);
      }
      final ctx = CycleEngine.findCycleContext(log.date, profile, periodHistory);
      if (ctx != null) {
        final cycleStartCal = ctx.cycleStart.toCalendarDate();
        logCycleStart[log.id] = cycleStartCal;
        final d = log.date.toCalendarDate().calendarDaysDifference(cycleStartCal) + 1;
        if (d > 0) logCycleDay[log.id] = d;
      }
    }

    int countObservedCycles(Iterable<LogEntry> subset) {
      return subset.map((l) => logCycleStart[l.id]).whereType<DateTime>().toSet().length;
    }

    final averageEnergy = energyCount > 0 ? energySum / energyCount : 0.0;

    // 2. Compute phase energy averages (represent absence explicitly; never fake 3.0)
    final phaseEnergyAverages = <CyclePhase, double>{};
    for (final entry in phaseLogs.entries) {
      final energyLogs = entry.value.where((e) => e.energyLevel != null).toList();
      if (energyLogs.isNotEmpty) {
        final sum = energyLogs.fold<int>(0, (prev, e) => prev + e.energyLevel!);
        phaseEnergyAverages[entry.key] = sum / energyLogs.length;
      }
    }

    // 3. Compute dominant symptoms per phase
    final dominantPhaseSymptoms = <CyclePhase, List<String>>{};
    for (final entry in phaseLogs.entries) {
      final symptomCounts = <String, int>{};
      for (final log in entry.value) {
        for (final s in log.symptoms) {
          final trimmed = s.trim();
          if (trimmed.isNotEmpty) {
            symptomCounts[trimmed] = (symptomCounts[trimmed] ?? 0) + 1;
          }
        }
      }
      final sorted = symptomCounts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      dominantPhaseSymptoms[entry.key] = sorted.take(3).map((e) => e.key).toList();
    }

    // 4. Estimate cycles tracked accurately from period history gaps
    int estimatedCycles = 1;
    if (periodHistory != null && periodHistory.length >= 2) {
      final sortedPeriods = [...periodHistory]..sort((a, b) => a.startDate.compareTo(b.startDate));
      int validCycles = 0;
      for (int i = 1; i < sortedPeriods.length; i++) {
        final gap = sortedPeriods[i].startDate.calendarDaysDifference(sortedPeriods[i - 1].startDate);
        if (gap >= 14 && gap <= 60) validCycles++;
      }
      estimatedCycles = (validCycles + 1).clamp(1, 12);
    }

    // 5. Discover distinct personal patterns
    final patterns = <DiscoveredPattern>[];

    final lateLutealLogs = phaseLogs[CyclePhase.lateLuteal] ?? [];
    final follicularLogs = phaseLogs[CyclePhase.follicular] ?? [];
    final ovulatoryLogs = phaseLogs[CyclePhase.ovulatory] ?? [];
    final menstrualLogs = phaseLogs[CyclePhase.menstrual] ?? [];

    final distinctPhasesWithData = phaseLogs.values.where((l) => l.isNotEmpty).length;
    final calibratingCycleLength = isCycleLengthUnknown && estimatedCycles < 2;
    final missingRequirements = <String>[
      if (calibratingCycleLength)
        'Log another period start so Luna can confirm your cycle length',
      if (totalLogs < 7) 'Log ${7 - totalLogs} more daily wellness check-ins',
      if (distinctPhasesWithData < 2)
        'Log check-ins across at least 2 cycle phases ($distinctPhasesWithData/2 logged)',
    ];

    // Enforce rigorous threshold: Luna requires at least 7 biomarker logs across the cycle
    // spanning at least 2 distinct confirmed phases (and confirmed cycle length) before
    // declaring phase-based personal patterns.
    if (!calibratingCycleLength && totalLogs >= 7 && distinctPhasesWithData >= 2) {
      final lateLutealEnergyLogs = lateLutealLogs.where((e) => e.energyLevel != null).toList();
      final follicularEnergyLogs = follicularLogs.where((e) => e.energyLevel != null).toList();
      final ovulatoryEnergyLogs = ovulatoryLogs.where((e) => e.energyLevel != null).toList();
      final lateLutealEnergy = phaseEnergyAverages[CyclePhase.lateLuteal];
      final follicularEnergy = phaseEnergyAverages[CyclePhase.follicular];
      final ovulatoryEnergy = phaseEnergyAverages[CyclePhase.ovulatory];

      // Pattern A: Luteal Energy Crash (requires >= 3 late luteal & >= 2 follicular energy logs, and an actual drop)
      if (lateLutealEnergy != null &&
          follicularEnergy != null &&
          lateLutealEnergyLogs.length >= 3 &&
          follicularEnergyLogs.length >= 2) {
        if (lateLutealEnergy < follicularEnergy &&
            (follicularEnergy - lateLutealEnergy) >= 1.0) {
          final troughDays = lateLutealEnergyLogs
              .map((l) => logCycleDay[l.id])
              .whereType<int>()
              .toSet()
              .toList()
            ..sort();
          final troughCycles = countObservedCycles(lateLutealEnergyLogs);
          patterns.add(DiscoveredPattern(
            id: 'luteal_energy_trough',
            title: 'Late-Luteal Energy Trough',
            category: 'Energy',
            emoji: '📉',
            description: 'Your stamina drops in the late luteal phase (avg ${lateLutealEnergy.toStringAsFixed(1)}/5 vs ${follicularEnergy.toStringAsFixed(1)}/5 in follicular).',
            clinicalInsight: 'Rising progesterone and falling estrogen elevate basal body temperature and alter GABA receptors. This physiological shift calls for restorative pacing rather than pushing through.',
            confidence: troughCycles >= 2 && lateLutealEnergyLogs.length >= 4 ? 'Confirmed' : 'Emerging',
            cycleDays: troughDays.isNotEmpty
                ? troughDays
                : [cycleLength - 5, cycleLength - 4, cycleLength - 3, cycleLength - 2, cycleLength - 1],
            associatedPhase: CyclePhase.lateLuteal,
          ));
        }
      }

      // Pattern B: Estrogen Dopamine Surge (requires actual high energy in the described phase/days)
      if (ovulatoryEnergyLogs.length >= 2 &&
          ovulatoryEnergy != null &&
          ovulatoryEnergy >= 3.8) {
        final peakDays = ovulatoryEnergyLogs
            .where((l) => (l.energyLevel ?? 0) >= 4)
            .map((l) => logCycleDay[l.id])
            .whereType<int>()
            .toSet()
            .toList()
          ..sort();
        final peakCycles = countObservedCycles(ovulatoryEnergyLogs);
        final dayRange = peakDays.isEmpty
            ? 'the ovulatory window'
            : (peakDays.length == 1
                ? 'Day ${peakDays.first}'
                : 'Days ${peakDays.first}-${peakDays.last}');
        patterns.add(DiscoveredPattern(
          id: 'estrogen_dopamine_peak',
          title: 'Estrogen Peak Acceleration',
          category: 'Energy',
          emoji: '⚡',
          description: 'Pronounced stamina and focus across $dayRange (avg ${ovulatoryEnergy.toStringAsFixed(1)}/5 energy).',
          clinicalInsight: 'Estrogen sensitizes dopamine D2 receptors in the prefrontal cortex, enhancing focus, verbal memory, and metabolic efficiency.',
          confidence: peakCycles >= 2 && ovulatoryEnergyLogs.length >= 4 ? 'Confirmed' : 'Emerging',
          cycleDays: peakDays,
          associatedPhase: CyclePhase.ovulatory,
        ));
      } else if (follicularEnergyLogs.length >= 3 &&
          follicularEnergy != null &&
          follicularEnergy >= 3.8) {
        final peakDays = follicularEnergyLogs
            .where((l) => (l.energyLevel ?? 0) >= 4)
            .map((l) => logCycleDay[l.id])
            .whereType<int>()
            .toSet()
            .toList()
          ..sort();
        final peakCycles = countObservedCycles(follicularEnergyLogs);
        final dayRange = peakDays.isEmpty
            ? 'the follicular phase'
            : (peakDays.length == 1
                ? 'Day ${peakDays.first}'
                : 'Days ${peakDays.first}-${peakDays.last}');
        patterns.add(DiscoveredPattern(
          id: 'estrogen_dopamine_peak',
          title: 'Follicular Energy Rise',
          category: 'Energy',
          emoji: '⚡',
          description: 'Higher stamina and focus across $dayRange (avg ${follicularEnergy.toStringAsFixed(1)}/5 energy).',
          clinicalInsight: 'Rising estrogen in the follicular phase supports dopamine signaling, focus, and physical recovery.',
          confidence: peakCycles >= 2 && follicularEnergyLogs.length >= 4 ? 'Confirmed' : 'Emerging',
          cycleDays: peakDays,
          associatedPhase: CyclePhase.follicular,
        ));
      }

      // Pattern C: Late Luteal Mood Sensitivity (requires >= 3 late luteal logs & >= 2 sensitive logs)
      final sensitiveMoodEntries = lateLutealLogs
          .where((l) => l.mood == MoodLevel.struggling || l.mood == MoodLevel.low)
          .toList();
      final sensitiveMoodLogs = sensitiveMoodEntries.length;
      if (lateLutealLogs.length >= 3 && sensitiveMoodLogs >= 2 && (sensitiveMoodLogs / lateLutealLogs.length) >= 0.5) {
        final moodDays = sensitiveMoodEntries
            .map((l) => logCycleDay[l.id])
            .whereType<int>()
            .toSet()
            .toList()
          ..sort();
        final moodCycles = countObservedCycles(sensitiveMoodEntries);
        patterns.add(DiscoveredPattern(
          id: 'pms_mood_vulnerability',
          title: 'Premenstrual Emotional Sensitivity',
          category: 'Mood',
          emoji: '💜',
          description: 'A recurring shift toward emotional tenderness in late luteal ($sensitiveMoodLogs of ${lateLutealLogs.length} late luteal check-ins).',
          clinicalInsight: 'The acute drop in allopregnanolone alters GABA-A receptor plasticity, heightening emotional processing. Protecting boundaries and avoiding stimulants 4 days pre-bleed is profoundly protective.',
          confidence: moodCycles >= 2 && lateLutealLogs.length >= 5 ? 'Confirmed' : 'Emerging',
          cycleDays: moodDays.isNotEmpty
              ? moodDays
              : [cycleLength - 4, cycleLength - 3, cycleLength - 2, cycleLength - 1],
          associatedPhase: CyclePhase.lateLuteal,
        ));
      }

      // Pattern D: Cramp Velocity Pattern (report actual observed cramp days)
      final crampLogEntries = menstrualLogs.where(
        (l) => l.cramps == CrampLevel.moderate || l.cramps == CrampLevel.severe,
      ).toList();
      if (menstrualLogs.length >= 3 && crampLogEntries.length >= 2) {
        final crampDays = crampLogEntries
            .map((l) => logCycleDay[l.id])
            .whereType<int>()
            .toSet()
            .toList()
          ..sort();
        final crampCycles = countObservedCycles(crampLogEntries);
        final crampDayLabel = crampDays.length == 1
            ? 'Day ${crampDays.single}'
            : crampDays.last - crampDays.first + 1 == crampDays.length
                ? 'Days ${crampDays.first}-${crampDays.last}'
                : 'Days ${crampDays.join(", ")}';
        patterns.add(DiscoveredPattern(
          id: 'cramp_velocity',
          title: 'Cramping during bleeding',
          category: 'Symptoms',
          emoji: '🩸',
          description:
              'Uterine cramping clusters during $crampDayLabel of bleeding.',
          clinicalInsight:
              'These are the days you logged moderate or severe cramps. Does that match what you remember?',
          confidence: crampCycles >= 2 && menstrualLogs.length >= 5
              ? 'Confirmed'
              : 'Emerging',
          cycleDays: crampDays,
          associatedPhase: CyclePhase.menstrual,
        ));
      }

      // Pattern E: Sugar & Craving Marker (requires >= 10 total logs & >= 2 luteal cravings)
      final lutealCravingEntries = lateLutealLogs.where(
        (l) => l.symptoms.any((s) => s.toLowerCase().contains('crav') || s.toLowerCase().contains('sweet') || s.toLowerCase().contains('choc')),
      ).toList();
      final lutealCravingLogs = lutealCravingEntries.length;
      if (totalLogs >= 10 && lutealCravingLogs >= 2) {
        final cravingCycles = countObservedCycles(lutealCravingEntries);
        final observed = lutealCravingEntries
            .map((e) => logCycleDay[e.id])
            .whereType<int>()
            .toSet()
            .toList()
          ..sort();
        final days = observed.length == 1
            ? 'day ${observed.single}'
            : 'days ${observed.join(", ")}';
        patterns.add(DiscoveredPattern(
          id: 'magnesium_sugar_craving',
          title: 'Cravings across your cycle',
          category: 'Nutrition',
          emoji: '🍫',
          description: 'You logged cravings on cycle $days.',
          clinicalInsight: 'Have you noticed that timing in other cycles too?',
          confidence: cravingCycles >= 2 && lutealCravingLogs >= 4 ? 'Confirmed' : 'Emerging',
          cycleDays: observed,
          associatedPhase: CyclePhase.lateLuteal,
        ));
      }
    }

    // 6. Build AI Context Digest for DeepSeek System Prompt
    final digestBuffer = StringBuffer();
    digestBuffer.writeln('LONGITUDINAL BIOMARKER DISCOVERIES & PERSONALIZED PATTERNS:');
    digestBuffer.writeln('- Total Health Logs Analyzed: $totalLogs across ~$estimatedCycles cycle(s)');
    if (energyCount > 0) {
      digestBuffer.writeln('- Overall Energy Baseline: ${averageEnergy.toStringAsFixed(1)}/5 ($energyCount energy logs)');
      final phaseParts = <String>[
        for (final p in [
          CyclePhase.follicular,
          CyclePhase.ovulatory,
          CyclePhase.lateLuteal,
          CyclePhase.menstrual,
        ])
          if (phaseEnergyAverages.containsKey(p))
            '${p.name}: ${phaseEnergyAverages[p]!.toStringAsFixed(1)}/5',
      ];
      if (phaseParts.isNotEmpty) {
        digestBuffer.writeln('- Energy By Phase: ${phaseParts.join(' | ')}');
      }
    } else {
      digestBuffer.writeln('- Overall Energy Baseline: Not yet logged');
    }

    if (dominantPhaseSymptoms.isNotEmpty) {
      digestBuffer.writeln('- Frequently Recurring Symptoms by Phase:');
      for (final entry in dominantPhaseSymptoms.entries) {
        if (entry.value.isNotEmpty) {
          digestBuffer.writeln('  * ${entry.key.name}: ${entry.value.join(', ')}');
        }
      }
    }

    digestBuffer.writeln('- Verified Personal Behavioral & Physiological Patterns:');
    if (patterns.isEmpty) {
      if (calibratingCycleLength || totalLogs < 7 || distinctPhasesWithData < 2) {
        digestBuffer.writeln(
          '  * Calibration in progress ($totalLogs/7 check-ins, $distinctPhasesWithData/2 cycle phases). ${missingRequirements.join("; ")}. No recurring hormonal deviations confirmed yet.',
        );
      } else {
        digestBuffer.writeln(
          '  * Evaluated $totalLogs check-ins across $distinctPhasesWithData cycle phases; readings appear steady so far with no recurring hormonal dips or spikes crossing pattern thresholds yet.',
        );
      }
    } else {
      for (final p in patterns) {
        digestBuffer.writeln('  * [${p.category}] ${p.title} (${p.confidence}): ${p.description}');
      }
    }

    digestBuffer.writeln();
    digestBuffer.writeln('EXECUTIVE PERSONALIZATION MANDATE FOR LUNA:');
    digestBuffer.writeln('1. Speak with intimate memory of her documented history. You are NOT a textbook; you are HER personal companion who has tracked her for $totalLogs days.');
    digestBuffer.writeln('2. Directly cite her known tendencies whenever relevant (e.g., "Looking back at your past cycles, Day $cycleLength is consistently when your energy dips like this..." or "Your pattern shows high estrogen sensitivity...").');
    digestBuffer.writeln('3. Contrast her current feeling with her personal average. If she is struggling today, remind her that this is a recognized milestone in her rhythm and tell her exactly when her surge usually returns.');
    digestBuffer.writeln('4. NEVER offer cookie-cutter or robotic generic advice.');

    return LongitudinalProfile(
      totalLogsAnalyzed: totalLogs,
      estimatedCyclesTracked: estimatedCycles,
      distinctPhasesWithData: distinctPhasesWithData,
      energyLogsAnalyzed: energyCount,
      isCycleLengthUnknown: isCycleLengthUnknown,
      averageEnergy: averageEnergy,
      phaseEnergyAverages: phaseEnergyAverages,
      dominantPhaseSymptoms: dominantPhaseSymptoms,
      patterns: patterns,
      missingRequirements: missingRequirements,
      aiContextDigest: digestBuffer.toString(),
    );
  }

  static LongitudinalProfile _emptyProfile({bool isCycleLengthUnknown = false}) {
    return LongitudinalProfile(
      totalLogsAnalyzed: 0,
      estimatedCyclesTracked: 0,
      distinctPhasesWithData: 0,
      energyLogsAnalyzed: 0,
      isCycleLengthUnknown: isCycleLengthUnknown,
      averageEnergy: 0.0,
      phaseEnergyAverages: const {},
      dominantPhaseSymptoms: const {},
      patterns: const [],
      missingRequirements: const [
        'Log at least 7 daily wellness check-ins',
        'Check in across at least 2 cycle phases',
      ],
      aiContextDigest: 'No historical health logs recorded yet. This is her initial check-in session.',
    );
  }
}
