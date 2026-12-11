import 'dart:async';

import 'package:better_player_plus/better_player_plus.dart';
import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:flutter_test/flutter_test.dart';

/// A picked quality's cap is set again every 2 s on iOS, as the native FastPix
/// iOS player does, until the pick ends.
void main() {
  const track = BetterPlayerAsmsTrack('720', 1280, 720, 4600000, 0, '', '');

  late List<BetterPlayerAsmsTrack> applied;
  late List<_ManualTimer> timers;
  late List<Duration> intervals;

  FastPixQualityManager manager({bool reapplies = true}) =>
      FastPixQualityManager(
        () => null,
        FastPixPlayerEventManager(),
        reappliesPick: () => reapplies,
        periodic: (interval, tick) {
          intervals.add(interval);
          final timer = _ManualTimer(tick);
          timers.add(timer);
          return timer;
        },
        applyCap: (t) async => applied.add(t),
      );

  setUp(() {
    applied = [];
    timers = [];
    intervals = [];
  });

  test('a pick is set again on every 2 s tick', () {
    final q = manager()..startReapplying(track);
    expect(intervals, [const Duration(seconds: 2)]);
    expect(applied, isEmpty, reason: 'the pick itself applied it already');
    timers.single.fire();
    timers.single.fire();
    expect(applied, [track, track]);
    q.dispose();
  });

  test('a new pick replaces the previous timer', () {
    final q = manager()..startReapplying(track);
    q.startReapplying(track);
    expect(timers, hasLength(2));
    expect(timers.first.isActive, isFalse);
    expect(timers.last.isActive, isTrue);
    q.dispose();
  });

  test('Auto, a new source and disposal each stop it', () async {
    final q = manager()..startReapplying(track);
    await q.setAuto();
    expect(timers.last.isActive, isFalse);

    q.startReapplying(track);
    q.resetForNewSource();
    expect(timers.last.isActive, isFalse);

    q.startReapplying(track);
    q.dispose();
    expect(timers.last.isActive, isFalse);
  });

  test('a failing re-apply is swallowed; the next tick tries again', () async {
    var calls = 0;
    final q = FastPixQualityManager(
      () => null,
      FastPixPlayerEventManager(),
      reappliesPick: () => true,
      periodic: (_, tick) => _ManualTimer(tick)..store(timers),
      applyCap: (_) async {
        calls++;
        throw StateError('engine gone');
      },
    )..startReapplying(track);
    timers.single.fire();
    await Future<void>.delayed(Duration.zero);
    timers.single.fire();
    await Future<void>.delayed(Duration.zero);
    expect(calls, 2);
    q.dispose();
  });

  test('where picks are not re-applied (Android), no timer starts', () {
    manager(reapplies: false).startReapplying(track);
    expect(timers, isEmpty);
  });
}

class _ManualTimer implements Timer {
  _ManualTimer(this._tick);

  final void Function(Timer) _tick;
  bool _active = true;
  int _ticks = 0;

  void store(List<_ManualTimer> into) => into.add(this);

  void fire() {
    if (!_active) return;
    _ticks++;
    _tick(this);
  }

  @override
  void cancel() => _active = false;

  @override
  bool get isActive => _active;

  @override
  int get tick => _ticks;
}
