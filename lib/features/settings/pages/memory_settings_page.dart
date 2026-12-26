import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:Cuplivo/theme/app_font_weights.dart';
import 'package:Cuplivo/theme/app_semantic_colors.dart';

import '../../../core/models/model_spec.dart';
import '../../../core/models/memory_embedding_settings.dart';
import '../../../core/services/memory/memory_embedding_index_owner.dart';
import '../../../core/services/model_spec/model_spec_resolver.dart';
import '../../../core/providers/settings_provider.dart';
import '../../../core/services/api/embedding/embedding_api_service.dart';
import '../../../core/services/memory/digest_prompts.dart';
import '../../../core/services/memory/memory_prompts.dart';
import '../../../core/services/memory/memory_retriever_config.dart';
import '../../../desktop/setting/memory_dialogs.dart';
import '../../../icons/lucide_adapter.dart';
import '../../../l10n/app_localizations.dart';
import '../../../shared/widgets/ios_switch.dart';
import '../../../shared/widgets/ios_tactile.dart';
import '../../../shared/widgets/section_card.dart';
import '../../../shared/widgets/snackbar.dart';
import '../../../utils/platform_utils.dart';
import '../../model/widgets/model_select_sheet.dart';
import '../../../shared/widgets/tip_icon.dart';
import '../widgets/memory_ui.dart';
import 'legacy_memory_page.dart';
import 'memory_about_page.dart';
import 'memory_entries_page.dart';
import 'memory_trace_page.dart';
import 'memory_recall_logs_page.dart';
import 'memory_digest_page.dart';
import 'memory_recall_dashboard_page.dart';
import 'user_profile_page.dart';

/// Global memory settings: mode, model, prompt templates, data.
class MemorySettingsPage extends StatelessWidget {
  const MemorySettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;

    return Scaffold(
      backgroundColor: cs.surface,
      appBar: AppBar(
        leading: Tooltip(
          message: l10n.settingsPageBackButton,
          child: IosIconButton(
            icon: Lucide.ArrowLeft,
            color: cs.onSurface,
            size: 22,
            minSize: 44,
            semanticLabel: l10n.settingsPageBackButton,
            onTap: () => Navigator.of(context).maybePop(),
          ),
        ),
        title: Text(l10n.memorySettingsPageTitle),
      ),
      body: const MemorySettingsContent(),
    );
  }
}

class MemorySettingsContent extends StatelessWidget {
  const MemorySettingsContent({super.key, this.padding});

  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final settings = context.watch<SettingsProvider>();
    final modelSet =
        settings.memoryModelProvider != null && settings.memoryModelId != null;

    final modelLabel = () {
      final p = settings.memoryModelProvider;
      final m = settings.memoryModelId;
      if (p == null || m == null) return l10n.memorySettingsModelUnset;
      final cfg = settings.getProviderConfig(p);
      final providerName = cfg.name.trim().isNotEmpty ? cfg.name.trim() : p;
      return '$providerName / $m';
    }();

    final modeSection = _SettingsSection(
      title: l10n.memorySettingsModeSection,
      children: [
        _SettingsRow(
          title: l10n.legacyMemoryModeTitle,
          subtitle: l10n.legacyMemoryModeSubtitle,
          trailing: IosSwitch(
            value: settings.legacyMemoryMode,
            semanticLabel: l10n.legacyMemoryModeTitle,
            onChanged: (v) =>
                context.read<SettingsProvider>().setLegacyMemoryMode(v),
          ),
        ),
      ],
    );

    // Shared: the prompt language picks which template both modes edit and send.
    final langSection = _SettingsSection(
      title: l10n.memorySettingsPromptLangSection,
      children: [
        for (final lang in const ['auto', 'zh', 'en'])
          _LangRow(
            lang: lang,
            selected: settings.memoryPromptLang == lang,
            onTap: () =>
                context.read<SettingsProvider>().setMemoryPromptLang(lang),
          ),
      ],
    );

    final legacyChildren = <Widget>[
      langSection,
      const SizedBox(height: 18),
      _SettingsSection(
        title: l10n.memorySettingsPromptsSection,
        children: [
          _NavRow(
            title: l10n.memorySettingsLegacyPromptTitle,
            subtitle: l10n.memoryPromptEditRulesSubtitle,
            onTap: () => _openPromptEditor(context, _legacyPromptEntry(l10n)),
          ),
          _NavRow(
            title: _summaryEntry(l10n).title,
            subtitle: _summaryEntry(l10n).subtitle,
            onTap: () => _openPromptEditor(context, _summaryEntry(l10n)),
          ),
        ],
      ),
      const SizedBox(height: 18),
      _SettingsSection(
        title: l10n.memorySettingsLegacySection,
        children: [
          _NavRow(
            title: l10n.memorySettingsLegacyTitle,
            subtitle: l10n.memorySettingsLegacySubtitle,
            onTap: () => _openLegacyMemory(context),
          ),
        ],
      ),
    ];

