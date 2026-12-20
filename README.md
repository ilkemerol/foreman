<h1 align="center">foreman</h1>
<p align="center">
  <img alt="Claude Code plugin" src="https://img.shields.io/badge/Claude%20Code-plugin-d97757?style=flat-square" />
  <img alt="bash + jq" src="https://img.shields.io/badge/needs-bash%20%2B%20jq-555?style=flat-square" />
</p>

<h3 align="center">The foreman plans. The crew builds.</h3>

<p align="center">
  <img alt="foreman - pixel-art night building site: the foreman holds the plan and sends orders to a crew of pixel agents on the floors, each showing its board stage" src="assets/foreman.svg" width="100%" />
</p>

## What it is

One Claude Code session can do a lot on its own. But when a task has several independent pieces, doing them inline fills the main context with file dumps and test output, runs the pieces one after another, and leaves you trusting the session's own word that each one worked.

foreman is a Claude Code plugin that turns the main session into an orchestrator. Like a foreman on a building site, it reads the plan, splits the work, hands each piece to a crew member and checks the result - but it does not lay bricks itself. The main session plans, spawns subagents, relays between them and verifies what they return; the subagents do the work.

You turn it on with `/foreman on` for the whole session, or run a single task or skill through it with `/foreman <task>`.

## Features

