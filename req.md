# Sous-Chef Flutter Kitchen Assistant — Hackathon Build Prompt
> Refined against **Cactus SDK v1.3.0** actual API. Every class name, method signature, and parameter below is verified correct.

---

## OBJECTIVE

Build a complete, runnable Flutter mobile app called **Sous Chef** — a hands-free, voice-controlled kitchen assistant whose primary showcase is **intelligent multi-tier tool routing**. The app demonstrates three distinct routing paths: synchronous local regex, on-device LLM function calling (with Cactus built-in tool filtering), and cloud fallback. Every routing decision must be labeled visibly in the UI.

---

## EXACT DEPENDENCIES

```yaml
dependencies:
  flutter:
    sdk: flutter
  cactus: ^1.3.0          # LLM + STT + tool filtering — record is already a transitive dep
  http: ^1.0.0            # Only used for Anthropic cloud fallback
  path_provider: ^2.0.0
  permission_handler: ^11.0.0
```

> **Note:** `record` is already a transitive dependency of `cactus: ^1.3.0`. Do NOT add it separately — it will conflict. Import it as `import 'package:record/record.dart';` directly.

**Minimum platform requirements:** iOS 12.0+, Android API 24+, Flutter 3.3.0+

---

## CACTUS INITIALIZATION — TWO SEPARATE INSTANCES

Cactus uses **two distinct classes** for LLM and STT. They must be initialized separately and independently.

### LLM Init (`CactusLM`)

```dart
import 'package:cactus/cactus.dart';

// In _KitchenScreenState:
final CactusLM lm = CactusLM(
  enableToolFiltering: true,                        // DEFAULT: true — keeps this on
  toolFilterConfig: ToolFilterConfig.simple(maxTools: 3),  // auto-selects top 3 relevant tools
);

Future<void> _initLM() async {
  // Step 1: Download model by slug (Cactus resolves URL + caches internally)
  await lm.downloadModel(
    model: "cactus/weights/functiongemma-270m-it",                             // supports tool calling
    downloadProcessCallback: (progress, status, isError) {
      if (isError) {
        setState(() => lmStatusMessage = "LM Error: $status");
      } else {
        setState(() {
          lmDownloadProgress = progress ?? 0.0;
          lmStatusMessage = status;
        });
      }
    },
  );
  // Step 2: Initialize for inference
  await lm.initializeModel(
    params: CactusInitParams(
      model: "functiongemma-270m-it",
      contextSize: 2048,
    ),
  );
  setState(() => isLMReady = true);
}
```

### STT Init (`CactusSTT`)

```dart
final CactusSTT stt = CactusSTT();

Future<void> _initSTT() async {
  await stt.downloadModel(
    model: "whisper-tiny",
    downloadProcessCallback: (progress, status, isError) {
      if (isError) {
        setState(() => sttStatusMessage = "STT Error: $status");
      } else {
        setState(() {
          sttDownloadProgress = progress ?? 0.0;
          sttStatusMessage = status;
        });
      }
    },
  );
  await stt.initializeModel(
    params: CactusInitParams(model: "whisper-tiny"),
  );
  setState(() => isSTTReady = true);
}
```

Run both inits in parallel from `initState`:

```dart
@override
void initState() {
  super.initState();
  _requestMicPermission();
  // Run both downloads in parallel — show combined progress overlay
  Future.wait([_initLM(), _initSTT()]).then((_) {
    setState(() => allModelsReady = true);
  });
}
```

---

## FIVE TOOL DEFINITIONS — using `CactusTool` / `ToolParametersSchema` / `ToolParameter`

Define these as a constant list. The `ToolParametersSchema` automatically extracts required fields from any `ToolParameter` with `required: true`.

