# Thiết Kế Ứng Dụng Kinh Thánh Mobile + GraphRAG Offline

**Ngày:** 2026-12-31  
**Trạng thái:** Đã duyệt thiết kế  
**Workspace:** `d:\CODE\python\bible_app`

---

## 1. Mục tiêu & Lý do (Intent & Why)

Xây dựng một ứng dụng đọc Kinh Thánh trên điện thoại chạy độc lập (không cần server vận hành 24/7) cho phép:
1. Đọc Kinh Thánh trực quan theo **Bản dịch → Sách → Đoạn → Câu**, lấy dữ liệu từ `https://kinhthanh.httlvn.org/` (18 bản dịch, 66 sách).
2. **Đọc offline** và **tự động lưu trạng thái đang đọc dở** để lần sau mở app vào đúng bản dịch, sách, đoạn và vị trí câu đang đọc.
3. **Hỏi AI bằng ngôn ngữ tự nhiên** (ví dụ: nhớ mang máng nội dung một phân đoạn, câu chuyện, nhân vật hay chủ đề) để tìm chính xác **sách nào, đoạn nào, câu nào** — sử dụng **Knowledge Graph + Vector RAG toàn bộ Kinh Thánh** được xây dựng sẵn một lần duy nhất trên máy tính cá nhân bằng Python, rồi điện thoại tải file cơ sở dữ liệu tri thức này về dùng lâu dài (vì nội dung Kinh Thánh là bất biến).

---

## 2. Phạm vi: Goals, Non-goals & Anti-goals

### Goals (Phải đạt)
- **Đọc Kinh Thánh mượt mà:** Chọn trong 18 bản dịch từ `kinhthanh.httlvn.org`, chọn Sách → Đoạn → Câu, tự cuộn và highlight đúng câu được chọn.
- **Offline & Nhớ vị trí đọc:**
  - Tự động cache vào SQLite mọi đoạn đã mở.
  - Hỗ trợ tải offline theo từng sách hoặc cả bản dịch (có hàng đợi giới hạn tốc độ, thanh tiến độ, tạm dừng/tiếp tục).
  - Tự lưu vị trí đang đọc dở (bản dịch, sách, đoạn, câu/vị trí cuộn) để khôi phục ngay khi mở lại app.
- **Pipeline Python xây dựng Knowledge Graph + Vector Index toàn bộ Kinh Thánh (chạy 1 lần trên PC):**
  - Crawl 1 bản dịch gốc chuẩn (`VI1934` — Bản Truyền Thống 1925/1934, có thể cấu hình) từ `kinhthanh.httlvn.org`, giữ nguyên cả các tham chiếu chéo (`⚓`).
  - Dùng `gemini-3.1-flash-lite` trích xuất thực thể (Nhân vật, Địa danh, Sự kiện, Chủ đề, Khái niệm) và quan hệ giữa chúng thành **Knowledge Graph**.
  - Tạo vector embedding bằng `gemini-embedding-001` (Matryoshka `768` chiều, lượng tử hóa `int8`) cho các **phân đoạn (passages)** và **thực thể (entities)**; tìm kiếm chính xác mức câu được phủ bởi `verses_fts` (FTS5) và `cross_references`.
  - Đóng gói tất cả (văn bản gốc + FTS5 + Knowledge Graph + Cross-references + Vector index) vào **1 file SQLite duy nhất** (`bible_knowledge.db`, nén `.gz` để phân phối qua link tĩnh / GitHub Releases).
- **Hỏi AI GraphRAG trên điện thoại (BYOK):**
  - Người dùng nhập **Gemini API Key** của riêng họ; có nút mở thẳng `https://aistudio.google.com/apikey`, hướng dẫn 3 bước tiếng Việt, nút **Dán & Kiểm tra**, lưu mã hóa trên máy (`flutter_secure_storage`).
  - Không cần đăng nhập Google trong app, không cần backend.
  - Khi người dùng đặt câu hỏi, app kết hợp: (1) Vector search (`gemini-embedding-001`) + (2) SQLite FTS5 + (3) Duyệt Knowledge Graph & Cross-references trên `bible_knowledge.db` → gửi ngữ cảnh câu thật đã truy xuất cho `gemini-3.1-flash-lite` tổng hợp trả lời có trích dẫn chuẩn → bấm vào trích dẫn nhảy thẳng tới đúng Sách/Đoạn/Câu trong trình đọc.

