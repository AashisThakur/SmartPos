import 'receipt.dart';

String _esc(String t) =>
    t.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');

/// The same receipt lines as an HTML page for the browser's print window.
///
/// Sized for thermal roll paper: 32 columns fill the 48 mm printable width of
/// 58 mm paper, 48 columns the 72 mm of 80 mm paper. Unlike the ESC/POS
/// bytes, Hindi text and the ₹ sign print as they are, because the browser
/// draws the text with the computer's fonts.
String receiptHtml(List<RLine> lines, {int width = 32, String title = 'Receipt'}) {
  // a monospace character is 0.6 em wide; 1.5 mm per column
  const charMm = 1.5, fontMm = charMm / 0.6;
  final b = StringBuffer()
    ..write('<!doctype html><html><head><meta charset="utf-8"><title>${_esc(title)}</title><style>'
        '@page{margin:0}'
        'html,body{margin:0;padding:0;background:#fff}'
        'body{width:${(width * charMm).toStringAsFixed(1)}mm;margin:0 auto;padding:2mm 0 8mm;color:#000;'
        'font-family:"Courier New",Courier,"Noto Sans Mono",monospace;font-size:${fontMm}mm;line-height:1.3}'
        '.l{white-space:pre;overflow:hidden;min-height:1.3em}'
        '.c{text-align:center}.r{text-align:right}.b{font-weight:bold}'
        '.big{font-size:${fontMm * 2}mm;line-height:1.2}'
        '</style></head><body>');
  for (final l in lines) {
    final cls = [
      'l',
      if (l.align == RAlign.center) 'c',
      if (l.align == RAlign.right) 'r',
      if (l.bold) 'b',
      if (l.big) 'big',
    ].join(' ');
    b.write('<div class="$cls">${_esc(l.text)}</div>');
  }
  b.write('</body></html>');
  return b.toString();
}
