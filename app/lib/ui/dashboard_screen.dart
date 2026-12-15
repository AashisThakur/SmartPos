import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../core/format.dart';
import '../data/db.dart';
import '../services/report_service.dart';
import 'bills_screen.dart' show PresetChips, rangeFor;
import 'theme.dart';
import 'widgets/common.dart';

/// Owner dashboard. Every number is computed by ReportService from the local
/// database; nothing here is estimated.
class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});
  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  String _preset = 'last_7';
  late Stream<SalesSummary> _stream;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _refresh();
  }

  void _refresh() {
    final app = context.app;
    final (from, to) = rangeFor(_preset);
    // Recompute whenever a bill or void is written.
    _stream = app.db
        .customSelect('SELECT COUNT(*) AS c FROM bills UNION ALL SELECT COUNT(*) FROM voids',
            readsFrom: {app.db.bills, app.db.voids})
        .watch()
        .asyncMap((_) => app.reports.summary(from, to));
  }

  @override
  Widget build(BuildContext context) {
    final s = context.s;
    return StreamBuilder<SalesSummary>(
      stream: _stream,
      builder: (context, snap) {
        final d = snap.data;
        return ListView(
          padding: context.pagePadding,
          children: [
            Row(children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: PresetChips(
                      value: _preset,
                      onChanged: (v) => setState(() {
                            _preset = v;
                            _refresh();
                          })),
                ),
              ),
              if (snap.connectionState == ConnectionState.waiting)
                const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
            ]),
            const SizedBox(height: 18),
            if (d == null)
              const SizedBox(height: 300)
            else if (d.isEmpty)
              SizedBox(height: 420, child: EmptyState(icon: Icons.insights_outlined, text: s.t('no_data')))
            else
              ..._content(d),
          ],
        );
      },
    );
  }

  List<Widget> _content(SalesSummary d) {
    final s = context.s;
    final singleDay = d.daily.length == 1;
    return [
      _grid([
        KpiTile(label: s.t('net_sales'), value: rupees(d.netSalesPaise, decimals: false), icon: Icons.currency_rupee, sub: '${s.t('gst')} ${rupees(d.taxPaise, decimals: false)}'),
        KpiTile(label: s.t('bills_count'), value: '${d.bills}', icon: Icons.receipt_long_outlined, color: const Color(0xFF2477BD)),
        KpiTile(label: s.t('avg_bill'), value: rupees(d.avgBillPaise, decimals: false), icon: Icons.trending_up, color: const Color(0xFF3E9A4A)),
        KpiTile(label: s.t('guests'), value: '${d.covers}', icon: Icons.people_alt_outlined, color: const Color(0xFF8455C7),
            sub: d.covers == 0 ? null : '${rupees(d.netSalesPaise ~/ d.covers, decimals: false)} / guest'),
        KpiTile(label: s.t('discounts'), value: rupees(d.discountPaise, decimals: false), icon: Icons.local_offer_outlined, color: const Color(0xFFD9821A),
            sub: '${d.discountedBills} ${s.t('bills_count').toLowerCase()}'),
        KpiTile(label: s.t('voids'), value: '${d.voidCount}', icon: Icons.block, color: Brand.danger,
            sub: rupees(d.voidPaise, decimals: false)),
      ], min: 200),
      SizedBox(height: context.compact ? 12 : 18),
      _row([
        (3, SectionCard(
          title: singleDay ? '${s.t('sales_trend')} · ${s.t('hours')}' : s.t('sales_trend'),
          child: SizedBox(height: 260, child: _TrendChart(d: d, singleDay: singleDay)),
        )),
        (2, SectionCard(title: s.t('payment_split'), child: _PaymentSplit(d: d))),
      ]),
      const SizedBox(height: 18),
      _row([
        (3, SectionCard(title: s.t('sales_by_hour'), child: SizedBox(height: 240, child: _HourChart(d: d)))),
        (2, SectionCard(title: s.t('top_items'), child: _RankedBars(stats: d.topItems.take(7).toList(), color: Brand.chart[0], showQty: true))),
      ]),
      const SizedBox(height: 18),
      _row([
        (3, SectionCard(title: s.t('staff_performance'), child: _StaffTable(d: d))),
        (2, SectionCard(title: s.t('category_share'), child: _CategoryShare(d: d))),
      ]),
    ];
  }

  Widget _grid(List<Widget> children, {double min = 240}) => LayoutBuilder(builder: (context, c) {
        // even rows only: 6 → 6, 3 or 2 columns
        final cols = [children.length, 3, 2, 1].firstWhere((n) => children.length % n == 0 && c.maxWidth / n >= min - 40);
        final w = (c.maxWidth - (cols - 1) * 16) / cols;
        return Wrap(spacing: 16, runSpacing: 16, children: [for (final ch in children) SizedBox(width: w, child: ch)]);
      });

  Widget _row(List<(int, Widget)> parts) => LayoutBuilder(builder: (context, c) {
        if (c.maxWidth < 900) {
          return Column(children: [for (final p in parts) Padding(padding: const EdgeInsets.only(bottom: 16), child: p.$2)]);
        }
        return IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (var i = 0; i < parts.length; i++) ...[
              if (i > 0) const SizedBox(width: 18),
              Expanded(flex: parts[i].$1, child: parts[i].$2),
            ],
          ]),
        );
      });
}

