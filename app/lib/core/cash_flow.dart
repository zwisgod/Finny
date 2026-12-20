import 'period.dart';

enum FlowKind { expense, income, transfer, refund, unknown }

enum CaptureSource { notification, paymentPage, bank, history }

enum PaymentState { settled, pending, failed }

/// 交易号必须来自同一编号体系。退款使用独立退款号，原单号另存。
typedef PaymentKey = ({String platform, String account, String id});

/// 上游只传交易字段，不传完整通知、聊天内容或付款凭据。
class PaymentEvent {
  PaymentEvent({
    required this.platform,
    required this.account,
    required this.source,
    required this.time,
    required this.cents,
    required this.kind,
    required this.state,
    this.id,
    this.captureId,
    this.originalId,
  }) {
    if (platform.trim().isEmpty ||
        account.trim().isEmpty ||
        cents <= 0 ||
        captureId?.trim().isEmpty == true ||
        id?.trim().isEmpty == true ||
        originalId?.trim().isEmpty == true) {
      throw ArgumentError('需要平台、账户和正数金额，缺失的编号请使用 null');
    }
  }
  final String platform, account;
  final String? id, originalId;

  /// 单次采集事件的稳定标识，仅用于重试去重。不能用可复用的通知栏槽位号。
  final String? captureId;
  final CaptureSource source;
  final DateTime time;
  final int cents;
  final FlowKind kind;
  final PaymentState state;

  PaymentKey? get key =>
      id == null ? null : (platform: platform, account: account, id: id!);
  PaymentKey? get original => originalId == null
      ? null
      : (platform: platform, account: account, id: originalId!);
}

class CashTotals {
  const CashTotals(this.income, this.expenses, this.refunds);
  final int income, expenses, refunds;
  int get netExpenses => expenses - refunds;
  int get balance => income - netExpenses;
}

typedef ReviewItem = ({PaymentEvent event, String reason});

class CashLedger {
  CashLedger._(
    List<PaymentEvent> entries,
    List<ReviewItem> review,
    this.merged,
    this.unsettled,
  ) : entries = List.unmodifiable(entries),
      review = List.unmodifiable(review);
  final List<PaymentEvent> entries;
  final List<ReviewItem> review;
  final int merged, unsettled;

  /// 回放含原单的完整历史，再按周期汇总。采集顺序不影响部分退款的处理。
  factory CashLedger.replay(Iterable<PaymentEvent> events) {
    final groups = <PaymentKey, List<PaymentEvent>>{};
    final seen =
        <
          (String, String, CaptureSource, String, int, int, FlowKind, String?)
        >{};
    final review = <ReviewItem>[];
    var merged = 0, unsettled = 0;
    for (final e in events) {
      if (e.state != PaymentState.settled) {
        unsettled++;
      } else if (e.key == null) {
        if (e.captureId != null &&
            !seen.add((
              e.platform,
              e.account,
              e.source,
              e.captureId!,
              e.time.microsecondsSinceEpoch,
              e.cents,
              e.kind,
              e.originalId,
            ))) {
          merged++;
          continue;
        }
        review.add((event: e, reason: '缺少交易号，不能仅按金额和时间合并'));
      } else {
        (groups[e.key!] ??= []).add(e);
      }
    }
    int compare(PaymentEvent a, PaymentEvent b) {
      final byTime = a.time.compareTo(b.time);
      if (byTime != 0) return byTime;
      return a.id!.compareTo(b.id!);
    }

    final unique = <PaymentEvent>[];
    for (final group in groups.values) {
      group.sort(compare);
      final first = group.first;
      if (group.any(
        (e) =>
            e.cents != first.cents ||
            e.kind != first.kind ||
            e.originalId != first.originalId,
      )) {
        for (final e in group) {
          review.add((event: e, reason: '同一交易号的金额、类型或原单不一致'));
        }
        continue;
      }
      merged += group.length - 1;
      if (first.kind == FlowKind.unknown) {
        review.add((event: first, reason: '收支方向未确认'));
      } else {
        unique.add(first);
      }
    }
    unique.sort(compare);
    final entries = <PaymentEvent>[];
    final purchases = {
      for (final e in unique)
        if (e.kind == FlowKind.expense) e.key!: e,
    };
    final remaining = purchases.map((key, order) => MapEntry(key, order.cents));
    for (final e in unique) {
      if (e.kind == FlowKind.refund) {
        final order = purchases[e.original];
        if (order == null || order.time.isAfter(e.time)) {
          review.add((event: e, reason: '找不到退款时已付款的原单'));
          continue;
        }
        final available = remaining[order.key]!;
        if (e.cents > available) {
          review.add((event: e, reason: '累计退款超过原单金额'));
          continue;
        }
        remaining[order.key!] = available - e.cents;
      }
      entries.add(e);
    }
    return CashLedger._(entries, review, merged, unsettled);
  }

  /// 以资金实际发生日为准。跨月退款冲减到账月支出，内部转账不影响结余。
  CashTotals totals(Period period) {
    var income = 0, expenses = 0, refunds = 0;
    for (final e in entries) {
      if (e.time.isBefore(period.start) || !e.time.isBefore(period.end)) {
        continue;
      }
      switch (e.kind) {
        case FlowKind.income:
          income += e.cents;
        case FlowKind.expense:
          expenses += e.cents;
        case FlowKind.refund:
          refunds += e.cents;
        case FlowKind.transfer:
        case FlowKind.unknown:
          break;
      }
    }
    return CashTotals(income, expenses, refunds);
  }
}
