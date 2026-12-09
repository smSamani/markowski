# Skill & tool catalog

Curated map: task → which installed skills to use, plus what each needs.
`find_skills.py` searches the live skill list. This file holds judgment the
search can't see: good combinations, prerequisites, and non-skill tools.

## Task → skills

| Task | Primary | Pair with | Notes |
|---|---|---|---|
| New website / landing page | `hallmark` | `unslop` (final pass), `21st-ui-reference` | hallmark only for *new* designs unless named |
| Polish / de-AI an existing page | `unslop` | `21st-ui-review` | unslop: 9-step rebuild per screen |
| Production UI in an existing web project | `21st-ui-build` | `21st-ui-reference`, `21st-cli-use` | 21st skills need the 21st API key |
| Compare UI directions | `21st-ui-explore` | — | needs 21st API key |
| UI design QA / accessibility | `21st-ui-review` | `hig42-design` for Apple-style | |
| React design system | `astryx` | — | React 19+, `npx @astryxdesign/cli init` |
| AI product / agent UI (chat, traces, approvals, tool calls) | `affectui` | `21st-ui-build` | shadcn registry, React |
| Interactive isometric line figures | `hairline-create`, `hairline-adopt` | — | `@lucasmarkes/hairline` |
| Logo, brand mark, favicon | `logo-design` | — | 1,400+ SVG reference library bundled |
| Liquid Glass on the web | `liquid-glass-web` | `liquid-glass-tailwind` only if Tailwind v4 | Chromium-only refraction; others fall back to blur |
| Liquid Glass in SwiftUI (iOS/macOS 26–27) | `liquid-glass-swiftui` | `hig42-design` | |
| Any SwiftUI / AppKit / macOS / iOS UI | `hig42-design` | `liquid-glass-swiftui` | **this repo (MarkView) is macOS SwiftUI** |
| Code change, "keep it simple" | `ponytail` | — | |
| Code review of a change | `ponytail-review` | built-in `code-review`, `security-review` | |
| Whole-repo audit | `ponytail-audit` | `ponytail-debt` | |
| Is this skill / MCP safe? | `skill-inspector` | `skillspector` CLI | run before installing third-party skills |
| Recreate an animation you saw | `reanimate` | — | needs Bun ≥ 1.1; downloads ffmpeg + Chromium on first run |
| Reel / explainer without footage | see Animation below | — | |
| Read X/Reddit/YouTube/GitHub/Bilibili without API | `agent-reach` | — | `pip install agent-reach`; read-only |
| Product/launch video from a repo | `21st-video` | — | needs 21st MCP |
| 3D part / CAD-ish mesh fast (no Blender) | `sculta` | — | formerly Forma; `npx -y -p sculta-3d sculta-mcp` or `forma-3d`; STEP output is faceted only |
| Full 3D asset pipeline in Blender | `blender-director` | specialist Blender skills below | needs Blender + BlenderMCP addon + `uv` |

### Animation (claude-animation-skills, vendored in `.claude/vendor/claude-animation-skills`)
`zach-d-films` / `zach-3d-films` (3D "what if" explainer), `minimalistic-graphics`,
`stick-figure`, `breakdown` (exploded view), `map-route`, `graph` (animated
stat), `low-poly` (PS1/N64), `minecraft` (voxel), `kurzgesagt` (space
explainer), `dan-koe` (B/W line art).
Needs ffmpeg, Node 18+, Python 3.9+. Run once per machine:
`bash .claude/vendor/claude-animation-skills/kit/setup.sh` (add `--voice` for TTS, ~1 GB).

### Blender (94 skills from arjun988/blender-skills)
Start with `blender-director`, which chains the specialists: `blender-modeler`,
`hard-surface`, `prop-artist`, `character-artist`, `creature-artist`,
`environment-artist`, `vehicle-artist`, `vegetation-artist`, `sculpting`,
`retopology`, `uv-workflow`, `materials`, `texture-workflow`, `lookdev`,
`hair-groom`, `cloth-sim`, `physics-sim`, `vfx-fx`, `lighting`,
`camera-cinematography`, `rendering`, `compositing`, `animation`, `rigging`,
`geometry-nodes`, `procedural-modeling`, `scene-assembly`, `set-dressing`,
`asset-optimization`, `lod-pipeline`, `collision-proxy`, `qa-review`,
`export-pipeline`, `unity-export`, `unreal-export`, `godot-export`, plus ~55
style, mood, genre and world packs (`*-style`, `*-mood`, `genre-*`, `*-worlds`).
Prereqs: (1) install `uv`; (2) install the BlenderMCP addon in Blender;
(3) in Blender press `N`, open **BlenderMCP**, click **Connect to Claude**;
(4) restart the agent. **Save the .blend file first**: the skills run real
code in Blender.

## Prerequisites & keys

| Needs | Skills / tools | How |
|---|---|---|
| 21st.dev API key | `21st-*` skills, 21st Magic MCP | key from https://21st.dev/mcp, then `npx @21st-dev/cli@latest init --client claude` |
| Lupa account (paid credits after 200 free) | Lupa MCP (image → 3D) | claude.ai → Customize → Connectors → Add custom connector → `https://mcp.lupa.art/mcp` |
| OpenRouter key | OpenRouter API | https://openrouter.ai: free models are limited |
| Blender + BlenderMCP | all Blender skills | see above |
| Nvidia GPU, ~16 GB VRAM | Unlimited-SVG (Baidu) local | otherwise use the browser demo: https://huggingface.co/spaces/baidu/Unlimited-SVG. Uses `trust_remote_code`: isolate it |
| Bun ≥ 1.1 | `reanimate` | `curl -fsSL https://bun.sh/install \| bash` |

## Not skills: libraries & services (use inside a project when relevant)

**React UI libraries:** BoardUI (dashboards, data viz) https://github.com/BoardUI/boardui ·
Bencho (playful interactions + sounds) https://github.com/cabralorenzo/bencho ·
React Bits (animated text/effects) `npx shadcn@latest add @react-bits/BlurText-TS-TW` ·
Animate UI `npm install @animate-ui/react motion` ·
Skiper UI `npx shadcn add @skiper-ui/skiper40` (no public GitHub) ·
Uiverse https://github.com/uiverse-io/galaxy ·
Watermelon UI https://ui.watermelon.sh.
Pick: AI/agent UI → affectUI or BoardUI · landing page → React Bits ·
animate an existing dashboard → Animate UI.

**Inspiration / prompts:** https://60fps.design (real app screens) ·
GetLayers https://getlayers.ai (website prompt library) ·
arXivisual https://arxivvisual.org (arXiv paper → animated explainer).

**Image → SVG:** Baidu Unlimited-SVG (see prerequisites).

**Desktop apps (not usable by Claude directly):** Friction (motion graphics),
OpenToonz, Pencil2D, Synfig (2D animation), Theatre.js (web motion, npm),
SVG.js (npm), Effekseer (particles), OpenVDB (volumes), Natron (compositing),
FreeMoCap (markerless mocap).

**Security:** NVIDIA SkillSpector CLI:
`uv tool install --python 3.13 git+https://github.com/NVIDIA/skillspector.git`,
then `skillspector scan <dir> --recursive --no-llm`.