### Non-goals (Không làm trong bản này)
- Không xây dựng backend server vận hành 24/7 hay hệ thống tài khoản / đồng bộ đám mây (Google Sign-In, Firebase Auth, cloud sync).
- Không hỗ trợ audio Kinh Thánh, bình luận/từ điển mở rộng từ mục Thư Viện của `kinhthanh.httlvn.org`.
- Không tạo tính năng mạng xã hội (chia sẻ cộng đồng, kế hoạch đọc nhóm).
- Không nhúng model embedding ML nặng (ONNX/TFLite) vào app mobile — dùng chung `gemini-embedding-001` qua API key của người dùng.

### Anti-goals (Tránh tuyệt đối)
- **Không để AI tự bịa số câu/nội dung Kinh Thánh:** Mọi câu trích dẫn hiển thị cho người dùng phải được đối chiếu từ văn bản thật trong SQLite (`bible_knowledge.db` hoặc cache `kinhthanh.httlvn.org`).
- **Không spam request lên `kinhthanh.httlvn.org`:** Cả pipeline Python lẫn tính năng tải offline trong app phải giới hạn tốc độ (concurrency thấp + delay lịch sự) và có cơ chế resume để không tải lại dữ liệu đã có.
- **Không làm app nặng ngay từ file cài đặt APK:** File `bible_knowledge.db` được tải 1 lần trong app (hoặc nạp từ file local khi dev/test), không ép đóng gói cứng vào APK nếu vượt ngưỡng nhẹ.

---

## 3. Ràng buộc hệ thống (Constraints)

- **Nguồn dữ liệu:** `https://kinhthanh.httlvn.org/` — HTML server-rendered:
  - Danh sách bản dịch: `https://kinhthanh.httlvn.org/?v=<VERSION_CODE>` (18 bản dịch: `VI1934`, `RVV11`, `BD2011`, `NVB`, `BPT`, `BDY`, `NKJV`, `NIV`, ...).
  - Trang đoạn: `https://kinhthanh.httlvn.org/doc-kinh-thanh/<book_slug>/<chapter>?v=<VERSION_CODE>` (66 sách).
  - Cấu trúc câu: `<span class="verse <book>_<chapter>_<verse>">...<sup>N</sup>...</span>`, kèm tiêu đề phân đoạn trong `<div class="title">` / `<h3>` và tham chiếu chéo `<a data-toggle="tooltip" title="...">⚓</a>`.
- **Model AI cố định:**
  - Sinh câu trả lời & trích xuất Knowledge Graph: **`gemini-3.1-flash-lite`** (qua Google Gemini API).
  - Embedding (cả lúc build trên PC và lúc query trên điện thoại): **`gemini-embedding-001`** với `output_dimensionality = 768` (L2-normalized trước khi lượng tử hóa `int8` trong SQLite để tính cosine similarity nhanh và gọn).
- **Môi trường phát triển & nền tảng mục tiêu (v1):**
  - Python 3.10 (`d:\CODE\python\bible_app`), Flutter & Dart SDK (`D:\sdk\flutter\bin`), `adb` (`D:\sdk\platform-tools`) trên Windows.
  - **Nền tảng v1 (đề xuất):** Build và kiểm thử chính trên **Android** (APK + `adb`); code Flutter/Dart vẫn giữ tương thích đa nền tảng để sau này build iOS trên macOS không phải viết lại.
  - Lưu ý: `java` trên PATH hiện là JDK 8 — bước khởi tạo Flutter cần kiểm tra `flutter doctor` và trỏ JDK 17 (ví dụ JBR của Android Studio) khi build Android APK.
- **Hiệu năng mobile:**
  - Tổng dung lượng `bible_knowledge.db` (chưa nén) mục tiêu ≤ 80 MB (~25–40 MB khi nén `.gz`).
  - Tìm kiếm cục bộ (FTS5 + quét vector `int8` trong RAM/Isolate + duyệt đồ thị 1–2 bước) hoàn tất trong < 1 giây trên điện thoại tầm trung.

