import 'format.dart';

/// One dish read from a pasted sheet. [line] is 1-based, for error messages.
class MenuRow {
  const MenuRow({
    required this.line,
    required this.category,
    required this.name,
    required this.nameHi,
    required this.pricePaise,
    required this.isVeg,
  });
  final int line;
  final String category;
  final String name;
  final String nameHi; // '' = not given: keep the dish's current Hindi name
  final int pricePaise;
  final bool isVeg;
}

class MenuSheet {
  const MenuSheet(this.rows, this.errors);
  final List<MenuRow> rows;

  /// (line, error code) for every row that could not be read.
  final List<(int, String)> errors;
}

const maxDishName = 60;
const maxCategoryName = 40;

/// ₹1,00,000: anything above is almost certainly a typo.
const maxPricePaise = 10000000;

/// Reads a menu copied from Excel or Google Sheets (tab-separated) or a CSV file.
///
/// Columns, in order: Category, Dish, Hindi name (optional), Price, Veg (optional).
/// The price is the first cell after the dish that reads as an amount, so the
/// Hindi name may be left out. Veg accepts veg / non-veg, Y / N; blank means veg.
/// A first row without a price is taken as the header.
MenuSheet parseMenuSheet(String text) {
  final rows = <MenuRow>[];
  final errors = <(int, String)>[];
  final seen = <String, int>{};
  final lines = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
  final tabs = text.contains('\t');
  var sawData = false;
  for (var i = 0; i < lines.length; i++) {
    final n = i + 1;
    final cells = (tabs ? lines[i].split('\t') : _csvCells(lines[i])).map(_clean).toList();
    while (cells.isNotEmpty && cells.last.isEmpty) {
      cells.removeLast();
    }
    if (cells.isEmpty) continue;
    final priceAt = cells.length < 3 ? -1 : cells.indexWhere((c) => _price(c) != null, 2);
    if (priceAt < 0) {
      if (!sawData) {
        sawData = true; // header row
        continue;
      }
      errors.add((n, 'import_no_price'));
      continue;
    }
    sawData = true;
    final category = cells[0], name = cells[1];
    final price = _price(cells[priceAt])!;
    final veg = priceAt + 1 < cells.length ? _veg(cells[priceAt + 1]) : true;
    final err = category.isEmpty || category.length > maxCategoryName
        ? 'import_bad_category'
        : name.isEmpty || name.length > maxDishName
            ? 'import_bad_name'
            : price > maxPricePaise
                ? 'price_invalid'
                : veg == null
                    ? 'import_bad_veg'
                    : seen.containsKey(name.toLowerCase())
                        ? 'import_duplicate'
                        : null;
    if (err != null) {
      errors.add((n, err));
      continue;
    }
    seen[name.toLowerCase()] = n;
    rows.add(MenuRow(
      line: n,
      category: category,
      name: name,
      nameHi: cells.sublist(2, priceAt).where((c) => c.isNotEmpty).join(' '),
      pricePaise: price,
      isVeg: veg!,
    ));
  }
  return MenuSheet(rows, errors);
}

String _clean(String c) => c.trim().replaceAll(RegExp(r'\s+'), ' ');

int? _price(String c) => parseRupees(c.replaceAll(RegExp(r'₹|rs\.?|inr|,|\s', caseSensitive: false), ''));

bool? _veg(String c) {
  final v = c.toLowerCase().replaceAll(RegExp(r'[\s_-]'), '');
  if (const {'', 'veg', 'v', 'y', 'yes', 'true', '1', 'शाकाहारी'}.contains(v)) return true;
  if (const {'nonveg', 'nv', 'n', 'no', 'false', '0', 'egg', 'मांसाहारी'}.contains(v)) return false;
  return null;
}

/// Splits one CSV line, honouring double quotes ("Dal, Baati" stays one cell).
List<String> _csvCells(String line) {
  final out = <String>[];
  final b = StringBuffer();
  var quoted = false;
  for (var i = 0; i < line.length; i++) {
    final ch = line[i];
    if (quoted) {
      if (ch == '"' && i + 1 < line.length && line[i + 1] == '"') {
        b.write('"');
        i++;
      } else if (ch == '"') {
        quoted = false;
      } else {
        b.write(ch);
      }
    } else if (ch == '"') {
      quoted = true;
    } else if (ch == ',') {
      out.add(b.toString());
      b.clear();
    } else {
      b.write(ch);
    }
  }
  out.add(b.toString());
  return out;
}
