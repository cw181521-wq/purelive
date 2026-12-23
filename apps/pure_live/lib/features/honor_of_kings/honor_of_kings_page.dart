import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:live_core/live_core.dart';
import 'package:live_store/live_store.dart';
import 'package:live_ui/live_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pure_live/app/services.dart';
import 'package:pure_live/features/honor_of_kings/hok_catalog.dart';
import 'package:pure_live/i18n/i18n.dart';
import 'package:pure_live/routes/app_navigator.dart';
import 'package:pure_live/routes/route_args.dart';
import 'package:pure_live/routes/route_path.dart';
import 'package:pure_live/shared/rooms/paging.dart';
import 'package:pure_live/shared/rooms/platform_picker.dart';
import 'package:pure_live/shared/rooms/room_cards.dart';
import 'package:pure_live/shared/rooms/room_feed.dart';
import 'package:pure_live/shared/rooms/room_grid.dart';
import 'package:pure_live/shared/rooms/room_texts.dart';

String? _directoryNoticeOf(LiveSite site) {
  if (site is! LiveDirectoryNotice) return null;
  final key = 'popular_scope_${site.id}';
  return i18nExists(key) ? i18n(key) : i18n((site as LiveDirectoryNotice).directoryNoticeKey);
}

/// Dedicated Honor of Kings (`王者荣耀`) live stream page with platform tabs inside.
///
/// Orders Douyin, Huya, and Douyu first by default, followed by the user's other
/// visible gaming platforms, reusing [RoomFeedView] and [PlatformPicker].
class HonorOfKingsPage extends ConsumerStatefulWidget {
  /// Creates the Honor of Kings page for [route].
  const new({
    required this.route,
    this.hideAppBar = false,
    this.homeLeading,
    this.homeActions,
    this.resumeRefreshListenable,
    super.key,
  });

  /// Navigation route and arguments.
  final RouteArgs route;

  /// Whether the enclosing home shell is temporarily hiding the top bar.
  final bool hideAppBar;

  /// Optional leading button supplied by the home shell on narrow screens.
  final Widget? homeLeading;

  /// Optional trailing actions supplied by the home shell on narrow screens.
  final List<Widget>? homeActions;

  /// Notifies when returning from background to refresh the active platform.
  final Listenable? resumeRefreshListenable;

  @override
  ConsumerState<HonorOfKingsPage> createState() => _HonorOfKingsPageState();
}

class _HonorOfKingsPageState extends ConsumerState<HonorOfKingsPage> with TickerProviderStateMixin {
  static const int _autoScanTarget = 120;
  static const int _scanBatchSize = 30;
  static const int _scanDeepStep = 90;
  static const int _sufficientMatches = 12;

  late final HonorOfKingsCatalog _catalog = ref.read(honorOfKingsCatalogProvider);
  final TextEditingController _search = TextEditingController();
  TabController? _tabs;
  int? _imageIndex;
  List<String> _ids = const [];
  String _query = '';
  int _scanGeneration = 0;
  Timer? _settleTimer;
  Timer? _warmTimer;
  Timer? _scanTimer;

  @override
  void initState() {
    super.initState();
    widget.resumeRefreshListenable?.addListener(_refreshCurrent);
    _catalog.onRankingChanged = _refreshCurrent;
  }

