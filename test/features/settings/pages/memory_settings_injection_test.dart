import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:Cuplivo/core/providers/settings_provider.dart';
import 'package:Cuplivo/desktop/setting/memory_settings_pane.dart';
import 'package:Cuplivo/features/settings/pages/memory_settings_page.dart';
import 'package:Cuplivo/features/settings/widgets/memory_ui.dart';
import 'package:Cuplivo/l10n/app_localizations.dart';
import 'package:Cuplivo/shared/widgets/ios_switch.dart';

import '../../../support/business_test_harness.dart';

void main() {
  for (final desktop in [false, true]) {
    testWidgets(
      'global memory settings retain only the shared item limit (desktop=$desktop)',
      (tester) async {
        debugDefaultTargetPlatformOverride = desktop
            ? TargetPlatform.linux
            : TargetPlatform.android;
        try {
          tester.view.physicalSize = desktop
              ? const Size(1100, 900)
              : const Size(390, 844);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final storage = await createBusinessTestHarness();
          final settings = SettingsProvider(storage.preferences);
          addTearDown(settings.dispose);
          await settings.loaded;
          expect(settings.memoryRouterSelection, isNull);
          expect(settings.memoryRecallMode, MemoryRecallMode.off);
          expect(settings.quickThreshold, .65);
          await settings.setQuickThreshold(.55);
          await settings.setMemoryRouterSelection((
            provider: 'previous',
            model: 'router',
          ));
          final migrated = SettingsProvider(storage.preferences);
          addTearDown(migrated.dispose);
          await migrated.loaded;
          expect(migrated.memoryRecallMode, MemoryRecallMode.fast);
          await settings.setMemoryRecallMode(MemoryRecallMode.fast);
          expect(settings.memoryRouterTimeoutSeconds, 15);
          await settings.setMemoryRouterTimeoutSeconds(1);
          expect(settings.memoryRouterTimeoutSeconds, 5);
          await settings.setMemoryRouterTimeoutSeconds(99);
          expect(settings.memoryRouterTimeoutSeconds, 60);
          await settings.setMemoryRouterTimeoutSeconds(23);
          expect(settings.memoryRecallDetailed, isFalse);
          await settings.setMemoryModel('organizer-provider', 'organizer');
          await settings.setMemoryRouterSelection((
            provider: 'router-provider',
            model: 'router-test-model',
          ));
          final reloaded = SettingsProvider(storage.preferences);
          addTearDown(reloaded.dispose);
          await reloaded.loaded;
          expect(reloaded.memoryRecallMode, MemoryRecallMode.fast);
          expect(reloaded.quickThreshold, .55);
          await settings.setMemoryRecallMode(MemoryRecallMode.smart);
          expect(reloaded.memoryRouterTimeoutSeconds, 23);
          expect(reloaded.memoryModelId, 'organizer');
          expect(reloaded.memoryRouterSelection, (
            provider: 'router-provider',
            model: 'router-test-model',
          ));
          await reloaded.setMemoryRouterSelection(null);
          expect(reloaded.memoryModelId, 'organizer');
          expect(reloaded.memoryRouterSelection, isNull);
          await settings.setMemoryRouterSelection((
            provider: 'router-provider',
            model: 'router-test-model',
          ));
          await settings.setMemoryEmbedding((
            provider: 'test-provider',
            model: 'test-embedding',
            revision: 'v2026',
            dimensionKey: 'fingerprint',
            legacyDimensions: false,
            enabled: true,
            dimensions: 256,
          ));
          final locale = desktop
              ? const Locale('en')
              : const Locale.fromSubtags(
                  languageCode: 'zh',
                  scriptCode: 'Hant',
                );
          final l10n = await AppLocalizations.delegate.load(locale);
          await tester.pumpWidget(
            ChangeNotifierProvider.value(
              value: settings,
              child: MaterialApp(
                locale: locale,
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: Scaffold(
                  body: desktop
                      ? const DesktopMemorySettingsPane()
                      : const MemorySettingsContent(),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final embeddingLabel = find.textContaining('test-embedding · 256D');
          expect(embeddingLabel, findsOneWidget);
          await tester.ensureVisible(embeddingLabel);
          await tester.tap(embeddingLabel);
          await tester.pumpAndSettle();
          expect(find.byType(TextField), findsOneWidget);
          expect(find.text(l10n.memoryEmbeddingRevision), findsNothing);
          await tester.tap(find.text(l10n.memoryEmbeddingAdvanced));
          await tester.pumpAndSettle();
          expect(find.byType(TextField), findsNWidgets(2));
          expect(find.text(l10n.memoryEmbeddingRevision), findsOneWidget);
          await tester.tap(find.text(l10n.homePageCancel));
          await tester.pumpAndSettle();

          final router = find.text(l10n.memoryRouterModelTitle);
          await tester.ensureVisible(router);
          expect(router, findsOneWidget);
          expect(find.textContaining('router-test-model'), findsOneWidget);
          final picker = find.byType(DropdownButton<MemoryRecallMode>);
          await tester.ensureVisible(picker);
          await tester.pumpAndSettle();
          await tester.tap(picker);
          await tester.pumpAndSettle();
          await tester.tap(find.text(desktop ? 'Quick recall' : '快速召回').last);
          await tester.pumpAndSettle();
          expect(settings.memoryRecallMode, MemoryRecallMode.fast);
          expect(settings.memoryRouterSelection?.model, 'router-test-model');
          expect(router, findsNothing);
          final cutoff = find.byKey(const ValueKey('quick-threshold'));
          await tester.ensureVisible(cutoff);
          await tester.pumpAndSettle();
          expect(find.byType(DropdownButton<double>), findsNothing);
          Future<void> enter(String text) async {
            await tester.enterText(cutoff, text);
            await tester.testTextInput.receiveAction(TextInputAction.done);
            await tester.pumpAndSettle();
          }

          await enter('0.63');
          expect(settings.quickThreshold, .63);
          await enter('1.5');
          expect(settings.quickThreshold, .63);
          await enter('0,57');
          expect(settings.quickThreshold, .57);
          final slider = find.byKey(const ValueKey('quick-threshold-slider'));
          expect(tester.widget<Slider>(slider).divisions, 100);
          await tester.tap(slider);
          await tester.pumpAndSettle();
          expect(settings.quickThreshold, .50);
          await tester.tap(find.byTooltip(l10n.hotkeysResetDefault));
          await tester.pumpAndSettle();
          expect(settings.quickThreshold, .65);
          expect(tester.widget<TextField>(cutoff).controller!.text, '0.65');
          final limit = find.text(l10n.memorySettingsInjectionMaxItemsTitle);
          await tester.ensureVisible(limit);
          await tester.pumpAndSettle();
          expect(
            find.text(l10n.assistantEditMemoryFullInjectionTypesTitle),
            findsNothing,
          );
          expect(find.byType(MemorySelectChip), findsNothing);
          await tester.tap(limit);
          await tester.pumpAndSettle();
          await tester.tap(find.text('5').last);
          await tester.pumpAndSettle();
          expect(settings.memoryInjectionMaxItems, 5);
          final legacyMode = find.byWidgetPredicate(
            (widget) =>
                widget is IosSwitch &&
                widget.semanticLabel == l10n.legacyMemoryModeTitle,
          );
          await tester.scrollUntilVisible(
            legacyMode,
            -300,
            scrollable: find.byWidgetPredicate(
              (widget) =>
                  widget is Scrollable &&
                  widget.axisDirection == AxisDirection.down,
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(legacyMode);
          await tester.pumpAndSettle();
          expect(find.byType(MemorySelectChip), findsNothing);
          expect(embeddingLabel, findsOneWidget);
          expect(tester.takeException(), isNull);
          await storage.preferences.flushPendingWrites();
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  }
}
