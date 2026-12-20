import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 数据库结构与默认数据。
class FinnyDatabase {
  static const version = 4;

  static Future<Database> open(DatabaseFactory factory, String path) {
    return factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: version,
        onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
        onCreate: (db, _) => _create(db),
        onUpgrade: (db, oldVersion, newVersion) async {
          if (oldVersion < 2) await _migrate1to2(db);
          if (oldVersion < 3) await _migrate2to3(db);
          if (oldVersion < 4) await _migrate3to4(db);
        },
      ),
    );
  }

  static Future<void> _create(Database db) async {
    final batch = db.batch();
    batch.execute('''
      CREATE TABLE categories (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL UNIQUE,
        icon TEXT NOT NULL,
        color INTEGER NOT NULL,
        keywords TEXT NOT NULL DEFAULT '',
        sort INTEGER NOT NULL DEFAULT 0,
        is_fallback INTEGER NOT NULL DEFAULT 0
      )''');
    batch.execute('''
      CREATE TABLE transactions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        amount INTEGER NOT NULL CHECK (amount > 0),
        note TEXT NOT NULL DEFAULT '',
        category_id INTEGER NOT NULL REFERENCES categories(id),
        occurred_at INTEGER NOT NULL,
        created_at INTEGER NOT NULL,
        origin TEXT NOT NULL DEFAULT 'manual',
        class_source TEXT NOT NULL DEFAULT 'manual'
      )''');
    batch.execute('CREATE INDEX idx_tx_time ON transactions(occurred_at)');
    batch.execute('CREATE INDEX idx_tx_category ON transactions(category_id, occurred_at)');
    batch.execute('''
      CREATE TABLE learned (
        key TEXT PRIMARY KEY,
        category_id INTEGER NOT NULL REFERENCES categories(id) ON DELETE CASCADE,
        hits INTEGER NOT NULL DEFAULT 1,
        updated_at INTEGER NOT NULL
      )''');
    // 持续生效的月预算和单月补录共用此表，键的格式见 BudgetSchedule。
    batch.execute('''
      CREATE TABLE budget_changes (
        period_key TEXT PRIMARY KEY,
        amount INTEGER NOT NULL CHECK (amount >= 0)
      )''');
    batch.execute(_createSubscriptionsSQL);
    for (var i = 0; i < defaultCategories.length; i++) {
      final c = defaultCategories[i];
      batch.insert('categories', {
        'name': c.name,
        'icon': c.icon,
        'color': c.color,
        'keywords': c.keywords.join(','),
        'sort': i,
        'is_fallback': c.fallback ? 1 : 0,
      });
    }
    await batch.commit(noResult: true);
    await _migrate2to3(db);
    await _migrate3to4(db);
  }

  // 通过稳定的 sync_id 关联原支出，跨设备合并时本地自增主键可能改变。
  static Future<void> _migrate3to4(Database db) async {
    await db.execute('''
      CREATE TABLE cash_movements (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kind TEXT NOT NULL CHECK(kind IN ('income','refund','transfer','opening','assign')),
        account TEXT NOT NULL,
        target TEXT NOT NULL,
        amount INTEGER NOT NULL CHECK(amount >= 0),
        occurred_at INTEGER NOT NULL,
        original TEXT NOT NULL,
        note TEXT NOT NULL
      )''');
    await db.execute('CREATE INDEX cash_original ON cash_movements(original, kind)');
  }

  // 保留所有本地整数主键和外键。跨设备身份与本地自增序号独立。
  static Future<void> _migrate2to3(Database db) async {
    // 仅属于本机。还原备份时清除同步基线，防止把旧快照的缺项误认为删除。
    await db.execute('CREATE TABLE sync_state (id INTEGER PRIMARY KEY, document TEXT NOT NULL)');
    await db.execute('CREATE TABLE skipped_charges (sync_id TEXT PRIMARY KEY)');
    for (final table in ['categories', 'transactions', 'subscriptions']) {
      await db.execute("ALTER TABLE $table ADD COLUMN sync_id TEXT NOT NULL DEFAULT ''");
      if (table == 'categories') {
        // 各设备初始化时使用同一套预置分类，即使后来改了名称也能识别。
        await db.execute('''
          UPDATE categories SET sync_id = CASE
            WHEN is_fallback = 1 THEN 'seed:fallback'
            WHEN id BETWEEN 1 AND ${defaultCategories.length} THEN 'seed:' || id
            ELSE lower(hex(randomblob(16))) END''');
      } else {
        await db.execute('UPDATE $table SET sync_id = lower(hex(randomblob(16)))');
      }
      await db.execute('CREATE UNIQUE INDEX idx_${table}_sync ON $table(sync_id)');
      await db.execute('''
        CREATE TRIGGER ${table}_assign_id AFTER INSERT ON $table
        WHEN NEW.sync_id = '' BEGIN
          UPDATE $table SET sync_id = lower(hex(randomblob(16))) WHERE id = NEW.id;
        END''');
    }
    await db.execute("ALTER TABLE transactions ADD COLUMN import_batch TEXT NOT NULL DEFAULT ''");
    await db.execute('ALTER TABLE transactions ADD COLUMN import_modified INTEGER NOT NULL DEFAULT 0');
    await db.execute('''
      CREATE TRIGGER mark_edited_import
      AFTER UPDATE OF amount, note, category_id, occurred_at ON transactions
      WHEN OLD.import_batch <> '' AND OLD.import_modified = 0
        AND (OLD.amount <> NEW.amount OR OLD.note <> NEW.note
          OR OLD.category_id <> NEW.category_id OR OLD.occurred_at <> NEW.occurred_at)
      BEGIN
        UPDATE transactions SET import_modified = 1 WHERE id = NEW.id;
      END''');
  }

  static const _createSubscriptionsSQL = '''
    CREATE TABLE subscriptions (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      name TEXT NOT NULL,
      icon TEXT NOT NULL DEFAULT '📦',
      color INTEGER NOT NULL DEFAULT 0xFF2F7D5B,
      amount_cents INTEGER NOT NULL CHECK (amount_cents > 0),
      currency TEXT NOT NULL DEFAULT 'CNY',
      cycle_unit TEXT NOT NULL DEFAULT 'month',
      cycle_every INTEGER NOT NULL DEFAULT 1,
      start_date INTEGER NOT NULL,
      next_due INTEGER NOT NULL,
      category_id INTEGER REFERENCES categories(id) ON DELETE SET NULL,
      note TEXT NOT NULL DEFAULT '',
      status TEXT NOT NULL DEFAULT 'active',
      auto_record INTEGER NOT NULL DEFAULT 1,
      created_at INTEGER NOT NULL
    )''';

  static Future<void> _migrate1to2(Database db) async {
    await db.execute(_createSubscriptionsSQL);
  }
}