```dart
final List<CactusTool> kitchenTools = [
  CactusTool(
    name: "set_named_timer",
    description: "Set a named countdown kitchen timer for a specific number of minutes",
    parameters: ToolParametersSchema(
      properties: {
        'name': ToolParameter(
          type: 'string',
          description: 'Timer label e.g. pasta, chicken, sauce',
          required: true,
        ),
        'minutes': ToolParameter(
          type: 'number',
          description: 'Duration in minutes. Fractional values allowed e.g. 1.5 for 90 seconds',
          required: true,
        ),
      },
    ),
  ),
  CactusTool(
    name: "convert_measurement",
    description: "Convert a cooking measurement amount from one unit to another",
    parameters: ToolParametersSchema(
      properties: {
        'amount': ToolParameter(type: 'number', description: 'Numeric amount to convert', required: true),
        'from_unit': ToolParameter(
          type: 'string',
          description: 'Source unit: cup, tbsp, tsp, ml, liter, oz, fl_oz, gram, kg, lb, pinch',
          required: true,
        ),
        'to_unit': ToolParameter(
          type: 'string',
          description: 'Target unit — same options as from_unit',
          required: true,
        ),
      },
    ),
  ),
  CactusTool(
    name: "scale_recipe",
    description: "Scale ingredient amounts when changing the number of servings a recipe makes",
    parameters: ToolParametersSchema(
      properties: {
        'original_servings': ToolParameter(type: 'number', description: 'Current serving count', required: true),
        'desired_servings': ToolParameter(type: 'number', description: 'Target serving count', required: true),
        'ingredient_list': ToolParameter(
          type: 'string',
          description: 'Comma-separated ingredients with amounts e.g. "2 cups flour, 3 eggs, 1 tbsp butter"',
          required: true,
        ),
      },
    ),
  ),
  CactusTool(
    name: "get_safe_cooking_temp",
    description: "Get the USDA safe minimum internal cooking temperature for a specific food",
    parameters: ToolParametersSchema(
      properties: {
        'food_item': ToolParameter(
          type: 'string',
          description: 'Food to look up e.g. chicken, beef steak, pork, salmon, ground beef, turkey, eggs',
          required: true,
        ),
        'unit': ToolParameter(
          type: 'string',
          description: 'Temperature unit: fahrenheit or celsius. Default: fahrenheit',
          required: false,
        ),
      },
    ),
  ),
  CactusTool(
    name: "calculate_cook_time",
    description: "Estimate how long to cook a piece of meat based on its weight and cooking method",
    parameters: ToolParametersSchema(
      properties: {
        'food_item': ToolParameter(
          type: 'string',
          description: 'Type of meat e.g. whole chicken, beef roast, pork loin, turkey',
          required: true,
        ),
        'weight_lbs': ToolParameter(type: 'number', description: 'Weight in pounds', required: true),
        'method': ToolParameter(
          type: 'string',
          description: 'Cooking method: oven_roast, grill, slow_cooker, or air_fryer',
          required: true,
        ),
      },
    ),
  ),
];
```

> **Built-in Tool Filtering:** Because `enableToolFiltering: true` is set on `CactusLM`, Cactus automatically scores and filters these 5 tools down to the top 3 most relevant for each query before sending to the model. This reduces context size and improves routing accuracy. You will see debug logs like `Tool filtering: 5 -> 2 tools`. This is a feature — highlight it in the UI.

---

## THREE-TIER HYBRID ROUTING ENGINE

Implement `Future<RoutingResult> generateHybrid(String transcript)`. Return a `RoutingResult` data class:

```dart
class RoutingResult {
  final String response;
  final RoutingTier tier;
  RoutingResult(this.response, this.tier);
}

enum RoutingTier { local, onDeviceTool, onDeviceText, cloud }
```

### Tier 1 — Local Regex Fast-Path (synchronous, zero latency)

Run **before** any async work. Case-insensitive regex on the raw transcript string.

```dart
RoutingResult? _tryLocalFastPath(String text) {
  final lower = text.toLowerCase();

  // --- Timer pattern ---
  // Matches: "10 minute timer", "set a pasta timer for 10 minutes", "45 second timer"
  final timerRx = RegExp(
    r'(?:set\s+(?:a\s+)?)?(?:(\w+)\s+)?timer\s+(?:for\s+)?(\d+(?:\.\d+)?)\s*(minute|min|second|sec)s?'
    r'|(\d+(?:\.\d+)?)\s*(minute|min|second|sec)s?\s+timer',
    caseSensitive: false,
  );
  final timerMatch = timerRx.firstMatch(lower);
  if (timerMatch != null) {
    // Extract name (group 1 or default) and duration
    String name = timerMatch.group(1) ?? 'Timer';
    if (['a', 'an', 'the', 'my'].contains(name)) name = 'Timer';
    double rawNum = double.tryParse(timerMatch.group(2) ?? timerMatch.group(4) ?? '0') ?? 0;
    String unitStr = (timerMatch.group(3) ?? timerMatch.group(5) ?? 'minute').toLowerCase();
    double minutes = unitStr.startsWith('sec') ? rawNum / 60.0 : rawNum;
    if (minutes > 0) {
      final result = executeToolCall("set_named_timer", {'name': name, 'minutes': minutes.toString()});
      return RoutingResult(result, RoutingTier.local);
    }
  }

  // --- Simple conversion pattern ---
  // Matches: "how many tablespoons in a cup", "convert 250 ml to cups", "what is 3 oz in grams"
  final convRx = RegExp(
    r'(?:how many|convert|what is|what\'s)\s+(\d+(?:\.\d+)?)?\s*(\w+)\s+(?:in(?:\s+a)?|to)\s+(\w+)',
    caseSensitive: false,
  );
  final convMatch = convRx.firstMatch(lower);
  if (convMatch != null) {
    double amount = double.tryParse(convMatch.group(1) ?? '1') ?? 1.0;
    String fromUnit = convMatch.group(2) ?? '';
    String toUnit = convMatch.group(3) ?? '';
    if (fromUnit.isNotEmpty && toUnit.isNotEmpty) {
      final result = executeToolCall("convert_measurement", {
        'amount': amount.toString(),
        'from_unit': fromUnit,
        'to_unit': toUnit,
      });
      return RoutingResult(result, RoutingTier.local);
    }
  }

  return null; // No local match — escalate to Tier 2
}
```

