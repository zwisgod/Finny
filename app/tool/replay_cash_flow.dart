import '../lib/core/cash_flow.dart';
import '../lib/core/money.dart';
import '../lib/core/period.dart';

final month = Period.containing(DateTime(2026, 12, 15), 1);
PaymentEvent event(
  String? id,
  int cents, {
  FlowKind kind = FlowKind.expense,
  String? original,
  String? captureId,
  CaptureSource source = CaptureSource.notification,
  String account = '本人',
  PaymentState state = PaymentState.settled,
  String platform = '微信',
  DateTime? time,
}) => PaymentEvent(
  platform: platform,
  account: account,
  source: source,
  time: time ?? month.start,
  cents: cents,
  kind: kind,
  state: state,
  id: id,
  captureId: captureId,
  originalId: original,
);

void main() {
  var checks = 0;
  void check(String label, bool ok) {
    if (!ok) throw StateError(label);
    checks++;
    print('通过  $label');
  }

  final retries = CashLedger.replay([
    event(null, 1200, captureId: 'notice-1'),
    event(null, 1200, captureId: 'notice-1'),
    event(null, 1200, captureId: 'notice-2'),
    event(null, 1500, captureId: 'notice-1'),
  ]);
  check('无交易号时同条通知重试仅保留一次', retries.merged == 1 && retries.entries.isEmpty);
  check(
    '独立通知和金额变化的通知均保留待核实',
    retries.review.length == 3 && retries.review.last.event.cents == 1500,
  );
  final rows = [
    event(
      'salary',
      800000,
      kind: FlowKind.income,
      platform: '银行',
      source: CaptureSource.bank,
    ),
    event('lunch', 3500),
    event('lunch', 3500, source: CaptureSource.paymentPage),
    event('shop', 20000, platform: '支付宝'),
    event('withdraw', 100000, kind: FlowKind.transfer),
    event('r1', 6000, kind: FlowKind.refund, original: 'shop', platform: '支付宝'),
    event('r2', 4000, kind: FlowKind.refund, original: 'shop', platform: '支付宝'),
    event('cancel', 3000, state: PaymentState.failed),
    event('processing', 1000, state: PaymentState.pending),
  ];
  final ledger = CashLedger.replay(rows);
  final total = ledger.totals(month);
  check('同号跨来源只记一次', ledger.merged == 1 && total.expenses == 23500);
  check('未完成和失败的交易不入账', ledger.unsettled == 2 && ledger.entries.length == 6);
  check('提现不计收支', total.income == 800000 && total.balance == 786500);
  check('分两次部分退款', total.refunds == 10000 && total.netExpenses == 13500);
  check(
    '乱序重放与整批重复推送',
    CashLedger.replay([...rows.reversed, ...rows]).totals(month).balance ==
        total.balance,
  );
  final same = CashLedger.replay([
    event('a', 10),
    event('b', 10),
    event('a', 10, platform: '支付宝'),
    event('a', 10, account: '另一账户'),
  ]);
  check('同一秒同金额，不同订单、平台或账户分别保留', same.entries.length == 4);
  final conflict = CashLedger.replay([
    event('a', 10),
    event('a', 11),
    event(null, 12),
    event('u', 100, kind: FlowKind.unknown),
  ]);
  check(
    '同号冲突、无编号与未知类型暂存',
    conflict.entries.isEmpty && conflict.review.length == 4,
  );
  final refund = event('ref', 99, kind: FlowKind.refund, original: 'order');
  check('孤立退款不作为收入', CashLedger.replay([refund]).review.length == 1);
  final last = event(
    'order',
    100,
    time: month.start.subtract(const Duration(seconds: 1)),
  );
  final cross = CashLedger.replay([
    refund,
    last,
    event('next', 200, time: month.end),
  ]);
  check(
    '跨月退款冲减到账月，月底边界不重复',
    cross.totals(month).balance == 99 &&
        cross.totals(month.previous).expenses == 100,
  );
  check(
    '自定义预算起始日',
    cross.totals(Period.containing(month.start, 5)).netExpenses == 1,
  );
  final over = CashLedger.replay([
    last,
    refund,
    event('ref2', 2, kind: FlowKind.refund, original: 'order'),
  ]);
  check(
    '累计超额退款待核实',
    over.review.length == 1 && over.totals(month).refunds == 99,
  );
  check(
    '退款不能跨账户匹配',
    CashLedger.replay([
          refund,
          event('order', 100, account: '其他'),
        ]).review.length ==
        1,
  );
  check(
    '一分钱精度',
    CashLedger.replay([event('p', 1)]).totals(month).balance == -1,
  );
  print('\n$checks 项通过。模拟流水汇总（元）');
  print(
    '收入 ${formatYuan(total.income)}  支出 ${formatYuan(total.expenses)}  退款 ${formatYuan(total.refunds)}',
  );
  print(
    '净支出 ${formatYuan(total.netExpenses)}  结余 ${formatYuan(total.balance)}',
  );
}
