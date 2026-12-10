import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

const _uuid = Uuid();
String newId() => _uuid.v4();

/// Formats paise as Indian rupees with lakh/crore grouping: ₹1,23,456.50
String rupees(int paise, {bool symbol = true, bool decimals = true}) {
  final neg = paise < 0;
  final abs = paise.abs();
  final whole = abs ~/ 100;
  final frac = abs % 100;
  final s = whole.toString();
  String grouped;
  if (s.length <= 3) {
    grouped = s;
  } else {
    final last3 = s.substring(s.length - 3);
    var rest = s.substring(0, s.length - 3);
    final parts = <String>[];
    while (rest.length > 2) {
      parts.insert(0, rest.substring(rest.length - 2));
      rest = rest.substring(0, rest.length - 2);
    }
    if (rest.isNotEmpty) parts.insert(0, rest);
    grouped = '${parts.join(',')},$last3';
  }
  final body = decimals ? '$grouped.${frac.toString().padLeft(2, '0')}' : grouped;
  return '${neg ? '-' : ''}${symbol ? '₹' : ''}$body';
}

/// Compact rupees for chart axes and KPI tiles: ₹1.2L, ₹3.4Cr, ₹12.5K.
String rupeesCompact(int paise) {
  final r = paise / 100;
  if (r.abs() >= 1e7) return '₹${(r / 1e7).toStringAsFixed(2)}Cr';
  if (r.abs() >= 1e5) return '₹${(r / 1e5).toStringAsFixed(2)}L';
  if (r.abs() >= 1e3) return '₹${(r / 1e3).toStringAsFixed(1)}K';
  return '₹${r.toStringAsFixed(0)}';
}

/// Parses "123.45" or "123" rupees to paise. Returns null if invalid.
int? parseRupees(String input) {
  final t = input.trim();
  final m = RegExp(r'^(\d{1,9})(?:\.(\d{1,2}))?$').firstMatch(t);
  if (m == null) return null;
  final frac = (m.group(2) ?? '').padRight(2, '0');
  return int.parse(m.group(1)!) * 100 + int.parse(frac);
}

/// Indian financial year (April–March) for a local date, e.g. "2026-27".
String financialYear(DateTime local) {
  final start = local.month >= 4 ? local.year : local.year - 1;
  final end = (start + 1) % 100;
  return '$start-${end.toString().padLeft(2, '0')}';
}

String formatBillNumber(String prefix, String fy, int billNo) =>
    '$prefix/$fy/${billNo.toString().padLeft(6, '0')}';

String hashPin(String userId, String pin) =>
    sha256.convert(utf8.encode('$userId:$pin')).toString();

String auditHash({
  required String prevHash,
  required String id,
  required String action,
  required String entity,
  required String entityId,
  required String createdAtIso,
  required String? afterJson,
}) =>
    sha256
        .convert(utf8.encode(
            '$prevHash|$id|$action|$entity|$entityId|$createdAtIso|${afterJson ?? ''}'))
        .toString();

String isoUtc(DateTime d) => d.toUtc().toIso8601String();