const _axis = TextStyle(color: Brand.muted, fontSize: 11);

FlGridData get _grid => FlGridData(
      drawVerticalLine: false,
      getDrawingHorizontalLine: (_) => const FlLine(color: Color(0xFFEFE7DA), strokeWidth: 1),
    );

double _niceMax(double v) {
  if (v <= 0) return 100;
  final p = math.pow(10, (math.log(v) / math.ln10).floor()).toDouble();
  for (final m in [1, 2, 2.5, 5, 10]) {
    if (m * p >= v * 1.08) return m * p;
  }
  return 10 * p;
}

class _TrendChart extends StatelessWidget {
  const _TrendChart({required this.d, required this.singleDay});
  final SalesSummary d;
  final bool singleDay;

  @override
  Widget build(BuildContext context) {
    final color = Brand.chart[0];
    final List<FlSpot> spots;
    final List<String> labels;
    if (singleDay) {
      var cum = 0;
      final first = d.hourly.indexWhere((h) => h > 0).clamp(0, 23);
      final last = 23 - d.hourly.reversed.toList().indexWhere((h) => h > 0).clamp(0, 23);
      spots = [];
      labels = [];
      for (var h = first; h <= last; h++) {
        cum += d.hourly[h];
        spots.add(FlSpot((h - first).toDouble(), cum / 100));
        labels.add(DateFormat('ha').format(DateTime(2000, 1, 1, h)).toLowerCase());
      }
    } else {
      spots = [for (var i = 0; i < d.daily.length; i++) FlSpot(i.toDouble(), d.daily[i].salesPaise / 100)];
      labels = [for (final p in d.daily) DateFormat('d MMM').format(p.day)];
    }
    final maxY = _niceMax(spots.fold<double>(0, (a, s) => math.max(a, s.y)));
    final step = math.max(1, (labels.length / 7).ceil());
    return LineChart(LineChartData(
      minY: 0,
      maxY: maxY,
      gridData: _grid,
      borderData: FlBorderData(show: false),
      titlesData: FlTitlesData(
        topTitles: const AxisTitles(),
        rightTitles: const AxisTitles(),
        leftTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 54,
            interval: maxY / 4,
            getTitlesWidget: (v, _) => Text(rupeesCompact((v * 100).round()), style: _axis),
          ),
        ),
        bottomTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            interval: 1,
            reservedSize: 26,
            getTitlesWidget: (v, _) {
              final i = v.round();
              if (i < 0 || i >= labels.length || i % step != 0 || v != i.toDouble()) return const SizedBox.shrink();
              return Padding(padding: const EdgeInsets.only(top: 6), child: Text(labels[i], style: _axis));
            },
          ),
        ),
      ),
      lineTouchData: LineTouchData(
        getTouchedSpotIndicator: (_, idx) => [
          for (final _ in idx)
            const TouchedSpotIndicatorData(
              FlLine(color: Brand.muted, strokeWidth: 1, dashArray: [3, 3]),
              FlDotData(show: true),
            )
        ],
        touchTooltipData: LineTouchTooltipData(
          getTooltipColor: (_) => Brand.ink,
          tooltipRoundedRadius: 10,
          getTooltipItems: (spots) => [
            for (final sp in spots)
              LineTooltipItem(
                '${labels[sp.x.round()]}\n',
                const TextStyle(color: Colors.white70, fontSize: 11),
                children: [
                  TextSpan(
                      text: rupees((sp.y * 100).round(), decimals: false),
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 14)),
                  if (!singleDay)
                    TextSpan(
                        text: '  ·  ${d.daily[sp.x.round()].bills} bills',
                        style: const TextStyle(color: Colors.white70, fontSize: 11)),
                ],
              )
          ],
        ),
      ),
      lineBarsData: [
        LineChartBarData(
          spots: spots,
          isCurved: true,
          preventCurveOverShooting: true,
          color: color,
          barWidth: 2.5,
          dotData: FlDotData(show: spots.length <= 16, getDotPainter: (_, _, _, _) => FlDotCirclePainter(radius: 3.5, color: color, strokeColor: Colors.white, strokeWidth: 2)),
          belowBarData: BarAreaData(
            show: true,
            gradient: LinearGradient(
              colors: [color.withValues(alpha: 0.22), color.withValues(alpha: 0.0)],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
          ),
        ),
      ],
    ));
  }
}

