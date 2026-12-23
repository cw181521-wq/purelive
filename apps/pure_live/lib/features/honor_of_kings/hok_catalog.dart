import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:live_core/live_core.dart';
import 'package:live_net/live_net.dart';
import 'package:live_store/live_store.dart';
import 'package:pure_live/app/network.dart';
import 'package:pure_live/app/services.dart';
import 'package:pure_live/shared/rooms/room_cards.dart';
import 'package:pure_live/shared/rooms/room_feed.dart';

/// Priority platform order for the Honor of Kings aggregation page:
/// Douyin, Huya, and Douyu first, followed by domestic and overseas gaming platforms.
const List<String> honorOfKingsPlatformOrder = [
  SiteIds.douyin,
  SiteIds.huya,
  SiteIds.douyu,
  SiteIds.kuaishou,
  SiteIds.bilibili,
  SiteIds.cc,
  SiteIds.yy,
  SiteIds.kugouLive,
  SiteIds.xiaohongshu,
  SiteIds.acfun,
  SiteIds.inke,
  SiteIds.youtube,
  SiteIds.twitch,
  SiteIds.tiktok,
];

const Set<String> _overseasHonorOfKingsSites = {
  SiteIds.twitch,
  SiteIds.youtube,
  SiteIds.tiktok,
  SiteIds.kick,
  SiteIds.soop,
  SiteIds.chzzk,
  SiteIds.twitcasting,
  SiteIds.niconico,
  SiteIds.showroom,
  SiteIds.picarto,
  SiteIds.bigo,
  SiteIds.fc2Live,
  SiteIds.pandaLive,
  SiteIds.liveMe,
  SiteIds.steamBroadcast,
  SiteIds.seventeenLive,
};

const Set<String> _unsupportedHonorOfKingsSites = {
  SiteIds.iptv,
  SiteIds.weibo,
  SiteIds.baiduLive,
  ...SiteIds.voiceLive,
};

const Set<String> _searchSinglePageSites = {
  SiteIds.kick,
  SiteIds.tiktok,
  SiteIds.bigo,
  SiteIds.sixRoom,
  SiteIds.lookLive,
  SiteIds.seventeenLive,
};

const Set<String> _searchUnavailableSites = {
  SiteIds.iptv,
  SiteIds.weibo,
  SiteIds.baiduLive,
  SiteIds.tiktok,
};

/// Orders available platforms for the Honor of Kings page while keeping hidden
/// platforms from [visibleHotAreas] out of the tab strip.
List<String> honorOfKingsPlatforms(SiteRegistry sites, Iterable<String> visibleHotAreas) {
  final available = sites.availableIds(visibleHotAreas);
  final eligible = [
    for (final id in available)
      if (!_unsupportedHonorOfKingsSites.contains(id)) id,
  ];
  final eligibleSet = eligible.toSet();
  return [
    for (final id in honorOfKingsPlatformOrder)
      if (eligibleSet.contains(id)) id,
    for (final id in eligible)
      if (!honorOfKingsPlatformOrder.contains(id)) id,
  ];
}

/// Finds the Honor of Kings (`王者荣耀` / `Honor of Kings`) [LiveArea] in [categories].
LiveArea? findHonorOfKingsArea(Iterable<LiveCategory> categories) {
  LiveArea? fallback;
  for (final category in categories) {
    for (final area in category.children) {
      final name = area.areaName.trim();
      final lower = name.toLowerCase();
      final short = area.shortName.trim().toLowerCase();
      if (name == '王者荣耀' || short == 'wangzherongyao' || short == 'honor-of-kings' || lower == 'honor of kings') {
        return area;
      }
      if (fallback == null &&
          (name.contains('王者荣耀') || lower.contains('honor of kings') || lower.contains('arena of valor'))) {
        fallback = area;
      }
    }
  }
  return fallback;
}

/// Whether a room returned by search fallback belongs to Honor of Kings.
bool _matchesHonorOfKingsSearchRoom(LiveRoom room) {
  if (room.liveStatus != null && room.effectiveLiveStatus == LiveStatus.offline) return false;
  final area = (room.areaReference?.areaName ?? room.area ?? '').trim().toLowerCase();
  if (area.isNotEmpty) {
    return area.contains('王者荣耀') ||
        area.contains('王者') ||
        area.contains('honor of kings') ||
        area.contains('arena of valor');
  }
  final title = room.title.trim().toLowerCase();
  return title.contains('王者') || title.contains('honor of kings') || title.contains('hok');
}

