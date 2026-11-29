import 'dart:io';

import 'package:docsy/office/native_office.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final library = Platform.environment['DOCSY_OFFICE_LIBRARY'];
  test(
    'native ABI opens a real bilingual document and propagates errors',
    () async {
      final directory = await Directory.systemTemp.createTemp('docsy-ffi-');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/فارسی.txt');
      await file.writeAsString('سلام دنیا\nHello world');
      final data = await NativeOffice.inspectWord(file.path);
      expect(data['paragraphs'], 2);
      expect(data['words'], 4);
      await expectLater(
        NativeOffice.inspectWord('${directory.path}/missing.docx'),
        throwsA(isA<FormatException>()),
      );
    },
    skip: library == null
        ? 'Requires compiled native engine; CI supplies it'
        : false,
  );
}