---

## 4. Các phương án đã cân nhắc (Approaches)

### Kiến trúc ứng dụng & nguồn đọc
- **Phương án A (Đã chọn):** App Flutter thuần + SQLite trên máy, tải & parse HTML trực tiếp từ `kinhthanh.httlvn.org`, có tải offline theo sách/bản dịch và nhớ vị trí đọc dở. Không cần server, APK nhẹ.
- **Phương án B:** Đóng gói sẵn toàn bộ SQLite các bản dịch vào APK. Đổi lại APK phình to và kém linh hoạt cho 18 bản dịch.
- **Phương án C:** Dựng backend Python (FastAPI) trung gian. Đổi lại tốn công & chi phí duy trì server 24/7.

### Kiến trúc RAG / GraphRAG
- **Mức 1:** FTS5 + đồ thị tham chiếu chéo đơn giản chạy trực tiếp từ HTML đã tải. Nhẹ nhưng thiếu hiểu ngữ nghĩa sâu (vector) và đồ thị thực thể/chủ đề.
- **Mức 2a (Đã chọn):** Pipeline Python chạy 1 lần trên PC xây dựng **Knowledge Graph chi tiết + Vector Embedding** toàn bộ Kinh Thánh (`VI1934`) → xuất ra 1 file `bible_knowledge.db` bất biến → app điện thoại tải về 1 lần và chạy hybrid GraphRAG hoàn toàn cục bộ, chỉ gọi Gemini API (bằng key người dùng) để embed câu hỏi và tổng hợp câu trả lời.
- **Mức 2b:** Chạy GraphRAG trên server Python. Mạnh nhưng yêu cầu server 24/7, trái mục tiêu vận hành độc lập.

**Lý do chọn A + 2a:** Kinh Thánh không thay đổi nội dung, nên đầu tư công sức build Knowledge Graph chi tiết **một lần duy nhất trên PC** rồi phân phối file SQLite tĩnh cho điện thoại mang lại chất lượng tìm kiếm ngữ nghĩa + đồ thị rất cao mà **chi phí server bằng 0**.

---

## 5. Kiến trúc tổng thể (2 Phân hệ dùng chung hợp đồng SQLite)

```
d:\CODE\python\bible_app\
├── docs/superpowers/specs/     # Tài liệu thiết kế
├── docs/superpowers/plans/     # Kế hoạch triển khai
├── knowledge_builder/          # Phân hệ 1: Python GraphRAG Pipeline (chạy trên PC)
│   ├── src/bible_kg/           # Crawler, parser, KG extractor, embedder, SQLite packer
│   ├── tests/                  # Unit & integration tests (pytest)
│   └── output/                 # bible_knowledge.db & bible_knowledge.db.gz (gitignored)
└── mobile_app/                 # Phân hệ 2: Flutter Mobile App (Android / iOS)
    ├── lib/                    # Reader, Offline cache, GraphRAG engine, Gemini client, UI
    └── test/                   # Unit & widget tests (flutter test)
```

---

## 6. Hợp đồng dữ liệu dùng chung: Schema `bible_knowledge.db`

Đây là giao diện cố định kết nối Phân hệ 1 (Python) và Phân hệ 2 (Flutter). Mọi bảng đều chỉ đọc (read-only) trên điện thoại.

### 6.1. Bảng Metadata & Văn bản chuẩn (`VI1934`)
- `meta(key TEXT PRIMARY KEY, value TEXT)` — lưu `schema_version`, `bible_version` (`VI1934`), `embedding_model` (`gemini-embedding-001`), `embedding_dim` (`768`), `built_at`, `verse_count`, `entity_count`.
- `books(id INTEGER PRIMARY KEY, slug TEXT UNIQUE NOT NULL, name TEXT NOT NULL, testament TEXT NOT NULL, chapter_count INTEGER NOT NULL)` — 66 sách theo đúng thứ tự Kinh Thánh (`OT`/`NT`).
- `passages(id INTEGER PRIMARY KEY, book_slug TEXT NOT NULL, chapter INTEGER NOT NULL, start_verse INTEGER NOT NULL, end_verse INTEGER NOT NULL, title TEXT, summary TEXT)` — các phân đoạn/tiểu mục (pericope) tách theo tiêu đề `<h3>` hoặc gom nhóm 5–10 câu khi đoạn không có tiêu đề.
- `verses(id INTEGER PRIMARY KEY, book_slug TEXT NOT NULL, chapter INTEGER NOT NULL, verse INTEGER NOT NULL, passage_id INTEGER, text TEXT NOT NULL, UNIQUE(book_slug, chapter, verse))`
- `verses_fts` — bảng ảo `FTS5` đánh chỉ mục `text` của `verses` (tokenizer `unicode61 remove_diacritics 0` kèm 1 cột không dấu `text_ascii` để hỗ trợ người dùng gõ thiếu dấu tiếng Việt).

