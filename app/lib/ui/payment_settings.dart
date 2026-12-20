import 'package:material_ui/material_ui.dart';
import '../core/money.dart';
import '../services/payment_inbox.dart';
import '../state/app_state.dart';
import 'theme.dart';

class PaymentSettings extends StatefulWidget {
  const PaymentSettings({super.key, required this.state});
  final AppState state;
  @override
  State<PaymentSettings> createState() => _PaymentSettingsState();
}

class _PaymentSettingsState extends State<PaymentSettings> {
  late final PaymentInbox inbox = PaymentInbox(widget.state.repo.db);
  late final AppLifecycleListener lifecycle;
  final channel = PaymentInbox.channel;
  bool enabled = false, connected = false, busy = false;
  List<PaymentReceipt> pending = [];
  String? error;
  @override
  void initState() {
    super.initState();
    lifecycle = AppLifecycleListener(onResume: refresh);
    widget.state.addListener(refresh);
    refresh();
  }

  @override
  void dispose() {
    widget.state.removeListener(refresh);
    lifecycle.dispose();
    super.dispose();
  }

  Future<void> refresh() async {
    try {
      final on = await channel.invokeMethod<bool>('enabled') ?? false;
      final ready = await channel.invokeMethod<bool>('connected') ?? false;
      final rows = await PaymentInbox.pending();
      if (mounted) {
        setState(() {
          enabled = on;
          connected = ready;
          pending = rows;
          error = null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => error = '无法读取状态，请重试');
    }
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
      if (mounted) await refresh();
    } catch (_) {
      if (mounted) showSnack(context, '操作未完成，请检查通知使用权后重试');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> toggle(bool on) async {
    if (!on && pending.isNotEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('关闭并清空待核实记录？'),
          content: const Text('已入账的支出会保留。'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
            TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('关闭并清空')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    await channel.invokeMethod<void>('enable', on);
    await refresh();
    if (on && !connected) await channel.invokeMethod<void>('settings');
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('支付通知记账')),
    body: Narrow(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SwitchListTile(
            title: const Text('微信、支付宝付款自动记账'),
            subtitle: Text(
              error ??
                  (!enabled
                      ? '已关闭'
                      : connected
                      ? '监听已连接'
                      : '未连接，请检查通知使用权'),
            ),
            value: enabled,
            onChanged: busy ? null : (v) => run(() => toggle(v)),
          ),
          const Text('通知使用权允许系统向本应用提供通知。仅解析指定付款成功格式，保存金额、时间、渠道和可识别的商户，不保存通知原文。后台收到的记录会在打开应用时处理。'),
          const SizedBox(height: 10),
          const Text('通知可能缺失或被伪造，不能作为交易凭证。支付渠道不代表扣款账户。已记支出沿用现有的备份和同步设置。关闭后可在系统设置撤销权限。'),
          TextButton(
            onPressed: busy ? null : () => run(() => channel.invokeMethod<void>('settings')),
            child: const Text('打开系统通知使用权设置'),
          ),
          if (pending.isNotEmpty)
            const Text('待核实 · 请先核对是否已记账', style: TextStyle(fontWeight: FontWeight.bold)),
          for (final p in pending)
            ListTile(
              title: Text('${p.channel} ${p.merchant}  ¥${formatYuan(p.cents)}'),
              subtitle: Text(DateTime.fromMillisecondsSinceEpoch(p.time).toString().substring(0, 16)),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    onPressed: busy ? null : () => run(() => PaymentInbox.ack(p)),
                    child: const Text('忽略'),
                  ),
                  TextButton(
                    onPressed: busy
                        ? null
                        : () => run(() async {
                            await inbox.post(p, confirmed: true);
                            await PaymentInbox.ack(p);
                            await widget.state.reload();
                          }),
                    child: const Text('记入'),
                  ),
                ],
              ),
            ),
        ],
      ),
    ),
  );
}