    final embeddingOwner = context.read<MemoryEmbeddingIndexOwner?>();
    Widget embeddingRow() => _NavRow(
      title: l10n.memoryEmbeddingModel,
      subtitle: _embeddingLabel(settings, l10n, embeddingOwner),
      onTap: () => _configureEmbedding(context, settings),
    );
    final embeddingSection = _SettingsSection(
      title: l10n.memoryEmbeddingModel,
      children: [
        if (embeddingOwner == null)
          embeddingRow()
        else
          ValueListenableBuilder(
            valueListenable: embeddingOwner.status,
            builder: (_, _, _) => embeddingRow(),
          ),
      ],
    );

    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final mode = settings.memoryRecallMode;
    final modeLabels = {
      MemoryRecallMode.off: zh ? '关闭' : 'Off',
      MemoryRecallMode.fast: zh ? '快速召回' : 'Quick recall',
      MemoryRecallMode.smart: zh ? '智能召回' : 'Smart recall',
    };
    final newChildren = <Widget>[
      _SettingsSection(
        title: l10n.memoryRecallCard,
        children: [
          ListTile(
            title: DropdownButtonHideUnderline(
              child: DropdownButton<MemoryRecallMode>(
                value: mode,
                isExpanded: true,
                items: [
                  for (final entry in modeLabels.entries)
                    DropdownMenuItem(
                      value: entry.key,
                      child: Text(entry.value),
                    ),
                ],
                onChanged: (value) {
                  if (value != null) settings.setMemoryRecallMode(value);
                },
              ),
            ),
            subtitle: Text(switch (mode) {
              MemoryRecallMode.off =>
                zh
                    ? '不自动检索，固定资料和核心记忆照常使用。'
                    : 'Keep fixed context without automatic retrieval.',
              MemoryRecallMode.fast =>
                zh
                    ? '只查长期记忆。长消息提取关键问句或首尾片段，短消息可附带上轮话题。索引关闭或不可用时改用本地关键词。'
                    : 'Long-term memory only. Long inputs use the main question or both ends. Short inputs may include the previous topic. Local keywords are used if the index is off or unavailable.',
              MemoryRecallMode.smart =>
                zh
                    ? '请配置下方路由模型，按需检索长期记忆和获准访问的历史对话。'
                    : 'Choose a router below to search memory and permitted chat history as needed.',
            }),
          ),
          if (mode == MemoryRecallMode.fast)
            _QuickThreshold(
              value: settings.quickThreshold,
              onSave: settings.setQuickThreshold,
            ),
        ],
      ),
      const SizedBox(height: 18),
      if (mode == MemoryRecallMode.smart) ...[
        _SettingsSection(
          title: l10n.memoryRouterModelTitle,
          children: [
            _NavRow(
              title: l10n.memoryRouterModelDescription,
              subtitle: switch (settings.memoryRouterSelection) {
                final selection? =>
                  '${settings.getProviderConfig(selection.provider).name} / ${selection.model}',
                null => l10n.memorySettingsModelUnset,
              },
              onTap: () async {
                final current = settings.memoryRouterSelection;
                final selected = await showModelSelector(
                  context,
                  initialProviderKey: current?.provider,
                  initialModelId: current?.model,
                  allowInherit: false,
                );
                if (!context.mounted || selected == null) return;
                await settings.setMemoryRouterSelection(
                  selected.isInherit
                      ? null
                      : (
                          provider: selected.providerKey,
                          model: selected.modelId,
                        ),
                );
              },
            ),
            _NavRow(
              title: l10n.memoryRouterTimeoutTitle,
              subtitle: l10n.browserOperationTimeoutSeconds(
                settings.memoryRouterTimeoutSeconds,
              ),
              onTap: () => _pickMemoryRouterTimeout(context),
            ),
          ],
        ),
        const SizedBox(height: 18),
      ],
      if (!modelSet) ...[
        MemoryInfoBanner(body: l10n.memorySettingsModelTip),
        const SizedBox(height: 12),
      ],
      _SettingsSection(
        title: l10n.memorySettingsModelSection,
        titleTrailing: modelSet
            ? _ModelTipInfoIcon(tip: l10n.memorySettingsModelTip)
            : null,
        children: [
          _NavRow(
            title: l10n.memorySettingsModelTitle,
            subtitle: modelLabel,
            onTap: () async {
              final navigator = Navigator.of(context);
              final settingsApi = context.read<SettingsProvider>();
              final sel = await showModelSelector(
                context,
                initialProviderKey: settings.memoryModelProvider,
                initialModelId: settings.memoryModelId,
              );
              if (sel == null) return;
              if (!navigator.mounted) return;
              await settingsApi.setMemoryModel(sel.providerKey, sel.modelId);
            },
          ),
          _SettingsRow(
            title: l10n.memorySettingsThinkingTitle,
            subtitle: l10n.memorySettingsThinkingSubtitle,
            trailing: IosSwitch(
              value: settings.memoryModelThinkingEnabled,
              semanticLabel: l10n.memorySettingsThinkingTitle,
              onChanged: (v) => context
                  .read<SettingsProvider>()
                  .setMemoryModelThinkingEnabled(v),
            ),
          ),
        ],
      ),
      const SizedBox(height: 18),
      _SettingsSection(
        title: l10n.memorySettingsInjectionSection,
        children: [
          _NavRow(
            title: l10n.memorySettingsInjectionMaxItemsTitle,
            tip: l10n.memorySettingsInjectionMaxItemsSubtitle,
            detailText: '${settings.memoryInjectionMaxItems}',
            onTap: () => _pickMemoryInjectionMaxItems(context),
          ),
        ],
      ),
      const SizedBox(height: 18),
      langSection,
      const SizedBox(height: 18),
      _SettingsSection(
        title: l10n.memorySettingsPromptsSection,
        children: [
          for (final entry in _promptEntries(l10n))
            _NavRow(
              title: entry.title,
              subtitle: entry.subtitle,
              onTap: () => _openPromptEditor(context, entry),
            ),
        ],
      ),
      const SizedBox(height: 18),
      _SettingsSection(
        title: l10n.memorySettingsEntriesSection,
        children: [
          _NavRow(
            title: l10n.memorySettingsEntriesTitle,
            subtitle: l10n.memorySettingsEntriesSubtitle,
            onTap: () => _openMemoryEntries(context),
          ),
          _NavRow(
            title: l10n.memorySettingsProfileTitle,
            subtitle: l10n.memorySettingsProfileSubtitle,
            onTap: () => _openUserProfile(context),
          ),
          _NavRow(
            title: l10n.memorySettingsLegacyTitle,
            subtitle: l10n.memorySettingsLegacySubtitle,
            onTap: () => _openLegacyMemory(context),
          ),
          _NavRow(
            title: Localizations.localeOf(context).languageCode == 'zh'
                ? '重点记忆摘要'
                : 'Continuity notes',
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const MemoryDigestPage()),
            ),
          ),
          _NavRow(
            title: l10n.memoryRecallLogs,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const MemoryRecallLogsPage(),
              ),
            ),
          ),
          _NavRow(
            title: l10n.memoryRecallDashboard,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const MemoryRecallDashboardPage(),
              ),
            ),
          ),
          _NavRow(
            title: l10n.memoryTraceSettingsTitle,
            subtitle: l10n.memoryTraceSettingsSubtitle,
            onTap: () => _openMemoryTrace(context),
          ),
        ],
      ),
      const SizedBox(height: 18),
      MemorySectionCard(
        padding: EdgeInsets.zero,
        children: [
          _NavRow(
            title: l10n.memorySettingsAboutTitle,
            subtitle: l10n.memorySettingsAboutSubtitle,
            onTap: () => _openMemoryAbout(context),
          ),
        ],
      ),
    ];

    return ListView(
      padding: padding ?? const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        modeSection,
        const SizedBox(height: 18),
        embeddingSection,
        const SizedBox(height: 18),
        if (settings.legacyMemoryMode) ...legacyChildren else ...newChildren,
      ],
    );
  }
}

const int _kInjectionCustomSentinel = -1;

