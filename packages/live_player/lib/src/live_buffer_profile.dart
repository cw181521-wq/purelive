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
      cacheSecs: 7,
      readaheadSecs: 1.2,
      chaseStartSecs: 2.6,
      chaseStopSecs: 1.3,
      hardSeekSecs: 10.0,
      edgeMarginSecs: 1.3,
    ),
    'twitch' || 'soop' || 'kick' || 'chzzk' || 'youtube' || 'tiktok' => const LiveBufferProfile(
      cacheSecs: 14,
      readaheadSecs: 2.5,
      chaseStartSecs: 5.5,
      chaseStopSecs: 2.8,
      hardSeekSecs: 16.0,
      edgeMarginSecs: 2.5,
    ),
    _ => const LiveBufferProfile(
      cacheSecs: 4,
      readaheadSecs: 0.8,
      chaseStartSecs: 1.8,
      chaseStopSecs: 0.9,
      hardSeekSecs: 7.0,
      edgeMarginSecs: 0.9,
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
