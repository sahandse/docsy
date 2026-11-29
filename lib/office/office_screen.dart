import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

import 'native_office.dart';

/// Offline workspace backed by real Office files. Edits stay in a private working
/// copy until Save; exports use Android's document picker.
class OfficeScreen extends StatefulWidget {
  const OfficeScreen({
    super.key,
    this.source,
    required this.name,
    required this.kind,
    required this.fa,
    required this.onSaved,
  });
  final String? source;
  final String name, kind;
  final bool fa;
  final Future<void> Function(String path, String name) onSaved;

  @override
  State<OfficeScreen> createState() => _OfficeScreenState();
}

class _OfficeScreenState extends State<OfficeScreen> {
  Directory? directory;
  String? working, savedPath, pdf;
  String? error;
  Map<String, dynamic> info = {}, page = {};
  Uint8List? image;
  bool busy = true, dirty = false;
  int slide = 0, sheet = 0, row = 0, column = 0;
  String? savedName;

  String columnName(int index) {
    var result = '';
    for (var n = index + 1; n > 0; n = (n - 1) ~/ 26) {
      result = String.fromCharCode(65 + (n - 1) % 26) + result;
    }
    return result;
  }

  String t(String fa, String en) => widget.fa ? fa : en;
  String get ext => switch (widget.kind) {
    'word' => 'docx',
    'sheet' => 'xlsx',
    _ => 'pptx',
  };

  @override
  void initState() {
    super.initState();
    initialize();
  }

  @override
  void dispose() {
    final temp = directory;
    if (temp != null) {
      unawaited(temp.delete(recursive: true).catchError((_) => temp));
    }
    super.dispose();
  }

  Future<Map<String, dynamic>> request(
    String action, {
    String? output,
    Map<String, dynamic> params = const {},
  }) => NativeOffice.request({
    'kind': widget.kind,
    'action': action,
    if (working != null) 'source': working,
    if (output != null) 'output': output,
    'params': params,
  });

  Future<void> initialize() async {
    await run(() async {
      final tempRoot = await getTemporaryDirectory();
      final parent = await Directory(p.join(tempRoot.path, 'docsy-office'))
          .create(recursive: true);
      final previous = directory;
      if (previous != null && await previous.exists()) {
        await previous.delete(recursive: true);
      }
      directory = await parent.createTemp('workspace-');
      final target = p.join(directory!.path, 'working.$ext');
      if (widget.source != null) {
        await NativeOffice.request({
          'kind': widget.kind,
          'action': 'export',
          'source': widget.source,
          'output': target,
        });
      } else {
        await request('create', output: target);
        dirty = true;
      }
      working = target;
      try {
        await refresh();
      } catch (_) {
        working = null;
        rethrow;
      }
    });
  }

