import 'transport_stub.dart' if (dart.library.io) 'transport_io.dart' as impl;

/// Sends raw ESC/POS bytes to a printer. LAN (port 9100) is implemented;
/// Bluetooth and USB transports plug in here in Slice 3.
abstract class PrinterTransport {
  Future<void> send(List<int> bytes);
  static PrinterTransport? lan(String host, {int port = 9100}) => impl.lanTransport(host, port);
  static bool get lanSupported => impl.lanSupported;
}
