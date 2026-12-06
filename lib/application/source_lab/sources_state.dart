import '../../domain/domain.dart';

/// Filter option for source enablement status.
enum SourceEnabledFilter { all, enabledOnly, disabledOnly }

/// Filter option for source health check status.
enum SourceHealthFilter { all, okOnly, failedOnly, uncheckedOnly }

/// Immutable state managed by [SourcesController].
class SourcesState {
  final List<BookSource> sources;
  final String selectedGroup;
  final String searchQuery;
  final SourceEnabledFilter enabledFilter;
  final SourceHealthFilter healthFilter;
  final Set<String> selectedIds;
  final bool isLoading;
  final bool isImporting;
  final bool isCheckingHealth;
  final int healthCheckedCount;
  final int healthTotalCount;
  final int healthOkCount;
  final int healthFailedCount;
  final String? statusMessage;
  final String? errorMessage;

  const SourcesState({
    this.sources = const <BookSource>[],
    this.selectedGroup = '全部',
    this.searchQuery = '',
    this.enabledFilter = SourceEnabledFilter.all,
    this.healthFilter = SourceHealthFilter.all,
    this.selectedIds = const <String>{},
    this.isLoading = false,
    this.isImporting = false,
    this.isCheckingHealth = false,
    this.healthCheckedCount = 0,
    this.healthTotalCount = 0,
    this.healthOkCount = 0,
    this.healthFailedCount = 0,
    this.statusMessage,
    this.errorMessage,
  });

  static final RegExp _groupSplitRe = RegExp(r'[,，;；]+');
  static final RegExp _separatorOnlyRe = RegExp(r'^[-_=~*·•—–\s]+$');
  static final Expando<({Map<String, int> counts, List<String> groups})>
  _groupStatsBySources =
      Expando<({Map<String, int> counts, List<String> groups})>(
        'sourcesGroupStats',
      );
  static final Expando<({int ok, int failed, int unchecked})>
  _healthCountsBySources = Expando<({int ok, int failed, int unchecked})>(
    'sourcesHealthCounts',
  );

  /// Splits composite Legado `bookSourceGroup` strings (`"---,0206⭐,最终精简版"`)
  /// into deduplicated human-readable tags, filtering pure decorative dividers.
  static List<String> parseGroupTags(String rawGroupName) {
    final seen = <String>{};
    final tags = <String>[];
    for (final rawToken in rawGroupName.split(_groupSplitRe)) {
      final token = rawToken.trim();
      if (token.isEmpty || _separatorOnlyRe.hasMatch(token)) {
        continue;
      }
      if (seen.add(token)) {
        tags.add(token);
      }
    }
    if (tags.isEmpty) {
      return const <String>['默认'];
    }
    return tags;
  }

  ({Map<String, int> counts, List<String> groups}) _groupStats() {
    if (sources.isEmpty) {
      return (counts: const <String, int>{}, groups: const <String>['全部']);
    }
    final cached = _groupStatsBySources[sources];
    if (cached != null) return cached;

    final counts = <String, int>{};
    final tagCache = <String, List<String>>{};
    for (final s in sources) {
      final tags = tagCache.putIfAbsent(
        s.groupName,
        () => parseGroupTags(s.groupName),
      );
      for (final tag in tags) {
        counts[tag] = (counts[tag] ?? 0) + 1;
      }
    }
    final sorted = counts.keys.toList()
      ..sort((a, b) {
        final countCmp = (counts[b] ?? 0).compareTo(counts[a] ?? 0);
        if (countCmp != 0) return countCmp;
        if (a == '默认' && b != '默认') return 1;
        if (b == '默认' && a != '默认') return -1;
        return a.compareTo(b);
      });
    final computed = (
      counts: Map<String, int>.unmodifiable(counts),
      groups: List<String>.unmodifiable(<String>['全部', ...sorted]),
    );
    _groupStatsBySources[sources] = computed;
    return computed;
  }

  ({int ok, int failed, int unchecked}) _healthCounts() {
    if (sources.isEmpty) {
      return (ok: 0, failed: 0, unchecked: 0);
    }
    final cached = _healthCountsBySources[sources];
    if (cached != null) return cached;

    var ok = 0;
    var failed = 0;
    var unchecked = 0;
    for (final s in sources) {
      switch (s.lastCheckStatus) {
        case SourceCheckStatus.ok:
          ok++;
        case SourceCheckStatus.error:
          failed++;
        case SourceCheckStatus.unknown:
          unchecked++;
        case SourceCheckStatus.unsupported:
          break;
      }
    }
    final computed = (ok: ok, failed: failed, unchecked: unchecked);
    _healthCountsBySources[sources] = computed;
    return computed;
  }