/// Catalog of Honor of Kings (`王者荣耀`) feeds across supported platforms,
/// caching resolved platform area descriptors in [MetaStore] across restarts.
final class HonorOfKingsCatalog {
  /// Creates the catalog over [services].
  new(this.services, {this._probe = readNetworkKind}) {
    _settings = services.store.settings.changes.listen(_settingChanged);
  }

  /// Meta storage key for resolved platform area mappings.
  static const String areaCacheMetaKey = 'areas.honor_of_kings.v1';

  /// Core app services.
  final AppServices services;

  final NetworkProbe _probe;
  final Map<String, RoomFeed> _feeds = {};
  final Map<String, LiveArea?> _resolvedAreas = {};
  final Map<String, Completer<LiveArea?>> _resolving = {};
  late final StreamSubscription<Setting<Object>> _settings;
  Future<void>? _metaLoaded;
  Timer? _rankTimer;

  /// Platform tab shown most recently across menu switches.
  String? currentPlatform;

  /// Desktop page size picked on the Honor of Kings page; null/0 fills window.
  int? pageSize;

  /// Invoked when audience ranking settings change and active tab should refresh.
  void Function()? onRankingChanged;

  SettingsStore get _store => services.store.settings;

  /// Active audience ranking policy.
  AudiencePolicy get policy => AudiencePolicy.of(_store);

  /// Whether unplayable rooms are visible.
  bool get showUnplayable => _store.get(Settings.showUnplayableInDiscover);

  /// Visibility filter matching Discover pages.
  bool visible(LiveRoom room) =>
      showUnplayable || !cannotPlayHere(room, signedIn: signedInOn(services.cookies, room.platform));

  /// The [RoomFeed] for [platform], created lazily and retained for the app lifetime.
  RoomFeed feedOf(String platform) => _feeds[platform] ??= RoomFeed(
    platform: platform,
    source: _HonorOfKingsSource(this, services.sites.of(platform)),
    rank: (_, rooms) => policy.rank(rooms),
    visible: visible,
    precheck: () => MobileDataNotice.precheck(_probe),
  );

  Future<void> _loadMetaCache() => _metaLoaded ??= _readMetaCache();

  Future<void> _readMetaCache() async {
    try {
      final raw = await services.store.meta.get(areaCacheMetaKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      for (final MapEntry(:key, :value) in decoded.entries) {
        if (key is String && value is Map) {
          final area = LiveArea.fromJson({
            for (final entry in value.entries)
              if (entry.key case final String k) k: entry.value,
          });
          if (area.areaId.trim().isNotEmpty) {
            _resolvedAreas.putIfAbsent(key, () => area);
          }
        }
      }
    } on Object {
      // Corrupt cache entries are ignored and re-resolved on demand.
    }
  }

  Future<void> _saveMetaCache() async {
    final encoded = <String, Object?>{
      for (final MapEntry(:key, :value) in _resolvedAreas.entries)
        if (value != null && value.areaId.trim().isNotEmpty) key: value.toJson(),
    };
    try {
      await services.store.meta.set(areaCacheMetaKey, jsonEncode(encoded));
    } on Object {
      // Cache persistence is best-effort.
    }
  }

  /// Drops any cached area mapping for [platform] so the next open re-resolves it.
  void invalidateArea(String platform) {
    _resolvedAreas.remove(platform);
    _resolving.remove(platform);
    _saveMetaCache().ignore();
  }

  /// Resolves the platform's Honor of Kings [LiveArea], or null if search fallback is needed.
  Future<LiveArea?> resolveArea(LiveSite site, {bool forceRefresh = false}) async {
    final id = site.id;
    if (!forceRefresh && _resolvedAreas.containsKey(id)) {
      return _resolvedAreas[id];
    }
    if (!forceRefresh) {
      final active = _resolving[id];
      if (active != null) return await active.future;
    }
    final completer = Completer<LiveArea?>();
    _resolving[id] = completer;
    try {
      final area = await _resolveAreaUncached(site, forceRefresh: forceRefresh);
      if (!completer.isCompleted) completer.complete(area);
      return area;
    } on Object catch (error, stack) {
      if (!completer.isCompleted) completer.completeError(error, stack);
      rethrow;
    } finally {
      if (identical(_resolving[id], completer)) _resolving.remove(id);
    }
  }

  Future<LiveArea?> _resolveAreaUncached(LiveSite site, {required bool forceRefresh}) async {
    await _loadMetaCache();
    final id = site.id;
    if (!forceRefresh && _resolvedAreas.containsKey(id)) {
      return _resolvedAreas[id];
    }

    LiveArea? matched;
    if (site is DouyinSite) {
      try {
        final areas = await site.searchAreas('王者荣耀');
        matched = findHonorOfKingsArea([LiveCategory(id: 'douyin', name: '王者荣耀', children: areas)]) ?? areas.firstOrNull;
      } on Object {
        // Fall through to general category lookup / search fallback.
      }
    }

    if (matched == null) {
      try {
        final categories = await site.getCategories(1, 1000);
        matched = findHonorOfKingsArea(categories);
      } on Object {
        // Fall back to search below when supported.
      }
    }

    if (matched != null) {
      _resolvedAreas[id] = matched;
      unawaited(_saveMetaCache());
    } else if (_searchUnavailableSites.contains(id)) {
      _resolvedAreas[id] = null;
    }
    return matched;
  }

  void _settingChanged(Setting<Object> setting) {
    final key = setting.key;
    if (key == Settings.showUnplayableInDiscover.key) {
      for (final feed in _feeds.values) {
        feed.visibilityChanged();
      }
    } else if (key == Settings.preferRealOnlineCounts.key || key == Settings.realOnlinePlatforms.key) {
      for (final feed in _feeds.values) {
        feed
          ..markStale()
          ..visibilityChanged();
      }
      _rankTimer?.cancel();
      _rankTimer = Timer(const Duration(milliseconds: 160), () => onRankingChanged?.call());
    }
  }

  /// Releases timers and cached feeds.
  void dispose() {
    _rankTimer?.cancel();
    unawaited(_settings.cancel());
    for (final feed in _feeds.values) {
      feed.dispose();
    }
    _feeds.clear();
  }
}

final class _HonorOfKingsSource implements RoomSource {
  new(this.catalog, this.site);

