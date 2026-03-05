// hybrid_router.dart
// ============================================================
// Three-tier hybrid routing engine for Sous Chef.
//
// Routing is attempted in order of increasing latency:
//
//   Tier 1 — LOCAL (synchronous, zero latency)
//     Regex fast-path for the most common kitchen requests:
//     named timers and simple unit conversions.  Returns
//     instantly without touching any model.
//
//   Tier 2 — ON-DEVICE (async, ~1-5 s on device)
//     FunctionGemma on-device model via CactusAgent with all
//     five tools registered.  The agent formats a tool-call
//     grammar, runs inference, then parses the JSON output and
//     executes any matching tool.  Returns either an
//     ON-DEVICE TOOL result (tool executed) or ON-DEVICE TEXT
//     (plain text answer from the model).
//
//   Tier 3 — CLOUD (async, requires internet)
//     Anthropic Claude Haiku fallback for open-ended cooking
//     questions that the on-device model cannot answer well.
//
// HybridRouterMixin is applied to _KitchenScreenState.
// It requires [agent] (a fully-initialised CactusAgent) and
// [executeToolCall] (from ToolExecutorMixin on the same state).
// ============================================================

import 'dart:convert';
import 'package:cactus/cactus.dart';
import 'package:http/http.dart' as http;
import 'models.dart';

// ---------------------------------------------------------------
// Anthropic API key — replace with a real key before shipping.
// ---------------------------------------------------------------
const String _anthropicApiKey = 'YOUR_API_KEY_HERE';

// ---------------------------------------------------------------
// Model URL — FunctionGemma 270 M quantised GGUF hosted on HF.
// ---------------------------------------------------------------
const String kModelUrl =
    'https://huggingface.co/cactus-ai/functiongemma-270m-it/resolve/main/functiongemma-270m-it.gguf';
const String kModelFilename = 'functiongemma-270m-it.gguf';

// ---------------------------------------------------------------
// HybridRouterMixin
// ---------------------------------------------------------------

