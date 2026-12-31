import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:mobile_app/data/httlvn_client.dart';
import 'package:mobile_app/data/reader_db.dart';
import 'package:mobile_app/models/bible_models.dart';
import 'package:mobile_app/services/api_key_service.dart';
import 'package:mobile_app/services/app_update_service.dart';
import 'package:mobile_app/services/gemini_client.dart';
import 'package:mobile_app/services/knowledge_pack_service.dart';
import 'package:mobile_app/services/offline_download_manager.dart';
import 'package:mobile_app/ui/reader/reader_screen.dart';
import 'package:mobile_app/ui/widgets/app_update_dialog.dart';
import 'package:sqflite/sqflite.dart';

/// Offline Knowledge Pack, Bible chapter cache, and reader preferences screen.
class OfflineSettingsScreen extends StatefulWidget {
  const OfflineSettingsScreen({
    super.key,
    required this.knowledgePackService,
    required this.offlineDownloadManager,
    this.apiKeyService,
    this.geminiClient,
    required this.readerDb,
    required this.httlvnClient,
    required this.fontSize,
    required this.themeMode,
    required this.onFontSizeChanged,
    required this.onThemeModeChanged,
    this.pickKnowledgePackFile,
    this.isActive = true,
    this.packManifestUrl,
    this.appUpdateService,
  });

  final KnowledgePackService knowledgePackService;
  final OfflineDownloadManager offlineDownloadManager;
  final ApiKeyService? apiKeyService;
  final GeminiClient? geminiClient;
  final ReaderDb readerDb;
  final HttlvnClient httlvnClient;
  final double fontSize;
  final ThemeMode themeMode;
  final ValueChanged<double> onFontSizeChanged;
  final ValueChanged<ThemeMode> onThemeModeChanged;
  final Future<String?> Function()? pickKnowledgePackFile;
  final bool isActive;
  final String? packManifestUrl;
  final AppUpdateService? appUpdateService;

  static const String defaultPackManifestUrl =
      String.fromEnvironment('PACK_MANIFEST_URL');

  @override
  State<OfflineSettingsScreen> createState() => _OfflineSettingsScreenState();
}

class _OfflineSettingsScreenState extends State<OfflineSettingsScreen> {
  final TextEditingController _manifestUrlController = TextEditingController();

  KnowledgePackStatus? _packStatus;
  bool _isPackBusy = false;
  bool _isDownloadingPack = false;
  double? _packDownloadProgress;
  String? _packMessage;
  String? _packError;
  bool _isCheckingAppUpdate = false;

  String? get _effectivePackManifestUrl {
    final raw =
        (widget.packManifestUrl ?? OfflineSettingsScreen.defaultPackManifestUrl)
            .trim();
    if (raw.isEmpty) return null;
    return raw;
  }

  List<BibleVersion> _versions = List.of(ReaderController.defaultVersions);
  String _selectedVersion = ReaderController.defaultVersions.first.code;
  int _cachedChaptersCount = 0;
  List<BibleBook> _books = const [];
  String? _selectedBookSlug;
  bool _isFetchingBooks = false;
  String? _offlineError;
  late DownloadProgress _downloadProgress;
  StreamSubscription<DownloadProgress>? _downloadSub;

  @override
  void initState() {
    super.initState();
    _downloadProgress = widget.offlineDownloadManager.currentProgress;
    _downloadSub = widget.offlineDownloadManager.progressStream.listen((prog) {
      if (!mounted) return;
      setState(() {
        _downloadProgress = prog;
      });
      if (prog.state == DownloadState.completed ||
          prog.state == DownloadState.paused ||
          prog.state == DownloadState.error) {
        _refreshVersionStats();
      }
    });
    _refreshAll();
  }

