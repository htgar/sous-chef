// kitchen_screen.dart
// ============================================================
// KitchenScreen — the single full-screen UI for Sous Chef.
//
// Responsibilities:
//   - Download and initialise the on-device FunctionGemma model
//     via CactusAgent (with all five kitchen tools registered).
//   - Accept kitchen queries via a text input field (primary) or
//     a hold-to-record voice button (captures audio with the
//     `record` package; transcription requires a future STT model).
//   - Route each query through the three-tier hybrid engine
//     (HybridRouterMixin: LOCAL → ON-DEVICE TOOL → CLOUD).
//   - Display a colour-coded routing-tier badge with every response.
//   - Render live countdown timers in a horizontal scrollable panel.
//
// Mixes in: HybridRouterMixin (routing), ToolExecutorMixin (tools).
// ============================================================

import 'dart:async';
import 'package:cactus/cactus.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';

import 'hybrid_router.dart';
import 'models.dart';
import 'tool_executor.dart';

// ---------------------------------------------------------------
// KitchenScreen — entry widget
// ---------------------------------------------------------------
class KitchenScreen extends StatefulWidget {
  const KitchenScreen({super.key});

  @override
  State<KitchenScreen> createState() => _KitchenScreenState();
}

// ---------------------------------------------------------------
// _KitchenScreenState — mixes in routing + tool execution
// ---------------------------------------------------------------
class _KitchenScreenState extends State<KitchenScreen>
    with TickerProviderStateMixin, ToolExecutorMixin, HybridRouterMixin {
  // ------------------------------------------------------------------
  // Model / agent state
  // ------------------------------------------------------------------

  /// The single CactusAgent instance used for all on-device completions.
  /// All five kitchen tools are registered on it after [_initAgent].
  @override
  final CactusAgent agent = CactusAgent(
    contextSize: 2048,
    threads: 4,
  );

  bool _isAgentReady = false;
  double _downloadProgress = 0.0;
  String _statusMessage = 'Downloading language model…';
  bool _downloadFailed = false;

  // ------------------------------------------------------------------
  // Audio recording state (hold-to-speak button)
  // ------------------------------------------------------------------

  final AudioRecorder _audioRecorder = AudioRecorder();
  bool _isRecording = false;
  bool _isProcessing = false;
  bool _micPermissionDenied = false;
  String? _lastRecordingPath;

  // ------------------------------------------------------------------
  // UI / query state
  // ------------------------------------------------------------------

  final TextEditingController _queryController = TextEditingController();
  String _transcriptText = 'Ask me anything about cooking…';
  String _responseText = 'Ready to cook! Model loading in background.';
  RoutingTier? _responseTier;

  // ------------------------------------------------------------------
  // Timer state — required by ToolExecutorMixin
  // ------------------------------------------------------------------

  @override
  Map<String, TimerState> activeTimers = {};

  // ------------------------------------------------------------------
  // Animations
  // ------------------------------------------------------------------

  late AnimationController _pulseController; // <5 s timer cards
  late AnimationController _recordingController; // mic button ring

  // ==================================================================
  // Lifecycle
  // ==================================================================

  @override
  void initState() {
    super.initState();
    // Pulse animation for near-zero timers (0 → 1 → 0 every 800 ms)
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 800),
    )..repeat(reverse: true);

    // Ripple animation for the recording ring (600 ms)
    _recordingController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    )..repeat(reverse: true);

    _requestMicPermission();
    _initAgent(); // start model download + init in background
  }

  @override
  void dispose() {
    // Cancel all active timer tickers to prevent setState after dispose
    for (final t in activeTimers.values) {
      t.ticker?.cancel();
    }
    agent.unload();
    _pulseController.dispose();
    _recordingController.dispose();
    _audioRecorder.dispose();
    _queryController.dispose();
    super.dispose();
  }

  // ==================================================================
  // Initialisation helpers
  // ==================================================================

  /// Downloads FunctionGemma (if not cached) and initialises CactusAgent.
  /// Registers all five kitchen tools after init so the agent can route.
  Future<void> _initAgent() async {
    setState(() {
      _statusMessage = 'Downloading language model…';
      _downloadProgress = 0.0;
      _downloadFailed = false;
    });

    // Step 1: download model (cached on subsequent launches)
    final dlOk = await agent.download(
      modelUrl: kModelUrl,
      modelFilename: kModelFilename,
      onProgress: (progress, status, isError) {
        if (!mounted) return;
        if (isError) {
          setState(() {
            _downloadFailed = true;
            _statusMessage = 'Download error: $status';
          });
        } else {
          setState(() {
            _downloadProgress = progress ?? _downloadProgress;
            _statusMessage = status;
          });
        }
      },
    );

    if (!dlOk) {
      if (mounted) {
        setState(() {
          _downloadFailed = true;
          _statusMessage = 'Model download failed. Check your connection.';
        });
      }
      return;
    }

    // Step 2: initialise inference context
    setState(() => _statusMessage = 'Initialising model…');
    final initOk = await agent.init(
      modelFilename: kModelFilename,
      contextSize: 2048,
      threads: 4,
      onProgress: (progress, status, isError) {
        if (!mounted) return;
        if (isError) {
          setState(() {
            _downloadFailed = true;
            _statusMessage = 'Init error: $status';
          });
        } else {
          setState(() => _statusMessage = status);
        }
      },
    );

    if (!initOk) {
      if (mounted) {
        setState(() {
          _downloadFailed = true;
          _statusMessage = 'Model initialisation failed.';
        });
      }
      return;
    }

    // Step 3: register all five kitchen tools on the agent
    registerToolsOn(agent);

    if (mounted) {
      setState(() {
        _isAgentReady = true;
        _statusMessage = 'Ready';
        _responseText = "Ready to cook! Ask me anything.";
      });
    }
  }

  // ------------------------------------------------------------------
  // Microphone permission
  // ------------------------------------------------------------------

  Future<void> _requestMicPermission() async {
    final status = await Permission.microphone.request();
    if (mounted && (status.isDenied || status.isPermanentlyDenied)) {
      setState(() => _micPermissionDenied = true);
    }
  }

  // ==================================================================
  // Query processing
  // ==================================================================

  /// Process [query] through the hybrid routing engine and update state.
  Future<void> _processQuery(String query) async {
    query = query.trim();
    if (query.isEmpty) return;
    if (!_isAgentReady) {
      setState(() => _responseText = 'Model is still loading. Please wait…');
      return;
    }

    setState(() {
      _transcriptText = query;
      _isProcessing = true;
      _responseText = '';
      _responseTier = null;
    });

    try {
      final result = await generateHybrid(query);
      if (mounted) {
        setState(() {
          _responseText = result.response;
          _responseTier = result.tier;
          _isProcessing = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _responseText = 'Error: $e';
          _isProcessing = false;
        });
      }
    }
    _queryController.clear();
  }

  // ==================================================================
  // Audio recording (hold-to-speak)
  // ==================================================================

  Future<void> _startRecording() async {
    if (_isRecording || _micPermissionDenied) return;
    final dir = await getTemporaryDirectory();
    _lastRecordingPath = '${dir.path}/sous_chef_input.wav';
    await _audioRecorder.start(
      const RecordConfig(
        encoder: AudioEncoder.wav,
        sampleRate: 16000,
        numChannels: 1,
      ),
      path: _lastRecordingPath!,
    );
    if (mounted) setState(() => _isRecording = true);
  }

  /// Stops recording.  Since CactusSTT is unavailable in v0.2.7, the WAV
  /// is captured but not transcribed on-device.  The user is prompted to
  /// type their query instead; the recording is preserved for future STT.
  Future<void> _stopRecording() async {
    if (!_isRecording) return;
    final path = await _audioRecorder.stop();
    if (mounted) {
      setState(() {
        _isRecording = false;
        // Show a helpful message — STT is not yet available in cactus 0.2.7
        _transcriptText =
            '[Voice recorded${path != null ? " — STT coming soon" : " — capture failed"}]';
        _responseText =
            'On-device speech-to-text is not available in this build (cactus 0.2.7). '
            'Please type your question in the text field below.';
      });
    }
  }

  // ==================================================================
  // Actions
  // ==================================================================

  void _clearAllTimers() {
    for (final t in activeTimers.values) {
      t.ticker?.cancel();
    }
    setState(() => activeTimers.clear());
  }

  void _showToolsDialog() {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF16213E),
        title: const Text('Routing Tiers',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: RoutingTier.values.map((tier) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Coloured bullet
                  Container(
                    width: 12,
                    height: 12,
                    margin: const EdgeInsets.only(top: 3, right: 8),
                    decoration: BoxDecoration(
                      color: tier.color,
                      shape: BoxShape.circle,
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(tier.label,
                            style: TextStyle(
                                color: tier.color,
                                fontWeight: FontWeight.bold,
                                fontSize: 12)),
                        Text(tier.description,
                            style: const TextStyle(
                                color: Colors.white70, fontSize: 11)),
                      ],
                    ),
                  ),
                ],
              ),
            );
          }).toList(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child:
                const Text('Close', style: TextStyle(color: Color(0xFFE94560))),
          ),
        ],
      ),
    );
  }

  // ==================================================================
  // ToolExecutorMixin required overrides
  // ==================================================================

  /// Executes a named tool.  Delegates to the mixin's internal dispatch.
  @override
  String executeToolCall(String toolName, Map<String, dynamic> args) {
    return dispatchToolCall(toolName, args);
  }

  // ==================================================================
  // Build
  // ==================================================================

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF1A1A2E),
      appBar: _buildAppBar(),
      body: Stack(
        children: [
          // Main content
          Column(
            children: [
              // Mic permission banner
              if (_micPermissionDenied) _buildMicBanner(),
              // Active timers horizontal panel
              _buildTimerPanel(),
              // "You said" transcript box
              Expanded(flex: 1, child: _buildTranscriptBox()),
              // "Sous Chef" response box
              Expanded(flex: 2, child: _buildResponseBox()),
              // Text input + voice button row
              _buildInputRow(),
              const SizedBox(height: 16),
            ],
          ),
          // Model-loading overlay (full-screen, shown until ready)
          if (!_isAgentReady) _buildLoadingOverlay(),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // AppBar
  // ------------------------------------------------------------------
  PreferredSizeWidget _buildAppBar() {
    return AppBar(
      backgroundColor: const Color(0xFF16213E),
      title: const Text(
        'Sous Chef',
        style: TextStyle(
            color: Colors.white, fontWeight: FontWeight.bold, fontSize: 20),
      ),
      actions: [
        IconButton(
          icon: const Icon(Icons.timer_off, color: Colors.white70),
          tooltip: 'Clear all timers',
          onPressed: _clearAllTimers,
        ),
        IconButton(
          icon: const Icon(Icons.info_outline, color: Colors.white70),
          tooltip: 'Routing tiers',
          onPressed: _showToolsDialog,
        ),
      ],
    );
  }

  // ------------------------------------------------------------------
  // Microphone permission banner
  // ------------------------------------------------------------------
  Widget _buildMicBanner() {
    return MaterialBanner(
      backgroundColor: const Color(0xFF16213E),
      content: const Text(
        'Microphone access required for voice commands.',
        style: TextStyle(color: Colors.white70),
      ),
      actions: [
        TextButton(
          onPressed: openAppSettings,
          child:
              const Text('GRANT', style: TextStyle(color: Color(0xFFE94560))),
        ),
      ],
    );
  }

  // ------------------------------------------------------------------
  // Active timers panel
  // ------------------------------------------------------------------
  Widget _buildTimerPanel() {
    return Container(
      height: 148,
      color: const Color(0xFF16213E),
      child: activeTimers.isEmpty
          ? const Center(
              child: Text(
                'No active timers',
                style: TextStyle(
                    color: Colors.white38,
                    fontStyle: FontStyle.italic,
                    fontSize: 13),
              ),
            )
          : ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              itemCount: activeTimers.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                final entry = activeTimers.entries.elementAt(index);
                return _buildTimerCard(entry.key, entry.value);
              },
            ),
    );
  }

  /// A single timer card widget.
  Widget _buildTimerCard(String key, TimerState state) {
    // Colour depends on time remaining
    Color timeColor;
    if (state.remainingSeconds > 60) {
      timeColor = const Color(0xFF00FF88); // green — plenty of time
    } else if (state.remainingSeconds > 10) {
      timeColor = const Color(0xFFFFD700); // amber — getting close
    } else {
      timeColor = const Color(0xFFFF4444); // red — almost done
    }

    // Format the countdown: MM:SS
    final mins = state.remainingSeconds ~/ 60;
    final secs = state.remainingSeconds % 60;
    final timeStr =
        '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';

    // Pulse effect for final 5 seconds
    final countdownWidget = state.remainingSeconds <= 5
        ? FadeTransition(
            opacity: _pulseController,
            child: Text(timeStr,
                style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 32,
                    fontWeight: FontWeight.bold,
                    color: timeColor)),
          )
        : Text(timeStr,
            style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 32,
                fontWeight: FontWeight.bold,
                color: timeColor));

    return Container(
      width: 140,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF0F3460),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: timeColor.withAlpha(120), width: 1),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          // Timer name
          Text(
            state.name,
            style: const TextStyle(
                color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 6),
          countdownWidget,
          const SizedBox(height: 4),
          // Cancel button
          GestureDetector(
            onTap: () {
              state.ticker?.cancel();
              setState(() => activeTimers.remove(key));
            },
            child: const Text('cancel',
                style: TextStyle(color: Colors.white38, fontSize: 11)),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Transcript box — shows what the user typed/spoke
  // ------------------------------------------------------------------
  Widget _buildTranscriptBox() {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF0F3460),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'YOU SAID',
            style: TextStyle(
                color: Colors.white38,
                fontSize: 10,
                fontWeight: FontWeight.bold,
                letterSpacing: 1.2),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: SingleChildScrollView(
              child: Text(
                _transcriptText,
                style: const TextStyle(color: Colors.white, fontSize: 14),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Response box — shows Sous Chef's answer + routing badge
  // ------------------------------------------------------------------
  Widget _buildResponseBox() {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF0F3460),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                'SOUS CHEF',
                style: TextStyle(
                    color: Colors.white38,
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1.2),
              ),
              const SizedBox(width: 8),
              // Routing tier badge pill — only shown when a response exists
              if (_responseTier != null) _buildRoutingBadge(_responseTier!),
            ],
          ),
          const SizedBox(height: 6),
          Expanded(
            child: _isProcessing
                ? _buildShimmerRows()
                : SingleChildScrollView(
                    child: Text(
                      _responseText,
                      style: const TextStyle(color: Colors.white, fontSize: 14),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  /// Colour-coded routing tier pill badge.
  Widget _buildRoutingBadge(RoutingTier tier) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: tier.color.withAlpha(40),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: tier.color, width: 1),
      ),
      child: Text(
        tier.label,
        style: TextStyle(
            color: tier.color,
            fontSize: 10,
            fontWeight: FontWeight.bold,
            letterSpacing: 0.8),
      ),
    );
  }

  /// Three animated shimmer placeholder rows shown while processing.
  Widget _buildShimmerRows() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: List.generate(3, (i) {
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: AnimatedBuilder(
            animation: _recordingController,
            builder: (_, __) => Container(
              height: 14,
              width: (i == 2) ? 120 : double.infinity,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(4),
                color: Color.lerp(const Color(0xFF1A3A6E),
                    const Color(0xFF2A5A9E), _recordingController.value),
              ),
            ),
          ),
        );
      }),
    );
  }

  // ------------------------------------------------------------------
  // Text input + send button + voice button row
  // ------------------------------------------------------------------
  Widget _buildInputRow() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 0),
      child: Row(
        children: [
          // Text input field
          Expanded(
            child: TextField(
              controller: _queryController,
              style: const TextStyle(color: Colors.white),
              cursorColor: const Color(0xFFE94560),
              decoration: InputDecoration(
                hintText: 'Ask Sous Chef anything…',
                hintStyle: const TextStyle(color: Colors.white38),
                filled: true,
                fillColor: const Color(0xFF0F3460),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide.none,
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide:
                      const BorderSide(color: Color(0xFFE94560), width: 1.5),
                ),
              ),
              textInputAction: TextInputAction.send,
              onSubmitted: _processQuery,
            ),
          ),
          const SizedBox(width: 8),
          // Send button
          _buildSendButton(),
          const SizedBox(width: 8),
          // Voice hold-to-record button
          _buildVoiceButton(),
        ],
      ),
    );
  }

  Widget _buildSendButton() {
    return GestureDetector(
      onTap: () => _processQuery(_queryController.text),
      child: Container(
        width: 46,
        height: 46,
        decoration: BoxDecoration(
          color: _isProcessing ? Colors.grey[800] : const Color(0xFFE94560),
          shape: BoxShape.circle,
        ),
        child: _isProcessing
            ? const Padding(
                padding: EdgeInsets.all(12),
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: Colors.white),
              )
            : const Icon(Icons.send, color: Colors.white, size: 20),
      ),
    );
  }

  /// Hold-to-speak microphone button.
  Widget _buildVoiceButton() {
    return GestureDetector(
      onLongPressStart: (_) => _startRecording(),
      onLongPressEnd: (_) => _stopRecording(),
      child: AnimatedBuilder(
        animation: _recordingController,
        builder: (_, child) {
          // Outer ring pulses when recording
          final ringSize =
              _isRecording ? 46.0 + 8.0 * _recordingController.value : 46.0;
          return Stack(
            alignment: Alignment.center,
            children: [
              // Outer pulsing ring
              Container(
                width: ringSize,
                height: ringSize,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: _isRecording
                        ? const Color(0xFFE94560)
                        : Colors.transparent,
                    width: 2,
                  ),
                ),
              ),
              // Inner circle
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _isRecording
                      ? const Color(0xFFFF0000)
                      : const Color(0xFF16213E),
                  border: Border.all(color: Colors.white24, width: 1),
                ),
                child: Icon(
                  _isRecording ? Icons.stop : Icons.mic,
                  color: Colors.white,
                  size: 22,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  // ------------------------------------------------------------------
  // Model-loading overlay
  // ------------------------------------------------------------------
  Widget _buildLoadingOverlay() {
    return Container(
      color: Colors.black.withAlpha(220),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Preparing Sous Chef…',
                style: TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              const Text(
                'First-launch model download',
                style: TextStyle(color: Colors.white60, fontSize: 13),
              ),
              const SizedBox(height: 24),
              const Text(
                'Language Model (FunctionGemma 270M)',
                style: TextStyle(color: Colors.white54, fontSize: 12),
              ),
              const SizedBox(height: 6),
              LinearProgressIndicator(
                value: _downloadProgress > 0 ? _downloadProgress : null,
                backgroundColor: Colors.white12,
                color: const Color(0xFFE94560),
              ),
              const SizedBox(height: 6),
              Text(
                _downloadProgress > 0
                    ? '${(_downloadProgress * 100).toStringAsFixed(0)}% — $_statusMessage'
                    : _statusMessage,
                style: const TextStyle(color: Colors.white38, fontSize: 11),
                textAlign: TextAlign.center,
              ),
              if (_downloadFailed) ...[
                const SizedBox(height: 16),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFE94560),
                  ),
                  onPressed: _initAgent,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('Retry'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