Future<void> _pickMemoryRouterTimeout(BuildContext context) async {
  final l10n = AppLocalizations.of(context)!;
  final settings = context.read<SettingsProvider>();
  const min = SettingsProvider.minMemoryRouterTimeoutSeconds;
  const max = SettingsProvider.maxMemoryRouterTimeoutSeconds;
  final form = GlobalKey<FormState>();
  var seconds = settings.memoryRouterTimeoutSeconds;
  final choice = await showDialog<int>(
    context: context,
    builder: (dialogContext) {
      void save() {
        if (form.currentState?.validate() != true) return;
        form.currentState!.save();
        Navigator.of(dialogContext).pop(seconds);
      }

      return AlertDialog(
        title: Text(l10n.memoryRouterTimeoutTitle),
        content: Form(
          key: form,
          child: TextFormField(
            initialValue: seconds.toString(),
            autofocus: true,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              helperText: '$min–${l10n.browserOperationTimeoutSeconds(max)}',
            ),
            validator: (input) {
              final value = int.tryParse(input?.trim() ?? '');
              return value == null || value < min || value > max
                  ? '$min–${l10n.browserOperationTimeoutSeconds(max)}'
                  : null;
            },
            onSaved: (input) => seconds = int.parse(input!.trim()),
            onFieldSubmitted: (_) => save(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(l10n.homePageCancel),
          ),
          TextButton(onPressed: save, child: Text(l10n.userProfileSave)),
        ],
      );
    },
  );
  if (!context.mounted || choice == null) return;
  await settings.setMemoryRouterTimeoutSeconds(choice);
}

const List<int> _kInjectionMaxItemOptions = [5, 10, 20, 30];

Future<void> _pickMemoryInjectionMaxItems(BuildContext context) async {
  final l10n = AppLocalizations.of(context)!;
  final settings = context.read<SettingsProvider>();
  final selected = settings.memoryInjectionMaxItems;
  final counts = <int>{..._kInjectionMaxItemOptions, selected}.toList()..sort();
  final choice = await showMemoryOptionPicker<int>(
    context,
    title: l10n.memorySettingsInjectionMaxItemsTitle,
    selected: selected,
    options: [
      for (final n in counts)
        MemoryPickerOption(
          value: n,
          label: l10n.memorySettingsInjectionMaxItemsOption(n),
        ),
      MemoryPickerOption(
        value: _kInjectionCustomSentinel,
        label: l10n.memorySettingsInjectionMaxItemsCustomButton,
      ),
    ],
  );
  if (choice == null || !context.mounted) return;
  if (choice == _kInjectionCustomSentinel) {
    await _showCustomMemoryInjectionMaxItems(context);
    return;
  }
  await context.read<SettingsProvider>().setMemoryInjectionMaxItems(choice);
}

Future<void> _showCustomMemoryInjectionMaxItems(BuildContext context) async {
  final l10n = AppLocalizations.of(context)!;
  final settings = context.read<SettingsProvider>();
  final input = await _showInjectionCountInput(
    context,
    initialValue: settings.memoryInjectionMaxItems.toString(),
  );
  final parsed = input == null ? null : int.tryParse(input);
  if (parsed == null) return;
  if (parsed < SettingsProvider.minMemoryInjectionMaxItems ||
      parsed > SettingsProvider.maxMemoryInjectionMaxItems) {
    if (context.mounted) {
      showAppSnackBar(
        context,
        message: l10n.memorySettingsInjectionMaxItemsCustomInvalid,
        type: NotificationType.error,
      );
    }
    return;
  }
  if (!context.mounted) return;
  await context.read<SettingsProvider>().setMemoryInjectionMaxItems(parsed);
}

Future<String?> _showInjectionCountInput(
  BuildContext context, {
  required String initialValue,
}) {
  final l10n = AppLocalizations.of(context)!;
  if (PlatformUtils.isDesktopTarget) {
    return showDesktopMemoryTextInputDialog(
      context,
      title: l10n.memorySettingsInjectionMaxItemsCustomTitle,
      label: l10n.memorySettingsInjectionMaxItemsCustomLabel,
      hintText: l10n.memorySettingsInjectionMaxItemsCustomHint,
      description: l10n.memorySettingsInjectionMaxItemsCustomDescription,
      initialValue: initialValue,
      minLines: 1,
      maxLines: 1,
      keyboardType: TextInputType.number,
    );
  }
  final controller = TextEditingController(text: initialValue);
  return showDialog<String>(
    context: context,
    builder: (ctx) {
      return AlertDialog(
        title: Text(l10n.memorySettingsInjectionMaxItemsCustomTitle),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: controller,
              autofocus: true,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: l10n.memorySettingsInjectionMaxItemsCustomLabel,
                hintText: l10n.memorySettingsInjectionMaxItemsCustomHint,
              ),
              onSubmitted: (value) => Navigator.of(ctx).pop(value.trim()),
            ),
            const SizedBox(height: 8),
            Text(
              l10n.memorySettingsInjectionMaxItemsCustomDescription,
              style: TextStyle(
                fontSize: 12,
                height: 1.35,
                color: Theme.of(
                  ctx,
                ).colorScheme.onSurface.withValues(alpha: 0.62),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(l10n.homePageCancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: Text(l10n.userProfileSave),
          ),
        ],
      );
    },
  );
}

Future<void> _openMemoryEntries(BuildContext context) async {
  if (PlatformUtils.isDesktopTarget) {
    await showDesktopMemoryEntriesDialog(context);
    return;
  }
  await Navigator.of(
    context,
  ).push(MaterialPageRoute(builder: (_) => const MemoryEntriesPage()));
}

Future<void> _openUserProfile(BuildContext context) async {
  if (PlatformUtils.isDesktopTarget) {
    await showDesktopUserProfileMemoryDialog(context);
    return;
  }
  await Navigator.of(
    context,
  ).push(MaterialPageRoute(builder: (_) => const UserProfilePage()));
}

Future<void> _openLegacyMemory(BuildContext context) async {
  if (PlatformUtils.isDesktopTarget) {
    await showDesktopLegacyMemoryDialog(context);
    return;
  }
  await Navigator.of(
    context,
  ).push(MaterialPageRoute(builder: (_) => const LegacyMemoryPage()));
}

Future<void> _openMemoryTrace(BuildContext context) async {
  if (PlatformUtils.isDesktopTarget) {
    await showDesktopMemoryTraceDialog(context);
    return;
  }
  await Navigator.of(
    context,
  ).push(MaterialPageRoute(builder: (_) => const MemoryTracePage()));
}

