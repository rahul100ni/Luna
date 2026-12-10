import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:go_router/go_router.dart';
import '../../core/constants/phase_constants.dart';
import '../../core/models/luna_memory_entry.dart';
import '../../core/providers/theme_provider.dart';
import '../../core/services/cloud_ground_truth_service.dart';
import '../../core/services/storage_service.dart';
import '../../core/theme/luna_tokens.dart';

// -- Category metadata: icons, labels, and accent colours per memory type --
class _CategoryMeta {
  final IconData icon;
  final String label;
  final String emoji;
  final Color accent;
  const _CategoryMeta({required this.icon, required this.label, required this.emoji, required this.accent});
}

const Map<String, _CategoryMeta> _categoryMeta = {
  'preference': _CategoryMeta(
    icon: Icons.favorite_outline_rounded,
    label: 'Preferences',
    emoji: '💜',
    accent: Color(0xFF9B84D4),
  ),
  'person': _CategoryMeta(
    icon: Icons.people_outline_rounded,
    label: 'People',
    emoji: '🫂',
    accent: Color(0xFFE07070),
  ),
  'life_context': _CategoryMeta(
    icon: Icons.auto_stories_outlined,
    label: 'Life Context',
    emoji: '🌿',
    accent: Color(0xFF4CAF87),
  ),
  'vulnerability': _CategoryMeta(
    icon: Icons.spa_outlined,
    label: 'Moments',
    emoji: '🌙',
    accent: Color(0xFFD4895A),
  ),
  LunaMemoryEntry.categoryBodyPattern: _CategoryMeta(
    icon: Icons.insights_rounded,
    label: 'Body Patterns',
    emoji: '🩺',
    accent: Color(0xFFD6B46A),
  ),
  LunaMemoryEntry.categoryOtherNotes: _CategoryMeta(
    icon: Icons.sticky_note_2_outlined,
    label: 'Other notes',
    emoji: '📝',
    accent: Color(0xFF9E94B8),
  ),
  LunaMemoryEntry.categoryCommunicationMeta: _CategoryMeta(
    icon: Icons.chat_bubble_outline_rounded,
    label: 'Communication',
    emoji: '💬',
    accent: Color(0xFF6BA3BE),
  ),
};

_CategoryMeta _metaFor(String category) =>
    _categoryMeta[LunaMemoryEntry.normalizeCategory(category)] ??
    _categoryMeta[LunaMemoryEntry.categoryOtherNotes]!;

class LunaMemoriesScreen extends ConsumerStatefulWidget {
  const LunaMemoriesScreen({super.key});

  @override
  ConsumerState<LunaMemoriesScreen> createState() => _LunaMemoriesScreenState();
}

