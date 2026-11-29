import 'dart:convert';
import 'dart:io';

import 'office/office_screen.dart';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    for (final name in manifest.listAssets().where(
      (name) =>
          name.startsWith('assets/licenses/') ||
          name.endsWith('OFL-Vazirmatn.txt'),
    )) {
      yield LicenseEntryWithLineBreaks([
        name.contains('Vazirmatn') ? 'Vazirmatn' : 'Rustina Office',
      ], await rootBundle.loadString(name));
    }
  });
  runApp(const DocsyApp());
}

class DocsyApp extends StatefulWidget {
  const DocsyApp({super.key});
  @override
  State<DocsyApp> createState() => _DocsyAppState();
}

class _DocsyAppState extends State<DocsyApp> {
  static const _languageKey = 'docsy_language_fa_v1';
  static const _themeKey = 'docsy_dark_theme_v1';
  ThemeMode mode = ThemeMode.light;
  bool fa = true;

  @override
  void initState() {
    super.initState();
    _loadPreferences();
  }

  Future<void> _loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    {
      setState(() {
        fa = prefs.getBool(_languageKey) ?? true;
        mode = (prefs.getBool(_themeKey) ?? false)
            ? ThemeMode.dark
            : ThemeMode.light;
      });
    }
  }

  Future<void> _toggleLanguage() async {
    setState(() => fa = !fa);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_languageKey, fa);
  }

  Future<void> _toggleTheme() async {
    setState(
      () => mode = mode == ThemeMode.light ? ThemeMode.dark : ThemeMode.light,
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_themeKey, mode == ThemeMode.dark);
  }

  @override
  Widget build(BuildContext context) {
    const accent = Color(0xFFFF8A3D);
    ThemeData makeTheme(bool dark) => ThemeData(
      useMaterial3: true,
      fontFamily: 'Vazirmatn',
      colorScheme: ColorScheme.fromSeed(
        seedColor: accent,
        brightness: dark ? Brightness.dark : Brightness.light,
      ),
      scaffoldBackgroundColor: dark
          ? const Color(0xFF111111)
          : const Color(0xFFF7F7F5),
      appBarTheme: AppBarTheme(
        backgroundColor: dark
            ? const Color(0xFF111111)
            : const Color(0xFFF7F7F5),
        elevation: 0,
      ),
      cardColor: dark ? const Color(0xFF1D1D1D) : Colors.white,
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: dark ? const Color(0xFF262626) : const Color(0xFFECECE9),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide.none,
        ),
      ),
    );
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Docsy',
      theme: makeTheme(false),
      darkTheme: makeTheme(true),
      themeMode: mode,
      locale: Locale(fa ? 'fa' : 'en'),
      supportedLocales: const [Locale('fa'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: DocsyHome(
        fa: fa,
        dark: mode == ThemeMode.dark,
        toggleLanguage: _toggleLanguage,
        toggleTheme: _toggleTheme,
      ),
    );
  }
}

class DocFile {
  const DocFile(this.path, this.name, this.ext, this.added, {this.size = 0});
  final String path, name, ext;
  final int added;
  final int size;

  Map<String, dynamic> toJson() => {
    'path': path,
    'name': name,
    'ext': ext,
    'added': added,
    'size': size,
  };

  factory DocFile.fromJson(Map<String, dynamic> j) => DocFile(
    j['path'] as String? ?? '',
    j['name'] as String? ?? 'Document',
    j['ext'] as String? ?? '',
    j['added'] as int? ?? 0,
    size: j['size'] as int? ?? 0,
  );
}

String formatFileSize(int bytes) {
  if (bytes <= 0) return '';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
}

class DocsyHome extends StatefulWidget {
  const DocsyHome({
    super.key,
    required this.fa,
    required this.dark,
    required this.toggleLanguage,
    required this.toggleTheme,
  });
  final bool fa, dark;
  final VoidCallback toggleLanguage, toggleTheme;
  @override
  State<DocsyHome> createState() => _DocsyHomeState();
}

