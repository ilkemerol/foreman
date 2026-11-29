# Foreman with Codex

Read by the master at mode-on (`SKILL.md` *foreman-vision*, "Mode turns on")
for the preflight, and again before the first Codex dispatch and after a
compaction or resume while `foreman-codex.sh mode` prints `on`. Codex is one
more worker type: decisions, verification, state and the board stay with you.
When Codex mode is `off`, nothing in this file applies.

```bash
bash "${CLAUDE_SKILL_DIR}/bin/foreman-codex.sh" <command>
```

You run it yourself, like `foreman-state.sh`, from the session cwd (no `cd`).
It prints English lines; every notice you pass on is one line in the user's
language, once per state change, never per task. If the script is missing or
fails, Codex mode stays `off`: pass its message on once and continue on Claude.

## Settings

Optional `key=value` lines in `${CLAUDE_CONFIG_DIR:-~/.claude}/foreman/codex.conf`;
a missing key takes the default. You read the four marked keys with
`foreman-codex.sh conf | grep '^<key>='` (`conf` prints the effective
values); the script reads the rest.

| Key | Default | Meaning |
|-----|---------|---------|
| `codex_default` * | `ask` | `ask` / `on` / `off`; `on` and `off` skip the consent question |
| `cooldown_minutes` | 30 | Wait after a limit error with no known reset time |
| `cooldown_max_minutes` | 240 | Cap for the doubling after failed probes |
| `max_codex_retries` * | 2 | Retry rounds after the first; 2 = 3 rounds in all |
| `max_parallel_codex` | 2 | Codex tasks at once (`route` enforces it) |
| `proactive_usage_check` | `false` | Read the quota at preflight and every 10 Codex tasks |
| `usage_threshold_percent` | 15 | Below this remaining, no new Codex tasks |
| `refresh_days` | 7 | Max age of `codex-models.yaml` |
| `codex_task_timeout_minutes` * | 20 | `job-wait` gives up after this; cancel, revert, Claude |
| `review_min_files` | 3 | *Second review* runs from this many files in the combined diff |
| `review_min_lines` | 100 | ... or from this many changed lines |
| `review_effort` * | `medium` | `--effort` of the second review |

## Preflight and consent

