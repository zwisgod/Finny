import 'package:finny/core/period.dart';
import 'package:finny/data/database.dart';
import 'package:finny/data/cash_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'dart:io';

void main() {
  sqfliteFfiInit();
  final now = DateTime(2026, 12, 15);
  final month = Period.containing(now, 1);
  late Database db;
  late CashRepository repo;
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('finny-test');
    db = await FinnyDatabase.open(databaseFactoryFfi, '${dir.path}/test.db');
    repo = CashRepository(db);
    await db.insert('transactions', {
      'category_id': 1,
      'amount': 3500,
      'sync_id': 'lunch',
      'created_at': 1,
      'occurred_at': now.millisecondsSinceEpoch,
    });
  });
  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });
  test('v3 账本升级保留支出', () async {
    final path = db.path;
    await db.execute('DROP TABLE cash_movements');
    await db.setVersion(3);
    await db.close();
    db = await FinnyDatabase.open(databaseFactoryFfi, path);
    final result = await CashRepository(db).read(month);
    expect(result.balances[unassigned], -3500);
    expect(result.totals.expenses, 3500);
  });
  test('余额、收入、转账、重新归属、跨月退款', () async {
    await repo.add(kind: 'opening', account: '银行', amount: 10000, time: now);
    await repo.add(kind: 'income', account: '银行', amount: 5000, time: now);
    await repo.add(kind: 'transfer', account: '银行', target: '微信', amount: 4000, time: now);
    for (final name in ['银行', '微信']) {
      await repo.add(kind: 'assign', account: name, amount: 0, time: now, original: 'lunch');
    }
    await repo.add(kind: 'refund', account: '微信', amount: 500, time: month.end, original: 'lunch');
    final r = await repo.read(month);
    expect(r.balances, {'银行': 11000, '微信': 500});
    expect(r.totals.balance, 1500);
    final after = await repo.read(month.next);
    expect(after.totals.balance, 500);
    expect(after.balances['微信'], 1000);
    await repo.remove(after.rows.single['id'] as int);
    expect((await repo.read(month.next)).totals.balance, 0);
  });
  test('拒绝重复期初、同账户转账及超额退款', () async {
    Future<void> opening() => repo.add(kind: 'opening', account: '微信', amount: 20, time: now);
    await opening();
    await expectLater(opening(), throwsFormatException);
    await expectLater(
      repo.add(kind: 'transfer', account: '微信', target: '微信', amount: 1, time: now),
      throwsFormatException,
    );
    Future<void> refund() =>
        repo.add(kind: 'refund', account: '微信', amount: 2000, time: now, original: 'lunch');
    await refund();
    await expectLater(refund(), throwsFormatException);
    await db.delete('transactions');
    final r = await repo.read(month);
    expect(r.review.length, 1);
    expect(r.totals.balance, 0);
    expect(r.balances['微信'], 20);
  });
}
