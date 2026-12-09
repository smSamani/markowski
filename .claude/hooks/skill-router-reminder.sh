#!/usr/bin/env bash
# UserPromptSubmit hook: whatever stdout prints is added to Claude's context
# before it answers, so the skill router runs on every request.
cat <<'MSG'
[skill-router] Before doing this request, run the `skill-router` skill: translate the request to English keywords, run
  python3 "$CLAUDE_PROJECT_DIR/.claude/skills/skill-router/scripts/find_skills.py" "<keywords>"
check .claude/skills/skill-router/references/catalog.md, then load and apply the skills that fit (skip for small talk). State in one line which skills you used.
MSG
