import 'package:flutter_test/flutter_test.dart';
import 'package:live_core/live_core.dart';
import 'package:pure_live/features/honor_of_kings/hok_catalog.dart';

final class _FakeSite extends LiveSite {
  _FakeSite(this.id);

  @override
  final String id;

  @override
  String get name => id;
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
}
