# Static skills

Every folder here is an opencode skill (`<name>/SKILL.md` with `name` and `description` in the
front matter). The whole folder is mounted read-only into every session at
`~/.config/opencode/skills/rawrr/`, so a change here reaches all sessions at their next start.

Sessions write their own skills next to it, in `~/.config/opencode/skills/<name>/`. To promote
one, look at it with `rawrr diff <id>`, copy it here and commit it.

| Skill | For |
|---|---|
| `rawrr-swarm` | Heads: splitting work across child sessions, reviewing and merging their outboxes. |
| `swarm-templates` | Heads and children: copy-paste formats — questions, proposals, result summaries, builder/breaker prompts, commit style. |
