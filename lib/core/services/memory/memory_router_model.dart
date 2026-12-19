import '../../models/auto_retry_options.dart';
import '../../models/reasoning_request.dart';
import '../../providers/settings_provider.dart';
import '../api/chat_api_service.dart';
import 'memory_router.dart';

/// Binds an independently selected text model to the router. Authentication
/// and provider-specific request normalization stay in ChatApiService.
MemoryRouterModel memoryRouterModel({
  required ProviderConfig config,
  required String modelId,
}) => (instructions, input, timeout) async {
  final result = await ChatApiService.generateMessage(
    config: config,
    modelId: modelId,
    messages: [
      {'role': 'system', 'content': instructions},
      {'role': 'user', 'content': input},
    ],
    reasoning: ReasoningRequest.off,
    maxTokens: 768,
    builtInToolMode: BuiltInToolMode.none,
    skipImageParsing: true,
    parseMarkdownImageLinks: false,
    textOnly: true,
    retryOverride: const AutoRetryOptions.defaults(),
    requestTimeout: timeout,
  );
  return result.text;
};
