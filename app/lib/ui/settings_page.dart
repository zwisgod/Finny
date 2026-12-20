import 'dart:io';

import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../services/settings_store.dart';
import '../state/app_state.dart';
import 'ai_profiles_card.dart';
import 'ai_scan_page.dart';
import 'backup_page.dart';
import 'budget_page.dart';
import 'csv_import_page.dart';
import 'subscription_page.dart';
import 'sync_page.dart';
import 'payment_settings.dart';
import 'theme.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.state});
  final AppState state;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  AppState get state => widget.state;

  void _open(Widget page) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final s = state.settings;
        final store = state.settingsStore;
        return Scaffold(
          appBar: AppBar(title: const Text('设置')),
          body: Narrow(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              children: [
                FCard(
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
                  child: Column(children: [
                    _link('月预算', BudgetPage(state: state)),
                    if (Platform.isAndroid) ...[
                      const Divider(height: 1),
                      _link('支付通知记账', PaymentSettings(state: state)),
                    ],
                    const Divider(height: 1),
                    _link('订阅管理', SubscriptionListPage(state: state)),
                    const Divider(height: 1),
                    _link('导入账单', CsvImportPage(state: state)),
                    const Divider(height: 1),
                    _link('个人同步', SyncPage(state: state)),
                    const Divider(height: 1),
                    _link('备份与恢复', BackupPage(state: state)),
                  ]),
                ),
                if (Platform.isWindows && store is DeviceSettingsStore)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
                    child: SelectableText(
                      '${!kReleaseMode ? '开发版' : store.settingsFile == null ? '安装版' : '便携版'} · 数据目录\n'
                      '${File(state.repo.db.path).parent.path}',
                      style: const TextStyle(fontSize: 12, color: FinnyColors.ink2),
                    ),
                  ),
                AiProfilesCard(state: state),
                FCard(
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('只在本地匹配不上时调用 AI', style: TextStyle(fontSize: 15)),
                            SizedBox(height: 2),
                            Text('关掉后，关键词没命中历史时也先问 AI',
                                style: TextStyle(fontSize: 12, color: FinnyColors.ink3)),
                          ],
                        ),
                      ),
                      Switch(
                        value: s.aiOnlyWhenLocalMisses,
                        activeThumbColor: Colors.white,
                        activeTrackColor: FinnyColors.green,
                        onChanged: (v) => state.updateSettings(s.copyWith(aiOnlyWhenLocalMisses: v)),
                      ),
                    ],
                  ),
                ),
                if (s.aiConfigured)
                  FCard(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                    child: ListTile(
                      leading: const Icon(Icons.auto_awesome_outlined, color: FinnyColors.violet),
                      title: const Text('AI 全量扫描'),
                      subtitle: Text('使用 ${s.activeAi!.label}，先预览再确认'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _open(AiScanPage(state: state)),
                    ),
                  ),
                Row(
                  children: [
                    Expanded(child: _groupTitle('分类')),
                    TextButton(
                      onPressed: () => _open(CategoryManagePage(state: state)),
                      child: const Text('管理 ›'),
                    ),
                  ],
                ),
                FCard(
                  child: Wrap(
                    spacing: 4,
                    runSpacing: 12,
                    children: [
                      for (final c in state.categories)
                        SizedBox(
                          width: 72,
                          child: Column(children: [
                            CategoryBadge(name: c.name, icon: c.icon, color: c.color),
                            const SizedBox(height: 5),
                            Text(c.name, style: const TextStyle(fontSize: 12, color: FinnyColors.ink2)),
                          ]),
                        ),
                    ],
                  ),
                ),
                _groupTitle('学到的分类（${state.learned.length}）'),
                FCard(
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
                  child: _learnedList(),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _learnedList() {
    if (state.learned.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Text('保存记录后，这里会列出「描述 → 分类」，下次直接沿用。',
            style: TextStyle(color: FinnyColors.ink3, fontSize: 13)),
      );
    }
    final items = state.learned.take(50).toList();
    return Column(
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) const Divider(),
          _learnedRow(items[i]),
        ],
        if (state.learned.length > 50)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 10),
            child: Text('只显示最近 50 条', style: TextStyle(fontSize: 12, color: FinnyColors.ink3)),
          ),
      ],
    );
  }

  Widget _learnedRow(LearnedMapping m) {
    final c = state.categoryById(m.categoryId);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(child: Text(m.key, style: const TextStyle(fontSize: 14), overflow: TextOverflow.ellipsis)),
          const Text(' → ', style: TextStyle(color: FinnyColors.ink3)),
          CategoryBadge(name: c.name, icon: c.icon, color: c.color, size: 22),
          const SizedBox(width: 6),
          Text(c.name, style: const TextStyle(fontSize: 14)),
          const SizedBox(width: 8),
          Text('${m.hits} 次', style: const TextStyle(fontSize: 12, color: FinnyColors.ink3)),
          IconButton(
            tooltip: '忘掉',
            icon: const Icon(Icons.close, size: 16, color: FinnyColors.ink3),
            onPressed: () => state.forget(m.key),
          ),
        ],
      ),
    );
  }

  Widget _link(String title, Widget page) => ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(title, style: const TextStyle(fontSize: 15)),
        trailing: const Icon(Icons.chevron_right, size: 18),
        onTap: () => _open(page),
      );

  Widget _groupTitle(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(6, 6, 6, 8),
        child: Text(text, style: const TextStyle(fontSize: 13, color: FinnyColors.ink3)),
      );

}

