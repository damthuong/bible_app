import 'package:flutter/material.dart';
import 'package:mobile_app/data/reader_db.dart';
import 'package:mobile_app/models/bible_models.dart';
import 'package:mobile_app/services/api_key_service.dart';
import 'package:mobile_app/services/gemini_client.dart';
import 'package:mobile_app/services/graphrag_engine.dart';
import 'package:mobile_app/services/knowledge_pack_service.dart';

/// AI GraphRAG search screen with grounded citations, related entities,
/// and recent query history.
class AiSearchScreen extends StatefulWidget {
  const AiSearchScreen({
    super.key,
    this.apiKeyService,
    required this.geminiClient,
    required this.knowledgePackService,
    required this.graphRagEngine,
    required this.readerDb,
    required this.onJumpToCitation,
    required this.onOpenOfflineSettings,
    this.prefilledQuery,
    this.prefillNonce = 0,
    this.isActive = true,
  });

  final ApiKeyService? apiKeyService;
  final GeminiClient geminiClient;
  final KnowledgePackService knowledgePackService;
  final GraphRagEngine graphRagEngine;
  final ReaderDb readerDb;
  final ValueChanged<AiCitation> onJumpToCitation;
  final VoidCallback onOpenOfflineSettings;
  final String? prefilledQuery;
  final int prefillNonce;
  final bool isActive;

  @override
  State<AiSearchScreen> createState() => _AiSearchScreenState();
}

class _AiSearchScreenState extends State<AiSearchScreen> {
  final TextEditingController _queryController = TextEditingController();

  bool _isInitializing = true;
  bool _isSearching = false;
  KnowledgePackStatus? _packStatus;
  AiAnswer? _currentAnswer;
  List<AiAnswer> _history = const [];
  String? _searchError;

  @override
  void initState() {
    super.initState();
    if (widget.prefilledQuery != null && widget.prefilledQuery!.isNotEmpty) {
      _queryController.text = widget.prefilledQuery!;
    }
    _refreshState();
  }