class _DocsyHomeState extends State<DocsyHome> {
  static const storageKey = 'docsy_recent_v1';
  final search = TextEditingController();
  List<DocFile> files = [];
  String query = '', filter = 'all';
  bool loading = true;
  bool get fa => widget.fa;
  String t(String f, String e) => fa ? f : e;
  static const extensions = [
    'pdf',
    'doc',
    'docx',
    'xls',
    'xlsx',
    'ppt',
    'pptx',
    'txt',
    'rtf',
    'csv',
    'odt',
    'ods',
    'odp',
  ];

  @override
  void initState() {
    super.initState();
    loadFiles();
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<void> loadFiles() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(storageKey);
    if (raw != null) {
      try {
        final restored = (jsonDecode(raw) as List<dynamic>)
            .whereType<Map<String, dynamic>>()
            .map(DocFile.fromJson)
            .where((file) => file.path.isNotEmpty)
            .toList();
        // Drop stale entries rather than leaving files that can never open.
        // The source files themselves are never deleted here.
        files = restored.where((file) {
          try {
            return File(file.path).existsSync();
          } catch (_) {
            return false;
          }
        }).toList();
        if (files.length != restored.length) {
          await prefs.setString(
            storageKey,
            jsonEncode(files.map((file) => file.toJson()).toList()),
          );
        }
      } catch (_) {
        await prefs.remove(storageKey);
        files = [];
      }
    }
    if (mounted) setState(() => loading = false);
  }

