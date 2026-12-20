import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../core/cash_flow.dart';
import '../core/period.dart';

typedef CashRow = Map<String, Object?>;
const unassigned = '未分配';
const cashLabels = {'income': '收入', 'transfer': '转账', 'refund': '退款', 'opening': '期初余额', 'expense': '支出'};

class CashSnapshot {
  CashSnapshot(this.totals, this.balances, this.rows, this.review);
  final CashTotals totals;
  final Map<String, int> balances;
  final List<CashRow> rows;
  final List<CashRow> review;
}

class CashRepository {
  CashRepository(this.db);
  final Database db;
  static const table = 'cash_movements';
  static bool valid(CashRow row) {
    final kind = row['kind'];
    final account = row['account'] as String;
    final target = row['target'] as String;
    final original = row['original'] as String;
    final amount = row['amount'] as int;
    return (kind == 'assign' || (kind != 'expense' && cashLabels.containsKey(kind))) &&
        account.trim().isNotEmpty &&
        account == account.trim() &&
        (kind == 'assign' ? amount == 0 : amount > 0 && amount <= 99999999999999) &&
        (kind == 'transfer'
            ? target.trim().isNotEmpty && target == target.trim() && target != account
            : target.isEmpty) &&
        ((kind == 'assign' || kind == 'refund') ? original.isNotEmpty : original.isEmpty);
  }

  Future<void> add({
    required String kind,
    required String account,
    required int amount,
    required DateTime time,
    String target = '',
    String original = '',
    String note = '',
  }) async {
    final row = <String, Object?>{
      'kind': kind,
      'account': account.trim(),
      'amount': amount,
      'occurred_at': time.millisecondsSinceEpoch,
      'target': target.trim(),
      'original': original,
      'note': note.trim(),
    };
    if (!valid(row)) throw const FormatException('请核对金额和账户，转入转出账户不能相同');
    await db.transaction((tx) async {
      if (original.isNotEmpty) {
        final orders = await tx.query('transactions', where: 'sync_id=?', whereArgs: [original]);
        if (orders.isEmpty) throw const FormatException('原订单已删除');
        if (kind == 'assign') {
          await tx.delete(table, where: "kind='assign' AND original=?", whereArgs: [original]);
        } else {
          final refunded =
              (await tx.rawQuery(
                    "SELECT COALESCE(SUM(amount),0) AS total FROM cash_movements WHERE kind='refund' AND original=?",
                    [original],
                  )).single['total']
                  as int;
          if (time.millisecondsSinceEpoch < (orders.single['occurred_at'] as int) ||
              amount + refunded > (orders.single['amount'] as int)) {
            throw const FormatException('退款日期不能早于支出，累计退款不能超过原金额');
          }
        }
      }
      if (kind == 'opening' &&
          (await tx.query(
            table,
            where: "kind='opening' AND account=?",
            whereArgs: [account.trim()],
          )).isNotEmpty) {
        throw const FormatException('该账户已有期初余额，请先删除原记录');
      }
      await tx.insert(table, row);
    });
  }

  Future<void> remove(int id) async {
    await db.delete(table, where: 'id=?', whereArgs: [id]);
  }

  Future<CashSnapshot> read(Period period) => db.transaction((tx) async {
    final movements = await tx.query(table, orderBy: 'id');
    final assignments = {
      for (final m in movements)
        if (m['kind'] == 'assign') m['original']: m['account'],
    };
    final orders = await tx.query('transactions', columns: ['sync_id', 'note', 'amount', 'occurred_at']);
    final rows = <CashRow>[
      for (final r in orders) {...r, 'kind': 'expense', 'account': assignments[r['sync_id']] ?? unassigned},
      for (final m in movements)
        if (m['kind'] != 'assign') m,
    ];
    final events = <PaymentEvent>[];
    final byEvent = <PaymentEvent, CashRow>{};
    final accounts = <String, int>{};
    final visible = <CashRow>[];
    void credit(String name, int value) => accounts[name] = (accounts[name] ?? 0) + value;
    for (final r in rows) {
      final when = DateTime.fromMillisecondsSinceEpoch(r['occurred_at'] as int);
      if (!when.isBefore(period.end)) continue;
      final kind = r['kind'] as String;
      final value = r['amount'] as int;
      final account = r['account'] as String;
      if (kind == 'opening') {
        credit(account, value);
        if (period.contains(when)) visible.add(r);
        continue;
      }
      // 本地原单号全账本唯一。退款可以退到与付款不同的账户。
      final event = PaymentEvent(
        platform: 'local',
        account: 'ledger',
        source: CaptureSource.history,
        time: when,
        cents: value,
        kind: FlowKind.values.byName(kind),
        state: PaymentState.settled,
        id: kind == 'expense' ? 'tx:${r['sync_id']}' : 'cash:${r['id']}',
        originalId: kind == 'refund' ? 'tx:${r['original']}' : null,
      );
      byEvent[event] = r;
      events.add(event);
    }
    final ledger = CashLedger.replay(events);
    for (final e in ledger.entries) {
      final r = byEvent[e]!;
      if (period.contains(e.time)) visible.add(r);
      credit(
        r['account'] as String,
        e.kind == FlowKind.expense || e.kind == FlowKind.transfer ? -e.cents : e.cents,
      );
      if (e.kind == FlowKind.transfer) credit(r['target'] as String, e.cents);
    }
    visible.sort((a, b) => (b['occurred_at'] as int).compareTo(a['occurred_at'] as int));
    return CashSnapshot(ledger.totals(period), accounts, visible, [
      for (final item in ledger.review) {...byEvent[item.event]!, 'reason': item.reason},
    ]);
  });
}
