@TestOn('vm')
library;

import 'dart:convert';

import 'package:finny/data/database.dart';
import 'package:finny/data/cash_repository.dart';
import 'package:finny/data/repository.dart';
import 'package:finny/services/backup_service.dart';
import 'package:finny/services/settings_store.dart';
import 'package:finny/services/sync_projection.dart';
import 'package:finny/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  late Database db;
  late AppState state;
  late BackupService backup;
  late Map<String, dynamic> doc;
  late Map<String, Map<String, dynamic>> records;

  setUp(() async {
    db = await FinnyDatabase.open(databaseFactoryFfi, inMemoryDatabasePath);
    state = AppState(repo: Repository(db), settingsStore: MemorySettingsStore());
    await state.init();
    final time = DateTime(2026, 12, 10).millisecondsSinceEpoch;
    final category = state.categories.first.id;
    await db.insert('transactions', {
      'id': 57,
      'amount': 1500,
      'category_id': category,
      'occurred_at': time,
      'created_at': time + 1,
      'note': '咖啡',
      'origin': 'imported',
      'sync_id': 'csv:example:2',
      'import_batch': 'local-only',
    });
    await db.insert('subscriptions', {
      'name': '牛奶',
      'amount_cents': 1500,
      'category_id': category,
      'start_date': time,
      'next_due': time,
      'created_at': time,
      'sync_id': 'sub1',
    });
    await state.repo.learn('只在本机', category);
    await state.repo.learn('另一条', state.categories.last.id);
    await state.repo.setBudget('2026-12', 200000);
    backup = BackupService(state);
    doc = jsonDecode(utf8.decode(await backup.export()));
    records = projectLedger(doc);
  });

  tearDown(() async {
    state.dispose();
    await db.close();
  });

  test('本机账户不上传，合并远端账单后仍保留', () async {
    await CashRepository(db).add(kind: 'income', account: '私人账户', amount: 1500, time: DateTime(2026, 12, 1));
    final local = jsonDecode(utf8.decode(await backup.export())) as Map<String, dynamic>;
    expect(projectLedger(local), records);
    expect(materializeLedger(local, records)['cash_movements'], local['cash_movements']);
  });

  test('真实备份双向转换保持顺序、关联与本机字段，预置记录能识别改动', () async {
    expect(records['t:csv:example:2']!['category_id'], 'seed:1');
    expect(records['s:sub1']!['category_id'], 'seed:1');
    expect(records['b:2026-12'], {'period_key': '2026-12', 'amount': 200000});
    expect(
      records.keys.where((k) => isPresetRecord(k, records[k]!)),
      hasLength(defaultCategories.length + 1),
    );
    expect(isPresetRecord('c:seed:1', {...records['c:seed:1']!, 'name': '改名'}), isFalse);
    expect(isPresetRecord('p:budget', {...records['p:budget']!, 'startDay': 2}), isFalse);
    final same = materializeLedger(doc, Map.fromEntries(records.entries.toList().reversed));
    expect(jsonEncode(same), jsonEncode(doc));
    expect((await backup.preview(utf8.encode(jsonEncode(same)))).count, 1);
  });

  test('同步仅包含业务字段和预算偏好，剔除本地密钥、学习历史和批次', () {
    doc['budget']['aiKey'] = 'private';
    doc['transactions'].single['unknown'] = 'private';
    final data = projectLedger(doc);
    final text = jsonEncode(data);
    expect(text, isNot(contains('private')));
    expect(text, isNot(contains('只在本机')));
    expect(text, isNot(contains('local-only')));
    for (final value in data.values) {
      expect(
        value.keys.toSet().intersection({'created_at', 'id', 'sync_id', 'import_batch', 'import_modified'}),
        isEmpty,
      );
    }
  });

  test('新增记录重建本机外键，保留嵌套标识，远端编辑让已导入行免于撤销', () async {
    records['c:new'] = {...records['c:seed:1']!, 'name': '甜点'};
    records['t:charge:sub1:2026-12'] = {...records['t:csv:example:2']!, 'category_id': 'new'};
    records['s:sub1']!['category_id'] = 'new';
    records['t:csv:example:2']!['note'] = '已编辑';
    final merged = materializeLedger(doc, records);
    final existing = merged['transactions'].first;
    final added = merged['transactions'].last;
    expect(existing['id'], 57);
    expect(existing['created_at'], doc['transactions'].first['created_at']);
    expect(existing['import_batch'], 'local-only');
    expect(existing['import_modified'], 1);
    expect(added['id'], greaterThan(57));
    expect(added['import_batch'], '');
    expect(added['category_id'], merged['categories'].last['id']);
    expect(merged['subscriptions'].single['category_id'], added['category_id']);
    expect(projectLedger(merged), records);
    expect((await backup.preview(utf8.encode(jsonEncode(merged)))).count, 2);
    expect(doc['transactions'].single['note'], '咖啡');
  });

  test('删除分类后交易归其他，订阅置空，只移除悬空学习历史', () async {
    records.remove('c:seed:1');
    final merged = materializeLedger(doc, records);
    expect(merged['transactions'].single['category_id'], state.categories.last.id);
    expect(merged['transactions'].single['import_modified'], 1);
    expect(merged['subscriptions'].single['category_id'], isNull);
    expect(merged['learned'].single['category_id'], state.categories.last.id);
    expect((await backup.preview(utf8.encode(jsonEncode(merged)))).count, 1);
  });

  test('重名分类稳定消歧且避开已存在的后缀，不依赖合并遍历顺序', () {
    records['c:second'] = {...records['c:seed:1']!, 'name': '周末'};
    records['c:first'] = {...records['c:seed:1']!, 'name': '周末'};
    records['c:third'] = {...records['c:seed:1']!, 'name': '周末（2）'};
    final one = projectLedger(materializeLedger(doc, records));
    final two = projectLedger(materializeLedger(doc, Map.fromEntries(records.entries.toList().reversed)));
    expect(one, two);
    expect(one['c:first']!['name'], '周末');
    expect(one['c:second']!['name'], '周末（3）');
    expect(one['c:third']!['name'], '周末（2）');
  });

  test('拒绝非法列、标识、错误类型或删除预算偏好和兜底分类', () {
    for (final invalid in [
      {...records}..remove('p:budget'),
      {...records}..remove('c:seed:fallback'),
      {...records, 'c:bad id': records['c:seed:1']!},
      {
        ...records,
        's:sub1': {...records['s:sub1']!, 'category_id': 3},
      },
      {
        ...records,
        't:csv:example:2': {...records['t:csv:example:2']!, 'id': 5},
      },
      {
        ...records,
        'p:budget': {...records['p:budget']!, 'aiKey': 'private'},
      },
      {...records, 'b:2026-11': records['b:2026-12']!},
      {...records, 'c:second': records['c:seed:fallback']!},
    ]) {
      expect(() => materializeLedger(doc, invalid), throwsFormatException);
    }
    doc['transactions'].single['category_id'] = -10;
    expect(() => projectLedger(doc), throwsFormatException);
  });
}