  Future<void> run(Future<void> Function() action) async {
    if (mounted) {
      setState(() {
        busy = true;
        error = null;
      });
    }
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> refresh() async {
    info = await request('inspect', params: {'includeText': false});
    switch (widget.kind) {
      case 'word':
        final target = p.join(
          directory!.path,
          'preview-${DateTime.now().microsecondsSinceEpoch}.pdf',
        );
        await request('export', output: target);
        final previous = pdf;
        pdf = target;
        if (previous != null) {
          // Let the previous PDF viewer release its file before cleanup.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            unawaited(
              File(previous).delete().catchError((_) => File(previous)),
            );
          });
        }
      case 'sheet':
        page = await request(
          'read',
          params: {
            'sheet': sheet,
            'range':
                '${columnName(column)}${row + 1}:${columnName(column + 7)}${row + 40}',
            'formatted': true,
          },
        );
      case 'slides':
        final slides = info['slides'] as List<dynamic>? ?? [];
        if (slides.isNotEmpty) {
          slide = slide.clamp(0, slides.length - 1);
          final rendered = await request('render', params: {'slide': slide});
          image = base64Decode(rendered['png'] as String);
        } else {
          image = null;
        }
    }
  }

  Future<void> edit(String action, Map<String, dynamic> params) async {
    await run(() async {
      final target = p.join(directory!.path, 'next.$ext');
      await request(action, params: params, output: target);
      // rename is atomic on the app-private filesystem. A failed native edit
      // leaves the last valid working document available.
      await File(target).rename(working!);
      dirty = true;
      await refresh();
    });
  }

  Future<List<String>?> ask(
    String title,
    List<String> labels, {
    List<String> initial = const [],
  }) async {
    final controllers = List.generate(
      labels.length,
      (i) => TextEditingController(text: i < initial.length ? initial[i] : ''),
    );
    final result = await showDialog<List<String>>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < labels.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: TextField(
                      controller: controllers[i],
                      maxLines: i == labels.length - 1 ? 4 : 1,
                      decoration: InputDecoration(labelText: labels[i]),
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(t('انصراف', 'Cancel')),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, controllers.map((c) => c.text).toList()),
            child: Text(t('اعمال', 'Apply')),
          ),
        ],
      ),
    );
    // Dialog exit animations may still use the controllers for one frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final c in controllers) {
        c.dispose();
      }
    });
    return result;
  }

  Future<void> save() async {
    if (savedName == null) {
      final names = await ask(
        t('نام سند', 'Document name'),
        [t('نام', 'Name')],
        initial: [p.basenameWithoutExtension(widget.name)],
      );
      if (names == null || names.first.trim().isEmpty || !mounted) return;
      savedName =
          '${p.basenameWithoutExtension(p.basename(names.first.trim()))}.$ext';
    }
    await run(() async {
      final app = await getApplicationDocumentsDirectory();
      final library = await Directory(p.join(app.path, 'documents'))
          .create(recursive: true);
      final name = savedName!;
      final target =
          savedPath ??
          p.join(
            library.path,
            '${DateTime.now().microsecondsSinceEpoch}_$name',
          );
      final staging = '$target.pending';
      await File(working!).copy(staging);
      await File(staging).rename(target);
      await widget.onSaved(target, name);
      savedPath = target;
      dirty = false;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(t('سند ذخیره شد', 'Document saved'))),
        );
      }
    });
  }

  Future<void> export() async {
    final formats = [
      ext,
      if (widget.kind == 'word' || widget.kind == 'slides') 'pdf',
      if (widget.kind == 'sheet') 'csv',
    ];
    final format = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final format in formats)
              ListTile(
                title: Text(format.toUpperCase()),
                onTap: () => Navigator.pop(context, format),
              ),
          ],
        ),
      ),
    );
    if (format == null || !mounted) return;
    await run(() async {
      var source = working!;
      if (format != ext) {
        source = p.join(directory!.path, 'export.$format');
        await request('export', output: source, params: {'sheet': sheet});
      }
      final bytes = await File(source).readAsBytes();
      await FilePicker.platform.saveFile(
        dialogTitle: t('ذخیره یک نسخه', 'Save a copy'),
        fileName:
            '${p.basenameWithoutExtension(savedName ?? widget.name)}.$format',
        type: FileType.custom,
        allowedExtensions: [format],
        bytes: bytes,
      );
    });
  }

  Future<bool> confirmClose() async {
    if (!dirty) return true;
    {
      return await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: Text(t('تغییرات ذخیره نشده', 'Unsaved changes')),
              content: Text(
                t(
                  'برای نگه‌داشتن تغییرات، ابتدا سند را ذخیره کنید.',
                  'Save the document to keep your changes.',
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(t('بازگشت', 'Go back')),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(t('خروج بدون ذخیره', 'Discard changes')),
                ),
              ],
            ),
          ) ??
          false;
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy && !dirty,
    onPopInvokedWithResult: (didPop, result) async {
      if (didPop || busy) return;
      final navigator = Navigator.of(context);
      if (await confirmClose() && mounted) {
        setState(() => dirty = false);
        WidgetsBinding.instance.addPostFrameCallback((_) => navigator.pop());
      }
    },
    child: Scaffold(
      appBar: AppBar(
        title: Text(
          '${dirty ? '• ' : ''}${widget.name}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            onPressed: busy || working == null ? null : save,
            tooltip: t('ذخیره', 'Save'),
            icon: const Icon(Icons.save_outlined),
          ),
          IconButton(
            onPressed: busy || working == null ? null : export,
            tooltip: t('خروجی', 'Export'),
            icon: const Icon(Icons.ios_share_rounded),
          ),
        ],
      ),
      body: Column(
        children: [
          if (busy) const LinearProgressIndicator(),
          if (error != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Text(
                    t(
                      'عملیات انجام نشد. جزئیات:',
                      'The operation failed. Details:',
                    ),
                  ),
                  SelectableText(error!, maxLines: 4),
                  TextButton(
                    onPressed: busy
                        ? null
                        : (working == null ? initialize : () => run(refresh)),
                    child: Text(t('تلاش دوباره', 'Retry')),
                  ),
                ],
              ),
            ),
          Expanded(
            child: working == null ? const SizedBox.shrink() : content(),
          ),
          if (working != null)
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Wrap(spacing: 8, runSpacing: 8, children: tools()),
              ),
            ),
        ],
      ),
    ),
  );

  Widget content() {
    if (widget.kind == 'word') {
      if (pdf == null) return const SizedBox.shrink();
      {
        return PdfViewer.file(pdf!, key: ValueKey(pdf));
      }
    }
    if (widget.kind == 'slides') {
      return image == null
          ? Center(child: Text(t('اسلایدی وجود ندارد', 'No slides')))
          : InteractiveViewer(
              minScale: .5,
              maxScale: 5,
              child: Center(child: Image.memory(image!, gaplessPlayback: true)),
            );
    }
    final values = page['values'] as List<dynamic>? ?? [];
    return Directionality(
      textDirection: TextDirection.ltr,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SizedBox(
          width: 1040,
          child: ListView.builder(
            itemCount: values.length + 1,
            itemBuilder: (context, index) => Row(
              children: [
                SizedBox(
                  width: 48,
                  height: 48,
                  child: Center(
                    child: Text(index == 0 ? '' : '${row + index}'),
                  ),
                ),
                for (var col = 0; col < 8; col++)
                  SizedBox(
                    width: 124,
                    height: 48,
                    child: index == 0
                        ? Center(child: Text(columnName(column + col)))
                        : InkWell(
                            onTap: busy
                                ? null
                                : () => editCell(
                                    '${columnName(column + col)}${row + index}',
                                  ),
                            child: Container(
                              alignment: Alignment.centerLeft,
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                border: Border.all(
                                  color: Theme.of(context).dividerColor,
                                ),
                              ),
                              child: Text(
                                '${(values[index - 1] as List<dynamic>)[col] ?? ''}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> editCell(String cell) async {
    Map<String, dynamic>? cellInfo;
    await run(() async {
      cellInfo = await request(
        'cellInfo',
        params: {'sheet': sheet, 'cell': cell},
      );
    });
    if (!mounted || cellInfo == null) return;
    final result = await ask(
      t('ویرایش سلول $cell', 'Edit cell $cell'),
      [t('مقدار یا فرمول با =', 'Value or formula starting with =')],
      initial: ['${cellInfo!['formula'] ?? cellInfo!['value'] ?? ''}'],
    );
    if (result != null) {
      await edit('cell', {'sheet': sheet, 'cell': cell, 'input': result.first});
    }
  }

  Future<void> editSlideText() async {
    Map<String, dynamic>? details;
    await run(() async {
      details = await request('shapes', params: {'index': slide});
    });
    if (!mounted || details == null) return;
    final shapes = (details!['shapes'] as List<dynamic>? ?? [])
        .whereType<Map<String, dynamic>>()
        .where((shape) => shape['text'] is String)
        .toList();
    final selected = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: shapes.isEmpty
            ? Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  t('متنی برای ویرایش وجود ندارد', 'No editable text'),
                ),
              )
            : ListView.builder(
                shrinkWrap: true,
                itemCount: shapes.length,
                itemBuilder: (context, i) => ListTile(
                  title: Text(
                    shapes[i]['text'] as String,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => Navigator.pop(context, shapes[i]),
                ),
              ),
      ),
    );
    if (selected == null || !mounted) return;
    final text = await ask(
      t('ویرایش متن', 'Edit text'),
      [t('متن', 'Text')],
      initial: [selected['text'] as String],
    );
    if (text != null) {
      await edit('setText', {
        'slide': slide,
        'id': selected['id'],
        'text': text.first,
      });
    }
  }

  List<Widget> tools() {
    if (widget.kind == 'word') {
      return [
        OutlinedButton.icon(
          onPressed: busy
              ? null
              : () async {
                  final fields = await ask(
                    t('افزودن به پایان سند', 'Append to document'),
                    [t('متن', 'Text')],
                  );
                  if (fields != null && fields.first.isNotEmpty) {
                    await edit('append', {'text': fields.first});
                  }
                },
          icon: const Icon(Icons.edit_note),
          label: Text(t('افزودن متن', 'Add text')),
        ),
        FilledButton.tonalIcon(
          onPressed: busy
              ? null
              : () async {
                  final fields = await ask(
                    t('جست‌وجو و جایگزینی', 'Find and replace'),
                    [
                      t('متن مورد جست‌وجو', 'Find text'),
                      t('جایگزین با', 'Replace with'),
                    ],
                  );
                  if (fields != null && fields.first.isNotEmpty) {
                    await edit('replace', {
                      'text': fields[0],
                      'with': fields[1],
                    });
                  }
                },
          icon: const Icon(Icons.find_replace),
          label: Text(t('جایگزینی متن', 'Replace text')),
        ),
        Text('${info['words'] ?? 0} ${t('واژه', 'words')}'),
      ];
    }
    if (widget.kind == 'sheet') {
      final sheets = info['sheets'] as List<dynamic>? ?? [];
      return [
        IconButton(
          onPressed: busy || column == 0
              ? null
              : () => run(() async {
                  column -= 8;
                  await refresh();
                }),
          tooltip: t('ستون‌های قبلی', 'Previous columns'),
          icon: const Icon(Icons.keyboard_double_arrow_left),
        ),
        Text('${columnName(column)}–${columnName(column + 7)}'),
        IconButton(
          onPressed: busy || column >= 16376
              ? null
              : () => run(() async {
                  column += 8;
                  await refresh();
                }),
          tooltip: t('ستون‌های بعدی', 'Next columns'),
          icon: const Icon(Icons.keyboard_double_arrow_right),
        ),
        DropdownButton<int>(
          value: sheets.isEmpty ? null : sheet,
          items: List.generate(
            sheets.length,
            (i) => DropdownMenuItem(
              value: i,
              child: Text('${(sheets[i] as Map<String, dynamic>)['name']}'),
            ),
          ),
          onChanged: busy
              ? null
              : (i) {
                  if (i != null) {
                    run(() async {
                      sheet = i;
                      row = 0;
                      await refresh();
                    });
                  }
                },
        ),
        IconButton(
          onPressed: busy || row == 0
              ? null
              : () => run(() async {
                  row -= 40;
                  await refresh();
                }),
          tooltip: t('ردیف‌های قبلی', 'Previous rows'),
          icon: const Icon(Icons.chevron_left),
        ),
        Text('${row + 1}–${row + 40}'),
        IconButton(
          onPressed: busy || row >= 1048520
              ? null
              : () => run(() async {
                  row += 40;
                  await refresh();
                }),
          tooltip: t('ردیف‌های بعدی', 'Next rows'),
          icon: const Icon(Icons.chevron_right),
        ),
      ];
    }
    final slides = info['slides'] as List<dynamic>? ?? [];
    return [
      IconButton(
        onPressed: busy || slide == 0
            ? null
            : () => run(() async {
                slide--;
                await refresh();
              }),
        tooltip: t('اسلاید قبلی', 'Previous slide'),
        icon: const Icon(Icons.chevron_left),
      ),
      Text('${slides.isEmpty ? 0 : slide + 1} / ${slides.length}'),
      IconButton(
        onPressed: busy || slide >= slides.length - 1
            ? null
            : () => run(() async {
                slide++;
                await refresh();
              }),
        tooltip: t('اسلاید بعدی', 'Next slide'),
        icon: const Icon(Icons.chevron_right),
      ),
      FilledButton.tonal(
        onPressed: busy
            ? null
            : () async {
                final fields = await ask(t('اسلاید جدید', 'New slide'), [
                  t('عنوان', 'Title'),
                  t('متن', 'Body'),
                ]);
                if (fields != null) {
                  await edit('slide', {
                    'layout': 'titleAndContent',
                    'title': fields[0],
                    'body': fields[1],
                  });
                }
              },
        child: Text(t('اسلاید جدید', 'New slide')),
      ),
      if (slides.isNotEmpty)
        OutlinedButton(
          onPressed: busy ? null : editSlideText,
          child: Text(t('ویرایش متن اسلاید', 'Edit slide text')),
        ),
      if (slides.isNotEmpty)
        OutlinedButton(
          onPressed: busy
              ? null
              : () async {
                  final fields = await ask(t('افزودن متن', 'Add text'), [
                    t('متن', 'Text'),
                  ]);
                  if (fields != null) {
                    await edit('text', {'slide': slide, 'text': fields[0]});
                  }
                },
          child: Text(t('افزودن متن', 'Add text')),
        ),
    ];
  }
}
