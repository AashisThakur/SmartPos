/// Bill maths for Marwar POS.
///
/// Pure integer arithmetic on paise (1 rupee = 100 paise) and basis points
/// (500 bp = 5.00 %). Identical rules run on the server; see
/// shared/SYNC_CONTRACT.md, section "Bill maths".
library;

enum DiscountKind { none, percent, flat }

DiscountKind discountKindFrom(String s) =>
    DiscountKind.values.firstWhere((k) => k.name == s, orElse: () => DiscountKind.none);

/// Rounds `numerator / denominator` half up. Both must be non-negative.
int divRoundHalfUp(int numerator, int denominator) {
  assert(numerator >= 0 && denominator > 0);
  return (numerator * 2 + denominator) ~/ (denominator * 2);
}

class LineInput {
  const LineInput({
    required this.itemId,
    required this.name,
    required this.qty,
    required this.unitPricePaise,
    required this.taxRateBp,
  });

  final String itemId;
  final String name;
  final int qty;
  final int unitPricePaise;
  final int taxRateBp;
}

class LineCalc {
  const LineCalc({
    required this.input,
    required this.grossPaise,
    required this.discountPaise,
    required this.taxablePaise,
    required this.taxPaise,
  });

  final LineInput input;
  final int grossPaise;
  final int discountPaise;
  final int taxablePaise;
  final int taxPaise;
}

class BillCalc {
  const BillCalc({
    required this.lines,
    required this.subtotalPaise,
    required this.discountKind,
    required this.discountValue,
    required this.discountPaise,
    required this.taxablePaise,
    required this.cgstPaise,
    required this.sgstPaise,
    required this.roundOffPaise,
    required this.totalPaise,
  });

  final List<LineCalc> lines;
  final int subtotalPaise;
  final DiscountKind discountKind;

  /// Basis points for [DiscountKind.percent], paise for [DiscountKind.flat].
  final int discountValue;
  final int discountPaise;
  final int taxablePaise;
  final int cgstPaise;
  final int sgstPaise;
  final int roundOffPaise;
  final int totalPaise;

  int get taxPaise => cgstPaise + sgstPaise;
  int get itemCount => lines.fold(0, (a, l) => a + l.input.qty);
}

/// Splits [amount] across [weights] proportionally using the largest
/// remainder method, so the parts always add up to exactly [amount].
List<int> allocateProportionally(int amount, List<int> weights) {
  final total = weights.fold<int>(0, (a, w) => a + w);
  if (amount == 0 || total == 0) return List.filled(weights.length, 0);
  final parts = <int>[];
  final remainders = <int>[];
  var allocated = 0;
  for (final w in weights) {
    final n = amount * w;
    parts.add(n ~/ total);
    remainders.add(n % total);
    allocated += n ~/ total;
  }
  final order = List<int>.generate(weights.length, (i) => i)
    ..sort((a, b) {
      final c = remainders[b].compareTo(remainders[a]);
      return c != 0 ? c : a.compareTo(b);
    });
  var left = amount - allocated;
  for (var k = 0; left > 0; k = (k + 1) % order.length) {
    parts[order[k]] += 1;
    left--;
  }
  return parts;
}

BillCalc computeBill(
  List<LineInput> inputs, {
  DiscountKind discountKind = DiscountKind.none,
  int discountValue = 0,
}) {
  for (final l in inputs) {
    if (l.qty <= 0) throw ArgumentError('qty must be positive: ${l.name}');
    if (l.unitPricePaise < 0) throw ArgumentError('negative price: ${l.name}');
    if (l.taxRateBp < 0) throw ArgumentError('negative tax rate: ${l.name}');
  }
  if (discountValue < 0) throw ArgumentError('negative discount');

  final gross = [for (final l in inputs) l.qty * l.unitPricePaise];
  final subtotal = gross.fold<int>(0, (a, g) => a + g);

  var discount = switch (discountKind) {
    DiscountKind.none => 0,
    DiscountKind.percent =>
      divRoundHalfUp(subtotal * (discountValue > 10000 ? 10000 : discountValue), 10000),
    DiscountKind.flat => discountValue,
  };
  if (discount > subtotal) discount = subtotal;

  final lineDiscounts = allocateProportionally(discount, gross);
  final lines = <LineCalc>[];
  var taxable = 0, cgst = 0, sgst = 0;
  for (var i = 0; i < inputs.length; i++) {
    final t = gross[i] - lineDiscounts[i];
    final tax = divRoundHalfUp(t * inputs[i].taxRateBp, 10000);
    taxable += t;
    cgst += tax ~/ 2;
    sgst += tax - tax ~/ 2;
    lines.add(LineCalc(
      input: inputs[i],
      grossPaise: gross[i],
      discountPaise: lineDiscounts[i],
      taxablePaise: t,
      taxPaise: tax,
    ));
  }
  final raw = taxable + cgst + sgst;
  final total = divRoundHalfUp(raw, 100) * 100;
  return BillCalc(
    lines: lines,
    subtotalPaise: subtotal,
    discountKind: discount == 0 ? DiscountKind.none : discountKind,
    discountValue: discount == 0 ? 0 : discountValue,
    discountPaise: discount,
    taxablePaise: taxable,
    cgstPaise: cgst,
    sgstPaise: sgst,
    roundOffPaise: total - raw,
    totalPaise: total,
  );
}
