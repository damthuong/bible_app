# Flutter Bible Mobile App + On-Device GraphRAG Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build an Android-ready Flutter Bible app (`mobile_app/`) that reads all 18 versions from `kinhthanh.httlvn.org` (Book → Chapter → Verse) with offline SQLite caching, resumable bulk download, auto-saved reading position, and an on-device Hybrid GraphRAG AI assistant powered by `bible_knowledge.db` + user-provided Gemini API key (`gemini-3.1-flash-lite` & `gemini-embedding-001`).

**Architecture:** Clean layered Flutter app with 3 tabs (`Đọc`, `Hỏi AI`, `Offline & Cài đặt`), two local SQLite databases (`reader_cache.db` for read/offline chapters, bookmarks, and download queue; read-only `bible_knowledge.db` for GraphRAG), secure on-device API key storage, and a Dart `Isolate` executing hybrid Vector + Knowledge Graph + FTS5 + Cross-Reference RRF retrieval before calling `gemini-3.1-flash-lite`.

**Tech Stack:** Flutter/Dart (`D:\sdk\flutter`), `sqflite`, `http`, `html`, `flutter_secure_storage`, `shared_preferences`, `url_launcher`, `file_picker`, `path_provider`, `crypto`, `flutter_test`.

**Spec:** `docs/superpowers/specs/2026-12-31-bible-graphrag-app-design.md`

## Global Constraints

- Target platform v1: Android build & verification on Windows (`adb` + JDK 17 check via `flutter doctor`), keeping Dart code portable.
- Data source: `https://kinhthanh.httlvn.org/` (18 versions, 66 books, chapter URL `/doc-kinh-thanh/<book_slug>/<chapter>?v=<VERSION_CODE>`).
- Bulk offline download rate limit: max `2` concurrent requests + `400ms` delay, foreground-only with per-chapter SQLite checkpoint (pauses safely on background, resumes on reopen).
- AI models: `gemini-3.1-flash-lite` (structured JSON answer + references) and `gemini-embedding-001` (`output_dimensionality=768`, `task_type="RETRIEVAL_QUERY"`).
- BYOK API key flow: no Google Sign-In, no backend; 1-tap button opening `https://aistudio.google.com/apikey`, 3-step Vietnamese guide, paste & verify button, stored in `flutter_secure_storage`.
- Grounded citations: every AI reference must be validated against real book/chapter bounds and display real verse text from SQLite (never unverified hallucinated verse text).
- Local GraphRAG search latency target: < 1 second on mid-range Android (run vector scan + graph traversal in a Dart `Isolate`).
- Code discipline: keep implementation strictly minimal (YAGNI) and DRY — reuse shared Dart models, DB helpers, error mappers, and reusable UI widgets instead of duplicating logic across screens/services.

## Review Focus

1. **Corrupted or incompatible `bible_knowledge.db` (interrupted download, wrong SHA-256, or wrong `schema_version`)** — Knowledge Pack Manager must download to a `.tmp` file, verify SHA-256 (when manifest URL is used) and `meta.schema_version`, and only atomically swap into place; corrupted files are rejected with a clear Vietnamese error.
2. **Gemini API errors (invalid key HTTP 400/401/403, quota exceeded HTTP 429, no internet, or malformed JSON response)** — Gemini client must map each error to a clear Vietnamese message without crashing and allow retry or one-tap jump to API key settings.
3. **AI returns out-of-range chapter or verse numbers (hallucinated citation)** — Citation verifier must check `(book_slug, chapter, verse_start..verse_end)` against actual `books`/`verses` data and drop or clamp invalid references before rendering clickable cards.
4. **Offline reader opened with no internet and uncached chapter** — Reader must show a clean Vietnamese offline empty state with quick jump to cached chapters or Offline Manager, while already-cached chapters and last reading position always open offline with zero network calls.
5. **Switching Bible version while reading or jumping from AI citation** — If the target chapter is not yet cached in the user's active reading version and the device is offline, fall back gracefully to displaying the canonical `VI1934` text from `bible_knowledge.db` (with a subtle banner) rather than failing to jump.

