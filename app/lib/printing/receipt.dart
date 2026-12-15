import 'dart:convert';

import 'package:intl/intl.dart';

import '../core/format.dart';
import '../data/db.dart';

enum RAlign { left, center, right }

/// One printed line. The same list drives the on-screen preview and the
/// ESC/POS bytes, so what the cashier sees is what the printer prints.
class RLine {
  const RLine(this.text, {this.bold = false, this.big = false, this.align = RAlign.left});
  final String text;
  final bool bold;
  final bool big;
  final RAlign align;
}

String _money(int p) => rupees(p, symbol: false);

String _lr(String l, String r, int w) {
  final space = w - l.length - r.length;
  if (space >= 1) return l + ' ' * space + r;
  final cut = (w - r.length - 1).clamp(0, l.length);
  return '${l.substring(0, cut)} $r';
}

String _cols(String name, String qty, String rate, String amt, int w) {
  // name | qty | rate | amount ; widths scale with paper
  final aw = w >= 48 ? 11 : 9, rw = w >= 48 ? 9 : 0, qw = 4;
  final nw = w - aw - rw - qw;
  final n = name.length > nw ? name.substring(0, nw) : name.padRight(nw);
  return n + qty.padLeft(qw) + (rw > 0 ? rate.padLeft(rw) : '') + amt.padLeft(aw);
}

/// Word-wraps lines to the paper width (double-size text takes 2 columns).
List<RLine> wrapLines(List<RLine> lines, int width) {
  final out = <RLine>[];
  for (final l in lines) {
    final w = l.big ? width ~/ 2 : width;
    if (l.text.length <= w) {
      out.add(l);
      continue;
    }
    var cur = '';
    for (final word in l.text.split(' ')) {
      var wd = word;
      while (wd.length > w) {
        if (cur.isNotEmpty) {
          out.add(RLine(cur, bold: l.bold, big: l.big, align: l.align));
          cur = '';
        }
        out.add(RLine(wd.substring(0, w), bold: l.bold, big: l.big, align: l.align));
        wd = wd.substring(w);
      }
      if (cur.isEmpty) {
        cur = wd;
      } else if (cur.length + 1 + wd.length <= w) {
        cur = '$cur $wd';
      } else {
        out.add(RLine(cur, bold: l.bold, big: l.big, align: l.align));
        cur = wd;
      }
    }
    if (cur.isNotEmpty) out.add(RLine(cur, bold: l.bold, big: l.big, align: l.align));
  }
  return out;
}

List<RLine> billReceipt({
  required Outlet outlet,
  required Bill bill,
  required List<BillLine> lines,
  required Payment? payment,
  required String cashierName,
  String brand = '',
  BillVoid? voided,
  int width = 32,
  bool duplicate = false,
}) {
  final dash = RLine('-' * width);
  final dt = DateFormat('dd-MM-yyyy  hh:mm a').format(bill.createdAt.toLocal());
  final out = <RLine>[
    if (brand.isNotEmpty) RLine(brand, bold: true, big: true, align: RAlign.center),
    RLine(outlet.name, bold: true, big: brand.isEmpty, align: RAlign.center),
    if (outlet.address.isNotEmpty) RLine(outlet.address, align: RAlign.center),
    if (outlet.phone.isNotEmpty) RLine('Ph: ${outlet.phone}', align: RAlign.center),
    if (outlet.gstin.isNotEmpty) RLine('GSTIN: ${outlet.gstin}', align: RAlign.center),
    if (outlet.fssai.isNotEmpty) RLine('FSSAI Lic. No: ${outlet.fssai}', align: RAlign.center),
    const RLine('TAX INVOICE', bold: true, align: RAlign.center),
    if (duplicate) const RLine('** DUPLICATE **', align: RAlign.center),
    if (voided != null) const RLine('*** VOID ***', bold: true, big: true, align: RAlign.center),
    dash,
    RLine(_lr('Bill: ${bill.billNumber}', '', width)),
    RLine(_lr(dt, bill.orderType == 'takeaway' ? 'Takeaway' : 'Table ${bill.tableLabel}', width)),
    RLine(_lr('Cashier: $cashierName', '', width)),
    dash,
    RLine(_cols('Item', 'Qty', 'Rate', 'Amount', width), bold: true),
    dash,
  ];
  for (final l in lines) {
    final rateCol = width >= 48 ? _money(l.unitPricePaise) : '';
    out.add(RLine(_cols(l.itemName, '${l.qty}', rateCol, _money(l.grossPaise), width)));
    if (width < 48) out.add(RLine('  @ ${_money(l.unitPricePaise)}'));
  }
  out.add(dash);
  out.add(RLine(_lr('Subtotal', _money(bill.subtotalPaise), width)));
  if (bill.discountPaise > 0) {
    final label = bill.discountKind == 'percent'
        ? 'Discount ${(bill.discountValue / 100).toStringAsFixed(bill.discountValue % 100 == 0 ? 0 : 2)}%'
        : 'Discount';
    out.add(RLine(_lr(label, '-${_money(bill.discountPaise)}', width)));
    out.add(RLine(_lr('Taxable value', _money(bill.taxablePaise), width)));
  }
  final rates = lines.map((l) => l.taxRateBp).toSet();
  final half = rates.length == 1 ? ' @${(rates.first / 200).toStringAsFixed(rates.first % 200 == 0 ? 0 : 2)}%' : '';
  out.add(RLine(_lr('CGST$half', _money(bill.cgstPaise), width)));
  out.add(RLine(_lr('SGST$half', _money(bill.sgstPaise), width)));
  if (bill.roundOffPaise != 0) {
    out.add(RLine(_lr('Round off', '${bill.roundOffPaise > 0 ? '+' : ''}${_money(bill.roundOffPaise)}', width)));
  }
  out.add(RLine('=' * width));
  final totalR = 'Rs ${_money(bill.totalPaise)}';
  final bigTotal = 'TOTAL'.length + 1 + totalR.length <= width ~/ 2;
  out.add(RLine(_lr('TOTAL', totalR, bigTotal ? width ~/ 2 : width), bold: true, big: bigTotal));
  out.add(RLine('=' * width));
  if (payment != null) {
    out.add(RLine(_lr('Paid by ${payment.method.toUpperCase()}', _money(payment.amountPaise), width)));
  }
  if (voided != null) out.add(RLine('Void reason: ${voided.reason}'));
  out.add(const RLine(''));
  out.add(const RLine('Thank you! Visit again.', align: RAlign.center));
  out.add(const RLine('धन्यवाद! फिर पधारें।', align: RAlign.center));
  return wrapLines(out, width);
}