Future<void> _openMemoryAbout(BuildContext context) async {
  if (PlatformUtils.isDesktopTarget) {
    await showDesktopMemoryAboutDialog(context);
    return;
  }
  await Navigator.of(
    context,
  ).push(MaterialPageRoute(builder: (_) => const MemoryAboutPage()));
}

class _PromptEntry {
  const _PromptEntry({
    required this.title,
    required this.subtitle,
    required this.kind,
    this.part,
  });

  final DigestPart? part;
  final String title;
  final String subtitle;
  final _PromptKind kind;
}

enum _PromptKind {
  rules,
  router,
  gate,
  extract,
  smartAdd,
  distill,
  migrate,
  legacyRules,
  summary,
  digest,
}

_PromptEntry _legacyPromptEntry(AppLocalizations l10n) => _PromptEntry(
  title: l10n.memorySettingsLegacyPromptTitle,
  subtitle: l10n.memoryPromptEditRulesSubtitle,
  kind: _PromptKind.legacyRules,
);

_PromptEntry _summaryEntry(AppLocalizations l10n) {
  final zh = l10n.localeName.startsWith('zh');
  return _PromptEntry(
    title: zh ? '会话摘要' : 'Conversation summary',
    subtitle: zh
        ? '增量更新单个聊天的摘要，与默认模型设置共用'
        : 'Update one chat’s summary. Shared with Default models.',
    kind: _PromptKind.summary,
  );
}

List<_PromptEntry> _promptEntries(AppLocalizations l10n) => [
  _PromptEntry(
    title: l10n.memoryPromptEditRulesTitle,
    subtitle: l10n.memoryPromptEditRulesSubtitle,
    kind: _PromptKind.rules,
  ),
  _PromptEntry(
    title: 'Memory Router',
    subtitle: l10n.memoryRouterModelDescription,
    kind: _PromptKind.router,
  ),
  _PromptEntry(
    title: l10n.memoryPromptEditGateTitle,
    subtitle: l10n.memoryPromptEditGateSubtitle,
    kind: _PromptKind.gate,
  ),
  _PromptEntry(
    title: l10n.memoryPromptEditExtractTitle,
    subtitle: l10n.memoryPromptEditExtractSubtitle,
    kind: _PromptKind.extract,
  ),
  _PromptEntry(
    title: l10n.memoryPromptEditSmartAddTitle,
    subtitle: l10n.memoryPromptEditSmartAddSubtitle,
    kind: _PromptKind.smartAdd,
  ),
  _PromptEntry(
    title: l10n.memoryPromptEditDistillTitle,
    subtitle: l10n.memoryPromptEditDistillSubtitle,
    kind: _PromptKind.distill,
  ),
  _summaryEntry(l10n),
  for (final part in DigestPart.values)
    _digestEntry(l10n.localeName.startsWith('zh'), part),
  _PromptEntry(
    title: l10n.memoryPromptEditMigrateTitle,
    subtitle: l10n.memoryPromptEditMigrateSubtitle,
    kind: _PromptKind.migrate,
  ),
];

_PromptEntry _digestEntry(bool zh, DigestPart part) {
  final (title, subtitle) = switch (part) {
    DigestPart.research => (
      zh ? '重点摘要 · 查阅原文' : 'Digest · Research',
      zh
          ? '决定追查哪些线索、何时查阅旧聊天和记忆'
          : 'Choose what to verify in past chats and memories',
    ),
    DigestPart.write => (
      zh ? '重点摘要 · 起草' : 'Digest · Draft',
      zh ? '从原文和旧摘要中选出下次聊天需要的内容' : 'Choose what to carry into the next chat',
    ),
    DigestPart.review => (
      zh ? '重点摘要 · 复核' : 'Digest · Review',
      zh ? '核对事实、遗漏和已改变的计划' : 'Check facts, omissions and changed plans',
    ),
    DigestPart.rules => (
      zh ? '重点摘要 · 共同规则' : 'Digest · Shared rules',
      zh
          ? '起草和复核共用的取舍标准与写法'
          : 'Set priorities and writing style for drafting and review',
    ),
  };
  return _PromptEntry(
    title: title,
    subtitle: subtitle,
    kind: _PromptKind.digest,
    part: part,
  );
}

Future<void> _openPromptEditor(BuildContext context, _PromptEntry entry) async {
  if (PlatformUtils.isDesktopTarget) {
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => Dialog(
        backgroundColor: context.overlaySurface,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 860, maxHeight: 660),
          child: _MemoryPromptEditPage(entry: entry, desktopDialog: true),
        ),
      ),
    );
    return;
  }
  await Navigator.of(context).push(
    MaterialPageRoute(builder: (_) => _MemoryPromptEditPage(entry: entry)),
  );
}

class _MemoryPromptEditPage extends StatefulWidget {
  const _MemoryPromptEditPage({
    required this.entry,
    this.desktopDialog = false,
  });

  final _PromptEntry entry;
  final bool desktopDialog;

  @override
  State<_MemoryPromptEditPage> createState() => _MemoryPromptEditPageState();
}

class _MemoryPromptEditPageState extends State<_MemoryPromptEditPage> {
  /// The prompt this editor writes.
  ///
  /// Templates are stored per language, but only the one matching
  /// [SettingsProvider.resolvedMemoryPromptLang] is ever sent to the model, so
  /// editing the other one is busywork on a string the user will never see.
  late final MemoryPromptLang _lang;
  late final TextEditingController _main;

  /// Smart Add runs a second, genuinely different prompt for batch candidates.
  TextEditingController? _batch;

  bool _hydrated = false;

  bool get _isSmartAdd => widget.entry.kind == _PromptKind.smartAdd;
  bool get _isLegacyRules => widget.entry.kind == _PromptKind.legacyRules;
  bool get _isZh => _lang == MemoryPromptLang.zh;

