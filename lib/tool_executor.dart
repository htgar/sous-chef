// tool_executor.dart
// ============================================================
// Implements all five kitchen tools for the Sous Chef routing engine.
//
// Architecture:
//   - Individual ToolExecutor subclasses (ConvertMeasurementExecutor,
//     ScaleRecipeExecutor, GetSafeCookingTempExecutor,
//     CalculateCookTimeExecutor) handle stateless computation.
//
//   - SetNamedTimerExecutor is also a ToolExecutor registered on the
//     CactusAgent so the on-device model can call it. It receives
//     callbacks to mutate the host widget's timer state.
//
//   - ToolExecutorMixin is applied to _KitchenScreenState. It provides:
//       * registerToolsOn(agent) — registers all 5 tools on CactusAgent
//       * dispatchToolCall(name, args) — sync dispatcher used by Tier-1
//         fast-path and by kitchen_screen's executeToolCall() override.
//
// Tools:
//   1. set_named_timer        — starts a live countdown timer
//   2. convert_measurement    — volume and weight unit conversion
//   3. scale_recipe           — scales ingredients by serving ratio
//   4. get_safe_cooking_temp  — USDA safe internal temp lookup
//   5. calculate_cook_time    — estimated cook time by weight+method
// ============================================================

import 'dart:async';
import 'package:cactus/cactus.dart';
import 'package:flutter/material.dart';
import 'models.dart';

// ------------------------------------------------------------------
// Conversion tables
// ------------------------------------------------------------------

/// Volume units normalised to millilitres.
const Map<String, double> _toMl = {
  'cup': 236.588,
  'cups': 236.588,
  'tablespoon': 14.787,
  'tablespoons': 14.787,
  'tbsp': 14.787,
  'teaspoon': 4.929,
  'teaspoons': 4.929,
  'tsp': 4.929,
  'fluid_oz': 29.574,
  'fl_oz': 29.574,
  'floz': 29.574,
  'liter': 1000.0,
  'liters': 1000.0,
  'l': 1000.0,
  'ml': 1.0,
  'milliliter': 1.0,
  'milliliters': 1.0,
  'pinch': 0.3,
};

/// Weight units normalised to grams.
const Map<String, double> _toGrams = {
  'lb': 453.592,
  'lbs': 453.592,
  'pound': 453.592,
  'pounds': 453.592,
  'oz': 28.3495,
  'ounce': 28.3495,
  'ounces': 28.3495,
  'kg': 1000.0,
  'kilogram': 1000.0,
  'kilograms': 1000.0,
  'g': 1.0,
  'gram': 1.0,
  'grams': 1.0,
};

/// USDA safe minimum internal temperatures.
const Map<String, Map<String, dynamic>> _safeTempTable = {
  'chicken': {'f': 165, 'c': 74, 'note': 'whole bird, parts, or ground'},
  'turkey': {'f': 165, 'c': 74, 'note': 'whole bird or ground'},
  'ground beef': {'f': 160, 'c': 71, 'note': 'burgers, meatloaf, meatballs'},
  'beef steak': {'f': 145, 'c': 63, 'note': 'with 3 min rest time'},
  'beef roast': {'f': 145, 'c': 63, 'note': 'with 3 min rest time'},
  'pork': {'f': 145, 'c': 63, 'note': 'chops and roasts, 3 min rest'},
  'ground pork': {'f': 160, 'c': 71, 'note': ''},
  'fish': {'f': 145, 'c': 63, 'note': 'until flesh flakes easily'},
  'salmon': {'f': 145, 'c': 63, 'note': 'until opaque throughout'},
  'shrimp': {'f': 145, 'c': 63, 'note': 'until pink and opaque'},
  'eggs': {'f': 160, 'c': 71, 'note': 'fully cooked yolk and white'},
  'lamb': {'f': 145, 'c': 63, 'note': 'chops and roasts, 3 min rest'},
  'ham': {
    'f': 145,
    'c': 63,
    'note': 'fresh/smoked uncooked \u2014 140\u00b0F if pre-cooked'
  },
  'veal': {'f': 145, 'c': 63, 'note': 'with 3 min rest time'},
};