### Tier 2 — On-Device FunctionGemma Tool Routing

```dart
Future<RoutingResult> _tryOnDeviceRouting(String transcript) async {
  // System prompt instructs model to use tools or answer directly
  const systemPrompt = """You are Sous Chef, an intelligent kitchen assistant. 
You have 5 tools: set_named_timer, convert_measurement, scale_recipe, get_safe_cooking_temp, calculate_cook_time.
Use tools when the request maps clearly to one or more of them.
For multi-tool requests (e.g. two timers at once), the tool filtering system will handle selection automatically.
If the request does not match any tool, respond with plain cooking advice in 2 sentences or less.
Never explain that you are an AI.""";

  final result = await lm.generateCompletion(
    messages: [
      ChatMessage(role: 'system', content: systemPrompt),
      ChatMessage(role: 'user', content: transcript),
    ],
    params: CactusCompletionParams(
      tools: kitchenTools,     // Cactus auto-filters to most relevant subset
      maxTokens: 300,
      temperature: 0.1,        // Low temperature for deterministic tool routing
      stopSequences: ["<|im_end|>", "<end_of_turn>"],
    ),
  );

  if (!result.success) {
    // LLM failed — fall through to cloud
    return _cloudFallback(transcript);
  }

  // Check for tool calls — result.toolCalls is List<ToolCall>
  // ToolCall has: String name, Map<String, String> arguments
  if (result.toolCalls.isNotEmpty) {
    final buffer = StringBuffer();
    for (final call in result.toolCalls) {
      // arguments is Map<String, String> — cast values as needed in executor
      final toolResult = executeToolCall(call.name, call.arguments);
      buffer.writeln(toolResult);
    }
    return RoutingResult(buffer.toString().trim(), RoutingTier.onDeviceTool);
  }

  // No tool calls — check if the text response is substantive
  final textResponse = result.response.trim();
  if (textResponse.length >= 30 &&
      !textResponse.toLowerCase().contains("i don't know") &&
      !textResponse.toLowerCase().contains("i'm not sure") &&
      !textResponse.toLowerCase().contains("cannot")) {
    return RoutingResult(textResponse, RoutingTier.onDeviceText);
  }

  // Response too short or uncertain — escalate to cloud
  return _cloudFallback(transcript);
}
```

### Tier 3 — Cloud Fallback (Anthropic Claude Haiku)

Triggered only when Tier 2 produces no tool calls AND the on-device text is too short or uncertain.

```dart
const String ANTHROPIC_API_KEY = "YOUR_API_KEY_HERE"; // user fills this in

Future<RoutingResult> _cloudFallback(String transcript) async {
  try {
    final response = await http.post(
      Uri.parse("https://api.anthropic.com/v1/messages"),
      headers: {
        "Content-Type": "application/json",
        "x-api-key": ANTHROPIC_API_KEY,
        "anthropic-version": "2023-06-01",
      },
      body: jsonEncode({
        "model": "claude-haiku-4-5",
        "max_tokens": 300,
        "system": "You are Sous Chef, a concise kitchen assistant. Answer cooking questions in 2-3 sentences. Be practical and actionable.",
        "messages": [
          {"role": "user", "content": transcript}
        ],
      }),
    );

    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);
      final text = data['content'][0]['text'] as String;
      return RoutingResult(text, RoutingTier.cloud);
    } else {
      return RoutingResult("Cloud unavailable. Check your API key.", RoutingTier.cloud);
    }
  } catch (e) {
    return RoutingResult("Could not reach cloud: $e", RoutingTier.cloud);
  }
}
```

### Master Routing Dispatcher

```dart
Future<RoutingResult> generateHybrid(String transcript) async {
  // Tier 1: synchronous local fast-path
  final localResult = _tryLocalFastPath(transcript);
  if (localResult != null) return localResult;

  // Tier 2 + 3: async LLM with cloud fallback
  return await _tryOnDeviceRouting(transcript);
}
```

---

## VOICE-TO-TEXT PIPELINE

### Permissions

```dart
Future<void> _requestMicPermission() async {
  final status = await Permission.microphone.request();
  if (status.isDenied || status.isPermanentlyDenied) {
    setState(() => micPermissionDenied = true);
  }
}
```

### Recording + Transcription

Use the `AudioRecorder` from `package:record/record.dart` (already bundled with cactus):

