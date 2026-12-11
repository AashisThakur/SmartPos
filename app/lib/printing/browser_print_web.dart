import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

const supported = true;

void openUrl(String url) => web.window.open(url, '_blank');

/// Prints [html] from a hidden frame so the app itself is not printed.
Future<void> printHtml(String html) async {
  web.document.getElementById('marwar-print')?.remove();
  final frame = web.document.createElement('iframe') as web.HTMLIFrameElement
    ..id = 'marwar-print'
    ..setAttribute('aria-hidden', 'true');
  frame.style.cssText = 'position:fixed;left:-10000px;top:0;width:400px;height:600px;border:0';
  final loaded = Completer<void>();
  frame.onload = ((web.Event _) {
    if (!loaded.isCompleted) loaded.complete();
  }).toJS;
  frame.srcdoc = html.toJS;
  web.document.body!.append(frame);
  await loaded.future.timeout(const Duration(seconds: 5));
  final w = frame.contentWindow!;
  w.focus();
  // blocks until the print window closes (or prints at once in kiosk mode)
  w.print();
}
