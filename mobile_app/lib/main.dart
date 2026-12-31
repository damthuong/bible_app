import 'package:flutter/material.dart';
import 'package:mobile_app/data/httlvn_client.dart';
import 'package:mobile_app/data/reader_db.dart';
import 'package:mobile_app/services/api_key_service.dart';
import 'package:mobile_app/services/app_update_service.dart';
import 'package:mobile_app/services/gemini_client.dart';
import 'package:mobile_app/services/graphrag_engine.dart';
import 'package:mobile_app/services/knowledge_pack_service.dart';
import 'package:mobile_app/services/offline_download_manager.dart';
import 'package:mobile_app/services/reading_state_service.dart';
import 'package:mobile_app/ui/home_shell.dart';
import 'package:mobile_app/ui/reader/reader_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const BibleApp());
}

/// Root application widget wiring offline-first Bible Reader and GraphRAG AI services.
class BibleApp extends StatefulWidget {
  const BibleApp({
    super.key,
    this.readerDb,
    this.readingStateService,
    this.httlvnClient,
    this.knowledgePackService,
    this.apiKeyService,
    this.geminiClient,
    this.graphRagEngine,
    this.appUpdateService,
  });

  final ReaderDb? readerDb;
  final ReadingStateService? readingStateService;
  final HttlvnClient? httlvnClient;
  final KnowledgePackService? knowledgePackService;
  final ApiKeyService? apiKeyService;
  final GeminiClient? geminiClient;
  final GraphRagEngine? graphRagEngine;
  final AppUpdateService? appUpdateService;

  @override
  State<BibleApp> createState() => _BibleAppState();
}

class _BibleAppState extends State<BibleApp> {
  late final ReadingStateService _readingStateService;
  late final HttlvnClient _httlvnClient;
  late final KnowledgePackService _knowledgePackService;
  late final ApiKeyService _apiKeyService;
  late final GeminiClient _geminiClient;
  late final GraphRagEngine _graphRagEngine;
  late final AppUpdateService _appUpdateService;

  ReaderDb? _readerDb;
  late final bool _ownsDb;
  OfflineDownloadManager? _offlineDownloadManager;
  ReaderController? _readerController;

  double _fontSize = ReadingStateService.defaultFontSize;
  ThemeMode _themeMode = ThemeMode.system;
  bool _isReady = false;

  @override
  void initState() {
    super.initState();
    _readingStateService = widget.readingStateService ?? ReadingStateService();
    _httlvnClient = widget.httlvnClient ?? HttlvnClient();
    _knowledgePackService =
        widget.knowledgePackService ?? KnowledgePackService();
    _apiKeyService = widget.apiKeyService ?? ApiKeyService();
    _geminiClient = widget.geminiClient ??
        GeminiClient(
          deviceIdProvider: _apiKeyService.getOrCreateDeviceId,
        );
    _graphRagEngine = widget.graphRagEngine ?? GraphRagEngine();
    _appUpdateService = widget.appUpdateService ?? AppUpdateService();
    _ownsDb = widget.readerDb == null;
    _init();
  }

  Future<void> _init() async {
    final db = widget.readerDb ?? await ReaderDb.open();
    final fontSize = await _readingStateService.loadFontSize();
    final themeMode = await _readingStateService.loadThemeMode();

    final downloadManager = OfflineDownloadManager(
      client: _httlvnClient,
      readerDb: db,
    );
    final controller = ReaderController(
      readerDb: db,
      readingStateService: _readingStateService,
      client: _httlvnClient,
      knowledgePackService: _knowledgePackService,
    );

    if (!mounted) {
      downloadManager.dispose();
      controller.dispose();
      if (_ownsDb) await db.close();
      return;
    }

    setState(() {
      _readerDb = db;
      _offlineDownloadManager = downloadManager;
      _readerController = controller;
      _fontSize = fontSize;
      _themeMode = themeMode;
      _isReady = true;
    });
  }

  @override
  void dispose() {
    _offlineDownloadManager?.dispose();
    _readerController?.dispose();
    if (_ownsDb) {
      _readerDb?.close();
    }
    super.dispose();
  }

  void _updateFontSize(double next) {
    setState(() => _fontSize = next);
    _readingStateService.saveFontSize(next);
  }

  void _updateThemeMode(ThemeMode next) {
    setState(() => _themeMode = next);
    _readingStateService.saveThemeMode(next);
  }

  void _toggleTheme() {
    final next =
        _themeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    _updateThemeMode(next);
  }

  @override
  Widget build(BuildContext context) {
    const seedColor = Color(0xFF5D4037);
    return MaterialApp(
      title: 'Kinh Thánh AI',
      debugShowCheckedModeBanner: false,
      themeMode: _themeMode,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: seedColor,
          brightness: Brightness.light,
        ),
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: seedColor,
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: _isReady
          ? HomeShell(
              readerController: _readerController!,
              readingStateService: _readingStateService,
              readerDb: _readerDb!,
              httlvnClient: _httlvnClient,
              offlineDownloadManager: _offlineDownloadManager!,
              apiKeyService: _apiKeyService,
              geminiClient: _geminiClient,
              knowledgePackService: _knowledgePackService,
              graphRagEngine: _graphRagEngine,
              fontSize: _fontSize,
              themeMode: _themeMode,
              onToggleTheme: _toggleTheme,
              onFontSizeChanged: _updateFontSize,
              onThemeModeChanged: _updateThemeMode,
              appUpdateService: _appUpdateService,
            )
          : const Scaffold(
              body: Center(child: CircularProgressIndicator()),
            ),
    );
  }
}