class _HourChart extends StatelessWidget {
  const _HourChart({required this.d});
  final SalesSummary d;
  @override
  Widget build(BuildContext context) {
    const from = 10, to = 23;
    final vals = [for (var h = from; h <= to; h++) d.hourly[h] / 100];
    final maxY = _niceMax(vals.fold<double>(0, math.max));
    final peak = vals.indexOf(vals.fold<double>(0, math.max));
    return BarChart(BarChartData(
      maxY: maxY,
      gridData: _grid,
      borderData: FlBorderData(show: false),
      barTouchData: BarTouchData(
        touchTooltipData: BarTouchTooltipData(
          getTooltipColor: (_) => Brand.ink,
          tooltipRoundedRadius: 10,
          getTooltipItem: (g, _, rod, _) => BarTooltipItem(
            '${DateFormat('h a').format(DateTime(2000, 1, 1, from + g.x))}\n',
            const TextStyle(color: Colors.white70, fontSize: 11),
            children: [
              TextSpan(
                  text: rupees((rod.toY * 100).round(), decimals: false),
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 14)),
            ],
          ),
        ),
      ),
      titlesData: FlTitlesData(
        topTitles: const AxisTitles(),
        rightTitles: const AxisTitles(),
        leftTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 54,
            interval: maxY / 4,
            getTitlesWidget: (v, _) => Text(rupeesCompact((v * 100).round()), style: _axis),
          ),
        ),
        bottomTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 24,
            getTitlesWidget: (v, _) => Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(DateFormat('ha').format(DateTime(2000, 1, 1, from + v.toInt())).toLowerCase(), style: _axis),
            ),
          ),
        ),
      ),
      barGroups: [
        for (var i = 0; i < vals.length; i++)
          BarChartGroupData(x: i, barRods: [
            BarChartRodData(
              toY: vals[i],
              width: 16,
              color: i == peak ? Brand.chart[0] : Brand.chart[0].withValues(alpha: 0.45),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
            ),
          ]),
      ],
    ));
  }
}

class _PaymentSplit extends StatelessWidget {
  const _PaymentSplit({required this.d});
  final SalesSummary d;
  @override
  Widget build(BuildContext context) {
    final s = context.s;
    final entries = [
      ('upi', Icons.qr_code_2, Brand.chart[2]),
      ('cash', Icons.payments_outlined, Brand.chart[3]),
      ('card', Icons.credit_card, Brand.chart[4]),
      if ((d.payments['online'] ?? 0) > 0) ('online', Icons.cloud_done_outlined, Brand.chart[3]),
    ];
    final total = d.payments.values.fold<int>(0, (a, b) => a + b);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      // single stacked bar with 2px surface gaps between segments
      ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          height: 22,
          child: Row(children: [
            for (final (i, e) in entries.indexed)
              if ((d.payments[e.$1] ?? 0) > 0)
                Expanded(
                  flex: math.max(1, ((d.payments[e.$1] ?? 0) * 1000 / math.max(1, total)).round()),
                  child: Container(margin: EdgeInsets.only(left: i == 0 ? 0 : 2), color: e.$3),
                ),
          ]),
        ),
      ),
      const SizedBox(height: 22),
      for (final e in entries)
        Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Row(children: [
            Container(width: 12, height: 12, decoration: BoxDecoration(color: e.$3, borderRadius: BorderRadius.circular(3))),
            const SizedBox(width: 10),
            Icon(e.$2, size: 18, color: Brand.muted),
            const SizedBox(width: 8),
            Text(s.t(e.$1 == 'online' ? 'pay_online' : e.$1), style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(width: 8),
            Text('${d.paymentCounts[e.$1] ?? 0} ${s.t('bills_count').toLowerCase()}', style: const TextStyle(color: Brand.muted, fontSize: 12.5)),
            const Spacer(),
            Text(rupees(d.payments[e.$1] ?? 0, decimals: false), style: const TextStyle(fontWeight: FontWeight.w700)),
            SizedBox(
              width: 54,
              child: Text(
                total == 0 ? '—' : '${((d.payments[e.$1] ?? 0) * 100 / total).toStringAsFixed(0)}%',
                textAlign: TextAlign.right,
                style: const TextStyle(color: Brand.muted),
              ),
            ),
          ]),
        ),
    ]);
  }
}

