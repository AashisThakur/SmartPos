import 'package:http/http.dart' as http;

/// A printer that answered but could not print (cover open, no paper, …).
class PrinterException implements Exception {
  PrinterException(this.code);
  final String code;
  bool get coverOpen => code.contains('COVER_OPEN');
  bool get paperOut => code.contains('REC_EMPTY') || code.contains('PAPER');
  @override
  String toString() => 'PrinterException($code)';
}

/// Epson ePOS-Print: Epson TM printers with a network card accept print jobs
/// over HTTPS at `/cgi-bin/epos/service.cgi` and allow web pages to call it.
/// This is how the browser counter prints straight to an Epson by its IP.
///
/// The ESC/POS bytes from [toEscPos] are sent unchanged inside a
/// `<command>` element, so the paper looks the same as from the Android app.
/// The printer uses a self-signed certificate: open `https://<ip>/` once in
/// the browser and accept it.
Future<void> eposPrint(String host, List<int> escPos, {http.Client? client}) async {
  final c = client ?? http.Client();
  try {
    final hex = StringBuffer();
    for (final b in escPos) {
      hex.write(b.toRadixString(16).padLeft(2, '0'));
    }
    final body = '<?xml version="1.0" encoding="utf-8"?>'
        '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body>'
        '<epos-print xmlns="http://www.epson-pos.com/schemas/2011/03/epos-print">'
        '<command>$hex</command></epos-print></s:Body></s:Envelope>';
    final res = await c
        .post(eposUri(host), headers: {'Content-Type': 'text/xml; charset=utf-8', 'SOAPAction': '""'}, body: body)
        .timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) throw PrinterException('HTTP_${res.statusCode}');
    if (!RegExp(r'success="true"').hasMatch(res.body)) {
      throw PrinterException(RegExp(r'code="([^"]*)"').firstMatch(res.body)?.group(1) ?? 'FAILED');
    }
  } finally {
    if (client == null) c.close();
  }
}

/// The printer's ePOS address; a `:port` typed for raw printing is ignored.
Uri eposUri(String host) => Uri.parse(
    'https://${host.trim().split(':').first}/cgi-bin/epos/service.cgi?devid=local_printer&timeout=10000');
