---
name: neon-hydrogen-workflow
description: >-
  Orchestrate planning, parallel coding, and gated reviews for this project using
  Gemini Neon (Planner/Coordinator/Reviewer) and Gemini Hydrogen (parallel Coders)
  with strict file locking, minimal DRY code, and context-preserving fix loops.
---

# Neon + Hydrogen Team Workflow

Use this skill whenever planning, adding features, or refactoring across `knowledge_builder/` (Python) and `mobile_app/` (Flutter) in this repository.

## 1. Role & Model Assignment

| Role | Model & Thinking | Responsibility |
|---|---|---|
| **Planner & Coordinator** | **Gemini Neon (Medium)** | Design specs, wave scheduling, task briefs, Task Claim Board updates, sequential git commits after parallel waves. |
| **Task Reviewer** | **Gemini Neon (Medium)** | Independent per-task review (Spec compliance + Code quality + TDD evidence + DRY/YAGNI check). |
| **Gate Reviewer** | **Gemini Neon (High)** | End-of-phase / whole-branch review, cross-system contract verification (Python ↔ Flutter SQLite schema & binary layouts). |
| **Coder (Standard task)** | **Gemini Hydrogen (Medium)** | Focused 1–3 file tasks with clear specs (models, schemas, simple services). |
| **Coder (Complex task)** | **Gemini Hydrogen (High)** | Parsers, GraphRAG/RRF algorithms, Dart Isolates, multi-flow UI screens. |

**Mandatory rule:** Always pass `Model` explicitly in `invoke_subagent` so workers never silently inherit the wrong tier.

## 2. Parallel Waves & Anti-Collision Lock Protocol

Before dispatching any coder:
1. Group independent tasks into **Waves** where tasks in the same Wave have **zero overlapping files** (`Create`/`Modify`).
2. Maintain a **Task Claim Board** in the active plan / `.superpowers/sdd/progress.md` with 4 states:
   - `[ ] FREE` — Available.
   - `[~] CLAIMED (<agent-id>, files: ...)` — Locked to one Hydrogen; no other agent may touch those files.
   - `[R] IN_REVIEW (<reviewer-id>)` — Tests passing, awaiting Neon review.
   - `[x] DONE (<commit-sha>)` — Approved by Neon (`Spec ✅` + `Task quality: Approved`).
3. **Parallel Git Rule:** When 2+ Hydrogen coders run in the same Wave, coders MUST NOT run `git commit` (prevents `.git/index.lock` conflicts). Each coder runs tests on its files and reports back; the Neon Coordinator stages and commits each task's exclusive files sequentially.
4. **No nested subagents:** Hydrogen coders never spawn subagents or self-review as a substitute for Neon review.

## 3. Code & Testing Discipline (Enforced by Neon Review)

- **TDD (RED → GREEN):** Write failing tests first, verify failure, implement minimal code, verify full pass with pristine output.
- **Minimalism (YAGNI):** Build only what the spec/brief requests. No speculative abstractions or dead code.
- **Inheritance & Reuse (DRY):** Reuse existing models (`bible_kg.models`, `bible_models.dart`), text helpers (`strip_vietnamese`, `stripVietnamese`), schemas, and retry utilities. Duplicated logic is an `Important` review defect.

## 4. Context-Preserving Fix Loop & Stop Rule

When Neon review returns `Needs fixes`:
1. **Reuse the original Hydrogen coder** via `send_message(Recipient=conversationId)` so it keeps full file context and fixes immediately without re-reading the codebase.
2. **Never upgrade to a higher model/thinking tier** when stuck (avoids wasted tokens).
3. **Hard Stop at 2–3 rounds:** If a task remains stuck after 2–3 fix rounds, **STOP** the loop, re-examine the requirement from the design spec ([2026-12-31-bible-graphrag-app-design.md](../../docs/superpowers/specs/2026-12-31-bible-graphrag-app-design.md)), and ask the user before proceeding.

## 5. Project Verification Commands

- **Python (`knowledge_builder/`):** `pytest knowledge_builder/tests -q`
- **Flutter (`mobile_app/`):** `flutter analyze` and `flutter test -r compact`
- **Android APK:** `flutter build apk --debug`
- **Real GraphRAG DB build:** `bible-kg build --books sa,gi --delay 5.0` (sample) or `bible-kg build --all --delay 5.0` (full 66 books, reads `GEMINI_API_KEY` from `.env`).
