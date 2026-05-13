import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:aegislock/screens/dashboard.dart';

void main() {
  testWidgets('Dashboard page renders', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});

    await tester.pumpWidget(const MaterialApp(home: DashboardPage()));
    await tester.pump();

    expect(find.text('AEGIS-LOCK'), findsOneWidget);
  });
}