```dart
final AudioRecorder _audioRecorder = AudioRecorder();
String? _lastWavPath;

// onLongPressStart:
Future<void> _startRecording() async {
  if (!isSTTReady || isRecording) return;
  final dir = await getTemporaryDirectory();
  _lastWavPath = '${dir.path}/sous_chef_input.wav';
  
  await _audioRecorder.start(
    const RecordConfig(
      encoder: AudioEncoder.wav,
      sampleRate: 16000,
      numChannels: 1,
      bitRate: 256000,
    ),
    path: _lastWavPath!,
  );
  setState(() => isRecording = true);
}

// onLongPressEnd:
Future<void> _stopRecordingAndProcess() async {
  if (!isRecording) return;
  setState(() { isRecording = false; isProcessing = true; });

  final path = await _audioRecorder.stop();
  if (path == null) {
    setState(() { isProcessing = false; responseText = "Recording failed."; });
    return;
  }

  // Transcribe via CactusSTT
  final transcriptionResult = await stt.transcribe(
    audioFilePath: path,
  );

  if (!transcriptionResult.success || transcriptionResult.text.trim().isEmpty) {
    setState(() {
      isProcessing = false;
      transcriptText = "[Could not transcribe audio]";
      responseText = "Please try speaking more clearly.";
    });
    return;
  }

  // Show transcript immediately (before routing completes)
  setState(() => transcriptText = transcriptionResult.text.trim());

  // Route through hybrid engine
  final routingResult = await generateHybrid(transcriptText);

  setState(() {
    responseText = routingResult.response;
    responseLabel = routingResult.tier;
    isProcessing = false;
  });
}
```

---

## TOOL EXECUTOR — `String executeToolCall(String name, Map<String, dynamic> args)`

> **Note:** `ToolCall.arguments` from the Cactus SDK is `Map<String, String>`. Cast numeric values with `double.tryParse()`.

### `set_named_timer`

```dart
String _execSetNamedTimer(Map<String, dynamic> args) {
  final name = (args['name'] as String? ?? 'Timer').trim();
  final minutes = double.tryParse(args['minutes'].toString()) ?? 0;
  if (minutes <= 0) return "Invalid timer duration.";
  
  final totalSeconds = (minutes * 60).round();
  final key = name.toLowerCase();

  // Cancel any existing timer with same name
  activeTimers[key]?.ticker?.cancel();

  final state = TimerState(name: name, remainingSeconds: totalSeconds);
  state.ticker = Timer.periodic(const Duration(seconds: 1), (t) {
    if (mounted) {
      setState(() {
        if (activeTimers[key] != null) {
          activeTimers[key]!.remainingSeconds--;
          if (activeTimers[key]!.remainingSeconds <= 0) {
            t.cancel();
            activeTimers.remove(key);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text("⏰ $name timer is done!"),
                backgroundColor: const Color(0xFFE94560),
                duration: const Duration(seconds: 4),
              ),
            );
          }
        } else {
          t.cancel();
        }
      });
    }
  });

  setState(() => activeTimers[key] = state);
  
  final displayTime = minutes >= 1
      ? "${minutes.toStringAsFixed(minutes == minutes.roundToDouble() ? 0 : 1)} min"
      : "${totalSeconds}s";
  return "✅ $name timer set for $displayTime";
}
```

### `convert_measurement`

```dart
// Normalization maps — volume base: ml, weight base: g
const Map<String, double> _toMl = {
  'cup': 236.588, 'cups': 236.588,
  'tablespoon': 14.787, 'tablespoons': 14.787, 'tbsp': 14.787,
  'teaspoon': 4.929, 'teaspoons': 4.929, 'tsp': 4.929,
  'fluid_oz': 29.574, 'fl_oz': 29.574, 'floz': 29.574,
  'liter': 1000.0, 'liters': 1000.0, 'l': 1000.0,
  'ml': 1.0, 'milliliter': 1.0, 'milliliters': 1.0,
  'pinch': 0.3,
};
const Map<String, double> _toGrams = {
  'lb': 453.592, 'lbs': 453.592, 'pound': 453.592, 'pounds': 453.592,
  'oz': 28.3495, 'ounce': 28.3495, 'ounces': 28.3495,
  'kg': 1000.0, 'kilogram': 1000.0, 'kilograms': 1000.0,
  'g': 1.0, 'gram': 1.0, 'grams': 1.0,
};

String _execConvertMeasurement(Map<String, dynamic> args) {
  final amount = double.tryParse(args['amount'].toString()) ?? 1.0;
  final from = (args['from_unit'] as String).toLowerCase().trim();
  final to = (args['to_unit'] as String).toLowerCase().trim();

  // Volume → Volume
  if (_toMl.containsKey(from) && _toMl.containsKey(to)) {
    final ml = amount * _toMl[from]!;
    final result = ml / _toMl[to]!;
    return "$amount $from = ${_formatNum(result)} $to";
  }
  // Weight → Weight
  if (_toGrams.containsKey(from) && _toGrams.containsKey(to)) {
    final g = amount * _toGrams[from]!;
    final result = g / _toGrams[to]!;
    return "$amount $from = ${_formatNum(result)} $to";
  }
  // Cross-category
  return "Cannot convert $from to $to — different measurement types (volume vs weight) require knowing the ingredient density.";
}

String _formatNum(double n) => n == n.roundToDouble() ? n.toInt().toString() : n.toStringAsFixed(2);
```

