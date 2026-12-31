import 'package:flutter/material.dart';
import 'package:mobile_app/data/httlvn_client.dart';
import 'package:mobile_app/data/reader_db.dart';
import 'package:mobile_app/models/bible_models.dart';
import 'package:mobile_app/services/api_key_service.dart';
import 'package:mobile_app/services/app_update_service.dart';
import 'package:mobile_app/services/gemini_client.dart';
import 'package:mobile_app/services/graphrag_engine.dart';
import 'package:mobile_app/services/knowledge_pack_service.dart';
import 'package:mobile_app/services/offline_download_manager.dart';
import 'package:mobile_app/services/reading_state_service.dart';
import 'package:mobile_app/ui/ai/ai_search_screen.dart';
import 'package:mobile_app/ui/reader/reader_screen.dart';
import 'package:mobile_app/ui/settings/offline_settings_screen.dart';
import 'package:mobile_app/ui/widgets/app_update_dialog.dart';

/// 3-tab root shell keeping Reader, AI Search, and Offline/Settings alive in an IndexedStack.
class HomeShell extends StatefulWidget {
  const HomeShell({
    super.key,
    required this.readerController,
    required this.readingStateService,
    required this.readerDb,
    required this.httlvnClient,
    required this.offlineDownloadManager,
    required this.apiKeyService,
    required this.geminiClient,
    required this.knowledgePackService,
    required this.graphRagEngine,
    required this.fontSize,
    required this.themeMode,
    required this.onToggleTheme,
    required this.onFontSizeChanged,
    required this.onThemeModeChanged,
    this.appUpdateService,
  });

  final ReaderController readerController;
  final ReadingStateService readingStateService;
  final ReaderDb readerDb;
  final HttlvnClient httlvnClient;
  final OfflineDownloadManager offlineDownloadManager;
  final ApiKeyService apiKeyService;
  final GeminiClient geminiClient;
  final KnowledgePackService knowledgePackService;
  final GraphRagEngine graphRagEngine;
  final double fontSize;
  final ThemeMode themeMode;
  final VoidCallback onToggleTheme;
  final ValueChanged<double> onFontSizeChanged;
  final ValueChanged<ThemeMode> onThemeModeChanged;
  final AppUpdateService? appUpdateService;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _currentIndex = 0;
  String? _prefilledAiQuery;
  int _prefillNonce = 0;

  @override
  void initState() {
    super.initState();
    if (widget.appUpdateService != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _checkStartupUpdate();
      });
    }
  }

  Future<void> _checkStartupUpdate() async {
    final service = widget.appUpdateService;
    if (service == null || !mounted) return;
    try {
      final info = await service.checkForUpdate();
      if (!mounted || info == null) return;
      await showAppUpdateDialog(
        context,
        info: info,
        updateService: service,
      );
    } catch (_) {
      // Ignore startup update errors so offline launches stay smooth.
    }
  }

  void _jumpToCitation(AiCitation citation) {
    setState(() {
      _currentIndex = 0;
    });
    widget.readerController.jumpTo(
      ReadingPosition(
        versionCode: widget.readerController.position.versionCode,
        bookSlug: citation.bookSlug,
        chapter: citation.chapter,
        anchorVerse: citation.verseStart,
      ),
    );
  }

  void _askAiAboutVerse(String prompt) {
    setState(() {
      _prefilledAiQuery = prompt;
      _prefillNonce++;
      _currentIndex = 1;
    });
  }

  void _openOfflineSettings() {
    setState(() {
      _currentIndex = 2;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _currentIndex,
        children: [
          ReaderScreen(
            controller: widget.readerController,
            readingStateService: widget.readingStateService,
            readerDb: widget.readerDb,
            fontSize: widget.fontSize,
            onToggleTheme: widget.onToggleTheme,
            onFontSizeChanged: widget.onFontSizeChanged,
            onAskAiAboutVerse: _askAiAboutVerse,
            onOpenOfflineSettings: _openOfflineSettings,
          ),
          AiSearchScreen(
            apiKeyService: widget.apiKeyService,
            geminiClient: widget.geminiClient,
            knowledgePackService: widget.knowledgePackService,
            graphRagEngine: widget.graphRagEngine,
            readerDb: widget.readerDb,
            onJumpToCitation: _jumpToCitation,
            onOpenOfflineSettings: _openOfflineSettings,
            prefilledQuery: _prefilledAiQuery,
            prefillNonce: _prefillNonce,
            isActive: _currentIndex == 1,
          ),
          OfflineSettingsScreen(
            knowledgePackService: widget.knowledgePackService,
            offlineDownloadManager: widget.offlineDownloadManager,
            apiKeyService: widget.apiKeyService,
            geminiClient: widget.geminiClient,
            readerDb: widget.readerDb,
            httlvnClient: widget.httlvnClient,
            fontSize: widget.fontSize,
            themeMode: widget.themeMode,
            onFontSizeChanged: widget.onFontSizeChanged,
            onThemeModeChanged: widget.onThemeModeChanged,
            appUpdateService: widget.appUpdateService,
            isActive: _currentIndex == 2,
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentIndex,
        onDestinationSelected: (index) {
          setState(() {
            _currentIndex = index;
          });
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.menu_book_outlined),
            selectedIcon: Icon(Icons.menu_book),
            label: 'Đọc',
          ),
          NavigationDestination(
            icon: Icon(Icons.auto_awesome_outlined),
            selectedIcon: Icon(Icons.auto_awesome),
            label: 'Hỏi AI',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: 'Offline & Cài đặt',
          ),
        ],
      ),
    );
  }
}
