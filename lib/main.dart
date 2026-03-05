// main.dart
// ============================================================
// Application entry point for Sous Chef.
//
// Sets up the MaterialApp with a dark theme using the Sous Chef
// colour palette (deep navy background, crimson accent) and
// navigates directly to KitchenScreen as the home route.
//
// No navigation stack is needed — the app is a single-screen
// experience centred on the voice/text cooking assistant.
// ============================================================

import 'package:flutter/material.dart';
import 'kitchen_screen.dart';

void main() {
  runApp(const SousChefApp());
}

/// Root widget — configures global theme and home route.
class SousChefApp extends StatelessWidget {
  const SousChefApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Sous Chef',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        // Deep navy background matches the spec colour palette
        scaffoldBackgroundColor: const Color(0xFF1A1A2E),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFE94560), // crimson — action colour
          surface: Color(0xFF16213E), // panel background
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF16213E),
          foregroundColor: Colors.white,
          elevation: 0,
        ),
        snackBarTheme: const SnackBarThemeData(
          backgroundColor: Color(0xFFE94560),
          contentTextStyle: TextStyle(color: Colors.white),
        ),
        textTheme: const TextTheme(
          bodyMedium: TextStyle(color: Colors.white),
          bodySmall: TextStyle(color: Colors.white70),
        ),
      ),
      home: const KitchenScreen(),
    );
  }
}
