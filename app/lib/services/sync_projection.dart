import '../core/budget_calc.dart';
import '../data/database.dart';
import 'settings_store.dart';

typedef _Row = Map<String, dynamic>;

const _tables = {'c': 'categories', 't': 'transactions', 's': 'subscriptions', 'b': 'budget_changes'};

// 显式列出允许离开设备的字段。本地表新增字段不会自动进入同步文件。
const _columns = <String, Map<String, Type>>{
  'c': {'name': String, 'icon': String, 'color': int, 'keywords': String, 'sort': int, 'is_fallback': int},
  't': {
    'amount': int,
    'note': String,
    'category_id': String,
    'occurred_at': int,
    'origin': String,
    'class_source': String,
  },
  's': {
    'name': String,
    'icon': String,
    'color': int,
    'amount_cents': int,
    'currency': String,
    'cycle_unit': String,
    'cycle_every': int,
    'start_date': int,
    'next_due': int,
    'category_id': String,
    'note': String,
    'status': String,
    'auto_record': int,
  },
  'b': {'period_key': String, 'amount': int},
  'p': {'startDay': int, 'rollover': bool, 'alertAt80': bool, 'alertDailyOver': bool},
};

const _invalid = FormatException('同步记录不完整或格式不正确');
final _badId = RegExp(r'[\s\x00-\x1f\x7f]');

String _id(dynamic value) {
  if (value is! String || value.isEmpty || _badId.hasMatch(value)) throw _invalid;
  return value;
}

List<_Row> _rows(_Row doc, String table) {
  final rows = doc[table];
  if (rows is! List || rows.any((e) => e is! _Row)) throw _invalid;
  return rows.cast<_Row>();
}

void _validate(String kind, String id, _Row value) {
  final columns = _columns[kind];
  if (columns == null || columns.length != value.length || !columns.keys.every(value.containsKey)) {
    throw _invalid;
  }
  for (final field in columns.entries) {
    final item = value[field.key];
    if (kind == 's' && field.key == 'category_id' && item == null) continue;
    if (item.runtimeType != field.value) throw _invalid;
    if (field.key == 'category_id') _id(item);
  }
  switch (kind) {
    case 'p':
      if (id != 'budget' || value['startDay'] < 1 || value['startDay'] > 28) throw _invalid;
    case 'b':
      if (!BudgetSchedule.isValidKey(id) || id != value['period_key'] || value['amount'] < 0) throw _invalid;
    case 'c':
      if (value['name'].trim().isEmpty || !const {0, 1}.contains(value['is_fallback'])) throw _invalid;
    case 's':
      if (value['amount_cents'] <= 0 || !const {0, 1}.contains(value['auto_record'])) throw _invalid;
    case 't':
      if (value['amount'] <= 0) throw _invalid;
  }
}

Map<String, Map<String, dynamic>> projectLedger(Map<String, dynamic> doc) {
  if (doc['format'] != 'finny-2' || doc['budget'] is! _Row) throw _invalid;
  final records = <String, _Row>{};
  final categories = <int, String>{};
  void add(String kind, String syncId, _Row row) {
    final key = '$kind:$syncId';
    if (records.containsKey(key)) throw _invalid;
    final value = <String, dynamic>{};
    for (final col in _columns[kind]!.keys) {
      if (!row.containsKey(col)) throw _invalid;
      final item = row[col];
      if (col == 'category_id' && item != null) {
        if (item is! int || !categories.containsKey(item)) throw _invalid;
        value[col] = categories[item];
      } else {
        value[col] = item;
      }
    }
    _validate(kind, syncId, value);
    records[key] = value;
  }

  add('p', 'budget', doc['budget']);
  int fallbackCount = 0;
  for (final table in _tables.entries) {
    final kind = table.key;
    final localIds = <int>{};
    for (final row in _rows(doc, table.value)) {
      final syncId = _id(row[kind == 'b' ? 'period_key' : 'sync_id']);
      if (kind != 'b') {
        final id = row['id'];
        if (id is! int || !localIds.add(id)) throw _invalid;
        if (kind == 'c') {
          categories[id] = syncId;
          if (row['is_fallback'] == 1) fallbackCount++;
        } else if (row['created_at'] is! int) {
          throw _invalid;
        }
        if (kind == 't' &&
            (row['import_batch'] is! String ||
                row['import_modified'] is! int ||
                !const {0, 1}.contains(row['import_modified']))) {
          throw _invalid;
        }
      }
      add(kind, syncId, row);
    }
  }
  if (fallbackCount != 1) throw _invalid;
  return records;
}