/// Minutes per pound by food item and cooking method.
const Map<String, Map<String, int>> _cookTimeTable = {
  'whole chicken': {
    'oven_roast': 20,
    'air_fryer': 15,
    'grill': 25,
    'slow_cooker': 90,
  },
  'turkey': {
    'oven_roast': 15,
    'air_fryer': 12,
    'grill': 20,
    'slow_cooker': 60,
  },
  'beef roast': {
    'oven_roast': 20,
    'air_fryer': 18,
    'grill': 25,
    'slow_cooker': 80,
  },
  'pork loin': {
    'oven_roast': 20,
    'air_fryer': 16,
    'grill': 20,
    'slow_cooker': 70,
  },
  'pork shoulder': {
    'oven_roast': 30,
    'air_fryer': 25,
    'grill': 35,
    'slow_cooker': 90,
  },
  'salmon fillet': {
    'oven_roast': 8,
    'air_fryer': 6,
    'grill': 5,
    'slow_cooker': 20,
  },
  'leg of lamb': {
    'oven_roast': 20,
    'air_fryer': 18,
    'grill': 22,
    'slow_cooker': 75,
  },
};

// ------------------------------------------------------------------
// Helper — format a double without trailing ".0"
// ------------------------------------------------------------------
String formatNum(double n) =>
    n == n.roundToDouble() ? n.toInt().toString() : n.toStringAsFixed(2);

// ------------------------------------------------------------------
// SetNamedTimerExecutor
// ------------------------------------------------------------------

/// ToolExecutor for set_named_timer.
/// Receives callbacks so it can mutate the host widget's timer state
/// when called by CactusAgent.completionWithTools (Tier-2 path).
class SetNamedTimerExecutor extends ToolExecutor {
  final Function(String key, TimerState state) onTimerCreated;
  final Function(String key) onTimerCancelled;

  SetNamedTimerExecutor({
    required this.onTimerCreated,
    required this.onTimerCancelled,
  });

  @override
  Future<dynamic> execute(Map<String, dynamic> args) async {
    // Parse name — strip filler articles
    String name = (args['name'] as String? ?? 'Timer').trim();
    if (['a', 'an', 'the', 'my'].contains(name.toLowerCase())) {
      name = 'Timer';
    }

    // Values from the model arrive as Strings — parse numerics carefully
    final minutes = double.tryParse(args['minutes'].toString()) ?? 0;
    if (minutes <= 0) return 'Invalid timer duration.';

    final totalSeconds = (minutes * 60).round();
    final key = name.toLowerCase();

    // Signal to host state: cancel prior timer with same name if any
    onTimerCancelled(key);

    // Create the timer state — ticker will be replaced by onTimerCreated
    final timerState = TimerState(name: name, remainingSeconds: totalSeconds);
    onTimerCreated(key, timerState);

    // Human-friendly time label for the response text
    final displayTime = minutes >= 1
        ? '${minutes.toStringAsFixed(minutes == minutes.roundToDouble() ? 0 : 1)} min'
        : '${totalSeconds}s';
    return '\u2705 $name timer set for $displayTime';
  }
}

// ------------------------------------------------------------------
// ConvertMeasurementExecutor
// ------------------------------------------------------------------

/// ToolExecutor for convert_measurement — stateless volume/weight math.
class ConvertMeasurementExecutor extends ToolExecutor {
  @override
  Future<dynamic> execute(Map<String, dynamic> args) async {
    final amount = double.tryParse(args['amount'].toString()) ?? 1.0;
    final from = (args['from_unit'] as String).toLowerCase().trim();
    final to = (args['to_unit'] as String).toLowerCase().trim();

    // Volume → Volume path
    if (_toMl.containsKey(from) && _toMl.containsKey(to)) {
      final ml = amount * _toMl[from]!;
      final result = ml / _toMl[to]!;
      return '$amount $from = ${formatNum(result)} $to';
    }

    // Weight → Weight path
    if (_toGrams.containsKey(from) && _toGrams.containsKey(to)) {
      final g = amount * _toGrams[from]!;
      final result = g / _toGrams[to]!;
      return '$amount $from = ${formatNum(result)} $to';
    }

    // Cross-category conversion not possible without density
    return 'Cannot convert $from to $to \u2014 different measurement types '
        '(volume vs weight) require knowing the ingredient density.';
  }
}

// ------------------------------------------------------------------
// ScaleRecipeExecutor
// ------------------------------------------------------------------

