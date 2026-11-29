import 'dart:convert';
import 'dart:io';

import 'package:docsy/office/native_office.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Android loads Rust and processes real Office files offline', (
    tester,
  ) async {
    final root = await (await getTemporaryDirectory()).createTemp(
      'office-device-test-',
    );
    try {
      for (final pair in {
        'word': 'docx',
        'sheet': 'xlsx',
        'slides': 'pptx',
      }.entries) {
        final source = '${root.path}/${pair.key}.${pair.value}';
        await NativeOffice.request({
          'kind': pair.key,
          'action': 'create',
          'output': source,
          'params': {'text': 'سلام Hello'},
        });
        final inspected = await NativeOffice.request({
          'kind': pair.key,
          'action': 'inspect',
          'source': source,
        });
        expect(inspected, isNotEmpty);
      }
      final pdf = '${root.path}/word.pdf';
      await NativeOffice.request({
        'kind': 'word',
        'action': 'export',
        'source': '${root.path}/word.docx',
        'output': pdf,
      });
      expect((await File(pdf).readAsBytes()).take(4), [37, 80, 68, 70]);
      final workbook = '${root.path}/edited.xlsx';
      await NativeOffice.request({
        'kind': 'sheet',
        'action': 'cell',
        'source': '${root.path}/sheet.xlsx',
        'output': workbook,
        'params': {'cell': 'A1', 'input': '=6*7'},
      });
      final cells = await NativeOffice.request({
        'kind': 'sheet',
        'action': 'read',
        'source': workbook,
        'params': {'range': 'A1:H40', 'formatted': true},
      });
      expect((cells['values'] as List<dynamic>).first, [
        "42",
        "",
        "",
        "",
        "",
        "",
        "",
        "",
      ]);
      final slides = '${root.path}/edited.pptx';
      await NativeOffice.request({
        'kind': 'slides',
        'action': 'slide',
        'source': '${root.path}/slides.pptx',
        'output': slides,
        'params': {'title': 'سلام', 'body': 'Offline Android rendering'},
      });
      final image = await NativeOffice.request({
        'kind': 'slides',
        'action': 'render',
        'source': slides,
        'params': {'slide': 0},
      });
      expect(base64Decode(image['png'] as String).take(4), [137, 80, 78, 71]);
    } finally {
      await root.delete(recursive: true);
    }
  });
}
