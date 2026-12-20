import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/budget_calc.dart';
import '../data/database.dart';
import '../data/cash_repository.dart';
import '../data/subscription_model.dart';
import '../state/app_state.dart';
import 'settings_store.dart';

// 导入时严格使用本机表名和列定义，备份中的字段不能作为任意 SQL 标识符。
const _tables = ['categories', 'transactions', 'learned', 'budget_changes', 'subscriptions', 'cash_movements'];
const _format = 'finny-2';
const _syncTables = {'categories', 'transactions', 'subscriptions'};
final _invalidIdChar = RegExp(r'[\s\x00-\x1f\x7f]');
const _timestamps = {'created_at', 'updated_at', 'occurred_at', 'start_date', 'next_due'};
typedef _Row = Map<String, Object?>;

class LedgerBackup {
  LedgerBackup._(this._data, this._budget, this.first, this.last);
  final Map<String, List<_Row>> _data;
  final AppSettings _budget;
  final DateTime? first;
  final DateTime? last;
  int get count => _data['transactions']!.length;
  int get movements => _data['cash_movements']!.length;
  int get subscriptions => _data['subscriptions']!.length;
}

class BackupService {
  BackupService(this.state, {File? previous})
    : previous = previous ?? File(p.join(p.dirname(state.repo.db.path), 'finny-before-restore.json'));

  final AppState state;
  final File previous;
  File get beforeImport => File(p.join(previous.parent.path, 'finny-before-import.json'));
  File get beforeSync => File(p.join(previous.parent.path, 'finny-before-sync.json'));
  Database get _db => state.repo.db;

  Future<Uint8List> export() => _db.transaction(_snapshot);

  Future<void> saveBeforeImport() async => _writeSnapshot(beforeImport, await export());

  Future<void> _writeSnapshot(File target, Uint8List bytes) async {
    final pending = File('${target.path}.tmp');
    await pending.writeAsBytes(bytes, flush: true);
    await pending.rename(target.path);
  }

  Future<Uint8List> _snapshot(Transaction txn) async {
    final s = state.settings;
    final content = {
      'format': _format,
      'budget': {
        'startDay': s.startDay,
        'rollover': s.rollover,
        'alertAt80': s.alertAt80,
        'alertDailyOver': s.alertDailyOver,
      },
      for (final table in _tables) table: await txn.query(table),
    };
    return utf8.encode(jsonEncode(content));
  }