---

## File Structure

- `mobile_app/pubspec.yaml` — Flutter dependencies and assets.
- `mobile_app/lib/models/bible_models.dart` — `BibleVersion`, `BibleBook`, `BibleVerse`, `ChapterData`, `ReadingPosition`, `Bookmark`, `AiCitation`, `AiAnswer`.
- `mobile_app/lib/data/httlvn_parser.dart` — Dart HTML parser for `kinhthanh.httlvn.org` versions, books, chapters, headings, and verses.
- `mobile_app/lib/data/httlvn_client.dart` — HTTP client for `kinhthanh.httlvn.org` with timeouts and UTF-8 decoding.
- `mobile_app/lib/data/reader_db.dart` — `reader_cache.db` SQLite store (cached chapters/verses, bookmarks, AI history, download progress checkpoints).
- `mobile_app/lib/services/reading_state_service.dart` — persists & restores `ReadingPosition(versionCode, bookSlug, chapter, anchorVerse)`, font size, and theme mode.
- `mobile_app/lib/services/offline_download_manager.dart` — foreground rate-limited (2 concurrent, 400ms delay) pausable/resumable book & version downloader.
- `mobile_app/lib/services/api_key_service.dart` — `flutter_secure_storage` wrapper + `aistudio.google.com/apikey` launcher + live key verification.
- `mobile_app/lib/services/gemini_client.dart` — REST client for `gemini-embedding-001` and `gemini-3.1-flash-lite` (structured JSON) with Vietnamese error mapping.
- `mobile_app/lib/services/knowledge_pack_service.dart` — downloads/decompresses `.db.gz` or imports local `.db`/`.db.gz` via `file_picker`, verifies SHA-256 & `meta.schema_version`.
- `mobile_app/lib/services/graphrag_engine.dart` — Hybrid GraphRAG retrieval in Dart `Isolate` (int8 cosine scan on `passage_embeddings` & `entity_embeddings`, 1-hop `relations` expansion, `verses_fts` accented/unaccented search, `cross_references` boost, RRF fusion) + citation grounder.
- `mobile_app/lib/ui/home_shell.dart` — 3-tab navigation shell (`Đọc`, `Hỏi AI`, `Offline & Cài đặt`) + cross-tab jump-to-verse coordinator.
- `mobile_app/lib/ui/reader/reader_screen.dart` & `book_chapter_verse_picker.dart` — Bible reader UI with version picker, 3-step Book→Chapter→Verse picker, highlight & auto-scroll, swipe/prev-next chapter, verse actions.
- `mobile_app/lib/ui/ai/ai_search_screen.dart` — API key onboarding card, knowledge pack banner, question input, grounded answer + clickable verse cards + related entities + history.
- `mobile_app/lib/ui/settings/offline_settings_screen.dart` — Offline books/versions downloader, knowledge pack manager, API key settings, display settings & `kinhthanh.httlvn.org` attribution.
- `mobile_app/test/` — unit & widget tests for every service and core UI flow.

---

### Task 1: Flutter Project Init & Android Toolchain Check

**Files:**
- Create: `mobile_app/` (via `flutter create`)
- Modify: `mobile_app/pubspec.yaml`
- Create: `mobile_app/lib/models/bible_models.dart`
- Test: `mobile_app/test/models_test.dart`

**Interfaces:**
- Produces: immutable Dart model classes (`BibleVersion`, `BibleBook`, `BibleVerse`, `ChapterData`, `ReadingPosition`, `Bookmark`, `AiCitation`, `AiAnswer`) with `toJson`/`fromJson`.

- [ ] **Step 1: Verify Flutter & Android JDK environment**