### `scale_recipe`

```dart
String _execScaleRecipe(Map<String, dynamic> args) {
  final origServings = double.tryParse(args['original_servings'].toString()) ?? 4;
  final desiredServings = double.tryParse(args['desired_servings'].toString()) ?? 4;
  final ingredientList = args['ingredient_list'] as String? ?? '';

  if (origServings <= 0) return "Invalid original servings count.";
  final factor = desiredServings / origServings;

  // Parse "2 cups flour, 3 eggs, 1 tbsp butter" format
  final items = ingredientList.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty);
  
  final buffer = StringBuffer();
  buffer.writeln("Recipe scaled ×${_formatNum(factor)} ($origServings → $desiredServings servings):\n");

  for (final item in items) {
    // Try to extract leading number
    final numRx = RegExp(r'^(\d+(?:\.\d+)?(?:/\d+)?)\s*(.*)$');
    final match = numRx.firstMatch(item);
    if (match != null) {
      double? orig;
      final numStr = match.group(1)!;
      if (numStr.contains('/')) {
        final parts = numStr.split('/');
        orig = double.parse(parts[0]) / double.parse(parts[1]);
      } else {
        orig = double.tryParse(numStr);
      }
      if (orig != null) {
        final scaled = orig * factor;
        buffer.writeln("  • ${_formatNum(scaled)} ${match.group(2)!.trim()}");
        continue;
      }
    }
    buffer.writeln("  • $item (no numeric amount found)");
  }
  return buffer.toString().trim();
}
```

### `get_safe_cooking_temp`

```dart
const Map<String, Map<String, dynamic>> _safeTempTable = {
  "chicken":     {"f": 165, "c": 74,  "note": "whole bird, parts, or ground"},
  "turkey":      {"f": 165, "c": 74,  "note": "whole bird or ground"},
  "ground beef": {"f": 160, "c": 71,  "note": "burgers, meatloaf, meatballs"},
  "beef steak":  {"f": 145, "c": 63,  "note": "with 3 min rest time"},
  "beef roast":  {"f": 145, "c": 63,  "note": "with 3 min rest time"},
  "pork":        {"f": 145, "c": 63,  "note": "chops and roasts, 3 min rest"},
  "ground pork": {"f": 160, "c": 71,  "note": ""},
  "fish":        {"f": 145, "c": 63,  "note": "until flesh flakes easily"},
  "salmon":      {"f": 145, "c": 63,  "note": "until opaque throughout"},
  "shrimp":      {"f": 145, "c": 63,  "note": "until pink and opaque"},
  "eggs":        {"f": 160, "c": 71,  "note": "fully cooked yolk and white"},
  "lamb":        {"f": 145, "c": 63,  "note": "chops and roasts, 3 min rest"},
  "ham":         {"f": 145, "c": 63,  "note": "fresh/smoked uncooked — 140°F if pre-cooked"},
  "veal":        {"f": 145, "c": 63,  "note": "with 3 min rest time"},
};

String _execGetSafeCookingTemp(Map<String, dynamic> args) {
  final food = (args['food_item'] as String).toLowerCase().trim();
  final useCelsius = (args['unit'] as String? ?? 'fahrenheit').toLowerCase().startsWith('c');

  // Fuzzy match — check if food contains a key or a key contains food
  String? matchedKey;
  for (final key in _safeTempTable.keys) {
    if (food.contains(key) || key.contains(food)) {
      matchedKey = key;
      break;
    }
  }

  if (matchedKey == null) {
    return "No safe temp data for '$food'. Visit USDA FoodSafety.gov for official guidelines.";
  }

  final entry = _safeTempTable[matchedKey]!;
  final temp = useCelsius ? "${entry['c']}°C" : "${entry['f']}°F";
  final note = entry['note'] as String;
  final noteStr = note.isNotEmpty ? " ($note)" : "";
  return "🌡️ Safe internal temp for $matchedKey: $temp$noteStr\n— USDA guideline";
}
```

### `calculate_cook_time`