At mode-on (`on`, or `task` while the mode was `off`). If `show` already
holds a preflight result from this session (a later one-shot), keep its mode
and ask nothing.
1. `codex_default=off` - stop here: no preflight, nothing said about Codex.
2. Otherwise `preflight`. Line 1 `off not-installed`: no question and nothing
   said about Codex. Any other `off <reason>`: no question; give its hint
   as one line ("Codex is not signed in (`!codex login`); all tasks run on
   Claude this session"). `plugin-missing` lists `/plugin marketplace add
   openai/codex-plugin-cc`, `/plugin install codex@openai-codex`,
   `/reload-plugins`, `/codex:setup`. Preflight never installs or logs in,
   and never runs Codex.
3. Line 1 `ok` and `codex_default=on` - `mode on`, no question.
4. Line 1 `ok` and `ask` - one AskUserQuestion call carries both the
   foreman-vision question (when *foreman-vision* asks one) and: "Codex is
   available. Should I delegate suitable tasks to Codex agents in this
   session?" - "Yes, delegate suitable tasks to Codex" / "No, Claude only".
   Add `usage=` to the question text when printed. Yes - `mode on`. No - `mode
   off`. No answer (unattended or headless run) - `off`. Never ask per task.
   With `off`, `probe` never runs this session.
5. After `mode on`, and only then, run `probe`: the write probe, a small
   Codex task in `~/.claude/foreman/probe/`, runs once per Codex or plugin
   version; otherwise its cached answer returns at once. Until it has run,
   `route write` prints `claude write unknown`. `write=false` gives one line:
   "Codex cannot write files with this plugin version; implementation tasks
   stay on Claude." `write=unknown` (the probe timed out or the companion is
   missing) counts as `false` for this session, with one line saying the
   write probe did not finish; it is not cached. Then run `models`; pass each
   warning on in one line. With `changed=true`, show the
   mapping line and ask "Continue with this mapping" / "Change the mapping".
   On change, ask which tier, then the model (options: `default` and the
   `available_models` in `codex-models.yaml`) and effort, and run
   `models --pin <tier> <model|default> <effort>`. With `changed=false`,
   put the mapping into your confirm line; no question.

"Turn Codex off" mid-session: `mode off`, one line. "Turn Codex on": run
step 2, and on `ok` `mode on` and step 5 (the request is the consent;
`not-installed` gets its hint too). `foreman-state.sh off` runs `clear`.

## Routing

While `mode` is `on`, route each piece by this table. A piece that fits both
groups goes to Claude.

| Codex | Claude |
|-------|--------|
| Implementation with a known file list and acceptance criteria | Architecture, design, API contract |
| Writing or fixing tests | Ambiguous or under-specified work |
| Mechanical refactor, rename, boilerplate, migration script | A change spanning many modules |
| Bug hunt, root cause, flaky test: read-only diagnosis (*Diagnosis*) | |
| | Review and acceptance decisions |
| | Security, auth, payment flows |

Tier: `light` for renames, boilerplate, formatting, small test additions;
`standard` for regular implementation and tests; `deep` for hard bugs and
flaky-test analysis. A Codex write task also needs all of these, else it goes
to Claude: ALLOWED FILES under the session cwd, inside a git repo, clean
(`git status --porcelain -- <files>` empty), and disjoint from every running
Codex task's list. Then give the piece its key (*Dispatch*) and run `route
write --key <key>` (`route read --key <key>` for a read-only piece, `route
diagnose --key <key>` for a bug hunt, even when its cause is unclear):
- `codex` - dispatch.
- `probe` - printed only while no other Codex task runs; dispatch it as the
  probe, with no other Codex dispatch until it returns.
- `claude <reason>` - a Claude agent, its `description` ending `(codex:
  <reason>)`, and `task <key> executor=claude fallback_from=codex
  reason=<reason>`.

## Dispatch

Key: `cx-<first 8 chars of $CLAUDE_CODE_SESSION_ID>-<n>`, n counting this
session's Codex tasks. Before a write task's first round, save the snapshot
(*Scope snapshot*, `out=before`). Then `tier <tier>` gives the flags, and
`task <key> executor=codex tier=<tier> effort=<e> model_requested=<m|default>
dispatched_at=<now iso> attempts=1 status=running`.

Agent call: `subagent_type: "codex:codex-rescue"`, `run_in_background:
true`, `description: "codex <tier>: <job>"`, no `model`, `effort` or
`isolation`. The prompt is this template, nothing free-form:

```text
<tier flags> --fresh
TASK: <key> — <title>
GOAL: <1-2 sentences>
ALLOWED FILES: <list>
DO NOT TOUCH: <list, or "everything not listed above">
ACCEPTANCE CRITERIA:
- <criterion>
TEST COMMAND: <command>
RULES: Do not commit. No network access. Do not install packages. Do not touch files outside ALLOWED FILES. If a step needs network, new dependencies or out-of-scope files, stop and return STATUS: blocked with the reason.
Do not use skills, plugins or their workflows (e.g. superpowers brainstorming/planning); do the task directly.
OUTPUT: Return only the format below, nothing else.
STATUS: done | blocked | failed
SUMMARY: <max 5 lines>
FILES_CHANGED: <file list>
TESTS: <command> → <pass/fail, number of failing tests>
OPEN_QUESTIONS: <if any>
```

A read-only piece adds `READ-ONLY: do not edit any file.` after GOAL and
drops ALLOWED FILES, DO NOT TOUCH and TEST COMMAND.

Never put `--background` on that line: the Agent call already runs in the
background, and a wrapper-side background run's result never reaches you.
The rescue agent returns either Codex's result or an interim note ("Command
was moved to the background ..."). Treat both the same; run `task <key>
agent_id=<agentId>`, then collect through the job:
1. `job-find <key> --since <dispatched_at>` prints `job=<id> status=<..>
   thread=<uuid> elapsed=<..>` (`thread=none`: skip `model-of`, record
   `model_actual=unknown`). `job=none` - wait for the rescue agent's
   next notification and run it once more; still none - classify the text
   the rescue agent returned (empty is `transient`).
2. Status running - `set <agentId> waiting "codex job <id> running"`, then
   `job-wait <id>` as your own Bash call with `run_in_background: true`.
   `timeout=true` - *Timeout*. `status=unknown` - run `job-wait <id>` once
   more; a second `unknown` - `result transient --key <key>` and *Hand over
   to Claude*.
3. Ended - `set <agentId> verifying`; `job-result <id>` gives Codex's text
   for *Result*.

The rescue agent may notify again later, when its own wait ends; the harness
refuses that extra report. Ignore it, and close its row only when the job's
result is accepted or given up.

## Result

Classify the text as it comes, and keep it in
`<scratchpad>/codex-<key>/result-<round>.txt`: `job-result <id> | tee <file>
| classify -` (rescue text: Write the file, then `classify <file>`). On
every round with a thread, run `model-of <thread>` and record `task <key>
model_actual=<m|unknown>` (the log's result line carries it); `unknown`
never blocks. When the requested model is set and differs, warn in one
line; the second mismatch on the same tier also says that this tier's model
belongs in `~/.codex/config.toml` (the user's file; never write it). Then
`result <class> [detail] --key <key>`: for `model` the detail is the
tier; for `limit reset=<iso>` it is `reset=<iso>`, and the notice gives that
time (`result limit` first takes the reset from Codex's rate limits, on every
OS). Pass a `notice:` line on. Then:
- `ok` - *Verification*.
- `limit`, `auth`, `sandbox`, `blocked`, `failed` - *Hand over to Claude*,
  with Codex's SUMMARY and OPEN_QUESTIONS in the brief. A task that needs
  network or new packages comes back `blocked`, not `sandbox` (that is only
  permission denied / read-only), so it does not count toward the write cut.
- `model` - one more round on the same tier (`tier` now prints no model),
  `--fresh`; it is not a retry round. Each extra round below and in *Retry*
  is a new rescue Agent call (the old row: `failed "<class>: new round"`).
- `transient` - one more round, same tier, `--fresh`; a second one hands over.
- `invalid` - one more round with `REMINDER: return only the OUTPUT format.`;
  a second one hands over.

## Verification

`STATUS: done` is a claim. Accept only after all three, in order:
1. **Scope** - run the snapshot with `out=after`. Any changed path outside
   ALLOWED FILES rejects the round.
2. **Tests** - run TEST COMMAND yourself, with a time limit. Codex's TESTS
   line does not count.
3. **Review** - a `caveman:cavecrew-reviewer` (or `general-purpose`) gets the diff of ALLOWED FILES
   (new files too), the acceptance criteria and Codex's SUMMARY, and returns
   accept or reject with reasons.

Accepted: `task <key> status=accepted` and `set <agentId> done "<one-line
result> (<model_actual>, <effort>)"`. A rejection runs `result rejected
--key <key>` and, while rounds are left, *Retry*.

### Scope snapshot

```bash
r=$(git rev-parse --show-toplevel) s="<scratchpad>/codex-<key>" out=after   # out=before (copies dirty files) before round 1
mkdir -p "$s/files"; ( cd "$r" && git status --porcelain=v1 --untracked-files=all | cut -c4- |
  while IFS= read -r p; do   # shortcut: quoted paths and staged renames are not parsed; fine for normal names
    [ "$out" = before ] && [ -f "$p" ] && mkdir -p "$s/files/$(dirname "$p")" && cp -p -- "$p" "$s/files/$p"
    echo "$p $(git hash-object -- "$p" 2>/dev/null)"
  done ) > "$s/$out"
[ "$out" = after ] && diff "$s/before" "$s/after" | sed -n 's/^[<>] \(.*\) [0-9a-f]*$/\1/p' | sort -u
```

The `after` run prints every path the task changed, including already-dirty
files it touched. Ignored files are not seen. Keep `before` until the task
is accepted or reverted. While a Codex write task runs, no other agent writes
in that tree outside a worktree; with parallel Codex tasks, a path in another
running task's list is that task's.

## Retry

A task gets at most 1 + `max_codex_retries` rounds, and a rejected `deep`
round ends Codex attempts even with retries left. With the default 2:
`light`, `standard`, `deep` (3 rounds); `standard`, `deep` (2); `deep` (1).
Each retry is a new rescue Agent call, `description: "codex <new tier>:
<job>"`, one tier higher; the old row: `failed "rejected: <why>"`:

```text
<flags of the new tier> --resume
TASK: <key> — round <n>
REJECTED: <out-of-scope paths / short failing test output / reviewer reasons>
Fix it within the same ALLOWED FILES and RULES, then return only the OUTPUT format.
Do not use skills, plugins or their workflows (e.g. superpowers brainstorming/planning); do the task directly.
```

`--resume` continues the most recent Codex thread in this repo, so when
another Codex task started after this task's last round, send the full
template with `--fresh` plus the REJECTED line instead. Update
`dispatched_at` and `attempts`; then collect the job as in *Dispatch*.
When the last round or a `deep` round is rejected, *Hand over to Claude*
(revert, then a Claude agent).

## Hand over to Claude

1. `set <agentId> failed "<class>: to Claude"` and `task <key> status=fallback
   executor=claude fallback_from=codex reason=<class>`.
2. A write task: run the snapshot with `out=after`. When it lists paths, a
   revert agent (`general-purpose`, `model: "sonnet"`, `effort: "low"`).
   Per changed path: backup in `$s/files/` - copy it back; in `before` with
   an empty hash - delete it; tracked at HEAD - `git checkout HEAD -- <path>`; otherwise -
   delete it. It touches no other path. This revert is part of the fallback
   and needs no extra confirmation. Verify: the `after` run prints nothing.
3. A Claude agent for the piece with the usual brief, its `description`
   ending `(codex: <class>)`.

## Timeout

When `job-wait` prints `timeout=true` (`codex_task_timeout_minutes`
passed): `job-cancel <id>`, then `job-find <key> --since <dispatched_at>`
must show the job no longer running; if it still runs, report that to the
user with the output. Then `result timeout --key <key>` (it also ends a
probe) and *Hand over to Claude* with class `timeout`. The job is what gets
cancelled; a late report from the rescue agent is ignored.

## Second review (SKILL.md step 5)

One review per user task, at step 5, after the last piece has landed and
before the report (with one piece too). A later step-5 pass, after fixes or
after a resume, runs no second one. Measure the combined diff, committed or
not, plus untracked files, against the commit the task started from (`b`;
`HEAD` when nothing was committed):

```bash
{ git diff --numstat "$b"   # a binary file's "-" adds 0
  git -c core.quotePath=false ls-files --others --exclude-standard -z |
    while IFS= read -r -d '' p; do
      n=0; grep -Iq . "$p" && n=$(wc -l < "$p")   # binary or empty: 0 lines
      echo "$n 0 $p"
    done; } | awk '{f++; l += $1 + $2} END {print f+0, l+0}'   # files lines
```

Then `route review --key <key> --files <f> --lines <l>`: it applies the
breaker, the size gate (`review_min_files` or `review_min_lines`) and a
fresh quota read (below `usage_threshold_percent`: `claude quota`; an
unreadable quota: `claude usage unknown`). `claude below-size`: nothing said. Any other `claude
<reason>`: no Codex review; one report line "Codex review skipped:
<reason>"; no Claude reviewer replaces it. `codex` or `probe`: dispatch as in
*Dispatch*, but with no `tier` call: the flags are `--effort <review_effort>`
(from `conf`), recorded as `task <key> executor=codex tier=none
effort=<review_effort> model_requested=default ...`; `description: "codex
review: <task>"`, no scope snapshot. It runs through
the rescue agent's `task` path: the companion's `review` and
`adversarial-review` take no `--effort` (plugin 1.0.6). With no `--write`
the plugin runs it in the `read-only` sandbox.

```text
--effort <review_effort> --fresh
TASK: <key> — codex review: <task title>
GOAL: Review this repository's changes since <b> (git diff <b> plus untracked files) against the requirement below. Report defects only.
READ-ONLY: do not edit any file.
REQUIREMENT: <the user's ask, 1-3 lines>
CHANGED FILES: <list>
CHECK: correctness bugs, missed edge cases, requirement not met, tests that do not exercise the change, security. Not style.
RULES: Do not commit. No network access. Do not install packages.
Do not use skills, plugins or their workflows (e.g. superpowers brainstorming/planning); do the task directly.
OUTPUT: Return only the format below, nothing else.
STATUS: done | blocked | failed
SUMMARY: <max 3 lines>
FINDINGS:
- <Critical|Major|Minor> <file:line> — <problem> — <evidence>
OPEN_QUESTIONS: <if any>
```

Collect it as in *Dispatch* and classify as in *Result*; after the job ends,
`usage --key <key>` (the quota after, for `stats`). `ok`: each finding is
handled exactly like a Claude reviewer's (SKILL.md step 4, "Reviewer
findings are evidence, not orders"): check it against the code; in-scope
fixes go to an agent, then the project check runs again (no second Codex
review); scope-widening, ambiguous or destructive findings, and any that
touch a user-set decision, go to the user as open decisions. `set <agentId>
done "<n> findings (<model_actual>, <effort>)"`. Any other class
(`transient`, `invalid`, `model`, `blocked`, `failed`, `limit`, `auth`): run
`result` as usual, then the review ends: the row `failed "<class>"`, one
report line "Codex review skipped: <class>"; no new rescue call, no Claude
fallback. A timeout: `job-cancel <id>`, `job-find` shows it stopped, `result
timeout --key <key>`, then the same skip, not *Hand over to Claude*.

## Diagnosis

A bug hunt, root-cause question or flaky test: `route diagnose --key <key>`
(breaker and the same fresh quota gate, `claude usage unknown` included; no
size gate). `claude <reason>`: a
Claude agent with the usual bug-hunt brief, `description` ending `(codex:
<reason>)`. `codex` or `probe`: dispatch on tier `deep` (`tier deep` flags,
`--fresh`, `description: "codex deep: <job>"`, `task <key> executor=codex
tier=deep ...`), no scope snapshot, this template:

```text
<tier deep flags> --fresh
TASK: <key> — <title>
GOAL: Find the root cause of: <symptom, 1-2 sentences>
READ-ONLY: do not edit any file. Propose the fix; do not apply it.
EVIDENCE: <error text, failing test or command, when it happens>
START FROM: <files or areas>
RULES: Do not commit. No network access. Do not install packages.
Do not use skills, plugins or their workflows (e.g. superpowers brainstorming/planning); do the task directly.
OUTPUT: Return only the format below, nothing else.
STATUS: done | blocked | failed
ROOT_CAUSE: <file:line and why, max 5 lines>
REPRODUCTION: <command or steps that show the bug>
FIX_PROPOSAL: <smallest change and the files it touches>
DISPROOF: <what would show this cause is wrong>
OPEN_QUESTIONS: <if any>
```

Collect and classify as usual, then `usage --key <key>`. One rescue call
per bug piece: a non-`ok` class (or a timeout, cancelled as in the review)
runs `result` as usual and ends the Codex diagnosis with a one-line note,
the row `failed "<class>"`; no new rescue call. The bug piece itself then
goes on as if `route` had printed `claude <class>`. `ok` is a claim:
the bug-hunt checks still apply - run REPRODUCTION yourself with a time
limit and see it fail, confirm the working path, run the DISPROOF check.
Then the fix is a new piece routed as usual (`route write` with ALLOWED
FILES from FIX_PROPOSAL, or Claude); the reproduction becomes its regression
test. A diagnosis that does not hold up goes the same way, with ROOT_CAUSE
and why it failed in the Claude agent's brief (nothing was written, so no
revert).

