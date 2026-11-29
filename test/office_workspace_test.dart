import 'dart:io';

import 'package:docsy/office/native_office.dart';
import 'package:docsy/office/office_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getTemporaryPath() async => path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}

Future<void> waitFor(WidgetTester tester, bool Function() predicate) async {
  for (var i = 0; i < 200; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    if (predicate()) return;
  }
  fail('The native workspace did not finish its operation');
}

void main() {
  testWidgets('Create, edit formula, save, reopen: real Excel workspace', (
    tester,
  ) async {
    final root = await Directory.systemTemp.createTemp('docsy-workspace-test-');
    final oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    addTearDown(() async {
      PathProviderPlatform.instance = oldPaths;
      if (await root.exists()) await root.delete(recursive: true);
    });
    String? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: OfficeScreen(
          name: 'Workbook',
          kind: 'sheet',
          fa: false,
          onSaved: (path, name) async {
            saved = path;
          },
        ),
      ),
    );
    await waitFor(
      tester,
      () =>
          find.text('A').evaluate().isNotEmpty &&
          find.byType(LinearProgressIndicator).evaluate().isEmpty,
    );
    expect(tester.takeException(), isNull);
    // A1: column-label row is 48 high; first data row is the following row.
    final grid = find.byType(ListView).first;
    final origin = tester.getTopLeft(grid);
    await tester.tapAt(origin + const Offset(100, 72));
    await tester.pumpAndSettle();
    expect(find.text('Edit cell A1'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '=21*2');
    await tester.tap(find.text('Apply'));
    await waitFor(
      tester,
      () =>
          find.text('42').evaluate().isNotEmpty &&
          find.byType(LinearProgressIndicator).evaluate().isEmpty,
    );
    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Verified workbook');
    await tester.tap(find.text('Apply'));
    await waitFor(tester, () => saved != null);
    final result = await tester.runAsync(
      () => NativeOffice.request({
        'kind': 'sheet',
        'action': 'cellInfo',
        'source': saved,
        'params': {'cell': 'A1'},
      }),
    );
    expect(result!['formula'], '=21*2');
    expect(result['value'], 42);
    expect(await File(saved!).length(), greaterThan(0));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }, skip: Platform.environment['DOCSY_OFFICE_LIBRARY'] == null);
}
