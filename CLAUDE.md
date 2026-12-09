# Claude instructions for this repository

@AGENTS.md

## Always route through skills first (mandatory)

Before acting on **any** user request (in any language, Persian included),
run the `skill-router` skill first:

1. Turn the request into English keywords.
2. Run `python3 .claude/skills/skill-router/scripts/find_skills.py "<keywords>"`
   and check `.claude/skills/skill-router/references/catalog.md`.
3. Load the skills that fit (Skill tool) and apply them automatically while
   doing the task. Don't ask the user which skill to use.
4. Say in one line which skills you used (or that none matched).

Skip this only for small talk. A `UserPromptSubmit` hook in
`.claude/settings.json` repeats this reminder on every prompt.

This repo is a **macOS SwiftUI** app: for UI work here, prefer
`hig42-design` and `liquid-glass-swiftui`, not the web or React skills.

## Installed skills

136 third-party skills live in `.claude/skills/` (animation skills are
symlinks into `.claude/vendor/claude-animation-skills/`). Their sources,
prerequisites and API keys are listed in
`.claude/skills/skill-router/references/catalog.md`. Scan new third-party
skills with `skill-inspector` / `skillspector` before adding them.
