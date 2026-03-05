// widget_test.dart
// Basic smoke test — verifies SousChefApp mounts without crashing.

import 'package:flutter_test/flutter_test.dart';
import 'package:sous_chef/main.dart';

void main() {
  testWidgets('SousChefApp renders without crashing',
      (WidgetTester tester) async {
    await tester.pumpWidget(const SousChefApp());
    expect(find.byType(SousChefApp), findsOneWidget);
  });
}
