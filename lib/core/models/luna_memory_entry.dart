import "package:uuid/uuid.dart";

/// Represents a persistent memory item captured by Luna across interactions.
/// Aligned with VISION.md Pillar One: Memory.
class LunaMemoryEntry {
  static const String categoryPreference = 'preference';
  static const String categoryPerson = 'person';
  static const String categoryLifeContext = 'life_context';
  static const String categoryVulnerability = 'vulnerability';
  static const String categoryBodyPattern = 'body_pattern';
  static const String categoryOtherNotes = 'other_notes';
  static const String categoryCommunicationMeta = 'communication_meta';

  static const List<String> canonicalCategories = <String>[
    categoryPreference,
    categoryPerson,
    categoryLifeContext,
    categoryVulnerability,
    categoryBodyPattern,
    categoryOtherNotes,
  ];

  final String id;
  final String category; // 'preference' | 'person' | 'life_context' | 'vulnerability' | 'body_pattern' | 'other_notes'
  final String content;
  final DateTime createdAt;
  final DateTime? lastSurfaced;

  const LunaMemoryEntry({
    required this.id,
    required this.category,
    required this.content,
    required this.createdAt,
    this.lastSurfaced,
  });

  static bool isInternalCategory(String? rawCategory) {
    final norm = (rawCategory ?? '')
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[\s\-]+'), '_');
    return norm == categoryCommunicationMeta ||
        norm == 'comm_meta' ||
        norm.startsWith('communication_meta');
  }

  /// Normalizes persisted/legacy category strings into Luna's visible taxonomy
  /// without mutating or discarding recoverable user records.
  static String normalizeCategory(String? rawCategory) {
    if (isInternalCategory(rawCategory)) return categoryCommunicationMeta;
    final norm = (rawCategory ?? '')
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[\s\-]+'), '_');
    switch (norm) {
      case 'preference':
      case 'preferences':
      case 'pref':
      case 'diet':
      case 'diet_preference':
      case 'style':
      case 'communication_style':
      case 'likes':
      case 'dislikes':
        return categoryPreference;
      case 'person':
      case 'people':
      case 'relationship':
      case 'relationships':
      case 'family':
      case 'friend':
      case 'friends':
      case 'partner':
        return categoryPerson;
      case 'life_context':
      case 'life':
      case 'context':
      case 'work':
      case 'study':
      case 'stress':
      case 'lifestyle':
      case 'event':
      case 'routine':
      case 'schedule':
        return categoryLifeContext;
      case 'vulnerability':
      case 'moment':
      case 'moments':
      case 'emotion':
      case 'emotional':
      case 'feeling':
      case 'feelings':
      case 'mood':
      case 'mental_health':
        return categoryVulnerability;
      case 'body_pattern':
      case 'body_patterns':
      case 'body':
      case 'cycle':
      case 'cycle_pattern':
      case 'symptom':
      case 'symptoms':
      case 'health':
      case 'sleep':
      case 'energy':
      case 'pain':
        return categoryBodyPattern;
      default:
        return categoryOtherNotes;
    }
  }

  String get normalizedCategory => normalizeCategory(category);

  bool get isVisibleMemory =>
      !isInternalCategory(category) && content.trim().isNotEmpty;

  Map<String, dynamic> toMap() => {
    "id": id,
    "category": category,
    "content": content,
    "created_at": createdAt.toIso8601String(),
    "last_surfaced": lastSurfaced?.toIso8601String(),
  };

  static DateTime? _parseOptionalDate(Object? raw, {bool strict = false}) {
    if (raw == null) return null;
    if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw);
    if (raw is num) return DateTime.fromMillisecondsSinceEpoch(raw.toInt());
    final str = raw.toString().trim();
    if (str.isEmpty) return null;
    final parsed = DateTime.tryParse(str);
    if (parsed == null && strict) {
      throw FormatException('Invalid memory date: $str');
    }
    return parsed;
  }

  factory LunaMemoryEntry.fromMap(Map<String, dynamic> map) => LunaMemoryEntry(
    id: (map["id"]?.toString().trim().isNotEmpty ?? false)
        ? map["id"].toString()
        : newId(),
    category: map["category"]?.toString() ?? categoryOtherNotes,
    content: map["content"]?.toString() ?? "",
    createdAt:
        _parseOptionalDate(map["created_at"], strict: true) ?? DateTime.now(),
    lastSurfaced: _parseOptionalDate(map["last_surfaced"]),
  );

  static String newId() => const Uuid().v4();
}