/// Provides [generateHybrid] and the three routing-tier helpers.
/// Mix this into _KitchenScreenState alongside ToolExecutorMixin.
mixin HybridRouterMixin {
  // ------------------------------------------------------------------
  // Abstract requirements — provided by the host State
  // ------------------------------------------------------------------

  /// The fully-initialised CactusAgent instance (all 5 tools registered).
  CactusAgent get agent;

  /// Executes a single named tool with the given argument map and returns
  /// its human-readable result string.  Delegated to ToolExecutorMixin.
  String executeToolCall(String toolName, Map<String, dynamic> args);

  // ---------------------------------------------------------------
  // Public entry point
  // ---------------------------------------------------------------

  /// Routes [transcript] through all three tiers and returns the first
  /// successful result with its tier label.
  ///
  ///   1. Synchronous local regex fast-path — zero latency.
  ///   2. On-device CactusAgent tool routing — ~1-5 s.
  ///   3. Anthropic Claude Haiku cloud fallback — requires network.
  Future<RoutingResult> generateHybrid(String transcript) async {
    // ---- Tier 1: instant, synchronous ----
    final localResult = _tryLocalFastPath(transcript);
    if (localResult != null) return localResult;

    // ---- Tier 2 (+ Tier 3 as fallback): async ----
    return await _tryOnDeviceRouting(transcript);
  }

  // ---------------------------------------------------------------
  // Tier 1 — Local regex fast-path
  // ---------------------------------------------------------------

  /// Matches simple timer and conversion phrases without any model.
  /// Returns null if no pattern matches so the caller can escalate.
  RoutingResult? _tryLocalFastPath(String text) {
    final lower = text.toLowerCase();

    // ---- Timer pattern ----
    // Matches phrases like:
    //   "set a pasta timer for 10 minutes"
    //   "10 minute timer"
    //   "45 second timer"
    //   "set a 2 minute rice timer"
    final timerRx = RegExp(
      r'(?:set\s+(?:a\s+)?)?(?:(\w+)\s+)?timer\s+(?:for\s+)?'
      r'(\d+(?:\.\d+)?)\s*(minute|min|second|sec)s?'
      r'|(\d+(?:\.\d+)?)\s*(minute|min|second|sec)s?\s+timer',
      caseSensitive: false,
    );
    final timerMatch = timerRx.firstMatch(lower);
    if (timerMatch != null) {
      // group 1 = optional label before "timer" (reversed-order pattern)
      // groups 4/5 cover the "10 minute timer" word order
      String name = timerMatch.group(1) ?? 'Timer';
      if (['a', 'an', 'the', 'my'].contains(name.toLowerCase())) {
        name = 'Timer';
      }
      final rawNum =
          double.tryParse(timerMatch.group(2) ?? timerMatch.group(4) ?? '0') ??
              0;
      final unitStr = (timerMatch.group(3) ?? timerMatch.group(5) ?? 'minute')
          .toLowerCase();
      // Convert seconds to fractional minutes for the tool
      final minutes = unitStr.startsWith('sec') ? rawNum / 60.0 : rawNum;
      if (minutes > 0) {
        final result = executeToolCall(
            'set_named_timer', {'name': name, 'minutes': minutes.toString()});
        return RoutingResult(result, RoutingTier.local);
      }
    }

    // ---- Simple conversion pattern ----
    // Matches phrases like:
    //   "how many tablespoons in a cup"
    //   "convert 250 ml to cups"
    //   "what is 3 oz in grams"
    final convRx = RegExp(
      r"(?:how many|convert|what is|what's)\s+(\d+(?:\.\d+)?)?\s*(\w+)"
      r'\s+(?:in(?:\s+a)?|to)\s+(\w+)',
      caseSensitive: false,
    );
    final convMatch = convRx.firstMatch(lower);
    if (convMatch != null) {
      final amount = double.tryParse(convMatch.group(1) ?? '1') ?? 1.0;
      final fromUnit = convMatch.group(2) ?? '';
      final toUnit = convMatch.group(3) ?? '';
      if (fromUnit.isNotEmpty && toUnit.isNotEmpty) {
        final result = executeToolCall('convert_measurement', {
          'amount': amount.toString(),
          'from_unit': fromUnit,
          'to_unit': toUnit,
        });
        return RoutingResult(result, RoutingTier.local);
      }
    }

    // No local pattern matched — escalate to Tier 2
    return null;
  }

  // ---------------------------------------------------------------
  // Tier 2 — On-device CactusAgent tool routing
  // ---------------------------------------------------------------

  /// Sends [transcript] to the on-device model with all five tools.
  ///
  /// CactusAgent internally:
  ///   1. Formats the messages + tool schemas into a single prompt.
  ///   2. Generates a constrained grammar to force valid JSON output.
  ///   3. Parses the JSON and calls [parseAndExecuteTool].
  ///
  /// [CompletionResult.toolCalls] is a `List&lt;String&gt;` of the names of
  /// tools that were called.  If non-empty, the result has already been
  /// executed and [CompletionResult.result] holds the tool output.
  ///
  /// If the model returns no tool calls and only a short/uncertain text
  /// response, escalates to [_cloudFallback].
  Future<RoutingResult> _tryOnDeviceRouting(String transcript) async {
    const systemPrompt = 'You are Sous Chef, an intelligent kitchen assistant. '
        'You have 5 tools: set_named_timer, convert_measurement, scale_recipe, '
        'get_safe_cooking_temp, calculate_cook_time. '
        'Use tools when the request maps clearly to one or more of them. '
        'If the request does not match any tool, respond with plain cooking '
        'advice in 2 sentences or less. '
        'Never explain that you are an AI.';

    try {
      // completionWithTools runs: format prompt → infer → parse JSON → execute tool
      final result = await agent.completionWithTools(
        [
          ChatMessage(role: 'system', content: systemPrompt),
          ChatMessage(role: 'user', content: transcript),
        ],
        maxTokens: 300,
        temperature: 0.1, // low temperature for deterministic tool routing
      );

      // Tool was called — result.result already contains the tool output
      // (CactusAgent calls parseAndExecuteTool internally and stores output)
      if (result.toolCalls != null && result.toolCalls!.isNotEmpty) {
        final response = result.result ?? 'Tool executed.';
        return RoutingResult(response.trim(), RoutingTier.onDeviceTool);
      }

      // No tool call — evaluate the plain text response quality
      final textResponse = (result.result ?? '').trim();
      if (textResponse.length >= 30 &&
          !textResponse.toLowerCase().contains("i don't know") &&
          !textResponse.toLowerCase().contains("i'm not sure") &&
          !textResponse.toLowerCase().contains('cannot')) {
        return RoutingResult(textResponse, RoutingTier.onDeviceText);
      }

      // Response too short or uncertain — escalate to Tier 3
      return _cloudFallback(transcript);
    } catch (e) {
      // Model threw — escalate to cloud
      return _cloudFallback(transcript);
    }
  }

  // ---------------------------------------------------------------
  // Tier 3 — Anthropic Claude Haiku cloud fallback
  // ---------------------------------------------------------------

  /// Calls Anthropic's Messages API with Claude Haiku for open-ended
  /// cooking questions the on-device model cannot answer well.
  Future<RoutingResult> _cloudFallback(String transcript) async {
    try {
      final response = await http.post(
        Uri.parse('https://api.anthropic.com/v1/messages'),
        headers: {
          'Content-Type': 'application/json',
          'x-api-key': _anthropicApiKey,
          'anthropic-version': '2023-06-01',
        },
        body: jsonEncode({
          'model': 'claude-haiku-4-5',
          'max_tokens': 300,
          'system':
              'You are Sous Chef, a concise kitchen assistant. Answer cooking '
                  'questions in 2-3 sentences. Be practical and actionable.',
          'messages': [
            {'role': 'user', 'content': transcript},
          ],
        }),
      );

      if (response.statusCode == 200) {
        // Extract the first text content block from the response
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final text = (data['content'] as List<dynamic>)[0]['text'] as String;
        return RoutingResult(text, RoutingTier.cloud);
      } else {
        // Non-200 response — surface the status code to the user
        return RoutingResult(
          'Cloud unavailable (HTTP ${response.statusCode}). Check your API key.',
          RoutingTier.cloud,
        );
      }
    } catch (e) {
      // Network error, timeout, or JSON parse failure
      return RoutingResult(
        'Could not reach cloud: $e',
        RoutingTier.cloud,
      );
    }
  }
}
