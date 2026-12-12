<p align="center"><img src="docs/brand/neurova-lockup.png" alt="NEUROVA" width="560"></p>

<p align="center"><b>English</b> · <a href="README.fa.md">فارسی</a></p>

# NEUROVA

A free, open-source study companion for macOS. Give it photos or PDFs of your lecture notes (handwritten Persian, English and math) and **CORTANA**, its built-in study assistant, turns them into a complete, game-like lesson: your notes cleaned up and organized, plus her own deeper explanations, worked examples, diagrams and questions. Then she quizzes you on real understanding, not on memorized wording.

CORTANA runs on your own [Claude Code](https://docs.claude.com/claude-code) login. Everything else stays on your Mac.

<p align="center"><img src="docs/screenshots/lesson-roadmap-en.png" alt="A lesson: roadmap, levels and XP" width="900"></p>

## What it does
- **Reads your handwriting.** Photos of a notebook, Apple Pencil / Freeform boards, PDFs or pasted text. CORTANA reads them with Claude vision: Persian and English mixed, formulas, arrows and tables. Every formula is read twice, and she settles any doubt herself. You are never asked "is this word «ویژ» or «ویژه»?".
- **Several pages, one session.** Pick or drop all the photos of a lecture at once and they go into one lesson, in page order.
- **Takes your notes to another level.** For every lesson CORTANA writes a learning path (roadmap), an overview of each part, deep dives that explain why, worked examples with steps, analogies, connections between topics, common pitfalls and a summary. All of it is clearly marked as hers, and it never changes a word of your own notes.
- **Turns notes into visuals.** Flowcharts, cycles, comparisons, timelines, concept trees, formula breakdowns and charts, plus "key idea", "exam tip" and "common mistake" cards, with original 3D clay illustrations.
- **Game-like learning.** Each section is a level. There are questions inside the lesson with instant feedback, XP, a progress bar and a trophy when you finish.
- **Your edits drive everything.** Fix a line of your notes and CORTANA rebuilds the diagrams, questions and explanations that came from that line. Edit any visual by hand, or tell CORTANA what's wrong with it and she redoes it. Every change is a new version you can undo.
- **Quizzes that test understanding.** Questions apply ideas to new numbers and situations, ask why, predict what happens if something changes, compare, connect lessons and catch misconceptions. They stay within your course and its level. The results show where your gaps are: remembering, understanding, applying or analyzing.
- **Exam preparation.** A revision guide built from your notes, a "study first" list ranked by your real results, and practice exams aimed at your weak topics.
- **Flashcards with spaced repetition** (FSRS-6), progress and streaks, a **study planner** that fits the time you have, and Calendar/Reminders export of only what you approve.
- **Chat with CORTANA** about a lesson, a subject or everything. She answers from your notes, cites the exact spot, and clearly marks anything from outside your notes.
- **Search everything** (⌘K), with Persian spelling variants, half-spaces and digits matched either way.
- **Persian and English**, with full right-to-left layout, the Vazirmatn font and Solar Hijri dates.

## Screenshots
| | |
|---|---|
| <img src="docs/screenshots/home-en.png" alt="Home"> | <img src="docs/screenshots/lesson-chart-en.png" alt="Key idea card and chart"> |
| <img src="docs/screenshots/lesson-compare-en.png" alt="Comparison visual and price controls"> | <img src="docs/screenshots/lesson-visuals-fa.png" alt="Formula breakdown in a Persian lesson"> |
| <img src="docs/screenshots/lesson-cycle-fa.png" alt="Circular flow cycle"> | <img src="docs/screenshots/lesson-worked-example-fa.png" alt="Worked example with steps"> |

<sub>The screenshots use a demo library made from sample course notes.</sub>

## Install
1. Download `NEUROVA-<version>.dmg` from Releases, open it, and drag **NEUROVA** into **Applications**.
2. On first launch, macOS says it can't verify the app, because NEUROVA is free and isn't signed with a paid Apple Developer ID. Go to **System Settings → Privacy & Security → Open Anyway**. You only do this once.
3. For CORTANA, install [Claude Code](https://docs.claude.com/claude-code) and log in with your Claude account (run `claude` in Terminal once).

Requires macOS 15 or later, on Apple Silicon or Intel.

## How to use it
1. Create a learning space (your university), a term and your subjects.
2. Press **Start Shift**: CORTANA only works while she is on shift.
3. Open a lesson and press **Add notes**, or drop files into the **Inbox**. Several files at once become one session.
4. A few minutes later the lesson is ready: read it, play through the levels, edit anything, and ask CORTANA in the side chat.
5. Make flashcards or a quiz from a lesson, a subject or an exam.

## Your data is safe
- Everything is stored on your Mac in `~/Library/Application Support/NEUROVA/`, readable only by your user account.
- Your original files are kept read-only and never changed.
- Lessons are versioned: every edit, and every update CORTANA makes, is a new version. Restoring adds a version and never deletes one.
- There is a daily backup, a backup before every app update that changes the database, and an integrity check on launch. Deleting always goes through a Trash first.
- Your notes go to Claude only through Claude Code, only for work CORTANA does for you, with every Claude Code tool turned off (no shell, no file access, no web).

## Technology
Swift 6 · SwiftUI · GRDB (SQLite) · RealityKit · PDFKit · WebKit + KaTeX · Claude Code CLI. No other AI providers. Architecture: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). Development rules: [CLAUDE.md](CLAUDE.md). Progress and decisions: [state.md](state.md).

## Build from source
Requirements: Xcode 26+ (free), [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`), and Claude Code. No Apple Developer account is needed.
```sh
git clone https://github.com/Amirzvni/NEUROVA.git && cd NEUROVA
xcodegen generate        # creates NEUROVA.xcodeproj from project.yml
open NEUROVA.xcodeproj   # run the NEUROVA scheme
./scripts/make-dmg.sh    # tests + universal Release build → dist/NEUROVA-<version>.dmg
```

Tests:
```sh
cd Packages/NeurovaKit && swift test                       # unit + process tests (uses a fake claude CLI)
NEUROVA_LIVE_CLAUDE=1 swift test --filter LiveClaudeTests  # opt-in: against your real Claude Code
```

## Contributing
Issues and pull requests are welcome. Please read [CLAUDE.md](CLAUDE.md) first: it has the rules for data safety, security, Persian text and right-to-left layout.

## Credits
- Persian font: [Vazirmatn](https://github.com/rastikerdar/vazirmatn) by Saber Rastikerdar (SIL Open Font License, `App/Resources/Fonts/Vazirmatn-OFL.txt`).
- Math: [KaTeX](https://katex.org) (MIT). Database: [GRDB.swift](https://github.com/groue/GRDB.swift) (MIT).
- All illustrations, the mascot and the icon are original and drawn in code.

---
Created by Amir Rezvani ❤️