### 6.2. Bảng Knowledge Graph
- `entities(id INTEGER PRIMARY KEY, name TEXT NOT NULL, canonical_name TEXT UNIQUE NOT NULL, type TEXT NOT NULL, description TEXT)`
  - `type` thuộc tập cố định: `PERSON`, `PLACE`, `EVENT`, `THEME`, `CONCEPT`, `GROUP`, `OBJECT`.
- `entity_aliases(alias TEXT NOT NULL, entity_id INTEGER NOT NULL, PRIMARY KEY(alias, entity_id))` — hỗ trợ tên gọi khác nhau giữa bản dịch/cách gõ (ví dụ: *"Giê-su"*, *"Chúa Giê-xu"*, *"Đức Chúa Jêsus"*, *"Áp-ra-ham"*, *"Abraham"*).
- `relations(id INTEGER PRIMARY KEY, source_entity_id INTEGER NOT NULL, target_entity_id INTEGER NOT NULL, relation_type TEXT NOT NULL, description TEXT, weight REAL DEFAULT 1.0)`
- `entity_passages(entity_id INTEGER NOT NULL, passage_id INTEGER NOT NULL, relevance REAL DEFAULT 1.0, PRIMARY KEY(entity_id, passage_id))` — liên kết thực thể với các phân đoạn Kinh Thánh nơi thực thể xuất hiện hoặc là chủ đề chính.
- `cross_references(id INTEGER PRIMARY KEY, from_verse_id INTEGER NOT NULL, to_book_slug TEXT NOT NULL, to_chapter INTEGER NOT NULL, to_verse_start INTEGER NOT NULL, to_verse_end INTEGER NOT NULL, source TEXT NOT NULL)` — lấy từ các thẻ `⚓` trên `kinhthanh.httlvn.org` (`source = 'httlvn'`).

### 6.3. Bảng Vector Embeddings
- `passage_embeddings(passage_id INTEGER PRIMARY KEY, vec BLOB NOT NULL)` — lưu mảng 768 byte (`int8`, giá trị `round(v * 127)` của vector đã L2-normalize).
- `entity_embeddings(entity_id INTEGER PRIMARY KEY, vec BLOB NOT NULL)` — lưu vector `int8` 768 chiều cho từng thực thể (`name + description`) để tìm đúng nút đồ thị ngay cả khi người dùng diễn đạt khác từ.

*(Ghi chú kích thước: ~3.500–5.000 phân đoạn × 768 bytes ≈ 3.5 MB; ~5.000–10.000 thực thể × 768 bytes ≈ 7 MB; toàn bộ văn bản + FTS5 + graph ≈ 20–30 MB → tổng file `bible_knowledge.db` ước tính chỉ ~35–45 MB, nén `.gz` còn ~15–22 MB! Nhẹ hơn nhiều so với mức trần 80 MB và quét cosine similarity toàn bộ trong Dart Isolate chỉ mất ~50–150 ms.)*

---

## 7. Chi tiết Phân hệ 1: Python Knowledge Graph Builder (`knowledge_builder/`)

Pipeline chạy theo từng giai đoạn độc lập, **hỗ trợ checkpoint & resume** (có thể dừng giữa chừng và chạy tiếp không tốn lại quota Gemini):