/// ToolExecutor for scale_recipe — stateless arithmetic on ingredients.
class ScaleRecipeExecutor extends ToolExecutor {
  @override
  Future<dynamic> execute(Map<String, dynamic> args) async {
    final origServings =
        double.tryParse(args['original_servings'].toString()) ?? 4;
    final desiredServings =
        double.tryParse(args['desired_servings'].toString()) ?? 4;
    final ingredientList = args['ingredient_list'] as String? ?? '';

    if (origServings <= 0) return 'Invalid original servings count.';
    final factor = desiredServings / origServings;

    // Parse comma-separated ingredient list
    final items = ingredientList
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty);

    final buffer = StringBuffer();
    buffer.writeln(
        'Recipe scaled \u00d7${formatNum(factor)} ($origServings \u2192 $desiredServings servings):\n');

    for (final item in items) {
      // Try to extract a leading number (integer, decimal, or fraction like "1/2")
      final numRx = RegExp(r'^(\d+(?:\.\d+)?(?:/\d+)?)\s*(.*)$');
      final match = numRx.firstMatch(item);
      if (match != null) {
        double? orig;
        final numStr = match.group(1)!;
        if (numStr.contains('/')) {
          // Handle fractions e.g. "1/2 cup"
          final parts = numStr.split('/');
          orig = double.parse(parts[0]) / double.parse(parts[1]);
        } else {
          orig = double.tryParse(numStr);
        }
        if (orig != null) {
          final scaled = orig * factor;
          buffer.writeln(
              '  \u2022 ${formatNum(scaled)} ${match.group(2)!.trim()}');
          continue;
        }
      }
      buffer.writeln('  \u2022 $item (no numeric amount found)');
    }
    return buffer.toString().trim();
  }
}

// ------------------------------------------------------------------
// GetSafeCookingTempExecutor
// ------------------------------------------------------------------

/// ToolExecutor for get_safe_cooking_temp — USDA table lookup.
class GetSafeCookingTempExecutor extends ToolExecutor {
  @override
  Future<dynamic> execute(Map<String, dynamic> args) async {
    final food = (args['food_item'] as String).toLowerCase().trim();
    final useCelsius =
        (args['unit'] as String? ?? 'fahrenheit').toLowerCase().startsWith('c');

    // Fuzzy key lookup — match if query contains key or key contains query
    String? matchedKey;
    for (final key in _safeTempTable.keys) {
      if (food.contains(key) || key.contains(food)) {
        matchedKey = key;
        break;
      }
    }

    if (matchedKey == null) {
      return "No safe temp data for '$food'. "
          'Visit USDA FoodSafety.gov for official guidelines.';
    }

    final entry = _safeTempTable[matchedKey]!;
    final temp = useCelsius ? "${entry['c']}\u00b0C" : "${entry['f']}\u00b0F";
    final note = entry['note'] as String;
    final noteStr = note.isNotEmpty ? ' ($note)' : '';
    return '\ud83c\udf21\ufe0f Safe internal temp for $matchedKey: $temp$noteStr\n\u2014 USDA guideline';
  }
}

// ------------------------------------------------------------------
// CalculateCookTimeExecutor
// ------------------------------------------------------------------

/// ToolExecutor for calculate_cook_time — minutes-per-pound table lookup.
class CalculateCookTimeExecutor extends ToolExecutor {
  @override
  Future<dynamic> execute(Map<String, dynamic> args) async {
    final food = (args['food_item'] as String).toLowerCase().trim();
    final weightLbs = double.tryParse(args['weight_lbs'].toString()) ?? 0;
    final method = (args['method'] as String).toLowerCase().trim();

    if (weightLbs <= 0) return 'Invalid weight.';

    // Fuzzy key lookup
    String? matchedKey;
    for (final key in _cookTimeTable.keys) {
      if (food.contains(key) || key.contains(food)) {
        matchedKey = key;
        break;
      }
    }

    if (matchedKey == null) {
      return "No cook time data for '$food'. "
          'Try: whole chicken, turkey, beef roast, pork loin, '
          'pork shoulder, salmon fillet, or leg of lamb.';
    }

    final minsPerLb = _cookTimeTable[matchedKey]?[method];
    if (minsPerLb == null) {
      return "Method '$method' not available for $matchedKey. "
          'Available: oven_roast, air_fryer, grill, slow_cooker.';
    }

    final totalMins = (minsPerLb * weightLbs).round();
    final timeStr = totalMins >= 60
        ? '${totalMins ~/ 60}h ${totalMins % 60}m'
        : '$totalMins minutes';

    return '\u23f1\ufe0f Estimated cook time for ${weightLbs}lb $matchedKey ($method): $timeStr\n'
        'Always verify with a meat thermometer.';
  }
}