  @override
  void initState() {
    super.initState();
    _main = TextEditingController();
    if (_isSmartAdd) _batch = TextEditingController();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_hydrated) return;
    _hydrated = true;
    final settings = context.read<SettingsProvider>();
    _lang = settings.resolvedMemoryPromptLang;
    _main.text = _load(settings);
    if (_isSmartAdd) {
      _batch!.text = _isZh
          ? settings.memorySmartAddBatchPromptZh
          : settings.memorySmartAddBatchPromptEn;
    }
  }

  String _load(SettingsProvider s) {
    switch (widget.entry.kind) {
      case _PromptKind.summary:
        return s.summaryPrompt;
      case _PromptKind.digest:
        return s.digestPrompts(_lang)[widget.entry.part!]!;
      case _PromptKind.rules:
        return _isZh ? s.memoryRulesPromptZh : s.memoryRulesPromptEn;
      case _PromptKind.router:
        return _isZh ? s.memoryRouterPromptZh : s.memoryRouterPromptEn;
      case _PromptKind.gate:
        return _isZh ? s.memoryGatePromptZh : s.memoryGatePromptEn;
      case _PromptKind.extract:
        return _isZh ? s.memoryExtractPromptZh : s.memoryExtractPromptEn;
      case _PromptKind.smartAdd:
        return _isZh ? s.memorySmartAddPromptZh : s.memorySmartAddPromptEn;
      case _PromptKind.distill:
        return _isZh
            ? s.memoryProfileDistillPromptZh
            : s.memoryProfileDistillPromptEn;
      case _PromptKind.migrate:
        return _isZh ? s.memoryMigratePromptZh : s.memoryMigratePromptEn;
      case _PromptKind.legacyRules:
        return _isZh ? s.legacyMemoryPromptZh : s.legacyMemoryPromptEn;
    }
  }

  Future<void> _save() async {
    final s = context.read<SettingsProvider>();
    final text = _main.text;
    switch (widget.entry.kind) {
      case _PromptKind.summary:
        await s.setSummaryPrompt(text);
        break;
      case _PromptKind.digest:
        await s.setDigestPrompt(_lang, widget.entry.part!, text);
        break;
      case _PromptKind.rules:
        await (_isZh
            ? s.setMemoryRulesPromptZh(text)
            : s.setMemoryRulesPromptEn(text));
        break;
      case _PromptKind.router:
        await (_isZh
            ? s.setMemoryRouterPromptZh(text)
            : s.setMemoryRouterPromptEn(text));
        break;
      case _PromptKind.gate:
        await (_isZh
            ? s.setMemoryGatePromptZh(text)
            : s.setMemoryGatePromptEn(text));
        break;
      case _PromptKind.extract:
        await (_isZh
            ? s.setMemoryExtractPromptZh(text)
            : s.setMemoryExtractPromptEn(text));
        break;
      case _PromptKind.smartAdd:
        await (_isZh
            ? s.setMemorySmartAddPromptZh(text)
            : s.setMemorySmartAddPromptEn(text));
        await (_isZh
            ? s.setMemorySmartAddBatchPromptZh(_batch!.text)
            : s.setMemorySmartAddBatchPromptEn(_batch!.text));
        break;
      case _PromptKind.distill:
        await (_isZh
            ? s.setMemoryProfileDistillPromptZh(text)
            : s.setMemoryProfileDistillPromptEn(text));
        break;
      case _PromptKind.migrate:
        await (_isZh
            ? s.setMemoryMigratePromptZh(text)
            : s.setMemoryMigratePromptEn(text));
        break;
      case _PromptKind.legacyRules:
        await (_isZh
            ? s.setLegacyMemoryPromptZh(text)
            : s.setLegacyMemoryPromptEn(text));
        break;
    }
    if (mounted) Navigator.of(context).maybePop();
  }

  Future<void> _reset() async {
    final s = context.read<SettingsProvider>();
    switch (widget.entry.kind) {
      case _PromptKind.summary:
        await s.resetSummaryPrompt();
        _main.text = s.summaryPrompt;
        break;
      case _PromptKind.digest:
        await s.setDigestPrompt(_lang, widget.entry.part!, '');
        _main.text = _load(s);
        break;
      case _PromptKind.rules:
        await (_isZh
            ? s.resetMemoryRulesPromptZh()
            : s.resetMemoryRulesPromptEn());
        _main.text = _isZh ? MemoryPrompts.rulesZh : MemoryPrompts.rulesEn;
        break;
      case _PromptKind.router:
        await (_isZh
            ? s.resetMemoryRouterPromptZh()
            : s.resetMemoryRouterPromptEn());
        _main.text = _isZh ? MemoryPrompts.routerZh : MemoryPrompts.routerEn;
        break;
      case _PromptKind.gate:
        await (_isZh
            ? s.resetMemoryGatePromptZh()
            : s.resetMemoryGatePromptEn());
        _main.text = _isZh ? MemoryPrompts.gateZh : MemoryPrompts.gateEn;
        break;
      case _PromptKind.extract:
        await (_isZh
            ? s.resetMemoryExtractPromptZh()
            : s.resetMemoryExtractPromptEn());
        _main.text = _isZh ? MemoryPrompts.extractZh : MemoryPrompts.extractEn;
        break;
      case _PromptKind.smartAdd:
        await (_isZh
            ? s.resetMemorySmartAddPromptZh()
            : s.resetMemorySmartAddPromptEn());
        await (_isZh
            ? s.resetMemorySmartAddBatchPromptZh()
            : s.resetMemorySmartAddBatchPromptEn());
        _main.text = _isZh
            ? MemoryPrompts.smartAddZh
            : MemoryPrompts.smartAddEn;
        _batch!.text = _isZh
            ? MemoryPrompts.smartAddBatchZh
            : MemoryPrompts.smartAddBatchEn;
        break;
      case _PromptKind.distill:
        await (_isZh
            ? s.resetMemoryProfileDistillPromptZh()
            : s.resetMemoryProfileDistillPromptEn());
        _main.text = _isZh
            ? MemoryPrompts.profileDistillZh
            : MemoryPrompts.profileDistillEn;
        break;
      case _PromptKind.migrate:
        await (_isZh
            ? s.resetMemoryMigratePromptZh()
            : s.resetMemoryMigratePromptEn());
        _main.text = _isZh ? MemoryPrompts.migrateZh : MemoryPrompts.migrateEn;
        break;
      case _PromptKind.legacyRules:
        await (_isZh
            ? s.resetLegacyMemoryPromptZh()
            : s.resetLegacyMemoryPromptEn());
        _main.text = _isZh
            ? MemoryPrompts.legacyRulesZh
            : MemoryPrompts.legacyRulesEn;
        break;
    }
    setState(() {});
  }

  @override
  void dispose() {
    _main.dispose();
    _batch?.dispose();
    super.dispose();
  }

  Widget _buildEditorBody(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    return ListView(
      padding: EdgeInsets.fromLTRB(
        widget.desktopDialog ? 20 : 16,
        12,
        widget.desktopDialog ? 20 : 16,
        widget.desktopDialog ? 24 : 32,
      ),
      children: [
        Text(
          widget.entry.subtitle,
          style: TextStyle(
            fontSize: 12.5,
            height: 1.45,
            color: cs.onSurface.withValues(alpha: 0.6),
          ),
        ),
        const SizedBox(height: 14),
        if (_isLegacyRules) ...[
          MemoryInfoBanner(
            body: l10n.legacyMemoryModeCacheWarning(
              MemoryPrompts.legacyCurrentTimePlaceholder,
            ),
          ),
          const SizedBox(height: 14),
        ],
        if (_isSmartAdd) ...[
          _PromptFieldLabel(text: l10n.memoryPromptEditSectionPerItem),
          const SizedBox(height: 6),
        ],
        _PromptField(controller: _main),
        if (_isSmartAdd) ...[
          const SizedBox(height: 18),
          _PromptFieldLabel(text: l10n.memoryPromptEditSectionBatch),
          const SizedBox(height: 6),
          _PromptField(controller: _batch!),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;

    if (widget.desktopDialog) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 44,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.entry.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: AppFontWeights.emphasis,
                      ),
                    ),
                  ),
                  Tooltip(
                    message: l10n.memoryPromptEditReset,
                    child: IosIconButton(
                      icon: Lucide.RotateCcw,
                      color: cs.onSurface,
                      size: 18,
                      minSize: 36,
                      semanticLabel: l10n.memoryPromptEditReset,
                      onTap: _reset,
                    ),
                  ),
                  Tooltip(
                    message: l10n.memoryPromptEditSave,
                    child: IosIconButton(
                      icon: Lucide.Check,
                      color: cs.primary,
                      size: 18,
                      minSize: 36,
                      semanticLabel: l10n.memoryPromptEditSave,
                      onTap: _save,
                    ),
                  ),
                  IconButton(
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).closeButtonTooltip,
                    icon: const Icon(Lucide.X, size: 18),
                    color: cs.onSurface,
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ],
              ),
            ),
          ),
          Divider(
            height: 1,
            thickness: 0.5,
            color: cs.outlineVariant.withValues(alpha: 0.12),
          ),
          Expanded(child: _buildEditorBody(context)),
        ],
      );
    }

    return Scaffold(
      backgroundColor: cs.surface,
      appBar: AppBar(
        leading: Tooltip(
          message: l10n.settingsPageBackButton,
          child: IosIconButton(
            icon: Lucide.ArrowLeft,
            color: cs.onSurface,
            size: 22,
            minSize: 44,
            semanticLabel: l10n.settingsPageBackButton,
            onTap: () => Navigator.of(context).maybePop(),
          ),
        ),
        title: Text(widget.entry.title),
        actions: [
          Tooltip(
            message: l10n.memoryPromptEditReset,
            child: IosIconButton(
              icon: Lucide.RotateCcw,
              color: cs.onSurface,
              size: 20,
              minSize: 44,
              semanticLabel: l10n.memoryPromptEditReset,
              onTap: _reset,
            ),
          ),
          Tooltip(
            message: l10n.memoryPromptEditSave,
            child: IosIconButton(
              icon: Lucide.Check,
              color: cs.primary,
              size: 20,
              minSize: 44,
              semanticLabel: l10n.memoryPromptEditSave,
              onTap: _save,
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: _buildEditorBody(context),
    );
  }
}

class _PromptFieldLabel extends StatelessWidget {
  const _PromptFieldLabel({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 12.5,
        fontWeight: AppFontWeights.semibold,
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7),
      ),
    );
  }
}

