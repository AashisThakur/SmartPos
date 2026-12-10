const _chars = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ';
final _format = RegExp(r'^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$');

/// GSTIN format plus the GSTN check character, which catches most typing
/// mistakes. Same rule as the server (`app/util.py`).
bool gstinValid(String g) {
  if (!_format.hasMatch(g)) return false;
  var total = 0;
  for (var i = 0; i < 14; i++) {
    final p = _chars.indexOf(g[i]) * (i.isOdd ? 2 : 1);
    total += p ~/ 36 + p % 36;
  }
  return g[14] == _chars[(36 - total % 36) % 36];
}

bool fssaiValid(String f) => RegExp(r'^[0-9]{14}$').hasMatch(f);
