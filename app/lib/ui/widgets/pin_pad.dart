import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/db.dart';
import '../../services/pos_service.dart';
import '../app_state.dart';
import '../theme.dart';
import 'common.dart';

/// Big touch-friendly 4-digit PIN pad; also accepts a hardware keyboard.
class PinPad extends StatefulWidget {
  const PinPad({super.key, required this.onComplete, this.error, this.length = 4});
  final Future<bool> Function(String pin) onComplete;
  final String? error;
  final int length;

  @override
  State<PinPad> createState() => _PinPadState();
}

class _PinPadState extends State<PinPad> with SingleTickerProviderStateMixin {
  String _pin = '';
  bool _wrong = false;
  late final _shake = AnimationController(vsync: this, duration: const Duration(milliseconds: 380));
  final _focus = FocusNode();

  @override
  void dispose() {
    _shake.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _tap(String d) async {
    if (_pin.length >= widget.length) return;
    setState(() {
      _pin += d;
      _wrong = false;
    });
    if (_pin.length == widget.length) {
      final ok = await widget.onComplete(_pin);
      if (!mounted) return;
      if (!ok) {
        _shake.forward(from: 0);
        setState(() {
          _wrong = true;
          _pin = '';
        });
      }
    }
  }

  void _back() {
    if (_pin.isEmpty) return;
    setState(() => _pin = _pin.substring(0, _pin.length - 1));
  }

  @override
  Widget build(BuildContext context) {
    return KeyboardListener(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: (e) {
        if (e is! KeyDownEvent) return;
        final ch = e.character;
        if (ch != null && RegExp(r'^\d$').hasMatch(ch)) _tap(ch);
        if (e.logicalKey == LogicalKeyboardKey.backspace) _back();
      },
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        AnimatedBuilder(
          animation: _shake,
          builder: (_, child) => Transform.translate(
            offset: Offset(math.sin(_shake.value * math.pi * 6) * 12 * (1 - _shake.value), 0),
            child: child,
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            for (var i = 0; i < widget.length; i++)
              AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                margin: const EdgeInsets.symmetric(horizontal: 9),
                width: 18,
                height: 18,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: i < _pin.length ? (_wrong ? Brand.danger : Brand.maroon) : Colors.transparent,
                  border: Border.all(color: _wrong ? Brand.danger : Brand.maroon, width: 2),
                ),
              ),
          ]),
        ),
        SizedBox(
          height: 30,
          child: Center(
            child: _wrong
                ? Text(widget.error ?? context.s.t('wrong_pin'),
                    style: const TextStyle(color: Brand.danger, fontWeight: FontWeight.w600))
                : null,
          ),
        ),
        for (final row in const [
          ['1', '2', '3'],
          ['4', '5', '6'],
          ['7', '8', '9'],
          ['', '0', '<'],
        ])
          Row(mainAxisSize: MainAxisSize.min, children: [
            for (final k in row)
              Padding(
                padding: const EdgeInsets.all(7),
                child: k.isEmpty
                    ? const SizedBox(width: 76, height: 64)
                    : _Key(
                        label: k,
                        onTap: () => k == '<' ? _back() : _tap(k),
                      ),
              ),
          ]),
      ]),
    );
  }
}

class _Key extends StatelessWidget {
  const _Key({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: Container(
            width: 76,
            height: 64,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: Brand.line),
            ),
            child: label == '<'
                ? const Icon(Icons.backspace_outlined, color: Brand.muted)
                : Text(label, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w600)),
          ),
        ),
      );
}

/// Returns an approving manager/owner. If the logged-in user already is one,
/// they approve themselves without a prompt.
Future<User?> requestManagerApproval(BuildContext context, {String? title}) async {
  final app = AppScope.read(context);
  final me = app.user;
  if (me != null && Perms.canApprove(me.role)) return me;
  return showDialog<User>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Row(children: [
        const Icon(Icons.verified_user_outlined, color: Brand.maroon),
        const SizedBox(width: 10),
        Expanded(child: Text(title ?? ctx.s.t('manager_pin'))),
      ]),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(ctx.s.t('manager_pin_hint'), style: const TextStyle(color: Brand.muted)),
        const SizedBox(height: 20),
        PinPad(
          error: ctx.s.t('not_manager'),
          onComplete: (pin) async {
            final u = await app.pos.verifyPin(pin, minRole: 'manager');
            if (u != null && ctx.mounted) Navigator.of(ctx).pop(u);
            return u != null;
          },
        ),
      ]),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.s.t('cancel')))],
    ),
  );
}

/// Asks for a non-empty reason. Returns null if cancelled.
Future<String?> askReason(BuildContext context, {required String title, required String label, List<String> quick = const []}) {
  final c = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(controller: c, autofocus: true, decoration: InputDecoration(labelText: label), onChanged: (_) => set(() {})),
            if (quick.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final q in quick) ActionChip(label: Text(q), onPressed: () => set(() => c.text = q)),
              ]),
            ],
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.s.t('cancel'))),
          FilledButton(
            onPressed: c.text.trim().isEmpty ? null : () => Navigator.pop(ctx, c.text.trim()),
            child: Text(ctx.s.t('confirm')),
          ),
        ],
      ),
    ),
  );
}
