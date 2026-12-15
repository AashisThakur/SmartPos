import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../core/format.dart';
import '../data/db.dart';
import '../printing/receipt.dart';
import '../services/report_service.dart';
import 'theme.dart';
import 'widgets/common.dart';

class EodScreen extends StatefulWidget {
  const EodScreen({super.key});
  @override
  State<EodScreen> createState() => _EodScreenState();
}

class _EodScreenState extends State<EodScreen> {
  DateTime _day = DateTime.now();
  Future<(SalesSummary, Outlet)>? _f;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _load();
  }

  void _load() {
    final app = context.app;
    _f = Future.wait([app.reports.day(_day), app.pos.outlet()]).then((r) => (r[0] as SalesSummary, r[1] as Outlet));
  }

  void _shift(int days) => setState(() {
        _day = DateTime(_day.year, _day.month, _day.day + days);
        _load();
      });

  Map<String, String> _rows(SalesSummary d) {
    final s = context.s;
    return {
      s.t('first_bill'): d.firstBill?.split('/').last ?? '—',
      s.t('last_bill'): d.lastBill?.split('/').last ?? '—',
      s.t('bills_count'): '${d.bills}',
      s.t('guests'): '${d.covers}',
      s.t('gross_sales'): rupees(d.grossPaise),
      s.t('discounts'): '-${rupees(d.discountPaise)}',
      s.t('taxable'): rupees(d.taxablePaise),
      s.t('cgst'): rupees(d.cgstPaise),
      s.t('sgst'): rupees(d.sgstPaise),
      s.t('round_off'): rupees(d.roundOffPaise),
      s.t('net_sales'): rupees(d.netSalesPaise),
      '${s.t('cash')} (${d.paymentCounts['cash']})': rupees(d.payments['cash'] ?? 0),
      '${s.t('upi')} (${d.paymentCounts['upi']})': rupees(d.payments['upi'] ?? 0),
      '${s.t('card')} (${d.paymentCounts['card']})': rupees(d.payments['card'] ?? 0),
      if ((d.payments['online'] ?? 0) > 0)
        '${s.t('pay_online')} (${d.paymentCounts['online']})': rupees(d.payments['online'] ?? 0),
      '${s.t('voids')} (${d.voidCount})': rupees(d.voidPaise),
    };
  }

  @override
  Widget build(BuildContext context) {
    final s = context.s;
    final app = context.app;
    final isToday = DateUtils.isSameDay(_day, DateTime.now());
    return FutureBuilder<(SalesSummary, Outlet)>(
      future: _f,
      builder: (context, snap) {
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final (d, outlet) = snap.data!;
        final rows = _rows(d);
        final printable = eodReport(
            outlet: outlet, day: _day, rows: rows.map((k, v) => MapEntry(k, v.replaceAll('₹', ''))), width: app.paperWidth);
        final compact = context.compact;
        final printBtn = FilledButton.icon(
          onPressed: () => printAndTell(context, printable, title: 'Day end ${DateFormat('yyyy-MM-dd').format(_day)}'),
          icon: const Icon(Icons.print_outlined),
          label: Text(s.t('print_eod')),
        );
        final dayPicker = Row(children: [
          IconButton.outlined(onPressed: () => _shift(-1), icon: const Icon(Icons.chevron_left)),
          const SizedBox(width: 12),
          Flexible(
            child: Text(DateFormat(compact ? 'EEE, d MMM yyyy' : 'EEEE, d MMMM yyyy', app.lang).format(_day),
                textAlign: compact ? TextAlign.center : null, style: Theme.of(context).textTheme.titleLarge),
          ),
          const SizedBox(width: 12),
          IconButton.outlined(onPressed: isToday ? null : () => _shift(1), icon: const Icon(Icons.chevron_right)),
        ]);
        return ListView(
          padding: context.pagePadding,
          children: [
            if (compact) ...[
              dayPicker,
              const SizedBox(height: 12),
              printBtn,
            ] else
              Row(children: [Expanded(child: dayPicker), printBtn]),
            SizedBox(height: compact ? 14 : 20),
            Flex(
                direction: compact ? Axis.vertical : Axis.horizontal,
                crossAxisAlignment: compact ? CrossAxisAlignment.stretch : CrossAxisAlignment.start,
                children: [
              Flexible(
                flex: compact ? 0 : 3,
                fit: compact ? FlexFit.loose : FlexFit.tight,
                child: Column(children: [
                  SectionCard(
                    title: s.t('eod_report'),
                    child: Column(children: [
                      for (final (i, e) in rows.entries.indexed)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                          decoration: BoxDecoration(
                            color: i.isEven ? Brand.sand.withValues(alpha: 0.5) : Colors.transparent,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(children: [
                            Text(e.key, style: TextStyle(fontWeight: e.key == s.t('net_sales') ? FontWeight.w800 : FontWeight.w500)),
                            const Spacer(),
                            Text(e.value,
                                style: TextStyle(
                                    fontWeight: e.key == s.t('net_sales') ? FontWeight.w900 : FontWeight.w700,
                                    fontSize: e.key == s.t('net_sales') ? 18 : 14,
                                    color: e.key == s.t('net_sales') ? Brand.maroon : null)),
                          ]),
                        ),
                    ]),
                  ),
                  const SizedBox(height: 18),
                  SectionCard(
                    title: '${s.t('voids')} (${d.voids.length})',
                    child: d.voids.isEmpty
                        ? const Text('—', style: TextStyle(color: Brand.muted))
                        : Column(children: [
                            for (final v in d.voids)
                              ListTile(
                                contentPadding: EdgeInsets.zero,
                                leading: const Icon(Icons.block, color: Brand.danger),
                                title: Text('${v.bill.billNumber} · ${rupees(v.bill.totalPaise)}',
                                    style: const TextStyle(fontWeight: FontWeight.w700)),
                                subtitle: Text('${v.v.reason} — ${s.t('by')} ${v.voidedBy}, ${s.f('approved_by', {'name': v.approver})}'),
                                trailing: Text(DateFormat('hh:mm a').format(v.v.createdAt.toLocal())),
                              ),
                          ]),
                  ),
                  const SizedBox(height: 18),
                  SectionCard(
                    title: '${s.t('discounts')} (${d.discounted.length})',
                    child: d.discounted.isEmpty
                        ? const Text('—', style: TextStyle(color: Brand.muted))
                        : Column(children: [
                            for (final b in d.discounted)
                              ListTile(
                                contentPadding: EdgeInsets.zero,
                                leading: const Icon(Icons.local_offer_outlined, color: Brand.saffron),
                                title: Text('${b.billNumber} · -${rupees(b.discountPaise)}',
                                    style: const TextStyle(fontWeight: FontWeight.w700)),
                                subtitle: Text(b.discountReason),
                                trailing: Text(DateFormat('hh:mm a').format(b.createdAt.toLocal())),
                              ),
                          ]),
                  ),
                ]),
              ),
              const SizedBox(width: 24, height: 24),
              Column(children: [
                Text(s.t('print').toUpperCase(),
                    style: const TextStyle(color: Brand.muted, fontWeight: FontWeight.w800, letterSpacing: 1.2, fontSize: 12)),
                const SizedBox(height: 10),
                ReceiptPreview(printable, width: app.paperWidth),
              ]),
            ]),
          ],
        );
      },
    );
  }
}
