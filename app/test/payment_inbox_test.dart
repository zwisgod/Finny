import 'package:finny/core/period.dart';
import 'package:finny/data/cash_repository.dart';
import 'package:finny/data/database.dart';
import 'package:finny/services/payment_inbox.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late Database db;
  late PaymentInbox inbox;
  final now = DateTime(2026, 12, 20, 19);
  final period = Period.containing(now, 1);
  PaymentReceipt receipt(String id, {int offset = 0, String name = '地铁'}) => PaymentReceipt.parse(
    "payment:${id.padLeft(64, '0')}|${now.millisecondsSinceEpoch + offset}|微信|1234|$name",
  );
  setUp(() async {
    db = await FinnyDatabase.open(databaseFactoryFfi, inMemoryDatabasePath);
    inbox = PaymentInbox(db);
  });
  tearDown(() => db.close());
  test('提交成功但确认中断，恢复后只清理已入账通知，待核实记录不丢失', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final batch = [receipt('a'), receipt('b', offset: 1000)];
    final removed = <String>[];
    var interrupted = true;
    messenger.setMockMethodCallHandler(PaymentInbox.channel, (call) async {
      if (interrupted) throw PlatformException(code: 'disconnected');
      removed.add(call.arguments as String);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(PaymentInbox.channel, null));
    await expectLater(inbox.drain(batch), throwsA(isA<PlatformException>()));
    interrupted = false;
    expect(await PaymentInbox(db).drain(batch), 1);
    expect(removed, [batch.first.id]);
    expect((await db.query('transactions')).length, 1);
  });
  test('重复推送、提交后重启重放，只记一次', () async {
    final item = receipt('a');
    final results = await Future.wait([inbox.post(item), inbox.post(item)]);
    expect(results, containsAll([CaptureResult.saved, CaptureResult.repeated]));
    expect(await PaymentInbox(db).post(item), CaptureResult.repeated);
    final rows = await db.query('transactions');
    expect(rows.single['note'], '地铁');
    expect(rows.single['class_source'], 'keyword');
    expect(rows.single['origin'], 'notification');
    final cash = await CashRepository(db).read(period);
    expect(cash.totals.expenses, 1234);
    expect(cash.balances[unassigned], -1234);
  });
  test('两分钟同价交易等待核实，确认后能分别入账', () async {
    await inbox.post(receipt('a'));
    final next = receipt('b', offset: 120000);
    expect(await inbox.post(next), CaptureResult.review);
    expect((await db.query('transactions')).length, 1);
    expect(await inbox.post(next, confirmed: true), CaptureResult.saved);
    expect(await inbox.post(next, confirmed: true), CaptureResult.repeated);
    expect((await CashRepository(db).read(period)).totals.expenses, 2468);
  });
  test('手动记过的支出不重复计入，窗口外不吞单', () async {
    await db.insert('transactions', {
      'category_id': 1,
      'amount': 1234,
      'created_at': 1,
      'occurred_at': now.millisecondsSinceEpoch,
    });
    expect(await inbox.post(receipt('a')), CaptureResult.review);
    expect(await inbox.post(receipt('b', offset: 120001)), CaptureResult.saved);
  });
  test('历史优先于关键词，缺失商户不猜分类', () async {
    await db.insert('learned', {'key': '地铁', 'category_id': 1, 'updated_at': 1});
    await inbox.post(receipt('a'));
    await inbox.post(receipt('b', offset: 180000, name: ''));
    final rows = await db.query('transactions', orderBy: 'occurred_at');
    expect(rows.first['class_source'], 'history');
    expect(rows.first['category_id'], 1);
    expect(rows.last['class_source'], 'fallback');
    expect(rows.last['note'], '微信支付');
  });
  test('拒绝损坏记录', () {
    expect(() => PaymentReceipt.parse('broken'), throwsFormatException);
    expect(() => PaymentReceipt.parse("payment:${'a' * 64}|1|微信|-1|"), throwsFormatException);
  });
}
