import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../services/backup_service.dart';
import '../state/app_state.dart';
import 'theme.dart';

class BackupPage extends StatefulWidget {
  const BackupPage({super.key, required this.state});
  final AppState state;

  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  late final _service = BackupService(widget.state);
  bool _busy = false;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } on FormatException {
      if (mounted) showSnack(context, '无法识别备份，请选择有效的 Finny 备份文件');
    } catch (_) {
      if (mounted) showSnack(context, '操作失败，请检查文件和可用空间后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _export() async {
    final stamp = widget.state.clock().toIso8601String().substring(0, 19).replaceAll(':', '-');
    final bytes = await _service.export();
    final uri = await FilePicker.saveFile(
      dialogTitle: '导出备份',
      fileName: 'Finny-$stamp.json',
      mimeType: 'application/json',
      bytes: bytes,
    );
    if (uri != null && mounted) showSnack(context, '已导出备份');
  }

  String _date(DateTime? t) => t!.toIso8601String().split('T').first;

  Future<void> _restore({File? snapshot}) async {
    if (widget.state.sync.busy || widget.state.sync.connected) {
      showSnack(context, '为避免覆盖其他设备的账单，请先在个人同步中断开连接');
      return;
    }
    final LedgerBackup backup;
    if (snapshot != null) {
      backup = await _service.preview(await snapshot.readAsBytes());
    } else {
      final file = await FilePicker.pickFile(
        dialogTitle: '选择 Finny 备份',
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      if (file == null) return;
      backup = await _service.preview(await file.readAsBytes());
    }
    if (!mounted) return;
      final range = backup.count == 0 ? '无支出' : '支出日期 ${_date(backup.first)} 至 ${_date(backup.last)}';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('替换当前账本？'),
        content: Text(
            '${backup.count} 笔支出 · ${backup.subscriptions} 项订阅\n${backup.movements} 条本机收支与账户记录\n$range\n\n'
          '当前账本和预算设置将被覆盖。应用会在本机保留替换前的账本，仅保留最近一份。AI 配置不变。',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认替换', style: TextStyle(color: FinnyColors.red)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _service.restore(backup);
    if (mounted) showSnack(context, '已恢复账本');
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(title: const Text('备份与恢复')),
        body: Narrow(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              FCard(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.file_download_outlined),
                      title: const Text('导出本地备份'),
                      onTap: _busy ? null : () => _run(_export),
                    ),
                    ListTile(
                      leading: const Icon(Icons.file_upload_outlined),
                      title: const Text('从备份文件恢复'),
                      onTap: _busy ? null : () => _run(_restore),
                    ),
                    if (_service.beforeImport.existsSync())
                      ListTile(
                        leading: const Icon(Icons.history),
                        title: const Text('恢复上次导入前的账本'),
                        onTap: _busy ? null : () => _run(() => _restore(snapshot: _service.beforeImport)),
                      ),
                    if (_service.beforeSync.existsSync())
                      ListTile(
                        leading: const Icon(Icons.history),
                        title: const Text('恢复上次合并前的账本'),
                        onTap: _busy ? null : () => _run(() => _restore(snapshot: _service.beforeSync)),
                      ),
                    if (_service.previous.existsSync())
                      ListTile(
                        leading: const Icon(Icons.history),
                        title: const Text('恢复上次替换前的账本'),
                        onTap: _busy ? null : () => _run(() => _restore(snapshot: _service.previous)),
                      ),
                  ],
                ),
              ),
              const Text(
                '备份包含支出、本机收支与账户记录、分类、分类记忆、预算和订阅，不含 AI 配置和密钥。JSON 文件未经加密，请妥善保管。',
                style: TextStyle(fontSize: 13, color: FinnyColors.ink2, height: 1.6),
              ),
              if (_busy) const Padding(padding: EdgeInsets.only(top: 16), child: LinearProgressIndicator()),
            ],
          ),
        ),
      ),
    );
  }
}
