import 'dart:async';

import 'package:clock/clock.dart';
import 'package:live_player/src/live_buffer_profile.dart';
import 'package:meta/meta.dart';

/// Polls a live stream's buffered lag and drives smooth speed-up or direct
/// edge seeks to keep playback close to real time.
@internal
final class LiveLatencyChaser {
  /// Creates a chaser wired to the owning session's engine callbacks.
  new({
    required this.readBuffer,
    required this.setRate,
    required this.seekEdge,
    required this.canPoll,
    required this.onUpdate,
    this.pollInterval = const Duration(seconds: 1),
    this.bufferingCooldown = const Duration(seconds: 8),
    this.warmupWindow = const Duration(seconds: 12),
  });

  /// Reads the buffered seconds ahead of live playback.
  final Future<double?> Function() readBuffer;

  /// Adjusts the native playback speed.
  final Future<void> Function(double rate) setRate;

  /// Seeks directly toward the buffered edge with [margin] headroom.
  final Future<bool> Function(Duration margin) seekEdge;

  /// Returns true only while a live source is actively playing without recovery.
  final bool Function() canPoll;

  /// Publishes `(latencySeconds, chasing, playbackRate)`.
  final void Function({double? latencySeconds, required bool chasing, required double rate}) onUpdate;

  /// Sampling period.
  final Duration pollInterval;

  /// Cooldown after a buffering stall before acceleration may resume.
  final Duration bufferingCooldown;

  /// Initial warmup window after open/handover where catching up uses stronger
  /// acceleration to drain the initial GOP burst quickly.
  final Duration warmupWindow;

  LiveBufferProfile _profile = LiveBufferProfile.forSite(null);
  LiveChaseMode _mode = LiveChaseMode.smooth;
  Timer? _timer;
  int _generation = 0;
  bool _sampling = false;
  bool _userRewound = false;
  DateTime? _cooldownUntil;
  DateTime? _warmupUntil;
  double? _latencySeconds;
  bool _chasing = false;
  double _rate = 1.0;

  /// Current profile.
  LiveBufferProfile get profile => _profile;

  /// Current chase mode.
  LiveChaseMode get mode => _mode;

  /// Whether the user manually sought back into live rewind history.
  bool get userRewound => _userRewound;

  /// Updates the active platform profile and user mode.
  void configure({required LiveBufferProfile profile, required LiveChaseMode mode}) {
    _profile = profile;
    _mode = mode;
    if (mode == LiveChaseMode.off && (_rate != 1.0 || _chasing)) {
      unawaited(_resetRate());
    }
  }

  /// Marks whether the viewer intentionally rewound into buffered history.
  void setUserRewound({required bool rewound}) {
    if (_userRewound == rewound) return;
    _userRewound = rewound;
    if (rewound) unawaited(_resetRate());
  }

  /// Starts periodic sampling for a live open.
  void start() {
    _generation++;
    _timer?.cancel();
    _userRewound = false;
    _cooldownUntil = null;
    _warmupUntil = clock.now().add(warmupWindow);
    _latencySeconds = null;
    _chasing = false;
    _rate = 1.0;
    _timer = Timer.periodic(pollInterval, (_) => unawaited(sample()));
  }

  /// Re-arms a brief fast catch-up window after an upstream splice handover.
  void onUpstreamRenewed() {
    if (_timer == null || _userRewound) return;
    _warmupUntil = clock.now().add(const Duration(seconds: 8));
  }

  /// Stops sampling and resets internal state (e.g. on pause/stop/dispose).
  void stop({bool resetRate = false}) {
    _generation++;
    _timer?.cancel();
    _timer = null;
    _warmupUntil = null;
    _chasing = false;
    if (resetRate && _rate != 1.0) {
      _rate = 1.0;
      unawaited(_safeRestoreRate());
    } else {
      _rate = 1.0;
    }
    _emit();
  }

  Future<void> _safeRestoreRate() async {
    try {
      await setRate(1.0);
    } on Object {
      // Ignore transient engine failures while tearing down playback.
    }
  }

  /// Called when buffering interrupts playback: drops back to `1.0x` and cools down.
  void onBuffering() {
    _cooldownUntil = clock.now().add(bufferingCooldown);
    if (_rate != 1.0 || _chasing) unawaited(_resetRate());
  }

