import 'dart:convert';
import 'dart:ui' as ui;

import 'package:docsy/main.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() async {
    final loader = FontLoader('Vazirmatn')
      ..addFont(rootBundle.load('assets/fonts/Vazirmatn-Regular.ttf'));
    await loader.load();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('formatFileSize formats byte counts correctly', () {
    expect(formatFileSize(0), '');
    expect(formatFileSize(-100), '');
    expect(formatFileSize(500), '500 B');
    expect(formatFileSize(1024), '1.0 KB');
    expect(formatFileSize(1536), '1.5 KB');
    expect(formatFileSize(1048576), '1.0 MB');
    expect(formatFileSize(1073741824), '1.0 GB');
  });

  testWidgets('Docsy home renders the core interface', (tester) async {
    await tester.pumpWidget(const DocsyApp());
    await tester.pumpAndSettle();

    expect(find.text('docsy'), findsOneWidget);
    expect(find.text('هنوز فایلی اینجا نیست'), findsOneWidget);
    expect(find.text('BETA'), findsNothing);
    expect(find.byTooltip('تغییر تم'), findsOneWidget);
    expect(find.text('فضای کار اسناد'), findsOneWidget);
  });

  testWidgets('Language toggle switches the home copy to English', (
    tester,
  ) async {
    await tester.pumpWidget(const DocsyApp());
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('تغییر زبان'));
    await tester.pumpAndSettle();

    expect(find.text('Your document workspace'), findsOneWidget);
    expect(find.byTooltip('Change language'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('docsy_language_fa_v1'), isFalse);
  });

  testWidgets('Theme toggle remains available in both languages', (
    tester,
  ) async {
    await tester.pumpWidget(const DocsyApp());
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('تغییر تم'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('تغییر تم'), findsOneWidget);
    expect(find.text('docsy'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('docsy_dark_theme_v1'), isTrue);
  });

  testWidgets(
    'Search field and file type filters remain usable on empty library',
    (tester) async {
      await tester.pumpWidget(const DocsyApp());
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'report');
      await tester.pumpAndSettle();

      expect(find.text('report'), findsOneWidget);
      expect(find.text('هنوز فایلی اینجا نیست'), findsOneWidget);

      await tester.tap(find.widgetWithText(ChoiceChip, 'PDF'));
      await tester.pumpAndSettle();
      expect(find.text('هنوز فایلی اینجا نیست'), findsOneWidget);
    },
  );
  for (final width in [320.0, 390.0, 840.0]) {
    for (final fa in [true, false]) {
      testWidgets('Responsive home $width ${fa ? 'RTL' : 'LTR'}', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        SharedPreferences.setMockInitialValues({
          'docsy_language_fa_v1': fa,
          'docsy_dark_theme_v1': fa,
        });
        final key = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(key: key, child: const DocsyApp()),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final field = tester.element(find.byType(TextField));
        expect(
          Directionality.of(field),
          fa ? TextDirection.rtl : TextDirection.ltr,
        );
        await tester.tap(find.text(fa ? 'ساخت سند' : 'Create document'));
        await tester.pumpAndSettle();
        expect(find.text('PowerPoint'), findsWidgets);
        expect(tester.takeException(), isNull);
        Navigator.of(tester.element(find.text('Excel').last)).pop();
        await tester.pumpAndSettle();
        if (width == 390) {
          await tester.runAsync(() async {
            final boundary =
                key.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final image = await boundary.toImage(pixelRatio: 1);
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            // Test-only interface screenshots, never user documents.
            debugPrint(
              'DOCSY_SCREENSHOT_${fa ? 'RTL' : 'LTR'}=${base64Encode(bytes!.buffer.asUint8List())}',
            );
            image.dispose();
          });
        }
      });
    }
  }
}