1. **Stage 1 — Crawl & Parse (`crawl`):**
   - Tải danh mục 66 sách và toàn bộ 1.189 đoạn của `VI1934` từ `kinhthanh.httlvn.org`.
   - Rate-limit mặc định: `concurrency = 1`, nghỉ **5 giây/request** (`delay = 5.0s`, cấu hình được qua CLI), lưu cache HTML thô ngay từng đoạn trên đĩa để có thể dừng/chạy tiếp bất cứ lúc nào mà không tải lại (~1 giờ 40 phút cho trọn 1.189 đoạn, cực kỳ an toàn cho server `httlvn.org`).
   - Parse tiêu đề phân đoạn (`<h3>`), từng câu (`<span class="verse ...">`), và tham chiếu chéo (`<a title="...">⚓</a>` chuẩn hóa về `book_slug`, `chapter`, `verse_start`, `verse_end`).
2. **Stage 2 — Chia phân đoạn & Trích xuất Knowledge Graph (`extract-kg`):**
   - Gom các câu thành phân đoạn (`passages`, thường 5–15 câu theo tiểu mục).
   - **Tối ưu theo đoạn (Chapter-level packing):** Gọi `gemini-3.1-flash-lite` với **Structured JSON Output** trên từng **đoạn Kinh Thánh** (~1.189 lần gọi thay vì ~5.000 lần) để trích xuất đồng thời cho tất cả các phân đoạn trong đoạn đó: `summary` (1–2 câu tóm tắt tiếng Việt), `entities` (tên chuẩn, loại, biệt danh, mô tả ngắn), `relations` (giữa các thực thể).
   - Lưu checkpoint từng đoạn vào SQLite trung gian; hỗ trợ cấu hình `--rpm` / `--concurrency` và tự động retry exponential backoff khi gặp HTTP 429, giúp chạy mượt trên cả **Free Tier** (chạy nhiều phiên có resume) lẫn **Paid Tier**.
   - **Kiểm thử phát triển:** Pipeline có cờ `--books sa,gi` để kiểm thử nhanh end-to-end trên 2 sách mẫu (Sáng-thế Ký & Giăng) tạo `bible_knowledge_sample.db`, và 1 lệnh CLI duy nhất (`bible-kg build --all`) để build trọn bộ 66 sách.
3. **Stage 3 — Hợp nhất thực thể (`merge-kg`):**
   - Chuẩn hóa tên (lowercase/bỏ dấu/alias) để gộp các thực thể trùng nhau trên toàn bộ 66 sách, gộp mô tả ngắn và cộng dồn `weight` cho quan hệ.
4. **Stage 4 — Tạo Embeddings (`embed`):**
   - Gọi batch `gemini-embedding-001` (`output_dimensionality=768`, `task_type="RETRIEVAL_DOCUMENT"`) cho tất cả `passages` (văn bản + tiêu đề + tóm tắt) và `entities` (tên + mô tả).
   - L2-normalize và lượng tử hóa sang `int8` (768 bytes/vector).
5. **Stage 5 — Đóng gói & Kiểm chứng (`pack`):**
   - Xuất file `bible_knowledge.db` tối ưu (`VACUUM`, `ANALYZE`, bật FTS5 index), tạo file nén `bible_knowledge.db.gz` + `manifest.json` (chứa `version`, `sha256`, `size_bytes`, `url`).
   - Chạy bộ kiểm thử chất lượng nhanh trên ~10 câu hỏi mẫu tiếng Việt để kiểm tra độ chính xác truy xuất trước khi phát hành file DB.

---

## 8. Chi tiết Phân hệ 2: Flutter Mobile App (`mobile_app/`)

### 8.1. Cấu trúc màn hình & Luồng người dùng (3 Tab chính)
1. **Tab Đọc Kinh Thánh (Reader):**
   - Thanh trên cùng: nút chọn **Bản dịch** (18 bản dịch), nút chọn **Sách & Đoạn** (mở bộ chọn 3 bước: Sách → Đoạn → Câu, nhảy thẳng & highlight câu vừa chọn), nút **Cỡ chữ / Sáng-Tối**.
   - Nội dung đoạn: hiển thị tiêu đề phân đoạn, số câu rõ ràng, vuốt hoặc bấm nút **Đoạn trước / Đoạn sau**.
   - Chạm vào một câu: cho phép **Sao chép**, **Đánh dấu (Bookmark)**, hoặc **Hỏi AI về câu này**.
   - **Tự động lưu vị trí đọc dở:** lưu `(versionCode, bookSlug, chapter, anchorVerse)` vào SharedPreferences/SQLite mỗi khi đổi đoạn hoặc cuộn; lần sau mở app tự mở lại đúng vị trí đó.
