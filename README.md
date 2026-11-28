# NEUROVA

A personal, AI-powered university companion for macOS. NEUROVA turns handwritten Apple Pencil notes (Persian, English, math) into accurate, structured, readable lessons. Its built-in study assistant, **CORTANA**, runs on your own Claude Code installation.

> Status: **Phase 0, architecture & roadmap (awaiting approval).** No application code exists yet. See [state.md](state.md).

## Features (planned)
- **Learning spaces**: campuses, terms, subjects and lessons in chronological order
- **Import Inbox**: Freeform PDF exports, images and pasted text, with duplicate detection and destination suggestions
- **Accurate extraction**: Persian and English handwriting and math, with confidence flags and a side-by-side review against the source
- **Three content layers**: lecture content, AI enrichment and personal notes, kept separate and traceable to source pages
- **Reader**: a textbook-quality layout with LaTeX math, RTL/LTR, highlights, bookmarks, version history and PDF export
- **CORTANA**: lesson- and subject-aware chat with citations, Start/End Shift, and persistent task memory
- **Learning**: flashcards, quizzes, FSRS spaced repetition, weak-topic tracking and exam preparation
- **Search & planning**: global search, a study planner and exam dates
- Local-first. No cloud sync, and no AI provider other than Claude Code.

## Technology
Swift 6 · SwiftUI · GRDB (SQLite, FTS5) · PDFKit · Vision · RealityKit · WKWebView + KaTeX (offline) · Keychain · Claude Code CLI

Architecture: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). Development rules: [CLAUDE.md](CLAUDE.md).

## Requirements
- macOS 26 or later, Apple Silicon
- Xcode 26 or later (developed on Xcode 27.2, Swift 6.4)
- [Claude Code](https://docs.claude.com/claude-code) installed and logged in (`claude auth status`)
- XcodeGen (`brew install xcodegen`)

## Setup
```sh
git clone <repo-url> NEUROVA && cd NEUROVA
brew install xcodegen
xcodegen generate          # creates NEUROVA.xcodeproj from project.yml
open NEUROVA.xcodeproj
```

## Development
- Core logic lives in `Packages/NeurovaKit`, and the UI lives in `App/`.
- Read `CLAUDE.md` before contributing. Progress is tracked in `state.md`.
- Put real lecture notes for local testing in `Fixtures-private/` (gitignored).

## Build
```sh
xcodebuild -project NEUROVA.xcodeproj -scheme NEUROVA -configuration Release build
```

## Test
```sh
cd Packages/NeurovaKit && swift test                    # unit + integration tests (fake claude)
NEUROVA_LIVE_CLAUDE=1 swift test --filter Live          # opt-in tests against the real Claude Code CLI
xcodebuild test -project NEUROVA.xcodeproj -scheme NEUROVA
```

## Data & privacy
All data lives in `~/Library/Application Support/NEUROVA/` (database, read-only originals, backups). Documents are sent to Claude only through Claude Code, during processing tasks you start. Claude Code runs with all tools disabled.

---
Created by Amir Rezvani ❤️
