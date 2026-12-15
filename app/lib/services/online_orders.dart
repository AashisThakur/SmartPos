/// Orders from Zomato, Swiggy and WhatsApp, as the server lists them.
/// They live on the server until a counter accepts one; accepting turns it
/// into an ordinary takeaway order on that counter.
class OnlineItem {
  OnlineItem({required this.itemId, required this.name, required this.qty, required this.unitPricePaise, this.note = ''});
  final String itemId;
  final String name;
  final int qty;
  final int unitPricePaise;
  final String note;

  factory OnlineItem.fromJson(Map<String, dynamic> j) => OnlineItem(
        itemId: j['item_id'] as String,
        name: j['name'] as String,
        qty: (j['qty'] as num).toInt(),
        unitPricePaise: (j['unit_price_paise'] as num).toInt(),
        note: (j['note'] as String?) ?? '',
      );
}

class OnlineEvent {
  OnlineEvent(this.at, this.status, this.note);
  final DateTime at;
  final String status;
  final String note;
}

class OnlineOrder {
  OnlineOrder({
    required this.id,
    required this.channel,
    required this.externalId,
    required this.customerName,
    required this.customerPhone,
    required this.address,
    required this.fulfilment,
    required this.items,
    required this.note,
    required this.subtotalPaise,
    required this.totalPaise,
    required this.paidOnline,
    required this.status,
    required this.rejectReason,
    required this.orderId,
    required this.createdAt,
    required this.timeline,
  });

  final String id;
  /// zomato | swiggy | whatsapp
  final String channel;
  final String externalId;
  final String customerName;
  final String customerPhone;
  final String address;
  /// delivery | pickup
  final String fulfilment;
  final List<OnlineItem> items;
  final String note;
  final int subtotalPaise;
  final int totalPaise;
  final bool paidOnline;
  /// new | accepted | ready | picked_up | rejected | cancelled
  final String status;
  final String? rejectReason;
  /// The takeaway order created when a counter accepted it.
  final String? orderId;
  final DateTime createdAt;
  final List<OnlineEvent> timeline;

  bool get isNew => status == 'new';
  bool get isActive => status == 'new' || status == 'accepted' || status == 'ready';
  String get channelName => switch (channel) { 'zomato' => 'Zomato', 'swiggy' => 'Swiggy', _ => 'WhatsApp' };

  /// "ZOMATO ZO-482113" on the KOT and the order.
  String get label => '${channelName.toUpperCase()} $externalId';

  factory OnlineOrder.fromJson(Map<String, dynamic> j) => OnlineOrder(
        id: j['id'] as String,
        channel: j['channel'] as String,
        externalId: j['external_id'] as String,
        customerName: (j['customer_name'] as String?) ?? '',
        customerPhone: (j['customer_phone'] as String?) ?? '',
        address: (j['address'] as String?) ?? '',
        fulfilment: (j['fulfilment'] as String?) ?? 'delivery',
        items: [for (final i in (j['items'] as List? ?? const [])) OnlineItem.fromJson(i as Map<String, dynamic>)],
        note: (j['note'] as String?) ?? '',
        subtotalPaise: (j['subtotal_paise'] as num).toInt(),
        totalPaise: (j['total_paise'] as num).toInt(),
        paidOnline: j['paid_online'] == true,
        status: j['status'] as String,
        rejectReason: j['reject_reason'] as String?,
        orderId: j['order_id'] as String?,
        createdAt: DateTime.parse(j['created_at'] as String),
        timeline: [
          for (final e in (j['timeline'] as List? ?? const []))
            OnlineEvent(DateTime.parse((e as Map)['at'] as String), e['status'] as String, (e['note'] as String?) ?? ''),
        ],
      );
}
