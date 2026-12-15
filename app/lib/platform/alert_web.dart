import 'dart:js_interop';

import 'package:web/web.dart' as web;

web.AudioContext? _ctx;

void beep() {
  try {
    final ctx = _ctx ??= web.AudioContext();
    if (ctx.state == 'suspended') ctx.resume();
    final t = ctx.currentTime;
    for (final (start, freq) in [(0.0, 880.0), (0.22, 1175.0)]) {
      final osc = ctx.createOscillator()
        ..type = 'sine'
        ..frequency.value = freq;
      final gain = ctx.createGain();
      gain.gain
        ..setValueAtTime(0.0001, t + start)
        ..exponentialRampToValueAtTime(0.4, t + start + 0.02)
        ..exponentialRampToValueAtTime(0.0001, t + start + 0.18);
      osc.connect(gain);
      gain.connect(ctx.destination);
      osc
        ..start(t + start)
        ..stop(t + start + 0.2);
    }
  } catch (_) {
    // browsers block sound until the page has been tapped once
  }
}

web.WakeLockSentinel? _lock;
bool _wanted = false;
bool _listening = false;

void keepScreenOn(bool on) {
  _wanted = on;
  if (!on) {
    _lock?.release();
    _lock = null;
    return;
  }
  _request();
  if (!_listening) {
    _listening = true;
    // the lock is dropped whenever the tab is hidden; take it again on return
    web.document.addEventListener(
        'visibilitychange',
        ((web.Event _) {
          if (_wanted && web.document.visibilityState == 'visible') _request();
        }).toJS);
  }
}

void _request() {
  try {
    web.window.navigator.wakeLock.request('screen').toDart.then((l) => _lock = l, onError: (_) {});
  } catch (_) {}
}