Run: `flutter doctor -v`
Check if Java is JDK 17 (if JDK 8 is picked up, locate Android Studio's JBR 17 and configure `flutter config --jdk-dir "<path>"` or document `JAVA_HOME` for Android builds).

- [ ] **Step 2: Scaffold Flutter app and add dependencies**

Run: `flutter create --org org.bibleapp --platforms android,ios mobile_app`
Update `mobile_app/pubspec.yaml` to add `sqflite`, `sqflite_common_ffi` (dev/test), `path`, `path_provider`, `http`, `html`, `flutter_secure_storage`, `shared_preferences`, `url_launcher`, `file_picker`, `crypto`.

- [ ] **Step 3: Write failing model serialization test in `mobile_app/test/models_test.dart`**

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/models/bible_models.dart';

void main() {
  test('ReadingPosition round-trips JSON cleanly', () {
    const pos = ReadingPosition(
      versionCode: 'VI1934',
      bookSlug: 'gi',
      chapter: 3,
      anchorVerse: 16,
    );
    expect(ReadingPosition.fromJson(pos.toJson()), equals(pos));
  });
}
```

- [ ] **Step 4: Run test to verify it fails, then implement `bible_models.dart`**

Run: `flutter test test/models_test.dart` (from `mobile_app/`) → FAIL.
Implement `mobile_app/lib/models/bible_models.dart`.
Run: `flutter test test/models_test.dart` → PASS.

- [ ] **Step 5: Commit**

```bash
git add mobile_app
git commit -m "feat(mobile): scaffold Flutter app and core Bible/AI data models"
```

---

### Task 2: `kinhthanh.httlvn.org` HTML Parser, HTTP Client & Offline SQLite Cache

**Files:**
- Create: `mobile_app/lib/data/httlvn_parser.dart`
- Create: `mobile_app/lib/data/httlvn_client.dart`
- Create: `mobile_app/lib/data/reader_db.dart`
- Test: `mobile_app/test/httlvn_parser_and_cache_test.dart`

**Interfaces:**
- Consumes: `BibleVersion`, `BibleBook`, `BibleVerse`, `ChapterData`, `Bookmark` from Task 1
- Produces:
  - `HttlvnParser.parseVersions(String html) -> List<BibleVersion>`
  - `HttlvnParser.parseBooks(String html, String versionCode) -> List<BibleBook>`
  - `HttlvnParser.parseChapter(String html, String versionCode, String bookSlug, int chapter) -> ChapterData`
  - `ReaderDb` with `getChapter(version, bookSlug, chapter)`, `saveChapter(ChapterData)`, `listCachedChapters(version)`, `deleteVersionCache(version)`, `toggleBookmark(...)`, `saveAiHistory(...)`

- [ ] **Step 1: Write failing tests in `mobile_app/test/httlvn_parser_and_cache_test.dart`**

Test:
1. `HttlvnParser.parseChapter` parses `<span class="verse sa_1_1">`, strips `<sup>` and `<a>⚓</a>`, preserves `<h3>` headings.
2. `ReaderDb` (using `sqflite_common_ffi` in-memory) saves and retrieves a chapter offline, returns `null` for uncached chapter, and toggles bookmarks.

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/httlvn_parser_and_cache_test.dart`
Expected: FAIL.

- [ ] **Step 3: Implement `httlvn_parser.dart`, `httlvn_client.dart`, and `reader_db.dart`**

Ensure `HttlvnClient` sets a polite User-Agent, 15s timeout, and UTF-8 decoding. In `ReaderDb`, create `cached_chapters`, `cached_verses`, `bookmarks`, `ai_history`, and `download_jobs` tables.

- [ ] **Step 4: Run test to verify it passes**

Run: `flutter test test/httlvn_parser_and_cache_test.dart`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add mobile_app/lib/data mobile_app/test/httlvn_parser_and_cache_test.dart
git commit -m "feat(mobile): add kinhthanh.httlvn.org parser, HTTP client, and SQLite reader cache"
```

---

### Task 3: Reading Position Persistence & Resumable Offline Download Manager

**Files:**
- Create: `mobile_app/lib/services/reading_state_service.dart`
- Create: `mobile_app/lib/services/offline_download_manager.dart`
- Test: `mobile_app/test/offline_and_reading_state_test.dart`

**Interfaces:**
- Consumes: `HttlvnClient`, `ReaderDb`, `ReadingPosition`
- Produces:
  - `ReadingStateService` (`loadPosition() -> Future<ReadingPosition>`, `savePosition(ReadingPosition)`, `loadFontSize()`, `saveFontSize(double)`, `loadThemeMode()`, `saveThemeMode(ThemeMode)`)
  - `OfflineDownloadManager` (`downloadBook(version, book)`, `downloadVersion(version, books)`, `pause()`, `resume()`, `Stream<DownloadProgress> get progressStream`)

- [ ] **Step 1: Write failing tests in `mobile_app/test/offline_and_reading_state_test.dart`**

Test:
1. `ReadingStateService` persists `ReadingPosition(VI1934, 'gi', 3, 16)` and restores it on simulated app restart; defaults to `(VI1934, 'sa', 1, 1)` on first launch.
2. `OfflineDownloadManager` respects `maxConcurrent = 2`, skips chapters already in `ReaderDb`, pauses cleanly when `pause()` is called, and resumes from the next uncached chapter without re-downloading completed ones.

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/offline_and_reading_state_test.dart`
Expected: FAIL.

- [ ] **Step 3: Implement `reading_state_service.dart` and `offline_download_manager.dart`**

Enforce `maxConcurrent = 2` and `delay = Duration(milliseconds: 400)` (configurable via constructor for fast unit tests). Persist each downloaded chapter immediately to `ReaderDb` before advancing the queue.

- [ ] **Step 4: Run test to verify it passes**

Run: `flutter test test/offline_and_reading_state_test.dart`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add mobile_app/lib/services/reading_state_service.dart mobile_app/lib/services/offline_download_manager.dart mobile_app/test/offline_and_reading_state_test.dart
git commit -m "feat(mobile): add reading position persistence and resumable rate-limited offline downloader"
```

---

### Task 4: BYOK Gemini API Key Service & Gemini REST Client

**Files:**
- Create: `mobile_app/lib/services/api_key_service.dart`
- Create: `mobile_app/lib/services/gemini_client.dart`
- Test: `mobile_app/test/gemini_client_test.dart`

**Interfaces:**
- Consumes: `AiCitation`, `AiAnswer`
- Produces:
  - `ApiKeyService` (`saveKey(String)`, `readKey() -> Future<String?>`, `deleteKey()`, `openAiStudioKeyPage() -> Future<bool>` opening `https://aistudio.google.com/apikey`)
  - `GeminiException(GeminiErrorCode code, String vietnameseMessage)`
  - `GeminiClient` (`embedQuery(String query, String apiKey) -> Future<List<double>>` calling `gemini-embedding-001` with `outputDimensionality: 768`, `taskType: "RETRIEVAL_QUERY"`; `answerWithContext(String query, String contextBlock, String apiKey) -> Future<AiAnswer>` calling `gemini-3.1-flash-lite` with `responseMimeType: "application/json"`; `verifyApiKey(String apiKey) -> Future<bool>`)

- [ ] **Step 1: Write failing tests in `mobile_app/test/gemini_client_test.dart`**

Test with mocked `http.Client`:
1. `embedQuery` sends exact `gemini-embedding-001` payload (`outputDimensionality: 768`, `taskType: "RETRIEVAL_QUERY"`) and returns 768 doubles.
2. `answerWithContext` parses structured JSON `{answer, references: [{book_slug, chapter, verse_start, verse_end, reason}]}` from `gemini-3.1-flash-lite`.
3. HTTP 400/401/403 maps to Vietnamese invalid-key error; HTTP 429 maps to Vietnamese quota-exceeded error; SocketException maps to Vietnamese no-internet error; malformed JSON throws `GeminiException(GeminiErrorCode.parseError, ...)`.

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/gemini_client_test.dart`
Expected: FAIL.

- [ ] **Step 3: Implement `api_key_service.dart` and `gemini_client.dart`**

Store key only in `FlutterSecureStorage`. Keep all user-facing error messages concise, polite Vietnamese.

- [ ] **Step 4: Run test to verify it passes**

Run: `flutter test test/gemini_client_test.dart`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add mobile_app/lib/services/api_key_service.dart mobile_app/lib/services/gemini_client.dart mobile_app/test/gemini_client_test.dart
git commit -m "feat(mobile): add BYOK Gemini API key storage and Gemini 3.1 Flash-Lite / Embedding client"
```

---

### Task 5: Knowledge Pack Manager & On-Device Hybrid GraphRAG Engine

**Files:**
- Create: `mobile_app/lib/services/knowledge_pack_service.dart`
- Create: `mobile_app/lib/services/graphrag_engine.dart`
- Test: `mobile_app/test/graphrag_engine_test.dart`

**Interfaces:**
- Consumes: `bible_knowledge.db` contract (from Spec Section 6), `GeminiClient`, `AiCitation`, `AiAnswer`
- Produces:
  - `KnowledgePackService` (`getStatus() -> Future<KnowledgePackStatus>`, `downloadFromManifest(Uri manifestUrl, onProgress)`, `importLocalFile(String path)`, `deletePack()`)
  - `GraphRagEngine` (`searchAndAnswer(String query, String apiKey) -> Future<AiAnswer>`, `retrieveLocalContext(String dbPath, String query, List<double> queryVec) -> Future<RetrievedContext>`)

- [ ] **Step 1: Write failing tests in `mobile_app/test/graphrag_engine_test.dart`**

Build a tiny in-memory/temp SQLite fixture matching the exact `bible_knowledge.db` schema (3 passages, 2 entities linked by 1 relation, 1 cross-reference, 768-byte `int8` vectors, `verses_fts`):
1. `KnowledgePackService.importLocalFile` rejects a corrupted file or wrong `schema_version` without overwriting an existing valid DB.
2. `retrieveLocalContext` combines Vector passage similarity + Entity vector/alias 1-hop graph expansion + unaccented FTS5 + cross-references via RRF (`1 / (60 + rank)`), returning top passages and related entities.
3. Citation grounder drops an AI-hallucinated reference (`book_slug: 'sa', chapter: 999, verse_start: 1`) and attaches real verse text from SQLite to valid references.

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/graphrag_engine_test.dart`
Expected: FAIL.

- [ ] **Step 3: Implement `knowledge_pack_service.dart` and `graphrag_engine.dart`**

In `KnowledgePackService`, stream download/gunzip to `<appDir>/bible_knowledge.db.tmp`, verify SHA-256 & `meta.schema_version == '1'`, then atomic rename to `bible_knowledge.db`. In `GraphRagEngine`, execute the `int8` dot-product scan (`Int8List` in `Isolate.run`) over `passage_embeddings` and `entity_embeddings`, combine with `verses_fts` + 1-hop `relations` + `cross_references` via RRF, build the grounded Vietnamese prompt for `gemini-3.1-flash-lite`, and verify every returned citation against `books`/`verses`.

- [ ] **Step 4: Run test to verify it passes**

Run: `flutter test test/graphrag_engine_test.dart`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add mobile_app/lib/services/knowledge_pack_service.dart mobile_app/lib/services/graphrag_engine.dart mobile_app/test/graphrag_engine_test.dart
git commit -m "feat(mobile): add verified knowledge pack manager and on-device Hybrid GraphRAG engine"
```

---

### Task 6: Bible Reader UI (Version, Book → Chapter → Verse Picker, Highlight, Auto-Resume)

**Files:**
- Create: `mobile_app/lib/ui/reader/book_chapter_verse_picker.dart`
- Create: `mobile_app/lib/ui/reader/reader_screen.dart`
- Test: `mobile_app/test/reader_screen_test.dart`

**Interfaces:**
- Consumes: `HttlvnClient`, `ReaderDb`, `ReadingStateService`, `KnowledgePackService` (fallback `VI1934` text when offline)
- Produces:
  - `ReaderScreen` widget + `ReaderController` (`jumpTo(ReadingPosition pos, {bool highlightVerse = true})`)

- [ ] **Step 1: Write failing widget tests in `mobile_app/test/reader_screen_test.dart`**

Test:
1. Opening `ReaderScreen` loads the saved `ReadingPosition` from `ReadingStateService` and displays cached verses offline without network.
2. When offline on an uncached chapter in another version (e.g., `BD2011`), falls back to `VI1934` from `bible_knowledge.db` with an info banner (or shows clean Vietnamese offline empty state if no pack exists).
3. Picking Book → Chapter → Verse calls `jumpTo`, highlights the selected verse, and persists the new `ReadingPosition`.

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/reader_screen_test.dart`
Expected: FAIL.

- [ ] **Step 3: Implement `book_chapter_verse_picker.dart` and `reader_screen.dart`**

Build a 3-step bottom sheet/modal (Sách Cựu/Tân Ước → lưới số Đoạn → lưới số Câu), version dropdown (18 versions), verse tap action sheet (Sao chép / Đánh dấu / Hỏi AI về câu này), font size & Light/Dark toggle, and prev/next chapter navigation.

- [ ] **Step 4: Run test to verify it passes**

Run: `flutter test test/reader_screen_test.dart`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add mobile_app/lib/ui/reader mobile_app/test/reader_screen_test.dart
git commit -m "feat(mobile): build Bible reader UI with version/book/chapter/verse picker and auto-resume"
```

---

### Task 7: AI GraphRAG Screen, Offline/Settings Screen & App Shell Wiring

**Files:**
- Create: `mobile_app/lib/ui/ai/ai_search_screen.dart`
- Create: `mobile_app/lib/ui/settings/offline_settings_screen.dart`
- Create: `mobile_app/lib/ui/home_shell.dart`
- Modify: `mobile_app/lib/main.dart`
- Test: `mobile_app/test/ai_and_shell_navigation_test.dart`

**Interfaces:**
- Consumes: `ReaderScreen`/`ReaderController`, `GraphRagEngine`, `ApiKeyService`, `KnowledgePackService`, `OfflineDownloadManager`, `ReadingStateService`
- Produces: complete runnable Flutter app wired in `main.dart` with 3-tab `HomeShell`

- [ ] **Step 1: Write failing widget tests in `mobile_app/test/ai_and_shell_navigation_test.dart`**

Test:
1. When no API key is saved, `AiSearchScreen` displays the 3-step Vietnamese guide and `"Lấy Gemini API Key miễn phí"` button.
2. Submitting a query renders the AI answer + clickable grounded verse cards; tapping a verse card switches `HomeShell` to Tab 0 (`Đọc`) and calls `ReaderController.jumpTo` with that exact `(bookSlug, chapter, verseStart)`.
3. `OfflineSettingsScreen` displays `kinhthanh.httlvn.org` source attribution, offline book download controls, and Knowledge Pack import/download controls.

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/ai_and_shell_navigation_test.dart`
Expected: FAIL.

- [ ] **Step 3: Implement `ai_search_screen.dart`, `offline_settings_screen.dart`, `home_shell.dart`, and wire `main.dart`**

Connect all services cleanly in `main.dart` (theme reactive to `ReadingStateService`). Add paste-from-clipboard + verify button on the API key card, local `.db`/`.db.gz` file picker on Offline Settings, and `"Hỏi AI về câu này"` deep-link from Reader to AI tab.

- [ ] **Step 4: Run full Flutter test suite & Android debug APK build check**

Run: `flutter test`
Expected: All tests PASS.
Run: `flutter build apk --debug`
Expected: `Built build\app\outputs\flutter-apk\app-debug.apk`.

- [ ] **Step 5: Commit**

```bash
git add mobile_app/lib mobile_app/test/ai_and_shell_navigation_test.dart
git commit -m "feat(mobile): wire AI GraphRAG screen, Offline/Settings screen, and 3-tab HomeShell"
```