class _RankedBars extends StatelessWidget {
  const _RankedBars({required this.stats, required this.color, this.showQty = false});
  final List<NamedStat> stats;
  final Color color;
  final bool showQty;
  @override
  Widget build(BuildContext context) {
    if (stats.isEmpty) return const SizedBox.shrink();
    final max = stats.map((e) => e.paise).reduce(math.max);
    return Column(children: [
      for (final (i, st) in stats.indexed)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              SizedBox(width: 22, child: Text('${i + 1}', style: const TextStyle(color: Brand.muted, fontWeight: FontWeight.w700))),
              Expanded(child: Text(st.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
              if (showQty) Text('${st.qty} × ', style: const TextStyle(color: Brand.muted, fontSize: 12.5)),
              Text(rupees(st.paise, decimals: false), style: const TextStyle(fontWeight: FontWeight.w700)),
            ]),
            const SizedBox(height: 5),
            Padding(
              padding: const EdgeInsets.only(left: 22),
              child: LayoutBuilder(
                builder: (context, c) => Container(
                  height: 6,
                  width: math.max(4, c.maxWidth * st.paise / math.max(1, max)),
                  decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(4)),
                ),
              ),
            ),
          ]),
        ),
    ]);
  }
}

class _CategoryShare extends StatelessWidget {
  const _CategoryShare({required this.d});
  final SalesSummary d;
  @override
  Widget build(BuildContext context) {
    final app = context.app;
    return StreamBuilder<List<Category>>(
      stream: app.pos.watchCategories(),
      builder: (context, snap) {
        // colour follows the category (menu order), never its rank
        final order = [for (final c in snap.data ?? const <Category>[]) c.name];
        Color colorOf(NamedStat st) {
          final i = order.indexOf(st.name);
          return i < 0 ? Brand.muted : Brand.chart[i % Brand.chart.length];
        }

        final total = d.categories.fold<int>(0, (a, c) => a + c.paise);
        return Column(children: [
          for (final c in d.categories)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(children: [
                Container(width: 12, height: 12, decoration: BoxDecoration(color: colorOf(c), borderRadius: BorderRadius.circular(3))),
                const SizedBox(width: 10),
                Expanded(child: Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
                SizedBox(
                  width: 110,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: total == 0 ? 0 : c.paise / total,
                      minHeight: 6,
                      color: colorOf(c),
                      backgroundColor: const Color(0xFFF1EADF),
                    ),
                  ),
                ),
                SizedBox(
                  width: 48,
                  child: Text(total == 0 ? '—' : '${(c.paise * 100 / total).toStringAsFixed(0)}%',
                      textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w700)),
                ),
              ]),
            ),
        ]);
      },
    );
  }
}

class _StaffTable extends StatelessWidget {
  const _StaffTable({required this.d});
  final SalesSummary d;
  @override
  Widget build(BuildContext context) {
    final s = context.s;
    const head = TextStyle(color: Brand.muted, fontWeight: FontWeight.w700, fontSize: 12);
    return Column(children: [
      Row(children: [
        Expanded(flex: 3, child: Text(s.t('cashier').toUpperCase(), style: head)),
        Expanded(flex: 2, child: Text(s.t('bills_count').toUpperCase(), style: head, textAlign: TextAlign.right)),
        Expanded(flex: 3, child: Text(s.t('avg_bill').toUpperCase(), style: head, textAlign: TextAlign.right)),
        Expanded(flex: 3, child: Text(s.t('net_sales').toUpperCase(), style: head, textAlign: TextAlign.right)),
      ]),
      const SizedBox(height: 8),
      const Divider(),
      for (final st in d.staff)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(children: [
            Expanded(
              flex: 3,
              child: Row(children: [
                CircleAvatar(
                  radius: 14,
                  backgroundColor: Brand.saffronSoft,
                  child: Text(userInitials(st.name), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Brand.maroon)),
                ),
                const SizedBox(width: 10),
                Text(st.name, style: const TextStyle(fontWeight: FontWeight.w700)),
              ]),
            ),
            Expanded(flex: 2, child: Text('${st.count}', textAlign: TextAlign.right)),
            Expanded(flex: 3, child: Text(rupees(st.count == 0 ? 0 : st.paise ~/ st.count, decimals: false), textAlign: TextAlign.right)),
            Expanded(
                flex: 3,
                child: Text(rupees(st.paise, decimals: false), textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w800))),
          ]),
        ),
    ]);
  }
}
