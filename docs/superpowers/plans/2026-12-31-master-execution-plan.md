# Kế Hoạch Tổng Thể Triển Khai Ứng Dụng Kinh Thánh Mobile + GraphRAG

**Ngày:** 2026-12-31  
**Trạng thái:** Chờ bạn duyệt trước khi bắt đầu code  
**Tài liệu thiết kế gốc:** `docs/superpowers/specs/2026-12-31-bible-graphrag-app-design.md`  
**Kế hoạch chi tiết từng phân hệ:**
- Phân hệ 1 (Python GraphRAG Builder): `docs/superpowers/plans/2026-12-31-knowledge-builder.md`
- Phân hệ 2 (Flutter Mobile App): `docs/superpowers/plans/2026-12-31-flutter-mobile-app.md`

---

## 1. Quy Tắc Điều Phối Subagent (Model & Chống Làm Trùng)

### 1.1. Phân vai theo Model & Mức Thinking
| Vai trò / Loại task | Model & Mức Thinking bắt buộc | Trách nhiệm |
|---|---|---|
| **Coordinator & Planner** | **Gemini Neon (Medium)** | Lập kế hoạch, chia làn chạy song song, cấp phát task, cập nhật bảng khóa việc, kiểm tra git/build |
| **Task Reviewer** *(review từng task)* | **Gemini Neon (Medium)** | Review độc lập từng task (Spec ✅ + chất lượng code + bằng chứng test) |
| **Gate Reviewer** *(Gate 1 & Gate 2)* | **Gemini Neon (High)** | Review toàn phân hệ/toàn nhánh, soi hợp đồng SQLite Python ↔ Flutter và edge cases |
| **Coder — Task vừa/rõ spec** *(P1-T1, T3, T6; P2-T1, T2, T3, T4)* | **Gemini Hydrogen (Medium)** | Viết code + test TDD đúng phạm vi task được giao |
| **Coder — Task phức tạp/thuật toán** *(P1-T2, T4, T5, T7; P2-T5, T6, T7)* | **Gemini Hydrogen (High)** | Xử lý parse HTML/tiếng Việt, KG extraction, GraphRAG Isolate RRF và UI nhiều luồng |
| **Sửa lỗi sau review (Fix-loop)** | **Dùng lại chính subagent Hydrogen cũ (`send_message`)** | Giữ nguyên ngữ cảnh file vừa viết để sửa nhanh không phải đọc lại từ đầu. **Cấm tự nâng lên model/thinking cao hơn để tránh tốn token vô nghĩa: nếu qua tối đa 2–3 vòng sửa mà vẫn kẹt → DỪNG LẠI, rà soát lại từ đầu và hỏi bạn.** |

### 1.2. Giao thức khóa việc (Task Claim & Lock Protocol)
Để **tuyệt đối không có 2 subagent nào làm trùng việc hoặc ghi đè file của nhau**:

1. **Một nguồn sự thật duy nhất (Single Source of Truth):** Mọi task đều nằm trong **Bảng Trạng Thái (Mục 3)** bên dưới và file tiến độ nội bộ `.superpowers/sdd/progress.md`.
2. **4 trạng thái rõ ràng:**
   - `[ ] FREE` — Chưa ai nhận.
   - `[~] CLAIMED (<tên-agent>, files: ...)` — Đã có 1 Hydrogen nhận làm. Mọi subagent khác **cấm đụng vào task và danh sách file đã khóa**.
   - `[R] IN_REVIEW (<tên-reviewer>)` — Hydrogen đã hoàn thành + chạy test pass, đang chờ **Gemini Neon** review.
   - `[x] DONE (<commit-sha>)` — Đã qua review của Neon (Spec ✅ & Quality Approved), khóa hoàn thành.
3. **Phân tách file tuyệt đối khi chạy song song:**
   - Chỉ chạy song song nhiều **Gemini Hydrogen** trong cùng 1 Wave khi tập file `Create/Modify` của các task **giao nhau bằng rỗng (0 file chung)**.
   - Khi chạy song song nhiều Hydrogen, các Hydrogen **chỉ sửa đúng file của mình và chạy test cục bộ**; sau khi từng Hydrogen báo `DONE`, Coordinator (Neon) mới thực hiện `git add` riêng từng nhóm file và `git commit` tuần tự để tránh xung đột `.git/index.lock`.
4. **Cấm subagent tự sinh subagent con:** Mỗi Hydrogen chỉ làm đúng task của mình, không tự gọi thêm subagent hay tự review thay Neon.

