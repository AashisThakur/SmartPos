import 'dart:io';

import 'transport.dart';

const lanSupported = true;
PrinterTransport? lanTransport(String host, int port) => _LanPrinter(host, port);

class _LanPrinter implements PrinterTransport {
  _LanPrinter(this.host, this.port);
  final String host;
  final int port;

  @override
  Future<void> send(List<int> bytes) async {
    final s = await Socket.connect(host, port, timeout: const Duration(seconds: 4));
    s.add(bytes);
    await s.flush();
    await s.close();
  }
}