/// 分类列表：编辑名称、图标、颜色和关键词。
class CategoryManagePage extends StatelessWidget {
  const CategoryManagePage({super.key, required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: const Text('分类管理')),
        floatingActionButton: FloatingActionButton.extended(
          backgroundColor: FinnyColors.green,
          foregroundColor: Colors.white,
          onPressed: () => _edit(context, null),
          icon: const Icon(Icons.add),
          label: const Text('新建分类'),
        ),
        body: Narrow(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 90),
            children: [
              for (final c in state.categories)
                FCard(
                  padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
                  child: InkWell(
                    onTap: () => _edit(context, c),
                    child: Row(
                      children: [
                        CategoryBadge(name: c.name, icon: c.icon, color: c.color),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(c.name + (c.isFallback ? '（兜底，不能删除）' : ''),
                                  style: const TextStyle(fontSize: 15)),
                              const SizedBox(height: 3),
                              Text(
                                c.keywords.isEmpty ? '没有关键词' : c.keywords.join('、'),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12, color: FinnyColors.ink3),
                              ),
                            ],
                          ),
                        ),
                        const Icon(Icons.chevron_right, color: FinnyColors.ink3),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _edit(BuildContext context, Category? c) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _CategoryDialog(state: state, category: c),
    );
  }
}

const categoryPalette = <int>[
  0xFFC46A24, 0xFF3B6AA8, 0xFFB8455C, 0xFF2F7D5B, 0xFF6A5ACD, 0xFF8A6A3C,
  0xFF4F7C8A, 0xFF2D8790, 0xFFB07D12, 0xFF5B6B80, 0xFFA8637D, 0xFF7D847F,
];

class _CategoryDialog extends StatefulWidget {
  const _CategoryDialog({required this.state, this.category});
  final AppState state;
  final Category? category;

  @override
  State<_CategoryDialog> createState() => _CategoryDialogState();
}

class _CategoryDialogState extends State<_CategoryDialog> {
  late final TextEditingController _name;
  late final TextEditingController _icon;
  late final TextEditingController _keywords;
  late int _color;
  String? _error;

  @override
  void initState() {
    super.initState();
    final c = widget.category;
    _name = TextEditingController(text: c?.name ?? '');
    final automatic = c == null || categorySymbols[c.name]?.letter == c.icon;
    _icon = TextEditingController(text: automatic ? '' : c.icon);
    _keywords = TextEditingController(text: c?.keywords.join('、') ?? '');
    _color = c?.color ?? categoryPalette.first;
  }

  @override
  void dispose() {
    _name.dispose();
    _icon.dispose();
    _keywords.dispose();
    super.dispose();
  }

  String get _iconValue {
    final custom = _icon.text.trim();
    if (custom.isNotEmpty) return custom.characters.first;
    final name = _name.text.trim();
    return categorySymbols[name]?.letter ?? (name.isEmpty ? '' : name.characters.first);
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '请填写名称');
      return;
    }
    final duplicate = widget.state.categories.any((c) => c.name == name && c.id != widget.category?.id);
    if (duplicate) {
      setState(() => _error = '已有同名分类');
      return;
    }
    await widget.state.saveCategory(
      id: widget.category?.id,
      name: name,
      icon: _iconValue,
      color: _color,
      keywords: Category.splitKeywords(_keywords.text),
    );
    if (mounted) Navigator.pop(context);
  }

  Future<void> _delete() async {
    final c = widget.category!;
    final count = await widget.state.repo.countTxnsInCategory(c.id);
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('删除「${c.name}」？'),
        content: Text(count == 0 ? '这个分类下没有记录。' : '这个分类下的 $count 条记录会移到「其他」。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除', style: TextStyle(color: FinnyColors.red)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await widget.state.deleteCategory(c.id);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.category;
    return AlertDialog(
      title: Text(c == null ? '新建分类' : '编辑分类'),
      scrollable: true,
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CategoryBadge(name: _name.text.trim(), icon: _iconValue, color: _color),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _name,
                    decoration: const InputDecoration(labelText: '名称'),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                const SizedBox(width: 10),
                SizedBox(
                  width: 76,
                  child: TextField(
                    controller: _icon,
                    maxLength: 1,
                    decoration: const InputDecoration(labelText: '图标', hintText: '自动', counterText: ''),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text('可输入一个 emoji 或单字，留空自动匹配。', style: TextStyle(fontSize: 12, color: FinnyColors.ink2)),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final color in categoryPalette)
                  GestureDetector(
                    onTap: () => setState(() => _color = color),
                    child: Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: Color(color),
                        shape: BoxShape.circle,
                        border: Border.all(color: color == _color ? FinnyColors.ink : Colors.transparent, width: 2.5),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _keywords,
              minLines: 2,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: '关键词（用顿号、逗号或空格分隔）',
                alignLabelWithHint: true,
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_error!, style: const TextStyle(color: FinnyColors.red, fontSize: 12.5)),
              ),
          ],
        ),
      ),
      actions: [
        if (c != null && !c.isFallback)
          TextButton(onPressed: _delete, child: const Text('删除', style: TextStyle(color: FinnyColors.red))),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          onPressed: _save,
          style: FilledButton.styleFrom(backgroundColor: FinnyColors.green),
          child: const Text('保存'),
        ),
      ],
    );
  }
}
