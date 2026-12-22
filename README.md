<div align="center">

<img src="website/assets/markowski-logo.png" width="132" alt="Markowski" />

# Markowski

A native macOS workspace for reading and editing Markdown with an AI assistant alongside the document.

</div>

## ✨ What’s New in 1.0.3

- **Go straight to a search result.** Press ⌘F in Editor, Preview or Source. Use ⌘G and ⇧⌘G to move between matches. Find recognizes Persian and Arabic forms of ی and ک, and Preview follows phrases across bold or italic text.
- **Paste photos into chat.** Paste a screenshot or copy image files from Finder. You can also use **Attach → Image**. A photo icon identifies models that accept images. Retrying a request keeps its images.
- **Spend less time waiting in long documents.** Find calculates line numbers in one pass. Source waits for a pause in typing before highlighting Markdown, and the assistant avoids repeated Keychain checks while you type.

### Highlights from 1.0

- 📖 **Read in Persian and English.** Preview uses Vazir for document text, follows the direction of each passage, and keeps block controls within reach when the sidebars are open.
- 📝 **Review AI edits one block at a time.** Select a passage, ask for a change and choose which edits to apply. If you keep typing while the assistant works, Markowski merges independent edits and flags conflicts.
- 🔍 **Zoom the active document.** Use **⌘+** or **⌘=** to zoom in, **⌘−** to zoom out and **⌘0** for actual size in Preview, Editor or Source. Find the other shortcuts under **Help → Keyboard Shortcuts**.
- 📦 **Update in place.** Open **Markowski → Check for Updates…** to download and verify the latest stable installer. macOS Installer updates your copy in Applications.

**[⬇️ Download Markowski for macOS](https://github.com/smSamani/markowski/releases/latest/download/Markowski-Update.pkg)** · [1.0.3 release notes](https://github.com/smSamani/markowski/releases/tag/v1.0.3) · [Product site](https://smsamani.github.io/markowski-site/)

<div align="center">
<img src="website/assets/screens/workspace.png" width="1000" alt="Markowski workspace with visual formatting, document preview, and AI assistant" />
</div>

## One file. Three ways to work.

Markowski keeps ordinary `.md` files at the centre of the experience. Read a polished preview, edit the document visually, or inspect the original Markdown source—without converting your work into a proprietary format.

- **Preview** for calm, publication-ready reading
- **Editor** for direct visual formatting, tables, lists, and mixed RTL/LTR content
- **Source** for the raw Markdown whenever you want full control
- **Autosave** to the file you already own

## An assistant that works with the document

Ask Markowski to summarize, rewrite, find a passage, create a diagram, or carefully edit the open file. Proposed changes stay reviewable, with Undo and Revert available after an agentic edit.

<div align="center">
<img src="website/assets/screens/agent-review-light.png" width="1000" alt="Markowski AI assistant reviewing and applying a document edit" />
</div>

### Smart navigation

Answers can point back to the passage they came from. Open a citation and Markowski moves the document to the matching section—even when the reference belongs to rendered content such as a Mermaid diagram.

<div align="center">
<img src="website/assets/screens/smart-navigation.png" width="1000" alt="Markowski navigating from an AI answer to the relevant document section" />
</div>

### Agentic edits you can trust

The assistant can update the source and refresh the preview as one operation. Applied changes are clearly reported and remain reversible.

<div align="center">
<img src="website/assets/screens/agent-applied-dark.png" width="1000" alt="A completed Markowski agentic edit in dark mode" />
</div>

## Bring the models you already use

Connect Gemini, OpenAI, Anthropic, OpenRouter, Mistral, Groq, xAI, or DeepSeek. Only providers with a saved API key appear in the composer, and you choose which text-capable models are available.

Per-model controls include usage counters, editable token limits, manual or daily reset schedules, and reasoning effort where the provider supports it. API keys are stored in macOS Keychain.

<div align="center">
<img src="website/assets/screens/model-controls.png" width="760" alt="Markowski model settings with token limits and reset schedules" />
</div>

## Built for real Markdown

- Visual headings, lists, task lists, blockquotes, links, images, and tables
- Syntax-highlighted code blocks
- Mermaid diagrams rendered locally
- Persian typography with Vazir and resilient mixed RTL/LTR layout
- Editable source mode with a stable colour system
- PDF, Word, spreadsheet, image, and code attachments for supported models
- Searchable model selector and provider-specific model controls
- No account required and no document upload until you press Send

## Install

1. Download **Markowski-Update.pkg** using the button above.
2. Open the package and follow macOS Installer. The same package handles a first install and an upgrade.
3. Open **Markowski** from Applications.

The app uses an ad-hoc signature. This release has no Apple notarization, so macOS may display a security prompt.

### Requirements

- macOS 14 Sonoma or later
- Apple Silicon or Intel Mac
- An API key only for AI features; reading and editing remain local

## Build from source

```bash
git clone https://github.com/smSamani/markowski.git
cd markowski
xcodebuild -project MarkView.xcodeproj -scheme MarkView -configuration Release build
```

## Windows

The Windows edition is in development and will be released later. **Coming soon.**
