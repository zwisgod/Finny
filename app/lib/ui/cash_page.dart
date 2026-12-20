import 'package:material_ui/material_ui.dart';
import '../core/money.dart';
import '../core/period.dart';
import '../data/cash_repository.dart';
import 'theme.dart';

class CashPage extends StatefulWidget {
  const CashPage({super.key, required this.repo, required this.initial, required this.now, this.changes});
  final Listenable? changes;
  final CashRepository repo;
  final Period initial;
  final DateTime Function() now;
  @override
  State<CashPage> createState() => _CashPageState();
}

class _CashPageState extends State<CashPage> {
  late Period period = widget.initial;
  late Future<CashSnapshot> data = widget.repo.read(period);
  void refresh() => load(period);

  @override
  void initState() {
    super.initState();
    widget.changes?.addListener(refresh);
  }

  @override
  void dispose() {
    widget.changes?.removeListener(refresh);
    super.dispose();
  }

  void load(Period p) => setState(() {
    period = p;
    data = widget.repo.read(p);
  });

  Future<void> edit(String kind, CashSnapshot snapshot, [CashRow? order]) async {
    final changed = await showDialog<DateTime>(
      context: context,
      builder: (_) => _MovementDialog(
        kind: kind,
        order: order,
        repo: widget.repo,
        now: widget.now(),
        period: period,
        accounts: {...snapshot.balances.keys, '微信', '支付宝', '银行卡', '现金'}..remove(unassigned),
      ),
    );
    if (mounted && changed != null) {
      load(kind == 'assign' ? period : Period.containing(changed, period.startDay));
    }
  }

  Future<void> remove(CashRow row) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('删除这条记录？'),
        content: Text("${row['account']} · ${cashLabels[row['kind']]} ¥${formatYuan(row['amount'] as int)}"),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('删除')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await widget.repo.remove(row['id'] as int);
      if (mounted) load(period);
    } catch (_) {
      if (mounted) showSnack(context, '删除失败，请重试');
    }
  }

  Widget row(CashRow r, CashSnapshot s) {
    final expense = r['kind'] == 'expense';
    final date = DateTime.fromMillisecondsSinceEpoch(r['occurred_at'] as int);
    final note = r['note'] as String;
    final account = r['kind'] == 'transfer' ? "${r['account']} → ${r['target']}" : r['account'];
    return ListTile(
      title: Text("${note.isEmpty ? cashLabels[r['kind']] : note}  ¥${formatYuan(r['amount'] as int)}"),
      subtitle: Text(
        "${date.month}/${date.day} · ${cashLabels[r['kind']]} · $account${r['reason'] == null ? '' : '\n${r['reason']}'}",
      ),
      trailing: expense
          ? PopupMenuButton<String>(
              tooltip: '分配账户或退款',
              onSelected: (k) => edit(k, s, r),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'assign', child: Text('分配付款账户')),
                PopupMenuItem(value: 'refund', child: Text('登记退款')),
              ],
            )
          : IconButton(tooltip: '删除记录', onPressed: () => remove(r), icon: const Icon(Icons.delete_outline)),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('收支与账户')),
    body: SafeArea(
      child: Narrow(
        child: FutureBuilder<CashSnapshot>(
          future: data,
          builder: (context, result) {
            if (result.hasError) {
              return Center(
                child: TextButton(onPressed: () => load(period), child: const Text('读取失败，点此重试')),
              );
            }
            if (result.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            final s = result.requireData;
            final t = s.totals;
            final current = Period.containing(widget.now(), period.startDay);
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    IconButton(
                      tooltip: '上一期',
                      onPressed: () => load(period.previous),
                      icon: const Icon(Icons.chevron_left),
                    ),
                    Text(period.historyLabel),
                    IconButton(
                      tooltip: '下一期',
                      onPressed: period.start.isBefore(current.start) ? () => load(period.next) : null,
                      icon: const Icon(Icons.chevron_right),
                    ),
                  ],
                ),
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: FinnyColors.green,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: DefaultTextStyle(
                    style: const TextStyle(color: Colors.white, fontSize: 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('本期结余'),
                        Text(
                          '¥${formatYuan(t.balance)}',
                          style: const TextStyle(fontSize: 30, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 20,
                          runSpacing: 6,
                          children: [
                            Text('收入  ¥${formatYuan(t.income)}'),
                            Text('净支出  ¥${formatYuan(t.netExpenses)}'),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text('支出 ¥${formatYuan(t.expenses)}  ·  退款 ¥${formatYuan(t.refunds)}'),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final k in ['income', 'transfer', 'opening'])
                      ActionChip(label: Text('+ ${cashLabels[k]}'), onPressed: () => edit(k, s)),
                  ],
                ),
                const SizedBox(height: 16),
                const Text('账户余额 · 截至所选期末', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                for (final a in s.balances.entries)
                  ListTile(title: Text(a.key), trailing: Text('¥${formatYuan(a.value)}')),
                const Text(
                  '余额按已记流水累计。期初填第一笔流水前的余额。支出右侧菜单可分配账户或登记退款。\n本页新增记录仅在本机保存，随 JSON 备份，不参与云同步。首页预算仍按原支出计算。',
                  style: TextStyle(fontSize: 13, color: FinnyColors.ink2),
                ),
                if (s.review.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  const Text('待核实退款 · 未计入余额', style: TextStyle(color: FinnyColors.orangeText)),
                  for (final r in s.review) row(r, s),
                ],
                const SizedBox(height: 20),
                const Text('本期流水', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                if (s.rows.isEmpty) const Padding(padding: EdgeInsets.all(20), child: Text('本期暂无流水')),
                for (final r in s.rows) row(r, s),
              ],
            );
          },
        ),
      ),
    ),
  );
}

