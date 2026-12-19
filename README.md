<div align="center">

<img src="docs/images/icon.png" width="112" alt="Lucarne icon">

# Lucarne

**A fast, private launcher for macOS, with the AI of your choice.**

Apps, files, calculations, system commands, window management and web search, one shortcut away.

![macOS 15+](https://img.shields.io/badge/macOS-15%2B-black?logo=apple)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
![Rust](https://img.shields.io/badge/Rust-core-CE422B?logo=rust&logoColor=white)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)

[Features](#features) · [Installation](#installation) · [Usage](#usage) · [Privacy](#privacy) · [Guide en français](docs/GUIDE.fr.md)

<img src="docs/images/calculator.png" width="720" alt="Lucarne answering a calculation, with AI and web search below">

</div>

> [!NOTE]
> The app's interface is currently in French only.

## Features

- **Search everything**: apps, documents, images, folders, commands, past Claude conversations and clipboard history, with fuzzy matching and a Rust index.
- **Instant answers**: type a calculation, press <kbd>↩</kbd> to copy the result.
- **Web search**: DuckDuckGo, Google, Qwant, Brave Search or Ecosia, opened in your browser.
- **Window management**: halves, quarters, thirds, center, maximize, next display.
- **AI, optional**: ask questions with Claude, Codex or a local Ollama model, or act on the selected text (fix, rephrase, translate, summarize, explain).
- **Agents**: let Claude or Codex work in a folder you choose, with approval prompts and a diff before each file change.
- **Your shortcuts**: global hotkeys, aliases, text snippets and quick links.
- **Your look**: five themes, six accent colors, adjustable text size, window size and transparency.

<div align="center">
<img src="docs/images/windows.png" width="720" alt="Window management commands in Lucarne">
</div>

## Installation

Lucarne is built from source.

**Requirements**

- macOS 15 or later (developed and tested on Apple Silicon only)
- [Xcode](https://developer.apple.com/xcode/) 16 or later
- [Rust](https://rustup.rs)

```sh
git clone https://github.com/Nicnry/Lucarne.git
cd Lucarne
./build.sh
open dist/Lucarne.app
```

Move `dist/Lucarne.app` to `/Applications` to keep it.

The build signs the app with a self-signed certificate, created on first run in `~/Library/Application Support/Lucarne Signing`. It lets macOS permissions survive rebuilds.

> [!IMPORTANT]
> Lucarne is not notarized by Apple. If you run a copy built on another Mac, macOS will block it the first time: open **System Settings > Privacy & Security** and click **Open Anyway**.

## Usage

Press <kbd>⌥ Space</kbd> to open Lucarne, then type.

| Key | Action |
|---|---|
| <kbd>⌥ Space</kbd> | Open or close (configurable) |
| <kbd>↩</kbd> / <kbd>⌘↩</kbd> | Primary / secondary action |
| <kbd>⌘K</kbd> | All actions for the selected item |
| <kbd>⌘Y</kbd> | Preview |
| <kbd>⇥</kbd> | Send what you typed to the AI |
| <kbd>⌘,</kbd> | Settings |

### Filters

Type an alias, or use its shortcut, to search a single kind of result. For example, `doc: invoice`.

| Filter | Alias | Shortcut |
|---|---|---|
| Everything | `all:` | <kbd>⌘1</kbd> |
| Apps | `app:` | <kbd>⌘2</kbd> |
| Documents | `doc:` | <kbd>⌘3</kbd> |
| Images | `img:` | <kbd>⌘4</kbd> |
| Folders | `folder:` | <kbd>⌘5</kbd> |
| Commands | `cmd:` | <kbd>⌘6</kbd> |
| Conversations | `conv:` | <kbd>⌘7</kbd> |
| Clipboard | `clip:` | <kbd>⌘8</kbd> |
| Web | `web:` | <kbd>⌘9</kbd> |

### Choosing an AI

Everything else works without one. To enable AI, install the provider's own tool; Lucarne detects it.

| | [Claude Code](https://code.claude.com/docs/en/setup) | [Codex CLI](https://developers.openai.com/codex/cli) | [Ollama](https://ollama.com/download) |
|---|---|---|---|
| Account | Claude or API key | ChatGPT or API key | None, runs locally |
| Questions and attachments | Yes | Yes (text and PDF) | Yes (text and PDF) |
| Web search | Yes | Questions without attachments | No |
| Agent | Yes | Yes, confined to the folder | No |

## Privacy

- **No direct network access beyond your Mac.** Lucarne's own code only talks to Ollama on `127.0.0.1`.
- **Data leaves only when you act**: through the AI provider's own tool, or through a web search opened in your browser.
- **In memory only**: the file index and the clipboard history, which is off by default.
- **On disk**: settings, usage habits, shortcuts and AI usage counts stay on your Mac. Claude and Codex keep their conversations in their own folders.
- **Transparent**: <kbd>⌘I</kbd> lists what was sent to the AI in a conversation.

Optional macOS permissions are requested when needed. Accessibility is used only for window management and for acting on selected text.

> [!WARNING]
> **Replacing Spotlight is experimental.** This optional setting turns off Spotlight indexing on the internal disk and asks for an administrator password. It can be undone from the same setting. Read the [details (in French)](docs/GUIDE.fr.md#spotlight-et-cache) first.

## Development

| Path | Contents |
|---|---|
| `core/` | Search engine in Rust: disk walk, index, fuzzy matching |
| `Sources/LucarneCore` | Engine bindings, calculator, AI protocols and access rules |
| `Sources/Lucarne` | SwiftUI and AppKit interface |
| `Tests/` | Swift tests |

```sh
./test.sh                  # Rust and Swift tests
LUCARNE_LIVE=1 ./test.sh   # also makes real calls to Claude, using your account
```

Bug reports and pull requests are welcome. Please run `./test.sh` before submitting a change.

## License

Copyright © 2026 Nicnry

Lucarne is free software, released under the [GNU General Public License v3.0](LICENSE). It comes with no warranty.

Lucarne is an independent project, not affiliated with Apple, Anthropic, OpenAI or Ollama.
