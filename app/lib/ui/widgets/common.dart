import 'package:flutter/material.dart';

import '../../data/db.dart';
import '../../l10n/strings.dart';
import '../../printing/receipt.dart';
import '../app_state.dart';
import '../theme.dart';

extension Ctx on BuildContext {
  S get s => S.of(this);
  AppState get app => AppScope.of(this);
  void toast(String msg, {bool error = false}) {
    ScaffoldMessenger.of(this).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? Brand.danger : Brand.ink,
      width: 420,
    ));
  }
}

String userInitials(String name) =>
    name.trim().split(RegExp(r'\s+')).take(2).map((w) => w.isEmpty ? '' : w[0].toUpperCase()).join();

Color roleColor(String role) => switch (role) {
      'owner' => Brand.maroon,
      'manager' => const Color(0xFF8C6BB1),
      'cashier' => const Color(0xFF2E7DA6),
      _ => const Color(0xFF6B8E4E),
    };

class Avatar extends StatelessWidget {
  const Avatar(this.user, {super.key, this.size = 44});
  final User user;
  final double size;
  @override
  Widget build(BuildContext context) {
    final c = roleColor(user.role);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(colors: [c, Color.lerp(c, Colors.black, 0.25)!], begin: Alignment.topLeft, end: Alignment.bottomRight),
      ),
      child: Text(userInitials(user.name),
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: size * 0.38)),
    );
  }
}

class Pill extends StatelessWidget {
  const Pill(this.text, {super.key, this.color = Brand.maroon, this.icon, this.filled = false});
  final String text;
  final Color color;
  final IconData? icon;
  final bool filled;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: filled ? color : color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 14, color: filled ? Colors.white : color), const SizedBox(width: 4)],
          Text(text,
              style: TextStyle(
                  fontSize: 12, fontWeight: FontWeight.w700, color: filled ? Colors.white : color, letterSpacing: 0.2)),
        ]),
      );
}

class VegMark extends StatelessWidget {
  const VegMark(this.veg, {super.key, this.size = 14});
  final bool veg;
  final double size;
  @override
  Widget build(BuildContext context) {
    final c = veg ? Brand.veg : Brand.nonVeg;
    return Container(
      width: size,
      height: size,
      padding: EdgeInsets.all(size * 0.2),
      decoration: BoxDecoration(border: Border.all(color: c, width: 1.4), borderRadius: BorderRadius.circular(3)),
      child: Container(decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
    );
  }
}

class SectionCard extends StatelessWidget {
  const SectionCard({super.key, required this.title, required this.child, this.trailing, this.padding = 20});
  final String title;
  final Widget child;
  final Widget? trailing;
  final double padding;
  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: EdgeInsets.all(padding),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(title, style: Theme.of(context).textTheme.titleMedium)),
              ?trailing,
            ]),
            const SizedBox(height: 16),
            child,
          ]),
        ),
      );
}

class KpiTile extends StatelessWidget {
  const KpiTile({super.key, required this.label, required this.value, required this.icon, this.color = Brand.maroon, this.sub});
  final String label;
  final String value;
  final IconData icon;
  final Color color;
  final String? sub;
  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Row(children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(14)),
              child: Icon(icon, color: color),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label, style: const TextStyle(color: Brand.muted, fontSize: 13, fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(value, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, letterSpacing: -0.5)),
                ),
                if (sub != null) Text(sub!, style: const TextStyle(color: Brand.muted, fontSize: 12)),
              ]),
            ),
          ]),
        ),
      );
}

class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.text});
  final IconData icon;
  final String text;
  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: const BoxDecoration(color: Brand.saffronSoft, shape: BoxShape.circle),
              child: Icon(icon, size: 40, color: Brand.saffron),
            ),
            const SizedBox(height: 16),
            Text(text, textAlign: TextAlign.center, style: const TextStyle(color: Brand.muted, fontSize: 15, height: 1.4)),
          ]),
        ),
      );
}

/// Thermal-paper style preview of printable lines.
class ReceiptPreview extends StatelessWidget {
  const ReceiptPreview(this.lines, {super.key, this.width = 32});
  final List<RLine> lines;
  final int width;
  @override
  Widget build(BuildContext context) {
    const mono = TextStyle(fontFamily: 'RobotoMono', fontFamilyFallback: ['monospace', 'Courier New'], fontSize: 12.5, height: 1.35, color: Color(0xFF222222));
    return Container(
      width: width * 8.4 + 36,
      padding: const EdgeInsets.fromLTRB(18, 20, 18, 26),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFEFA),
        borderRadius: BorderRadius.circular(6),
        boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 18, offset: Offset(0, 6))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final l in lines)
            Text(
              l.text,
              textAlign: switch (l.align) {
                RAlign.left => TextAlign.left,
                RAlign.center => TextAlign.center,
                RAlign.right => TextAlign.right,
              },
              style: mono.copyWith(
                fontWeight: l.bold ? FontWeight.w800 : FontWeight.w400,
                fontSize: l.big ? 17 : 12.5,
              ),
            ),
        ],
      ),
    );
  }
}

class Segmented<T> extends StatelessWidget {
  const Segmented({super.key, required this.value, required this.options, required this.onChanged});
  final T value;
  final Map<T, String> options;
  final ValueChanged<T> onChanged;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(color: Brand.sandDeep.withValues(alpha: 0.6), borderRadius: BorderRadius.circular(12)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          for (final e in options.entries)
            GestureDetector(
              onTap: () => onChanged(e.key),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                decoration: BoxDecoration(
                  color: e.key == value ? Colors.white : Colors.transparent,
                  borderRadius: BorderRadius.circular(9),
                  boxShadow: e.key == value ? const [BoxShadow(color: Color(0x14000000), blurRadius: 6, offset: Offset(0, 2))] : null,
                ),
                child: Text(e.value,
                    style: TextStyle(
                        fontWeight: FontWeight.w700, color: e.key == value ? Brand.maroon : Brand.muted, fontSize: 14)),
              ),
            ),
        ]),
      );
}