  /// Counts of sources belonging to each parsed group tag.
  Map<String, int> get groupCounts => _groupStats().counts;

  /// Distinct group labels starting with `'全部'`, sorted by source count
  /// descending (most populated groups first, `'默认'` last on ties).
  List<String> get groups => _groupStats().groups;

  /// Count of sources belonging to [groupName] (`'全部'` returns total).
  int countForGroup(String groupName) {
    if (groupName == '全部') return sources.length;
    return _groupStats().counts[groupName] ?? 0;
  }

  /// Count of sources whose last health check failed or timed out.
  int get failedCount => _healthCounts().failed;

  /// Count of sources whose last health check succeeded.
  int get okCount => _healthCounts().ok;

  /// Count of sources not yet health-checked.
  int get uncheckedCount => _healthCounts().unchecked;

  /// Filtered and weight-sorted visible book sources.
  List<BookSource> get filteredSources {
    final q = searchQuery.trim().toLowerCase();
    final filtered = sources.where((source) {
      if (selectedGroup != '全部') {
        if (!parseGroupTags(source.groupName).contains(selectedGroup)) {
          return false;
        }
      }
      switch (enabledFilter) {
        case SourceEnabledFilter.all:
          break;
        case SourceEnabledFilter.enabledOnly:
          if (!source.enabled) return false;
        case SourceEnabledFilter.disabledOnly:
          if (source.enabled) return false;
      }
      switch (healthFilter) {
        case SourceHealthFilter.all:
          break;
        case SourceHealthFilter.okOnly:
          if (source.lastCheckStatus != SourceCheckStatus.ok) return false;
        case SourceHealthFilter.failedOnly:
          if (source.lastCheckStatus != SourceCheckStatus.error) return false;
        case SourceHealthFilter.uncheckedOnly:
          if (source.lastCheckStatus != SourceCheckStatus.unknown) return false;
      }
      if (q.isNotEmpty) {
        final matchesName = source.name.toLowerCase().contains(q);
        final matchesUrl = source.baseUrl.toLowerCase().contains(q);
        final matchesGroup = source.groupName.toLowerCase().contains(q);
        if (!matchesName && !matchesUrl && !matchesGroup) return false;
      }
      return true;
    }).toList(growable: false);

    filtered.sort((a, b) {
      final wCmp = b.weight.compareTo(a.weight);
      if (wCmp != 0) return wCmp;
      return a.name.compareTo(b.name);
    });
    return filtered;
  }

  SourcesState copyWith({
    List<BookSource>? sources,
    String? selectedGroup,
    String? searchQuery,
    SourceEnabledFilter? enabledFilter,
    SourceHealthFilter? healthFilter,
    Set<String>? selectedIds,
    bool? isLoading,
    bool? isImporting,
    bool? isCheckingHealth,
    int? healthCheckedCount,
    int? healthTotalCount,
    int? healthOkCount,
    int? healthFailedCount,
    String? statusMessage,
    bool clearStatus = false,
    String? errorMessage,
    bool clearError = false,
  }) {
    return SourcesState(
      sources: sources ?? this.sources,
      selectedGroup: selectedGroup ?? this.selectedGroup,
      searchQuery: searchQuery ?? this.searchQuery,
      enabledFilter: enabledFilter ?? this.enabledFilter,
      healthFilter: healthFilter ?? this.healthFilter,
      selectedIds: selectedIds ?? this.selectedIds,
      isLoading: isLoading ?? this.isLoading,
      isImporting: isImporting ?? this.isImporting,
      isCheckingHealth: isCheckingHealth ?? this.isCheckingHealth,
      healthCheckedCount: healthCheckedCount ?? this.healthCheckedCount,
      healthTotalCount: healthTotalCount ?? this.healthTotalCount,
      healthOkCount: healthOkCount ?? this.healthOkCount,
      healthFailedCount: healthFailedCount ?? this.healthFailedCount,
      statusMessage: clearStatus
          ? null
          : (statusMessage ?? this.statusMessage),
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}
