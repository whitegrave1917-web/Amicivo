import 'package:Cuplivo/core/providers/settings_provider.dart';
import 'package:Cuplivo/features/settings/pages/borzoi_settings_page.dart';
import 'package:Cuplivo/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/business_test_harness.dart';

class _PageSettings extends ChangeNotifier implements SettingsProvider {
  @override
  String petPrompt(BorzoiMode mode) => borzoiPrompt;
  @override
  Future<void> setPetPrompt(BorzoiMode mode, String value) =>
      setBorzoiPrompt(value);
  @override
  int get borzoiScale => 100;
  @override
  int get borzoiDuration => 6200;
  @override
  BorzoiBark borzoiBark = BorzoiBark.recorded;
  @override
  String borzoiPrompt = '旧规则';
  @override
  Future<void> setBorzoiBark(BorzoiBark value) async {
    borzoiBark = value;
    notifyListeners();
  }

  @override
  Future<void> setBorzoiPrompt(String value) async {
    borzoiPrompt = value;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Borzoi rating override survives reload and resets independently',
    () async {
      SharedPreferences.setMockInitialValues({});
      final harness = await createBusinessTestHarness();
      Future<SettingsProvider> load() async {
        final settings = SettingsProvider(harness.preferences);
        await settings.loaded;
        return settings;
      }

      final initial = await load();
      expect(initial.borzoiPrompt, isEmpty);
      expect(initial.borzoiScale, 100);
      expect(initial.borzoiDuration, 6200);
      await initial.setBorzoiScale(125);
      await initial.setPetPrompt(BorzoiMode.ask, '问答');
      await initial.setPetPrompt(BorzoiMode.explain, '解释');
      await initial.setBorzoiDuration(10000);
      await initial.setBorzoiDuration(-1);
      expect(initial.borzoiBark, BorzoiBark.recorded);
      await initial.setBorzoiBark(BorzoiBark.pixel);
      await initial.setBorzoiPrompt('  不要刻意压分  ');
      final restored = await load();
      expect(restored.borzoiScale, 125);
      expect(restored.petPrompt(BorzoiMode.ask), '问答');
      expect(restored.petPrompt(BorzoiMode.explain), '解释');
      expect(restored.petPrompt(BorzoiMode.translate), isEmpty);
      expect(restored.borzoiDuration, 10000);
      expect(restored.borzoiBark, BorzoiBark.pixel);
      expect(restored.borzoiPrompt, '不要刻意压分');
      expect(restored.memoryRouterPromptZh, initial.memoryRouterPromptZh);
      await restored.setBorzoiPrompt('  ');
      expect((await load()).borzoiPrompt, isEmpty);
      expect((await load()).borzoiBark, BorzoiBark.pixel);
      await restored.setBorzoiBark(BorzoiBark.custom);
      expect((await load()).borzoiBark, BorzoiBark.custom);
    },
  );

  testWidgets(
    'preview leaves selection intact and rules use the shared override',
    (tester) async {
      final settings = _PageSettings();
      const channel = MethodChannel('cuplivo/borzoi');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.binding.setSurfaceSize(const Size(360, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ChangeNotifierProvider<SettingsProvider>.value(
          value: settings,
          child: const MaterialApp(
            locale: Locale('zh'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: BorzoiSettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('试听狗叫').at(1));
      await tester.pumpAndSettle();
      expect(calls.single.method, 'previewBark');
      expect(calls.single.arguments, {'bark': 'pixel', 'language': 'zh'});
      for (final label in ['我有问题', '解释屏幕内容', '翻译屏幕']) {
        expect(find.text(label), findsOneWidget);
      }
      expect(settings.borzoiBark, BorzoiBark.recorded);
      await tester.tap(find.text('复古电子狗叫'));
      await tester.pumpAndSettle();
      expect(settings.borzoiBark, BorzoiBark.pixel);
      await tester.tap(find.text('全局评分规则'));
      await tester.pumpAndSettle();
      expect(find.text('旧规则'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField), '新版规则');
      final labels = AppLocalizations.of(
        tester.element(find.byType(TextFormField)),
      )!;
      await tester.tap(find.text(labels.memoryPromptEditSave));
      await tester.pumpAndSettle();
      expect(settings.borzoiPrompt, '新版规则');
      for (final mode in BorzoiMode.values.skip(1)) {
        final prompt = mode.request(labels, '自定义', '问题');
        expect(prompt, contains('自定义'));
        expect(prompt, isNot(contains(labels.borzoiFormat)));
        expect(prompt.contains('问题'), mode == BorzoiMode.ask);
      }
    },
  );
}
