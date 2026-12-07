import 'package:meta/meta.dart';

/// How the live player keeps up with the broadcast edge.
enum LiveChaseMode {
  /// Never automatically speeds up or jumps; manual catch-up stays available.
  off,

  /// Gently accelerates playback (`1.12x`–`1.22x`) when buffer builds up, and
  /// seeks directly only when severely behind.
  smooth,

  /// Seeks directly toward the buffer edge once delay exceeds the trigger.
  aggressive;

  /// Resolves a stored setting string; defaults to [smooth].
  static LiveChaseMode parse(String? raw) => switch (raw) {
    'off' => LiveChaseMode.off,
    'aggressive' => LiveChaseMode.aggressive,
    _ => LiveChaseMode.smooth,
  };
}

/// Platform-tuned demuxer buffering and catch-up thresholds for live streams.
///
/// Douyu FLV links expire every ~300 s and are spliced by `FlvSplicer`, so
/// Douyu keeps a wider safety margin than direct low-latency domestic sites.
/// Overseas relayed platforms keep extra jitter headroom.
@immutable
final class LiveBufferProfile {
  /// Creates a buffer profile.
  const new({
    required this.cacheSecs,
    required this.readaheadSecs,
    required this.chaseStartSecs,
    required this.chaseStopSecs,
    required this.hardSeekSecs,
    required this.edgeMarginSecs,
  });

  /// `mpv` `cache-secs` when disk rewind is off.
  final int cacheSecs;

  /// `mpv` `demuxer-readahead-secs`.
  final double readaheadSecs;

  /// Buffer depth (seconds) above which auto-chasing begins.
  final double chaseStartSecs;

  /// Buffer depth (seconds) at or below which auto-chasing restores `1.0x`.
  final double chaseStopSecs;

  /// Buffer depth (seconds) above which smooth chasing falls back to a direct seek.
  final double hardSeekSecs;

  /// Safety margin (seconds) left before the live edge when seeking.
  final double edgeMarginSecs;

  /// Profile tuned for [site] (platform id, e.g. `'douyu'`).
  static LiveBufferProfile forSite(String? site) => switch (site?.toLowerCase().trim()) {
    'douyu' => const LiveBufferProfile(
      cacheSecs: 8,
      readaheadSecs: 1.5,
      chaseStartSecs: 4.0,
      chaseStopSecs: 1.8,
      hardSeekSecs: 12.0,
      edgeMarginSecs: 1.8,
    ),
    'twitch' || 'soop' || 'kick' || 'chzzk' || 'youtube' || 'tiktok' => const LiveBufferProfile(
      cacheSecs: 15,
      readaheadSecs: 3.0,
      chaseStartSecs: 7.0,
      chaseStopSecs: 3.5,
      hardSeekSecs: 18.0,
      edgeMarginSecs: 3.0,
    ),
    _ => const LiveBufferProfile(
      cacheSecs: 4,
      readaheadSecs: 1.0,
      chaseStartSecs: 2.2,
      chaseStopSecs: 1.0,
      hardSeekSecs: 8.0,
      edgeMarginSecs: 1.0,
    ),
  };

  @override
  bool operator ==(Object other) =>
      other is LiveBufferProfile &&
      other.cacheSecs == cacheSecs &&
      other.readaheadSecs == readaheadSecs &&
      other.chaseStartSecs == chaseStartSecs &&
      other.chaseStopSecs == chaseStopSecs &&
      other.hardSeekSecs == hardSeekSecs &&
      other.edgeMarginSecs == edgeMarginSecs;

  @override
  int get hashCode => Object.hash(cacheSecs, readaheadSecs, chaseStartSecs, chaseStopSecs, hardSeekSecs, edgeMarginSecs);
}
