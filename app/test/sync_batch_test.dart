import 'package:flutter_test/flutter_test.dart';
import 'package:marwar_pos/data/db.dart';
import 'package:marwar_pos/services/sync_service.dart';

OutboxEntry e(String entity, int i) => OutboxEntry(
    id: '$i', entity: entity, entityId: '$i', op: 'insert', payloadJson: '{}', createdAt: DateTime.utc(2026), attempts: 0);

void main() {
  test('batch never splits a bill from its lines', () {
    final list = [e('orders', 0), e('kots', 1), e('bills', 2), e('bill_lines', 3), e('bill_lines', 4), e('payments', 5)];
    expect(pushBatchOf(list, 3).map((x) => x.id), ['0', '1', '2', '3', '4']);
    expect(pushBatchOf(list, 2).map((x) => x.id), ['0', '1']); // bill would be last → held back
    expect(pushBatchOf(list, 3).length, 5);
    expect(pushBatchOf(list, 10).length, 6);
  });
}
