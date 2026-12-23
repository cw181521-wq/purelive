import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:live_core/live_core.dart';
import 'package:live_media/live_media.dart';
import 'package:live_player/live_player.dart';
import 'package:live_player/src/live_latency_chaser.dart';

import 'support/fake_engine.dart';

final class _LatencyEngine implements PlayerEngine, PlaybackRate, LiveLatencyControl, LiveRewindCache {
  final inner = FakeEngine();
  final List<double> rates = [];
  final List<Duration> edgeSeekMargins = [];
  double? bufferSeconds = 1;
  double rate = 1;

  @override
  bool get reportsFrames => inner.reportsFrames;

  @override
  Stream<EngineEvent> get events => inner.events;

  @override
  Future<void> open(EngineMedia media) => inner.open(media);

  @override
  Future<void> play() => inner.play();

  @override
  Future<void> pause() => inner.pause();

  @override
  Future<void> stop() => inner.stop();

  @override
  Future<void> seek(Duration position) => inner.seek(position);

  @override
  Future<void> setVolume(double volume) => inner.setVolume(volume);

  @override
  Future<void> setAudioOnly({required bool enabled}) => inner.setAudioOnly(enabled: enabled);

  @override
  Future<void> dispose() => inner.dispose();

  @override
  Future<void> setRate(double value) async {
    rate = value;
    rates.add(value);
  }

  @override
  Future<double?> readLiveBufferSeconds() async => bufferSeconds;

  @override
  Future<bool> seekToLiveEdge({Duration margin = const Duration(seconds: 1)}) async {
    edgeSeekMargins.add(margin);
    bufferSeconds = margin.inMilliseconds / 1000.0;
    return true;
  }

  @override
  Future<List<LiveRewindRange>> readLiveSeekRanges() => inner.readLiveSeekRanges();
}

PlaybackRequest _liveRequest(String site, {LiveChaseMode mode = LiveChaseMode.smooth}) => PlaybackRequest(
  site: site,
  chaseMode: mode,
  plan: PlaybackPlan(sources: [LineSource(LivePlayLine('https://example.test/$site.flv', format: StreamFormat.flv))]),
);