2. **Tab Hỏi AI Kinh Thánh (GraphRAG Search):**
   - Nếu chưa cài API Key: hiện thẻ hướng dẫn 3 bước + nút **"Lấy Gemini API Key miễn phí"** (mở `https://aistudio.google.com/apikey`) + ô dán & nút kiểm tra.
   - Nếu chưa tải gói tri thức (`bible_knowledge.db`): hiện thẻ tải gói 1 lần (có thanh tiến độ, kiểm tra SHA-256, hỗ trợ chọn file từ máy để test cục bộ) — đồng thời vẫn cho phép hỏi chế độ dự phòng (FTS5 trên các đoạn đã đọc) nếu người dùng chưa tải gói.
   - Ô nhập câu hỏi tự nhiên (ví dụ: *"đoạn nào Chúa nói đừng lo lắng cho ngày mai, chim trời không gieo không gặt"*).
   - Kết quả hiển thị:
     - Câu trả lời ngắn gọn, rõ ràng từ `gemini-3.1-flash-lite`.
     - Danh sách **Thẻ phân đoạn trích dẫn** (tên sách, đoạn:câu, đoạn văn bản thật lấy từ SQLite) + các **Chủ đề / Nhân vật liên quan** từ đồ thị.
     - Bấm vào bất kỳ thẻ câu nào → chuyển ngay sang Tab Đọc, mở đúng Sách → Đoạn → cuộn & highlight đúng Câu đó (theo bản dịch người dùng đang đọc!).
   - Lưu lịch sử các câu hỏi gần đây trên máy.
3. **Tab Thư viện Offline & Cài đặt (Offline & Settings):**
   - **Quản lý tải offline Kinh Thánh:** chọn bản dịch → tải từng sách hoặc tải cả bản dịch (66 sách), có hàng đợi tối đa 2 request song song + delay, thanh tiến độ, tạm dừng/tiếp tục, xóa cache giải phóng bộ nhớ. *(Mặc định v1: chạy hàng đợi khi app đang mở và tự lưu checkpoint từng đoạn; nếu ẩn app/khóa màn hình thì tạm dừng an toàn và tiếp tục ngay từ đoạn dở khi mở lại, chưa cần Android Foreground Service.)*
   - **Quản lý Gói tri thức GraphRAG:** xem trạng thái đã tải / phiên bản / dung lượng, nút tải từ URL cấu hình hoặc nạp file `.db`/`.db.gz` từ máy, nút xóa.
   - **Cài đặt Gemini API Key:** xem trạng thái kết nối, đổi/xóa key, mở nhanh AI Studio.
   - **Cài đặt hiển thị & Thông tin nguồn:** cỡ chữ, chế độ Sáng/Tối, ghi rõ nguồn dữ liệu `https://kinhthanh.httlvn.org/`.

### 8.2. Luồng truy xuất Hybrid GraphRAG trên điện thoại
Khi người dùng nhập câu hỏi `Q`:
1. **Embedding câu hỏi:** Gọi `gemini-embedding-001` (`output_dimensionality=768`, `task_type="RETRIEVAL_QUERY"`) cho `Q` → vector `q_vec`.
2. **Truy xuất song song trong Dart Isolate trên `bible_knowledge.db`:**
   - **Nhánh Vector Passage:** Quét cosine similarity giữa `q_vec` và `passage_embeddings` → top 15 phân đoạn.
   - **Nhánh Knowledge Graph:** Quét cosine similarity giữa `q_vec` và `entity_embeddings` + khớp từ khóa `entity_aliases` → top 8 thực thể liên quan → mở rộng 1 bước qua `relations` → gom các `passages` gắn với các thực thể này (chấm điểm theo `relevance` & trọng số quan hệ).
   - **Nhánh FTS5:** Tìm toàn văn tiếng Việt (cả có dấu và không dấu) trên `verses_fts` → top 10 phân đoạn.
   - **Nhánh Cross-reference:** Từ top 5 phân đoạn đầu tiên, kéo thêm các câu tham chiếu chéo `cross_references` có liên quan cao.
