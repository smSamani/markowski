#!/usr/bin/env python3
"""Rank installed Claude skills against a task description.

Usage:
  python3 find_skills.py "build a landing page with glass navbar"   # top matches
  python3 find_skills.py --all                                      # list every skill
  python3 find_skills.py -n 15 "3d model of a chair, export to unity"

Searches, in order: <project>/.claude/skills, ~/.claude/skills, and any
directory in $SKILL_ROUTER_EXTRA_DIRS (colon-separated). Pass English
keywords: translate the user's request (e.g. Persian) to English first.
"""
import argparse
import math
import os
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve()
PROJECT_SKILLS = HERE.parents[2]  # .claude/skills

# Small synonym map so short queries still hit the right descriptions.
SYNONYMS = {
    "website": ["web", "page", "landing", "site", "html"],
    "landing": ["website", "page", "hero"],
    "ui": ["interface", "component", "design", "frontend", "screen"],
    "design": ["ui", "visual", "style", "layout"],
    "logo": ["brand", "wordmark", "icon", "favicon", "identity"],
    "brand": ["logo", "identity"],
    "icon": ["logo", "svg", "favicon"],
    "svg": ["vector", "icon", "logo", "figure"],
    "animation": ["motion", "animate", "reel", "video", "anim"],
    "motion": ["animation", "animate"],
    "reel": ["video", "animation", "short"],
    "video": ["reel", "animation", "render"],
    "explainer": ["reel", "animation", "kurzgesagt"],
    "3d": ["blender", "model", "mesh", "sculta", "three"],
    "model": ["mesh", "3d", "blender"],
    "game": ["unity", "unreal", "godot", "asset", "genre"],
    "glass": ["liquid", "translucent"],
    "ios": ["swiftui", "apple", "iphone", "hig"],
    "macos": ["swiftui", "apple", "appkit", "hig", "mac"],
    "swiftui": ["swift", "apple", "ios", "macos"],
    "apple": ["hig", "swiftui", "ios", "macos"],
    "review": ["audit", "critique", "qa", "check"],
    "audit": ["review", "quality", "security"],
    "refactor": ["simplest", "simplify", "bloat", "review"],
    "code": ["coding", "refactor", "dev", "engineering"],
    "agent": ["agentic", "ai", "tool", "approval", "trace"],
    "ai": ["agent", "chat", "llm", "assistant"],
    "chat": ["ai", "composer", "assistant"],
    "dashboard": ["kpi", "chart", "saas", "analytics"],
    "chart": ["graph", "dashboard", "plot"],
    "security": ["scan", "vulnerability", "malicious", "inspect"],
    "skill": ["skills", "inspect"],
    "copy": ["reanimate", "recreate", "reverse"],
    "map": ["route", "journey"],
}

STOP = set("a an the and or of to for with in on at by is it this that be as from use when user asks".split())


def tokens(text):
    return [t for t in re.findall(r"[a-z0-9][a-z0-9+#.-]*", text.lower()) if t not in STOP and len(t) > 1]


def parse_skill(path):
    try:
        text = path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    m = re.match(r"^---\s*\n(.*?)\n---", text, re.S)
    front = m.group(1) if m else ""
    name = re.search(r"^name:\s*(.+)$", front, re.M)
    desc = re.search(r"^description:\s*(.+?)(?=^\w[\w-]*:|\Z)", front, re.M | re.S)
    body = text[m.end():] if m else text
    headings = " ".join(re.findall(r"^#+\s+(.+)$", body, re.M)[:12])
    return {
        "name": (name.group(1).strip().strip("\"'") if name else path.parent.name),
        "desc": re.sub(r"\s+", " ", desc.group(1)).strip().strip("\"'>|- ") if desc else "",
        "headings": headings,
        "path": str(path.parent),
    }


def collect():
    dirs = [PROJECT_SKILLS, Path.home() / ".claude" / "skills"]
    dirs += [Path(p) for p in os.environ.get("SKILL_ROUTER_EXTRA_DIRS", "").split(":") if p]
    seen, out = set(), []
    for d in dirs:
        if not d.is_dir():
            continue
        for f in sorted(d.glob("*/SKILL.md")):
            s = parse_skill(f)
            if s and s["name"] not in seen and s["name"] != "skill-router":
                seen.add(s["name"])
                out.append(s)
    return out


def rank(skills, query):
    q = tokens(query)
    expanded = {}
    for t in q:
        expanded[t] = max(expanded.get(t, 0), 1.0)
        for s in SYNONYMS.get(t, []):
            expanded[s] = max(expanded.get(s, 0), 0.5)
    n = len(skills)
    docs = []
    for s in skills:
        name_t = tokens(s["name"].replace("-", " "))
        desc_t = tokens(s["desc"])
        head_t = tokens(s["headings"])
        docs.append((s, name_t, desc_t, head_t))
    df = {}
    for _, a, b, c in docs:
        for t in set(a + b + c):
            df[t] = df.get(t, 0) + 1
    results = []
    for s, name_t, desc_t, head_t in docs:
        score = 0.0
        for t, w in expanded.items():
            idf = math.log(1 + n / (1 + df.get(t, 0)))
            hits = 3 * name_t.count(t) + desc_t.count(t) + 0.5 * head_t.count(t)
            # prefix match (animate ~ animation)
            if not hits and len(t) >= 5:
                hits = 0.5 * sum(1 for x in name_t + desc_t if x.startswith(t[:5]))
            score += w * idf * math.log(1 + hits)
        if score > 0:
            results.append((score, s))
    results.sort(key=lambda x: -x[0])
    return results


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("query", nargs="*")
    ap.add_argument("-n", type=int, default=8)
    ap.add_argument("--all", action="store_true")
    a = ap.parse_args()
    skills = collect()
    if a.all or not a.query:
        for s in skills:
            print(f"- {s['name']}: {s['desc'][:160]}")
        print(f"\n{len(skills)} skills")
        return
    res = rank(skills, " ".join(a.query))
    if not res:
        print("No installed skill matches. Check references/catalog.md for non-skill tools.")
        return
    top = res[0][0]
    for score, s in res[: a.n]:
        rel = "strong" if score >= 0.6 * top else "weak"
        print(f"{score:6.2f} [{rel}] {s['name']}\n        {s['desc'][:220]}")


if __name__ == "__main__":
    sys.exit(main())
