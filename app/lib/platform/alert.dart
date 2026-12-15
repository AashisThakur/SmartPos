import 'alert_io.dart' if (dart.library.js_interop) 'alert_web.dart' as impl;

/// A short double beep for a new kitchen ticket or online order. In the
/// browser it is played with Web Audio (system sounds do nothing there).
void beep() => impl.beep();

/// Keeps the screen on while the kitchen display is open. Browsers only
/// (Wake Lock API); on Android set the tablet's screen timeout instead.
void keepScreenOn(bool on) => impl.keepScreenOn(on);