3. **Hợp nhất & Xếp hạng (Reciprocal Rank Fusion — RRF):** Gộp điểm từ các nhánh → chọn top 8–10 phân đoạn kèm văn bản gốc đầy đủ + danh sách thực thể/quan hệ liên quan làm ngữ cảnh.
4. **Tổng hợp bằng `gemini-3.1-flash-lite`:** Gửi câu hỏi `Q` + ngữ cảnh đã truy xuất, yêu cầu trả về **JSON chuẩn** gồm `answer` (giải thích ngắn tiếng Việt) và `references` (`[{book_slug, chapter, verse_start, verse_end, reason}]`).
5. **Đối chiếu & Hiển thị:** App kiểm tra từng `reference` có tồn tại thật trong danh sách sách/đoạn, tải nội dung câu thật từ SQLite (hoặc `kinhthanh.httlvn.org` nếu đang xem bản dịch khác) để hiển thị cho người dùng.

---

## 9. Các quyết định đã chốt & Phần mình tự đề xuất (Defaults)

### Đã chốt với người dùng
- Nguồn đọc: `https://kinhthanh.httlvn.org/` (hỗ trợ chọn bản dịch, sách → đoạn → câu).
- Offline: Tải cache đoạn đọc + đọc offline + tự động lưu vị trí đang đọc dở.
- AI model: **`gemini-3.1-flash-lite`**, cơ chế **BYOK** (người dùng tự nhập API key qua nút mở thẳng `aistudio.google.com/apikey`), không cần đăng nhập Google trong app.
- Kiến trúc RAG: **Mức 2a** — xây dựng Knowledge Graph + Vector Index toàn bộ Kinh Thánh một lần trên PC bằng Python, đóng gói để điện thoại tải về dùng cục bộ không cần server.

### Đề xuất mặc định của mình (bạn có thể chỉnh nếu muốn)
- Bản dịch chuẩn dùng xây Knowledge Graph: **`VI1934`** (Bản Truyền Thống 1925/1934 — bản mặc định phổ biến nhất trên `kinhthanh.httlvn.org`).
- Model embedding: **`gemini-embedding-001`** (`768` chiều, lượng tử hóa `int8`) cho **phân đoạn (`passages`) và thực thể (`entities`)**; mức câu tìm bằng FTS5 + tham chiếu chéo (tránh phình thêm ~24 MB RAM/DB không cần thiết).
- Tải offline cả bản dịch (v1): chạy khi app mở, lưu checkpoint từng đoạn để tạm dừng/tiếp tục an toàn khi mở lại app (không cần Foreground Service phức tạp ở bản đầu).
- Nền tảng v1: Build & test trên **Android** (Windows + `adb`), code Flutter vẫn giữ chuẩn đa nền tảng.
- Kênh phân phối file `bible_knowledge.db.gz`: cấu hình 1 URL tĩnh (mặc định dùng GitHub Releases của repo) kèm tùy chọn **nhập file từ bộ nhớ máy** để tiện test ngay khi chưa upload.
- Tính năng đọc kèm thêm ở bản đầu: **Cỡ chữ, Chế độ Sáng/Tối, Đánh dấu câu (Bookmark), Lịch sử hỏi AI** — vừa đủ để trải nghiệm đọc thực tế trọn vẹn mà không làm phình phạm vi.

### Phần để mở cho người triển khai (Left to the builder)
- Lựa chọn thư viện state management Flutter (ví dụ Riverpod hoặc ChangeNotifier/Provider) và thư viện HTTP/HTML parser cụ thể (`http`/`dio`, `html`, `sqflite`).
- Thiết kế bảng màu chi tiết, icon, animation chuyển trang (miễn đảm bảo dễ đọc văn bản dài và tương phản tốt ở cả Sáng/Tối).
- Tinh chỉnh prompt trích xuất Knowledge Graph và trọng số RRF sau khi kiểm thử thực tế trên 10 câu hỏi mẫu.
