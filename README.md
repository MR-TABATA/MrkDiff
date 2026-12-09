# MrkDiff

A macOS app that compares two things and shows where they differ — text, images,
binaries (hex), folders, CSV/TSV tables, and three-way merges. The GUI for
[MrDiff](https://github.com/MR-TABATA/MrDiff), which does the comparing.

[日本語の開発メモ](docs/DEVELOPMENT.md)

## What it does

- **Text** — side by side or unified, with the changed range inside a line highlighted. Edit and apply
  hunks in place (⌘Z undoes each one).
- **3-way merge** — your side, the base and theirs. Only real conflicts are left to you.
  It can be registered as a `git mergetool` from Preferences ▸ Git integration.
- **Folders** — a left/right tree with filters; apply a direction per file after a confirmation list.
- **Tables** — CSV/TSV compared cell by cell, by row order or by a key column.
- **Images** — overlay with a tolerance setting.
- **Binary** — hex rows with A and B on the same line.
- **Terraform state/plan** — compared per resource, with secret values hidden.
- **SQLite** — schema only.
- Also: compare against a file over ssh, compare from the clipboard, tabs, and a history of past comparisons.

## Download

A signed and notarized `.dmg` for macOS 13 or later: [GitHub Releases](https://github.com/MR-TABATA/MrkDiff/releases/latest).

## Build

Requires macOS 13 or later and Swift 5.9 or later.

```sh
swift build && sh scripts/make_app.sh debug
open -n ".build/MrkDiff.app" --args a.bin b.bin
swift test
```

`sh scripts/make_dmg.sh` builds a universal `.dmg` (ad-hoc signed unless you set the
Developer ID variables described at the top of the script).

MrkDiff depends on [MrDiff](https://github.com/MR-TABATA/MrDiff) (`MrDiffCore`) through SwiftPM.
See [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) for the layout (in Japanese).

## License

[MIT](LICENSE)