  Future<void> saveFiles() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      storageKey,
      jsonEncode(files.map((f) => f.toJson()).toList()),
    );
  }

  Future<void> removeFile(DocFile file) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(t('حذف از کتابخانه', 'Remove from library')),
        content: Text(
          t(
            'آیا از حذف «${file.name}» از کتابخانه اطمینان دارید؟',
            'Are you sure you want to remove "${file.name}" from your library?',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(t('انصراف', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: Text(t('حذف', 'Remove')),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    setState(() => files.removeWhere((item) => item.path == file.path));
    await saveFiles();

    // Only delete files that Docsy itself copied into its private library.
    // Older entries may point to the user's original documents.
    try {
      final appDirectory = await getApplicationDocumentsDirectory();
      final managedDirectory = p.normalize(
        p.join(appDirectory.path, 'documents'),
      );
      final candidate = p.normalize(file.path);
      if (p.isWithin(managedDirectory, candidate) &&
          await File(candidate).exists()) {
        await File(candidate).delete();
      }
    } catch (_) {
      // The library entry is removed even if private-file cleanup fails.
    }
    message(t('از کتابخانه حذف شد.', 'Removed from your library.'));
  }

  void message(String text) {
    if (!mounted) return;
    {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
      );
    }
  }

  Future<void> pickFiles() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: extensions,
        allowMultiple: true,
        withData: false,
        withReadStream: true,
      );
      if (result == null) return;

      // Keep an app-owned copy instead of depending on a temporary picker path
      // or a content URI whose access may expire after the picker closes.
      final appDirectory = await getApplicationDocumentsDirectory();
      final libraryDirectory = Directory(
        p.join(appDirectory.path, 'documents'),
      );
      await libraryDirectory.create(recursive: true);

      final picked = <DocFile>[];
      var failed = 0;
      for (var i = 0; i < result.files.length; i++) {
        final file = result.files[i];
        final name = p.basename(file.name);
        final stamp = DateTime.now().microsecondsSinceEpoch;
        final destination = File(
          p.join(libraryDirectory.path, '${stamp}_${i}_$name'),
        );
        try {
          final sourcePath = file.path;
          if (sourcePath != null && await File(sourcePath).exists()) {
            await File(sourcePath).copy(destination.path);
          } else if (file.readStream != null) {
            final sink = destination.openWrite();
            try {
              await for (final chunk in file.readStream!) {
                sink.add(chunk);
              }
              await sink.flush();
            } finally {
              await sink.close();
            }
          } else if (file.bytes != null) {
            await destination.writeAsBytes(file.bytes!, flush: true);
          } else {
            failed++;
            continue;
          }

          final fileLength = await destination.length();
          picked.add(
            DocFile(
              destination.path,
              name,
              p.extension(name).replaceFirst('.', '').toLowerCase(),
              DateTime.now().millisecondsSinceEpoch,
              size: fileLength,
            ),
          );
        } catch (error, stackTrace) {
          debugPrint(
            'Docsy: failed to copy picked file "${file.name}": $error',
          );
          debugPrintStack(stackTrace: stackTrace);
          failed++;
          if (await destination.exists()) {
            await destination.delete();
          }
        }
      }

      if (picked.isEmpty) {
        message(
          t(
            'خواندن فایل انتخاب‌شده ممکن نشد. دوباره انتخابش کن.',
            'Could not read the selected file. Please choose it again.',
          ),
        );
        return;
      }

      setState(() {
        for (final file in picked.reversed) {
          files.removeWhere((old) => old.path == file.path);
          files.insert(0, file);
        }
      });
      await saveFiles();

      if (picked.length == 1) {
        await openFile(picked.first);
      } else {
        message(
          failed > 0
              ? t(
                  '${picked.length} فایل اضافه شد؛ $failed فایل خوانده نشد.',
                  '${picked.length} files added; $failed could not be read.',
                )
              : t(
                  'فایل‌ها به کتابخانه اضافه شدند.',
                  'Files added to your library.',
                ),
        );
      }
    } catch (error, stackTrace) {
      debugPrint('Docsy: file picker flow failed: $error');
      debugPrintStack(stackTrace: stackTrace);
      if (!mounted) return;
      message(
        t(
          'انتخاب فایل انجام نشد. دوباره تلاش کن؛ اگر مشکل ادامه داشت، فایل دیگری را امتحان کن.',
          'File selection failed. Please try again, or choose a different file if the issue persists.',
        ),
      );
    }
  }

  Future<void> rememberOffice(String path, String name) async {
    final file = DocFile(
      path,
      name,
      p.extension(name).substring(1),
      DateTime.now().millisecondsSinceEpoch,
      size: await File(path).length(),
    );
    if (!mounted) return;
    {
      setState(() {
        files.removeWhere((old) => old.path == path);
        files.insert(0, file);
      });
    }
    await saveFiles();
  }

  Future<void> newDocument() async {
    final kind = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final item in {
              'word': 'Word',
              'sheet': 'Excel',
              'slides': 'PowerPoint',
            }.entries)
              ListTile(
                leading: Icon(
                  item.key == 'word'
                      ? Icons.article_outlined
                      : item.key == 'sheet'
                      ? Icons.grid_on
                      : Icons.slideshow,
                ),
                title: Text(item.value),
                onTap: () => Navigator.pop(context, item.key),
              ),
          ],
        ),
      ),
    );
    if (kind == null || !mounted) return;
    {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => OfficeScreen(
            name: t('سند جدید', 'Untitled'),
            kind: kind,
            fa: fa,
            onSaved: rememberOffice,
          ),
        ),
      );
    }
  }

  Future<void> openFile(DocFile f) async {
    try {
      if (!await File(f.path).exists()) {
        message(
          t(
            'فایل پیدا نشد؛ دوباره انتخابش کن.',
            'File not found. Please select it again.',
          ),
        );
        return;
      }
      if (!mounted) return;
      final kind = switch (f.ext) {
        'doc' || 'docx' || 'rtf' || 'odt' => 'word',
        'xls' || 'xlsx' || 'ods' => 'sheet',
        'pptx' => 'slides',
        _ => null,
      };
      if (kind != null) {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => OfficeScreen(
              source: f.path,
              name: f.name,
              kind: kind,
              fa: fa,
              onSaved: rememberOffice,
            ),
          ),
        );
        return;
      }
      if (f.ext == 'pdf') {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) =>
                PdfReaderScreen(path: f.path, title: f.name, fa: fa),
          ),
        );
        return;
      }
      if (['txt', 'csv'].contains(f.ext)) {
        final source = File(f.path);
        final sourceLength = await source.length();
        if (!mounted) return;
        if (sourceLength <= 2 * 1024 * 1024) {
          final bytes = await source.readAsBytes();
          String text;
          try {
            text = utf8.decode(bytes, allowMalformed: true);
          } catch (_) {
            text = String.fromCharCodes(bytes);
          }
          if (!mounted) return;
          {
            await showDialog<void>(
              context: context,
              builder: (dialogContext) => AlertDialog(
                title: Text(
                  f.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                content: SizedBox(
                  width: double.maxFinite,
                  child: SingleChildScrollView(
                    child: SelectableText(
                      text,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                        height: 1.45,
                      ),
                    ),
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    child: Text(t('بستن', 'Close')),
                  ),
                ],
              ),
            );
          }
          return;
        }
      }
      final result = await OpenFilex.open(f.path);
      if (result.type != ResultType.done) {
        final details = result.message.trim();
        message(
          details.isNotEmpty
              ? t(
                  'بازکردن فایل ممکن نشد: $details',
                  'Could not open file: $details',
                )
              : t(
                  'برنامه سازگار برای بازکردن این فایل پیدا نشد.',
                  'No compatible app was found to open this file.',
                ),
        );
      }
    } catch (_) {
      message(
        t(
          'بازکردن فایل ناموفق بود. فایل را بررسی کن و دوباره تلاش کن.',
          'Could not open the file. Check the file and try again.',
        ),
      );
    }
  }

  Color fileColor(String e) {
    if (e == 'pdf') return const Color(0xFFE45B55);
    if (['doc', 'docx', 'odt', 'rtf', 'txt'].contains(e)) {
      return const Color(0xFF4D86E8);
    }
    if (['xls', 'xlsx', 'csv', 'ods'].contains(e)) {
      return const Color(0xFF35A875);
    }
    if (['ppt', 'pptx', 'odp'].contains(e)) return const Color(0xFFE58B45);
    {
      return const Color(0xFF8A78D8);
    }
  }

  IconData fileIcon(String e) {
    if (e == 'pdf') return Icons.picture_as_pdf_rounded;
    if (['doc', 'docx', 'odt', 'rtf', 'txt'].contains(e)) {
      return Icons.article_rounded;
    }
    if (['xls', 'xlsx', 'csv', 'ods'].contains(e)) return Icons.grid_on_rounded;
    if (['ppt', 'pptx', 'odp'].contains(e)) return Icons.slideshow_rounded;
    {
      return Icons.description_rounded;
    }
  }

  List<DocFile> get visibleFiles => files.where((f) {
    final q = f.name.toLowerCase().contains(query.toLowerCase());
    final match = switch (filter) {
      'pdf' => f.ext == 'pdf',
      'word' => ['doc', 'docx', 'odt', 'rtf', 'txt'].contains(f.ext),
      'sheet' => ['xls', 'xlsx', 'csv', 'ods'].contains(f.ext),
      'slides' => ['ppt', 'pptx', 'odp'].contains(f.ext),
      _ => true,
    };
    return q && match;
  }).toList();
  int count(List<String> e) => files.where((f) => e.contains(f.ext)).length;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final docs = visibleFiles;
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'docsy',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        actions: [
          IconButton(
            onPressed: widget.toggleLanguage,
            tooltip: t('تغییر زبان', 'Change language'),
            icon: const Icon(Icons.translate_rounded),
          ),
          IconButton(
            onPressed: widget.toggleTheme,
            tooltip: t('تغییر تم', 'Toggle theme'),
            icon: Icon(
              widget.dark
                  ? Icons.light_mode_outlined
                  : Icons.dark_mode_outlined,
            ),
          ),
          IconButton(
            onPressed: () =>
                showLicensePage(context: context, applicationName: 'Docsy'),
            tooltip: t('درباره و مجوزها', 'About and licenses'),
            icon: const Icon(Icons.info_outline),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: RefreshIndicator(
              onRefresh: loadFiles,
              child: CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
                    sliver: SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            t('فضای کار اسناد', 'Your document workspace'),
                            style: theme.textTheme.headlineMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            t(
                              'بخوان، ویرایش کن و ذخیره کن؛ روی همین دستگاه.',
                              'Read, edit and save, right on your device.',
                            ),
                            style: TextStyle(color: muted),
                          ),
                          const SizedBox(height: 24),
                          Wrap(
                            spacing: 12,
                            runSpacing: 12,
                            children: [
                              FilledButton.icon(
                                onPressed: newDocument,
                                icon: const Icon(Icons.add_rounded),
                                label: Text(t('ساخت سند', 'Create document')),
                              ),
                              OutlinedButton.icon(
                                onPressed: pickFiles,
                                icon: const Icon(Icons.folder_open_rounded),
                                label: Text(t('بازکردن فایل', 'Open files')),
                              ),
                            ],
                          ),
                          const SizedBox(height: 32),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  t('کتابخانه', 'Your library'),
                                  style: theme.textTheme.titleLarge?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              Text(
                                '${files.length}',
                                style: TextStyle(color: muted),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          TextField(
                            controller: search,
                            onChanged: (v) => setState(() => query = v),
                            decoration: InputDecoration(
                              hintText: t('جست‌وجوی اسناد', 'Search documents'),
                              prefixIcon: const Icon(Icons.search_rounded),
                              suffixIcon: query.isEmpty
                                  ? null
                                  : IconButton(
                                      onPressed: () {
                                        search.clear();
                                        setState(() => query = '');
                                      },
                                      icon: const Icon(Icons.close_rounded),
                                    ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                for (final entry in {
                                  'all': t('همه', 'All'),
                                  'pdf': 'PDF',
                                  'word': 'Word',
                                  'sheet': 'Excel',
                                  'slides': 'PowerPoint',
                                }.entries)
                                  Padding(
                                    padding: const EdgeInsetsDirectional.only(
                                      end: 8,
                                    ),
                                    child: ChoiceChip(
                                      label: Text(entry.value),
                                      selected: filter == entry.key,
                                      showCheckmark: false,
                                      onSelected: (_) =>
                                          setState(() => filter = entry.key),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 20),
                        ],
                      ),
                    ),
                  ),
                  if (loading)
                    const SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.all(48),
                        child: Center(child: CircularProgressIndicator()),
                      ),
                    )
                  else if (docs.isEmpty)
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      sliver: SliverToBoxAdapter(
                        child: files.isEmpty
                            ? emptyState()
                            : Padding(
                                padding: const EdgeInsets.all(32),
                                child: Text(
                                  t('سندی پیدا نشد', 'No matching documents'),
                                  textAlign: TextAlign.center,
                                ),
                              ),
                      ),
                    )
                  else
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      sliver: SliverList(
                        delegate: SliverChildBuilderDelegate(
                          (context, index) => Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: documentRow(docs[index], muted),
                          ),
                          childCount: docs.length,
                        ),
                      ),
                    ),
                  const SliverToBoxAdapter(child: SizedBox(height: 32)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget documentRow(DocFile f, Color muted) {
    final c = fileColor(f.ext);
    final sizeText = formatFileSize(f.size);
    final info = sizeText.isNotEmpty
        ? '${f.ext.toUpperCase()} • $sizeText'
        : f.ext.toUpperCase();

    return Material(
      color: Theme.of(context).cardColor,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: () => openFile(f),
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsets.all(13),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 52,
                decoration: BoxDecoration(
                  color: c.withValues(alpha: .12),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(fileIcon(f.ext), color: c, size: 25),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      f.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      info,
                      style: TextStyle(
                        color: muted,
                        fontSize: 11,
                        letterSpacing: .8,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: t('حذف از کتابخانه', 'Remove from library'),
                onPressed: () => removeFile(f),
                icon: Icon(Icons.close_rounded, color: muted, size: 19),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget emptyState() => Container(
    padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 30),
    decoration: BoxDecoration(
      color: Theme.of(context).cardColor,
      borderRadius: BorderRadius.circular(22),
    ),
    child: Column(
      children: [
        Container(
          width: 62,
          height: 62,
          decoration: BoxDecoration(
            color: const Color(0xFFFF8A3D).withValues(alpha: .13),
            shape: BoxShape.circle,
          ),
          child: const Icon(
            Icons.folder_open_rounded,
            size: 29,
            color: Color(0xFFFF8A3D),
          ),
        ),
        const SizedBox(height: 14),
        Text(
          t('هنوز فایلی اینجا نیست', 'Nothing here yet'),
          style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16),
        ),
        const SizedBox(height: 7),
        Text(
          t(
            'اولین سندت را انتخاب کن تا اینجا نمایش داده شود.',
            'Choose your first document and it will appear here.',
          ),
          textAlign: TextAlign.center,
          style: TextStyle(
            color: widget.dark ? Colors.white60 : Colors.black54,
            height: 1.5,
            fontSize: 12,
          ),
        ),
        const SizedBox(height: 16),
        OutlinedButton.icon(
          onPressed: pickFiles,
          icon: const Icon(Icons.add_rounded),
          label: Text(t('انتخاب فایل', 'Choose a file')),
        ),
      ],
    ),
  );
  Widget statCard(String title, int value, IconData icon, Color color) =>
      Container(
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(
          color: Theme.of(context).cardColor,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: color, size: 20),
            const SizedBox(height: 14),
            Text(
              value.toString().padLeft(2, '0'),
              style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 3),
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                color: widget.dark ? Colors.white60 : Colors.black54,
              ),
            ),
          ],
        ),
      );
}

