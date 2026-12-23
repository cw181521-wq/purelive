import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:live_core/live_core.dart';
import 'package:live_ui/live_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pure_live/app/services.dart';
import 'package:pure_live/features/honor_of_kings/hok_catalog.dart';
import 'package:pure_live/features/honor_of_kings/honor_of_kings_page.dart';
import 'package:pure_live/routes/route_args.dart';
import 'package:pure_live/shared/rooms/room_grid.dart';

import '../../support.dart';

final class _FakeSite extends LiveSite {
  new(this.id, {this.rooms = const []});

  @override
  final String id;

  final List<LiveRoom> rooms;

  @override
  String get name => id;

  @override
  Future<List<LiveCategory>> getCategories(int page, int pageSize) async => [
    LiveCategory(
      id: 'games',
      name: '手游',
      children: [LiveArea(platform: id, areaType: '1', areaId: 'hok', areaName: '王者荣耀')],
    ),
  ];

  @override
  Future<LiveCategoryResult> getCategoryRooms(LiveArea category, {int page = 1, int pageSize = 30}) async =>
      LiveCategoryResult(rooms: page == 1 ? rooms : const [], hasMore: false);
}

void main() {
  test('honorOfKingsPlatforms places Douyin, Huya, and Douyu first and excludes IPTV/voice', () {
    final sites = SiteRegistry({
      for (final id in [
        SiteIds.bilibili,
        SiteIds.douyu,
        SiteIds.huya,
        SiteIds.douyin,
        SiteIds.kuaishou,
        SiteIds.missevan,
        SiteIds.iptv,
        SiteIds.twitch,
      ])
        id: () => _FakeSite(id),
    });

    final ordered = honorOfKingsPlatforms(sites, [
      SiteIds.bilibili,
      SiteIds.douyu,
      SiteIds.huya,
      SiteIds.douyin,
      SiteIds.kuaishou,
      SiteIds.missevan,
      SiteIds.iptv,
      SiteIds.twitch,
    ]);

    expect(ordered.take(5).toList(), [
      SiteIds.douyin,
      SiteIds.huya,
      SiteIds.douyu,
      SiteIds.kuaishou,
      SiteIds.bilibili,
    ]);
    expect(ordered, contains(SiteIds.twitch));
    expect(ordered, isNot(contains(SiteIds.iptv)));
    expect(ordered, isNot(contains(SiteIds.missevan)));
  });

  test('findHonorOfKingsArea prefers exact match over partial or English alias', () {
    final categories = [
      LiveCategory(
        id: '1',
        name: '手游',
        children: const [
          LiveArea(platform: SiteIds.bilibili, areaType: '1', areaId: '10', areaName: '王者荣耀同人'),
          LiveArea(platform: SiteIds.bilibili, areaType: '1', areaId: '35', areaName: '王者荣耀'),
        ],
      ),
    ];

    final found = findHonorOfKingsArea(categories);
    expect(found?.areaId, '35');
    expect(found?.areaName, '王者荣耀');
  });

  testWidgets('HonorOfKingsPage in-page search filters rooms by title and streamer', (tester) async {
    await loadStrings();
    tester.view
      ..physicalSize = const Size(1000, 800)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final services = (await tester.runAsync(testServices))!;
    addTearDown(() => tester.runAsync(services.close));
    final douyin = _FakeSite(
      SiteIds.douyin,
      rooms: [
        LiveRoom(
          platform: SiteIds.douyin,
          roomId: '101',
          title: '国服露娜教学冲分',
          nick: '小李',
          liveStatus: LiveStatus.live,
          popularity: '800',
          audienceMetricType: AudienceMetricType.popularity,
        ),
        LiveRoom(
          platform: SiteIds.douyin,
          roomId: '102',
          title: '日常巅峰赛五排',
          nick: '阿强',
          liveStatus: LiveStatus.live,
          popularity: '1200',
          audienceMetricType: AudienceMetricType.popularity,
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appServicesProvider.overrideWithValue(services),
          sitesProvider.overrideWithValue(SiteRegistry({SiteIds.douyin: () => douyin})),
        ],
        child: MaterialApp(
          theme: const LiveTheme(primaryColor: Colors.indigo).light,
          home: const LiveUiScope(
            config: LiveUiConfig(),
            child: HonorOfKingsPage(route: RouteArgs(route: '/honor_of_kings')),
          ),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    expect(find.byType(RoomGridCard), findsNWidgets(2));
    await tester.enterText(find.byKey(const ValueKey('hok-search-field')), '露娜');
    await tester.pump();
    expect(find.byKey(const ValueKey('hok-search-summary')), findsOneWidget);
    final cards = tester.widgetList<RoomGridCard>(find.byType(RoomGridCard)).toList();
    expect(cards.map((card) => card.room.roomId), ['101']);

    await tester.tap(find.byKey(const ValueKey('hok-search-clear')));
    await tester.pumpAndSettle();
    expect(find.byType(RoomGridCard), findsNWidgets(2));
  });
}
