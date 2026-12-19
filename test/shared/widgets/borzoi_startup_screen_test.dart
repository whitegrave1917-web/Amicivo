import 'dart:io';
import 'dart:ui' as ui;

import 'package:Cuplivo/shared/widgets/borzoi_startup_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const homeKey = ValueKey('home');

Future<void> launch(
  WidgetTester tester,
  ValueNotifier<Widget?> home, {
  bool reduceMotion = false,
}) async {
  // Unit-test bundles aren't necessarily built for Android.
  final art = await tester.runAsync(() async {
    final codec = await ui.instantiateImageCodec(
      await File('assets/amicivo/launch_atlas.png').readAsBytes(),
    );
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  });
  await tester.pumpWidget(
    MediaQuery(
      data: MediaQueryData(disableAnimations: reduceMotion),
      child: BorzoiStartupScreen(home: home, art: art!),
    ),
  );
  await tester.pump();
}

void main() {
  final splash = find.byKey(BorzoiStartupScreen.overlayKey);
  testWidgets('the completed crest waits if home is not ready', (tester) async {
    final home = ValueNotifier<Widget?>(null);
    addTearDown(home.dispose);
    await launch(tester, home);
    await tester.pump(const Duration(seconds: 5));
    expect(splash, findsOneWidget);
    expect(tester.binding.hasScheduledFrame, isFalse);
    home.value = const SizedBox(key: homeKey);
    await tester.pump();
    expect(find.byKey(homeKey), findsOneWidget);
    expect(splash, findsOneWidget);
    await tester.pumpAndSettle();
    expect(splash, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a ready home paints under the full entrance', (tester) async {
    final home = ValueNotifier<Widget?>(const SizedBox(key: homeKey));
    addTearDown(home.dispose);
    await launch(tester, home);
    expect(find.byKey(homeKey), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1100));
    expect(splash, findsOneWidget);
    await tester.pumpAndSettle();
    expect(splash, findsNothing);
  });

  testWidgets('reduced motion waits for readiness without replay', (
    tester,
  ) async {
    final home = ValueNotifier<Widget?>(null);
    addTearDown(home.dispose);
    await launch(tester, home, reduceMotion: true);
    expect(splash, findsOneWidget);
    expect(tester.binding.hasScheduledFrame, isFalse);
    home.value = const SizedBox(key: homeKey);
    await tester.pumpAndSettle();
    expect(splash, findsNothing);
    expect(tester.takeException(), isNull);
  });
}