List<RLine> kotTicket({
  required int kotNo,
  required String tableLabel,
  required String orderType,
  required DateTime at,
  required String byName,
  required List<OrderLine> lines,
  int width = 32,
  String? online,
  String orderNote = '',
}) {
  final dash = RLine('-' * width);
  return wrapLines([
    RLine('KOT #$kotNo', bold: true, big: true, align: RAlign.center),
    // online orders: "ZOMATO ZO-482113" instead of TAKEAWAY
    RLine(online ?? (orderType == 'takeaway' ? 'TAKEAWAY' : 'TABLE $tableLabel'),
        bold: true, big: online == null, align: RAlign.center),
    RLine(_lr(DateFormat('dd-MM hh:mm a').format(at.toLocal()), byName, width)),
    dash,
    for (final l in lines) ...[
      RLine(_lr(l.itemName, 'x ${l.qty}', width), bold: true),
      if (l.note.isNotEmpty) RLine('  >> ${l.note}'),
    ],
    if (orderNote.isNotEmpty) RLine('NOTE: $orderNote', bold: true),
    dash,
  ], width);
}

List<RLine> eodReport({
  required Outlet outlet,
  required DateTime day,
  required Map<String, String> rows,
  int width = 32,
}) =>
    wrapLines([
      RLine(outlet.name, bold: true, align: RAlign.center),
      const RLine('DAY END REPORT', bold: true, big: true, align: RAlign.center),
      RLine(DateFormat('EEE, dd MMM yyyy').format(day), align: RAlign.center),
      RLine('-' * width),
      for (final e in rows.entries) RLine(_lr(e.key, e.value, width)),
      RLine('-' * width),
      RLine('Printed ${DateFormat('dd-MM hh:mm a').format(DateTime.now())}', align: RAlign.center),
    ], width);

/// A short page to check the printer: paper width (the ruler must fit on
/// one line), bold, alignment and, in the browser, Hindi and ₹.
List<RLine> testReceipt({required String outletName, required String printer, int width = 32}) => wrapLines([
      const RLine('TEST PRINT', bold: true, big: true, align: RAlign.center),
      RLine(outletName, align: RAlign.center),
      RLine(DateFormat('dd-MM-yyyy  hh:mm a').format(DateTime.now()), align: RAlign.center),
      RLine('-' * width),
      RLine(_lr('Printer', printer, width)),
      RLine(_lr('Paper', width >= 48 ? '80 mm' : '58 mm', width)),
      RLine(List.generate(width, (i) => '${(i + 1) % 10}').join()),
      const RLine('Bold text', bold: true),
      const RLine('Centre', align: RAlign.center),
      const RLine('Right', align: RAlign.right),
      RLine('-' * width),
      const RLine('The number line must fit on one line.'),
      const RLine('हिंदी: धन्यवाद! फिर पधारें। ₹ 125.00', align: RAlign.center),
    ], width);

/// ESC/POS encoding. Thermal printers without Devanagari fonts get '?' for
/// non-ASCII text, so Hindi lines are dropped from the byte stream.
List<int> toEscPos(List<RLine> lines, {bool cut = true}) {
  const esc = 0x1B, gs = 0x1D;
  final b = <int>[esc, 0x40]; // init
  for (final l in lines) {
    final ascii = l.text.codeUnits.every((c) => c < 128);
    if (!ascii && l.text.replaceAll(RegExp(r'[\x00-\x7F]'), '').length > l.text.length / 2) continue;
    b.addAll([esc, 0x61, l.align.index]); // align
    b.addAll([esc, 0x45, l.bold ? 1 : 0]); // bold
    b.addAll([gs, 0x21, l.big ? 0x11 : 0x00]); // double width+height
    b.addAll(latin1.encode(l.text.replaceAll('₹', 'Rs ').replaceAll(RegExp(r'[^\x00-\xFF]'), '?')));
    b.add(0x0A);
  }
  b.addAll([esc, 0x64, 4]); // feed 4 lines
  if (cut) b.addAll([gs, 0x56, 0x42, 0x00]); // partial cut
  return b;
}
