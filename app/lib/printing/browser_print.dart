import 'browser_print_stub.dart' if (dart.library.js_interop) 'browser_print_web.dart' as impl;

/// Printing from the browser counter through the browser's print window.
///
/// Browsers cannot open a raw connection to a LAN printer, so the receipt is
/// printed as a page to whichever printer the computer or tablet has
/// installed (USB, network or Bluetooth, through its driver). Chrome started
/// with `--kiosk-printing` prints straight to the default printer without
/// showing the window.
class BrowserPrinter {
  static bool get supported => impl.supported;

  /// Opens the print window for [html]; completes when it closes.
  static Future<void> print(String html) => impl.printHtml(html);

  /// Opens [url] in a new browser tab.
  static void open(String url) => impl.openUrl(url);
}
