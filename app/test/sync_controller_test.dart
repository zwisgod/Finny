@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:finny/data/database.dart';
import 'package:finny/data/cash_repository.dart';
import 'package:finny/data/models.dart';
import 'package:finny/data/repository.dart';
import 'package:finny/data/subscription_model.dart';
import 'package:finny/data/subscription_repository.dart';
import 'package:finny/services/backup_service.dart';
import 'package:finny/services/csv_import_service.dart';
import 'package:finny/services/ai_client.dart';
import 'package:finny/services/settings_store.dart';
import 'package:finny/services/sync_config.dart';
import 'package:finny/services/sync_controller.dart';
import 'package:finny/services/sync_transport.dart';
import 'package:finny/state/app_state.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Drive implements SyncTransport {
  final files = <String, String>{};
  int writes = 0;
  bool offline = false;
  @override
  Future<List<String>> list() async => files.keys.toList();
  @override
  Future<Map<String, dynamic>> read(String name) async => jsonDecode(files[name]!);
  @override
  Future<void> write(String name, Map<String, dynamic> data) async {
    if (offline) throw const SyncTransportException('模拟网络失败');
    writes++;
    files[name] = jsonEncode(data);
  }
  @override
  void close() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  const config = SyncConfig(endpoint: SyncConfig.jianguoyun, username: 'test@example.invalid',
      password: 'test-application-password', passphrase: 'testing-passphrase', autoSync: false);
  final now = DateTime(2026, 12, 12, 12);
  late Directory temp;
  late _Drive drive;
  late AppState phone, desktop;
  late SyncController a, b;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('finny-offline-');
    drive = _Drive();
    Future<AppState> open(String device) async {
      final folder = await Directory('${temp.path}/$device').create();
      final db = await FinnyDatabase.open(databaseFactoryFfi, '${folder.path}/test.db');
      final state = AppState(repo: Repository(db), clock: () => now,
          settingsStore: MemorySettingsStore(const AppSettings(activeAiId: 'legacy',
          aiProfiles: [AiConfig(baseUrl: '', model: '', apiKey: 'test-local-key')])));
      await state.init();
      return state;
    }
    phone = await open('phone');
    desktop = await open('desktop');
    a = SyncController(phone, transport: (_) => drive);
    b = SyncController(desktop, transport: (_) => drive);
  });

  tearDown(() async {
    a.dispose();
    b.dispose();
    for (final s in [phone, desktop]) {
      s.dispose();
      await s.repo.db.close();
    }
    await temp.delete(recursive: true);
  });

  Future<void> sync(SyncController c) async {
    final p = await c.preview(config);
    expect(p.conflicts, isEmpty);
    await c.confirm(p, {});
  }

  Future<void> save(AppState s, String note, {int? id}) async {
    await s.save(TxnDraft(id: id, amount: 3200, note: note, categoryId: s.categories.first.id,
        time: now, classSource: ClassSource.manual));
  }

  test('两端离线新增、反复同步、删除和预算变化均能合并，预览不写入', () async {
    final cash = CashRepository(phone.repo.db);
    await cash.add(kind: 'income', account: '微信', amount: 3600, time: phone.clock());
    await save(phone, '午饭');
    await save(desktop, '咖啡');
    await phone.setBudget(80000);
    await phone.updateSettings(phone.settings.copyWith(startDay: 5));
    final preview = await a.preview(config);
    expect(drive.files, isEmpty);
    preview.close();
    await sync(a);
    await sync(b);
    expect(desktop.settings.startDay, 5);
    expect(desktop.status!.budget, 80000);
    await sync(a);
    expect(phone.txns.map((t) => t.note), unorderedEquals(['午饭', '咖啡']));
    expect(drive.files.length, 2);
    final writes = drive.writes;
    await sync(a);
    await sync(b);
    expect(drive.writes, writes);
    expect(drive.files.values.join(), isNot(contains('test-local-key')));
    expect(drive.files.values.join(), isNot(contains(config.password)));
    await desktop.deleteTxn(desktop.txns.firstWhere((t) => t.note == '午饭').id);
    await sync(b);
    await sync(a);
    expect(phone.txns.single.note, '咖啡');
    expect((await cash.read(phone.currentPeriod)).totals.income, 3600);
    expect((await CashRepository(desktop.repo.db).read(desktop.currentPeriod)).totals.income, 0);
    expect(BackupService(phone).beforeSync.existsSync(), isTrue);
  });

  test('使用应用的加密传输在两份独立账本间往返，网盘仅收到密文', () async {
    final storage = <String, String>{};
    WebDavTransport client(SyncConfig c) => WebDavTransport(
      endpoint: 'https://finny.invalid/dav/',
      username: c.username, password: c.password, passphrase: c.passphrase,
      client: MockClient((r) async {
        final name = r.url.pathSegments.last;
        switch (r.method) {
          case 'PROPFIND':
            final files = ['', ...storage.keys].map((key) =>
                '<response><href>/dav/Finny/$key</href><status>HTTP/1.1 200 OK</status></response>');
            return http.Response('<multistatus xmlns="DAV:">${files.join()}</multistatus>', 207);
          case 'GET':
            return http.Response(storage[name]!, 200);
          case 'PUT':
            storage[name] = utf8.decode(r.bodyBytes);
            return http.Response('', 201);
          default:
            throw StateError(r.method);
        }
      }),
    );
    a.dispose();
    b.dispose();
    a = SyncController(phone, transport: client);
    b = SyncController(desktop, transport: client);
    await save(phone, '飞往北京的机票');
    await sync(a);
    await sync(b);
    expect(desktop.txns.single.note, '飞往北京的机票');
    expect(storage, hasLength(2));
    for (final file in storage.values) {
      expect(file, isNot(contains('飞往北京的机票')));
      expect(file, isNot(contains(config.passphrase)));
      expect(jsonDecode(file)['box'], isNotEmpty);
    }
  });

  test('并发修改与删除冲突必须显式确认，决定可传播', () async {
    await save(phone, '早餐');
    await sync(a);
    await sync(b);
    await save(phone, '早餐改动', id: phone.txns.single.id);
    await desktop.deleteTxn(desktop.txns.single.id);
    await sync(b);
    final p = await a.preview(config);
    expect(p.conflicts.single.local, contains('早餐改动'));
    await expectLater(a.confirm(p, {}), throwsA(isA<SyncTransportException>()));
    final review = await a.preview(config);
    await a.confirm(review, {review.conflicts.single.key: true});
    await sync(b);
    expect(desktop.txns.single.note, '早餐改动');
  });

  test('预览后本机变更中止提交，上传中断可重试，云端文件丢失不静默覆盖', () async {
    final p = await a.preview(config);
    await save(phone, '交通');
    await expectLater(a.confirm(p, {}), throwsStateError);
    expect(drive.writes, 0);
    drive.offline = true;
    await expectLater(sync(a), throwsA(isA<SyncTransportException>()));
    drive.offline = false;
    await sync(a);
    await sync(b);
    expect(desktop.txns.single.note, '交通');
    drive.files.clear();
    await expectLater(a.preview(config), throwsA(isA<SyncTransportException>()));
    expect(phone.txns, hasLength(1));
  });

  Future<void> pairSubscription() async {
    await phone.saveSubscription(SubscriptionDraft(name: '会员', icon: '云', color: 1,
        amountCents: 2600, cycleUnit: CycleUnit.month, startDate: now,
        nextDue: now, autoRecord: false));
    await sync(a);
    await sync(b);
    await phone.settleSubscription(phone.subscriptions.single);
  }

  test('同一订阅同一期在两端离线确认，仅生成一笔', () async {
    await pairSubscription();
    await desktop.settleSubscription(desktop.subscriptions.single);
    await sync(b);
    await sync(a);
    await sync(b);
    expect(phone.txns.single.amount, 2600);
    expect(desktop.txns.single.amount, 2600);
    expect(phone.subscriptions.single.nextDue, DateTime(2027, 1, 12));
  });

  test('同一期一端跳过一端确认，选择跳过后不会再生账单', () async {
    await pairSubscription();
    await desktop.settleSubscription(desktop.subscriptions.single, skip: true);
    await sync(b);
    final p = await a.preview(config);
    expect(p.conflicts.single.title, '同一期订阅扣款');
    expect(p.countWith({p.conflicts.single.key: false}), 0);
    await a.confirm(p, {p.conflicts.single.key: false});
    await sync(b);
    expect(phone.txns, isEmpty);
    expect(desktop.txns, isEmpty);
  });

  test('两端导入相同 CSV，只合并一次，撤销时保留已修改的行', () async {
    final source = CsvSource.parse(utf8.encode(
      '时间,金额,类型,币种,备注\n2026-12-08,13,支出,CNY,午餐\n2026-12-09,22,支出,CNY,晚餐'));
    final first = CsvImportService(phone);
    final second = CsvImportService(desktop);
    await first.append(await first.preview(source));
    await second.append(await second.preview(source));
    await sync(a);
    await sync(b);
    expect(desktop.txns, hasLength(2));
    await save(desktop, '晚餐修正', id: desktop.txns.first.id);
    await sync(b);
    await sync(a);
    expect(await first.undo((await first.latest())!), 1);
    expect(phone.txns.single.note, '晚餐修正');
    await sync(a);
    await sync(b);
    expect(desktop.txns.single.note, '晚餐修正');
  });

  test('旧版数据库迁移保留本机主键与金额，重新开库不改同步标识', () async {
    final path = '${temp.path}/old.db';
    final old = await databaseFactoryFfi.openDatabase(path, options: OpenDatabaseOptions(
      version: 2,
      onCreate: (db, _) async {
        await db.execute('CREATE TABLE categories(id INTEGER PRIMARY KEY, is_fallback INTEGER)');
        await db.execute('CREATE TABLE subscriptions(id INTEGER PRIMARY KEY)');
        await db.execute('CREATE TABLE transactions(id INTEGER PRIMARY KEY, amount INTEGER, note TEXT, category_id INTEGER, occurred_at INTEGER)');
        await db.execute('INSERT INTO categories VALUES (1,0),(12,1)');
        await db.execute('INSERT INTO transactions VALUES (91,2350,?,1,123)', ['咖啡']);
      },
    ));
    await old.close();
    final upgraded = await FinnyDatabase.open(databaseFactoryFfi, path);
    final row = (await upgraded.query('transactions')).single;
    expect(row['id'], 91);
    expect(row['amount'], 2350);
    expect(row['sync_id'], isNotEmpty);
    expect((await upgraded.query('categories', orderBy: 'id')).last['sync_id'], 'seed:fallback');
    await upgraded.close();
    final reopened = await FinnyDatabase.open(databaseFactoryFfi, path);
    expect((await reopened.query('transactions')).single['sync_id'], row['sync_id']);
    await reopened.close();
  });
}
