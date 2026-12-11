import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/db.dart';
import '../services/pos_service.dart';
import 'theme.dart';
import 'widgets/common.dart';

/// Owners and managers add staff, change roles and PINs, and switch people off.
/// Changes sync to the server and the other counters like menu changes.
class StaffScreen extends StatelessWidget {
  const StaffScreen({super.key});

  Future<void> _edit(BuildContext context, {User? user}) async {
    final saved = await showDialog<bool>(context: context, builder: (_) => _StaffDialog(user: user));
    if (saved == true && context.mounted) context.toast(context.s.t('staff_saved'));
  }

  Future<void> _setActive(BuildContext context, User u, bool active) async {
    final app = context.app;
    try {
      await app.pos.updateStaff(u, app.user!, active: active);
    } on PosException catch (e) {
      if (!context.mounted) return;
      // Switching a manager or owner back on needs a new PIN: open the form.
      if (e.code == 'new_pin_needed') {
        context.toast(context.s.t(e.code), error: true);
        await _edit(context, user: u.copyWith(active: true));
      } else {
        context.toast(context.s.t(e.code), error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final s = context.s;
    final me = app.user!;
    return StreamBuilder<List<User>>(
      stream: app.pos.watchStaff(),
      builder: (context, snap) {
        final staff = snap.data ?? const <User>[];
        return ListView(
          padding: context.pagePadding,
          children: [
            InfoHeader(text: me.role == 'owner' ? s.t('staff_info') : '${s.t('staff_info')} ${s.t('staff_manager_note')}', actions: [
              FilledButton.icon(
                key: const Key('add_staff'),
                onPressed: () => _edit(context),
                icon: const Icon(Icons.person_add_alt_1_outlined),
                label: Text(s.t('add_staff')),
              ),
            ]),
            const SizedBox(height: 18),
            Card(
              child: Column(children: [
                for (final (i, u) in staff.indexed) ...[
                  if (i > 0) const Divider(),
                  _StaffRow(
                    user: u,
                    isMe: u.id == me.id,
                    canManage: Perms.canManageRole(me.role, u.role),
                    onEdit: () => _edit(context, user: u),
                    onActive: (v) => _setActive(context, u, v),
                  ),
                ],
              ]),
            ),
          ],
        );
      },
    );
  }
}

class _StaffRow extends StatelessWidget {
  const _StaffRow({
    required this.user,
    required this.isMe,
    required this.canManage,
    required this.onEdit,
    required this.onActive,
  });
  final User user;
  final bool isMe;
  final bool canManage;
  final VoidCallback onEdit;
  final ValueChanged<bool> onActive;

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final s = context.s;
    final u = user;
    final name = isMe ? '${u.name} (${s.t('staff_you')})' : u.name;
    if (context.compact) {
      return Opacity(
        opacity: u.active ? 1 : 0.55,
        child: InkWell(
          onTap: canManage ? onEdit : null,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
            child: Row(children: [
              Avatar(u, size: 38),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                  const SizedBox(height: 3),
                  Wrap(spacing: 6, runSpacing: 4, children: [
                    Pill(app.role(u.role), color: roleColor(u.role)),
                    if (!u.active) Pill(s.t('staff_inactive'), color: Brand.muted),
                  ]),
                ]),
              ),
              if (canManage) ...[
                IconButton(tooltip: s.t('edit_staff'), onPressed: onEdit, icon: const Icon(Icons.edit_outlined, size: 18)),
                Switch(value: u.active, activeTrackColor: Brand.maroon, onChanged: isMe ? null : onActive),
              ] else
                const SizedBox(width: 40, child: Icon(Icons.lock_outline, size: 18, color: Brand.muted)),
            ]),
          ),
        ),
      );
    }
    return Opacity(
      opacity: u.active ? 1 : 0.55,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
        child: Row(children: [
          Avatar(u, size: 40),
          const SizedBox(width: 14),
          Expanded(
            flex: 4,
            child: Text(name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
          ),
          Expanded(flex: 2, child: Align(alignment: Alignment.centerLeft, child: Pill(app.role(u.role), color: roleColor(u.role)))),
          if (!u.active) Pill(s.t('staff_inactive'), color: Brand.muted),
          const SizedBox(width: 12),
          if (canManage) ...[
            TextButton.icon(
              onPressed: onEdit,
              icon: const Icon(Icons.edit_outlined, size: 16),
              label: Text(s.t('edit_staff')),
            ),
            const SizedBox(width: 12),
            Text(s.t('active'), style: const TextStyle(color: Brand.muted)),
            Switch(
              value: u.active,
              activeTrackColor: Brand.maroon,
              // you cannot switch yourself off
              onChanged: isMe ? null : onActive,
            ),
          ] else
            const SizedBox(width: 48, child: Icon(Icons.lock_outline, size: 18, color: Brand.muted)),
        ]),
      ),
    );
  }
}

class _StaffDialog extends StatefulWidget {
  const _StaffDialog({this.user});
  final User? user; // null = add
  @override
  State<_StaffDialog> createState() => _StaffDialogState();
}

class _StaffDialogState extends State<_StaffDialog> {
  late final _name = TextEditingController(text: widget.user?.name ?? '');
  final _pin = TextEditingController();
  late String _role = widget.user?.role ?? 'cashier';
  String? _error;
  bool _saving = false;

  bool get _isNew => widget.user == null;

  Future<void> _save() async {
    final app = context.app;
    final s = context.s;
    final pin = _pin.text.trim();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (_isNew) {
        await app.pos.addStaff(name: _name.text, role: _role, pin: pin, by: app.user!);
      } else {
        await app.pos.updateStaff(widget.user!, app.user!,
            name: _name.text, role: _role, pin: pin.isEmpty ? null : pin, active: widget.user!.active);
      }
      if (mounted) Navigator.pop(context, true);
    } on PosException catch (e) {
      setState(() => _error = s.t(e.code));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final s = context.s;
    final me = app.user!;
    final isMe = widget.user?.id == me.id;
    final roles = Perms.roles.where((r) => Perms.canManageRole(me.role, r)).toList();
    return AlertDialog(
      title: Text(s.t(_isNew ? 'add_staff' : 'edit_staff')),
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(
            key: const Key('staff_name'),
            controller: _name,
            autofocus: _isNew,
            textCapitalization: TextCapitalization.words,
            maxLength: 40,
            decoration: InputDecoration(labelText: s.t('staff_name')),
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            key: const Key('staff_role'),
            value: _role,
            decoration: InputDecoration(labelText: s.t('staff_role')),
            items: [for (final r in roles) DropdownMenuItem(value: r, child: Text(app.role(r)))],
            // your own role is fixed, so an owner always remains
            onChanged: isMe ? null : (v) => setState(() => _role = v ?? _role),
          ),
          const SizedBox(height: 14),
          TextField(
            key: const Key('staff_pin'),
            controller: _pin,
            obscureText: true,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(4)],
            decoration: InputDecoration(
              labelText: s.t('staff_pin'),
              helperText: _isNew ? null : s.t('staff_pin_keep'),
            ),
            onSubmitted: (_) => _save(),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: const TextStyle(color: Brand.danger, fontWeight: FontWeight.w600)),
          ],
        ]),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context, false), child: Text(s.t('cancel'))),
        FilledButton(
          key: const Key('staff_save'),
          onPressed: _saving ? null : _save,
          child: Text(s.t('save')),
        ),
      ],
    );
  }
}
