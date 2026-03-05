// models.dart
// ============================================================
// Data classes and enumerations shared across the Sous Chef app.
// Defines: TimerState (countdown timer tracking), RoutingResult
// (wrapper for LLM/routing output), RoutingTier (enum for the
// three-tier routing engine), and the RoutingTierDisplay extension
// that maps tiers to human-readable labels and badge colours.
// ============================================================

import 'dart:async';
import 'package:flutter/material.dart';

// ------------------------------------------------------------------
// TimerState — tracks a single named countdown timer
// ------------------------------------------------------------------
class TimerState {
  /// Human-readable label shown in the timer card (e.g. "Pasta").
  final String name;

  /// Seconds remaining; decremented every second by a [Timer.periodic].
  int remainingSeconds;

  /// The periodic dart:async Timer driving the countdown.
  /// Stored so it can be cancelled when the timer finishes or is cleared.
  Timer? ticker;

  TimerState({required this.name, required this.remainingSeconds});
}

// ------------------------------------------------------------------
// RoutingTier — identifies which routing path produced a response
// ------------------------------------------------------------------
enum RoutingTier {
  /// Tier 1: synchronous local regex fast-path (zero-latency).
  local,

  /// Tier 2a: on-device model produced a tool call via CactusAgent.
  onDeviceTool,

  /// Tier 2b: on-device model produced a plain text response.
  onDeviceText,

  /// Tier 3: Anthropic Claude Haiku cloud fallback.
  cloud,
}

// ------------------------------------------------------------------
// RoutingTierDisplay — UI presentation helpers for RoutingTier
// ------------------------------------------------------------------
extension RoutingTierDisplay on RoutingTier {
  /// Short all-caps badge label shown in the response panel.
  String get label {
    switch (this) {
      case RoutingTier.local:
        return 'LOCAL';
      case RoutingTier.onDeviceTool:
        return 'ON-DEVICE TOOL';
      case RoutingTier.onDeviceText:
        return 'ON-DEVICE TEXT';
      case RoutingTier.cloud:
        return 'CLOUD';
    }
  }

  /// Accent colour for the routing badge pill.
  Color get color {
    switch (this) {
      case RoutingTier.local:
        return const Color(0xFF00C853); // green  — fastest path
      case RoutingTier.onDeviceTool:
        return const Color(0xFF2979FF); // blue   — on-device tool call
      case RoutingTier.onDeviceText:
        return const Color(0xFF6200EA); // purple — on-device plain text
      case RoutingTier.cloud:
        return const Color(0xFFFF6D00); // orange — cloud fallback
    }
  }

  /// Longer description used in the "About Tools" dialog.
  String get description {
    switch (this) {
      case RoutingTier.local:
        return 'Synchronous regex — no model required, instant result.';
      case RoutingTier.onDeviceTool:
        return 'On-device model produced a structured tool call.';
      case RoutingTier.onDeviceText:
        return 'On-device model answered with plain text.';
      case RoutingTier.cloud:
        return 'Anthropic Claude Haiku cloud fallback (requires internet).';
    }
  }
}

// ------------------------------------------------------------------
// RoutingResult — the output of generateHybrid()
// ------------------------------------------------------------------
class RoutingResult {
  /// The formatted string to display to the user.
  final String response;

  /// Which routing tier produced this response.
  final RoutingTier tier;

  const RoutingResult(this.response, this.tier);
}