  Future<LedgerBackup> preview(List<int> bytes) async {
    const invalid = FormatException('备份格式不正确或数据不完整');
    final doc = jsonDecode(utf8.decode(bytes));
    if (doc is! _Row || !const {'finny-1', _format}.contains(doc['format'])) throw invalid;
    final legacyHash = doc['format'] == 'finny-1' ? sha256.convert(bytes).toString() : null;
    final s = doc['budget'];
    if (s is! _Row ||
        s['startDay'] is! int ||
        (s['startDay'] as int) < 1 ||
        (s['startDay'] as int) > 28 ||
        s['rollover'] is! bool ||
        s['alertAt80'] is! bool ||
        s['alertDailyOver'] is! bool) {
      throw invalid;
    }
    final budget = AppSettings(
      startDay: s['startDay'] as int,
      rollover: s['rollover'] as bool,
      alertAt80: s['alertAt80'] as bool,
      alertDailyOver: s['alertDailyOver'] as bool,
    );
    final data = <String, List<_Row>>{};
    final categoryIds = <int>{};
    // 最长年付周期为 9999 年，下一期可能晚于 9999 年。
    final minDate = DateTime(1).millisecondsSinceEpoch;
    final maxDate = DateTime(10000).millisecondsSinceEpoch;
    final maxDue = DateTime(20000).millisecondsSinceEpoch;
    DateTime? first, last;
    for (final table in _tables) {
      final rows = table == 'cash_movements' && !doc.containsKey(table) ? [] : doc[table];
      if (rows is! List) throw invalid;
      final columns = await _db.rawQuery('PRAGMA table_info($table)');
      final keys = <Object?>{};
      final syncIds = <String>{};
      for (final row in rows) {
        if (row is! _Row) throw invalid;
        if (legacyHash != null && _syncTables.contains(table)) {
          if (row.containsKey('sync_id') ||
              row.containsKey('import_batch') ||
              row.containsKey('import_modified')) {
            throw invalid;
          }
          final id = row['id'];
          if (id is! int) throw invalid;
          // 旧版无全局标识。同一文件在不同设备恢复时应得到相同的标识。
          row['sync_id'] = switch (table) {
            'categories' when row['is_fallback'] == 1 => 'seed:fallback',
            'categories' when id >= 1 && id <= defaultCategories.length => 'seed:$id',
            _ => 'legacy:$legacyHash:$table:$id',
          };
          if (table == 'transactions') {
            row['import_batch'] = '';
            row['import_modified'] = 0;
          }
        }
        if (row.length != columns.length) throw invalid;
        for (final col in columns) {
          final name = col['name'] as String;
          if (!row.containsKey(name)) throw invalid;
          final v = row[name];
          if (col['pk'] == 1 && !keys.add(v)) throw invalid;
          if (v == null && table == 'subscriptions' && name == 'category_id') continue;
          if (col['type'] == 'INTEGER' ? v is! int : v is! String) throw invalid;
          if (name == 'sync_id') {
            final id = v as String;
            if (id.isEmpty || _invalidIdChar.hasMatch(id) || !syncIds.add(id)) throw invalid;
          }
          if (_timestamps.contains(name)) {
            final ts = v as int;
            if (ts < minDate || ts >= (name == 'next_due' ? maxDue : maxDate)) throw invalid;
          }
        }
        if (row['category_id'] != null && !categoryIds.contains(row['category_id'])) throw invalid;
        switch (table) {
          case 'cash_movements':
            if (!CashRepository.valid(row)) throw invalid;
          case 'categories':
            if ((row['name'] as String).trim().isEmpty) throw invalid;
            categoryIds.add(row['id'] as int);
          case 'transactions':
            if ((row['amount'] as int) <= 0) throw invalid;
            final batch = row['import_batch'] as String;
            final modified = row['import_modified'] as int;
            if (_invalidIdChar.hasMatch(batch) || (modified != 0 && modified != 1)) {
              throw invalid;
            }
            final t = DateTime.fromMillisecondsSinceEpoch(row['occurred_at'] as int);
            if (first == null || t.isBefore(first)) first = t;
            if (last == null || t.isAfter(last)) last = t;
          case 'budget_changes':
            if (!BudgetSchedule.isValidKey(row['period_key'] as String) || (row['amount'] as int) < 0) throw invalid;
          case 'subscriptions':
            final every = row['cycle_every'] as int;
            if (every < 1 ||
                every > 9999 ||
                (row['name'] as String).trim().isEmpty ||
                !const {'CNY', 'USD', 'EUR', 'JPY', 'GBP'}.contains(row['currency']) ||
                (row['amount_cents'] as int) <= 0 ||
                !CycleUnit.values.any((u) => u.name == row['cycle_unit']) ||
                !SubStatus.values.any((v) => v.name == row['status'])) {
              throw invalid;
            }
            final sub = Subscription.fromRow(row);
            if (!sub.followingDue.isAfter(sub.nextDue)) throw invalid;
        }
      }
      data[table] = rows.cast<_Row>();
    }
    if (data['categories']!.where((r) => r['is_fallback'] == 1).length != 1) throw invalid;
    return LedgerBackup._(data, budget, first, last);
  }

  Future<void> _replace(Transaction txn, LedgerBackup backup, {bool syncing = false}) async {
    final batch = txn.batch();
    for (final table in _tables.reversed) {
      if (syncing && table == 'cash_movements') continue;
      batch.delete(table);
    }
    for (final table in _tables) {
      if (syncing && table == 'cash_movements') continue;
      for (final row in backup._data[table]!) {
        batch.insert(table, row);
      }
    }
    await batch.commit(noResult: true);
  }

  /// 在本地事务内复核预览、写入合并结果及其版本基线。网络等待在事务外。
  Future<void> applySync(Uint8List expected, LedgerBackup? merged,
      Future<void> Function(Transaction) commitVersions) async {
    final old = state.settings;
    var touched = false;
    try {
      await _db.transaction((txn) async {
        if (!listEquals(expected, await _snapshot(txn))) {
          throw StateError('账本已变更');
        }
        await commitVersions(txn);
        if (merged == null) return;
        await _writeSnapshot(beforeSync, expected);
        await _replace(txn, merged, syncing: true);
        touched = true;
        await state.settingsStore.saveBudget(merged._budget);
      });
    } catch (_) {
      if (touched) await state.settingsStore.saveBudget(old);
      rethrow;
    }
    if (merged != null) await state.refreshAfterSync();
  }

  Future<void> restore(LedgerBackup backup) async {
    final old = state.settings;
    var preferencesTouched = false;
    try {
      await _db.transaction((txn) async {
        final bytes = await _snapshot(txn);
        await _replace(txn, backup);
        await txn.delete('sync_state');
        await txn.delete('skipped_charges');

        // 保留一份可直接恢复的旧账本，备份写不成功则回滚覆盖。
        await _writeSnapshot(previous, bytes);
        preferencesTouched = true;
        await state.settingsStore.saveBudget(backup._budget);
      });
    } catch (_) {
      if (preferencesTouched) await state.settingsStore.saveBudget(old);
      rethrow;
    }
    try {
      await state.init();
    } catch (_) {
      // 若新账本加载失败，恢复原始快照，避免给用户留下不能打开的账本。
      final rollback = await preview(await previous.readAsBytes());
      await _db.transaction((txn) => _replace(txn, rollback));
      await state.settingsStore.saveBudget(old);
      await state.init();
      rethrow;
    }
  }
}