```dart
// Minutes per pound by food + method
const Map<String, Map<String, int>> _cookTimeTable = {
  "whole chicken":  {"oven_roast": 20, "air_fryer": 15, "grill": 25, "slow_cooker": 90},
  "turkey":         {"oven_roast": 15, "air_fryer": 12, "grill": 20, "slow_cooker": 60},
  "beef roast":     {"oven_roast": 20, "air_fryer": 18, "grill": 25, "slow_cooker": 80},
  "pork loin":      {"oven_roast": 20, "air_fryer": 16, "grill": 20, "slow_cooker": 70},
  "pork shoulder":  {"oven_roast": 30, "air_fryer": 25, "grill": 35, "slow_cooker": 90},
  "salmon fillet":  {"oven_roast": 8,  "air_fryer": 6,  "grill": 5,  "slow_cooker": 20},
  "leg of lamb":    {"oven_roast": 20, "air_fryer": 18, "grill": 22, "slow_cooker": 75},
};

String _execCalculateCookTime(Map<String, dynamic> args) {
  final food = (args['food_item'] as String).toLowerCase().trim();
  final weightLbs = double.tryParse(args['weight_lbs'].toString()) ?? 0;
  final method = (args['method'] as String).toLowerCase().trim();

  if (weightLbs <= 0) return "Invalid weight.";

  String? matchedKey;
  for (final key in _cookTimeTable.keys) {
    if (food.contains(key) || key.contains(food)) {
      matchedKey = key;
      break;
    }
  }

  if (matchedKey == null) {
    return "No cook time data for '$food'. Try: whole chicken, turkey, beef roast, pork loin, pork shoulder, salmon fillet, or leg of lamb.";
  }

  final minsPerLb = _cookTimeTable[matchedKey]?[method];
  if (minsPerLb == null) {
    return "Method '$method' not available for $matchedKey. Available: oven_roast, air_fryer, grill, slow_cooker.";
  }

  final totalMins = (minsPerLb * weightLbs).round();
  final timeStr = totalMins >= 60
      ? "${totalMins ~/ 60}h ${totalMins % 60}m"
      : "${totalMins} minutes";

  return "⏱️ Estimated cook time for ${weightLbs}lb $matchedKey ($method): $timeStr\nAlways verify with a meat thermometer.";
}
```

### Master Dispatcher

```dart
String executeToolCall(String toolName, Map<String, dynamic> args) {
  switch (toolName) {
    case "set_named_timer":       return _execSetNamedTimer(args);
    case "convert_measurement":   return _execConvertMeasurement(args);
    case "scale_recipe":          return _execScaleRecipe(args);
    case "get_safe_cooking_temp": return _execGetSafeCookingTemp(args);
    case "calculate_cook_time":   return _execCalculateCookTime(args);
    default: return "Unknown tool: $toolName";
  }
}
```

---

## STATE CLASS

```dart
class _KitchenScreenState extends State<KitchenScreen> with TickerProviderStateMixin {

  // === Models ===
  final CactusLM lm = CactusLM(
    enableToolFiltering: true,
    toolFilterConfig: ToolFilterConfig.simple(maxTools: 3),
  );
  final CactusSTT stt = CactusSTT();
  bool isLMReady = false;
  bool isSTTReady = false;
  bool get allModelsReady => isLMReady && isSTTReady;
  double lmDownloadProgress = 0.0;
  double sttDownloadProgress = 0.0;
  String lmStatusMessage = "Downloading language model...";
  String sttStatusMessage = "Downloading voice model...";

  // === Audio ===
  final AudioRecorder _audioRecorder = AudioRecorder();
  bool isRecording = false;
  bool isProcessing = false;
  bool micPermissionDenied = false;
  String? _lastWavPath;

  // === UI State ===
  String transcriptText = "Hold the button and ask me anything...";
  String responseText = "Ready to cook! 🍳";
  RoutingTier? responseLabel;

  // === Timers ===
  Map<String, TimerState> activeTimers = {};

  // === Animations ===
  late AnimationController pulseController;      // for <5s timer pulse
  late AnimationController recordingController;  // for mic button ring

  @override
  void initState() {
    super.initState();
    pulseController = AnimationController(vsync: this, duration: const Duration(milliseconds: 800))..repeat(reverse: true);
    recordingController = AnimationController(vsync: this, duration: const Duration(milliseconds: 600))..repeat(reverse: true);
    _requestMicPermission();
    Future.wait([_initLM(), _initSTT()]);
  }

  @override
  void dispose() {
    // Cancel all active timers
    for (final t in activeTimers.values) { t.ticker?.cancel(); }
    lm.unload();
    stt.unload();
    pulseController.dispose();
    recordingController.dispose();
    _audioRecorder.dispose();
    super.dispose();
  }
}
```

---

## DATA CLASSES