// 同名分类以稳定标识排序，避开已存在的同名后缀。与两端的自增 id 和加载顺序无关。
Map<String, String> _categoryNames(Map<String, _Row> categories) {
  final reserved = categories.values.map((r) => r['name'] as String).toSet();
  final result = <String, String>{};
  final counts = <String, int>{};
  for (final id in categories.keys.toList()..sort()) {
    final name = categories[id]!['name'] as String;
    var index = (counts[name] ?? 0) + 1;
    if (index == 1) {
      result[id] = name;
    } else {
      while (!reserved.add('$name（$index）')) {
        index++;
      }
      result[id] = '$name（$index）';
    }
    counts[name] = index;
  }
  return result;
}

/// 将合并结果映射回本机。保留本地行顺序，新记录追加到相应表的末尾。
Map<String, dynamic> materializeLedger(
  Map<String, dynamic> original,
  Map<String, Map<String, dynamic>> records,
) {
  final local = projectLedger(original);
  final grouped = {for (final kind in _tables.keys) kind: <String, _Row>{}};
  if (!records.containsKey('p:budget')) throw _invalid;
  for (final entry in records.entries) {
    final key = entry.key;
    if (key.length < 3 || key[1] != ':') throw _invalid;
    final kind = key[0];
    final id = _id(key.substring(2));
    _validate(kind, id, entry.value);
    if (kind != 'p') grouped[kind]![id] = entry.value;
  }
  final categoryRows = grouped['c']!;
  final fallback = local.entries.singleWhere((e) => e.key.startsWith('c:') && e.value['is_fallback'] == 1);
  final fallbackId = fallback.key.substring(2);
  if (categoryRows[fallbackId]?['is_fallback'] != 1 ||
      categoryRows.values.where((c) => c['is_fallback'] == 1).length != 1) {
    throw _invalid;
  }
  final names = _categoryNames(categoryRows);
  final categories = <String, int>{};
  final output = <String, dynamic>{
    'format': 'finny-2',
    if (original.containsKey('cash_movements')) 'cash_movements': original['cash_movements'],
    'budget': {for (final key in _columns['p']!.keys) key: records['p:budget']![key]},
  };
  final created = DateTime.now().millisecondsSinceEpoch;
  for (final table in _tables.entries) {
    final kind = table.key;
    final incoming = grouped[kind]!;
    final existing = <String, _Row>{};
    var maxId = 0;
    for (final row in _rows(original, table.value)) {
      existing[row[kind == 'b' ? 'period_key' : 'sync_id']] = row;
      if (kind != 'b' && row['id'] > maxId) maxId = row['id'];
    }
    final rows = <_Row>[];
    for (final id in {...existing.keys, ...incoming.keys}) {
      final value = incoming[id];
      if (value == null) continue;
      final old = existing[id];
      final row = <String, dynamic>{...?old, ...value};
      if (kind != 'b') {
        row['sync_id'] = id;
        row['id'] = old?['id'] ?? ++maxId;
        if (kind == 'c') {
          row['name'] = names[id];
          categories[id] = row['id'];
        } else {
          row['created_at'] = old?['created_at'] ?? created;
          row['category_id'] = categories[value['category_id']];
          if (kind == 't') {
            row['category_id'] ??= categories[fallbackId];
            row['import_batch'] = old?['import_batch'] ?? '';
            row['import_modified'] = old?['import_modified'] ?? 0;
            if (old != null && row['import_batch'] != '' && value.keys.any((k) => row[k] != old[k])) {
              row['import_modified'] = 1;
            }
          }
        }
      }
      rows.add(row);
    }
    output[table.value] = rows;
  }
  final validIds = categories.values.toSet();
  output['learned'] = [
    for (final row in _rows(original, 'learned'))
      if (validIds.contains(row['category_id'])) {...row},
  ];
  return {
    for (final key in original.keys)
      if (output.containsKey(key)) key: output[key],
  };
}

bool isPresetRecord(String key, Map<String, dynamic> value) {
  if (key == 'p:budget') {
    const defaults = AppSettings();
    return value.length == 4 &&
        value['startDay'] == defaults.startDay &&
        value['rollover'] == defaults.rollover &&
        value['alertAt80'] == defaults.alertAt80 &&
        value['alertDailyOver'] == defaults.alertDailyOver;
  }
  if (!key.startsWith('c:seed:')) return false;
  for (final (index, c) in defaultCategories.indexed) {
    if (key != 'c:seed:${c.fallback ? 'fallback' : index + 1}') continue;
    return value.length == 6 &&
        value['name'] == c.name &&
        value['icon'] == c.icon &&
        value['color'] == c.color &&
        value['keywords'] == c.keywords.join(',') &&
        value['sort'] == index &&
        value['is_fallback'] == (c.fallback ? 1 : 0);
  }
  return false;
}