### 1.3. Nguyên tắc viết code bắt buộc (truyền cho mọi Hydrogen & Neon Reviewer)
- **Tối giản tối đa (Minimal & YAGNI):** Chỉ viết đúng thứ thiết kế yêu cầu, hàm ngắn gọn, không thêm tính năng thừa hay lớp trừu tượng rườm rà.
- **Tái sử dụng & kế thừa, cấm trùng lặp (DRY):** Luôn tái sử dụng model, helper, widget, hàm chuẩn hóa tiếng Việt/SQLite/retry đã có ở các task trước; mọi logic lặp lại phải tách thành hàm/lớp dùng chung thay vì copy-paste.
- **Neon Reviewer kiểm tra bắt buộc:** Phát hiện code thừa hoặc code trùng lặp đều tính là lỗi `Important` cần gọn lại trước khi duyệt.

---

## 2. Sơ Đồ Phụ Thuộc & Các Làn Chạy Song Song (Waves)

```
Phase 0 (Neon): Init Git repo + nhánh feat/bible-graphrag + kiểm tra Python & Flutter/JDK 17
   │
   ▼
================ PHÂN HỆ 1: knowledge_builder (Python) ================
Wave 1.1 [1 Hydrogen] : P1-T1 (Scaffold, Models, Vietnamese text_utils)
   │
   ▼
Wave 1.2 [2 Hydrogen] : P1-T2 (Parser + Crawler 5s/req + Chunker)  ||  P1-T3 (Shared SQLite Schema + FTS5)
   │
   ▼
Wave 1.3 [2 Hydrogen] : P1-T4 (Chapter KG Extractor - 3.1 Flash)   ||  P1-T6 (Batch Embedder - embedding-001 int8)
   │
   ▼
Wave 1.4 [1 Hydrogen] : P1-T5 (Entity & Relation Merger)
   │
   ▼
Wave 1.5 [1 Hydrogen] : P1-T7 (SQLite Packer, .gz, manifest SHA-256, CLI bible-kg, test 2 sách mẫu)
   │
   ▼
Gate 1   [Gemini Neon]: Review toàn Phân hệ 1 + kiểm chứng bible_knowledge_sample.db
   │
   ▼
================ PHÂN HỆ 2: mobile_app (Flutter) ======================
Wave 2.1 [1 Hydrogen] : P2-T1 (Flutter create, pubspec.yaml, core Dart models)
   │
   ▼
Wave 2.2 [3 Hydrogen] : P2-T2 (httlvn Parser/Client + reader_cache.db)
                     || P2-T4 (BYOK ApiKeyService + GeminiClient)
                     || P2-T5 (KnowledgePackService + GraphRagEngine Isolate)
   │
   ▼
Wave 2.3 [1 Hydrogen] : P2-T3 (ReadingStateService + OfflineDownloadManager)
   │
   ▼
Wave 2.4 [1 Hydrogen] : P2-T6 (ReaderScreen + Book→Chapter→Verse Picker + Auto-resume)
   │
   ▼
Wave 2.5 [1 Hydrogen] : P2-T7 (AiSearchScreen + OfflineSettingsScreen + HomeShell + APK build)
   │
   ▼
Gate 2   [Gemini Neon]: Review toàn nhánh + kiểm thử end-to-end Android APK
   │
   ▼
================ PHÂN HỆ 3: Build Dữ Liệu Thật (66 Sách) ==============
Chạy 1 lệnh CLI trên máy bạn: bible-kg build --all --delay 5.0
→ Sinh bible_knowledge.db.gz (~15–22 MB) + manifest.json → Upload GitHub Releases hoặc nạp thẳng vào điện thoại.
```

---

## 3. Bảng Khóa Việc & Theo Dõi Tiến Độ (Task Claim Board)

### Phase 0 — Chuẩn bị môi trường (Coordinator: Gemini Neon)
| Mã | Trạng thái | Người nhận | Mô tả & Phạm vi file |
|---|---|---|---|
| `P0-T0` | `[x] DONE (b5ad634)` | `neon-coordinator` | `git init`, commit `.gitignore` + spec + plans trên `main`, tạo nhánh `feat/bible-graphrag`, kiểm tra `python --version` & `flutter doctor -v` (kiểm tra JDK 17 cho Android). |