class _PromptField extends StatelessWidget {
  const _PromptField({required this.controller});

  final TextEditingController controller;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: context.appColors.surfaceCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.appColors.hairlineStrong),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      child: TextField(
        controller: controller,
        maxLines: null,
        minLines: 12,
        textAlignVertical: TextAlignVertical.top,
        style: TextStyle(fontSize: 13.5, height: 1.5, color: cs.onSurface),
        decoration: const InputDecoration(
          isCollapsed: true,
          border: InputBorder.none,
          contentPadding: EdgeInsets.symmetric(vertical: 12),
        ),
      ),
    );
  }
}

class _ModelTipInfoIcon extends StatelessWidget {
  const _ModelTipInfoIcon({required this.tip});

  final String tip;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Tooltip(
      message: tip,
      triggerMode: TooltipTriggerMode.tap,
      preferBelow: true,
      waitDuration: const Duration(milliseconds: 200),
      child: SizedBox(
        width: 28,
        height: 28,
        child: Center(
          child: Icon(
            Lucide.BadgeInfo,
            size: 16,
            color: cs.onSurface.withValues(alpha: 0.45),
            semanticLabel: tip,
          ),
        ),
      ),
    );
  }
}

String _embeddingLabel(
  SettingsProvider settings,
  AppLocalizations l10n,
  MemoryEmbeddingIndexOwner? owner,
) {
  final active = settings.memoryEmbedding;
  if (active == null) return l10n.memorySettingsModelUnset;
  final provider = settings.providerConfigs[active.provider];
  return [
    '${provider?.name ?? active.provider} / ${active.model}',
    if (!active.enabled)
      l10n.memoryRecallIndexOff
    else if (owner?.status.value == MemoryEmbeddingStatus.mismatch)
      l10n.memoryEmbeddingMismatch
    else if (owner?.status.value == MemoryEmbeddingStatus.probeFailed)
      l10n.memoryEmbeddingProbeFailed
    else if (owner?.status.value == MemoryEmbeddingStatus.unavailable)
      l10n.memoryEmbeddingUnavailable
    else if (active.dimensions case final dimensions?)
      '${dimensions}D'
    else
      l10n.memoryEmbeddingAutoDimension,
  ].join(' · ');
}

Future<void> _configureEmbedding(
  BuildContext context,
  SettingsProvider settings,
) async {
  final owner = context.read<MemoryEmbeddingIndexOwner?>();
  final selection = await showDialog<MemoryEmbeddingSettings>(
    context: context,
    builder: (_) => _EmbeddingModelDialog(settings: settings, owner: owner),
  );
  if (selection != null) await settings.setMemoryEmbedding(selection);
}

class _EmbeddingModelDialog extends StatefulWidget {
  const _EmbeddingModelDialog({required this.settings, this.owner});

  final SettingsProvider settings;
  final MemoryEmbeddingIndexOwner? owner;

  @override
  State<_EmbeddingModelDialog> createState() => _EmbeddingModelDialogState();
}

