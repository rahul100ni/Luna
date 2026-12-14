import 'cycle_engine.dart';

/// Intelligent natural language extractor for cycle, period, and biomarker dates in conversational chat.
class DateTargetResult {
  final DateTime date;
  final bool isFuture;
  final bool isExplicit;
  final int? relativeDaysAgo;
  final String? futureSummary;

  const DateTargetResult({
    required this.date,
    this.isFuture = false,
    this.isExplicit = false,
    this.relativeDaysAgo,
    this.futureSummary,
  });
}

class PeriodDateExtractor {
  static const _monthMap = {
    'jan': 1, 'january': 1,
    'feb': 2, 'february': 2,
    'mar': 3, 'march': 3,
    'apr': 4, 'april': 4,
    'may': 5,
    'jun': 6, 'june': 6,
    'jul': 7, 'july': 7,
    'aug': 8, 'august': 8,
    'sep': 9, 'sept': 9, 'september': 9,
    'oct': 10, 'october': 10,
    'nov': 11, 'november': 11,
    'dec': 12, 'december': 12,
  };

  static const _wordNumbers = {
    'one': 1, 'first': 1, '1st': 1,
    'two': 2, 'second': 2, '2nd': 2,
    'three': 3, 'third': 3, '3rd': 3,
    'four': 4, 'fourth': 4, 'forth': 4, '4th': 4,
    'five': 5, 'fifth': 5, '5th': 5,
    'six': 6, 'sixth': 6, '6th': 6,
    'seven': 7, 'seventh': 7, '7th': 7,
    'eight': 8, 'eighth': 8, '8th': 8,
    'nine': 9, 'ninth': 9, '9th': 9,
    'ten': 10, 'tenth': 10, '10th': 10,
  };

  static const _weekdayMap = {
    'monday': DateTime.monday,
    'mon': DateTime.monday,
    'tuesday': DateTime.tuesday,
    'tue': DateTime.tuesday,
    'wednesday': DateTime.wednesday,
    'wed': DateTime.wednesday,
    'thursday': DateTime.thursday,
    'thu': DateTime.thursday,
    'friday': DateTime.friday,
    'fri': DateTime.friday,
    'saturday': DateTime.saturday,
    'sat': DateTime.saturday,
    'sunday': DateTime.sunday,
    'sun': DateTime.sunday,
  };

  static const _devanagariMonths = {
    'जनवरी': 1,
    'फ़रवरी': 2,
    'फरवरी': 2,
    'मार्च': 3,
    'अप्रैल': 4,
    'मई': 5,
    'जून': 6,
    'जुलाई': 7,
    'अगस्त': 8,
    'सितंबर': 9,
    'सितम्बर': 9,
    'अक्टूबर': 10,
    'नवंबर': 11,
    'नवम्बर': 11,
    'दिसंबर': 12,
    'दिसम्बर': 12,
  };

  static bool _hasUnicodeToken(String text, List<String> tokens) {
    for (final t in tokens) {
      final escaped = RegExp.escape(t);
      if (RegExp('(?:^|[\\s,।.!?;:()"\'])$escaped(?=\$|[\\s,।.!?;:()"\'])')
          .hasMatch(text)) {
        return true;
      }
    }
    return false;
  }

  static bool _isFutureHindiContext(String lower) => RegExp(
        r'(?:हों?गा|हों?गी|हों?गे|आएगा|आएगी|आने\s+वाला|kal\s+(?:hoga|hogi|aayega|aayegi|shuru\s+hoga)|parso\s+(?:hoga|aayega))',
        caseSensitive: false,
      ).hasMatch(lower);