class _MovementDialog extends StatefulWidget {
  const _MovementDialog({
    required this.kind,
    required this.order,
    required this.repo,
    required this.now,
    required this.accounts,
    required this.period,
  });
  final Period period;
  final String kind;
  final CashRow? order;
  final CashRepository repo;
  final DateTime now;
  final Set<String> accounts;
  @override
  State<_MovementDialog> createState() => _MovementDialogState();
}

class _MovementDialogState extends State<_MovementDialog> {
  final amount = TextEditingController(), target = TextEditingController(), note = TextEditingController();
  late final account = TextEditingController(text: widget.order?['account'] as String? ?? '微信');
  bool saving = false;
  late DateTime date = widget.period.contains(widget.now) || widget.kind == 'refund'
      ? widget.now
      : widget.period.end.subtract(const Duration(milliseconds: 1));
  Future<void> pickDate() async {
    final day = await showDatePicker(
      context: context,
      initialDate: date,
      firstDate: DateTime(1),
      lastDate: widget.now,
    );
    if (day != null && mounted) {
      setState(
        () => date = dateOnly(widget.now) == day
            ? widget.now
            : DateTime(day.year, day.month, day.day + 1).subtract(const Duration(milliseconds: 1)),
      );
    }
  }

  String? error;
  @override
  void dispose() {
    for (final c in [account, amount, target, note]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> save() async {
    if (saving) return;
    final raw = amount.text.trim();
    if (widget.kind != 'assign' && !RegExp(r'^\d{1,12}(\.\d{1,2})?$').hasMatch(raw)) {
      setState(() => error = '请输入正数金额，最多两位小数');
      return;
    }
    setState(() => saving = true);
    try {
      await widget.repo.add(
        kind: widget.kind,
        account: account.text,
        target: target.text,
        amount: parseYuan(raw) ?? 0,
        time: date,
        original: widget.order?['sync_id'] as String? ?? '',
        note: note.text,
      );
      if (mounted) Navigator.pop(context, date);
    } catch (e) {
      if (mounted) {
        setState(() {
          saving = false;
          error = e is FormatException ? e.message : '保存失败，请重试';
        });
      }
    }
  }

  Widget field(TextEditingController controller, String title) => TextField(
    controller: controller,
    decoration: InputDecoration(
      labelText: title,
      suffixIcon: PopupMenuButton<String>(
        tooltip: '选择账户',
        onSelected: (v) => controller.text = v,
        itemBuilder: (_) => [for (final a in widget.accounts) PopupMenuItem(value: a, child: Text(a))],
      ),
    ),
  );
  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(cashLabels[widget.kind] ?? '分配付款账户'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.kind != 'assign')
          TextButton.icon(
            onPressed: pickDate,
            icon: const Icon(Icons.calendar_today_outlined),
            label: Text('入账日期  ${date.year}年${date.month}月${date.day}日'),
          ),
        field(account, widget.kind == 'transfer' ? '转出账户' : '账户'),
        if (widget.kind == 'transfer') field(target, '转入账户'),
        if (widget.kind != 'assign') ...[
          TextField(
            controller: amount,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: '金额（元）'),
          ),
          TextField(
            controller: note,
            decoration: const InputDecoration(labelText: '备注（选填）'),
          ),
        ],
        if (error != null) Text(error!, style: const TextStyle(color: FinnyColors.red)),
      ],
    ),
    actions: [
      TextButton(onPressed: saving ? null : () => Navigator.pop(context), child: const Text('取消')),
      FilledButton(onPressed: saving ? null : save, child: const Text('保存')),
    ],
  );
}
