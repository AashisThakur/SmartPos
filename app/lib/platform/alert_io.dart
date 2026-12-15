import 'package:flutter/services.dart' show SystemSound, SystemSoundType;

void beep() => SystemSound.play(SystemSoundType.alert);

void keepScreenOn(bool on) {}
