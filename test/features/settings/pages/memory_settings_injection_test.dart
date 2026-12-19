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
          await tester.scrollUntilVisible(legacyMode, -300);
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