  /// Called when the video surface becomes hidden (e.g. off-screen multiview cell).
  void onHidden() {
    if (_rate != 1.0 || _chasing) unawaited(_resetRate());
  }

  /// Manually jumps to the live edge, clearing any active rewind hold.
  Future<bool> chaseNow() async {
    final generation = _generation;
    _userRewound = false;
    _cooldownUntil = null;
    if (_rate != 1.0) {
      await _setRateSafe(1.0, generation);
    }
    _chasing = false;
    if (generation != _generation) return false;
    final ok = await seekEdge(_marginDuration(_profile.edgeMarginSecs));
    if (generation != _generation) return false;
    if (ok) {
      final fresh = await readBuffer();
      if (generation == _generation) {
        _latencySeconds = _quantize(fresh ?? _profile.edgeMarginSecs);
      }
    }
    _emit();
    return ok;
  }

  /// Runs a single sample/control tick.
  Future<void> sample() async {
    if (_sampling || !canPoll()) return;
    _sampling = true;
    final generation = _generation;
    try {
      final buf = await readBuffer();
      if (generation != _generation || !canPoll() || buf == null) return;
      _latencySeconds = _quantize(buf);

      final cooledDown = _cooldownUntil == null || !clock.now().isBefore(_cooldownUntil!);
      if (_mode == LiveChaseMode.off || _userRewound || !cooledDown) {
        if (_rate != 1.0 || _chasing) await _setRateSafe(1.0, generation);
        _chasing = false;
        _emit();
        return;
      }

      if (_mode == LiveChaseMode.aggressive) {
        if (_rate != 1.0) await _setRateSafe(1.0, generation);
        _chasing = false;
        if (buf > _profile.chaseStartSecs) {
          final tightMargin = (_profile.edgeMarginSecs * 0.75).clamp(0.6, _profile.edgeMarginSecs);
          final ok = await seekEdge(_marginDuration(tightMargin));
          if (generation == _generation && ok) {
            _latencySeconds = _quantize(await readBuffer() ?? tightMargin);
          }
        }
        if (generation == _generation) _emit();
        return;
      }

      // Smooth mode: direct seek only for severe lag, otherwise mild acceleration
      // with hysteresis between chaseStartSecs and chaseStopSecs.
      if (buf > _profile.hardSeekSecs) {
        await _setRateSafe(1.0, generation);
        _chasing = false;
        final ok = await seekEdge(_marginDuration(_profile.edgeMarginSecs));
        if (generation == _generation && ok) {
          _latencySeconds = _quantize(await readBuffer() ?? _profile.edgeMarginSecs);
        }
        if (generation == _generation) _emit();
        return;
      }

      final shouldChase = buf > _profile.chaseStartSecs || (_chasing && buf > _profile.chaseStopSecs);
      if (shouldChase) {
        final excess = buf - _profile.chaseStartSecs;
        final inWarmup = _warmupUntil != null && clock.now().isBefore(_warmupUntil!);
        final double targetRate;
        if (inWarmup) {
          targetRate = excess >= 2.0 ? 1.25 : 1.18;
        } else {
          targetRate = excess >= 3.0
              ? 1.25
              : excess >= 1.2
              ? 1.14
              : 1.06;
        }
        if (_rate != targetRate) {
          await _setRateSafe(targetRate, generation);
        }
        if (generation == _generation) {
          _chasing = true;
          _emit();
        }
        return;
      }

      if (_rate != 1.0 || _chasing) {
        await _setRateSafe(1.0, generation);
      }
      if (generation == _generation) {
        _chasing = false;
        _emit();
      }
    } finally {
      _sampling = false;
    }
  }

  Future<void> _resetRate() async {
    final generation = _generation;
    _chasing = false;
    await _setRateSafe(1.0, generation);
    if (generation == _generation) _emit();
  }

  Future<void> _setRateSafe(double rate, int generation) async {
    if (generation != _generation) return;
    try {
      await setRate(rate);
      if (generation == _generation) _rate = rate;
    } on Object {
      // Rate adjustments are best-effort; ignore transient engine failures.
    }
  }

  double _quantize(double secs) => (secs * 10).round() / 10.0;

  Duration _marginDuration(double secs) => Duration(milliseconds: (secs * 1000).round());

  void _emit() {
    onUpdate(latencySeconds: _latencySeconds, chasing: _chasing, rate: _rate);
  }
}
