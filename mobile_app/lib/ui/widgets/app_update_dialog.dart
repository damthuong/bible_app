import 'package:flutter/material.dart';
import 'package:mobile_app/services/app_update_service.dart';

/// Displays an update prompt dialog allowing the user to download and install
/// the newer APK release or defer the update.
Future<void> showAppUpdateDialog(
  BuildContext context, {
  required AppUpdateInfo info,
  required AppUpdateService updateService,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _AppUpdateDialog(
      info: info,
      updateService: updateService,
    ),
  );
}

class _AppUpdateDialog extends StatefulWidget {
  const _AppUpdateDialog({
    required this.info,
    required this.updateService,
  });

  final AppUpdateInfo info;
  final AppUpdateService updateService;

  @override
  State<_AppUpdateDialog> createState() => _AppUpdateDialogState();
}

class _AppUpdateDialogState extends State<_AppUpdateDialog> {
  bool _isDownloading = false;
  double _progress = 0.0;
  String? _errorMessage;

  Future<void> _startUpdate() async {
    setState(() {
      _isDownloading = true;
      _progress = 0.0;
      _errorMessage = null;
    });
    try {
      final file = await widget.updateService.downloadApk(
        widget.info,
        onProgress: (p) {
          if (!mounted) return;
          setState(() {
            _progress = p.clamp(0.0, 1.0);
          });
        },
      );
      final installed = await widget.updateService.installApk(file.path);
      if (!mounted) return;
      if (!installed) {
        setState(() {
          _isDownloading = false;
          _errorMessage =
              'Không thể mở trình cài đặt bản cập nhật. Vui lòng thử lại sau.';
        });
        return;
      }
      Navigator.of(context).pop();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isDownloading = false;
        _errorMessage =
            'Không thể tải bản cập nhật. Vui lòng kiểm tra kết nối mạng và thử lại.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final notes = widget.info.releaseNotes.trim();
    final percent = (_progress * 100).clamp(0, 100).round();

    return PopScope(
      canPop: !_isDownloading,
      child: AlertDialog(
        title: Text('Có phiên bản mới (${widget.info.tagName})'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 360),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Phiên bản hiện tại: ${widget.info.currentVersion}'),
                if (notes.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    notes,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ],
                if (_isDownloading) ...[
                  const SizedBox(height: 16),
                  LinearProgressIndicator(value: _progress),
                  const SizedBox(height: 8),
                  Text(
                    'Đang tải bản cập nhật... $percent%',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                if (_errorMessage != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _errorMessage!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                      fontSize: 13,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _isDownloading ? null : () => Navigator.of(context).pop(),
            child: const Text('Để sau'),
          ),
          FilledButton(
            key: const Key('confirm_update_button'),
            onPressed: _isDownloading ? null : _startUpdate,
            child: const Text('Cập nhật ngay'),
          ),
        ],
      ),
    );
  }
}
