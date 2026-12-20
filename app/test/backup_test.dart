@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:finny/data/database.dart';
import 'package:finny/data/cash_repository.dart';
import 'package:finny/data/models.dart';
import 'package:finny/data/repository.dart';
import 'package:finny/services/backup_service.dart';
import 'package:finny/services/ai_client.dart';
import 'package:finny/services/settings_store.dart';
import 'package:finny/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  final now = DateTime(2026, 12, 19, 12);
  late Database db;
  late Directory temp;
  late AppState state;
  late BackupService service;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('finny-backup-test-');
    db = await FinnyDatabase.open(databaseFactoryFfi, inMemoryDatabasePath);
    state = AppState(
      repo: Repository(db),
      clock: () => now,
      settingsStore: MemorySettingsStore(
        const AppSettings(startDay: 8, rollover: true, activeAiId: 'legacy',
          aiProfiles: [AiConfig(baseUrl: 'excluded-endpoint', model: '', apiKey: 'excluded-key')]),
      ),
    );
    await state.init();
    service = BackupService(state, previous: File('${temp.path}/previous.json'));
    await state.save(
      TxnDraft(
        amount: 1234,
        note: '午饭',
        categoryId: state.categories.first.id,
        time: now,
        classSource: ClassSource.manual,
      ),
    );
    await state.setBudget(30000);
    final date = DateTime(2027).millisecondsSinceEpoch;
    await db.insert('subscriptions', {
      'sync_id': 'test:membership',
      'name': '会员',
      'amount_cents': 600,
      'start_date': date,
      'next_due': date,
      'created_at': date,
    });
  });

  tearDown(() async {
    state.dispose();
    await db.close();
    await temp.delete(recursive: true);
  });

  test('收支记录随本地备份恢复，旧备份没有账户表时仍可打开', () async {
    final cash = CashRepository(db);
    await cash.add(kind: 'income', account: '微信', amount: 4567, time: now);
    final bytes = await service.export();
    final old = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    old.remove('cash_movements');
    await service.restore(await service.preview(utf8.encode(jsonEncode(old))));
    expect((await cash.read(state.currentPeriod)).totals.income, 0);
    await service.restore(await service.preview(bytes));
    expect((await cash.read(state.currentPeriod)).totals.income, 4567);
  });

  test('恢复账本和预算偏好，保留本机 AI 配置及覆盖前账本', () async {
    final last = state.currentPeriod.previous;
    await state.setPastBudgets(last, last, 12500, onlyMissing: false);
    final bytes = await service.export();
    expect(utf8.decode(bytes), isNot(contains('excluded-')));
    final preview = await service.preview(bytes);
    expect(preview.count, 1);
    expect(preview.first, now);
    expect(preview.last, now);
    expect(preview.subscriptions, 1);
    await state.updateSettings(const AppSettings(activeAiId: 'legacy',
          aiProfiles: [AiConfig(baseUrl: 'local-endpoint', model: '', apiKey: 'local')]));
    await state.deleteTxn(state.txns.single.id);
    await db.delete('learned');
    await db.delete('subscriptions');
    await db.delete('budget_changes');
    await db.update('categories', {'name': '已修改'}, where: 'id = ?', whereArgs: [state.categories.first.id]);

    await service.restore(preview);
    expect(state.settings.activeAi!.apiKey, 'local');
    expect(state.settings.activeAi!.baseUrl, 'local-endpoint');
    expect(state.settings.startDay, 8);
    expect(state.settings.rollover, isTrue);
    expect(state.txns.single.amount, 1234);
    expect(state.learned.single.key, '午饭');
    expect(state.categories.first.name, '餐饮');
    expect(state.subscriptions.single.name, '会员');
    expect(state.baseBudget, 30000);
    expect(await state.repo.budgetFor(last.key), 12500);
    expect(state.status!.budget, 42500);

    final previous = await service.preview(await service.previous.readAsBytes());
    expect(previous.count, 0);
    await service.restore(previous);
    expect(state.settings.startDay, 1);
    expect(state.categories.first.name, '已修改');
    expect(state.txns, isEmpty);
  });

  test('旧备份重复恢复时分类、账单和订阅的标识稳定', () async {
    final old = jsonDecode(utf8.decode(await service.export()));
    old['format'] = 'finny-1';
    for (final table in ['categories', 'transactions', 'subscriptions']) {
      for (final row in old[table]) {
        row.remove('sync_id');
        row.remove('import_batch');
        row.remove('import_modified');
      }
    }
    old['categories'].add({...old['categories'].first as Map, 'id': 20, 'name': '手工'});
    final bytes = utf8.encode(jsonEncode(old));
    await service.restore(await service.preview(bytes));
    final current = jsonDecode(utf8.decode(await service.export()));
    expect(current['format'], 'finny-2');
    final categories = current['categories'] as List;
    expect(categories.first['sync_id'], 'seed:1');
    expect(categories.singleWhere((c) => c['is_fallback'] == 1)['sync_id'], 'seed:fallback');
    expect(categories.singleWhere((c) => c['id'] == 20)['sync_id'], startsWith('legacy:'));
    expect(current['transactions'].single['sync_id'], startsWith('legacy:'));
    expect(current['transactions'].single['import_batch'], '');
    expect(current['transactions'].single['import_modified'], 0);
    expect(current['subscriptions'].single['sync_id'], startsWith('legacy:'));
    await service.restore(await service.preview(bytes));
    expect(jsonDecode(utf8.decode(await service.export())), current);
  });

  test('新备份拒绝空白和重复标识，以及无效的导入字段', () async {
    final doc = jsonDecode(utf8.decode(await service.export()));
    final row = doc['transactions'].single;
    for (final (key, value) in [
      ('sync_id', ''),
      ('sync_id', 'a b'),
      ('import_batch', ' '),
      ('import_modified', 2),
      ('import_modified', '0'),
    ]) {
      final original = row[key];
      row[key] = value;
      await expectLater(service.preview(utf8.encode(jsonEncode(doc))), throwsFormatException);
      row[key] = original;
    }
    doc['categories'][1]['sync_id'] = doc['categories'][0]['sync_id'];
    await expectLater(service.preview(utf8.encode(jsonEncode(doc))), throwsFormatException);
    expect(state.txns.single.amount, 1234);
  });

  test('导入和替换各自保留独立快照，导入字段随账单恢复', () async {
    await db.update('transactions', {'import_batch': 'batch-1', 'import_modified': 1});
    await service.saveBeforeImport();
    final saved = await service.beforeImport.readAsBytes();
    expect(utf8.decode(saved), isNot(contains('excluded-')));
    expect(await service.previous.exists(), isFalse);
    await state.deleteTxn(state.txns.single.id);
    await service.restore(await service.preview(saved));
    final row = (await db.query('transactions')).single;
    expect(row['import_batch'], 'batch-1');
    expect(row['import_modified'], 1);
    expect((await service.preview(await service.previous.readAsBytes())).count, 0);
    expect(await service.beforeImport.readAsBytes(), saved);
  });

  test('拒绝无效订阅周期和不完整的备份', () async {
    final doc = jsonDecode(utf8.decode(await service.export()));
    final row = doc['subscriptions'][0];
    for (final (key, value) in [
      ('cycle_every', 0),
      ('cycle_every', 10000),
      ('name', '  '),
      ('currency', 'BAD'),
      ('next_due', 9223372036854775807),
      ('start_date', -9223372036854775808),
    ]) {
      final original = row[key];
      row[key] = value;
      await expectLater(service.preview(utf8.encode(jsonEncode(doc))), throwsFormatException);
      row[key] = original;
    }
    doc.remove('learned');
    await expectLater(service.preview(utf8.encode(jsonEncode(doc))), throwsFormatException);
    expect(state.txns.single.amount, 1234);
  });

  test('替换前的快照保存失败则回滚数据库', () async {
    final preview = await service.preview(await service.export());
    await state.deleteTxn(state.txns.single.id);
    final broken = BackupService(state, previous: File('${temp.path}/missing/before.json'));
    await expectLater(broken.restore(preview), throwsA(isA<FileSystemException>()));
    expect(await db.query('transactions'), isEmpty);
    expect(state.settings.startDay, 8);
  });
}