  @override
  void didUpdateWidget(HonorOfKingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resumeRefreshListenable != widget.resumeRefreshListenable) {
      oldWidget.resumeRefreshListenable?.removeListener(_refreshCurrent);
      widget.resumeRefreshListenable?.addListener(_refreshCurrent);
    }
  }

  @override
  void dispose() {
    widget.resumeRefreshListenable?.removeListener(_refreshCurrent);
    if (_catalog.onRankingChanged == _refreshCurrent) _catalog.onRankingChanged = null;
    _scanGeneration++;
    _settleTimer?.cancel();
    _warmTimer?.cancel();
    _scanTimer?.cancel();
    _search.dispose();
    _tabs?.animation?.removeListener(_imageTabChanged);
    _tabs?.removeListener(_tabChanged);
    _tabs?.dispose();
    super.dispose();
  }

  String? get _current {
    final tabs = _tabs;
    if (tabs == null || _ids.isEmpty) return null;
    return _ids[tabs.index.clamp(0, _ids.length - 1)];
  }

  int get _firstCount {
    final width = MediaQuery.sizeOf(context).width;
    if (!usesDesktopPages(width)) return phonePageSize;
    final picked = _catalog.pageSize;
    if (picked != null && picked > 0) return picked;
    return pageSizesOf(ref.read(storeProvider).settings, width).size;
  }

  void _refreshCurrent() {
    final current = _current;
    if (!mounted || current == null) return;
    unawaited(_catalog.feedOf(current).refresh(count: _firstCount));
  }

  void _onQueryChanged(String value) {
    final next = value.trim();
    if (next == _query) return;
    _scanGeneration++;
    _scanTimer?.cancel();
    setState(() => _query = next);
    if (next.isEmpty) return;
    _scanTimer = Timer(const Duration(milliseconds: 220), () => unawaited(_ensureScannedForFilter()));
  }

  void _clearQuery() {
    _search.clear();
    _onQueryChanged('');
  }

  List<LiveRoom> _matchedRooms(List<LiveRoom> rooms, String query) => [
    for (final room in rooms)
      if (roomMatchesKeyword(room, query, includeNick: true)) room,
  ];

  Future<void> _ensureScannedForFilter({int additionalRooms = 0}) async {
    final platform = _current;
    final query = _query;
    if (!mounted || platform == null || query.isEmpty) return;
    final generation = ++_scanGeneration;
    final feed = _catalog.feedOf(platform);
    await feed.open(count: _firstCount);
    final target = additionalRooms > 0 ? feed.rooms.length + additionalRooms : _autoScanTarget;
    while (mounted &&
        generation == _scanGeneration &&
        platform == _current &&
        _query == query &&
        feed.hasMore &&
        feed.rooms.length < target) {
      if (additionalRooms == 0 && _matchedRooms(feed.rooms, query).length >= _sufficientMatches) break;
      final before = feed.rooms.length;
      await feed.ensure(before + _scanBatchSize);
      if (feed.rooms.length == before && feed.error != null) break;
    }
  }

  void _syncTabs(List<String> ids) {
    if (listEquals(ids, _ids) && _tabs != null) return;
    final old = _tabs;
    final oldPlatform = _catalog.currentPlatform ?? _current;
    _ids = ids;
    if (ids.isEmpty) {
      _tabs = null;
      _imageIndex = null;
    } else {
      var index = oldPlatform == null ? -1 : ids.indexOf(oldPlatform);
      if (index < 0) index = old == null ? 0 : old.index.clamp(0, ids.length - 1);
      final tabs = TabController(
        length: ids.length,
        vsync: this,
        initialIndex: index,
        animationDuration: pureLiveTabTransitionDuration,
      )..addListener(_tabChanged);
      _tabs = tabs;
      _imageIndex = index;
      tabs.animation?.addListener(_imageTabChanged);
      _catalog.currentPlatform = ids[index];
      WidgetsBinding.instance.addPostFrameCallback((_) => _load(index));
    }
    if (old != null) {
      old.removeListener(_tabChanged);
      old.animation?.removeListener(_imageTabChanged);
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  void _tabChanged() {
    _imageTabChanged();
    final tabs = _tabs;
    if (tabs == null || tabs.indexIsChanging) return;
    final settled = ((tabs.animation?.value ?? tabs.index.toDouble()) - tabs.index).abs() < 0.001;
    if (!settled) return;
    final platform = _ids[tabs.index];
    if (_catalog.currentPlatform == platform) return;
    _catalog.currentPlatform = platform;
    _settleTimer?.cancel();
    _warmTimer?.cancel();
    final index = tabs.index;
    _settleTimer = Timer(const Duration(milliseconds: 80), () => _load(index));
  }

  void _imageTabChanged() {
    final tabs = _tabs;
    final int? next;
    if (tabs == null ||
        tabs.indexIsChanging ||
        ((tabs.animation?.value ?? tabs.index.toDouble()) - tabs.index).abs() >= 0.001) {
      next = null;
    } else {
      next = tabs.index;
    }
    if (!mounted || next == _imageIndex) return;
    setState(() => _imageIndex = next);
  }

  Future<void> _load(int index) async {
    if (!mounted || index >= _ids.length || _tabs?.index != index) return;
    final count = _firstCount;
    final feed = _catalog.feedOf(_ids[index]);
    await feed.open(count: count);
    if (!mounted || _tabs?.index != index) return;
    if (_query.isNotEmpty) {
      unawaited(_ensureScannedForFilter());
      return;
    }
    if (feed.rooms.isEmpty || _ids.length < 2) return;
    _warmTimer?.cancel();
    _warmTimer = Timer(const Duration(milliseconds: 700), () {
      if (!mounted || _tabs?.index != index) return;
      final next = index + 1 < _ids.length ? index + 1 : index - 1;
      unawaited(_catalog.feedOf(_ids[next]).open(count: count));
    });
  }

  Future<void> _pickPlatform() async {
    final tabs = _tabs;
    if (tabs == null) return;
    final screen = MediaQuery.sizeOf(context);
    final side = screen.width >= 600;
    final tall =
        !side &&
        PlatformPicker.heightOf(_ids.length, width: screen.width, textScaler: MediaQuery.textScalerOf(context)) >
            screen.height * platformPickerOpenHeight;
    final picked = await showAdaptivePanel<int>(
      context,
      side: side,
      openHeight: tall ? platformPickerOpenHeight : null,
      builder: (context) => PlatformPicker(ids: _ids, current: tabs.index),
    );
    if (picked != null && mounted && _tabs == tabs) tabs.animateTo(picked);
  }

  @override
  Widget build(BuildContext context) {
    final sites = ref.read(sitesProvider);
    final ids = honorOfKingsPlatforms(sites, watchSetting(ref, Settings.hotAreasList));
    _syncTabs(ids);
    final tabs = _tabs;
    return Scaffold(
      appBar: widget.hideAppBar
          ? null
          : AppBar(
              centerTitle: centredPageTitle,
              automaticallyImplyLeading: !widget.route.inHome,
              leading: widget.homeLeading,
              actions: widget.homeActions,
              titleSpacing: widget.homeLeading != null ? 4 : 16,
              title: tabs == null
                  ? Text(i18n('honor_of_kings_title'))
                  : Row(
                      children: [
                        Expanded(
                          child: ScrollableTabBar(
                            key: const ValueKey('hok-platform-tabs'),
                            controller: tabs,
                            isScrollable: true,
                            tabAlignment: TabAlignment.start,
                            dividerHeight: 0,
                            physics: const PureLiveBoundedScrollPhysics(),
                            endFade: tabStripEndFade,
                            tabs: [
                              for (final id in ids)
                                TabLabel(
                                  leading: PlatformLogo(id, size: 20),
                                  label: platformName(id, fallback: sites.of(id).name),
                                ),
                            ],
                          ),
                        ),
                        IconButton(
                          key: const ValueKey('hok-all-platforms'),
                          tooltip: i18n('popular_all_platforms'),
                          icon: const Icon(AppIcons.dropDown, size: 22),
                          onPressed: _pickPlatform,
                        ),
                      ],
                    ),
            ),
      body: tabs == null
          ? AppStatusView(
              type: AppStatusType.empty,
              icon: AppIcons.homeHonorOfKings,
              title: i18n('popular_no_platforms'),
              subtitle: i18n('popular_no_platforms_hint'),
              buttonText: i18n('platform_display'),
              buttonIcon: AppIcons.platformSettings,
              onButtonPressed: () => unawaited(AppNavigator.toNamed<void>(RoutePath.kSettingsHotAreas)),
            )
          : Column(
              children: [
                _searchBar(context),
                Expanded(
                  child: TabBarView(
                    controller: tabs,
                    physics: const PureLivePageScrollPhysics(),
                    children: [
                      for (var index = 0; index < ids.length; index++)
                        LiveImageRequestScope(
                          key: ValueKey('hok-image-${ids[index]}'),
                          active: index == _imageIndex,
                          child: _HonorOfKingsPlatformView(
                            key: ValueKey('hok-${ids[index]}'),
                            platform: ids[index],
                            query: _query,
                            onClearQuery: _clearQuery,
                            onScanMore: () => unawaited(_ensureScannedForFilter(additionalRooms: _scanDeepStep)),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  Widget _searchBar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final styles = context.textStyles;
    OutlineInputBorder border(Color color, double width) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(20),
      borderSide: BorderSide(color: color, width: width),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
      child: TextField(
        key: const ValueKey('hok-search-field'),
        controller: _search,
        onChanged: _onQueryChanged,
        onSubmitted: (_) => unawaited(_ensureScannedForFilter()),
        textInputAction: TextInputAction.search,
        style: styles.t14,
        decoration: InputDecoration(
          hintText: i18n('hok_search_hint'),
          hintStyle: styles.t13.copyWith(color: scheme.onSurfaceVariant),
          isDense: true,
          filled: true,
          fillColor: scheme.surfaceContainerLow,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          prefixIcon: const Icon(AppIcons.searchStart, size: 18),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  key: const ValueKey('hok-search-clear'),
                  tooltip: i18n('clear'),
                  onPressed: _clearQuery,
                  icon: const Icon(AppIcons.close, size: 18),
                ),
          border: border(scheme.outlineVariant, 1),
          enabledBorder: border(scheme.outlineVariant, 1),
          focusedBorder: border(scheme.primary, 1.5),
        ),
      ),
    );
  }
}

class _HonorOfKingsPlatformView extends ConsumerWidget {
  const new({
    required this.platform,
    required this.query,
    required this.onClearQuery,
    required this.onScanMore,
    super.key,
  });

  final String platform;
  final String query;
  final VoidCallback onClearQuery;
  final VoidCallback onScanMore;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final catalog = ref.read(honorOfKingsCatalogProvider);
    final feed = catalog.feedOf(platform);
    if (query.isNotEmpty) {
      return _HonorOfKingsFilteredView(
        feed: feed,
        query: query,
        onClear: onClearQuery,
        onScanMore: onScanMore,
      );
    }
    final site = ref.read(sitesProvider).of(platform);
    return RoomFeedView(
      feed: feed,
      keyPrefix: 'hok',
      notice: _directoryNoticeOf(site),
      pageSize: catalog.pageSize,
      onPageSize: (size) => catalog.pageSize = size,
      empty: (
        icon: AppIcons.homeHonorOfKings,
        title: i18n('hok_empty_title'),
        subtitle: ({required desktop}) => i18n(desktop ? 'popular_empty_desktop' : 'popular_empty_phone'),
      ),
      hiddenNote: (count) => i18n('popular_hidden_count', args: {'count': '$count'}),
      onShowHidden: () => ref.read(storeProvider).settings.set(Settings.showUnplayableInDiscover, true).ignore(),
    );
  }
}

class _HonorOfKingsFilteredView extends ConsumerWidget {
  const new({
    required this.feed,
    required this.query,
    required this.onClear,
    required this.onScanMore,
  });

  final RoomFeed feed;
  final String query;
  final VoidCallback onClear;
  final VoidCallback onScanMore;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appearance = watchCardAppearance(ref);
    final fontSizes = watchFontSizes(ref);
    final store = ref.read(storeProvider);
    final spacing = watchSetting(ref, Settings.crossAxisSpacing);
    final mainSpacing = watchSetting(ref, Settings.mainAxisSpacing);
    final scheme = Theme.of(context).colorScheme;
    final styles = context.textStyles;

    return ListenableBuilder(
      listenable: feed,
      builder: (context, _) {
        final scanned = feed.rooms;
        final indexed = [
          for (var i = 0; i < scanned.length; i++)
            if (roomMatchesKeyword(scanned[i], query, includeNick: true))
              (index: i, score: roomKeywordScore(scanned[i], query), room: scanned[i]),
        ]..sort((a, b) {
            final score = b.score.compareTo(a.score);
            return score != 0 ? score : a.index.compareTo(b.index);
          });
        final filtered = [for (final item in indexed) item.room];
        final showJump = store.settings.get(Settings.pageShowScrollTop);

        return Column(
          children: [
            Container(
              key: const ValueKey('hok-search-summary'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      i18n(
                        'hok_search_summary',
                        args: {'matched': '${filtered.length}', 'scanned': '${scanned.length}'},
                      ),
                      style: styles.t12.copyWith(color: scheme.onSurfaceVariant),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (feed.busy)
                    const Padding(
                      padding: EdgeInsets.only(right: 8),
                      child: SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                    )
                  else if (feed.hasMore)
                    TextButton(
                      key: const ValueKey('hok-search-scan-more'),
                      style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                      onPressed: onScanMore,
                      child: Text(i18n('hok_search_scan_more')),
                    ),
                ],
              ),
            ),
            Expanded(
              child: filtered.isEmpty
                  ? (feed.busy && scanned.isEmpty
                        ? const RoomGridSkeleton(key: ValueKey('hok-search-skeleton'))
                        : AppStatusView(
                            key: const ValueKey('hok-search-empty'),
                            type: AppStatusType.empty,
                            icon: AppIcons.noResults,
                            title: i18n('hok_search_empty_title', args: {'keyword': query}),
                            subtitle: i18n('hok_search_empty_desc', args: {'scanned': '${scanned.length}'}),
                            buttonText: feed.hasMore ? i18n('hok_search_scan_more') : i18n('clear'),
                            buttonIcon: feed.hasMore ? AppIcons.loadMore : AppIcons.close,
                            onButtonPressed: feed.hasMore ? onScanMore : onClear,
                          ))
                  : _HonorOfKingsFilteredGrid(
                      rooms: filtered,
                      appearance: appearance,
                      fontSizes: fontSizes,
                      spacing: spacing,
                      mainSpacing: mainSpacing,
                      showJump: showJump,
                      heroTag: 'hok-filter-${feed.platform}',
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _HonorOfKingsFilteredGrid extends ConsumerStatefulWidget {
  const new({
    required this.rooms,
    required this.appearance,
    required this.fontSizes,
    required this.spacing,
    required this.mainSpacing,
    required this.showJump,
    required this.heroTag,
  });

  final List<LiveRoom> rooms;
  final RoomCardAppearance appearance;
  final LiveFontSizes fontSizes;
  final double spacing;
  final double mainSpacing;
  final bool showJump;
  final String heroTag;

  @override
  ConsumerState<_HonorOfKingsFilteredGrid> createState() => _HonorOfKingsFilteredGridState();
}

class _HonorOfKingsFilteredGridState extends ConsumerState<_HonorOfKingsFilteredGrid> {
  final ScrollController _scroll = createPureLiveScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final geometry = RoomGridGeometry.ofGrid(
          context,
          ref,
          width: constraints.maxWidth,
          spacing: widget.spacing,
          appearance: widget.appearance,
          fontSizes: widget.fontSizes,
        );
        return Stack(
          children: [
            Positioned.fill(
              child: CustomScrollView(
                controller: _scroll,
                physics: const PureLiveScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.all(roomGridPadding).withGlassBar(context),
                    sliver: SliverGrid.builder(
                      gridDelegate: geometry.delegate(spacing: widget.spacing, mainSpacing: widget.mainSpacing),
                      itemCount: widget.rooms.length,
                      itemBuilder: (context, index) => RoomGridCard(
                        key: ValueKey('hok-match-${widget.rooms[index].identityKey}'),
                        room: widget.rooms[index],
                        sourceRooms: widget.rooms,
                        onOpen: () => unawaited(
                          AppNavigator.toLiveRoomDetail(liveRoom: widget.rooms[index], playlist: widget.rooms),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (widget.showJump)
              Positioned(
                right: 16,
                bottom: 16,
                child: JumpButtons(controller: _scroll, heroTag: widget.heroTag),
              ),
          ],
        );
      },
    );
  }
}