class PdfReaderScreen extends StatefulWidget {
  const PdfReaderScreen({
    super.key,
    required this.path,
    required this.title,
    required this.fa,
  });
  final String path;
  final String title;
  final bool fa;

  @override
  State<PdfReaderScreen> createState() => _PdfReaderScreenState();
}

class _PdfReaderScreenState extends State<PdfReaderScreen> {
  final PdfViewerController _controller = PdfViewerController();
  int _currentPage = 1;
  int _totalPages = 0;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            if (_totalPages > 0)
              Text(
                widget.fa
                    ? 'صفحه $_currentPage از $_totalPages'
                    : 'Page $_currentPage of $_totalPages',
                style: TextStyle(
                  fontSize: 12,
                  color: dark ? Colors.white60 : Colors.black54,
                  fontWeight: FontWeight.normal,
                ),
              ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: widget.fa
                ? 'بازکردن با برنامه دیگر'
                : 'Open with another app',
            onPressed: () => OpenFilex.open(widget.path),
            icon: const Icon(Icons.open_in_new_rounded),
          ),
        ],
      ),
      body: PdfViewer.file(
        widget.path,
        controller: _controller,
        params: PdfViewerParams(
          backgroundColor: dark
              ? const Color(0xFF111111)
              : const Color(0xFFF0F0EE),
          onViewerReady: (document, controller) {
            setState(() {
              _totalPages = document.pages.length;
              _currentPage = controller.pageNumber ?? 1;
            });
          },
          onPageChanged: (pageNumber) {
            if (pageNumber != null && pageNumber != _currentPage) {
              setState(() => _currentPage = pageNumber);
            }
          },
          loadingBannerBuilder: (context, bytesDownloaded, totalBytes) =>
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(),
                    const SizedBox(height: 12),
                    Text(
                      widget.fa ? 'در حال بارگذاری سند…' : 'Loading document…',
                    ),
                  ],
                ),
              ),
        ),
      ),
    );
  }
}