class _LunaMemoriesScreenState extends ConsumerState<LunaMemoriesScreen>
    with TickerProviderStateMixin {
  List<LunaMemoryEntry> _memories = [];
  bool _loading = true;
  String? _filterCategory; // null = all
  String _searchQuery = '';
  final _searchController = TextEditingController();
  late AnimationController _shimmerController;

  @override
  void initState() {
    super.initState();
    _shimmerController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    )..repeat();
    final cached = StorageService.cachedMemoriesSync
        .where((m) => m.isVisibleMemory)
        .toList();
    if (cached.isNotEmpty && cached.length < 20) {
      _memories = cached;
      _loading = false;
    }
    _loadMemories();
    _searchController.addListener(() {
      setState(() => _searchQuery = _searchController.text.trim().toLowerCase());
    });
  }

  @override
  void dispose() {
    _shimmerController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadMemories() async {
    if (_memories.isEmpty && mounted) {
      setState(() => _loading = true);
    }
    final all = await StorageService.getMemories(
      limit: null,
      includeMeta: false,
    );
    if (mounted) {
      setState(() {
        _memories = all.where((m) => m.isVisibleMemory).toList();
        if (_filterCategory != null && !_categoryCounts.containsKey(_filterCategory)) {
          _filterCategory = null;
        }
        _loading = false;
      });
    }
  }

  List<LunaMemoryEntry> get _visibleMemories =>
      _memories.where((m) => m.isVisibleMemory).toList();

  List<LunaMemoryEntry> get _filtered {
    var list = _visibleMemories;
    if (_filterCategory != null) {
      list = list
          .where((m) => m.normalizedCategory == _filterCategory)
          .toList();
    }
    if (_searchQuery.isNotEmpty) {
      list = list
          .where((m) => m.content.toLowerCase().contains(_searchQuery))
          .toList();
    }
    return list;
  }

  // Normalized category counts for the filter pills; sum always equals _visibleMemories.length.
  Map<String, int> get _categoryCounts {
    final counts = <String, int>{};
    for (final m in _visibleMemories) {
      final cat = m.normalizedCategory;
      counts[cat] = (counts[cat] ?? 0) + 1;
    }
    final ordered = <String, int>{};
    for (final key in LunaMemoryEntry.canonicalCategories) {
      final count = counts[key] ?? 0;
      if (count > 0) ordered[key] = count;
    }
    return ordered;
  }

  Future<void> _deleteMemory(LunaMemoryEntry memory, PhaseColors colors) async {
    HapticFeedback.mediumImpact();
    final confirmed = await showDialog<bool>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.6),
      builder: (ctx) => _DeleteConfirmDialog(memory: memory, colors: colors),
    );
    if (confirmed == true) {
      await StorageService.deleteMemory(memory.id);
      // Sync to cloud immediately after delete -- her data sovereignty matters
      unawaited(CloudGroundTruthService.syncIfConnected());
      await _loadMemories();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Memory removed',
              style: LunaTypography.body(Colors.white, fontSize: 13),
            ),
            backgroundColor: colors.surface,
            duration: const Duration(seconds: 2),
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        );
      }
    }
  }

  Future<void> _editMemory(LunaMemoryEntry memory, PhaseColors colors) async {
    HapticFeedback.lightImpact();
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _EditMemorySheet(memory: memory, colors: colors),
    );
    if (result != null && result.trim().isNotEmpty && result.trim() != memory.content) {
      final updated = LunaMemoryEntry(
        id: memory.id,
        category: memory.category,
        content: result.trim(),
        createdAt: memory.createdAt,
        lastSurfaced: memory.lastSurfaced,
      );
      await StorageService.saveMemory(updated);
      unawaited(CloudGroundTruthService.syncIfConnected());
      await _loadMemories();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = ref.watch(phaseColorsProvider);

    return Scaffold(
      backgroundColor: colors.background,
      body: GestureDetector(
        onTap: () => FocusScope.of(context).unfocus(),
        child: SafeArea(
          bottom: false,
          child: Column(
            children: [
              _Header(
                colors: colors,
                onBack: () {
                  if (Navigator.of(context).canPop()) {
                    Navigator.of(context).pop();
                  } else {
                    context.go('/home');
                  }
                },
              ),
              Expanded(
                child: CustomScrollView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  slivers: [
                    SliverToBoxAdapter(
                      child: Column(
                        children: [
                          _QuoteBar(
                            colors: colors,
                            totalMemories: _visibleMemories.length,
                          ),
                          const SizedBox(height: 12),
                          _SearchBar(
                            controller: _searchController,
                            colors: colors,
                          ),
                          const SizedBox(height: 10),
                          _CategoryFilterRow(
                            totalCount: _visibleMemories.length,
                            categoryCounts: _categoryCounts,
                            selectedCategory: _filterCategory,
                            colors: colors,
                            onSelect: (cat) => setState(
                              () => _filterCategory =
                                  (cat == null || cat == _filterCategory) ? null : cat,
                            ),
                          ),
                          const SizedBox(height: 10),
                        ],
                      ),
                    ),
                    if (_loading)
                      _LoadingShimmer(colors: colors)
                    else if (_filtered.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: _EmptyState(
                          colors: colors,
                          hasFilter: _filterCategory != null ||
                              _searchQuery.isNotEmpty,
                        ),
                      )
                    else
                      _MemoryList(
                        memories: _filtered,
                        colors: colors,
                        onDelete: (m) => _deleteMemory(m, colors),
                        onEdit: (m) => _editMemory(m, colors),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// -- Header --
class _Header extends StatelessWidget {
  final PhaseColors colors;
  final VoidCallback onBack;
  const _Header({required this.colors, required this.onBack});

  @override
  Widget build(BuildContext context) {
    final gutter = LunaTokens.pageGutter(context);
    final compact = LunaTokens.isCompactWidth(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, 12, gutter, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Material(
            color: colors.surface,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              onTap: onBack,
              borderRadius: BorderRadius.circular(12),
              child: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: colors.onSurface.withValues(alpha: 0.08),
                  ),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.arrow_back_ios_new_rounded,
                  color: colors.onSurface.withValues(alpha: 0.8),
                  size: 16,
                ),
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'What Luna Knows',
                  style: LunaTypography.displaySerif(
                    colors.onSurface,
                    fontSize: compact ? 23 : 26,
                    fontWeight: FontWeight.w600,
                    height: 1.05,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Everything she has quietly held for you',
                  style: LunaTypography.body(
                    colors.onSurface.withValues(alpha: 0.62),
                    fontSize: 12.5,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// -- Quote Bar: a soft, personal summary line --
class _QuoteBar extends StatelessWidget {
  final PhaseColors colors;
  final int totalMemories;
  const _QuoteBar({required this.colors, required this.totalMemories});

  @override
  Widget build(BuildContext context) {
    final gutter = LunaTokens.pageGutter(context);
    String line;
    if (totalMemories == 0) {
      line = 'Talk with Luna naturally and she will begin remembering what matters.';
    } else if (totalMemories < 5) {
      line = 'Luna is starting to build a quiet portrait of your life and preferences.';
    } else if (totalMemories < 20) {
      line = 'Luna is weaving together your patterns and context, piece by piece.';
    } else {
      line = 'Luna has gathered rich context across your conversations. Everything here belongs to you.';
    }

    return Container(
      margin: EdgeInsets.symmetric(horizontal: gutter),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: LunaTokens.cardSurface(
        colors,
        borderColor: colors.primary.withValues(alpha: 0.2),
        radius: LunaTokens.radiusInset,
      ),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: colors.primary.withValues(alpha: 0.16),
            ),
            child: Icon(
              Icons.auto_awesome_outlined,
              size: 15,
              color: colors.accent,
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Text(
              line,
              style: LunaTypography.body(
                colors.onSurface.withValues(alpha: 0.72),
                fontSize: 12.5,
                height: 1.4,
              ).copyWith(fontStyle: FontStyle.italic),
            ),
          ),
          if (totalMemories > 0) ...[
            const SizedBox(width: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: colors.primary.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
              ),
              child: Text(
                '$totalMemories',
                style: LunaTypography.label(
                  colors.accent,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ).copyWith(fontFeatures: LunaTypography.liningDigits),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// -- Search bar --
class _SearchBar extends StatelessWidget {
  final TextEditingController controller;
  final PhaseColors colors;
  const _SearchBar({required this.controller, required this.colors});

  @override
  Widget build(BuildContext context) {
    final gutter = LunaTokens.pageGutter(context);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gutter),
      child: Container(
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: colors.onSurface.withValues(alpha: 0.09),
            width: 0.8,
          ),
        ),
        child: Row(
          children: [
            const SizedBox(width: 14),
            Icon(
              Icons.search_rounded,
              color: colors.onSurface.withValues(alpha: 0.45),
              size: 18,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: controller,
                style: LunaTypography.body(
                  colors.onSurface,
                  fontSize: 13.5,
                  height: 1.3,
                ),
                decoration: InputDecoration(
                  hintText: 'Search what Luna remembers...',
                  hintStyle: LunaTypography.body(
                    colors.onSurface.withValues(alpha: 0.44),
                    fontSize: 13.5,
                    height: 1.3,
                  ),
                  border: InputBorder.none,
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(vertical: 13),
                ),
              ),
            ),
            // Clear button -- only visible when typing
            AnimatedBuilder(
              animation: controller,
              builder: (_, __) {
                if (controller.text.isEmpty) return const SizedBox(width: 14);
                return IconButton(
                  onPressed: () {
                    controller.clear();
                    FocusScope.of(context).unfocus();
                  },
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Clear search',
                  icon: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: colors.onSurface.withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.close_rounded,
                      size: 13,
                      color: colors.onSurface.withValues(alpha: 0.7),
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

// -- Category filter row (unconstrained height for large text scaling) --
class _CategoryFilterRow extends StatelessWidget {
  final int totalCount;
  final Map<String, int> categoryCounts;
  final String? selectedCategory;
  final PhaseColors colors;
  final void Function(String?) onSelect;
  const _CategoryFilterRow({
    required this.totalCount,
    required this.categoryCounts,
    required this.selectedCategory,
    required this.colors,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final gutter = LunaTokens.pageGutter(context);
    final categories = categoryCounts.keys
        .where((c) => c != LunaMemoryEntry.categoryCommunicationMeta && (categoryCounts[c] ?? 0) > 0)
        .toList();
    if (totalCount == 0 && categories.isEmpty) return const SizedBox.shrink();

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.symmetric(horizontal: gutter, vertical: 2),
      child: Row(
        children: [
          _buildAllChip(),
          for (final cat in categories) ...[
            const SizedBox(width: 8),
            _buildChip(cat),
          ],
        ],
      ),
    );
  }

  Widget _buildAllChip() {
    final isSelected = selectedCategory == null;
    final accent = colors.accent;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => onSelect(null),
        borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: isSelected ? colors.primary.withValues(alpha: 0.22) : colors.surface,
            borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
            border: Border.all(
              color: isSelected
                  ? accent.withValues(alpha: 0.58)
                  : colors.onSurface.withValues(alpha: 0.1),
              width: isSelected ? 1.1 : 0.7,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.auto_awesome_outlined,
                size: 13.5,
                color: isSelected ? accent : colors.onSurface.withValues(alpha: 0.65),
              ),
              const SizedBox(width: 6),
              Text(
                'All ($totalCount)',
                style: LunaTypography.label(
                  isSelected ? accent : colors.onSurface.withValues(alpha: 0.74),
                  fontSize: 12,
                  fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                ).copyWith(fontFeatures: LunaTypography.liningDigits),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildChip(String cat) {
    final meta = _metaFor(cat);
    final isSelected = selectedCategory == cat;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => onSelect(cat),
        borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: isSelected
                ? meta.accent.withValues(alpha: 0.18)
                : colors.surface,
            borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
            border: Border.all(
              color: isSelected
                  ? meta.accent.withValues(alpha: 0.52)
                  : colors.onSurface.withValues(alpha: 0.1),
              width: isSelected ? 1.1 : 0.7,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                meta.icon,
                size: 13.5,
                color: isSelected
                    ? meta.accent
                    : colors.onSurface.withValues(alpha: 0.65),
              ),
              const SizedBox(width: 6),
              Text(
                '${meta.label} (${categoryCounts[cat]})',
                style: LunaTypography.label(
                  isSelected
                      ? meta.accent
                      : colors.onSurface.withValues(alpha: 0.74),
                  fontSize: 12,
                  fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                ).copyWith(fontFeatures: LunaTypography.liningDigits),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// -- The memory list --
class _MemoryList extends StatelessWidget {
  final List<LunaMemoryEntry> memories;
  final PhaseColors colors;
  final void Function(LunaMemoryEntry) onDelete;
  final void Function(LunaMemoryEntry) onEdit;
  const _MemoryList({
    required this.memories,
    required this.colors,
    required this.onDelete,
    required this.onEdit,
  });

  @override
  Widget build(BuildContext context) {
    final gutter = LunaTokens.pageGutter(context);
    final bottomPad = MediaQuery.paddingOf(context).bottom + 28;
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(gutter, 4, gutter, bottomPad),
      sliver: SliverList.separated(
        itemCount: memories.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (_, i) => _MemoryCard(
          memory: memories[i],
          colors: colors,
          onDelete: onDelete,
          onEdit: onEdit,
        ).animate().fadeIn(delay: Duration(milliseconds: i * 25), duration: 280.ms),
      ),
    );
  }
}

// -- Individual memory card with swipe-to-dismiss, tap menu, and edit button --
class _MemoryCard extends StatelessWidget {
  final LunaMemoryEntry memory;
  final PhaseColors colors;
  final void Function(LunaMemoryEntry) onDelete;
  final void Function(LunaMemoryEntry) onEdit;
  const _MemoryCard({
    required this.memory,
    required this.colors,
    required this.onDelete,
    required this.onEdit,
  });

  String _relativeTime(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays == 1) return 'yesterday';
    if (diff.inDays < 7) return '${diff.inDays} days ago';
    if (diff.inDays < 30) return '${(diff.inDays / 7).floor()}w ago';
    return '${dt.day}/${dt.month}/${dt.year}';
  }

  void _openActions(BuildContext context) {
    HapticFeedback.selectionClick();
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => _MemoryActionSheet(
        memory: memory,
        colors: colors,
        onEdit: () => onEdit(memory),
        onDelete: () => onDelete(memory),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final meta = _metaFor(memory.category);
    if (memory.category == 'communication_meta') return const SizedBox.shrink();

    return Dismissible(
      key: ValueKey(memory.id),
      direction: DismissDirection.endToStart,
      onDismissed: (_) => onDelete(memory),
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        decoration: BoxDecoration(
          color: const Color(0xFFE07D7D).withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(LunaTokens.radiusInset),
        ),
        child: const Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.delete_outline_rounded, color: Color(0xFFE07D7D), size: 20),
            SizedBox(height: 2),
            Text(
              'Remove',
              style: TextStyle(
                color: Color(0xFFE07D7D),
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
      child: Material(
        color: colors.surface,
        borderRadius: BorderRadius.circular(LunaTokens.radiusInset),
        child: InkWell(
          onTap: () => _openActions(context),
          onLongPress: () => _openActions(context),
          borderRadius: BorderRadius.circular(LunaTokens.radiusInset),
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 13, 10, 14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(LunaTokens.radiusInset),
              border: Border.all(
                color: meta.accent.withValues(alpha: 0.18),
                width: 0.9,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: meta.accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  alignment: Alignment.center,
                  child: Icon(meta.icon, size: 17, color: meta.accent),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 2,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            meta.label,
                            style: LunaTypography.eyebrow(
                              meta.accent,
                              fontSize: 10.5,
                            ),
                          ),
                          Text(
                            '· ${_relativeTime(memory.createdAt)}',
                            style: LunaTypography.label(
                              colors.onSurface.withValues(alpha: 0.5),
                              fontSize: 11,
                              fontWeight: FontWeight.w400,
                            ).copyWith(fontFeatures: LunaTypography.liningDigits),
                          ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text(
                        memory.content,
                        style: LunaTypography.body(
                          colors.onSurface.withValues(alpha: 0.88),
                          fontSize: 13.5,
                          height: 1.45,
                        ),
                        maxLines: 5,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => onEdit(memory),
                  tooltip: 'Edit memory',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                  icon: Icon(
                    Icons.edit_outlined,
                    size: 16,
                    color: colors.onSurface.withValues(alpha: 0.42),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// -- Action sheet --
class _MemoryActionSheet extends StatelessWidget {
  final LunaMemoryEntry memory;
  final PhaseColors colors;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  const _MemoryActionSheet({
    required this.memory,
    required this.colors,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final meta = _metaFor(memory.category);
    return SafeArea(
      top: false,
      child: Container(
        margin: const EdgeInsets.fromLTRB(14, 0, 14, 14),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(LunaTokens.radiusCard),
          border: Border.all(
            color: colors.onSurface.withValues(alpha: 0.08),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 12),
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: colors.onSurface.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
              ),
            ),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: meta.accent.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(9),
                        ),
                        child: Icon(meta.icon, size: 16, color: meta.accent),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          meta.label,
                          style: LunaTypography.cardTitle(colors.onSurface, fontSize: 19),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(context).height * 0.28,
                    ),
                    child: SingleChildScrollView(
                      child: Text(
                        memory.content,
                        style: LunaTypography.body(
                          colors.onSurface.withValues(alpha: 0.78),
                          fontSize: 13.5,
                          height: 1.48,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            Divider(color: colors.onSurface.withValues(alpha: 0.08), height: 1),
            _ActionRow(
              icon: Icons.edit_outlined,
              label: 'Edit memory',
              color: colors.onSurface.withValues(alpha: 0.88),
              onTap: () {
                Navigator.pop(context);
                onEdit();
              },
            ),
            Divider(color: colors.onSurface.withValues(alpha: 0.08), height: 1),
            _ActionRow(
              icon: Icons.delete_outline_rounded,
              label: 'Remove from memory',
              color: const Color(0xFFE07D7D),
              onTap: () {
                Navigator.pop(context);
                onDelete();
              },
            ),
            const SizedBox(height: 6),
          ],
        ),
      ),
    );
  }
}

class _ActionRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;
  const _ActionRow({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 15),
        child: Row(
          children: [
            Icon(icon, color: color, size: 19),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                label,
                style: LunaTypography.body(
                  color,
                  fontSize: 14.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// -- Delete confirmation dialog --
class _DeleteConfirmDialog extends StatelessWidget {
  final LunaMemoryEntry memory;
  final PhaseColors colors;
  const _DeleteConfirmDialog({required this.memory, required this.colors});

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(LunaTokens.radiusCard),
      ),
      title: Text(
        'Remove this memory?',
        style: LunaTypography.cardTitle(colors.onSurface, fontSize: 20),
      ),
      content: Text(
        'Luna will stop referencing this note. This cannot be undone.',
        style: LunaTypography.body(
          colors.onSurface.withValues(alpha: 0.7),
          fontSize: 13.5,
          height: 1.45,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(
            'Keep it',
            style: LunaTypography.label(
              colors.onSurface.withValues(alpha: 0.65),
              fontSize: 13.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(
            'Remove',
            style: LunaTypography.label(
              const Color(0xFFE07D7D),
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

// -- Edit memory bottom sheet --
class _EditMemorySheet extends StatefulWidget {
  final LunaMemoryEntry memory;
  final PhaseColors colors;
  const _EditMemorySheet({required this.memory, required this.colors});

  @override
  State<_EditMemorySheet> createState() => _EditMemorySheetState();
}

class _EditMemorySheetState extends State<_EditMemorySheet> {
  late TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.memory.content);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = widget.colors;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(
          left: 14,
          right: 14,
          bottom: MediaQuery.of(context).viewInsets.bottom + 14,
        ),
        child: Container(
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(LunaTokens.radiusCard),
            border: Border.all(
              color: colors.onSurface.withValues(alpha: 0.08),
            ),
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 12),
                Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: colors.onSurface.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(LunaTokens.radiusPill),
                  ),
                ),
                const SizedBox(height: 18),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Correct what Luna remembers',
                        style: LunaTypography.cardTitle(colors.onSurface, fontSize: 20),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'She will update her understanding accordingly.',
                        style: LunaTypography.body(
                          colors.onSurface.withValues(alpha: 0.58),
                          fontSize: 12.5,
                        ),
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        controller: _ctrl,
                        autofocus: true,
                        maxLines: 5,
                        minLines: 2,
                        style: LunaTypography.body(
                          colors.onSurface,
                          fontSize: 14,
                          height: 1.5,
                        ),
                        decoration: InputDecoration(
                          filled: true,
                          fillColor: colors.background,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide(
                              color: colors.onSurface.withValues(alpha: 0.08),
                            ),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide(
                              color: colors.onSurface.withValues(alpha: 0.08),
                            ),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide(color: colors.primary),
                          ),
                          contentPadding: const EdgeInsets.all(14),
                        ),
                      ),
                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton(
                          onPressed: () => Navigator.pop(context, _ctrl.text),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: colors.primary,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(LunaTokens.radiusButton),
                            ),
                          ),
                          child: Text(
                            'Update memory',
                            style: LunaTypography.body(
                              Colors.white,
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// -- Empty state --
class _EmptyState extends StatelessWidget {
  final PhaseColors colors;
  final bool hasFilter;
  const _EmptyState({required this.colors, required this.hasFilter});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: LunaTokens.pageGutter(context) + 12),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 60,
              height: 60,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: colors.primary.withValues(alpha: 0.14),
                border: Border.all(
                  color: colors.primary.withValues(alpha: 0.25),
                ),
              ),
              child: Icon(
                hasFilter
                    ? Icons.search_off_rounded
                    : Icons.auto_awesome_outlined,
                size: 26,
                color: colors.accent,
              ),
            ).animate().scale(duration: 450.ms, curve: Curves.easeOutBack),
            const SizedBox(height: 16),
            Text(
              hasFilter ? 'No memories here yet' : 'Nothing stored yet',
              textAlign: TextAlign.center,
              style: LunaTypography.cardTitle(
                colors.onSurface.withValues(alpha: 0.86),
                fontSize: 21,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              hasFilter
                  ? 'Try a different filter or search keyword.'
                  : 'Start talking with Luna and she will quietly remember what matters to you.',
              textAlign: TextAlign.center,
              style: LunaTypography.body(
                colors.onSurface.withValues(alpha: 0.56),
                fontSize: 13.5,
                height: 1.5,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// -- Shimmer loading placeholder --
class _LoadingShimmer extends StatelessWidget {
  final PhaseColors colors;
  const _LoadingShimmer({required this.colors});

  @override
  Widget build(BuildContext context) {
    final gutter = LunaTokens.pageGutter(context);
    return SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: gutter, vertical: 4),
      sliver: SliverList.separated(
        itemCount: 5,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (_, i) => Container(
          height: 80,
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(LunaTokens.radiusInset),
          ),
        )
            .animate(onPlay: (c) => c.repeat())
            .shimmer(duration: 1200.ms, color: colors.primary.withValues(alpha: 0.06)),
      ),
    );
  }
}
