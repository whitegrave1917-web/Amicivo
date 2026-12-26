import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import '../../../support/business_test_harness.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:Cuplivo/core/models/model_spec.dart';
import 'package:Cuplivo/core/models/input_cost.dart';
import 'package:Cuplivo/core/models/token_usage.dart';
import 'package:Cuplivo/core/utils/model_cost.dart';
import 'package:Cuplivo/features/chat/models/message_token_usage.dart';
import 'package:Cuplivo/core/providers/settings_provider.dart';
import 'package:Cuplivo/features/chat/widgets/token_detail_popup.dart';
import 'package:Cuplivo/features/chat/widgets/token_display_widget.dart';
import 'package:Cuplivo/l10n/app_localizations.dart';

class _PricedSettings extends SettingsProvider {
  _PricedSettings() : super(createBusinessTestPreferences());

  @override
  ProviderConfig getProviderConfig(String key, {String? defaultName}) {
    return ProviderConfig(
      id: key,
      enabled: true,
      name: key,
      apiKey: '',
      baseUrl: 'https://api.example.com/v1',
      modelOverrides: {
        'priced-model': const ModelSpecOverride(
          contextWindow: 200000,
          pricing: ModelPricing(input: 1, output: 5, currency: 'USD'),
        ).toJson(),
      },
    );
  }
}

Widget _harness({
  required Widget child,
  SettingsProvider? settings,
  double textScale = 1,
  EdgeInsets? padding,
  EdgeInsets? viewInsets,
}) {
  return ChangeNotifierProvider<SettingsProvider>.value(
    value: settings ?? SettingsProvider(createBusinessTestPreferences()),
    child: MaterialApp(locale:const Locale('zh'),theme:ThemeData.dark().copyWith(textTheme:ThemeData.dark().textTheme.apply(fontFamily:'YaHei')),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          padding: padding,
          viewInsets: viewInsets,
        ),
        child: child!,
      ),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: child),
    ),
  );
}

const _fullStats = TokenDisplayWidget(
  data: MessageTokenUsage(
    turn: TokenUsage(
      totalTokens: 3000,
      promptTokens: 1000,
      completionTokens: 2000,
      cachedTokens: 100,
      reasoningTokens: 500,
      cacheWriteTokens: 100,
    ),
    requests: 1,
    durationMs: 5000,
    firstResponseMs: 500,
    firstTokenMs: 1250,
    providerId: 'openai',
    modelId: 'priced-model',
  ),
);


void main(){
 testWidgets('usage preview',(tester)async{
 debugDefaultTargetPlatformOverride=TargetPlatform.android;
 addTearDown(()=>debugDefaultTargetPlatformOverride=null);
 tester.view.physicalSize=const Size(390,844);
 tester.view.devicePixelRatio=1;
 addTearDown(tester.view.resetPhysicalSize);
 addTearDown(tester.view.resetDevicePixelRatio);
 
 
 await tester.runAsync(()async{
 await (FontLoader('YaHei')..addFont(File('C:/Windows/Fonts/msyh.ttc').readAsBytes().then((b)=>ByteData.sublistView(b)))).load();
 await (FontLoader('MaterialIcons')..addFont(File(Platform.environment['FLUTTER_ROOT']!+'/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf').readAsBytes().then((b)=>ByteData.sublistView(b)))).load();
 });

 
 await tester.pumpWidget(RepaintBoundary(key:const Key('view'),child:_harness(child:const Center(child:TokenDetailPopup(data:MessageTokenUsage(turn:TokenUsage(totalTokens:8650,promptTokens:8550,completionTokens:100),requests:1,inputCost:InputCost({'system':175,'user':10,'tools':5010,'memory':1082,'rules':442,'bookUser':275},{'get_time_info':68,'memory_update':320,'fetch_url':211,'search_web':279,'read_chat_context':201,'example_long_named_tool':3931})))))));
 await tester.pumpAndSettle();
 await tester.tap(find.text('输入构成估算'));
 await tester.pumpAndSettle();
 await tester.tap(find.text('逐项工具估算'));
 await tester.pumpAndSettle();
 await tester.runAsync(()async{
 final img=await tester.renderObject<RenderRepaintBoundary>(find.byKey(const Key('view'))).toImage();
 final bytes=await img.toByteData(format:ui.ImageByteFormat.png);
 await File('D:/CuplivoDevTools/token-breakdown-preview.png').writeAsBytes(bytes!.buffer.asUint8List());
 img.dispose();
 });
 debugDefaultTargetPlatformOverride=null;
 });
}