  /// Checks whether text contains period, bleeding, or cycle adjustment context.
  /// Tightened: standalone verbs like "started", "got", "was on", "began" only
  /// count as period context when paired with a period/cycle/bleed noun.
  static bool hasPeriodContext(String text) {
    final lower = text.toLowerCase().trim();

    if (lower.contains('पीरियड') ||
        lower.contains('ब्लीडिंग') ||
        lower.contains('महावारी') ||
        lower.contains('माहवारी')) {
      return true;
    }
    if (RegExp(
      r'\b(?:period\s+(?:aa\s+(?:gaya|gaye|gayi)|aaya|shuru|khatam|band)|mahavari|mahwari)\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return true;
    }

    // Unconditional period/cycle/bleed nouns - always period context
    if (RegExp(
      r'\b(periods?|cycles?|bleeds?|bleeding|menstrua|spotting|flow|pads?|tampons?|cups?)\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return true;
    }

    // Start / began / got / came -- only counts as period context when EITHER:
    // (a) a period/cycle/bleed noun is also present (e.g. "my period started", "got my period"), OR
    // (b) a date/time expression is present alongside (e.g. "started on 15 sep", "began yesterday",
    //     "it actually began the day before yesterday") -- unambiguous period-date correction intent.
    // Standalone non-date uses ("I started feeling better", "it got better") do NOT trigger this.
    if (RegExp(
      r'\b(started|began|begun|it\s*was\s*on|was\s*on|got|came)\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      // Allow if period/cycle/bleed noun is present
      if (RegExp(
        r'\b(periods?|cycles?|bleeds?|bleeding|menstrua|spotting|flow)\b',
        caseSensitive: false,
      ).hasMatch(lower)) {
        return true;
      }
      // Allow if a date/time expression accompanies the verb (date-correction intent)
      if (RegExp(
        r'\b(yesterday|today|the\s+day\s+before|days?\s+ago|\d+\s+days?\s+ago|last\s+week|'
        r'jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec|'
        r'\d{1,2}(st|nd|rd|th)?)\b',
        caseSensitive: false,
      ).hasMatch(lower)) {
        return true;
      }
    }


    // Explicit date-correction commands - always period context
    if (RegExp(
      r'\b(start\s*date|starting\s*date|change\s*date|fix\s*date|update\s*date|wrong\s*date|logged\s*wrong|wrong\s*day|wrong\s*here)\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return true;
    }

    // Day + number patterns - cycle day reference
    if (RegExp(
      r'\bday\s*\d+\b|\b\d+(?:st|nd|rd|th)?\s+day\b|\bday\s*(?:one|two|three|four|five|six|seven|eight|nine|ten)\b|\b(?:first|second|third|fourth|forth|fifth|sixth|seventh|eighth|ninth|tenth)\s+day\b|\bshows?\s+day\b|\bsays?\s+day\b|\bdisplaying\s+day\b|\bstill\s+day\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return true;
    }

    // "update it" / "change it" / "fix it" only count when paired with cycle/date/period nouns nearby
    if (RegExp(r'\b(update\s+it|change\s+it|fix\s+it|correct\s+it)\b').hasMatch(lower)) {
      if (RegExp(r'\b(period|cycle|date|day\s*\d|start)\b').hasMatch(lower)) {
        return true;
      }
    }

    // "last period", "it was on" only when near period/cycle words
    if (RegExp(r'\blast\s*period\b').hasMatch(lower)) return true;

    return false;
  }



  /// Checks if user text is reporting a discrepancy between the app's displayed day and reality,
  /// e.g. "it shows day 1 here", "it's still day 1", "still day 1", "why does it show day 1", "says day 1 on top".
  static bool isDiscrepancyReport(String text) {
    final lower = text.toLowerCase().trim();
    return RegExp(
      r'\b(?:it\x27s\s+still|its\s+still|it\s+is\s+still|why\s+is\s+it\s+still|still|stuck\s+on|shows?|still\s+shows?|why\s+does\s+it\s+show|showing|reads?|says?)\s+(?:on\s+)?day\s*\d+\b',
      caseSensitive: false,
    ).hasMatch(lower) || RegExp(
      r'\bday\s*\d+\s+(?:here|on\s+my\s+(?:screen|end|phone|top)|at\s+the\s+top)\b',
      caseSensitive: false,
    ).hasMatch(lower) || RegExp(
      r'\bwhy\s+(?:is\s+it|does\s+it\s+say|does\s+it\s+show)\s+(?:still\s+)?(?:on\s+)?day\s*\d+\b',
      caseSensitive: false,
    ).hasMatch(lower);
  }

  /// Searches recent messages in reverse order to locate the most recently stated cycle day.
  /// Used for resolving discrepancy complaints (e.g. when user says "it shows day 1 here" after saying "dude day 4").
  static int? findRecentCycleDay(List<String> messages) {
    for (int i = messages.length - 1; i >= 0; i--) {
      final text = messages[i];
      if (isDiscrepancyReport(text)) continue;
      final day = extractCycleDay(text);
      if (day != null && day >= 1 && day <= 60) {
        return day;
      }
    }
    return null;
  }

  /// Extracts target date for ANY conversational log or biomarker mention (today, past, or future).
  static DateTargetResult extractTargetDate(String text, {DateTime? referenceDate}) {
    final now = referenceDate ?? DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final lower = text.toLowerCase().trim();

    // 1. Future markers: tomorrow, day after tomorrow, in N days, next week
    if (RegExp(r'\b(day\s+after\s+tomorrow)\b').hasMatch(lower)) {
      final d = today.addCalendarDays(2);
      return DateTargetResult(date: d, isFuture: true, isExplicit: true, futureSummary: 'in 2 days');
    }
    if (RegExp(r'\b(tomorrow)\b').hasMatch(lower)) {
      final d = today.addCalendarDays(1);
      return DateTargetResult(date: d, isFuture: true, isExplicit: true, futureSummary: 'tomorrow');
    }
    final inDaysMatch = RegExp(r'\bin\s+(\d+|one|two|three|four|five|six|seven)\s+days?\b').firstMatch(lower);
    if (inDaysMatch != null) {
      final token = inDaysMatch.group(1)!;
      final n = int.tryParse(token) ?? _wordNumbers[token] ?? 1;
      final d = today.addCalendarDays(n);
      return DateTargetResult(date: d, isFuture: true, isExplicit: true, futureSummary: 'in $n days');
    }
    if (RegExp(r'\b(next\s+week)\b').hasMatch(lower)) {
      final d = today.addCalendarDays(7);
      return DateTargetResult(date: d, isFuture: true, isExplicit: true, futureSummary: 'next week');
    }

    // 2. Relative: day before yesterday / parso
    if (_hasUnicodeToken(lower, const ['परसों']) ||
        RegExp(r'\b(day\s+before\s+yesterday|parso)\b').hasMatch(lower)) {
      final futureHindi = _isFutureHindiContext(lower);
      final d = today.addCalendarDays(futureHindi ? 2 : -2);
      return DateTargetResult(date: d, isFuture: futureHindi, isExplicit: true, relativeDaysAgo: futureHindi ? null : 2);
    }

    // 3. Relative: yesterday / kal / kl
    if (_hasUnicodeToken(lower, const ['कल']) ||
        RegExp(r'\b(yesterday|kl|kal)\b').hasMatch(lower)) {
      final futureHindi = _isFutureHindiContext(lower);
      final d = today.addCalendarDays(futureHindi ? 1 : -1);
      return DateTargetResult(date: d, isFuture: futureHindi, isExplicit: true, relativeDaysAgo: futureHindi ? null : 1);
    }

    // 3b. Hindi N days ago: "3 दिन पहले"
    final hindiDaysAgo = RegExp(r'(\d+)\s*दिन\s*पहले').firstMatch(lower);
    if (hindiDaysAgo != null) {
      final n = int.tryParse(hindiDaysAgo.group(1)!);
      if (n != null && n > 0 && n <= 365) {
        final d = today.addCalendarDays(-n);
        return DateTargetResult(date: d, isFuture: false, isExplicit: true, relativeDaysAgo: n);
      }
    }

    // 4. Relative: a couple / few days ago
    if (RegExp(r'\b(a\s+couple(?:\s+of)?\s+days?\s+(?:ago|back|prior|earlier))\b').hasMatch(lower)) {
      final d = today.addCalendarDays(-2);
      return DateTargetResult(date: d, isFuture: false, isExplicit: true, relativeDaysAgo: 2);
    }
    if (RegExp(r'\b(a\s+few\s+days?\s+(?:ago|back|prior|earlier))\b').hasMatch(lower)) {
      final d = today.addCalendarDays(-3);
      return DateTargetResult(date: d, isFuture: false, isExplicit: true, relativeDaysAgo: 3);
    }
    if (RegExp(r'\b(?:a\s+week\s+ago|1\s+week\s+ago|last\s+week)\b').hasMatch(lower)) {
      final d = today.addCalendarDays(-7);
      return DateTargetResult(date: d, isFuture: false, isExplicit: true, relativeDaysAgo: 7);
    }

    // 5. Relative: N days ago / N days back / word numbers
    final daysAgoMatch = RegExp(r'\b(\d+|one|two|three|four|five|six|seven|eight|nine|ten)\s+days?\s+(?:ago|back|prior|earlier)\b').firstMatch(lower);
    if (daysAgoMatch != null) {
      final token = daysAgoMatch.group(1) ?? '';
      int? n = int.tryParse(token);
      n ??= _wordNumbers[token];
      if (n != null && n > 0 && n <= 365) {
        final d = today.addCalendarDays(-n);
        return DateTargetResult(date: d, isFuture: false, isExplicit: true, relativeDaysAgo: n);
      }
    }

    // 6. Weekday match: "last friday", "on monday"
    final weekdayMatch = RegExp(r'\b(?:last\s+|on\s+)(monday|tuesday|wednesday|thursday|friday|saturday|sunday|mon|tue|wed|thu|fri|sat|sun)\b').firstMatch(lower);
    if (weekdayMatch != null) {
      final targetWeekday = _weekdayMap[weekdayMatch.group(1)!];
      if (targetWeekday != null) {
        int daysBack = (now.weekday - targetWeekday) % 7;
        if (daysBack <= 0) daysBack += 7;
        final d = today.addCalendarDays(-daysBack);
        return DateTargetResult(date: d, isFuture: false, isExplicit: true, relativeDaysAgo: daysBack);
      }
    }

    // 7. Explicit calendar date: e.g. "on the 20th", "Sep 20", "20th september"
    final exactDate = _parseExactCalendarDate(lower, today);
    if (exactDate != null) {
      final isFuture = exactDate.isAfter(today);
      return DateTargetResult(date: exactDate, isFuture: isFuture, isExplicit: true);
    }

    // 8. Explicit today mentions
    if (_hasUnicodeToken(lower, const ['आज']) ||
        RegExp(r'\b(today|tonight|this\s+morning|right\s+now|currently|aaj)\b').hasMatch(lower)) {
      return DateTargetResult(date: today, isFuture: false, isExplicit: true, relativeDaysAgo: 0);
    }

    // Default to today (implicit)
    return DateTargetResult(date: today, isFuture: false, isExplicit: false, relativeDaysAgo: 0);
  }

  /// Extracts cycle day number from user text in ANY conversational style
  /// (e.g. "dude day 4", "today is day 4", "day 4", "its day 4", "4th day of period", "im on day 4").
  /// Returns null if the text is reporting an erroneous display (e.g. "it shows day 1 here")
  /// unless an intended target day is explicitly mentioned (e.g. "it shows day 1 but today is day 4").
  static int? extractCycleDay(String text) {
    final lower = text.toLowerCase().trim();
    // A day number qualified by a non-cycle topic is not a period instruction.
    if (RegExp(
            r'\b(?:day\s+(?:\d+|\w+)|\d+(?:st|nd|rd|th)\s+day)\s+(?:of|on|into)\s+(?!(?:(?:my|the|this|our|a)\s+)?(?:cycle|period|bleed|menstru)\w*\b)')
        .hasMatch(lower)) {
      return null;
    }
    // Check if there is a discrepancy phrase like "it shows day 1" or "why does it show day 1"
    final hasDiscrepancy = isDiscrepancyReport(lower);
    if (hasDiscrepancy) {
      // Check if user specified their actual intended day in the same sentence:
      // e.g. "it shows day 1 here but today is day 4", "it shows day 1 should be day 4",
      // "why is it showing day 1 still when I'm day 4", "actually on day 4"
      final correctionMatch = RegExp(
        r'\b(?:but|should\s+be|actually|make\s+it|set\s+to|today\s+is|it\x27s|its|i\s+am\s+on|im\s+on|i\x27m\s+on|when\s+i\s*\x27?m|when\s+i\s+am|actually\s+on|i\s+am\s+actually|im\s+actually|its\s+actually)\s+(?:day\s+)?(\d+|first|1st|second|2nd|third|3rd|fourth|forth|4th|fifth|5th|sixth|6th|seventh|7th|eighth|8th|ninth|9th|tenth|10th)\b',
      ).firstMatch(lower);
      if (correctionMatch != null) {
        final token = correctionMatch.group(1)!;
        return int.tryParse(token) ?? _wordNumbers[token];
      }
      return null;

    }

    // Pattern A: "day 4", "dude day 4", "its day 4", "it is day 4", "today is day 4", "im on day 4", "make it day 4", "day 4 of period"
    final dayNumMatch = RegExp(
      r'\bday\s+(\d+|one|two|three|four|five|six|seven|eight|nine|ten)\b',
    ).firstMatch(lower);
    if (dayNumMatch != null) {
      final token = dayNumMatch.group(1)!;
      return int.tryParse(token) ?? _wordNumbers[token];
    }

    // Pattern B: "4th day", "my 4th day", "today is my 4th day", "fourth day of cycle", "on my 4th day", "forth day"
    final ordinalDayMatch = RegExp(
      r'\b(\d+|first|1st|second|2nd|third|3rd|fourth|forth|4th|fifth|5th|sixth|6th|seventh|7th|eighth|8th|ninth|9th|tenth|10th)\s+day\b',
    ).firstMatch(lower);
    if (ordinalDayMatch != null) {
      final token = ordinalDayMatch.group(1)!;
      return int.tryParse(token) ?? _wordNumbers[token];
    }

    // Pattern C: "i am on 4", "im on 4", "today is 4", "currently on 4"
    final onNumMatch = RegExp(
      r'\b(?:i\s+am\s+on|im\s+on|i\x27m\s+on|currently\s+on|currently|today\s+is|it\x27s|its)\s+(\d+)(?:st|nd|rd|th)?\b(?!\s*(?:out\s+of|/|%|hours?|hrs?|mg|pills?|tablets?|days?\s+ago))',
    ).firstMatch(lower);
    if (onNumMatch != null) {
      final n = int.tryParse(onNumMatch.group(1)!);
      if (n != null && n >= 1 && n <= 60) return n;
    }

    return null;
  }

  /// Extracts period start date from conversational user text.
  /// Returns null if no period-related date intent is found.
  static DateTime? extractDate(String text, {DateTime? referenceDate}) {
    final now = referenceDate ?? DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    if (!hasPeriodContext(text)) return null;

    // Discrepancy report guard: "it's still day 1", "why does it show day 1" must NEVER extract Day 1
    if (isDiscrepancyReport(text)) {
      final correctedDay = extractCycleDay(text);
      if (correctedDay != null) {
        return today.addCalendarDays(-(correctedDay - 1));
      }
      return null;
    }

    // 1. If user explicitly provided a past date/relative marker for when period/Day 1 was (e.g. "yesterday", "3 days ago", "on the 20th")
    final target = extractTargetDate(text, referenceDate: referenceDate);
    if (target.isExplicit && !target.isFuture && (target.relativeDaysAgo == null || target.relativeDaysAgo! > 0)) {
      return target.date;
    }

    // 2. Check if user specified their cycle day: "today is my 4th day", "dude day 4" -> period started (cycleDay - 1) days ago!
    final cycleDay = extractCycleDay(text);
    if (cycleDay != null && cycleDay >= 1 && cycleDay <= 60) {
      return today.addCalendarDays(-(cycleDay - 1));
    }

    // 3. Fallback to explicit target if any
    if (target.isExplicit && !target.isFuture) {
      return target.date;
    }

    return null;
  }

  static DateTime? _strictCalendarDate(int year, int month, int day) {
    final d = DateTime(year, month, day);
    if (d.year == year && d.month == month && d.day == day) return d;
    return null;
  }

  static DateTime? _parseExactCalendarDate(String lower, DateTime today) {
    // Pattern: Month Name + Day (e.g. "Sep 18", "September 18th", "September 20th 2026")
    final monthDayMatch = RegExp(
      r'\b(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t|tember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\s+(\d{1,2})(?:st|nd|rd|th)?(?:\s*,?\s*(\d{4}))?\b',
    ).firstMatch(lower);

    if (monthDayMatch != null) {
      final mStr = monthDayMatch.group(1)!;
      final dStr = monthDayMatch.group(2)!;
      final yStr = monthDayMatch.group(3);
      final m = _monthMap[mStr];
      final d = int.tryParse(dStr);
      if (m != null && d != null && d >= 1 && d <= 31) {
        int y = yStr != null ? (int.tryParse(yStr) ?? today.year) : today.year;
        DateTime? candidate = _strictCalendarDate(y, m, d);
        if (candidate == null) return null;
        if (yStr == null && candidate.isAfter(today)) {
          candidate = _strictCalendarDate(y - 1, m, d);
        }
        return candidate;
      }
    }

    // Pattern: Day + Month Name (e.g. "18th September", "20th september 2026")
    final dayMonthMatch = RegExp(
      r'\b(\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t|tember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)(?:\s*,?\s*(\d{4}))?\b',
    ).firstMatch(lower);

    if (dayMonthMatch != null) {
      final dStr = dayMonthMatch.group(1)!;
      final mStr = dayMonthMatch.group(2)!;
      final yStr = dayMonthMatch.group(3);
      final m = _monthMap[mStr];
      final d = int.tryParse(dStr);
      if (m != null && d != null && d >= 1 && d <= 31) {
        int y = yStr != null ? (int.tryParse(yStr) ?? today.year) : today.year;
        DateTime? candidate = _strictCalendarDate(y, m, d);
        if (candidate == null) return null;
        if (yStr == null && candidate.isAfter(today)) {
          candidate = _strictCalendarDate(y - 1, m, d);
        }
        return candidate;
      }
    }

    // Numeric format: ISO YYYY-MM-DD first, then DD/MM or DD-MM or DD.MM.YYYY
    // Avoid misclassifying ratings like "energy 2/5" or floats like "7.5 hours" as dates.
    final isoMatch = RegExp(r'\b(\d{4})-(\d{1,2})-(\d{1,2})\b').firstMatch(lower);
    if (isoMatch != null) {
      final y = int.tryParse(isoMatch.group(1)!);
      final m = int.tryParse(isoMatch.group(2)!);
      final d = int.tryParse(isoMatch.group(3)!);
      if (y != null && m != null && d != null && m >= 1 && m <= 12 && d >= 1 && d <= 31) {
        return _strictCalendarDate(y, m, d);
      }
    }

    // Pattern: Day of current/previous month (e.g. "started on the 18th", "was on 15th", "change date to 18")
    final dayOnlyMatch = RegExp(
      r'\b(?:on\s+the\s+|to\s+the\s+|date\s+to\s+(?:the\s+)?|(?:on|to)\s+(?=\d{1,2}(?:st|nd|rd|th)\b))(\d{1,2})(?:st|nd|rd|th)?\b(?!\s*(?:days?|hours?|hrs?|mins?|minutes?|mg|tablets?|pills?|out\s+of|/|%|energy|times?))',
    ).firstMatch(lower);

    if (dayOnlyMatch != null) {
      final d = int.tryParse(dayOnlyMatch.group(1)!);
      if (d != null && d >= 1 && d <= 31) {
        int m = today.month;
        int y = today.year;
        if (d > today.day) {
          m = m - 1;
          if (m < 1) {
            m = 12;
            y = y - 1;
          }
        }
        return _strictCalendarDate(y, m, d);
      }
    }

    // Devanagari Day + Month (e.g. "5 नवंबर", "10 अक्टूबर")
    for (final entry in _devanagariMonths.entries) {
      final mDeva = RegExp('(\\d{1,2})\\s*${RegExp.escape(entry.key)}(?:\\s+(\\d{4}))?')
          .firstMatch(lower);
      if (mDeva != null) {
        final d = int.tryParse(mDeva.group(1)!);
        final yStr = mDeva.group(2);
        if (d != null && d >= 1 && d <= 31) {
          int y = yStr != null ? (int.tryParse(yStr) ?? today.year) : today.year;
          DateTime? candidate = _strictCalendarDate(y, entry.value, d);
          if (candidate == null) return null;
          if (yStr == null && candidate.isAfter(today)) {
            candidate = _strictCalendarDate(y - 1, entry.value, d);
          }
          return candidate;
        }
      }
    }

    // Numeric format: DD/MM or DD-MM or DD/MM/YYYY or DD.MM.YYYY
    final numericMatches = RegExp(
      r'\b(\d{1,2})[/\-](\d{1,2})(?:[/\-](\d{2,4}))?\b|\b(\d{1,2})\.(\d{1,2})\.(\d{2,4})\b',
    ).allMatches(lower);
    for (final numericMatch in numericMatches) {
      final dStr = numericMatch.group(1) ?? numericMatch.group(4);
      final mStr = numericMatch.group(2) ?? numericMatch.group(5);
      final yStr = numericMatch.group(3) ?? numericMatch.group(6);
      final d = int.tryParse(dStr ?? '');
      final m = int.tryParse(mStr ?? '');
      if (d != null && m != null && m >= 1 && m <= 12 && d >= 1 && d <= 31) {
        if (yStr == null && m == 5 && d >= 1 && d <= 5) {
          final prefix = lower.substring(0, numericMatch.start);
          final suffix = lower.substring(numericMatch.end);
          final looksLikeScore = RegExp(
            r'\b(?:energy|level|mood|pain|cramp|sleep|score|rating|rated)\b',
          ).hasMatch(prefix) ||
              RegExp(r'^\s*(?:energy|out\s+of|rating|score)\b').hasMatch(suffix);
          if (looksLikeScore &&
              !RegExp(r'\b(?:on|date|started|ended|stopped)\s*$').hasMatch(prefix.trimRight())) {
            continue;
          }
        }
        int y = yStr != null ? (int.tryParse(yStr) ?? today.year) : today.year;
        if (y < 100) y += 2000;
        DateTime? candidate = _strictCalendarDate(y, m, d);
        if (candidate == null) return null;
        if (yStr == null && candidate.isAfter(today)) {
          candidate = _strictCalendarDate(y - 1, m, d);
        }
        return candidate;
      }
    }

    return null;
  }

  /// Checks if user text indicates that their period stopped or was shorter.
  static bool hasPeriodStopIntent(String text) {
    final lower = text.toLowerCase().trim();
    if (RegExp(
      r'(?:पीरियड्स?[^.!?\n।]*?(?:खत्म|बंद|रुक)|ब्लीडिंग[^.!?\n।]*?(?:खत्म|बंद|रुक)|(?:खत्म|बंद)\s+(?:हुआ|हुई|गया|गई|हो\s+गया|हो\s+गई))',
    ).hasMatch(lower)) {
      return true;
    }
    if (RegExp(
      r'\b(?:periods?\s+(?:khatam|band|ruk)|bleeding\s+(?:khatam|band|ruk\s*(?:gayi|gai|gya)))\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return true;
    }
    return RegExp(
      r'\b(period\s+(?:has\s+)?stopped|periods?\s+(?:has\s+)?stopped|period\s+(?:has\s+)?ended|periods?\s+(?:has\s+)?ended|bleeding\s+(?:has\s+)?ended|period\s+is\s+over|periods?\s+are\s+over|periods?\s+(?:were|was)\s+only|(?:were|was)\s+(?:my\s+)?periods?\s+only|off\s+my\s+cycle|stopped\s+bleeding|bleeding\s+stopped|no\s+more\s+flow|flow\s+stopped|period\s+finished|periods?\s+finished|bleeding\s+finished|done\s+with\s+my\s+period|my\s+period\s+(?:is\s+)?done|period\s+(?:is\s+)?done|i\x27m\s+not\s+bleeding|im\s+not\s+bleeding|no\s+more\s+bleeding|not\s+bleeding\s+anymore|cycle\s+(?:is\s+)?over|period\s+ended\s+(?:yesterday|today|on)|it\s+ended\s+(?:yesterday|today|on)|ended\s+yesterday|ended\s+today)\b',
      caseSensitive: false,
    ).hasMatch(lower);
  }

  /// Checks if user text is an explicit direct imperative command or assertion to set or correct period/cycle start date,
  /// meaning the user explicitly ordered "update ...", "change ...", "set ...", "correct ...", or asserted their day ("dude day 4", "today is day 4").
  static bool isDirectCorrectionCommand(String text) {
    final lower = text.toLowerCase().trim();
    if (RegExp(r'\b(update|change|set|correct|fix|redo|force|override)\s*it\b').hasMatch(lower)) {
      return true;
    }
    if (RegExp(r'^(?:please\s+)?(update|change|set|correct|fix|redo|force|override|make)\b').hasMatch(lower)) {
      return true;
    }
    if (RegExp(r'\b(update|change|set|correct|make|force)\s+(?:my\s+)?(?:period|cycle)\b').hasMatch(lower)) {
      return true;
    }
    if (RegExp(r'\b(?:dude\s+)?day\s+(\d+|one|two|three|four|five|six|seven|eight|nine|ten)\b').hasMatch(lower)) {
      return true;
    }
    if (RegExp(r'\b(?:today\s+is|it\x27s|its|im\s+on|i\s+am\s+on)\s+day\s+(\d+|one|two|three|four|five|six|seven|eight|nine|ten)\b').hasMatch(lower)) {
      return true;
    }
    if (RegExp(r'\b(?:today\s+is|it\x27s|its|im\s+on|i\s+am\s+on|on\s+my|my)\s+(\d+|first|1st|second|2nd|third|3rd|fourth|forth|4th|fifth|5th|sixth|6th|seventh|7th|eighth|8th|ninth|9th|tenth|10th)\s+day\b').hasMatch(lower)) {
      return true;
    }
    return false;
  }

  /// Checks if user text is confirming a pending question or action.
  /// Guard: "ok" and "okay" only count as confirmation when the message is short (<= 35 chars)
  /// or the word appears at the start, to avoid false positives on "okay so I was feeling off".
  static bool isConfirmation(String text) {
    final lower = text.toLowerCase().trim();

    // Strong unambiguous confirmations always count regardless of length
    if (RegExp(
      r'\b(yes|yeah|yep|sure|confirm|update\s*it|do\s*it|yup|go\s*ahead|definitely|that\x27s\s*right|that\s+is\s+right|replace\s*it|yes\s*please|please\s+do|sounds\s+right|correct\s+it|fix\s+it|change\s+it|correct|apply\s+(?:it|updates?|both)|haan\s+kar\s*do|kar\s*do|kardo)\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return true;
    }
    if (lower.length <= 35 &&
        (_hasUnicodeToken(lower, const ['हाँ', 'हां', 'ठीक है', 'कर दो']) ||
            RegExp(r'\b(haan|hanji|haanji|theek\s+hai)\b', caseSensitive: false).hasMatch(lower))) {
      return true;
    }


    // "ok", "okay", "right", "please" only count if the message is a short reply (not buried in a sentence)
    if (lower.length <= 35) {
      if (RegExp(r'\b(ok|okay|right|please|replace|keep)\b', caseSensitive: false).hasMatch(lower)) {
        return true;
      }
    }

    // "ok" / "okay" at the very start of a message
    if (RegExp(r'^(ok|okay)\b', caseSensitive: false).hasMatch(lower)) {
      return true;
    }

    return false;
  }

  /// Checks if user text is cancelling a pending question or action.
  /// Guard: "wrong" only counts as cancellation when the message is very short (<= 20 chars),
  /// to avoid "I logged the wrong thing" triggering a cancellation.
  /// Guard: "no" only counts when standalone or at start of a short message.
  static bool isCancellation(String text) {
    final lower = text.toLowerCase().trim();

    // Strong unambiguous cancellations
    if (RegExp(
      r'\b(nope|cancel|don\x27?t|dont|never\s*mind|nevermind|keep\s*it|leave\s*it|nah|no\s*thanks|keep\s*previous|don\x27?t\s+change|dont\s+change|keep\s+as\s+is|leave\s+as|mat\s+karo|rehne\s+do|mat\s+badlo)\b',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return true;
    }
    if (lower.length <= 25 &&
        (_hasUnicodeToken(lower, const ['नहीं', 'मत करो', 'रहने दो']) ||
            RegExp(r'^\s*nahi\s*[.!]?\s*$', caseSensitive: false).hasMatch(lower))) {
      return true;
    }

    // "no" only as a standalone short reply
    if (lower.length <= 20 && RegExp(r'^\s*no\s*[.!]?\s*$', caseSensitive: false).hasMatch(lower)) {
      return true;
    }

    // "stop" only as standalone
    if (RegExp(r'^\s*stop\s*[.!]?\s*$', caseSensitive: false).hasMatch(lower)) {
      return true;
    }

    // "wrong" only in a very short reply (standalone error indicator, not descriptive sentence)
    if (lower.length <= 20 && RegExp(r'\bwrong\b', caseSensitive: false).hasMatch(lower)) {
      return true;
    }

    return false;
  }

  /// Returns true when the user explicitly attributes non-period symptoms, mood, sleep,
  /// energy, or first-person feeling to a past date reference, preventing today's symptoms
  /// from being copied onto pure historical period anchor statements (Ghost Symptom Guard).
  static bool hasExplicitSymptomAttributionForDate(String text) {
    final lower = text.toLowerCase();
    if (lower.contains('on that day') ||
        lower.contains('that day i') ||
        lower.contains('back then i') ||
        lower.contains('at that time i') ||
        lower.contains('on that date')) {
      return true;
    }
    if (RegExp(
      r'\b(on|back)\s+(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)\w*\s+\d+\s+(i\s+had|i\s+was|i\s+felt|i\s+got|i\s+experienced)',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return true;
    }
    final hasPastDateMarker = RegExp(
      r'\b(yesterday|day\s+before\s+yesterday|last\s+week|(\d+|one|two|three|four|five|six|seven|eight|nine|ten)\s+days?\s+(?:ago|back|prior|earlier)|(?:last\s+|on\s+)(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday|mon|tue|wed|thu|fri|sat|sun))\b',
      caseSensitive: false,
    ).hasMatch(lower);
    if (hasPastDateMarker) {
      final hasExplicitBiomarkerAttribution = RegExp(
        r'\b(i\s+(?:had|was|felt|got|experienced|woke\s+up|slept)|had\s+(?:a|an|bad|terrible|severe|awful|horrible|mild)?\s*(?:headache|migraine|cramps?|nausea|bloating|pain|fatigue)|felt\s+(?:so\s+|really\s+|very\s+)?(?:tired|exhausted|anxious|sad|irritable|bloated|nauseous|bad|good|great|low|down|awful|overwhelmed|sleepy)|cramps?|cramping|headache|migraine|nausea|bloating|insomnia|hot\s+flashes|brain\s+fog|tender|mood|energy|slept|sleep)\b',
        caseSensitive: false,
      ).hasMatch(lower);
      if (hasExplicitBiomarkerAttribution) return true;
    }
    return false;
  }

  /// Detects explicitly invalid calendar dates such as Feb 30, Apr 31, or 30/02.
  static bool hasImpossibleCalendarDate(String text, {DateTime? referenceDate}) {
    final lower = text.toLowerCase();
    final ref = (referenceDate ?? DateTime.now()).toCalendarDate();

    final monthDayMatches = RegExp(
      r'\b(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t|tember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\s+(\d{1,2})(?:st|nd|rd|th)?(?:\s*,?\s*(\d{4}))?\b',
    ).allMatches(lower);
    for (final m in monthDayMatches) {
      final month = _monthMap[m.group(1)!];
      final day = int.tryParse(m.group(2)!);
      final year = m.group(3) != null ? int.tryParse(m.group(3)!) ?? ref.year : ref.year;
      if (month != null && day != null && _strictCalendarDate(year, month, day) == null) {
        return true;
      }
    }

    final dayMonthMatches = RegExp(
      r'\b(\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t|tember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)(?:\s*,?\s*(\d{4}))?\b',
    ).allMatches(lower);
    for (final m in dayMonthMatches) {
      final day = int.tryParse(m.group(1)!);
      final month = _monthMap[m.group(2)!];
      final year = m.group(3) != null ? int.tryParse(m.group(3)!) ?? ref.year : ref.year;
      if (month != null && day != null && _strictCalendarDate(year, month, day) == null) {
        return true;
      }
    }

    final isoMatches = RegExp(r'\b(\d{4})-(\d{1,2})-(\d{1,2})\b').allMatches(lower);
    for (final m in isoMatches) {
      final y = int.tryParse(m.group(1)!);
      final mo = int.tryParse(m.group(2)!);
      final d = int.tryParse(m.group(3)!);
      if (y != null && mo != null && d != null) {
        if (mo < 1 || mo > 12 || d < 1 || d > 31 || _strictCalendarDate(y, mo, d) == null) {
          return true;
        }
      }
    }

    final numericMatches = RegExp(
      r'\b(\d{1,2})[/\-](\d{1,2})(?:[/\-](\d{2,4}))?\b|\b(\d{1,2})\.(\d{1,2})\.(\d{2,4})\b',
    ).allMatches(lower);
    for (final m in numericMatches) {
      final d = int.tryParse((m.group(1) ?? m.group(4)) ?? '');
      final mo = int.tryParse((m.group(2) ?? m.group(5)) ?? '');
      final yStr = m.group(3) ?? m.group(6);
      if (d != null && mo != null) {
        if (mo < 1 || mo > 12 || d < 1 || d > 31) {
          // Ignore score expressions like "2/5" unless year present or clearly invalid day > 12
          if (yStr != null || mo > 12 || d > 31) return true;
          continue;
        }
        var year = yStr != null ? (int.tryParse(yStr) ?? ref.year) : ref.year;
        if (year < 100) year += 2000;
        if (_strictCalendarDate(year, mo, d) == null) return true;
      }
    }

    return false;
  }

  static final RegExp _temporalMarkerInClauseRx = RegExp(
    r'\b(?:today|yesterday|aaj|kl|kal|parso|tomorrow|\d+\s+days?\s+ago|day\s+before\s+yesterday|monday|tuesday|wednesday|thursday|friday|saturday|sunday|mon|tue|wed|thu|fri|sat|sun|jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t|tember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?|\d{1,2}(?:st|nd|rd|th))\b|आज|कल|परसों|जनवरी|फ़रवरी|फरवरी|मार्च|अप्रैल|मई|जून|जुलाई|अगस्त|सितंबर|सितम्बर|अक्टूबर|नवंबर|नवम्बर|दिसंबर|दिसम्बर',
    caseSensitive: false,
  );

  /// Splits compound user messages into focused clauses while preserving contrast pairs
  /// like `"started on November 6, not November 5"` and intervals `"between Nov 6 and Nov 10"`.
  static List<String> splitClauses(String text) {
    final normalized = text.replaceAll('\r\n', '\n').trim();
    if (normalized.isEmpty) return const [];

    // Protect "Nov 6, not Nov 5" before sentence/comma splitting
    var protected = normalized.replaceAllMapped(
      RegExp(r',\s+(not\b|instead\s+of\b|rather\s+than\b)', caseSensitive: false),
      (m) => ' __COMMA_CONTRAST__ ${m.group(1)}',
    );
    // Protect "between X and Y" / "from X to Y" interval spans while allowing subsequent "and <date>" splits
    protected = protected.replaceAllMapped(
      RegExp(r'\bbetween\s+([^\n.;!?]+?)\s+and\s+([^\n.;!?]+?)(?=[,.;!?]|\s+\band\b|\s+\baur\b|$)', caseSensitive: false),
      (m) => 'between ${m.group(1)} __INTERVAL_AND__ ${m.group(2)}',
    );

    protected = protected.replaceAll(
        RegExp(r'\s+but\s+(?=today\b|yesterday\b|tomorrow\b)',
            caseSensitive: false),
        ', ');
    final rawSegments = protected.split(RegExp(r'(?<=[.!?\n;।])\s+|\n+|।\s*'));
    final clauses = <String>[];
    final commaTemporalSplit = RegExp(
      r',\s+(?:(?:and|but|aur)\s+)?(?=(?:today|yesterday|aaj|kl|kal|parso|आज|कल|परसों|tomorrow|ended\b|stopped\b|finished\b|on\s+|during\s+|last\s+|this\s+|next\s+|monday|tuesday|wednesday|thursday|friday|saturday|sunday|mon|tue|wed|thu|fri|sat|sun|also|remember\b|forget\b|delete\b|my\s+(?:sister|friend|mom|mother|period|cycle)|if\s+|when\s+|what\s+|did\s+|why\s+|how\s+|ignore\b|\d+\s+days?\s+ago|(?:\d+\s*दिन\s*पहले)|(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t|tember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\s+\d{1,2}|\d{1,2}(?:st|nd|rd|th)?\s+(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)))',
      caseSensitive: false,
    );
    final trailingQuestionSplit = RegExp(
      r',\s+(?=(?:why\s+(?:is|does|do|am|are|was|were)|how\s+(?:long|many|can|do)|is\s+(?:it|that|this)\s+normal|could\s+(?:it|that)|when\s+(?:is|will))\b)',
      caseSensitive: false,
    );
    final andDirectClauseSplit = RegExp(
      r'\s+\b(?:and|aur)\b\s+(?=(?:also\s+(?:today|yesterday|tomorrow|aaj|kl|kal|parso|on\s+|during\s+|last\s+|this\s+|next\s+|i\b|my\b)|today|yesterday|aaj|kl|kal|parso|आज|कल|परसों|tomorrow|on\s+|during\s+|last\s+|this\s+|next\s+|monday|tuesday|wednesday|thursday|friday|saturday|sunday|i\x27?m\s+feeling|i\s+feel|i\s+also\s+(?:feel|felt|have|had|was)|i\s+really\s+(?:love|like|prefer|hate)|i\s+don\x27?t\s+(?:want|feel)|it\s+also\s+calculate|also\s+remember|remember\b|forget\b|delete\b|ended\b|stopped\b|my\s+(?:sister|friend|mom|mother|period)|if\s+|when\s+|what\s+|did\s+|\d+\s+days?\s+ago|(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t|tember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\s+\d{1,2}))|\s+(?:और)\s+(?=(?:आज|कल|परसों|याद\s+रख|भूल\s+जा))',
      caseSensitive: false,
    );
    // Split unpunctuated ASR speech-to-text transitions into independent clauses
    // (never breaking "dream that I am...", "said that I...", etc.).
    final unpunctuatedDictationSplit = RegExp(
      r'(?<!\bthat)\s+(?=\b(?:i\s+will\s+(?:feel|be|have)|i\s+am\s+going\s+to\s+feel|i\s+gonna\s+feel|i\s+also\s+(?:feel|felt|have|had)|i\s+have\s+(?:deep|like\s+the\s+energy))\b)',
      caseSensitive: false,
    );

    void splitDualDatedAnd(String segment, List<String> out) {
      // Split "... yesterday and headache today" when BOTH sides carry explicit temporal anchors
      final matches = RegExp(r'\s+\b(?:and|aur)\b\s+|\s+और\s+', caseSensitive: false)
          .allMatches(segment)
          .toList();
      if (matches.isEmpty) {
        out.add(segment);
        return;
      }
      int lastCut = 0;
      for (final m in matches) {
        final left = segment.substring(lastCut, m.start);
        final right = segment.substring(m.end);
        if (_temporalMarkerInClauseRx.hasMatch(left) &&
            _temporalMarkerInClauseRx.hasMatch(right) &&
            !RegExp(r'\b(?:between|from)\b', caseSensitive: false).hasMatch(left.split(RegExp(r'[,]')).last)) {
          final lTrim = left.trim();
          if (lTrim.isNotEmpty) out.add(lTrim);
          lastCut = m.end;
        }
      }
      final tail = segment.substring(lastCut).trim();
      if (tail.isNotEmpty) out.add(tail);
    }

    for (final seg in rawSegments) {
      final restored = seg
          .replaceAll('__COMMA_CONTRAST__', ',')
          .replaceAll('__INTERVAL_AND__', 'and')
          .trim();
      if (restored.isEmpty) continue;
      for (final qPart in restored.split(trailingQuestionSplit)) {
        for (final cPart in qPart.split(commaTemporalSplit)) {
          final cTrim = cPart.trim();
          if (cTrim.isEmpty) continue;
          // Re-protect "between ... and ..." before direct `and` splitting
          final safeInterval = cTrim.replaceAllMapped(
            RegExp(r'\bbetween\s+(.+?)\s+and\s+(.+?)(?=$|[.,;!?])', caseSensitive: false),
            (m) => 'between ${m.group(1)} __INTERVAL_AND__ ${m.group(2)}',
          );
          for (final dPart in safeInterval.split(unpunctuatedDictationSplit)) {
            for (final aPart in dPart.split(andDirectClauseSplit)) {
              final restoredA = aPart.replaceAll('__INTERVAL_AND__', 'and').trim();
              if (restoredA.isNotEmpty) {
                splitDualDatedAnd(restoredA, clauses);
              }
            }
          }
        }
      }
    }
    return clauses;
  }

  /// Resolves date range expressions such as "between November 6 and November 10"
  /// or "from Monday to Thursday".
  static ({DateTime start, DateTime end})? extractDateRange(
    String clause, {
    required DateTime referenceDate,
  }) {
    final lower = clause.toLowerCase();
    final ref = referenceDate.toCalendarDate();

    final betweenMatch = RegExp(
      r'\bbetween\s+(.+?)\s+and\s+(.+?)(?:[.,;!?]|$)',
      caseSensitive: false,
    ).firstMatch(lower);
    final fromToMatch = RegExp(
      r'\bfrom\s+(.+?)\s+(?:to|through|until|-)\s+(.+?)(?:[.,;!?]|$)',
      caseSensitive: false,
    ).firstMatch(lower);
    final dashMatch = RegExp(
      r'\b((?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\s+\d{1,2}|\d{1,2}(?:st|nd|rd|th)?\s+(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*)\s*(?:-|to|until)\s*((?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\s+\d{1,2}|\d{1,2}(?:st|nd|rd|th)?\s+(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*)\b',
      caseSensitive: false,
    ).firstMatch(lower);

    final m = betweenMatch ?? fromToMatch ?? dashMatch;
    if (m == null) return null;
    final startStr = m.group(1)!.trim();
    final endStr = m.group(2)!.trim();
    final r1 = resolveClauseDate(startStr, referenceDate: ref);
    final r2 = resolveClauseDate(endStr, referenceDate: ref);
    if (r1.date == null || r2.date == null || r1.isInvalidDate || r2.isInvalidDate) {
      return null;
    }
    final start = r1.date!;
    var end = r2.date!;
    // Handle wrap within same week if "from Monday to Thursday" walked backward past end
    if (end.isBefore(start) && _weekdayMap.keys.any(startStr.contains) && _weekdayMap.keys.any(endStr.contains)) {
      final candidate = end.addCalendarDays(7);
      if (!candidate.isAfter(ref)) {
        end = candidate;
      }
    }
    return (start: start, end: end);
  }

  /// Resolves a single clause's date reference accurately using calendar arithmetic
  /// and cycle anchors, rejecting impossible dates cleanly.
  static ({
    DateTime? date,
    DateTime? contrastDate,
    bool isExplicit,
    bool isFuture,
    bool isInvalidDate,
    bool isAmbiguous,
  }) resolveClauseDate(
    String clause, {
    required DateTime referenceDate,
    DateTime? latestPeriodStart,
    DateTime? previousPeriodStart,
    DateTime? latestPeriodEnd,
    int baselinePeriodLength = 5,
  }) {
    final ref = referenceDate.toCalendarDate();
    final lower = clause.toLowerCase().trim();

    if (hasImpossibleCalendarDate(lower, referenceDate: ref)) {
      return (
        date: null,
        contrastDate: null,
        isExplicit: false,
        isFuture: false,
        isInvalidDate: true,
        isAmbiguous: false,
      );
    }

    // Extract contrast clause like "not November 5" / "instead of Nov 5"
    DateTime? contrastDate;
    String primaryPart = lower;
    final contrastMatch = RegExp(
      r'(?:,?\s*\b(?:not|instead\s+of|rather\s+than)\b\s+)(.+)$',
      caseSensitive: false,
    ).firstMatch(lower);
    if (contrastMatch != null) {
      final cRes = resolveClauseDate(
        contrastMatch.group(1)!,
        referenceDate: ref,
        latestPeriodStart: latestPeriodStart,
        previousPeriodStart: previousPeriodStart,
        latestPeriodEnd: latestPeriodEnd,
        baselinePeriodLength: baselinePeriodLength,
      );
      contrastDate = cRes.date;
      primaryPart = lower.substring(0, contrastMatch.start).trim();
    }

    // Future check
    final futureTarget = extractTargetDate(primaryPart, referenceDate: ref);
    if (futureTarget.isFuture) {
      return (
        date: futureTarget.date.toCalendarDate(),
        contrastDate: contrastDate,
        isExplicit: true,
        isFuture: true,
        isInvalidDate: false,
        isAmbiguous: false,
      );
    }
    if (RegExp(r'\b(next\s+week|next\s+month)\b', caseSensitive: false).hasMatch(primaryPart)) {
      return (
        date: null,
        contrastDate: contrastDate,
        isExplicit: false,
        isFuture: true,
        isInvalidDate: false,
        isAmbiguous: false,
      );
    }
    final nextWeekdayMatch = RegExp(
      r'\bnext\s+(monday|tuesday|wednesday|thursday|friday|saturday|sunday|mon|tue|wed|thu|fri|sat|sun)\b',
      caseSensitive: false,
    ).firstMatch(primaryPart);
    if (nextWeekdayMatch != null) {
      final w = _weekdayMap[nextWeekdayMatch.group(1)!.toLowerCase()]!;
      int delta = (w - ref.weekday + 7) % 7;
      if (delta == 0) delta = 7;
      return (
        date: ref.addCalendarDays(delta),
        contrastDate: contrastDate,
        isExplicit: true,
        isFuture: true,
        isInvalidDate: false,
        isAmbiguous: false,
      );
    }

    // Hinglish / Hindi / conversational relatives
    if (_hasUnicodeToken(primaryPart, const ['परसों']) ||
        RegExp(r'\b(day\s+before\s+yesterday|parso)\b', caseSensitive: false).hasMatch(primaryPart)) {
      final futureHindi = _isFutureHindiContext(primaryPart);
      return (
        date: ref.addCalendarDays(futureHindi ? 2 : -2),
        contrastDate: contrastDate,
        isExplicit: true,
        isFuture: futureHindi,
        isInvalidDate: false,
        isAmbiguous: false,
      );
    }
    if (_hasUnicodeToken(primaryPart, const ['कल']) ||
        RegExp(r'\b(yesterday|the\s+previous\s+night|previous\s+night|last\s+night|kl|kal)\b',
                caseSensitive: false)
            .hasMatch(primaryPart)) {
      final futureHindi = _isFutureHindiContext(primaryPart);
      return (
        date: ref.addCalendarDays(futureHindi ? 1 : -1),
        contrastDate: contrastDate,
        isExplicit: true,
        isFuture: futureHindi,
        isInvalidDate: false,
        isAmbiguous: false,
      );
    }
    if (_hasUnicodeToken(primaryPart, const ['आज']) ||
        RegExp(r'\b(today|aaj)\b', caseSensitive: false).hasMatch(primaryPart)) {
      return (
        date: ref,
        contrastDate: contrastDate,
        isExplicit: true,
        isFuture: false,
        isInvalidDate: false,
        isAmbiguous: false,
      );
    }
    final hindiDaysAgo = RegExp(r'(\d+)\s*दिन\s*पहले').firstMatch(primaryPart);
    if (hindiDaysAgo != null) {
      final n = int.tryParse(hindiDaysAgo.group(1)!);
      if (n != null && n > 0 && n <= 365) {
        return (
          date: ref.addCalendarDays(-n),
          contrastDate: contrastDate,
          isExplicit: true,
          isFuture: false,
          isInvalidDate: false,
          isAmbiguous: false,
        );
      }
    }

    // Cycle-relative phrases: "day after my period started", "second day of my period",
    // "on day 2 of my period", "during my previous period", "ended two days earlier"
    if (RegExp(r'\bday\s+after\s+(?:my\s+)?period\s+started\b').hasMatch(primaryPart)) {
      return (
        date: latestPeriodStart?.toCalendarDate().addCalendarDays(1),
        contrastDate: contrastDate,
        isExplicit: latestPeriodStart != null,
        isFuture: false,
        isInvalidDate: false,
        isAmbiguous: latestPeriodStart == null,
      );
    }
    final nthDayMatch = RegExp(
      r'\b(first|1st|second|2nd|third|3rd|fourth|forth|4th|fifth|5th|sixth|6th|seventh|7th|eighth|8th|ninth|9th|tenth|10th)\s+day\s+of\s+(?:my\s+)?(?:period|cycle)\b|\bday\s+(\d+)\s+of\s+(?:my\s+)?(?:period|cycle)\b',
    ).firstMatch(primaryPart);
    if (nthDayMatch != null) {
      final tok = nthDayMatch.group(1) ?? nthDayMatch.group(2) ?? '';
      final n = _wordNumbers[tok] ?? int.tryParse(tok.replaceAll(RegExp(r'\D'), ''));
      if (n != null && n >= 1 && n <= 60) {
        return (
          date: latestPeriodStart?.toCalendarDate().addCalendarDays(n - 1),
          contrastDate: contrastDate,
          isExplicit: latestPeriodStart != null,
          isFuture: false,
          isInvalidDate: false,
          isAmbiguous: latestPeriodStart == null,
        );
      }
    }
    if (RegExp(r'\bduring\s+(?:my\s+)?(?:previous|last)\s+period\b').hasMatch(primaryPart)) {
      return (
        date: previousPeriodStart?.toCalendarDate(),
        contrastDate: contrastDate,
        isExplicit: previousPeriodStart != null,
        isFuture: false,
        isInvalidDate: false,
        isAmbiguous: previousPeriodStart == null,
      );
    }
    final earlierShiftMatch = RegExp(
      r'\bended\s+(\d+|one|two|three|four|five)\s+days?\s+earlier\b',
    ).firstMatch(primaryPart);
    if (earlierShiftMatch != null) {
      final numStr = earlierShiftMatch.group(1)!;
      final shift = int.tryParse(numStr) ?? _wordNumbers[numStr];
      if (shift != null && latestPeriodStart != null) {
        final baseEnd = latestPeriodEnd?.toCalendarDate() ??
            latestPeriodStart.toCalendarDate().addCalendarDays(baselinePeriodLength - 1);
        final shifted = baseEnd.addCalendarDays(-shift);
        return (
          date: shifted,
          contrastDate: baseEnd,
          isExplicit: true,
          isFuture: false,
          isInvalidDate: false,
          isAmbiguous: false,
        );
      }
      return (
        date: null,
        contrastDate: contrastDate,
        isExplicit: false,
        isFuture: false,
        isInvalidDate: false,
        isAmbiguous: true,
      );
    }

    // Vague past ranges ("last week", "last month", "a few days ago") are ambiguous without an exact day
    if (RegExp(
      r'\b(last\s+week|last\s+month|a\s+few\s+days\s+ago|few\s+days\s+ago|some\s+days\s+ago|earlier\s+this\s+week)\b',
      caseSensitive: false,
    ).hasMatch(primaryPart) &&
        !RegExp(
          r'\b(monday|tuesday|wednesday|thursday|friday|saturday|sunday|mon|tue|wed|thu|fri|sat|sun|\d{1,2})\b',
          caseSensitive: false,
        ).hasMatch(primaryPart)) {
      return (
        date: null,
        contrastDate: contrastDate,
        isExplicit: false,
        isFuture: false,
        isInvalidDate: false,
        isAmbiguous: true,
      );
    }

    // Direct exact calendar date or weekday or "N days ago"
    final exactDate = _parseExactCalendarDate(primaryPart, ref);
    if (exactDate != null) {
      return (
        date: exactDate.toCalendarDate(),
        contrastDate: contrastDate,
        isExplicit: true,
        isFuture: exactDate.toCalendarDate().isAfter(ref),
        isInvalidDate: false,
        isAmbiguous: false,
      );
    }

    // Bare or qualified weekday (checked after explicit calendar dates so e.g. "Monday Nov 9" keeps Nov 9)
    final weekdayMatch = RegExp(
      r'\b(?:(?:on|this|last)\s+)?(monday|tuesday|wednesday|thursday|friday|saturday|sunday|mon|tue|wed|thu|fri|sat|sun)\b',
      caseSensitive: false,
    ).firstMatch(primaryPart);
    if (weekdayMatch != null) {
      final wKey = weekdayMatch.group(1)!.toLowerCase();
      final targetWeekday = _weekdayMap[wKey]!;
      var delta = (ref.weekday - targetWeekday + 7) % 7;
      if (delta == 0 && RegExp(r'\blast\b', caseSensitive: false).hasMatch(weekdayMatch.group(0)!)) {
        delta = 7;
      }
      return (
        date: ref.addCalendarDays(-delta),
        contrastDate: contrastDate,
        isExplicit: true,
        isFuture: false,
        isInvalidDate: false,
        isAmbiguous: false,
      );
    }

    final targetRes = extractTargetDate(primaryPart, referenceDate: ref);
    if (targetRes.isExplicit) {
      return (
        date: targetRes.date.toCalendarDate(),
        contrastDate: contrastDate,
        isExplicit: true,
        isFuture: targetRes.isFuture,
        isInvalidDate: false,
        isAmbiguous: false,
      );
    }

    return (
      date: null,
      contrastDate: contrastDate,
      isExplicit: false,
      isFuture: false,
      isInvalidDate: false,
      isAmbiguous: false,
    );
  }
}