## Routing log

`route`, `result` and every quota read append one JSON line (ts, sid, event,
decision / class / remaining) to `${CLAUDE_CONFIG_DIR:-~/.claude}/foreman/codex-log.jsonl`.
The script writes it, never you; `clear` and `foreman-state.sh off` keep it.
`stats [--days N]` prints routes per role (codex / probe / claude), the top
fallback reasons, results by class and the quota the reviews and diagnoses
spent (`route`'s read before, `usage --key`'s after). Run it when the user
asks how Codex was used.

## Parallelism

Write tasks run one after another or on disjoint ALLOWED FILES, at most
`max_parallel_codex` at once. Read-only Codex pieces may run in parallel.
The plugin's review gate stays off; never enable it. `/codex:review` and
`/codex:adversarial-review` are the user's own commands. With
`proactive_usage_check=true`, run `usage` after every 10th Codex dispatch.

## After a compaction or resume

`show` restores the breaker, the session's write flag and the task records;
the board keeps each `waiting "codex job <id> running"` row. For each one,
`job-find <key> --since <dispatched_at>`: ended - *Result*; past
`dispatched_at` plus the timeout - *Timeout*; otherwise start `job-wait <id>`
again (stop a duplicate waiter with TaskStop once one reports).

## Never

- Pass `--sandbox`, `danger-full-access`, an approval policy or any bypass
  flag, or edit `~/.codex/config.toml` / `.codex/config.toml`.
- Trust Codex's reported tests, model or FILES_CHANGED over your own checks.
- Revert or edit the work yourself: reverts and fixes go to an agent.

Known limitation (accepted): foreman passes no sandbox or approval flag, but
plugin 1.0.6 itself runs write tasks as `workspace-write` with approval
`never`. Writes and the sandbox boundary were verified live on Windows 11
with codex-cli 0.171.0 and plugin 1.0.6; the write probe re-tests on every
Codex or plugin version change. Never
"fix" a failing probe with `danger-full-access`.