  final HonorOfKingsCatalog catalog;
  final LiveSite site;

  RoomSource? _delegate;
  bool _usedCachedArea = false;

  @override
  Future<RoomChunk> next(CancelToken cancel) async {
    var delegate = _delegate;
    if (delegate == null) {
      final hadCached = catalog._resolvedAreas.containsKey(site.id);
      final area = await catalog.resolveArea(site);
      if (cancel.isCancelled) return const RoomChunk([], hasMore: false);
      if (area != null) {
        _usedCachedArea = hadCached;
        delegate = _delegate = AreaRoomSource(areaRoomLoader(site, area), browseContext: area);
      } else {
        delegate = _delegate = _HonorOfKingsSearchSource(site);
      }
    }
    try {
      return await delegate.next(cancel);
    } on Object {
      if (_usedCachedArea) {
        _usedCachedArea = false;
        catalog.invalidateArea(site.id);
        final refreshedArea = await catalog.resolveArea(site, forceRefresh: true);
        if (cancel.isCancelled) return const RoomChunk([], hasMore: false);
        if (refreshedArea != null) {
          final nextDelegate = _delegate = AreaRoomSource(areaRoomLoader(site, refreshedArea), browseContext: refreshedArea);
          return await nextDelegate.next(cancel);
        }
      }
      rethrow;
    }
  }

  @override
  RoomSource restart() => _HonorOfKingsSource(catalog, site);
}

final class _HonorOfKingsSearchSource implements RoomSource {
  new(this.site);

  final LiveSite site;
  int _page = 1;

  String get _keyword => _overseasHonorOfKingsSites.contains(site.id) ? 'Honor of Kings' : '王者荣耀';

  @override
  Future<RoomChunk> next(CancelToken cancel) async {
    if (_searchUnavailableSites.contains(site.id)) return const RoomChunk([], hasMore: false);
    final rooms = await site.searchRoomsWithCancellation(_keyword, page: _page, cancel: cancel);
    _page++;
    final filtered = [
      for (final room in rooms)
        if (_matchesHonorOfKingsSearchRoom(room)) room,
    ];
    final hasMore = !_searchSinglePageSites.contains(site.id) && rooms.isNotEmpty;
    return RoomChunk(filtered, hasMore: hasMore);
  }

  @override
  RoomSource restart() => _HonorOfKingsSearchSource(site);
}

/// Provides the app-scoped [HonorOfKingsCatalog].
final Provider<HonorOfKingsCatalog> honorOfKingsCatalogProvider = Provider((ref) {
  final catalog = HonorOfKingsCatalog(
    ref.watch(appServicesProvider),
    probe: ref.watch(networkProbeProvider),
  );
  ref.onDispose(catalog.dispose);
  return catalog;
});
