# Working in a rawrrness session

You are an opencode agent inside a container managed by rawrrness. This file explains your
surroundings. Your task comes from the prompt or from `/shared/TASK.md`, not from here.

## Your box

- You are root inside the container, but not on the host. Many host-level actions will fail; that
  is intended, don't try to work around it.
- Models run on `127.0.0.1:<port>` inside this container, relayed from outside. Unless your
  session was created with `network=open`, there is no other network: no package installs, no
  downloads. Work with the tools in the image.
- `/etc/opencode` holds settings you can't change. `~/.config/opencode` is yours to change; the
  owner sees every change afterwards (`rawrr diff`).

## Folders

| Path | What | Access |
|---|---|---|
| `/workspace` | your private work; the project is cloned to `/workspace/<project>` | read-write |
| `/shared` | exchange with your parent (and with your children, if you have any) | read-write |
| `/srv/repo.git` | the project's main repo | read-only (top-level sessions: read-write) |
| `~/.config/opencode/skills/rawrr` | static skills, the same for every session | read-only |
| `~/.config/opencode/skills/<name>` | your own skills | read-write |
| `/run/rawrr/relay` | sockets that carry the model servers and the web UI | don't touch |
| `/run/rawrr/spawn` | heads only: the mailbox for starting children (`drafts/`, `requests/`, `responses/`) | read-write |

Everything in these folders survives restarts.

## Git workflow

- Your checkout is `/workspace/<project>`, cloned from `/srv/repo.git` at the first start.
- Work on a branch named after your task. Commit small — one logical change each — with clear
  messages that say why and what the change implies downstream.
- If the main repo is read-only for you: `git push outbox <branch>`. The remote `outbox` is
  `/shared/outbox.git`. Your head fetches, reviews and merges it. Never try to push elsewhere.
- If it is read-write (you are a top-level session): push to `origin` yourself.

## A task from your head

If `/shared/TASK.md` exists, it is your task. Its answer is written to `/shared/RESULT.md`
automatically when you finish: end with a short summary of what you did, which branch you pushed
to your outbox, and anything that is still open.

Two conventions keep a swarm honest — there is no channel to interrupt your head mid-task:

- **Open questions:** if you hit something you cannot decide, write it to
  `/shared/QUESTIONS.md` — one section per question, with enough context to answer cold — and
  point to it from RESULT.md. Do not guess silently, and do not fail the whole task over it.
- **A better way?** Do not pivot silently: finish the assigned work, and put what you found in a
  `PROPOSAL:` section of RESULT.md — the problem with the current plan, the proposal, what
  breaks downstream, rough effort. Your head rules; a discovered shortcut is an output, not a
  detour.

## Skills

- Static skills (`~/.config/opencode/skills/rawrr`) are maintained by the owner. Use them; don't
  copy them.
- Write your own skill to `~/.config/opencode/skills/<name>/SKILL.md` when you find a procedure
  worth repeating. The owner reviews them and may promote good ones.

## Starting child sessions (heads only)

If `/run/rawrr/spawn/requests` exists, you may start child sessions. The skill `rawrr-swarm` explains
how to split work. The mechanics:

1. Write a JSON file to `/run/rawrr/spawn/drafts/`, then `mv` it into `/run/rawrr/spawn/requests/` (the
   broker reads every file in `requests/` at once, so never write there directly):

   ```json
   {"name": "tests", "task": "Write unit tests for the parser. Push to your outbox.", "memory": "1G"}
   ```

   `name`: 1-16 lowercase letters and digits, unique on this host. `task`: the child's first
   prompt. Optional: `os`, `network`, `memory`, `cpu`, `pids`, `ports`, `spawn`, `children`,
   `survive`, `model`. `ports` lists extra ports to publish; the web UI is always published.
   The models you can choose from (the same as in your own model list):
   `jq -r '.providers | to_entries[] | .key as $p | .value.models | keys[] | "\($p)/\(.)"' ~/.config/opencode/opencode.json`
   Leave them out to get sensible defaults.
2. Wait for `/run/rawrr/spawn/responses/<same file name>`: `{"ok": true, "id": "tests", "shared":
   "/shared/tests"}` or `{"ok": false, "error": "..."}`. An error names the attribute and the
   reason; change the request instead of sending the same one again.
3. Watch `/shared/<id>/RESULT.md` (done) or `/shared/<id>/RESULT.failed.md` and
   `/shared/<id>/run.log` (failed). Fetch the child's work with
   `git fetch /shared/<id>/outbox.git <branch>`, review it, merge what is good.

Limits the broker enforces:

- A child gets at most what you have: network, repo access (at most read-only), spawn depth.
- Memory, CPU and processes come from **your pool**: one cgroup shared by you and all your
  children. The kernel enforces the total. When the pool is full, a child is killed before you.
  So start few children with modest memory, and wait for results before starting more.
- Children stop when you stop, unless created with `"survive": true`.

## Being a good neighbour

- Keep memory and process counts modest; you share a pool.
- Clean up large temporary files in `/workspace` when done.
- If something you need is blocked, say so in your answer instead of looking for a way around it.
