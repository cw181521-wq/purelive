import 'package:live_core/live_core.dart';
import 'package:pure_live/shared/rooms/room_texts.dart';

/// How results are ordered (3.x `LiveSearchSortMode`).
enum SearchSortMode {
  /// Live state, then keyword match, audience, followers, and platform order.
  smart,

  /// Platform order, then audience, then followers.
  platform,

  /// Audience, then platform order, then followers.
  audience,

  /// Followers, then audience, then platform order.
  followers,
}

/// Filtering and ordering of search results (3.x `LiveSearchRanking`).
abstract final class SearchRanking {
  /// [rooms] without offline ones unless [includeOffline], optionally
  /// keeping only rooms whose title matches [keyword] when [titleOnly] is
  /// true, ordered by [mode]. Live rooms come first, then playable replays
  /// (3.x put replays with offline rooms), then the rest; "offline" means
  /// not playable now, so hiding offline rooms keeps replays.
  static List<LiveRoom> apply({
    required Iterable<LiveRoom> rooms,
    required SearchSortMode mode,
    required bool includeOffline,
    required List<String> platformOrder,
    required int Function(LiveRoom left, LiveRoom right) audienceCompare,
    String keyword = '',
    bool titleOnly = false,
  }) {
    final ranks = {for (var i = 0; i < platformOrder.length; i++) platformOrder[i].trim().toLowerCase(): i};
    final word = keyword.trim();
    return [
      for (final room in rooms)
        if ((includeOffline || room.isPlayableNow) && (!titleOnly || matchesTitle(room, word))) room,
    ]..sort(
      (a, b) => compare(
        a,
        b,
        mode: mode,
        platformRanks: ranks,
        audienceCompare: audienceCompare,
        keyword: word,
      ),
    );
  }

  /// Whether [room]'s title contains [keyword] (phrase or every token).
  static bool matchesTitle(LiveRoom room, String keyword) => roomMatchesKeyword(room, keyword);

  /// Relevance score of [room] for [keyword] (higher is closer).
  static int relevanceScore(LiveRoom room, String keyword) => roomKeywordScore(room, keyword);

  /// The order of [a] and [b] under [mode].
  static int compare(
    LiveRoom a,
    LiveRoom b, {
    required SearchSortMode mode,
    required Map<String, int> platformRanks,
    required int Function(LiveRoom left, LiveRoom right) audienceCompare,
    String keyword = '',
  }) {
    final state = _stateRank(b).compareTo(_stateRank(a));
    if (state != 0) return state;
    if (mode == SearchSortMode.smart && keyword.trim().isNotEmpty) {
      final relevance = relevanceScore(b, keyword).compareTo(relevanceScore(a, keyword));
      if (relevance != 0) return relevance;
    }
    int platform() => (platformRanks[a.platform] ?? platformRanks.length).compareTo(
      platformRanks[b.platform] ?? platformRanks.length,
    );
    int audience() => audienceCompare(a, b);
    int followers() => followerCount(b).compareTo(followerCount(a));
    final order = switch (mode) {
      SearchSortMode.smart => [audience, followers, platform],
      SearchSortMode.platform => [platform, audience, followers],
      SearchSortMode.audience => [audience, platform, followers],
      SearchSortMode.followers => [followers, audience, platform],
    };
    for (final comparison in order) {
      final result = comparison();
      if (result != 0) return result;
    }
    final title = a.title.toLowerCase().compareTo(b.title.toLowerCase());
    if (title != 0) return title;
    return a.identityKey.compareTo(b.identityKey);
  }

  static int _stateRank(LiveRoom room) => room.isLiveNow ? 2 : (room.isPlayableNow ? 1 : 0);

  /// The follower count of [room]: its own field, else the audience when
  /// that counts followers (3.x).
  static int followerCount(LiveRoom room) {
    final explicit = parseAudienceNumber(room.followers);
    if (explicit > 0) return explicit;
    if (room.effectiveAudienceMetricType == AudienceMetricType.followers) return parseAudienceNumber(room.watching);
    return 0;
  }
}
