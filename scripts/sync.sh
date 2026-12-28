#!/usr/bin/env bash
# Pull the playbook and copy it into Claude Code's user config (~/.claude).
# Runs from a SessionStart hook (silent unless something changed) or by hand.
#   bash scripts/sync.sh            pull + install
#   bash scripts/sync.sh --no-pull  install only
# Installs (real files, no symlinks, so it works on Windows, WSL, macOS and in Cowork):
#   rules/    → ~/.claude/rules/playbook/        (always-on core.md + path-scoped rules)
#   skills/*  → ~/.claude/skills/<name>/          (tracked in .playbook-manifest)
#   three skills from github.com/matthummel-pa/skills → ~/.claude/skills/<name>/
#   commands/ → ~/.claude/commands/pb/           (/pb:ship, /pb:fix, /pb:plan, /pb:review, /pb:new-project, /pb:new-theme, /pb:dev)
#   agents/   → ~/.claude/agents/playbook/
#   hooks/    → ~/.claude/hooks/playbook/
set -uo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
dest="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
stamp="$dest/.playbook-version"
manifest="$dest/.playbook-manifest"

no_pull=0
force=0
for arg in "$@"; do
  case "$arg" in
    --no-pull) no_pull=1 ;;
    --force) force=1 ;;
  esac
done

if [ "$no_pull" -eq 0 ]; then
  # Never block a session: short timeout, fast-forward only, ignore network errors.
  if command -v timeout >/dev/null 2>&1; then
    timeout 20 git -C "$repo" pull --ff-only --quiet >/dev/null 2>&1 || true
  else
    GIT_HTTP_LOW_SPEED_LIMIT=1000 GIT_HTTP_LOW_SPEED_TIME=10 git -C "$repo" pull --ff-only --quiet >/dev/null 2>&1 || true
  fi
fi

# Public skills live in their own repo. Only the ones named here are installed.
public_url="${PLAYBOOK_SKILLS_URL:-https://github.com/matthummel-pa/skills.git}"
public_dir="$dest/.playbook-public-skills"
public_skills="seo-improvement doc-references token-discipline"

# Both pulls share one time budget, so copying still fits in the 30-second hook limit.
net_git() {
  local left=$((22 - SECONDS))
  [ "$left" -ge 3 ] || return 1
  if command -v timeout >/dev/null 2>&1; then
    timeout "$left" git "$@" >/dev/null 2>&1
  else
    GIT_HTTP_LOW_SPEED_LIMIT=1000 GIT_HTTP_LOW_SPEED_TIME=10 git "$@" >/dev/null 2>&1
  fi
}

mkdir -p "$dest"
if [ ! -d "$public_dir/.git" ]; then
  # First run clones even with --no-pull, because install.sh needs the files.
  net_git clone --quiet --depth 1 "$public_url" "$public_dir" || true
elif [ "$no_pull" -eq 0 ]; then
  net_git -C "$public_dir" pull --ff-only --quiet || true
fi

public_head=none
[ -d "$public_dir/.git" ] && public_head="$(git -C "$public_dir" rev-parse --short HEAD 2>/dev/null || echo none)"

# The stamp covers both repos, so a change in either one reinstalls.
head="$(git -C "$repo" rev-parse --short HEAD 2>/dev/null || echo unknown)+$public_head"
[ -f "$stamp" ] && [ "$(cat "$stamp")" = "$head" ] && [ "$force" -eq 0 ] && exit 0

mkdir -p "$dest/rules" "$dest/skills" "$dest/commands" "$dest/agents" "$dest/hooks"

replace_dir() { # $1 source, $2 target
  rm -rf "$2"
  [ -d "$1" ] && cp -R "$1" "$2"
}

replace_dir "$repo/rules"        "$dest/rules/playbook"
replace_dir "$repo/commands/pb"  "$dest/commands/pb"
replace_dir "$repo/agents"       "$dest/agents/playbook"
replace_dir "$repo/hooks"        "$dest/hooks/playbook"
# A CRLF hook script fails on its shebang.
sed -i 's/\r$//' "$dest/hooks/playbook/"*.sh 2>/dev/null || true
chmod +x "$dest/hooks/playbook/"*.sh 2>/dev/null || true

# Skills sit one level deep, so remove only the ones this playbook installed last time.
if [ -f "$manifest" ]; then
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    # Offline with no clone yet: keep the public skills already installed.
    case " $public_skills " in
      *" $name "*) [ -f "$public_dir/skills/$name/SKILL.md" ] || continue ;;
    esac
    rm -rf "${dest:?}/skills/$name"
  done < "$manifest"
fi
: > "$manifest"
for dir in "$repo"/skills/*/; do
  name="$(basename "$dir")"
  rm -rf "${dest:?}/skills/$name"
  cp -R "$dir" "$dest/skills/$name"
  echo "$name" >> "$manifest"
done

missing=""
for name in $public_skills; do
  if [ -f "$public_dir/skills/$name/SKILL.md" ]; then
    rm -rf "${dest:?}/skills/$name"
    cp -R "$public_dir/skills/$name" "$dest/skills/$name"
    echo "$name" >> "$manifest"
  elif [ -d "$dest/skills/$name" ]; then
    echo "$name" >> "$manifest"
  else
    missing="$missing $name"
  fi
done

echo "$head" > "$stamp"
# One line only, so a session start costs almost nothing in context.
echo "Playbook rules updated to ${head%+*} ($(git -C "$repo" log -1 --format=%s 2>/dev/null))."
[ -z "$missing" ] || echo "Not installed (could not reach the public skills repo):$missing. The next session retries."