class DefaultCategory {
  const DefaultCategory(this.name, this.icon, this.color, this.keywords, {this.fallback = false});
  final String name;
  final String icon;
  final int color;
  final List<String> keywords;
  final bool fallback;
}

const defaultCategories = <DefaultCategory>[
  DefaultCategory('餐饮', '餐', 0xFFC46A24, [
    '饭', '餐', '外卖', '奶茶', '咖啡', '火锅', '烧烤', '面', '粉', '饺子', '包子', '早点',
    '麦当劳', '肯德基', '星巴克', '瑞幸', '饿了么', '美团外卖', '食堂', '夜宵', '宵夜', '小吃', '甜品',
  ]),
  DefaultCategory('交通', '交', 0xFF3B6AA8, [
    '地铁', '公交', '打车', '滴滴', '出租', '高铁', '火车', '动车', '机票', '航班', '加油', '停车',
    '过路费', '共享单车', '单车', '充电桩',
  ]),
  DefaultCategory('购物', '购', 0xFFB8455C, [
    '淘宝', '京东', '拼多多', '天猫', '衣服', '鞋', '裤', '外套', '包包', '数码', '耳机', '手机壳',
  ]),
  DefaultCategory('日用', '日', 0xFF2F7D5B, [
    '超市', '便利店', '盒马', '纸巾', '洗衣液', '牙膏', '洗发水', '沐浴露', '日用品', '垃圾袋', '水果', '买菜', '菜市场',
  ]),
  DefaultCategory('娱乐', '娱', 0xFF6A5ACD, [
    '电影', '游戏', 'ktv', '演唱会', '剧本杀', '密室', '会员', '视频会员', '网吧', '景点', '门票',
  ]),
  DefaultCategory('居住', '住', 0xFF8A6A3C, [
    '房租', '水费', '电费', '燃气', '煤气', '物业', '宽带', '暖气',
  ]),
  DefaultCategory('通讯', '讯', 0xFF4F7C8A, ['话费', '流量', '充值话费']),
  DefaultCategory('医疗', '医', 0xFF2D8790, ['医院', '挂号', '药店', '买药', '体检', '牙医', '门诊']),
  DefaultCategory('宠物', '宠', 0xFFB07D12, ['猫粮', '狗粮', '猫砂', '宠物', '驱虫', '疫苗']),
  DefaultCategory('学习', '学', 0xFF5B6B80, ['书', '课程', '培训', '考试', '文具']),
  DefaultCategory('人情', '情', 0xFFA8637D, ['红包', '礼物', '份子钱', '请客']),
  DefaultCategory('其他', '其', 0xFF7D847F, [], fallback: true),
];