// ------------------------------------------------------------------
// ToolExecutorMixin
// ------------------------------------------------------------------

/// Mixin applied to _KitchenScreenState.
///
/// Provides:
///   [registerToolsOn]   — registers all 5 tools on a [CactusAgent]
///   [dispatchToolCall]  — synchronous tool dispatcher for the Tier-1
///                         fast-path (timers are created with setState)
///
/// Requires the host State to expose [activeTimers].
mixin ToolExecutorMixin<T extends StatefulWidget> on State<T> {
  /// Per-timer state keyed by lowercased timer name.
  Map<String, TimerState> get activeTimers;

  // ------------------------------------------------------------------
  // dispatchToolCall — synchronous dispatcher used by Tier-1 fast-path
  // ------------------------------------------------------------------

  /// Executes [toolName] with [args] directly (no LLM involved).
  /// Timer creation happens synchronously here with setState; all other
  /// tools are pure computations that return a result string immediately.
  String dispatchToolCall(String toolName, Map<String, dynamic> args) {
    switch (toolName) {
      case 'set_named_timer':
        return _execSetNamedTimer(args);
      case 'convert_measurement':
        // Delegate to stateless executor (synchronous await is safe for
        // Future that completes immediately without async suspension)
        return _runSync(() => ConvertMeasurementExecutor().execute(args));
      case 'scale_recipe':
        return _runSync(() => ScaleRecipeExecutor().execute(args));
      case 'get_safe_cooking_temp':
        return _runSync(() => GetSafeCookingTempExecutor().execute(args));
      case 'calculate_cook_time':
        return _runSync(() => CalculateCookTimeExecutor().execute(args));
      default:
        return 'Unknown tool: $toolName';
    }
  }

  /// Helper: runs a `Future&lt;dynamic&gt;` that resolves synchronously
  /// (no async I/O) and returns its string value.
  String _runSync(Future<dynamic> Function() fn) {
    String result = 'Error';
    fn().then((v) => result = v.toString());
    return result;
  }

  // ------------------------------------------------------------------
  // _execSetNamedTimer — used by dispatchToolCall (Tier-1 + Tier-2 sync)
  // ------------------------------------------------------------------

  /// Creates a named countdown timer and wires it into [activeTimers].
  /// This is the authoritative implementation — [SetNamedTimerExecutor]
  /// (used by the agent) delegates its callbacks here.
  String _execSetNamedTimer(Map<String, dynamic> args) {
    String name = (args['name'] as String? ?? 'Timer').trim();
    if (['a', 'an', 'the', 'my'].contains(name.toLowerCase())) {
      name = 'Timer';
    }

    final minutes = double.tryParse(args['minutes'].toString()) ?? 0;
    if (minutes <= 0) return 'Invalid timer duration.';

    final totalSeconds = (minutes * 60).round();
    final key = name.toLowerCase();

    // Cancel any existing timer with the same name
    activeTimers[key]?.ticker?.cancel();

    final timerState = TimerState(name: name, remainingSeconds: totalSeconds);

    // Periodic ticker decrements the counter; fires SnackBar when done
    timerState.ticker = Timer.periodic(const Duration(seconds: 1), (t) {
      if (mounted) {
        setState(() {
          if (activeTimers[key] != null) {
            activeTimers[key]!.remainingSeconds--;
            if (activeTimers[key]!.remainingSeconds <= 0) {
              t.cancel();
              final label = activeTimers[key]!.name;
              activeTimers.remove(key);
              // Show a snack-bar notification when the timer finishes
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text('\u23f0 $label timer is done!'),
                  backgroundColor: const Color(0xFFE94560),
                  duration: const Duration(seconds: 4),
                ),
              );
            }
          } else {
            // Timer was cleared externally — stop ticker
            t.cancel();
          }
        });
      }
    });

    setState(() => activeTimers[key] = timerState);

    // Build a human-friendly duration label for the response
    final displayTime = minutes >= 1
        ? '${minutes.toStringAsFixed(minutes == minutes.roundToDouble() ? 0 : 1)} min'
        : '${totalSeconds}s';
    return '\u2705 $name timer set for $displayTime';
  }

  // ------------------------------------------------------------------
  // registerToolsOn — registers all 5 executors on a CactusAgent
  // ------------------------------------------------------------------

  /// Register all five kitchen tools on [agent].
  /// Must be called after [agent.init()] completes.
  void registerToolsOn(CactusAgent agent) {
    // Tool 1 — set_named_timer
    // Uses callbacks to wire state mutations back to this State object.
    agent.addTool(
      'set_named_timer',
      SetNamedTimerExecutor(
        onTimerCreated: (key, state) {
          // Override the placeholder ticker with one that drives setState
          state.ticker?.cancel();
          state.ticker = Timer.periodic(const Duration(seconds: 1), (t) {
            if (mounted) {
              setState(() {
                if (activeTimers[key] != null) {
                  activeTimers[key]!.remainingSeconds--;
                  if (activeTimers[key]!.remainingSeconds <= 0) {
                    t.cancel();
                    final label = activeTimers[key]!.name;
                    activeTimers.remove(key);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('\u23f0 $label timer is done!'),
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
        },
        onTimerCancelled: (key) {
          activeTimers[key]?.ticker?.cancel();
          setState(() => activeTimers.remove(key));
        },
      ),
      'Set a named countdown kitchen timer for a specific number of minutes',
      {
        'name': Parameter(
          type: 'string',
          description: 'Timer label e.g. pasta, chicken, sauce',
          required: true,
        ),
        'minutes': Parameter(
          type: 'number',
          description:
              'Duration in minutes. Fractional values allowed e.g. 1.5',
          required: true,
        ),
      },
    );

    // Tool 2 — convert_measurement
    agent.addTool(
      'convert_measurement',
      ConvertMeasurementExecutor(),
      'Convert a cooking measurement amount from one unit to another',
      {
        'amount': Parameter(
          type: 'number',
          description: 'Numeric amount to convert',
          required: true,
        ),
        'from_unit': Parameter(
          type: 'string',
          description:
              'Source unit: cup, tbsp, tsp, ml, liter, oz, fl_oz, gram, kg, lb, pinch',
          required: true,
        ),
        'to_unit': Parameter(
          type: 'string',
          description: 'Target unit — same options as from_unit',
          required: true,
        ),
      },
    );

    // Tool 3 — scale_recipe
    agent.addTool(
      'scale_recipe',
      ScaleRecipeExecutor(),
      'Scale ingredient amounts when changing the number of servings',
      {
        'original_servings': Parameter(
          type: 'number',
          description: 'Current serving count',
          required: true,
        ),
        'desired_servings': Parameter(
          type: 'number',
          description: 'Target serving count',
          required: true,
        ),
        'ingredient_list': Parameter(
          type: 'string',
          description:
              'Comma-separated ingredients with amounts e.g. "2 cups flour, 3 eggs, 1 tbsp butter"',
          required: true,
        ),
      },
    );

    // Tool 4 — get_safe_cooking_temp
    agent.addTool(
      'get_safe_cooking_temp',
      GetSafeCookingTempExecutor(),
      'Get the USDA safe minimum internal cooking temperature for a specific food',
      {
        'food_item': Parameter(
          type: 'string',
          description:
              'Food to look up e.g. chicken, beef steak, pork, salmon, ground beef, turkey, eggs',
          required: true,
        ),
        'unit': Parameter(
          type: 'string',
          description:
              'Temperature unit: fahrenheit or celsius. Default: fahrenheit',
          required: false,
        ),
      },
    );

    // Tool 5 — calculate_cook_time
    agent.addTool(
      'calculate_cook_time',
      CalculateCookTimeExecutor(),
      'Estimate how long to cook a piece of meat based on its weight and cooking method',
      {
        'food_item': Parameter(
          type: 'string',
          description:
              'Type of meat e.g. whole chicken, beef roast, pork loin, turkey',
          required: true,
        ),
        'weight_lbs': Parameter(
          type: 'number',
          description: 'Weight in pounds',
          required: true,
        ),
        'method': Parameter(
          type: 'string',
          description:
              'Cooking method: oven_roast, grill, slow_cooker, or air_fryer',
          required: true,
        ),
      },
    );
  }
}
