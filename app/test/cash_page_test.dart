import 'package:finny/core/cash_flow.dart';
import 'package:finny/core/period.dart';
import 'package:finny/data/cash_repository.dart';
import 'package:finny/ui/cash_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _FakeRepo extends Fake implements CashRepository {
  int received = 0;
  @override
  Future<void> add({
    required String kind,
    required String account,
    required int amount,
    required DateTime time,
    String target = '',
    String original = '',
    String note = '',
  }) async {
    expect(account, '微信');
    expect(kind, 'income');
    received = amount;
  }

  @override
  Future<CashSnapshot> read(Period period) async => CashSnapshot(CashTotals(received, 0, 0), {}, [], []);
}

void main() {
  testWidgets('窄屏录入收入并刷新结余', (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repo = _FakeRepo();
    final now = DateTime(2026, 12, 17);
    await tester.pumpWidget(
      MaterialApp(
        home: CashPage(repo: repo, initial: Period.containing(now, 1), now: () => now),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('+ 收入'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(1), '12.345');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(repo.received, 0);
    await tester.enterText(find.byType(TextField).at(1), '12.34');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(repo.received, 1234);
    expect(find.text('¥12.34'), findsOneWidget);
    await tester.tap(find.byTooltip('上一期'));
    await tester.pumpAndSettle();
    expect(find.text(Period.containing(now, 1).previous.historyLabel), findsOneWidget);
  });
}
