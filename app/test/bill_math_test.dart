import 'package:flutter_test/flutter_test.dart';
import 'package:marwar_pos/core/bill_math.dart';
import 'package:marwar_pos/core/format.dart';

LineInput line(int qty, int price, [int bp = 500, String name = 'x']) =>
    LineInput(itemId: name, name: name, qty: qty, unitPricePaise: price, taxRateBp: bp);

void main() {
  group('divRoundHalfUp', () {
    test('rounds half up', () {
      expect(divRoundHalfUp(5, 10), 1);
      expect(divRoundHalfUp(4, 10), 0);
      expect(divRoundHalfUp(15, 10), 2);
      expect(divRoundHalfUp(0, 7), 0);
    });
  });

  group('computeBill', () {
    test('simple thali bill at 5% GST', () {
      // 2 x 380 + 3 x 30 = 850.00, GST 42.50 -> 892.50 -> rounds to 893
      final b = computeBill([line(2, 38000), line(3, 3000)]);
      expect(b.subtotalPaise, 85000);
      expect(b.taxablePaise, 85000);
      expect(b.cgstPaise, 2125);
      expect(b.sgstPaise, 2125);
      expect(b.roundOffPaise, 50);
      expect(b.totalPaise, 89300);
      expect(b.itemCount, 5);
    });

    test('odd paise of tax go to SGST', () {
      // 1 x 0.70: tax = round(3.5) = 4 paise -> cgst 2, sgst 2; 1 x 0.50: tax 2.5 -> 3 -> 1 + 2
      final b = computeBill([line(1, 50)]);
      expect(b.lines.single.taxPaise, 3);
      expect(b.cgstPaise, 1);
      expect(b.sgstPaise, 2);
    });

    test('round off can be negative', () {
      // 100.00 + 5% = 105.00 ok; 1 x 10.20 -> tax 0.51 -> 10.71 -> 11.00 (+0.29)
      // 1 x 10.80 -> tax 0.54 -> 11.34 -> 11.00 (-0.34)
      final b = computeBill([line(1, 1080)]);
      expect(b.totalPaise, 1100);
      expect(b.roundOffPaise, -34);
    });

    test('percent discount is allocated so parts sum exactly', () {
      final b = computeBill(
        [line(1, 33333, 500, 'a'), line(1, 33333, 500, 'b'), line(1, 33334, 1800, 'c')],
        discountKind: DiscountKind.percent,
        discountValue: 1000, // 10%
      );
      expect(b.subtotalPaise, 100000);
      expect(b.discountPaise, 10000);
      expect(b.lines.fold<int>(0, (a, l) => a + l.discountPaise), 10000);
      expect(b.taxablePaise, 90000);
      // mixed rates: tax computed per line on discounted value
      final expectedTax =
          b.lines.fold<int>(0, (a, l) => a + divRoundHalfUp(l.taxablePaise * l.input.taxRateBp, 10000));
      expect(b.taxPaise, expectedTax);
      expect(b.totalPaise % 100, 0);
      expect(b.totalPaise - b.roundOffPaise, b.taxablePaise + b.taxPaise);
    });

    test('flat discount capped at subtotal', () {
      final b = computeBill([line(1, 5000)],
          discountKind: DiscountKind.flat, discountValue: 999999);
      expect(b.discountPaise, 5000);
      expect(b.taxablePaise, 0);
      expect(b.totalPaise, 0);
    });

    test('zero discount normalises kind to none', () {
      final b = computeBill([line(1, 5000)], discountKind: DiscountKind.percent, discountValue: 0);
      expect(b.discountKind, DiscountKind.none);
    });

    test('rejects bad input', () {
      expect(() => computeBill([line(0, 100)]), throwsArgumentError);
      expect(() => computeBill([line(1, -1)]), throwsArgumentError);
      expect(() => computeBill([line(1, 1)], discountKind: DiscountKind.flat, discountValue: -5),
          throwsArgumentError);
    });

    test('empty bill is zero', () {
      final b = computeBill(const []);
      expect(b.totalPaise, 0);
      expect(b.roundOffPaise, 0);
    });

    test('invariants hold over many random bills', () {
      var seed = 42;
      int rnd(int n) {
        seed = (seed * 1103515245 + 12345) & 0x7fffffff;
        return seed % n;
      }

      for (var i = 0; i < 2000; i++) {
        final lines = List.generate(
            1 + rnd(8), (k) => line(1 + rnd(5), 1 + rnd(60000), [0, 500, 1200, 1800][rnd(4)], 'i$k'));
        final kind = DiscountKind.values[rnd(3)];
        final value = kind == DiscountKind.percent ? rnd(5000) : rnd(30000);
        final b = computeBill(lines, discountKind: kind, discountValue: value);
        expect(b.lines.fold<int>(0, (a, l) => a + l.discountPaise), b.discountPaise);
        expect(b.subtotalPaise - b.discountPaise, b.taxablePaise);
        expect(b.totalPaise % 100, 0);
        expect(b.roundOffPaise, inInclusiveRange(-49, 50));
        expect((b.cgstPaise - b.sgstPaise).abs(), lessThanOrEqualTo(b.lines.length));
        for (final l in b.lines) {
          expect(l.discountPaise, inInclusiveRange(0, l.grossPaise));
        }
      }
    });
  });

  group('allocateProportionally', () {
    test('sums exactly and ties go to earlier lines', () {
      expect(allocateProportionally(10, [1, 1, 1]), [4, 3, 3]);
      expect(allocateProportionally(0, [5, 5]), [0, 0]);
      expect(allocateProportionally(7, [0, 0]), [0, 0]);
    });
  });

  group('format', () {
    test('Indian grouping', () {
      expect(rupees(0), '₹0.00');
      expect(rupees(12345678), '₹1,23,456.78');
      expect(rupees(1234567890), '₹1,23,45,678.90');
      expect(rupees(-5050), '-₹50.50');
      expect(rupees(99900, decimals: false), '₹999');
    });

    test('parseRupees', () {
      expect(parseRupees('12'), 1200);
      expect(parseRupees('12.5'), 1250);
      expect(parseRupees('12.05'), 1205);
      expect(parseRupees('abc'), isNull);
      expect(parseRupees('1.234'), isNull);
    });

    test('financial year', () {
      expect(financialYear(DateTime(2026, 12, 7)), '2026-27');
      expect(financialYear(DateTime(2027, 3, 31)), '2026-27');
      expect(financialYear(DateTime(2027, 4, 1)), '2027-28');
      expect(financialYear(DateTime(2099, 6, 1)), '2099-00');
    });

    test('bill number and pin hash', () {
      expect(formatBillNumber('MRW', '2026-27', 123), 'MRW/2026-27/000123');
      expect(hashPin('u', '1111'), hashPin('u', '1111'));
      expect(hashPin('u', '1111'), isNot(hashPin('v', '1111')));
      expect(hashPin('u', '1111').length, 64);
    });
  });
}