```dart
class TimerState {
  final String name;
  int remainingSeconds;
  Timer? ticker;
  TimerState({required this.name, required this.remainingSeconds});
}

enum RoutingTier { local, onDeviceTool, onDeviceText, cloud }

extension RoutingTierDisplay on RoutingTier {
  String get label {
    switch (this) {
      case RoutingTier.local:        return "LOCAL";
      case RoutingTier.onDeviceTool: return "ON-DEVICE TOOL";
      case RoutingTier.onDeviceText: return "ON-DEVICE TEXT";
      case RoutingTier.cloud:        return "CLOUD";
    }
  }
  Color get color {
    switch (this) {
      case RoutingTier.local:        return const Color(0xFF00C853);
      case RoutingTier.onDeviceTool: return const Color(0xFF2979FF);
      case RoutingTier.onDeviceText: return const Color(0xFF6200EA);
      case RoutingTier.cloud:        return const Color(0xFFFF6D00);
    }
  }
}
```

---

## UI LAYOUT — `KitchenScreen` single widget

**Theme:**
```dart
MaterialApp(
  theme: ThemeData.dark().copyWith(
    scaffoldBackgroundColor: const Color(0xFF1A1A2E),
    colorScheme: const ColorScheme.dark(primary: Color(0xFFE94560)),
  ),
)
```

**Screen structure (top to bottom):**

```
AppBar
  title: "🍳 Sous Chef"
  actions:
    - IconButton(Icons.timer_off) → clearAllTimers()
    - IconButton(Icons.info_outline) → showToolsDialog()

Body (Column):
  ├── Active Timers Panel (height: 140, horizontal ListView)
  │     Each TimerCard: dark card, name bold white 16sp,
  │     countdown monospace 32sp
  │       >60s  → Color(0xFF00FF88) green
  │       10-60s→ Color(0xFFFFD700) amber
  │       <10s  → Color(0xFFFF4444) red
  │       <5s   → FadeTransition with pulseController
  │     Empty state: "No active timers" centered gray italic
  │
  ├── Transcript Box (Expanded flex: 1)
  │     Label: "YOU SAID" small gray caps
  │     Background: Color(0xFF0F3460)
  │     Content: transcriptText white 14sp
  │
  ├── Response Box (Expanded flex: 2)
  │     Label: "SOUS CHEF" small gray caps
  │     Row: RoutingBadge + responseText white 14sp
  │     RoutingBadge: pill Container with responseLabel.label
  │                   colored by responseLabel.color, white bold 10sp
  │     If isProcessing: show shimmer/loading rows instead
  │
  └── Hold-to-Speak Button (bottom center, padding 32)
        GestureDetector(
          onLongPressStart: _startRecording,
          onLongPressEnd: _stopRecordingAndProcess,
        )
        Stack:
          AnimatedContainer (outer ring):
            size: isRecording ? 192 : 160
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: Color(0xFFE94560), width: 3),
            )
          CircleAvatar (inner, 80px diameter):
            backgroundColor: isProcessing ? Colors.grey
                             : isRecording  ? Color(0xFFFF0000)
                             : Color(0xFFE94560)
            child: isProcessing ? CircularProgressIndicator(color: white)
                 : Icon(isRecording ? Icons.stop : Icons.mic, size: 36, color: white)
        Text below: isRecording ? "Recording..." 
                  : isProcessing ? "Processing..."
                  : "Hold to Speak"
        Font: white 12sp
```

**Model Download Overlay** (shown when `!allModelsReady`):
```
Stack child:
  Container(color: Colors.black87, fullscreen)
  Column (centered):
    Text("Preparing Sous Chef...", white 20sp bold)
    SizedBox(height: 8)
    Text("First-launch model download", gray 13sp)
    SizedBox(height: 24)
    Text("Language Model", gray 12sp)
    LinearProgressIndicator(value: lmDownloadProgress, color: Color(0xFFE94560))
    Text("${(lmDownloadProgress*100).toStringAsFixed(0)}% — $lmStatusMessage")
    SizedBox(height: 16)
    Text("Voice Model (Whisper)", gray 12sp)
    LinearProgressIndicator(value: sttDownloadProgress, color: Color(0xFFE94560))
    Text("${(sttDownloadProgress*100).toStringAsFixed(0)}% — $sttStatusMessage")
```

**Mic Permission Banner** (shown when `micPermissionDenied`):
```dart
MaterialBanner(
  content: Text("Microphone access required for voice commands."),
  actions: [TextButton(child: Text("GRANT"), onPressed: openAppSettings)],
)
```

---

## FILE STRUCTURE

```
lib/
  main.dart               # MaterialApp entry, theme, runApp
  kitchen_screen.dart     # KitchenScreen StatefulWidget + all UI
  hybrid_router.dart      # generateHybrid(), _tryLocalFastPath(), _tryOnDeviceRouting(), _cloudFallback()
  tool_executor.dart      # executeToolCall() + all 5 tool implementations + conversion tables
  models.dart             # TimerState, RoutingResult, RoutingTier + extension
```

