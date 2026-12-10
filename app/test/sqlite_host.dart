import 'dart:ffi';
import 'dart:io';

import 'package:sqlite3/open.dart';

/// Lets tests run on Linux hosts that ship only libsqlite3.so.0 (no dev symlink).
void useHostSqlite() {
  open.overrideFor(OperatingSystem.linux, () {
    for (final name in ['libsqlite3.so', 'libsqlite3.so.0']) {
      try {
        return DynamicLibrary.open(name);
      } catch (_) {}
    }
    throw StateError('libsqlite3 not found on ${Platform.operatingSystem}');
  });
}
