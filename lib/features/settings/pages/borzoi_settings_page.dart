import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../../../core/providers/settings_provider.dart';
import '../../../l10n/app_localizations.dart';

const _channel = MethodChannel('cuplivo/borzoi');

Future<void> previewBark(BuildContext context, BorzoiBark bark) =>
    _channel.invokeMethod<void>('previewBark', {
      'bark': bark.name,
      'language': Localizations.localeOf(context).languageCode,
    });

class BorzoiSettingsPage extends StatefulWidget {
  const BorzoiSettingsPage({super.key});

  static Future<void> open(BuildContext context) => Navigator.of(
    context,
  ).push<void>(MaterialPageRoute(builder: (_) => const BorzoiSettingsPage()));

  @override
  State<BorzoiSettingsPage> createState() => _BorzoiSettingsPageState();
}

class _BorzoiSettingsPageState extends State<BorzoiSettingsPage> {
  bool _busy = false;
  bool _hasCustom = false;

  @override
  void initState() {
    super.initState();
    _checkFile();
  }

  Future<void> _checkFile() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final exists = await File('${dir.path}/borzoi-bark.audio').exists();
      if (mounted) setState(() => _hasCustom = exists);
    } catch (_) {
      // The system picker is still available if storage becomes available later.
    }
  }

  Future<void> _pick() async {
    if (_busy) return;
    setState(() => _busy = true);
    File? staged;
    try {
      final result = await FilePicker.platform.pickFiles(type: FileType.audio);
      if (result == null || !mounted) return;
      final source = File(result.files.single.path!);
      if (await source.length() > 5 * 1024 * 1024) {
        throw const FormatException();
      }
      final dir = await getApplicationSupportDirectory();
      staged = File('${dir.path}/borzoi-bark.pending');
      await source.copy(staged.path);
      if (await _channel.invokeMethod<bool>('importBark') != true) {
        throw const FormatException();
      }
      if (!mounted) return;
      _hasCustom = true;
      await context.read<SettingsProvider>().setBorzoiBark(BorzoiBark.custom);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppLocalizations.of(context)!.borzoiInvalid)),
        );
      }
    } finally {
      if (staged != null) {
        try {
          if (await staged.exists()) await staged.delete();
        } on FileSystemException {
          // Next import overwrites the staging file.
        }
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = AppLocalizations.of(context)!;
    final selected = context.select<SettingsProvider, BorzoiBark>(
      (s) => s.borzoiBark,
    );
    final theme = Theme.of(context);
    final scale = context.select<SettingsProvider, int>((s) => s.borzoiScale);
    final duration = context.select<SettingsProvider, int>(
      (s) => s.borzoiDuration,
    );
    final settings = context.read<SettingsProvider>();
    return Scaffold(
      appBar: AppBar(title: Text(labels.borzoiSettings)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(labels.borzoiBark, style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Card(
              margin: EdgeInsets.zero,
              child: Column(
                children: [
                  for (final bark in BorzoiBark.values)
                    ListTile(
                      enabled: !_busy,
                      leading: Icon(
                        selected == bark
                            ? Icons.radio_button_checked
                            : Icons.radio_button_off,
                        color: selected == bark
                            ? theme.colorScheme.primary
                            : null,
                      ),
                      title: Text(switch (bark) {
                        BorzoiBark.recorded => labels.borzoiReal,
                        BorzoiBark.pixel => labels.borzoiPixel,
                        BorzoiBark.custom => labels.borzoiCustom,
                      }),
                      trailing: bark == BorzoiBark.custom && !_hasCustom
                          ? const Icon(Icons.audio_file_outlined)
                          : IconButton(
                              tooltip: labels.borzoiSample,
                              onPressed: _busy
                                  ? null
                                  : () => previewBark(context, bark),
                              icon: const Icon(Icons.play_circle_outline),
                            ),
                      onTap: () {
                        if (bark == BorzoiBark.custom && !_hasCustom) {
                          _pick();
                        } else {
                          context.read<SettingsProvider>().setBorzoiBark(bark);
                        }
                      },
                    ),
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.folder_open),
                    title: Text(labels.borzoiPick),
                    subtitle: Text(labels.borzoiFileHint),
                    trailing: _busy
                        ? const SizedBox.square(
                            dimension: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : null,
                    onTap: _busy ? null : _pick,
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 20),
              child: Text(
                labels.borzoiVolume,
                style: theme.textTheme.bodySmall,
              ),
            ),
            Card(
              margin: EdgeInsets.zero,
              child: ListTile(
                title: Text(labels.borzoiRules),
                subtitle: Text(labels.borzoiScope),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => editBorzoiRules(context),
              ),
            ),
            for (final mode in BorzoiMode.values.skip(1))
              Card(
                margin: const EdgeInsets.only(top: 6),
                child: ListTile(
                  title: Text(mode.title(labels)),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => editBorzoiRules(context, mode),
                ),
              ),
            const SizedBox(height: 16),
            Card(
              margin: EdgeInsets.zero,
              child: Column(
                children: [
                  ListTile(
                    title: Text(labels.borzoiSize),
                    trailing: DropdownButton<int>(
                      value: scale,
                      items: [
                        for (final n in SettingsProvider.borzoiScales)
                          DropdownMenuItem(value: n, child: Text('$n%')),
                      ],
                      onChanged: (n) {
                        if (n != null) settings.setBorzoiScale(n);
                      },
                    ),
                  ),
                  ListTile(
                    title: Text(labels.borzoiDuration),
                    trailing: DropdownButton<int>(
                      value: duration,
                      items: [
                        for (final n in SettingsProvider.borzoiDurations)
                          DropdownMenuItem(
                            value: n,
                            child: Text(
                              (n / 1000).toStringAsFixed(n % 1000 == 0 ? 0 : 1),
                            ),
                          ),
                      ],
                      onChanged: (n) {
                        if (n != null) settings.setBorzoiDuration(n);
                      },
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(labels.borzoiHint, style: theme.textTheme.bodySmall),
            ),
          ],
        ),
      ),
    );
  }
}

extension BorzoiPrompts on BorzoiMode {
  String title(AppLocalizations l) => switch (this) {
    BorzoiMode.rate => l.borzoiRules,
    BorzoiMode.ask => l.borzoiAsk,
    BorzoiMode.explain => l.borzoiExplain,
    BorzoiMode.translate => l.borzoiTranslate,
  };
  String defaultText(AppLocalizations l) => switch (this) {
    BorzoiMode.rate => l.borzoiPrompt,
    BorzoiMode.ask => l.borzoiAskPrompt,
    BorzoiMode.explain => l.borzoiExplainPrompt,
    BorzoiMode.translate => l.borzoiTranslatePrompt,
  };
  String request(AppLocalizations l, String custom, String question) {
    final prompt = custom.isEmpty ? defaultText(l) : custom;
    if (this == BorzoiMode.rate) return '$prompt\n${l.borzoiFormat}';
    return [
      prompt,
      l.borzoiAnswerFormat,
      if (this == BorzoiMode.ask) question.trim(),
    ].join('\n\n');
  }
}

Future<void> editBorzoiRules(
  BuildContext parent, [
  BorzoiMode mode = BorzoiMode.rate,
]) async {
  final labels = AppLocalizations.of(parent)!;
  final settings = parent.read<SettingsProvider>();
  final custom = settings.petPrompt(mode);
  var draft = custom.isEmpty ? mode.defaultText(labels) : custom;
  var revision = 0;
  final value = await showDialog<String>(
    context: parent,
    builder: (dialog) => StatefulBuilder(
      builder: (_, refresh) => AlertDialog(
        scrollable: true,
        title: Text(mode.title(labels)),
        content: TextFormField(
          key: ValueKey(revision),
          initialValue: draft,
          minLines: 5,
          maxLines: 10,
          onChanged: (value) => draft = value,
        ),
        actions: [
          TextButton(
            onPressed: () => refresh(() {
              draft = mode.defaultText(labels);
              revision++;
            }),
            child: Text(labels.memoryPromptEditReset),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(MaterialLocalizations.of(dialog).cancelButtonLabel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, draft.trim()),
            child: Text(labels.memoryPromptEditSave),
          ),
        ],
      ),
    ),
  );
  if (value != null) {
    await settings.setPetPrompt(
      mode,
      value == mode.defaultText(labels) ? '' : value,
    );
  }
}