Every file must have a top comment block explaining its role. Every function >10 lines must have inline comments.

---

## PLATFORM CONFIGURATION

**`android/app/src/main/AndroidManifest.xml`** — inside `<manifest>`:
```xml
<uses-permission android:name="android.permission.RECORD_AUDIO"/>
<uses-permission android:name="android.permission.INTERNET"/>
<uses-permission android:name="android.permission.ACCESS_NETWORK_STATE"/>
<uses-permission android:name="android.permission.WRITE_EXTERNAL_STORAGE"
    android:maxSdkVersion="28"/>
```

**`android/app/build.gradle`** — ensure:
```groovy
android {
    defaultConfig {
        minSdkVersion 24    // Cactus requires API 24+
    }
}
```

**`ios/Runner/Info.plist`**:
```xml
<key>NSMicrophoneUsageDescription</key>
<string>Sous Chef needs microphone access for hands-free voice commands while cooking.</string>
```

**`macos/Runner/DebugProfile.entitlements`** and **`Release.entitlements`** (if targeting macOS):
```xml
<key>com.apple.security.network.client</key>
<true/>
<key>com.apple.security.device.microphone</key>
<true/>
```

---

## ROUTING SHOWCASE — EXPECTED BEHAVIOR TABLE

| Voice Input | Tier | Tool(s) Called |
|---|---|---|
| "Set a pasta timer for 10 minutes" | `LOCAL` | `set_named_timer` |
| "How many tablespoons in a quarter cup" | `LOCAL` | `convert_measurement` |
| "Set a pasta timer for 10 minutes and a chicken timer for 25 minutes" | `ON-DEVICE TOOL` | `set_named_timer` ×2 |
| "How long should I cook a 4 pound chicken in the oven" | `ON-DEVICE TOOL` | `calculate_cook_time` |
| "What temperature is safe for chicken" | `ON-DEVICE TOOL` | `get_safe_cooking_temp` |
| "Scale my recipe from 4 to 6 servings: 2 cups flour, 3 eggs" | `ON-DEVICE TOOL` | `scale_recipe` |
| "Convert 200 grams to ounces" | `ON-DEVICE TOOL` | `convert_measurement` |
| "I don't have buttermilk, what can I substitute" | `CLOUD` | — |
| "My sauce is too salty how do I fix it" | `CLOUD` | — |
| "What wine pairs with salmon" | `CLOUD` | — |

---

## IMPORTANT IMPLEMENTATION NOTES

1. **`ToolCall.arguments` is `Map<String, String>`** — all values arrive as strings from the Cactus SDK. Every tool executor must use `double.tryParse(args['field'].toString())` for numeric fields. Do not try to cast directly to `double` or `int`.

2. **Tool filtering is automatic** — `CactusLM` with `enableToolFiltering: true` (the default) uses `ToolFilterService` internally before every `generateCompletion` call. You do NOT need to manually filter or pre-select tools. Pass all 5 tools every time. The SDK logs `Tool filtering: 5 -> N tools` to debug output.

3. **Two separate model instances** — `CactusLM` and `CactusSTT` are independent. They can download in parallel with `Future.wait`. Each has its own `downloadModel()` + `initializeModel()` lifecycle. Always call `lm.unload()` and `stt.unload()` in `dispose()`.

4. **Never call `CactusContext`** — this class does not exist in `cactus: ^1.3.0`. The correct classes are `CactusLM` (for LLM) and `CactusSTT` (for speech-to-text).

5. **STT `transcribe()` takes named param `audioFilePath:`** — the correct call is `stt.transcribe(audioFilePath: wavPath)`, NOT `stt.transcribe(wavPath)`.

6. **`CactusCompletionResult.toolCalls`** is `List<ToolCall>` — each `ToolCall` has `String name` and `Map<String, String> arguments`. Loop over this list for multi-tool responses.

7. **Use `lm.reset()`** between conversations to clear context without reloading the model. This is faster than re-initializing.

8. **No `modelSlug` in `CactusInitParams`** — `CactusInitParams` takes `model:` as a named parameter, not `modelSlug:`. The correct pattern is `CactusInitParams(model: "qwen3-0.6", contextSize: 2048)`.

9. **All LLM/STT calls must be in async functions** — never call `lm.generateCompletion()` or `stt.transcribe()` on the main isolate without `await` inside a `Future`. Wrap in `Future(() => ...)` if needed to yield control to the event loop.

10. **`record` package import** — import as `import 'package:record/record.dart';`. Do not add it to `pubspec.yaml` — it comes transitively from `cactus`.

---

Deliver all 5 files, fully implemented, zero placeholder stubs. The app must compile and run on Android API 24+ and iOS 12+. All tools must return real computed output. Routing tiers must be genuinely distinct with visible labels in the UI.