### Phase 1 — Phân hệ 1: Python Knowledge Builder (`knowledge_builder/`)
| Mã | Wave | Trạng thái | Người nhận | File độc quyền (không trùng với task khác) |
|---|---|---|---|---|
| `P1-T1` | 1.1 | `[x] DONE (48ee92c)` | `hydrogen-p1-t1` | `knowledge_builder/pyproject.toml`, `src/bible_kg/__init__.py`, `models.py`, `text_utils.py`, `tests/test_text_utils.py` |
| `P1-T2` | 1.2 | `[x] DONE (ef6b8ce)` | `hydrogen-p1-t2` | `src/bible_kg/parser.py`, `crawler.py` (`concurrency=1, delay=5.0s`), `chunker.py`, `tests/test_parser_and_chunker.py` |
| `P1-T3` | 1.2 | `[x] DONE (09a1fca)` | `hydrogen-p1-t3` | `src/bible_kg/schema.py` (hợp đồng 12 bảng SQLite + FTS5), `tests/test_schema.py` |
| `P1-T4` | 1.3 | `[x] DONE (70645d8)` | `hydrogen-p1-t4` | `src/bible_kg/kg_extractor.py` (`gemini-3.1-flash-lite`, gom theo đoạn, checkpoint/retry 429), `tests/test_kg_extractor.py` |
| `P1-T6` | 1.3 | `[x] DONE (5f9ef06)` | `hydrogen-p1-t6` | `src/bible_kg/embedder.py` (`gemini-embedding-001`, 768-dim L2 `int8`), `tests/test_embedder.py` |
| `P1-T5` | 1.4 | `[x] DONE (1ea4027)` | `hydrogen-p1-t5` | `src/bible_kg/kg_merger.py` (gộp thực thể tiếng Việt/alias + trọng số quan hệ), `tests/test_kg_merger.py` |
| `P1-T7` | 1.5 | `[x] DONE (aa43bf8)` | `hydrogen-p1-t7` | `src/bible_kg/packer.py`, `cli.py` (`bible-kg build --books sa,gi` / `--all`), `tests/test_packer_and_cli.py` |
| `G1-REV` | Gate 1 | `[x] DONE (aa43bf8)` | `neon-gate1` | **Gemini Neon** review toàn bộ Phân hệ 1 + kiểm chứng full `pytest` & schema hợp đồng |

### Phase 2 — Phân hệ 2: Flutter Mobile App (`mobile_app/`)
| Mã | Wave | Trạng thái | Người nhận | File độc quyền (không trùng với task khác) |
|---|---|---|---|---|
| `P2-T1` | 2.1 | `[x] DONE (46d99fe)` | `hydrogen-p2-t1` | `mobile_app/` scaffold (`flutter create`), `pubspec.yaml`, `lib/models/bible_models.dart`, `test/models_test.dart` |
| `P2-T2` | 2.2 | `[x] DONE (c42534e)` | `hydrogen-p2-t2` | `lib/data/httlvn_parser.dart`, `httlvn_client.dart`, `reader_db.dart`, `test/httlvn_parser_and_cache_test.dart` |
| `P2-T4` | 2.2 | `[x] DONE (c4ca7f9)` | `hydrogen-p2-t4` | `lib/services/api_key_service.dart` (mở `aistudio.google.com/apikey` + `flutter_secure_storage`), `gemini_client.dart`, `test/gemini_client_test.dart` |
| `P2-T5` | 2.2 | `[x] DONE (0780980)` | `hydrogen-p2-t5` | `lib/services/knowledge_pack_service.dart` (tải/nhập file, check SHA-256), `graphrag_engine.dart` (Isolate RRF + ground citation), `test/graphrag_engine_test.dart` |
| `P2-T3` | 2.3 | `[x] DONE (88eff93)` | `hydrogen-p2-t3` | `lib/services/reading_state_service.dart`, `offline_download_manager.dart` (checkpoint tạm dừng/tiếp tục), `test/offline_and_reading_state_test.dart` |
| `P2-T6` | 2.4 | `[x] DONE (4875837)` | `hydrogen-p2-t6` | `lib/ui/reader/book_chapter_verse_picker.dart`, `reader_screen.dart`, `test/reader_screen_test.dart` |
| `P2-T7` | 2.5 | `[x] DONE (9ef6ce5)` | `hydrogen-p2-t7` | `lib/ui/ai/ai_search_screen.dart`, `lib/ui/settings/offline_settings_screen.dart`, `lib/ui/home_shell.dart`, `lib/main.dart`, `test/ai_and_shell_navigation_test.dart` |
| `G2-REV` | Gate 2 | `[x] DONE (9ef6ce5)` | `neon-gate2` | **Gemini Neon** review toàn nhánh + kiểm chứng `flutter test` + `flutter build apk --debug` |

---

## 4. Tiêu Chuẩn Hoàn Thành (Definition of Done)

### Cho từng Task
1. Đã được đánh dấu `[~] CLAIMED` trước khi viết dòng code đầu tiên.
2. Đủ test TDD (có bằng chứng RED trước, GREEN sau), chạy pass 100%, không warning rác.
3. Không sửa file ngoài danh sách file độc quyền của task.
4. Đã qua **Gemini Neon Task Review** với đủ 2 kết luận: **Spec Compliance ✅** và **Task Quality: Approved**.
5. Đã commit sạch và cập nhật trạng thái `[x] DONE (<sha>)` trên Bảng Khóa Việc.

### Cho toàn dự án
- `pytest knowledge_builder/tests -v` pass 100%.
- `flutter test` trong `mobile_app/` pass 100%.
- `flutter build apk --debug` build ra file APK Android thành công.
- Có sẵn hướng dẫn chạy `bible-kg build --books sa,gi` (test nhanh 2 sách) và `bible-kg build --all --delay 5.0` (build trọn 66 sách ~1h40 crawl + trích xuất KG + embed + xuất `bible_knowledge.db.gz` + `manifest.json`).