class _EmbeddingModelDialogState extends State<_EmbeddingModelDialog> {
  MemoryEmbeddingSettings? get active => widget.settings.memoryEmbedding;
  late String? _provider = active?.provider;
  late bool _enabled = active?.enabled ?? true;
  late final _model = TextEditingController(text: active?.model);
  late final _revision = TextEditingController(text: active?.revision);

  @override
  void dispose() {
    _model.dispose();
    _revision.dispose();
    super.dispose();
  }

  bool get _sameModel =>
      _provider == active?.provider && _model.text.trim() == active?.model;
  String? get _revisionMark =>
      _revision.text.trim().isEmpty ? null : _revision.text.trim();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final providers = widget.settings.providerConfigs;
    final provider = providers[_provider];
    final models = provider == null
        ? const <String>[]
        : [
            for (final id in provider.enabledModels)
              if (ModelSpecResolver.instance.spec(provider, id).type ==
                  ModelType.embedding)
                id,
          ];
    final model = _model.text.trim();
    final canSave =
        _provider != null &&
        model.isNotEmpty &&
        (!_enabled ||
            (provider != null &&
                provider.enabled &&
                EmbeddingApiService.supportsPersistentIndex(provider, model)));
    final owner = widget.owner;

    Widget dimensionStatus() {
      final selection = active;
      final current =
          _sameModel && _revisionMark == selection?.revision && _enabled;
      final status = current ? owner?.status.value : null;
      final mismatch = status == MemoryEmbeddingStatus.mismatch
          ? owner?.mismatch
          : null;
      final text = switch (status) {
        MemoryEmbeddingStatus.mismatch =>
          '${l10n.memoryEmbeddingMismatch} (${mismatch?.expected} → ${mismatch?.actual})',
        MemoryEmbeddingStatus.probeFailed => l10n.memoryEmbeddingProbeFailed,
        MemoryEmbeddingStatus.unavailable => l10n.memoryEmbeddingUnavailable,
        MemoryEmbeddingStatus.detecting => l10n.memoryEmbeddingDetecting,
        _ =>
          _sameModel &&
                  _revisionMark == selection?.revision &&
                  selection?.dimensions != null
              ? '${selection!.dimensions}D'
              : l10n.memoryEmbeddingAutoDimension,
      };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${l10n.memoryEmbeddingDimensions} · $text'),
          if (status == MemoryEmbeddingStatus.mismatch ||
              status == MemoryEmbeddingStatus.probeFailed)
            TextButton(
              onPressed: () async {
                Navigator.of(context).pop();
                await owner?.redetectDimensions();
              },
              child: Text(l10n.memoryEmbeddingRedetect),
            ),
        ],
      );
    }

    return AlertDialog(
      title: Text(l10n.memoryEmbeddingModel),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(l10n.memoryEmbeddingIndexEnabled),
                  value: _enabled,
                  onChanged: (value) => setState(() => _enabled = value),
                ),
                DropdownButtonFormField<String>(
                  initialValue: providers.containsKey(_provider)
                      ? _provider
                      : null,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: l10n.memoryEmbeddingProvider,
                  ),
                  items: [
                    for (final entry in providers.entries)
                      if (entry.value.enabled || entry.key == _provider)
                        DropdownMenuItem(
                          value: entry.key,
                          child: Text(entry.value.name),
                        ),
                  ],
                  onChanged: (value) => setState(() {
                    if (_provider == value) return;
                    _provider = value;
                    _model.clear();
                    _revision.clear();
                  }),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _model,
                        decoration: const InputDecoration(
                          labelText: 'Model ID',
                        ),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    if (models.isNotEmpty)
                      PopupMenuButton<String>(
                        tooltip: l10n.memoryEmbeddingChooseModel,
                        icon: const Icon(Icons.expand_more),
                        onSelected: (id) => setState(() => _model.text = id),
                        itemBuilder: (_) => [
                          for (final id in models)
                            PopupMenuItem(value: id, child: Text(id)),
                        ],
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                if (owner == null)
                  dimensionStatus()
                else
                  ValueListenableBuilder(
                    valueListenable: owner.status,
                    builder: (_, _, _) => dimensionStatus(),
                  ),
                const SizedBox(height: 10),
                Text(
                  l10n.memoryEmbeddingIndexNotice,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: Text(l10n.memoryEmbeddingAdvanced),
                  children: [
                    TextField(
                      controller: _revision,
                      decoration: InputDecoration(
                        labelText: l10n.memoryEmbeddingRevision,
                        hintText: l10n.memoryEmbeddingAutomatic,
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      l10n.memoryEmbeddingRevisionHint,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.homePageCancel),
        ),
        FilledButton(
          onPressed: !canSave
              ? null
              : () {
                  final previous = active;
                  final keep =
                      _sameModel && _revisionMark == previous?.revision;
                  final MemoryEmbeddingSettings value = (
                    provider: _provider!,
                    model: model,
                    enabled: _enabled,
                    revision: _revisionMark,
                    dimensions: keep ? previous?.dimensions : null,
                    dimensionKey: keep ? previous?.dimensionKey : null,
                    legacyDimensions:
                        keep && (previous?.legacyDimensions ?? false),
                  );
                  Navigator.of(context).pop(value);
                },
          child: Text(l10n.assistantEditEmojiDialogSave),
        ),
      ],
    );
  }
}

class _QuickThreshold extends StatefulWidget {
  const _QuickThreshold({required this.value, required this.onSave});
  final double value;
  final Future<void> Function(double) onSave;

  @override
  State<_QuickThreshold> createState() => _QuickThresholdState();
}

