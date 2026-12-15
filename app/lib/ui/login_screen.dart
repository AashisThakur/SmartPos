import 'package:flutter/material.dart';

import '../data/db.dart';
import 'theme.dart';
import 'widgets/common.dart';
import 'widgets/pin_pad.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  List<User> _users = [];
  User? _selected;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final users = await context.app.pos.activeUsers();
      const order = ['owner', 'manager', 'cashier', 'captain'];
      users.sort((a, b) => order.indexOf(a.role).compareTo(order.indexOf(b.role)));
      if (mounted) setState(() => _users = users);
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final wide = MediaQuery.sizeOf(context).width > 900;
    return Scaffold(
      body: Row(children: [
        if (wide) const Expanded(flex: 5, child: _BrandPanel()),
        Expanded(
          flex: 6,
          child: SafeArea(
            child: Stack(children: [
              Positioned(
                top: 16,
                right: 20,
                child: Segmented<String>(
                  value: app.lang,
                  options: const {'en': 'English', 'hi': 'हिन्दी'},
                  onChanged: app.setLang,
                ),
              ),
              Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(32),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 220),
                    child: _selected == null ? _userPicker() : _pinEntry(_selected!),
                  ),
                ),
              ),
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _userPicker() => Column(
        key: const ValueKey('users'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(context.s.t('who_are_you'), style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 28),
          Wrap(
            spacing: 18,
            runSpacing: 18,
            alignment: WrapAlignment.center,
            children: [
              for (final u in _users)
                _UserCard(user: u, role: context.app.role(u.role), onTap: () => setState(() => _selected = u)),
            ],
          ),
        ],
      );

  Widget _pinEntry(User u) => Column(
        key: ValueKey(u.id),
        mainAxisSize: MainAxisSize.min,
        children: [
          Avatar(u, size: 72),
          const SizedBox(height: 12),
          Text(u.name, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 4),
          Pill(context.app.role(u.role), color: roleColor(u.role)),
          const SizedBox(height: 18),
          Text(context.s.t('enter_pin'), style: const TextStyle(color: Brand.muted)),
          const SizedBox(height: 18),
          PinPad(onComplete: (pin) async {
            final ok = await context.app.pos.verifyPin(pin, userId: u.id);
            if (ok != null && mounted) await context.app.login(ok);
            return ok != null;
          }),
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: () => setState(() => _selected = null),
            icon: const Icon(Icons.arrow_back),
            label: Text(context.s.t('cancel')),
          ),
        ],
      );
}

class _UserCard extends StatelessWidget {
  const _UserCard({required this.user, required this.role, required this.onTap});
  final User user;
  final String role;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        child: InkWell(
          borderRadius: BorderRadius.circular(22),
          onTap: onTap,
          child: Container(
            width: 150,
            padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 12),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: Brand.line),
              boxShadow: const [BoxShadow(color: Color(0x0F000000), blurRadius: 16, offset: Offset(0, 6))],
            ),
            child: Column(children: [
              Avatar(user, size: 64),
              const SizedBox(height: 14),
              Text(user.name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Pill(role, color: roleColor(user.role)),
            ]),
          ),
        ),
      );
}

class _BrandPanel extends StatelessWidget {
  const _BrandPanel();
  @override
  Widget build(BuildContext context) {
    final s = context.s;
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Brand.maroon, Brand.maroonDark],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Stack(children: [
        const Positioned.fill(child: CustomPaint(painter: JaaliPainter())),
        Padding(
          padding: const EdgeInsets.all(48),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const BrandMark(size: 56, light: true),
            const Spacer(),
            Text(s.t('app_name'),
                style: const TextStyle(color: Colors.white, fontSize: 44, fontWeight: FontWeight.w800, letterSpacing: -1)),
            const SizedBox(height: 10),
            Text(s.t('tagline'), style: const TextStyle(color: Brand.saffronSoft, fontSize: 20)),
            const SizedBox(height: 36),
            for (final f in const [
              (Icons.cloud_off_outlined, 'Billing never waits for the internet'),
              (Icons.receipt_long_outlined, 'GST-ready bills, gap-free numbering'),
              (Icons.verified_user_outlined, 'Manager PIN for every discount & void'),
              (Icons.insights_outlined, 'Owner dashboard, day-end in one tap'),
            ])
              Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: Row(children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)),
                    child: Icon(f.$1, color: Brand.saffron, size: 20),
                  ),
                  const SizedBox(width: 14),
                  Expanded(child: Text(f.$2, style: const TextStyle(color: Colors.white, fontSize: 15.5))),
                ]),
              ),
            const Spacer(),
            // this counter's restaurant and outlet
            FutureBuilder<List<String>>(
              future: Future.wait([context.app.pos.brandName(), context.app.pos.outlet().then((o) => o.name)]),
              builder: (context, snap) => Text((snap.data ?? const []).where((x) => x.isNotEmpty).toSet().join(' · '),
                  style: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: 13)),
            ),
          ]),
        ),
      ]),
    );
  }
}

/// The logo: a saffron arch (jharokha) with a plate.
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 40, this.light = false, this.showText = true});
  final double size;
  final bool light;
  final bool showText;
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            gradient: const LinearGradient(colors: [Brand.saffron, Color(0xFFD9772A)]),
            borderRadius: BorderRadius.circular(size * 0.3),
          ),
          child: CustomPaint(painter: _ArchPainter()),
        ),
        if (showText) SizedBox(width: size * 0.3),
        if (showText) Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text('Marwar',
              style: TextStyle(
                  color: light ? Colors.white : Brand.ink, fontWeight: FontWeight.w800, fontSize: size * 0.42, height: 1)),
          Text('POS',
              style: TextStyle(
                  color: light ? Brand.saffron : Brand.maroon,
                  fontWeight: FontWeight.w700,
                  fontSize: size * 0.28,
                  letterSpacing: 3,
                  height: 1.2)),
        ]),
      ]);
}

class _ArchPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size s) {
    final p = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = s.width * 0.08
      ..strokeCap = StrokeCap.round;
    final path = Path()
      ..moveTo(s.width * 0.28, s.height * 0.78)
      ..lineTo(s.width * 0.28, s.height * 0.48)
      ..quadraticBezierTo(s.width * 0.28, s.height * 0.22, s.width * 0.5, s.height * 0.18)
      ..quadraticBezierTo(s.width * 0.72, s.height * 0.22, s.width * 0.72, s.height * 0.48)
      ..lineTo(s.width * 0.72, s.height * 0.78);
    canvas.drawPath(path, p);
    canvas.drawCircle(Offset(s.width * 0.5, s.height * 0.56), s.width * 0.09, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Subtle lattice pattern inspired by Rajasthani jaali screens.
class JaaliPainter extends CustomPainter {
  const JaaliPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = Colors.white.withValues(alpha: 0.055)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    const step = 56.0;
    for (var y = -step; y < size.height + step; y += step) {
      for (var x = -step; x < size.width + step; x += step) {
        final c = Offset(x + ((y / step).round().isOdd ? step / 2 : 0), y);
        canvas.drawCircle(c, step / 2, p);
        final path = Path()
          ..moveTo(c.dx, c.dy - step / 2)
          ..lineTo(c.dx + step / 2, c.dy)
          ..lineTo(c.dx, c.dy + step / 2)
          ..lineTo(c.dx - step / 2, c.dy)
          ..close();
        canvas.drawPath(path, p);
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