void main() {
  test('LiveBufferProfile differentiates Douyu, overseas, and domestic direct sites', () {
    final douyu = LiveBufferProfile.forSite('douyu');
    final huya = LiveBufferProfile.forSite('huya');
    final twitch = LiveBufferProfile.forSite('twitch');

    expect(douyu.cacheSecs, greaterThan(huya.cacheSecs));
    expect(douyu.edgeMarginSecs, greaterThan(huya.edgeMarginSecs));
    expect(twitch.cacheSecs, greaterThan(douyu.cacheSecs));
    expect(LiveChaseMode.parse('unknown'), LiveChaseMode.smooth);
    expect(LiveChaseMode.parse('aggressive'), LiveChaseMode.aggressive);
    expect(LiveChaseMode.parse('off'), LiveChaseMode.off);
  });

  test('LiveLatencyChaser applies smooth hysteresis, hard-seek fallback, and buffering cooldown', () async {
    var now = DateTime(2026, 1, 1, 12);
    await withClock(Clock(() => now), () async {
      double? buffer = 1.5;
      var rate = 1.0;
      var seeks = 0;
      double? lastLatency;
      var lastChasing = false;
      final chaser = LiveLatencyChaser(
        readBuffer: () async => buffer,
        setRate: (value) async => rate = value,
        seekEdge: (margin) async {
          seeks++;
          buffer = margin.inMilliseconds / 1000.0;
          return true;
        },
        canPoll: () => true,
        onUpdate: ({double? latencySeconds, required bool chasing, required double rate}) {
          lastLatency = latencySeconds;
          lastChasing = chasing;
        },
      )..configure(profile: LiveBufferProfile.forSite('huya'), mode: LiveChaseMode.smooth);

      // Mild lag triggers proportional acceleration (1.06x -> 1.14x -> 1.25x) and
      // stays active until dropping to chaseStopSecs.
      buffer = 2.6;
      await chaser.sample();
      expect(rate, 1.06);
      expect(lastChasing, isTrue);
      expect(lastLatency, 2.6);

      buffer = 1.3; // above chaseStopSecs (0.9), hysteresis keeps chasing
      await chaser.sample();
      expect(rate, 1.06);
      expect(lastChasing, isTrue);

      buffer = 0.9; // reaches chaseStopSecs -> restores 1.0x
      await chaser.sample();
      expect(rate, 1.0);
      expect(lastChasing, isFalse);

      // Higher lag uses 1.14x / 1.25x.
      buffer = 3.2;
      await chaser.sample();
      expect(rate, 1.14);
      expect(lastChasing, isTrue);

      buffer = 5;
      await chaser.sample();
      expect(rate, 1.25);
      expect(lastChasing, isTrue);

      // Buffering drops back to 1.0x and blocks acceleration during cooldown.
      chaser.onBuffering();
      await Future<void>.delayed(Duration.zero);
      expect(rate, 1.0);
      expect(lastChasing, isFalse);

      buffer = 4;
      await chaser.sample();
      expect(rate, 1.0, reason: 'cooling down after buffering');

      // After cooldown expires, severe lag above hardSeekSecs triggers direct seek.
      now = now.add(const Duration(seconds: 10));
      buffer = 9.5;
      await chaser.sample();
      expect(seeks, 1);
      expect(rate, 1.0);
      expect(lastChasing, isFalse);
      chaser.stop();
    });
  });

  test('PlaybackSession passes platform bufferProfile and supports manual chaseLiveEdge', () async {
    final engine = _LatencyEngine()
      ..inner.liveRanges = () async => const [LiveRewindRange(Duration.zero, Duration(seconds: 30))];
    final session = PlaybackSession(engine: () async => engine, opener: MediaOpener());
    addTearDown(session.dispose);

    await session.open(_liveRequest('douyu'));
    expect(engine.inner.opens.single.bufferProfile, LiveBufferProfile.forSite('douyu'));

    engine.bufferSeconds = 6.5;
    expect(await session.chaseLiveEdge(), isTrue);
    expect(engine.edgeSeekMargins.single, const Duration(milliseconds: 1300));
    expect(session.liveLatencySeconds, closeTo(1.3, 0.01));
    expect(session.liveLatencyListenable.value, closeTo(1.3, 0.01));
    expect(session.state.liveChasing, isFalse);

    // Seeking far back into live rewind pauses auto-chasing; returning near live edge clears it.
    engine.inner.emit(const EnginePosition(Duration(seconds: 25)));
    expect(await session.seekLiveCache(const Duration(seconds: 10)), isTrue);
    expect(await session.seekLiveCache(const Duration(seconds: 29)), isTrue);

    // Latency-only changes do not trigger extra PlaybackState broadcasts.
    var stateEmissions = 0;
    final sub = session.states.listen((_) => stateEmissions++);
    addTearDown(sub.cancel);
    engine.bufferSeconds = 2.4;
    await session.chaseLiveEdge();
    expect(stateEmissions, 0);

    session.setPresentationVisible(visible: false);
    session.setLiveChaseMode(LiveChaseMode.off);
  });

  test('LiveLatencyChaser drains initial GOP burst faster during warmup and tightens aggressive seeks', () async {
    var now = DateTime(2026, 1, 1, 12);
    await withClock(Clock(() => now), () async {
      double? buffer = 2.2;
      var rate = 1.0;
      Duration? lastMargin;
      final chaser = LiveLatencyChaser(
        readBuffer: () async => buffer,
        setRate: (value) async => rate = value,
        seekEdge: (margin) async {
          lastMargin = margin;
          return true;
        },
        canPoll: () => true,
        onUpdate: ({double? latencySeconds, required bool chasing, required double rate}) {},
      )
        ..configure(profile: LiveBufferProfile.forSite('huya'), mode: LiveChaseMode.smooth)
        ..start();

      // Within 12s cold-start warmup, even mild excess drains at 1.18x+.
      await chaser.sample();
      expect(rate, 1.18);

      // After warmup expires, the same mild excess drops back to steady 1.06x.
      now = now.add(const Duration(seconds: 15));
      await chaser.sample();
      expect(rate, 1.06);

      // Upstream splice handover re-arms warmup briefly.
      chaser.onUpstreamRenewed();
      await chaser.sample();
      expect(rate, 1.18);

      // Aggressive mode uses tighter 0.75x margin (~675 ms for domestic sites).
      chaser.configure(profile: LiveBufferProfile.forSite('huya'), mode: LiveChaseMode.aggressive);
      await chaser.sample();
      expect(lastMargin, const Duration(milliseconds: 675));
      chaser.stop();
    });
  });
}