- **The main context stays clean** - every change, even a one-liner, goes to a subagent; the main session keeps only the conclusions.
- **Parallel pieces** - pieces that do not depend on each other are spawned in one message, so they run at the same time; only a real dependency is serialized.
- **Verified results** - an agent's `done` is a claim, not proof. The foreman reads the diff or runs the check before accepting it, and reports what stays not verified.
- **One level deep** - only the main session spawns agents. Agents never spawn agents, never message each other, and report only to the foreman. A hook enforces it.
- **A fitting agent per piece** - locating, small edits, reviews, plans and multi-step work each go to a matching agent type, with a cheaper model and lower effort for mechanical pieces.
- **Agent board** - one table of every agent, its job and its stage (`queued`, `running`, `waiting`, `verifying`, `done`, `failed`), kept in step by hooks.
- **Status line badge** - `[FOREMAN:ON]`, `[FOREMAN:TASK]` or `[FOREMAN:OFF]` with the board's counts.
- **Runs other skills** - `/foreman <skill> <args>` runs a skill with its work going to agents while its user gates and git steps stay with the main session.
- **Survives compaction** - the mode lives in a per-session flag; after a compaction or resume a hook tells the session to re-read the skill and reconcile the board.
- **Live view** - optional [foreman-vision](https://github.com/ilkemerol/foreman-vision-pub) shows each foreman session as a floor of a pixel-art office.
- **Optional tracking** - work that spans sessions can be tracked with [beads](https://github.com/gastownhall/beads) (`bd`).
- **Optional Codex delegation** - with [openai/codex-plugin-cc](https://github.com/openai/codex-plugin-cc) installed, foreman checks Codex at mode-on, asks once whether to delegate, routes suitable pieces to Codex, verifies them like any other agent's work and falls back to Claude on any failure. See [Codex](#codex).

## Quick Start

### Requirements

- [Claude Code](https://docs.anthropic.com/en/docs/claude-code). foreman is a Claude Code plugin and relies on its hooks and subagents.
- `git`, only to install from the repo instead of as a plugin.
- `bash` 3.2 or newer and [`jq`](https://jqlang.github.io/jq/) 1.6 or newer in the shell Claude Code runs hooks in. On Windows that is Git Bash; install `jq` there too.
- Recommended: the [superpowers](https://github.com/obra/superpowers) plugin, for planning, debugging and review skills foreman can run.
- Optional: the [caveman](https://github.com/JuliusBrussee/caveman) plugin (needs Node.js). foreman prefers its `caveman:cavecrew-*` agent types for small pieces and falls back to `Explore` and `general-purpose` without it.
- For the optional live view: Node.js and `curl`, plus foreman-vision itself (see its README).
- For the optional tracking: `bd`. foreman offers to install it when it is needed and you say yes.
- For the optional Codex delegation: the [Codex CLI](https://github.com/openai/codex), signed in, the [codex-plugin-cc](https://github.com/openai/codex-plugin-cc) plugin, and Node.js. Without them foreman says nothing about Codex.

### Install

Ask your agent:

```text
Install foreman by following https://raw.githubusercontent.com/ilkemerol/foreman/main/INSTALL.md
```

[INSTALL.md](INSTALL.md) checks the tools, installs foreman the way you choose, sets up the status line, asks about the worktree base, offers the optional plugins and runs the checks.

There are two ways to install foreman. Pick one: with both on one machine, both load as plugins and every hook runs twice. Paths here say `~/.claude`; foreman honors `CLAUDE_CONFIG_DIR` when it is set.

**As a plugin (recommended).** This repo is its own plugin marketplace:

```sh
claude plugin marketplace add ilkemerol/foreman
claude plugin install foreman@foreman
```

Inside a session the same is `/plugin marketplace add ilkemerol/foreman` and `/plugin install foreman@foreman`. Then restart Claude Code, or run `/reload-plugins`. The hooks come with the plugin and load with it; there is nothing to merge into `settings.json`.

Update with `claude plugin update foreman@foreman`, then `/reload-plugins` or a restart. Third-party marketplaces do not update on their own by default; turn that on under `/plugin` > Marketplaces. Coming from a version before 2.2.0? Run [INSTALL.md](INSTALL.md) step 7 (worktree base). Remove with `claude plugin uninstall foreman@foreman`.

**From the repo.** Clone it into your skills folder and keep it at this path:

```sh
git clone https://github.com/ilkemerol/foreman.git ~/.claude/skills/foreman
```

The clone carries the plugin manifest, so Claude Code loads it as the plugin `foreman@skills-dir`, hooks included; there is nothing to merge into `settings.json`. An older foreman clone merged its hooks into `settings.json`: remove those entries, or every hook runs twice. [INSTALL.md](INSTALL.md) step 4 has a `jq` command that does it.

**Clone the whole repo to that path; do not copy parts of it.** foreman works only as the complete clone at `~/.claude/skills/foreman`. Copying only `SKILL.md` or some of the folders, cloning somewhere else and copying files over, or running `cp -r foreman/* ...` (the `*` skips the hidden `.claude-plugin/` folder) leaves foreman incomplete:

- Without `.claude-plugin/plugin.json`, Claude Code does not load the folder as the plugin `foreman@skills-dir`, so none of foreman's hooks run. Without `hooks/hooks.json` the plugin loads with no hooks. `/foreman` still answers, but with no edit guard (`master-edit-guard`), no guard against nested spawns (`nested-agent-guard`), no board updates (`board-sync`), no agent contract (`subagent-contract`), and no status line copy or recovery after a compaction or resume (`session-start`).
- Without `bin/`, there is no mode flag, no board, no status line badge and no foreman-vision launcher.
- Without `references/`, the rule files `SKILL.md` tells the session to read are missing.

`claude plugin list` must show `foreman@skills-dir` enabled. Update with `git -C ~/.claude/skills/foreman pull --ff-only`, then restart; never by copying files over the clone. Coming from a version before 2.2.0? Run [INSTALL.md](INSTALL.md) step 7 (worktree base).

**Both methods: worktree base.** foreman runs pieces that change the same file in their own git worktree. Claude Code branches those from `worktree.baseRef`, whose default `fresh` starts from `origin/<default-branch>`: such an agent misses your unpushed commits. Set `"worktree": {"baseRef": "head"}` in `~/.claude/settings.json`; a plugin cannot set it. The setting is global: it also changes `claude --worktree` and EnterWorktree in every project. [INSTALL.md](INSTALL.md) step 7 sets it after asking you; without it, `/foreman on` asks once per session whether to set it.

[references/wiring.md](references/wiring.md) lists every piece of wiring.

### Add the status line badge

<p align="center">
  <img alt="foreman status line badges: [FOREMAN:OFF], [FOREMAN:ON], [FOREMAN:ON › 🔄 run:2 | ⏸️ wait:1 | ✅ done:3] and [FOREMAN:TASK › 🔄 run:1]" src="assets/badges.svg" width="100%" />
</p>

[bin/foreman-statusline.sh](bin/foreman-statusline.sh) prints the badge, `[FOREMAN:ON]`, `[FOREMAN:TASK]` or `[FOREMAN:OFF]`, with the board's stage counts, for example `[FOREMAN:ON › 🔄 run:1 | ⏸️ wait:1]`. It is pure bash and reads foreman's per-session files:

- `~/.claude/foreman/state/active-<session id>` - the mode flag, one line: `on` or `task`.
- `~/.claude/foreman/state/board-<session id>` - the agent board, tab-separated: row number, agent id, type, job, stage, note.

foreman does not set the status line for you; a plugin cannot. The plugin's folder changes with every update, so at each session start foreman's hook copies the script to a path that stays put, `~/.claude/foreman/foreman-statusline.sh`. The copy appears after the first session start with foreman installed. This works the same for both install methods.

No status line yet? Set it in `~/.claude/settings.json`:

```json
"statusLine": { "type": "command", "command": "bash ~/.claude/foreman/foreman-statusline.sh", "refreshInterval": 15 }
```

Already have one? Pass it the same JSON input:

```bash
# inside your status line script, after reading Claude Code's JSON input into $input
printf '%s ' "$(printf '%s' "$input" | bash ~/.claude/foreman/foreman-statusline.sh)"
```

### Talk to it

```text
> /foreman on
  Foreman mode is on for this session.

> fix the flaky login test, add dark mode to the settings page, and review the auth module

  # foreman splits this into three independent pieces, spawns three agents in one
  # message, keeps the board up to date, verifies each result, then reports the
  # outcome, what it verified, and any decision that is still yours.

> /foreman off
```

## Commands

```
/foreman on               orchestrator mode on for this session
/foreman off              mode off
/foreman status           show the mode and the agent board
/foreman <task>           run one task in orchestrator mode
/foreman <skill> <args>   run a skill in orchestrator mode (e.g. my-skill 123)
```

- `/foreman` with no arguments prints the usage and does nothing else.
- `on` lasts until `off`. `/clear` starts a new session id, so the mode ends there.
- A one-shot (`<task>` or `<skill> <args>`) shows `[FOREMAN:TASK]` and stays open across the called skill's gates and your answers. It ends when the skill has no step left, the task is done, or you drop it.
- As a plugin its full name is `/foreman:foreman`; use that when another skill named `foreman` takes `/foreman`.
- The first word is treated as a skill only when it exactly matches one of your installed skills; an ordinary verb such as `run` or `loop` followed by a sentence is a task.

## How It Works

```
                    you
                     │  the ask, answers, decisions
                     ▼
 ┌────────────────────────────────────────────┐
 │ foreman (the main session)                 │
 │ splits the task · spawns · relays · checks │
 │ keeps the agent board                      │
 └──┬───────────────────┬─────────────────┬───┘
    │ one Agent call per piece, independent pieces in one message
    ▼                   ▼                 ▼
 ┌─────────┐       ┌─────────┐       ┌─────────┐
 │ agent 1 │       │ agent 2 │  ...  │ agent N │   one piece each
 └────┬────┘       └────┬────┘       └────┬────┘
      └─ done | blocked | needs-decision | needs-agent | needs-info ─► foreman
```

### The rules

- **The foreman does not do the work.** It talks with you, reads what it needs to split, route and verify, runs tests, lands worktree commits, and runs the git steps and user gates of a skill it orchestrates. Every edit of the work goes to an agent.
- **The crew reports only to the foreman.** When an agent needs another agent or information another piece owns, it returns `needs-agent` or `needs-info`. The foreman spawns that agent or gets the answer and sends it back with `SendMessage`, which resumes the agent with its context intact.
- **A status, not a story.** Every agent returns one status first: `done`, `blocked`, `needs-decision`, `needs-agent` or `needs-info`, then the details and any follow-ups it noticed outside its ask.
- **Each piece gets a fitting agent:**

  | Piece | Agent type |
  |-------|-----------|
  | Find where something is / map code | `caveman:cavecrew-investigator` or `Explore` |
  | Edit confined to 1-2 files, nothing to run | `caveman:cavecrew-builder` or `general-purpose` |
  | Review a diff or file | `caveman:cavecrew-reviewer` or `general-purpose` |
  | Design an implementation plan | `Plan` |
  | Multi-step work, 3+ files, shell, tests, commits, research | `general-purpose` |
  | A piece routed to Codex (Codex mode on) | `codex:codex-rescue` |

- **Same file, two agents** - they run one after another, or each in its own git worktree, landed by fast-forward or cherry-pick. A worktree starts from your local HEAD only with `worktree.baseRef` set to `head` (see [Install](#install)).
- **Confirmations** - a push, a delete, an external send, or a commit no plan scheduled is confirmed with you first, one action at a time.

### Agent board

Every spawned agent gets a row; every status change moves it. Hooks add the row when an agent is spawned, set it `running` on start or resume and `verifying` when it stops; the foreman moves it to `waiting`, `done` or `failed`. `/foreman status` prints it:

```
| # | Agent | Type | Job | Stage | Note |
|---|-------|------|-----|-------|------|
| 1 | a1b2c3 | general-purpose | fix flaky login test | 🔍 verifying | |
| 2 | d4e5f6 | caveman:cavecrew-builder | dark mode toggle | ✅ done | tests pass |
| 3 | 0718aa | caveman:cavecrew-reviewer | review auth module | ⏸️ waiting | needs-decision: scope |
```

[bin/foreman-state.sh](bin/foreman-state.sh) is the only writer of the flag and the board.

### Hooks

| Hook | Event | What it does |
|------|-------|--------------|
| [nested-agent-guard.sh](hooks/nested-agent-guard.sh) | PreToolUse | While the mode is on, denies a subagent's `Agent`, `SendMessage`, `Workflow`, `CronCreate`, `RemoteTrigger`, `EnterWorktree` and `Monitor` calls and orchestration skills, and tells it which status to return instead. The main session is never blocked. |
| [master-edit-guard.sh](hooks/master-edit-guard.sh) | PreToolUse | While the mode is on, denies the main session's `Edit`, `Write` and `NotebookEdit` outside the Claude config folder, the session scratchpad and a repo's `.superpowers/sdd/` (the SDD controller's ledger). Subagents are never blocked. |
| [board-sync.sh](hooks/board-sync.sh) | PostToolUse, SubagentStart, SubagentStop, Stop | Keeps the board rows in step with the foreman's agents. At the end of the main session's turn, sends it back once to close rows still in `verifying`. |
| [subagent-contract.sh](hooks/subagent-contract.sh) | SubagentStart | Gives every agent the standing contract in [references/agent-contract.md](references/agent-contract.md): its boundaries and return statuses. |
| [session-start.sh](hooks/session-start.sh) | SessionStart | Removes flags, boards and Codex session state idle for 14 days; copies the status line script to `~/.claude/foreman/` when it is missing or changed; after a compaction or resume, re-injects the mode so the session re-reads the skill and reconciles the board. |

They are listed in [hooks/hooks.json](hooks/hooks.json), which Claude Code loads for both install methods. All hooks fail open: on unreadable input they do nothing.

## foreman-vision

[foreman-vision](https://github.com/ilkemerol/foreman-vision-pub) is a live view in the browser. Every Claude Code session becomes a floor of a small office building; each subagent walks to a desk, waits in the waiting room when it needs you, and heads to the Done lounge when it finishes. With foreman on, the floor also shows the board's jobs, notes and stages.

foreman starts and stops it for you at two moments, through [bin/foreman-vision.sh](bin/foreman-vision.sh):

- **Mode turns on** - if foreman-vision is installed but stopped, foreman asks whether to start it, then gives you the URL. If it is already running, you just get the URL.
- **Mode turns off** - if no other foreman session uses it, foreman asks whether to stop it; otherwise it only offers to hide this session's floor.

foreman finds foreman-vision either way it is installed: a clone wired through hooks in `~/.claude/settings.json`, or the foreman-vision plugin. If foreman-vision is not installed, foreman says nothing about it.

## Tracking with beads

For work that spans sessions, or when you ask for it, foreman can track the pieces with [beads](https://github.com/gastownhall/beads) (`bd`): an epic for the task, one issue per piece, dependencies, claims and closes. It needs a plan folder, never writes to a repo's own `.beads/`, and asks before installing `bd`. Details: [references/beads.md](references/beads.md).

## Codex

When the Codex CLI and the [codex-plugin-cc](https://github.com/openai/codex-plugin-cc) plugin are installed and signed in, foreman can hand suitable pieces to Codex through the plugin's `codex:codex-rescue` agent: implementation with a known file list and acceptance criteria, tests, and mechanical refactors. Design, ambiguous work, wide changes, security and the acceptance decision stay on Claude; Codex can add a second review and diagnose bugs (below).

- **Preflight and one question** - at mode-on foreman checks the CLI, the plugin and the sign-in, then asks once per session whether to delegate. If Codex is not installed it says nothing. It never installs Codex or signs you in.
- **Write probe** - after you say yes to Codex, before the first implementation piece it hands to Codex, foreman runs one small real Codex task in a scratch repo under `~/.claude/foreman/probe/` to see whether Codex can write files (at most 150 seconds; it uses your Codex quota). The result is cached per Codex and plugin version, so it runs again only after an update. Saying no never runs Codex or spends quota.
- **Verified, then accepted** - Codex's `done` is checked like any agent's: changed paths against the allowed files, the tests run by foreman, and a review. A rejected round is retried one tier higher; when the rounds run out, the changes are reverted and a Claude agent takes the piece.
- **Fallback to Claude** - usage limits, a lost sign-in, sandbox errors and timeouts move work to Claude, with one notice per state change.
- **Hands off your Codex setup** - foreman never passes sandbox or approval flags and never writes `~/.codex/config.toml` or a project's `.codex/`.

In Codex mode a task whose combined diff reaches 3 files or 100 changed lines also gets one read-only Codex second review before the report, and a bug hunt goes to a read-only Codex diagnosis whose cause foreman reproduces and checks before the fix is routed as a new piece. Both are skipped when the remaining Codex quota is below the threshold or cannot be read. Every routing decision, result and quota read is appended to `~/.claude/foreman/codex-log.jsonl` (kept after `/foreman off`); `foreman-codex.sh stats [--days N]` summarizes it.

Optional settings and the full rules: [references/codex.md](references/codex.md). So far the integration was tested live on Windows only.

## Tests

From the installed plugin's folder (`installPath` in `claude plugin list --json`), or from any clone of this repo:

```sh
bash eval/check.sh
```

[eval/check.sh](eval/check.sh) runs deterministic checks for the flag, the board, the status line badge and the hooks against a throwaway config folder; it touches nothing real. The routing checks read the matchers in the shipped [hooks/hooks.json](hooks/hooks.json). The badge checks run [bin/foreman-statusline.sh](bin/foreman-statusline.sh), or the script in `STATUSLINE`. The Codex checks use a stand-in Codex CLI, plugin and model catalog from [eval/fixtures/codex/](eval/fixtures/codex/) and never read the real `~/.codex`. A full run takes about 3.5 minutes.

[eval/SCENARIOS.md](eval/SCENARIOS.md) lists the behavior scenarios a script cannot test - how the model acts under the skill - to run by hand in a fresh session.

## Repository layout

- [.claude-plugin/](.claude-plugin/) - `plugin.json` (the plugin) and `marketplace.json` (this repo as its own marketplace).
- [SKILL.md](SKILL.md) - the skill itself: modes, rules, the master's job, the board.
- [references/one-shot.md](references/one-shot.md) - `/foreman <task>` and `/foreman <skill> <args>` runs.
- [references/called-skills.md](references/called-skills.md) - orchestrating another skill: whose work, whose gates.
- [references/agent-contract.md](references/agent-contract.md) - the standing contract every agent gets.
- [references/beads.md](references/beads.md) - optional beads tracking.
- [references/codex.md](references/codex.md) - optional Codex delegation.
- [references/wiring.md](references/wiring.md) - hooks, status line and state files.
- [bin/](bin/) - `foreman-state.sh` (flag and board), `foreman-statusline.sh` (badge), `foreman-vision.sh` (live view), and `foreman-codex.sh` with its helpers `codex-models.mjs` and `codex-usage.mjs` (Codex).
- [hooks/](hooks/) - `hooks.json` (Claude Code loads it for both install methods) and the five hooks above.
- [eval/](eval/) - `check.sh`, `SCENARIOS.md` and the Codex test fixtures in `fixtures/codex/`.
- [assets/](assets/) - the README pictures, `foreman.svg` and `badges.svg`, and the stdlib Python scripts that draw them (`banner.py`, `badges.py`).

## Contributing

Bug reports and ideas are welcome in the [issue tracker](https://github.com/ilkemerol/foreman/issues). Pull requests are open to collaborators only, so GitHub won't let you open one from a fork.

## License

[MIT](LICENSE)
