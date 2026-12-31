import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mobile_app/main.dart';
import 'package:mobile_app/ui/ai/ai_search_screen.dart';
import 'package:mobile_app/ui/home_shell.dart';
import 'package:mobile_app/ui/reader/reader_screen.dart';
import 'package:mobile_app/ui/settings/offline_settings_screen.dart';

/// Polls by pumping frames at [step] intervals until [finder] matches at least
/// one widget or [timeout] expires.
Future<void> _pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 25),
  Duration step = const Duration(milliseconds: 500),
  String? description,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(step);
    if (finder.evaluate().isNotEmpty) {
      return;
    }
  }
  await tester.pump(step);
  expect(
    finder,
    findsWidgets,
    reason: description ??
        'Timed out after ${timeout.inSeconds}s waiting for $finder',
  );
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('Bible App real on-device E2E', () {
    testWidgets('Reader loads real Vietnamese Bible chapter verses on Doc tab',
        (tester) async {
      await tester.pumpWidget(const BibleApp());

      await _pumpUntilFound(
        tester,
        find.byType(HomeShell),
        timeout: const Duration(seconds: 15),
        description: 'HomeShell did not finish initializing',
      );

      expect(find.text('Đọc'), findsOneWidget);

      await _pumpUntilFound(
        tester,
        find.descendant(
          of: find.byType(ReaderScreen),
          matching: find.byKey(const ValueKey('verse_container_1')),
        ),
        timeout: const Duration(seconds: 25),
        description: 'ReaderScreen did not load and render verse 1',
      );

      expect(find.text('Thử lại'), findsNothing);
    });

    testWidgets(
        'AI Search uses Cloudflare Proxy -> Gemini without BYOK onboarding',
        (tester) async {
      await tester.pumpWidget(const BibleApp());

      await _pumpUntilFound(
        tester,
        find.byType(HomeShell),
        timeout: const Duration(seconds: 15),
        description: 'HomeShell did not finish initializing',
      );

      await tester.tap(find.text('Hỏi AI'));
      await _pumpUntilFound(
        tester,
        find.byKey(const Key('ai_query_field')),
        timeout: const Duration(seconds: 10),
        description: 'AI Search query field did not appear',
      );

      // Zero BYOK onboarding when proxy is active.
      expect(find.text('Lấy Gemini API Key miễn phí'), findsNothing);

      final queryField = find.byKey(const Key('ai_query_field'));
      await tester.enterText(
        queryField,
        'Ban đầu Đức Chúa Trời dựng nên gì?',
      );
      await tester.pump(const Duration(milliseconds: 300));

      final submitButton = find.byKey(const Key('ai_submit_button'));
      expect(submitButton, findsOneWidget);
      await tester.tap(submitButton);

      final answerFinder = find.descendant(
        of: find.byType(AiSearchScreen),
        matching: find.byType(SelectableText),
      );

      await _pumpUntilFound(
        tester,
        answerFinder,
        timeout: const Duration(seconds: 45),
        description:
            'Timed out waiting for real AI answer to render on AiSearchScreen',
      );

      // Ensure loading indicator on submit button has finished.
      expect(
        find.descendant(
          of: submitButton,
          matching: find.byType(CircularProgressIndicator),
        ),
        findsNothing,
      );

      // Verify non-empty Vietnamese answer text.
      final answerWidget = tester.widget<SelectableText>(answerFinder.first);
      expect(answerWidget.data?.trim(), isNotEmpty);

      // Verify no error banner Card (errorContainer) is rendered.
      final aiContext = tester.element(find.byType(AiSearchScreen));
      final errorColor = Theme.of(aiContext).colorScheme.errorContainer;
      final errorCards = find.descendant(
        of: find.byType(AiSearchScreen),
        matching: find.byWidgetPredicate(
          (widget) => widget is Card && widget.color == errorColor,
        ),
      );
      expect(errorCards, findsNothing);
    });

    testWidgets('Offline & Settings tab renders cleanly', (tester) async {
      await tester.pumpWidget(const BibleApp());

      await _pumpUntilFound(
        tester,
        find.byType(HomeShell),
        timeout: const Duration(seconds: 15),
        description: 'HomeShell did not finish initializing',
      );

      await tester.tap(find.text('Offline & Cài đặt'));

      await _pumpUntilFound(
        tester,
        find.descendant(
          of: find.byType(OfflineSettingsScreen),
          matching: find.text('Gói tri thức GraphRAG (bible_knowledge.db)'),
        ),
        timeout: const Duration(seconds: 10),
        description: 'OfflineSettingsScreen did not render',
      );

      expect(
        find.descendant(
          of: find.byType(OfflineSettingsScreen),
          matching: find.text('Offline & Cài đặt'),
        ),
        findsOneWidget,
      );
      expect(
        find.text('Tải offline Kinh Thánh (kinhthanh.httlvn.org)'),
        findsOneWidget,
      );
    });
  });
}