  @override
  void didUpdateWidget(covariant OfflineSettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) {
      _refreshAll();
    }
  }

  @override
  void dispose() {
    _downloadSub?.cancel();
    _manifestUrlController.dispose();
    super.dispose();
  }

  Future<void> _refreshAll() async {
    if (!mounted) return;
    try {
      final pack = await widget.knowledgePackService.getStatus();
      if (!mounted) return;
      setState(() {
        _packStatus = pack;
      });
    } on DatabaseException {
      return;
    }
    if (!mounted) return;
    await _loadVersions();
    if (!mounted) return;
    await _refreshVersionStats();
  }

  Future<void> _loadVersions() async {
    try {
      final fetched = await widget.httlvnClient.fetchVersions();
      if (!mounted || fetched.isEmpty) return;
      setState(() {
        _versions = fetched;
        if (!_versions.any((v) => v.code == _selectedVersion)) {
          _selectedVersion = _versions.first.code;
        }
      });
    } catch (_) {
      // Offline or transient error: keep defaultVersions fallback.
    }
  }

  Future<void> _refreshVersionStats() async {
    if (!mounted) return;
    try {
      final count = await widget.readerDb.countCachedChapters(_selectedVersion);
      if (!mounted) return;
      final books = await widget.readerDb.getBooks(_selectedVersion);
      if (!mounted) return;
      setState(() {
        _cachedChaptersCount = count;
        _books = books;
        if (_books.isNotEmpty &&
            !_books.any((b) => b.slug == _selectedBookSlug)) {
          _selectedBookSlug = _books.first.slug;
        } else if (_books.isEmpty) {
          _selectedBookSlug = null;
        }
      });
    } on DatabaseException {
      // Ignore database_closed races during widget teardown.
    }
  }

  Future<void> _downloadOnlinePack(String manifestUrl) async {
    final uri = Uri.tryParse(manifestUrl.trim());
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      setState(() {
        _packError = 'URL manifest gói tri thức không hợp lệ.';
      });
      return;
    }
    await _runPackDownload(uri, showSnackBarOnSuccess: true);
  }

  Future<void> _downloadPackFromManifest() async {
    final raw = _manifestUrlController.text.trim();
    final uri = Uri.tryParse(raw);
    if (uri == null || !uri.hasScheme) {
      setState(() {
        _packError = 'Vui lòng nhập URL manifest.json hợp lệ.';
      });
      return;
    }
    await _runPackDownload(uri, showSnackBarOnSuccess: false);
  }

  Future<void> _runPackDownload(
    Uri uri, {
    required bool showSnackBarOnSuccess,
  }) async {
    setState(() {
      _isDownloadingPack = true;
      _packDownloadProgress = 0.0;
      _packError = null;
      _packMessage = null;
    });
    try {
      final status = await widget.knowledgePackService.downloadFromManifest(
        uri,
        onProgress: (p) {
          if (mounted) {
            setState(() => _packDownloadProgress = p);
          }
        },
      );
      if (!mounted) return;
      setState(() {
        _packStatus = status;
        _isDownloadingPack = false;
        _packDownloadProgress = null;
        _packError = null;
        _packMessage = 'Đã tải và cài đặt gói tri thức thành công.';
      });
      if (showSnackBarOnSuccess) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Đã tải và cài đặt gói tri thức thành công.'),
          ),
        );
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isDownloadingPack = false;
        _packDownloadProgress = null;
        _packError =
            'Không thể tải gói tri thức. Vui lòng kiểm tra kết nối mạng và thử lại.';
      });
    }
  }

  Future<void> _importLocalPack() async {
    String? path;
    if (widget.pickKnowledgePackFile != null) {
      path = await widget.pickKnowledgePackFile!();
    } else {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.any,
      );
      path = picked?.files.single.path;
    }
    if (path == null || path.isEmpty) return;

    setState(() {
      _isPackBusy = true;
      _packError = null;
      _packMessage = null;
    });
    try {
      final status = await widget.knowledgePackService.importLocalFile(path);
      if (!mounted) return;
      setState(() {
        _packStatus = status;
        _isPackBusy = false;
        _packError = null;
        _packMessage = 'Đã nhập gói tri thức từ máy thành công.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isPackBusy = false;
        _packError = 'Tệp gói tri thức không hợp lệ: $e';
      });
    }
  }

  Future<void> _deletePack() async {
    setState(() {
      _isPackBusy = true;
      _packError = null;
      _packMessage = null;
    });
    await widget.knowledgePackService.deletePack();
    final status = await widget.knowledgePackService.getStatus();
    if (!mounted) return;
    setState(() {
      _packStatus = status;
      _isPackBusy = false;
      _packError = null;
      _packMessage = 'Đã xóa gói tri thức.';
    });
  }

  Future<List<BibleBook>> _ensureBooksForSelectedVersion() async {
    if (_books.isNotEmpty) return _books;
    setState(() {
      _isFetchingBooks = true;
      _offlineError = null;
    });
    try {
      final fetched = await widget.httlvnClient.fetchBooks(
        versionCode: _selectedVersion,
      );
      if (fetched.isNotEmpty) {
        if (!mounted) return const [];
        await widget.readerDb.saveBooks(_selectedVersion, fetched);
      }
      await _refreshVersionStats();
      return fetched;
    } on DatabaseException {
      return const [];
    } catch (_) {
      if (mounted) {
        setState(() {
          _offlineError =
              'Không thể tải danh sách sách cho bản $_selectedVersion. Vui lòng kiểm tra kết nối mạng và thử lại.';
        });
      }
      return const [];
    } finally {
      if (mounted) {
        setState(() => _isFetchingBooks = false);
      }
    }
  }

  Future<void> _downloadSelectedBook() async {
    final books = await _ensureBooksForSelectedVersion();
    if (books.isEmpty) return;
    final book = books.firstWhere(
      (b) => b.slug == _selectedBookSlug,
      orElse: () => books.first,
    );
    await widget.offlineDownloadManager.downloadBook(_selectedVersion, book);
    await _refreshVersionStats();
  }

  Future<void> _downloadFullVersion() async {
    final books = await _ensureBooksForSelectedVersion();
    if (books.isEmpty) return;
    await widget.offlineDownloadManager.downloadVersion(_selectedVersion, books);
    await _refreshVersionStats();
  }

  Future<void> _deleteVersionCache() async {
    if (!mounted) return;
    try {
      await widget.readerDb.deleteVersionCache(_selectedVersion);
    } on DatabaseException {
      return;
    }
    await _refreshVersionStats();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Đã xóa dữ liệu offline của bản $_selectedVersion.'),
        ),
      );
    }
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Future<void> _checkAppUpdate() async {
    final service = widget.appUpdateService;
    if (service == null || _isCheckingAppUpdate) return;
    setState(() => _isCheckingAppUpdate = true);
    try {
      final info = await service.checkForUpdate();
      if (!mounted) return;
      setState(() => _isCheckingAppUpdate = false);
      if (info != null) {
        await showAppUpdateDialog(
          context,
          info: info,
          updateService: service,
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Bạn đang dùng phiên bản mới nhất.'),
          ),
        );
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _isCheckingAppUpdate = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Không thể kiểm tra cập nhật lúc này. Vui lòng thử lại sau.',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Offline & Cài đặt')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _buildKnowledgePackCard(context),
          const SizedBox(height: 16),
          _buildOfflineBibleCard(context),
          const SizedBox(height: 16),
          _buildDisplayAndAttributionCard(context),
          if (widget.appUpdateService != null) ...[
            const SizedBox(height: 16),
            _buildAppUpdateCard(context),
          ],
        ],
      ),
    );
  }

  Widget _buildKnowledgePackCard(BuildContext context) {
    final status = _packStatus;
    final installed = status?.isInstalled ?? false;
    final manifestUrl = _effectivePackManifestUrl;
    final isBusy = _isPackBusy || _isDownloadingPack;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Gói tri thức GraphRAG (bible_knowledge.db)',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
            ),
            const SizedBox(height: 8),
            Text(
              installed
                  ? 'Trạng thái: Đã cài đặt (${status!.bibleVersion ?? 'VI1934'}) • ${status.verseCount} câu • ${status.entityCount} thực thể • ${_formatBytes(status.sizeBytes)}'
                  : 'Trạng thái: Chưa cài đặt',
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              key: const Key('download_pack_button'),
              onPressed: (isBusy || manifestUrl == null)
                  ? null
                  : () => _downloadOnlinePack(manifestUrl),
              icon: const Icon(Icons.cloud_download_outlined),
              label: Text(
                installed
                    ? 'Cập nhật gói tri thức'
                    : 'Tải gói tri thức (Online)',
              ),
            ),
            if (_isDownloadingPack) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(value: _packDownloadProgress),
              const SizedBox(height: 4),
              Text(
                'Đang tải gói tri thức: ${((_packDownloadProgress ?? 0.0) * 100).clamp(0, 100).round()}%',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (_packError != null) ...[
              const SizedBox(height: 8),
              Text(
                _packError!,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 12,
                ),
              ),
            ],
            if (_packMessage != null) ...[
              const SizedBox(height: 8),
              Text(_packMessage!, style: Theme.of(context).textTheme.bodySmall),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _manifestUrlController,
              decoration: const InputDecoration(
                labelText: 'URL manifest.json',
                hintText: 'https://example.com/manifest.json',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: isBusy ? null : _downloadPackFromManifest,
                  icon: const Icon(Icons.link),
                  label: const Text('Tải gói tri thức'),
                ),
                OutlinedButton.icon(
                  onPressed: isBusy ? null : _importLocalPack,
                  icon: const Icon(Icons.folder_open_outlined),
                  label: const Text('Nhập file từ máy (.db / .db.gz)'),
                ),
                OutlinedButton.icon(
                  onPressed: (isBusy || !installed) ? null : _deletePack,
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Xóa gói'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOfflineBibleCard(BuildContext context) {
    final isDownloading = _downloadProgress.state == DownloadState.downloading;
    final canResume = _downloadProgress.state == DownloadState.paused ||
        _downloadProgress.state == DownloadState.error;
    final ratio = _downloadProgress.total > 0
        ? _downloadProgress.completed / _downloadProgress.total
        : 0.0;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Tải offline Kinh Thánh (kinhthanh.httlvn.org)',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                const Text('Bản dịch: '),
                const SizedBox(width: 8),
                Expanded(
                  child: DropdownButton<String>(
                    value: _selectedVersion,
                    isExpanded: true,
                    items: _versions
                        .map(
                          (v) => DropdownMenuItem<String>(
                            value: v.code,
                            child: Text(
                              '${v.code} - ${v.name}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (value) {
                      if (value != null && value != _selectedVersion) {
                        setState(() {
                          _selectedVersion = value;
                          _offlineError = null;
                        });
                        _refreshVersionStats();
                      }
                    },
                  ),
                ),
              ],
            ),
            Text('Số chương đã lưu offline: $_cachedChaptersCount'),
            if (_books.isNotEmpty) ...[
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                value: _selectedBookSlug,
                decoration: const InputDecoration(
                  labelText: 'Chọn sách để tải lẻ',
                  border: OutlineInputBorder(),
                ),
                items: _books
                    .map(
                      (b) => DropdownMenuItem<String>(
                        value: b.slug,
                        child: Text('${b.name} (${b.chapterCount} chương)'),
                      ),
                    )
                    .toList(),
                onChanged: (slug) => setState(() => _selectedBookSlug = slug),
              ),
            ],
            if (_downloadProgress.total > 0) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(value: ratio.clamp(0.0, 1.0)),
              const SizedBox(height: 4),
              Text(
                '${_downloadProgress.versionCode}: ${_downloadProgress.completed}/${_downloadProgress.total} chương'
                '${_downloadProgress.currentBookName != null ? ' • ${_downloadProgress.currentBookName}' : ''}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (_offlineError != null) ...[
              const SizedBox(height: 6),
              Text(
                _offlineError!,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 12,
                ),
              ),
            ],
            if (_downloadProgress.errorMessage != null &&
                _downloadProgress.state == DownloadState.error) ...[
              const SizedBox(height: 4),
              Text(
                _downloadProgress.errorMessage!,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 12,
                ),
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed:
                      (isDownloading || _isFetchingBooks) ? null : _downloadSelectedBook,
                  child: const Text('Tải 1 sách'),
                ),
                FilledButton(
                  onPressed:
                      (isDownloading || _isFetchingBooks) ? null : _downloadFullVersion,
                  child: const Text('Tải toàn bộ bản dịch'),
                ),
                if (isDownloading)
                  OutlinedButton(
                    onPressed: widget.offlineDownloadManager.pause,
                    child: const Text('Tạm dừng'),
                  ),
                if (canResume)
                  OutlinedButton(
                    onPressed: widget.offlineDownloadManager.resume,
                    child: const Text('Tiếp tục'),
                  ),
                OutlinedButton(
                  onPressed: isDownloading ? null : _deleteVersionCache,
                  child: const Text('Xóa cache bản dịch'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDisplayAndAttributionCard(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Hiển thị & Nguồn dữ liệu',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
            ),
            const SizedBox(height: 12),
            Text('Cỡ chữ đọc Kinh Thánh: ${widget.fontSize.round()}'),
            Slider(
              value: widget.fontSize.clamp(12.0, 30.0),
              min: 12.0,
              max: 30.0,
              divisions: 9,
              label: '${widget.fontSize.round()}',
              onChanged: widget.onFontSizeChanged,
            ),
            const SizedBox(height: 8),
            SegmentedButton<ThemeMode>(
              segments: const [
                ButtonSegment(value: ThemeMode.light, label: Text('Sáng')),
                ButtonSegment(value: ThemeMode.dark, label: Text('Tối')),
                ButtonSegment(value: ThemeMode.system, label: Text('Hệ thống')),
              ],
              selected: {widget.themeMode},
              onSelectionChanged: (modes) {
                if (modes.isNotEmpty) {
                  widget.onThemeModeChanged(modes.first);
                }
              },
            ),
            const SizedBox(height: 14),
            Text(
              'Nguồn dữ liệu Kinh Thánh: https://kinhthanh.httlvn.org/ (Hội Thánh Tin Lành Việt Nam)',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAppUpdateCard(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Cập nhật ứng dụng',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
            ),
            const SizedBox(height: 8),
            Text(
              'Kiểm tra phiên bản mới từ GitHub Releases.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              key: const Key('check_app_update_button'),
              onPressed: _isCheckingAppUpdate ? null : _checkAppUpdate,
              icon: _isCheckingAppUpdate
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.system_update_outlined),
              label: Text(
                _isCheckingAppUpdate
                    ? 'Đang kiểm tra...'
                    : 'Kiểm tra cập nhật',
              ),
            ),
          ],
        ),
      ),
    );
  }
}