  @override
  void didUpdateWidget(covariant AiSearchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.prefillNonce != oldWidget.prefillNonce &&
        widget.prefilledQuery != null &&
        widget.prefilledQuery!.isNotEmpty) {
      _queryController.text = widget.prefilledQuery!;
    }
    if (widget.isActive && !oldWidget.isActive) {
      _refreshState();
    }
  }

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  Future<void> _refreshState() async {
    final packStatus = await widget.knowledgePackService.getStatus();
    final history = await widget.readerDb.listAiHistory();
    if (!mounted) return;
    setState(() {
      _packStatus = packStatus;
      _history = history;
      _isInitializing = false;
    });
  }

  Future<void> _submitQuery() async {
    final query = _queryController.text.trim();
    if (query.isEmpty || _isSearching) return;

    setState(() {
      _isSearching = true;
      _searchError = null;
    });

    try {
      final packStatus = await widget.knowledgePackService.getStatus();
      final AiAnswer result;
      if (packStatus.isInstalled) {
        result = await widget.graphRagEngine.searchAndAnswer(
          dbPath: packStatus.dbPath,
          query: query,
          embedQuery: widget.geminiClient.embedQuery,
          answerWithContext: widget.geminiClient.answerWithContext,
        );
      } else {
        final fallback = await widget.geminiClient.answerWithContext(
          query,
          'Chưa cài đặt gói tri thức bible_knowledge.db. Đây là câu trả lời dự phòng chưa gắn ngữ cảnh GraphRAG đầy đủ.',
        );
        result = fallback.copyWith(
          answer:
              '${fallback.answer}\n\n(Lưu ý: Cần cài đặt gói tri thức bible_knowledge.db để hiển thị trích dẫn Kinh Thánh đã xác thực có thể bấm mở.)',
          citations: const [],
        );
      }

      await widget.readerDb.saveAiHistory(result);
      final history = await widget.readerDb.listAiHistory();
      if (!mounted) return;
      setState(() {
        _packStatus = packStatus;
        _currentAnswer = result;
        _history = history;
        _isSearching = false;
      });
    } on GeminiException catch (e) {
      if (!mounted) return;
      setState(() {
        _isSearching = false;
        _searchError = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSearching = false;
        _searchError = 'Không thể tra cứu lúc này. Vui lòng thử lại.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Hỏi AI Kinh Thánh'),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: 'Mở Cài đặt Offline',
            onPressed: widget.onOpenOfflineSettings,
          ),
        ],
      ),
      body: _isInitializing
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_packStatus?.isInstalled != true) ...[
                  _buildMissingPackBanner(context),
                  const SizedBox(height: 16),
                ],
                _buildQueryBox(context),
                if (_searchError != null) ...[
                  const SizedBox(height: 12),
                  _buildErrorBanner(context),
                ],
                if (_currentAnswer != null) ...[
                  const SizedBox(height: 16),
                  _buildAnswerSection(context, _currentAnswer!),
                ],
                if (_history.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  _buildHistorySection(context),
                ],
              ],
            ),
    );
  }

  Widget _buildMissingPackBanner(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Card(
      color: colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.info_outline, color: colorScheme.onSecondaryContainer),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Chưa có gói tri thức GraphRAG (bible_knowledge.db)',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: colorScheme.onSecondaryContainer,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Cần tải hoặc nhập file bible_knowledge.db để tra cứu GraphRAG đầy đủ kèm trích dẫn chính xác. Bạn vẫn có thể hỏi ở chế độ dự phòng.',
              style: TextStyle(
                fontSize: 13,
                color: colorScheme.onSecondaryContainer,
              ),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: widget.onOpenOfflineSettings,
              icon: const Icon(Icons.download_for_offline_outlined),
              label: const Text('Mở Cài đặt Offline'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQueryBox(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: TextField(
            key: const Key('ai_query_field'),
            controller: _queryController,
            minLines: 1,
            maxLines: 4,
            textInputAction: TextInputAction.send,
            onSubmitted: (_) => _submitQuery(),
            decoration: const InputDecoration(
              labelText: 'Đặt câu hỏi Kinh Thánh',
              hintText: 'Ví dụ: Đức tin theo thư Hê-bơ-rơ là gì?',
              border: OutlineInputBorder(),
            ),
          ),
        ),
        const SizedBox(width: 8),
        FilledButton(
          key: const Key('ai_submit_button'),
          onPressed: _isSearching ? null : _submitQuery,
          child: _isSearching
              ? const SizedBox(
                  height: 18,
                  width: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Hỏi'),
        ),
      ],
    );
  }

  Widget _buildErrorBanner(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Card(
      color: colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Text(
          _searchError!,
          style: TextStyle(color: colorScheme.onErrorContainer),
        ),
      ),
    );
  }

  Widget _buildAnswerSection(BuildContext context, AiAnswer answer) {
    final textTheme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  answer.query,
                  style: textTheme.labelLarge?.copyWith(
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
                const SizedBox(height: 8),
                SelectableText(
                  answer.answer,
                  style: textTheme.bodyLarge?.copyWith(height: 1.5),
                ),
              ],
            ),
          ),
        ),
        if (answer.citations.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            'Phân đoạn trích dẫn',
            style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          for (var i = 0; i < answer.citations.length; i++)
            _buildCitationCard(context, i, answer.citations[i]),
        ],
        if (answer.relatedEntities.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            'Chủ đề / Nhân vật liên quan',
            style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final entity in answer.relatedEntities)
                ActionChip(
                  label: Text(entity.name),
                  onPressed: () {
                    if (entity.description.isEmpty) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          '${entity.name} (${entity.type}): ${entity.description}',
                        ),
                      ),
                    );
                  },
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildCitationCard(
    BuildContext context,
    int index,
    AiCitation citation,
  ) {
    final label = citation.bookName ?? citation.bookSlug;
    final range = citation.verseStart == citation.verseEnd
        ? '${citation.chapter}:${citation.verseStart}'
        : '${citation.chapter}:${citation.verseStart}-${citation.verseEnd}';

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        key: Key('citation_card_$index'),
        borderRadius: BorderRadius.circular(12),
        onTap: () => widget.onJumpToCitation(citation),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '$label $range',
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                    ),
                  ),
                  const Icon(Icons.arrow_forward_ios, size: 14),
                ],
              ),
              if (citation.verseText != null &&
                  citation.verseText!.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  citation.verseText!,
                  style: const TextStyle(height: 1.4),
                ),
              ],
              if (citation.reason.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  citation.reason,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHistorySection(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Lịch sử hỏi gần đây',
          style: Theme.of(context)
              .textTheme
              .titleSmall
              ?.copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        for (final item in _history)
          Card(
            child: ListTile(
              leading: const Icon(Icons.history),
              title: Text(
                item.query,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                item.answer,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () {
                setState(() {
                  _currentAnswer = item;
                  _queryController.text = item.query;
                });
              },
            ),
          ),
      ],
    );
  }
}