class _QuickThresholdState extends State<_QuickThreshold> {
  static const _default = MemoryRetrieverConfig.defaultQuickThreshold;
  late final _text = TextEditingController(
    text: widget.value.toStringAsFixed(2),
  );
  final _focus = FocusNode();
  double? _drag;
  bool _invalid = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_focusChanged);
  }

  @override
  void didUpdateWidget(_QuickThreshold oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value && !_focus.hasFocus && _drag == null) {
      _text.text = widget.value.toStringAsFixed(2);
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  void _focusChanged() {
    if (_focus.hasFocus) {
      _text.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _text.text.length,
      );
      return;
    }
    final raw = _text.text.trim().replaceAll(',', '.');
    final value = double.tryParse(raw);
    if (value == null || !value.isFinite || value < 0 || value > 1) {
      _text.text = widget.value.toStringAsFixed(2);
      setState(() => _invalid = true);
      return;
    }
    _save(value);
  }

  void _save(double value) {
    final rounded = (value * 100).round() / 100;
    _text.text = rounded.toStringAsFixed(2);
    setState(() {
      _invalid = false;
      _drag = null;
    });
    widget.onSave(rounded);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final zh = l.localeName.startsWith('zh');
    final label = zh ? '向量相似度门槛' : 'Vector similarity threshold';
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(label, style: theme.textTheme.titleMedium)),
              const SizedBox(width: 8),
              SizedBox(
                width: 78,
                child: TextField(
                  key: const ValueKey('quick-threshold'),
                  controller: _text,
                  focusNode: _focus,
                  textAlign: TextAlign.center,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  textInputAction: TextInputAction.done,
                  onTapOutside: (_) => _focus.unfocus(),
                  decoration: const InputDecoration(
                    isDense: true,
                    border: OutlineInputBorder(),
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 10,
                    ),
                  ),
                ),
              ),
            ],
          ),
          Row(
            children: [
              Expanded(
                child: Slider(
                  key: const ValueKey('quick-threshold-slider'),
                  value: _drag ?? widget.value,
                  divisions: 100,
                  onChanged: (value) {
                    setState(() => _drag = value);
                    _text.text = value.toStringAsFixed(2);
                  },
                  onChangeEnd: _save,
                ),
              ),
              IconButton(
                tooltip: l.hotkeysResetDefault,
                icon: const Icon(Lucide.RotateCcw, size: 18),
                onPressed: () => _save(_default),
              ),
            ],
          ),
          Text(
            _invalid
                ? (zh ? '请输入 0 到 1 之间的数字。' : 'Enter a number from 0 to 1.')
                : (zh
                      ? '调低可增加背景联想，默认 $_default。'
                      : 'Lower values allow more associations. Default $_default.'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: _invalid
                  ? theme.colorScheme.error
                  : theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({
    required this.title,
    required this.children,
    this.titleTrailing,
  });

  final String title;
  final List<Widget> children;
  final Widget? titleTrailing;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: AppFontWeights.semibold,
                    color: cs.onSurface.withValues(alpha: 0.8),
                  ),
                ),
              ),
              if (titleTrailing != null) titleTrailing!,
            ],
          ),
        ),
        SectionCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              for (var i = 0; i < children.length; i++) ...[
                children[i],
                if (i != children.length - 1) const _SettingsDivider(),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _SettingsRow extends StatelessWidget {
  const _SettingsRow({
    required this.title,
    required this.subtitle,
    required this.trailing,
  });

  final String title;
  final String subtitle;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      child: Row(
        children: [
          Expanded(
            child: _RowText(title: title, subtitle: subtitle),
          ),
          const SizedBox(width: 12),
          trailing,
        ],
      ),
    );
  }
}

class _NavRow extends StatelessWidget {
  const _NavRow({
    required this.title,
    required this.onTap,
    this.subtitle,
    this.tip,
    this.detailText,
  });

  final String title;
  final String? subtitle;
  final String? tip;
  final String? detailText;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final titleWidget = subtitle == null
        ? Text(
            title,
            style: TextStyle(
              fontSize: 15,
              fontWeight: AppFontWeights.semibold,
              color: cs.onSurface.withValues(alpha: 0.9),
            ),
          )
        : _RowText(title: title, subtitle: subtitle!);
    final detailAndChevron = <Widget>[
      if (detailText != null) ...[
        const SizedBox(width: 8),
        Text(
          detailText!,
          style: TextStyle(
            fontSize: 13,
            color: cs.onSurface.withValues(alpha: 0.6),
          ),
        ),
      ],
      const SizedBox(width: 8),
      Icon(
        Lucide.ChevronRight,
        size: 18,
        color: cs.onSurface.withValues(alpha: 0.35),
      ),
    ];
    if (tip == null) {
      return IosCardPress(
        onTap: onTap,
        borderRadius: BorderRadius.zero,
        padding: EdgeInsets.zero,
        baseColor: Colors.transparent,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          child: Row(
            children: [
              Expanded(child: titleWidget),
              ...detailAndChevron,
            ],
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      child: Row(
        children: [
          Expanded(
            child: IosCardPress(
              onTap: onTap,
              borderRadius: BorderRadius.zero,
              padding: EdgeInsets.zero,
              baseColor: Colors.transparent,
              child: titleWidget,
            ),
          ),
          TipIcon(message: tip!),
          IosCardPress(
            onTap: onTap,
            borderRadius: BorderRadius.zero,
            padding: EdgeInsets.zero,
            baseColor: Colors.transparent,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: detailAndChevron,
            ),
          ),
        ],
      ),
    );
  }
}

class _LangRow extends StatelessWidget {
  const _LangRow({
    required this.lang,
    required this.selected,
    required this.onTap,
  });

  final String lang;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final title = switch (lang) {
      'zh' => l10n.memorySettingsPromptLangZh,
      'en' => l10n.memorySettingsPromptLangEn,
      _ => l10n.memorySettingsPromptLangAuto,
    };
    final subtitle = switch (lang) {
      'zh' => l10n.memorySettingsPromptLangZhSubtitle,
      'en' => l10n.memorySettingsPromptLangEnSubtitle,
      _ => l10n.memorySettingsPromptLangAutoSubtitle,
    };
    return IosCardPress(
      onTap: onTap,
      borderRadius: BorderRadius.zero,
      padding: EdgeInsets.zero,
      baseColor: Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 11, 12, 11),
        child: Row(
          children: [
            Expanded(
              child: _RowText(title: title, subtitle: subtitle),
            ),
            const SizedBox(width: 12),
            AnimatedOpacity(
              opacity: selected ? 1 : 0,
              duration: const Duration(milliseconds: 160),
              child: Icon(Lucide.Check, size: 18, color: cs.primary),
            ),
          ],
        ),
      ),
    );
  }
}

class _RowText extends StatelessWidget {
  const _RowText({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            fontSize: 15,
            fontWeight: AppFontWeights.semibold,
            color: cs.onSurface.withValues(alpha: 0.9),
          ),
        ),
        const SizedBox(height: 3),
        Text(
          subtitle,
          style: TextStyle(
            fontSize: 12,
            height: 1.25,
            color: cs.onSurface.withValues(alpha: 0.62),
          ),
        ),
      ],
    );
  }
}

class _SettingsDivider extends StatelessWidget {
  const _SettingsDivider();

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Divider(
      height: 1,
      thickness: 0.6,
      indent: 14,
      endIndent: 12,
      color: cs.outlineVariant.withValues(alpha: 0.18),
    );
  }
}
