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
  late final HonorOfKingsCatalog _catalog = ref.read(honorOfKingsCatalogProvider);
  TabController? _tabs;
  int? _imageIndex;
  List<String> _ids = const [];
  Timer? _settleTimer;
  Timer? _warmTimer;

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
    _settleTimer?.cancel();
    _warmTimer?.cancel();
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
    if (!mounted || _tabs?.index != index || feed.rooms.isEmpty || _ids.length < 2) return;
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
          : TabBarView(
              controller: tabs,
              physics: const PureLivePageScrollPhysics(),
              children: [
                for (var index = 0; index < ids.length; index++)
                  LiveImageRequestScope(
                    key: ValueKey('hok-image-${ids[index]}'),
                    active: index == _imageIndex,
                    child: _HonorOfKingsPlatformView(key: ValueKey('hok-${ids[index]}'), platform: ids[index]),
                  ),
              ],
            ),
    );
  }
}

class _HonorOfKingsPlatformView extends ConsumerWidget {
  const new({required this.platform, super.key});

  final String platform;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final catalog = ref.read(honorOfKingsCatalogProvider);
    final site = ref.read(sitesProvider).of(platform);
    return RoomFeedView(
      feed: catalog.feedOf(platform),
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
