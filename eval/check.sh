#!/usr/bin/env bash
# Deterministic checks for foreman's flag, agent board, status line badge and
# hooks. Runs against a throwaway CLAUDE_CONFIG_DIR; touches nothing real.
# Usage: bash eval/check.sh (from the repo root, or with any path to it)

here="$(cd "$(dirname "$0")/.." && pwd -P)" # -P: an inherited C:/ PWD would survive a relative cd
statusline="${STATUSLINE:-$here/bin/foreman-statusline.sh}"
export CLAUDE_CONFIG_DIR
CLAUDE_CONFIG_DIR=$(mktemp -d) || exit 1
trap 'rm -rf "$CLAUDE_CONFIG_DIR"' EXIT
s="$CLAUDE_CONFIG_DIR/foreman/state"
mkdir -p "$s"
sid=eval-sess
f="$s/active-$sid"
b="$s/board-$sid"
pass=0 fail=0

check() { # name expected actual
  if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL $1: expected [$2] got [$3]"; fi
}
badge() {
  printf '{"session_id":"%s","model":{"display_name":"M"},"cwd":"/tmp"}' "$1" | bash "$statusline" |
    sed $'s/\033\\[[0-9;]*m//g' | grep -o 'FOREMAN:[A-Z]*' | head -n1
}
fullbadge() {
  printf '{"session_id":"%s","model":{"display_name":"M"},"cwd":"/tmp"}' "$1" | bash "$statusline" |
    sed $'s/\033\\[[0-9;]*m//g' | LC_ALL=C grep -o '\[FOREMAN:[^]]*\]' | head -n1
}
flag() { CLAUDE_CODE_SESSION_ID=$sid bash "$here/bin/foreman-state.sh" "$@" 2>/dev/null; }
start() { printf '{"session_id":"%s","source":"%s"}' "$sid" "$1" | bash "$here/hooks/session-start.sh"; }
guard() { printf '%s' "$1" | bash "$here/hooks/nested-agent-guard.sh"; }

# Status line badge
printf on > "$f";          check "badge on" "FOREMAN:ON" "$(badge $sid)"
printf task > "$f";        check "badge task" "FOREMAN:TASK" "$(badge $sid)"
printf 'task\nx' > "$f";   check "badge extra line" "FOREMAN:TASK" "$(badge $sid)"
printf 'evil$(x)' > "$f";  check "badge invalid" "FOREMAN:OFF" "$(badge $sid)"
rm -f "$f";                check "badge missing" "FOREMAN:OFF" "$(badge $sid)"
printf on > "$f";          check "badge other session" "FOREMAN:OFF" "$(badge other)"
                           check "badge no session id" "FOREMAN:OFF" "$(badge '')"

# Flag script
rm -f "$f"
flag task; check "task from off" "task" "$(flag get)"
flag end;  check "end removes task" "off" "$(flag get)"
flag on;   flag task; check "task keeps on" "on" "$(flag get)"
flag end;  check "end keeps on" "on" "$(flag get)"
flag off;  check "off" "off" "$(flag get)"
CLAUDE_CODE_SESSION_ID= bash "$here/bin/foreman-state.sh" on 2>/dev/null
check "no session id exits 1" "1" "$?"

# Agent board
flag on
check "empty board" "(no agents on the board)" "$(flag show)"
check "add prints 1" "1" "$(flag add general-purpose 'auth fix')"
check "add prints 2" "2" "$(flag add cavecrew-reviewer 'review #1' running)"
flag agent 1 a3f2c9d8e7b6
flag set 1 running
flag set 2 waiting $'needs-agent:\tfresh | review'
check "show row 1, full id" "| 1 | a3f2c9d8e7b6 | general-purpose | auth fix | 🔄 running |  |" "$(flag show | sed -n 3p)"
check "note sanitized" "| 2 | - | cavecrew-reviewer | review #1 | ⏸️ waiting | needs-agent: fresh / review |" "$(flag show | sed -n 4p)"
check "badge counts" "[FOREMAN:ON › 🔄 run:1 | ⏸️ wait:1]" "$(fullbadge $sid)"
flag set 1 bogus;          check "bad stage rejected" "2" "$?"
flag set 9 done;           check "missing row rejected" "2" "$?"
flag agent 9 x;            check "agent on missing row rejected" "2" "$?"
flag add general-purpose;  check "add without job rejected" "2" "$?"
flag add Plan x bogus;     check "add with bad stage rejected" "2" "$?"
flag set 1 done 'wrote C:\temp\new.md in D:\repo\new-api'
check "backslashes kept literally" "| 1 | a3f2c9d8e7b6 | general-purpose | auth fix | ✅ done | wrote C:\temp\new.md in D:\repo\new-api |" "$(flag show | sed -n 3p)"
check "board still two rows" "2" "$(wc -l < "$b" | tr -d ' ')"
check "done counted" "[FOREMAN:ON › ⏸️ wait:1 | ✅ done:1]" "$(fullbadge $sid)"
flag set 2 failed "gave up"
check "failed counted" "[FOREMAN:ON › ✅ done:1 | ❌ fail:1]" "$(fullbadge $sid)"
flag set 2 verifying
check "verifying counted" "[FOREMAN:ON › 🔍 check:1 | ✅ done:1]" "$(fullbadge $sid)"
flag set 2 waiting
flag prune
check "prune keeps unfinished" "1" "$(wc -l < "$b" | tr -d ' ')"
check "numbering continues" "3" "$(flag add Explore 'map config')"
flag task
check "task badge counts" "[FOREMAN:ON › ⏳ queue:1 | ⏸️ wait:1]" "$(fullbadge $sid)"
flag off; flag task; flag add Plan design running >/dev/null
check "task badge with counts" "[FOREMAN:TASK › 🔄 run:1]" "$(fullbadge $sid)"
flag off
check "off clears board" "no" "$([ -e "$b" ] && echo yes || echo no)"
flag task; flag add Plan design >/dev/null; flag end
check "end clears task board" "no" "$([ -e "$b" ] && echo yes || echo no)"
flag on; flag add Plan design >/dev/null; flag task; flag end
check "end keeps on board" "yes" "$([ -e "$b" ] && echo yes || echo no)"
flag off
flag on
for i in 1 2 3 4 5 6 7 8 9 10; do flag add Explore "job $i" >/dev/null & done; wait
check "parallel adds get unique rows" "10 10" "$(cut -f1 "$b" | sort -u | wc -l | tr -d ' ') $(wc -l < "$b" | tr -d ' ')"
check "lock released" "no" "$([ -e "$b.lock" ] && echo yes || echo no)"
mkdir "$b.lock"; touch -t 202001010000 "$b.lock"
check "stale lock broken" "11" "$(flag add Explore late)"
flag off

# SessionStart hook
flag on
check "re-inject names the skill dir" "yes" "$(start compact | jq -r '.hookSpecificOutput.additionalContext' | grep -qF "\${CLAUDE_SKILL_DIR} in it is $here)" && echo yes || echo no)"
check "compact re-injects" "yes" "$(start compact | jq -r '.hookSpecificOutput.additionalContext | test("Foreman mode is .on.") | if . then "yes" else "no" end')"
check "resume re-injects" "yes" "$(start resume | jq -r 'if .hookSpecificOutput.additionalContext then "yes" else "no" end')"
check "startup silent" "" "$(start startup)"
check "clear silent (new session id)" "" "$(start clear)"
touch -t 202001010000 "$f"
check "resumed old session keeps its flag" "yes" "$(start resume | jq -r 'if .hookSpecificOutput.additionalContext then "yes" else "no" end')"
flag off
check "no flag silent" "" "$(start compact)"
old="$s/active-old"; new="$s/active-new"; oldb="$s/board-old"
touch -t 202001010000 "$old" "$oldb"; touch "$new"; start startup >/dev/null
check "stale flag deleted" "no" "$([ -e "$old" ] && echo yes || echo no)"
check "stale board deleted" "no" "$([ -e "$oldb" ] && echo yes || echo no)"
check "fresh flag kept" "yes" "$([ -e "$new" ] && echo yes || echo no)"
sl="$CLAUDE_CONFIG_DIR/foreman/foreman-statusline.sh"
check "status line copied" "yes" "$(cmp -s "$here/bin/foreman-statusline.sh" "$sl" && echo yes || echo no)"
touch -t 202001010000 "$sl"; start startup >/dev/null
check "unchanged status line copy left alone" "$sl" "$(find "$sl" -mtime +14)"
printf 'old' > "$sl"; start startup >/dev/null
check "changed status line copy replaced" "yes" "$(cmp -s "$here/bin/foreman-statusline.sh" "$sl" && echo yes || echo no)"
rm -rf "$CLAUDE_CONFIG_DIR/foreman"; start startup >/dev/null
check "status line copy creates its dir" "yes" "$(cmp -s "$here/bin/foreman-statusline.sh" "$sl" && echo yes || echo no)"
mkdir -p "$s"

# Nested-agent guard
sub=$(printf '{"session_id":"%s","agent_id":"a1","tool_name":"Agent"}' "$sid")
main=$(printf '{"session_id":"%s","tool_name":"Agent"}' "$sid")
flag on
check "subagent denied" "deny" "$(guard "$sub" | jq -r '.hookSpecificOutput.permissionDecision')"
check "main allowed" "" "$(guard "$main")"
check "bad input fails open" "" "$(guard 'not json')"
flag task
check "subagent denied in task" "deny" "$(guard "$sub" | jq -r '.hookSpecificOutput.permissionDecision')"
flag off
flag end
check "subagent allowed when off" "" "$(guard "$sub")"
# Subagent calls beyond Agent/Task: messaging, workflows, schedules,
# orchestration skills. Other skills stay allowed.
call() { # tool [skill] [agent id]
  jq -nc --arg s "$sid" --arg t "$1" --arg k "${2:-}" --arg a "${3:-}" \
    '{session_id: $s, tool_name: $t, tool_input: {skill: $k}} + (if $a == "" then {} else {agent_id: $a} end)'
}
decision() { guard "$1" | jq -r '.hookSpecificOutput.permissionDecision // empty'; }
flag on
check "subagent SendMessage denied" "deny" "$(decision "$(call SendMessage '' a1)")"
check "subagent Workflow denied" "deny" "$(decision "$(call Workflow '' a1)")"
check "subagent CronCreate denied" "deny" "$(decision "$(call CronCreate '' a1)")"
check "subagent SDD skill denied" "deny" "$(decision "$(call Skill superpowers:subagent-driven-development a1)")"
check "subagent foreman skill denied" "deny" "$(decision "$(call Skill foreman a1)")"
check "subagent other skill allowed" "" "$(decision "$(call Skill superpowers:writing-plans a1)")"
check "main SendMessage allowed" "" "$(decision "$(call SendMessage)")"
check "main SDD skill allowed" "" "$(decision "$(call Skill superpowers:subagent-driven-development)")"
# Each denied tool gets its own reason.
reason() { guard "$1" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty'; }
has() { case "$2" in *"$1"*) echo yes ;; *) echo "no: $2" ;; esac; } # phrase text
check "Agent reason" "yes" "$(has 'do not spawn agents. Stop' "$(reason "$(call Agent '' a1)")")"
check "Task reason" "yes" "$(has 'do not spawn agents. Stop' "$(reason "$(call Task '' a1)")")"
check "SendMessage reason" "yes" "$(has 'do not message other agents' "$(reason "$(call SendMessage '' a1)")")"
check "Workflow reason" "yes" "$(has 'do not start workflows' "$(reason "$(call Workflow '' a1)")")"
check "CronCreate reason" "yes" "$(has 'needs-decision: <what should run, when>' "$(reason "$(call CronCreate '' a1)")")"
check "RemoteTrigger reason" "yes" "$(has 'needs-decision: <what should run, when>' "$(reason "$(call RemoteTrigger '' a1)")")"
check "subagent Monitor denied" "deny" "$(decision "$(call Monitor '' a1)")"
check "Monitor reason" "yes" "$(has 'background watchers' "$(reason "$(call Monitor '' a1)")")"
check "main Monitor allowed" "" "$(decision "$(call Monitor)")"
check "EnterWorktree reason" "yes" "$(has 'isolation: worktree' "$(reason "$(call EnterWorktree '' a1)")")"
check "Skill reason names skill" "yes" "$(has 'orchestration skills (subagent-driven-development)' "$(reason "$(call Skill superpowers:subagent-driven-development a1)")")"
check "fallback reason" "yes" "$(has 'start workflows/schedules/worktrees' "$(reason "$(call Other '' a1)")")"
flag off
# The matchers in the shipped hooks/hooks.json route these tools to the hooks.
settings="${SETTINGS:-$here/hooks/hooks.json}"
routed_ev() { # event hook-script tool; an entry without a matcher matches everything
  jq -r --arg e "$1" --arg h "$2" '.hooks[$e][]? | select(any(.hooks[]; .command | contains($h))) | .matcher // ".*"' "$settings" | tr -d '\r' |
    while IFS= read -r m; do [[ $3 =~ ^($m)$ ]] && echo yes; done | head -n1
}
routed() { routed_ev PreToolUse "$@"; } # hook-script tool
for t in Agent Task SendMessage Workflow CronCreate RemoteTrigger EnterWorktree Skill Monitor; do
  check "guard routes $t" "yes" "$(routed nested-agent-guard.sh $t)"
done
check "guard skips TaskCreate" "" "$(routed nested-agent-guard.sh TaskCreate)"
for t in Edit Write NotebookEdit; do
  check "edit guard routes $t" "yes" "$(routed master-edit-guard.sh $t)"
done
check "edit guard skips Read" "" "$(routed master-edit-guard.sh Read)"
check "board-sync routes PostToolUse Agent" "yes" "$(routed_ev PostToolUse board-sync.sh Agent)"
check "board-sync skips PostToolUse Bash" "" "$(routed_ev PostToolUse board-sync.sh Bash)"
check "board-sync on SubagentStart" "yes" "$(routed_ev SubagentStart board-sync.sh x)"
check "board-sync on SubagentStop" "yes" "$(routed_ev SubagentStop board-sync.sh x)"
check "board-sync on Stop" "yes" "$(routed_ev Stop board-sync.sh x)"
check "contract on SubagentStart" "yes" "$(routed_ev SubagentStart subagent-contract.sh x)"

# Master edit guard
medit() { # path [tool] [agent id]
  jq -nc --arg s "$sid" --arg p "$1" --arg t "${2:-Edit}" --arg a "${3:-}" \
    '{session_id: $s, tool_name: $t, tool_input: (if $t == "NotebookEdit" then {notebook_path: $p} else {file_path: $p} end)}
     + (if $a == "" then {} else {agent_id: $a} end)' |
    bash "$here/hooks/master-edit-guard.sh" | jq -r '.hookSpecificOutput.permissionDecision // empty'
}
cfgwin=$CLAUDE_CONFIG_DIR; command -v cygpath >/dev/null && cfgwin=$(cygpath -w "$CLAUDE_CONFIG_DIR")
flag on
check "master repo edit denied" "deny" "$(medit 'C:\work\repo\src\a.ts')"
check "master unix path denied" "deny" "$(medit '/home/u/repo/src/a.ts' Write)"
check "master notebook denied" "deny" "$(medit 'C:\work\repo\nb.ipynb' NotebookEdit)"
check "master config dir allowed" "" "$(medit "$cfgwin\projects\x\memory\m.md")"
check "master scratchpad allowed" "" "$(medit 'C:\Users\U\AppData\Local\Temp\claude\abc\scratchpad\n.md' Write)"
check "master pr-body.md in work tree denied" "deny" "$(medit 'C:\work\repo\dev-reports\plans\f\pr-body.md' Write)"
check "master sdd workspace allowed" "" "$(medit 'C:\work\repo\.superpowers\sdd\x\progress.md' Write)"
check "master .superpowers outside sdd denied" "deny" "$(medit 'C:\work\repo\.superpowers\other.md' Write)"
check "subagent edit allowed" "" "$(medit 'C:\work\repo\src\a.ts' Edit a1)"
check "edit guard bad input fails open" "" "$(printf 'not json' | bash "$here/hooks/master-edit-guard.sh")"
flag task
check "master edit denied in task" "deny" "$(medit 'C:\work\repo\src\a.ts')"
flag off
check "master edit allowed when off" "" "$(medit 'C:\work\repo\src\a.ts')"

# Board hooks: payload shapes from real PostToolUse(Agent)/SubagentStart/Stop events
sync() { printf '%s' "$1" | bash "$here/hooks/board-sync.sh"; }
post() { # agent-id type job [status] [caller agent id]
  jq -nc --arg s "$sid" --arg r "$1" --arg t "$2" --arg d "$3" --arg st "${4:-async_launched}" --arg a "${5:-}" \
    '{session_id: $s, hook_event_name: "PostToolUse", tool_name: "Agent", tool_use_id: "toolu_1",
      tool_input: {description: $d, prompt: "p", subagent_type: $t},
      tool_response: {isAsync: true, status: $st, agentId: $r, description: $d}}
     + (if $a == "" then {} else {agent_id: $a, agent_type: "general-purpose"} end)'
}
sa() { # event agent-id [agent type]
  jq -nc --arg s "$sid" --arg e "$1" --arg a "$2" --arg t "${3-general-purpose}" \
    '{session_id: $s, hook_event_name: $e, agent_id: $a, agent_type: $t}'
}
rowid() { awk -F'\t' -v a="$1" '$2 == a { print $1 "|" $3 "|" $4 "|" $5 "|" $6 }' "$b"; }
rown() { awk -F'\t' -v n="$1" '$1 == n { print $2 "|" $3 "|" $4 "|" $5 }' "$b"; }
rows() { wc -l < "$b" | tr -d ' '; }
flag on
sync "$(post a1 Explore 'map config')"
check "hook adds row on spawn" "1|Explore|map config|running|" "$(rowid a1)"
sync "$(post a2 Explore x async_launched a1)"
check "hook ignores subagent Agent call" "1" "$(rows)"
sync "$(post a1 Explore 'map config')"
check "hook duplicate PostToolUse one row" "1" "$(rows)"
sync "$(post a3 Plan design completed)"
check "hook foreground lands verifying" "2|Plan|design|verifying|" "$(rowid a3)"
flag set a1 waiting 'needs-info'
check "set by agent id" "1|Explore|map config|waiting|needs-info" "$(rowid a1)"
flag set zz done; check "set unknown agent id rejected" "2" "$?"
sync "$(sa SubagentStop a1)"
check "stop keeps waiting row" "waiting" "$(rowid a1 | cut -d'|' -f4)"
sync "$(sa SubagentStart a1)"
check "start resumes waiting row" "running" "$(rowid a1 | cut -d'|' -f4)"
sync "$(sa SubagentStop a1 '')"
check "stop ignores empty agent_type" "running" "$(rowid a1 | cut -d'|' -f4)"
sync "$(sa SubagentStop a1)"
check "stop moves running to verifying" "verifying" "$(rowid a1 | cut -d'|' -f4)"
before=$(cat "$b"); sync "$(sa SubagentStop zz)"
check "stop ignores unknown id" "$before" "$(cat "$b")"
sync "$(sa SubagentStart a4)"; sync "$(post a4 Explore race)"
check "start before post then post adds running" "3|Explore|race|running|" "$(rowid a4)"
q=$(flag add general-purpose 'step one'); n0=$(rows)
sync "$(post a5 general-purpose 'step one')"
check "spawn claims queued row" "a5|general-purpose|step one|running $n0" "$(rown "$q") $(rows)"
q=$(flag add general-purpose 'step two')
sync "$(post a6 general-purpose 'step 2')"
check "spawn skips queued row with other job" "-|general-purpose|step two|queued $((q + 1))" "$(rown "$q") $(rowid a6 | cut -d'|' -f1)"
t1=$(flag add Explore twin); t2=$(flag add Explore twin)
sync "$(post a7 Explore twin)"
check "spawn claims lowest of two queued twins" "a7 -" "$(rown "$t1" | cut -d'|' -f1) $(rown "$t2" | cut -d'|' -f1)"
check "hook prints nothing" "" "$(sync "$(post a8 Plan quiet)"; sync "$(sa SubagentStart a8)"; sync "$(sa SubagentStop a8)")"
nudge() { sync "$1" | jq -r '.hookSpecificOutput | .hookEventName + "|" + .additionalContext' 2>/dev/null | tr -d '\r'; }
check "hook nudges at 3 verifying rows" "PostToolUse|foreman board: 3 rows verifying - set done or failed for the ones you accepted or landed" "$(nudge "$(post a10 Explore nudge)")"
flag set a8 done
check "hook quiet under 3 verifying rows" "" "$(sync "$(post a11 Explore calm)")"
stp() { # [stop_hook_active] [agent id]
  jq -nc --arg s "$sid" --argjson act "${1:-false}" --arg a "${2:-}" \
    '{session_id: $s, hook_event_name: "Stop", stop_hook_active: $act}
     + (if $a == "" then {} else {agent_id: $a, agent_type: "general-purpose"} end)'
}
flag set a1 done
check "stop blocks at 1 verifying row" "block|foreman board: 1 row verifying - set done or failed for the ones you accepted, landed or gave up (foreman-state.sh show), then finish" "$(sync "$(stp)" | jq -r '.decision + "|" + .reason' 2>/dev/null | tr -d '\r')"
check "stop silent when stop_hook_active" "" "$(sync "$(stp true)")"
check "stop silent for subagent payload" "" "$(sync "$(stp false a1)")"
printf off > "$f"
check "stop silent when off" "" "$(sync "$(stp)")"
printf on > "$f"
flag set a3 done
check "stop board: 0 verifying, running rows left" "0 yes" "$(awk -F'\t' '$5 == "verifying"' "$b" | wc -l | tr -d ' ') $(awk -F'\t' '$5 == "running" { r = 1 } END { print r ? "yes" : "no" }' "$b")"
check "stop silent with only running rows" "" "$(sync "$(stp)")"
check "hook bad input fails open" "0:" "$(out=$(printf 'not json' | bash "$here/hooks/board-sync.sh"); echo "$?:$out")"
flag off
sync "$(post a9 Plan off)"
check "hook silent when off" "no" "$([ -e "$b" ] && echo yes || echo no)"

# SubagentStart contract hook: injects references/agent-contract.md while the flag is on|task
contract="$here/references/agent-contract.md"
ct() { printf '%s' "$1" | bash "$here/hooks/subagent-contract.sh"; }
ctx() { ct "$1" | jq -r '.hookSpecificOutput.additionalContext // empty' 2>/dev/null | tr -d "\r"; }
flag on
check "contract injected when on" "yes" "$([ "$(ctx "$(sa SubagentStart c1)")" = "$(cat "$contract")" ] && echo yes || echo no)"
flag task
check "contract injected in task" "yes" "$([ "$(ctx "$(sa SubagentStart c1)")" = "$(cat "$contract")" ] && echo yes || echo no)"
flag on
check "contract skips workflow-subagent" "" "$(ct "$(sa SubagentStart c2 workflow-subagent)")"
check "contract skips empty agent_type" "" "$(ct "$(sa SubagentStart c3 '')")"
c=$(ctx "$(sa SubagentStart c1)")
check "contract has needs-agent status" "yes" "$(has 'needs-agent:' "$c")"
check "contract has no-cd rule" "yes" "$(has 'Do not start a command with cd' "$c")"
check "contract has worktree rule" "yes" "$(has 'git worktree add/remove/prune' "$c")"
check "contract has time-limit rule" "yes" "$(has 'Give long builds and test runs a time limit' "$c")"
check "contract under 4000 chars" "yes" "$([ "${#c}" -gt 0 ] && [ "${#c}" -lt 4000 ] && echo yes || echo no)"
check "contract bad input fails open" "0:" "$(out=$(printf 'not json' | bash "$here/hooks/subagent-contract.sh"); echo "$?:$out")"
flag off
check "contract silent when off" "" "$(ct "$(sa SubagentStart c1)")"
flag on
for i in 1 2 3 4 5 6 7 8 9 10; do flag spawned "p$i" Explore "job $i" running & done; wait
check "parallel hook spawns unique rows" "10 10" "$(cut -f1 "$b" | sort -u | wc -l | tr -d ' ') $(rows)"
flag off

# worktree.baseRef: on|task warn unless the user or project settings set "head"
proj="$CLAUDE_CONFIG_DIR/proj"; mkdir -p "$proj/.claude"
basewarn() { ( cd "$proj" && CLAUDE_CODE_SESSION_ID=$sid bash "$here/bin/foreman-state.sh" "$1" 2>&1 >/dev/null ); flag off; }
bw='foreman-state: worktree.baseRef is not "head": worktree agents start from origin/<default-branch>; serialize or set it (references/wiring.md)'
rm -f "$CLAUDE_CONFIG_DIR/settings.json"
check "on warns without settings.json" "$bw" "$(basewarn on)"
printf '{"statusLine":{"type":"command"}}' > "$CLAUDE_CONFIG_DIR/settings.json"
check "task warns when baseRef missing" "$bw" "$(basewarn task)"
printf '{"worktree": {"baseRef": "fresh"}}' > "$CLAUDE_CONFIG_DIR/settings.json"
check "on warns when baseRef fresh" "$bw" "$(basewarn on)"
printf '{"worktree": {"baseRef": "head"}}' > "$CLAUDE_CONFIG_DIR/settings.json"
check "on quiet with user baseRef head" "" "$(basewarn on)"
check "task quiet with user baseRef head" "" "$(basewarn task)"
rm -f "$CLAUDE_CONFIG_DIR/settings.json"
printf '{"worktree":{"baseRef":"head"}}' > "$proj/.claude/settings.json"
check "on quiet with project baseRef head" "" "$(basewarn on)"
rm -f "$proj/.claude/settings.json"
printf '{\n  "worktree": {\n    "baseRef" : "head"\n  }\n}\n' > "$proj/.claude/settings.local.json"
check "on quiet with project local baseRef head" "" "$(basewarn on)"
rm -f "$proj/.claude/settings.local.json"

# foreman-vision launcher: repo from the hook in settings.json; starts no server
vis() { CLAUDE_CODE_SESSION_ID=$sid bash "$here/bin/foreman-vision.sh" "$@" 2>&1; }
fvrepo="$CLAUDE_CONFIG_DIR/fv repo"; mkdir -p "$fvrepo"
printf '{"hooks":{}}' > "$CLAUDE_CONFIG_DIR/settings.json"
check "vision without hook" $'not installed\nexit 0' "$(vis status; echo "exit $?")"
check "vision others without hook" $'not installed\nexit 2' "$(vis others; echo "exit $?")"
jq -n --arg c "bash \"$fvrepo/hook/fv-hook.sh\" \"/x/spool\"" \
  '{hooks: {Stop: [{hooks: [{type: "command", command: $c}]}]}}' > "$CLAUDE_CONFIG_DIR/settings.json"
printf 'port=1\n' > "$CLAUDE_CONFIG_DIR/foreman-vision.conf" # nothing listens on port 1
check "vision stopped on a free port" $'stopped\nforeman-vision: stopped (port 1 free)\nexit 0' "$(vis status; echo "exit $?")"
check "vision url has session" "http://127.0.0.1:1/?session=$sid" "$(vis url)"
check "vision start needs a built UI" "foreman-vision: UI not built - run npm run build in $fvrepo" "$(vis start)"
mkdir -p "$CLAUDE_CONFIG_DIR/foreman-vision"; printf '1\n' > "$CLAUDE_CONFIG_DIR/foreman-vision/port"
check "vision stop when not running" "foreman-vision: not running" "$(vis stop)"
check "vision stop removes its port file" "gone" "$([ -e "$CLAUDE_CONFIG_DIR/foreman-vision/port" ] && echo kept || echo gone)"
printf '1\n' > "$CLAUDE_CONFIG_DIR/foreman-vision/port"; vis status >/dev/null
check "vision status removes a stale port file" "gone" "$([ -e "$CLAUDE_CONFIG_DIR/foreman-vision/port" ] && echo kept || echo gone)"
printf '4780\n' > "$CLAUDE_CONFIG_DIR/foreman-vision/port"; vis stop >/dev/null
check "vision stop keeps another port's file" "4780" "$(cat "$CLAUDE_CONFIG_DIR/foreman-vision/port")"
rm -f "$CLAUDE_CONFIG_DIR/foreman-vision/port"
check "vision others when not running" "0" "$(vis others)"
check "vision hide when not running" $'foreman-vision: hide failed (no answer)\nexit 1' "$(vis hide; echo "exit $?")"
check "vision show when not running" $'foreman-vision: show failed (no answer)\nexit 1' "$(vis show; echo "exit $?")"
# A stand-in curl: / is the UI, /api/foremen answers $FV_FOREMEN (empty: 404,
# curl -f exit 22), a floor POST answers 204 only for this session's hide/show
# with the X-Foreman-Vision header, else 403; any other path 404.
fvis() { # foremen-body command
  ( curl() {
      local a u= h=
      for a; do case $a in http*) u=$a ;; 'X-Foreman-Vision: 1') h=1 ;; esac; done
      case $u in
        */) printf foreman-vision ;;
        */api/foremen) [ -n "$FV_FOREMEN" ] || return 22; printf '%s' "$FV_FOREMEN" ;;
        */api/floors/eval-sess/hide | */api/floors/eval-sess/show) [ -n "$h" ] && printf 204 || printf 403 ;;
        *) printf 404 ;;
      esac
    }
    export -f curl; FV_FOREMEN=$1 vis "${@:2}" )
}
check "vision others skips own session" $'2\nb\nc' "$(fvis '{"sessions":["eval-sess","b","c"]}' others)"
check "vision others alone" "0" "$(fvis '{"sessions":["eval-sess"]}' others)"
fverr=$'foreman-vision: others failed (bad /api/foremen answer)\nexit 1'
check "vision others on a non-json answer" "$fverr" "$(fvis '<!doctype html>' others; echo "exit $?")"
check "vision others on a 404" "$fverr" "$(fvis '' others; echo "exit $?")"
check "vision others without sessions" "$fverr" "$(fvis '{}' others; echo "exit $?")"
check "vision hide" "foreman-vision: floor hide ok" "$(fvis '' hide)"
check "vision show" "foreman-vision: floor show ok" "$(fvis '' show)"
check "vision hide without session id" $'foreman-vision: hide failed (no session id)\nexit 1' "$(sid='' fvis '' hide; echo "exit $?")"
check "vision show on 404" $'foreman-vision: show failed (HTTP 404)\nexit 1' "$(sid=old fvis '' show; echo "exit $?")"
check "vision hide on 404" $'foreman-vision: hide failed (HTTP 404)\nexit 1' "$(sid=old fvis '' hide; echo "exit $?")"
# Plugin install: the root comes from foreman-vision/plugin-root when
# settings.json has no fv-hook.sh; the "UI not built" line names the repo used.
fvplug="$CLAUDE_CONFIG_DIR/fv plugin"; fvmark="$CLAUDE_CONFIG_DIR/foreman-vision/plugin-root"
mkdir -p "$fvplug/hook" "$CLAUDE_CONFIG_DIR/foreman-vision"; : > "$fvplug/hook/fv-hook.sh"
printf '%s\n' "$fvplug" > "$fvmark"
check "vision settings hook wins over the plugin marker" "foreman-vision: UI not built - run npm run build in $fvrepo" "$(vis start)"
printf '{"hooks":{}}' > "$CLAUDE_CONFIG_DIR/settings.json"
check "vision repo from the plugin marker" "foreman-vision: UI not built - run npm run build in $fvplug" "$(vis start)"
check "vision stopped via the plugin marker" $'stopped\nforeman-vision: stopped (port 1 free)' "$(vis status)"
printf '%s\r\n' "$fvplug" > "$fvmark"
check "vision plugin marker with CRLF" "foreman-vision: UI not built - run npm run build in $fvplug" "$(vis start)"
printf '%s\n' "$fvrepo" > "$fvmark" # no hook/fv-hook.sh there
check "vision plugin marker without fv-hook.sh" $'not installed\nexit 0' "$(vis status; echo "exit $?")"
# start must not hold the caller's stdout: a stand-in node sleeps 30 s, curl
# and sleep are no-ops so the wait loop ends at once; `start | cat` must return.
printf '%s\n' "$fvplug" > "$fvmark"; mkdir -p "$fvplug/web/dist" "$CLAUDE_CONFIG_DIR/bin"; : > "$fvplug/web/dist/index.html"
printf '#!/usr/bin/env bash\necho $$ > "%s"\nexec sleep 30\n' "$CLAUDE_CONFIG_DIR/node.pid" > "$CLAUDE_CONFIG_DIR/bin/node"
chmod +x "$CLAUDE_CONFIG_DIR/bin/node"
fvt=$( ( curl() { :; }; sleep() { :; }; export -f curl sleep; PATH="$CLAUDE_CONFIG_DIR/bin:$PATH"
  SECONDS=0; vis start | cat >/dev/null; echo "$SECONDS" ) )
check "vision start detaches from the caller's stdout" "yes" "$([ "$fvt" -lt 10 ] && echo yes || echo "no (${fvt}s)")"
for _ in $(seq 1 20); do [ -s "$CLAUDE_CONFIG_DIR/node.pid" ] && break; sleep 0.1; done
kill "$(cat "$CLAUDE_CONFIG_DIR/node.pid" 2>/dev/null)" 2>/dev/null
# A real listener on a free port that is not foreman-vision: status is a fault
node -e 'const s=require("http").createServer((q,r)=>r.end("other")).listen(0,"127.0.0.1",()=>console.log(s.address().port))' \
  > "$CLAUDE_CONFIG_DIR/other.port" &
other=$!
for _ in $(seq 1 40); do [ -s "$CLAUDE_CONFIG_DIR/other.port" ] && break; sleep 0.25; done
oport=$(tr -d '\r\n' < "$CLAUDE_CONFIG_DIR/other.port")
printf 'port=%s\n' "$oport" > "$CLAUDE_CONFIG_DIR/foreman-vision.conf"
check "vision status on a port held by another server" \
  "foreman-vision: port $oport is held by pid N but foreman-vision does not answer"$'\nexit 1' \
  "$(vis status | sed 's/pid [0-9][0-9]*/pid N/'; echo "exit ${PIPESTATUS[0]}")"
kill "$other" 2>/dev/null

# Codex integration (bin/foreman-codex.sh): a stand-in codex CLI, plugin and companion,
# a fixture catalog and quota, CODEX_HOME in the temp dir: the real ~/.codex is never read.
cx="$CLAUDE_CONFIG_DIR/cx"; fx="$here/eval/fixtures/codex"; cst="$s/codex-$sid.json"
mkdir -p "$cx/bin" "$cx/plugin/agents" "$cx/plugin/scripts" "$cx/home" "$CLAUDE_CONFIG_DIR/plugins"
cp "$fx/companion.mjs" "$cx/plugin/scripts/codex-companion.mjs"; : > "$cx/plugin/agents/codex-rescue.md"
echo "codex-cli 1.0.0" > "$cx/bin/version"
cat > "$cx/bin/codex" <<'EOF'
#!/usr/bin/env bash
d=$(dirname "$0")
case "$1" in
  --version) cat "$d/version" ;;
  login) [ -e "$d/loggedout" ] && { echo "Not logged in"; exit 1; }; echo "Logged in using ChatGPT" ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$cx/bin/codex"
printf 'model = "gpt-6.1-terra"\nmodel_reasoning_effort = "medium"\n[profiles.x]\nmodel = "other"\n' > "$cx/home/config.toml"
printf '{"rateLimits":{"primary":{"usedPercent":42,"windowDurationMins":300,"resetsAt":4102444800},"secondary":{"usedPercent":9.4,"windowDurationMins":10080,"resetsAt":4102444800}},"rateLimitReachedType":null}' > "$cx/rl.json"
nocodex=$PATH # PATH without the real codex
for _ in 1 2 3; do d=$(PATH=$nocodex command -v codex) || break
  nocodex=$(printf '%s' "$nocodex" | tr ':' '\n' | grep -vxF "$(dirname "$d")" | paste -sd: -); done
cxs() {
  CLAUDE_CODE_SESSION_ID=$sid CODEX_HOME="$cx/home" FOREMAN_CODEX_CATALOG="${cat:-$fx/catalog.json}" \
    FOREMAN_CODEX_RATELIMITS="${rl:-$cx/rl.json}" PATH="${cxpath:-$cx/bin:$nocodex}" bash "$here/bin/foreman-codex.sh" "$@" 2>/dev/null
}
stedit() { jq "$@" "$cst" | tr -d '\r' > "$cst.t" && mv "$cst.t" "$cst"; }
stget() { jq -r "$1" "$cst" | tr -d '\r'; }
ep() { jq -nr --arg t "$1" '$t | fromdateiso8601' | tr -d '\r'; } # ISO -> epoch without GNU date
cache="$CLAUDE_CONFIG_DIR/foreman/codex-cache.json"; yaml="$CLAUDE_CONFIG_DIR/foreman/codex-models.yaml"
cfile="$CLAUDE_CONFIG_DIR/foreman/codex.conf"

# Classification: with a STATUS line only a write failure is a signal; without one, first match wins
cls() { printf '%b' "$1" | cxs classify; }
check "classify live model sample" model "$(cls "The 'gpt-5.3-codex-spark' model is not supported when using Codex with a ChatGPT account.")"
check "classify live sandbox sample" sandbox "$(cls 'STATUS: blocked\nSUMMARY: x\n/usr/bin/bash: line 1: .foreman/readonly-probe.txt: Permission denied')"
check "classify empty is transient" transient "$(cls '  \n')"
check "classify 401" auth "$(cls 'unexpected status 401 Unauthorized')"
check "classify token_invalidated" auth "$(cls 'error: token_invalidated')"
check "classify refresh failure" auth "$(cls 'Your access token could not be refreshed. Please sign in again.')"
check "classify auth beats limit" auth "$(cls 'not logged in; usage limit')"
check "classify 429" limit "$(cls 'stream error: 429 Too Many Requests')"
check "classify usage_limit" limit "$(cls '{"codex_error_info":"usage_limit_exceeded"}')"
if date -d @0 >/dev/null 2>&1; then # GNU date parses the reset time; elsewhere it is dropped and the cooldown applies
  rexp=$(date -u -d "@$(date -d 'Nov 30 2099 3:05 PM' +%s)" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)
  check "classify limit with reset" "limit reset=$rexp" "$(cls "You've hit your usage limit. Upgrade to Pro or try again at Nov 30th, 2099 3:05 PM.")"
else check "classify limit with reset (no GNU date: reset dropped)" limit "$(cls "You've hit your usage limit. Upgrade to Pro or try again at Nov 30th, 2099 3:05 PM.")"; fi
check "classify model_not_found" model "$(cls 'codex_error_info: model_not_found')"
check "classify 503" transient "$(cls 'stream disconnected: 503 Service Unavailable')"
check "classify network error is transient" transient "$(cls 'network error: ECONNRESET')"
check "classify timed out" transient "$(cls 'request timed out')"
check "classify blocked on network stays blocked" blocked "$(cls 'STATUS: blocked\nSUMMARY: needs network access to install packages')"
check "classify failed ignores 401 in the work" failed "$(cls 'STATUS: failed\nSUMMARY: expected 401, got 200')"
check "classify failed ignores limit text" failed "$(cls 'STATUS: failed\nSUMMARY: rate limit test timed out, approval needed')"
check "classify blocked read-only" sandbox "$(cls 'STATUS: blocked\nSUMMARY: Read-only file system')"
check "classify approval without status" sandbox "$(cls 'command needed approval')"
check "classify trailer only is transient" transient "$(cls "\nCodex session ID: $(printf '%s' 01a22624-8cc1-7501-a148-000000000001)\nResume in Codex: codex resume x\nthread=none")"
check "classify ignores the trailer" ok "$(cls 'STATUS: done\n\nCodex session ID: 01a22624-8cc1-7501-a148-000000000429\nthread=01a22624-8cc1-7501-a148-000000000429')"
check "classify done ignores signals" ok "$(cls 'STATUS: done\nSUMMARY: added rate limit middleware, timeout 500 ms, 401 handler, sandbox flag')"
check "classify markdown status" ok "$(cls '**STATUS:** done\nSUMMARY: ok')"
check "classify blocked" blocked "$(cls 'STATUS: blocked\nSUMMARY: ALLOWED FILES does not list src/b.js')"
check "classify failed" failed "$(cls 'STATUS: failed\nSUMMARY: tests still fail')"
check "classify no status is invalid" invalid "$(cls 'I renamed the helper.')"
printf 'STATUS: done\n' > "$cx/res.txt"
check "classify reads a file" ok "$(cxs classify "$cx/res.txt")"

# Preflight: stops at the first failure, says why and how to fix it
check "preflight not installed" "off not-installed" "$(cxpath=$nocodex cxs preflight | head -n1)"
check "preflight off sets mode off" off "$(cxs mode)"
check "preflight plugin missing" "off plugin-missing|yes" \
  "$(o=$(cxs preflight); echo "$(head -n1 <<<"$o")|$(grep -qF '/plugin install codex@openai-codex' <<<"$o" && echo yes)")"
jq -n --arg p "$cx/plugin" '{version: 2, plugins: {"codex@openai-codex": [{scope: "user", installPath: $p, version: "1.0.6"}]}}' \
  > "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
touch "$cx/bin/loggedout"
check "preflight not logged in" $'off not-logged-in\n!codex login' "$(cxs preflight)"
check "preflight records reason" "not-logged-in false" "$(stget '"\(.preflight.reason) \(.preflight.auth)"')"
rm -f "$cx/bin/loggedout"
# The mode-on call from SKILL.md, run as written with stand-ins for state and vision: one call, no probe
mb="$cx/mb"; mkdir -p "$mb"
printf '#!/usr/bin/env bash\necho "state $*"\n' > "$mb/foreman-state.sh"
printf '#!/usr/bin/env bash\necho stopped\n' > "$mb/foreman-vision.sh"
printf '#!/usr/bin/env bash\nexec bash "%s/bin/foreman-codex.sh" "$@"\n' "$here" > "$mb/foreman-codex.sh"
modeon=$(sed -n '/^  bash "[$]{CLAUDE_SKILL_DIR}\/bin\/foreman-state.sh" <on|task>$/,/^  ```$/p' "$here/SKILL.md" | sed '$d; s/^  //; s#"[$]{CLAUDE_SKILL_DIR}/bin/#"$mb/#g; s/<on|task>/on/')
mcall() { CLAUDE_CODE_SESSION_ID=$sid CODEX_HOME="$cx/home" PATH="$cx/bin:$nocodex" mb=$mb bash -c "$modeon" 2>/dev/null; }
check "mode-on call runs no probe" no "$(grep -qw probe <<<"$modeon" && echo yes || echo no)"
check "mode-on call: state, vision, codex_default, preflight" $'state on\nstopped\ncodex_default=ask\nok' "$(mcall)"
check "mode-on call ran no Codex job" "no|null" "$([ -e "$cx/plugin/scripts/calls.log" ] && echo yes || echo no)|$(stget .codex_write)"
check "mode-on call with codex_default=off skips preflight" $'state on\nstopped\ncodex_default=off' "$(printf 'codex_default=off\n' > "$cfile"; mcall; rm -f "$cfile")"
check "preflight ok runs no probe" ok "$(cxs preflight)"
check "preflight never runs the companion" "no|null" "$([ -e "$cx/plugin/scripts/calls.log" ] && echo yes || echo no)|$(stget .codex_write)"
cxs mode on >/dev/null
check "route write before the probe" "claude write unknown" "$(cxs route write)"
cxs mode off >/dev/null
check "probe after consent" "write=true" "$(cxs probe)"
check "probe wrote into its own probe repo" yes "$(set -- "$CLAUDE_CONFIG_DIR"/foreman/probe/run.*; [ $# -eq 1 ] && [ -s "$1/.foreman/codex-write-probe.txt" ] && [ -d "$1/.git" ] && echo yes)"
check "probe cached per version" "true codex-cli 1.0.0 1.0.6" "$(jq -r '"\(.codex_write) \(.codex_version) \(.plugin_version)"' "$cache" | tr -d '\r')"
check "probe sets the session write flag" true "$(stget .codex_write)"
echo nowrite > "$cx/plugin/scripts/mode"
check "probe reuses the cache" "write=true" "$(cxs probe)"
echo "codex-cli 1.0.1" > "$cx/bin/version"
check "new codex version re-probes" "write=false" "$(cxs probe)"
check "session codex_write follows the probe" false "$(stget .codex_write)"
rm -f "$cx/plugin/scripts/mode"
check "probe cached without --force" "write=false" "$(cxs probe)"
check "probe --force" "write=true" "$(cxs probe --force)"
echo crash > "$cx/plugin/scripts/mode"
check "probe crash is unknown" "write=unknown" "$(cxs probe --force)"
check "unknown is not cached, false this session" "true|false" "$(jq -r .codex_write "$cache" | tr -d '\r')|$(stget .codex_write)"
check "missing companion is unknown" "write=unknown" "$(FOREMAN_CODEX_COMPANION="$cx/none.mjs" cxs probe --force)"
echo "codex-cli 1.0.9" > "$cx/bin/version"
check "stale cache + unfinished run" "write=unknown|codex-cli 1.0.1" "$(cxs probe)|$(jq -r .codex_version "$cache" | tr -d '\r')"
echo hang > "$cx/plugin/scripts/mode"; rm -f "$cx/plugin/scripts/child.pid"; t0=$SECONDS
check "probe timeout is unknown" "write=unknown" "$(FOREMAN_CODEX_PROBE_TIMEOUT=2 cxs probe --force)"
check "probe timeout stops at the deadline" yes "$([ $((SECONDS - t0)) -lt 15 ] && echo yes || echo "$((SECONDS - t0))s")"
cpid=$(cat "$cx/plugin/scripts/child.pid" 2>/dev/null)
if command -v tasklist >/dev/null 2>&1; then calive=$(tasklist //FI "PID eq ${cpid:-0}" //NH 2>/dev/null | grep -qi node && echo yes || echo no)
else calive=$(kill -0 "${cpid:-0}" 2>/dev/null && echo yes || echo no); fi
check "probe timeout kills the process tree" "no|yes" "$calive|$([ -n "$cpid" ] && echo yes)"
rm -f "$cx/plugin/scripts/mode"; echo "codex-cli 1.0.1" > "$cx/bin/version"
check "cached probe restores the session flag" "write=true|true" "$(cxs probe)|$(stget .codex_write)"
# An interrupted run's leftovers that cannot be removed (Windows: "Device or resource busy") must not
# poison the next probe: an rm that always fails, an old run dir, and the 2.5.0 layout's .foreman as a file
pr="$CLAUDE_CONFIG_DIR/foreman/probe"; mkdir -p "$cx/lockbin" "$pr/run.stale"; : > "$pr/.foreman"
printf '#!/usr/bin/env bash\necho "rm: cannot remove: Device or resource busy" >&2\nexit 1\n' > "$cx/lockbin/rm"; chmod +x "$cx/lockbin/rm"
touch -t 202001010000 "$pr/.foreman" "$pr/run.stale"
check "probe survives a locked leftover" "write=true|kept" "$(cxpath="$cx/lockbin:$cx/bin:$nocodex" cxs probe --force)|$([ -e "$pr/.foreman" ] && [ -d "$pr/run.stale" ] && echo kept)"
mkdir -p "$pr/run.peer" # a run another session just started
check "probe sweeps old runs only" "swept|kept" "$(cxs probe --force >/dev/null; [ -e "$pr/.foreman" ] || [ -e "$pr/run.stale" ] || echo swept)|$([ -d "$pr/run.peer" ] && echo kept)"
printf 'proactive_usage_check = true\n' > "$cfile"; n0=$(wc -l < "$cx/plugin/scripts/calls.log")
check "preflight proactive usage" $'ok\nusage=58%' "$(cxs preflight)"
check "preflight with usage runs no companion" "$n0" "$(wc -l < "$cx/plugin/scripts/calls.log")"
rm -f "$cfile"
check "usage line" "remaining=58% secondary=91% resets=2100-01-01T00:00:00Z" "$(cxs usage)"
check "usage stored" 58 "$(stget .usage.remaining_percent)"
printf '{"error":"timeout"}' > "$cx/rl-bad.json"
check "usage failure is unknown" unknown "$(rl=$cx/rl-bad.json cxs usage)"
check "conf defaults" "cooldown_minutes=30|max_parallel_codex=3|codex_task_timeout_minutes=20" \
  "$(cxs conf | grep -E '^(cooldown_minutes|max_parallel_codex|codex_task_timeout_minutes)=' | paste -sd'|' -)"
check "conf prints every key" "codex_default=ask|cooldown_minutes=30|cooldown_max_minutes=240|max_codex_retries=2|max_parallel_codex=3|proactive_usage_check=false|usage_threshold_percent=15|refresh_days=7|codex_task_timeout_minutes=20|review_min_files=3|review_min_lines=100|review_effort=medium" \
  "$(cxs conf | paste -sd'|' -)"
# one pass over the file: CRLF, spaces around =, trailing blanks, last line wins, comments, unknown keys,
# an invalid value (default), a key that prefixes another, no final newline
printf '# max_parallel_codex=9\r\n  max_parallel_codex = 4 \r\nmax_parallel_codex=5\t \r\ncodex_default = on\r\nproactive_usage_check=yes\nbogus_key=1\ncooldown_max_minutes=100\nreview_effort =high' > "$cfile"
check "conf overrides" "codex_default=on|cooldown_minutes=30|cooldown_max_minutes=100|max_parallel_codex=5|proactive_usage_check=false|review_effort=high" \
  "$(cxs conf | grep -E '^(codex_default|cooldown_minutes|cooldown_max_minutes|max_parallel_codex|proactive_usage_check|review_effort)=' | paste -sd'|' -)"
check "conf one key" "max_parallel_codex=5|review_effort=high" "$(cxs conf max_parallel_codex)|$(cxs conf review_effort)"
cxs conf bogus_key >/dev/null; check "conf unknown key exits 2" 2 "$?"
check "conf ignores an inherited cv_ env var" "codex_default=ask" "$(rm -f "$cfile"; export cv_codex_default=on; cxs conf codex_default)"
printf 'codex_task_timeout_minutes=2\n' > "$cfile" # a $(conf ...) inside a command sees the file too
check "job-wait honors a conf override" "job=task-run status=running elapsed=120000ms timeout=true" "$(cxs job-wait task-run)"
rm -f "$cfile"

# Routing and the breaker
check "route mode off" "claude mode off" "$(cxs route write)"
check "route review/diagnose mode off" "claude mode off|claude mode off" "$(cxs route review --key R-0 --files 9 --lines 900)|$(cxs route diagnose --key D-0)"
check "mode on" on "$(cxs mode on)"
check "route write" codex "$(cxs route write)"
check "route read" codex "$(cxs route read)"
check "task record" '{"executor":"codex","tier":"light","attempts":1,"status":"running"}' \
  "$(cxs task T-1 executor=codex tier=light attempts=1 status=running)"
cxs task T-2 executor=codex status=running >/dev/null
check "route write with 2 running" codex "$(cxs route write)"
cxs task T-3 executor=codex status=running >/dev/null
check "route max parallel at 3 running" "claude max parallel reached" "$(cxs route write)"
check "task update merges" '{"executor":"codex","status":"accepted"}' "$(cxs task T-2 status=accepted)"
cxs task T-1 status=accepted >/dev/null
cxs task T-1 bogus=1; check "task bad field rejected" 2 "$?"
check "result ok while available is silent" "breaker=available" "$(cxs result ok)"
o=$(cxs result limit)
check "limit -> cooling_down" yes "$([[ $(head -n1 <<<"$o") =~ ^breaker=cooling_down\ until=[0-9-]+T[0-9:]+Z$ ]] && echo yes || echo "$o")"
check "limit notice" "notice: Codex usage limit reached; new tasks run on Claude until" "$(sed -n 2p <<<"$o" | sed 's/ until .*/ until/')"
until=$(stget .breaker.cooldown_until); left=$(( $(ep "$until") - $(date +%s) ))
check "limit cooldown 30 min" yes "$([ "$left" -gt 1700 ] && [ "$left" -le 1800 ] && echo yes || echo "$left")"
check "route while cooling" "claude cooling until $until" "$(cxs route write)"
check "limit while cooling is silent" 1 "$(cxs result limit | wc -l | tr -d ' ')"
stedit '.breaker.cooldown_until = "2020-01-01T00:00:00Z"'
cxs task T-3 executor=codex status=running >/dev/null
check "probe waits for running tasks" "claude probe waits for running tasks" "$(cxs route write)"
cxs task T-3 status=accepted >/dev/null
check "cooldown over -> probe" probe "$(cxs route write)"
check "probing state" probing "$(stget .breaker.state)"
check "one probe in flight" "claude probe in flight" "$(cxs route read)"
cxs result limit >/dev/null
check "probe limit doubles cooldown" "cooling_down 60" "$(stget '"\(.breaker.state) \(.breaker.cooldown_minutes_current)"')"
left=$(( $(ep "$(stget .breaker.cooldown_until)") - $(date +%s) ))
check "doubled cooldown applied" yes "$([ "$left" -gt 3500 ] && [ "$left" -le 3600 ] && echo yes || echo "$left")"
stedit '.breaker.cooldown_until = "2020-01-01T00:00:00Z" | .breaker.cooldown_minutes_current = 200'
cxs route write >/dev/null; cxs result limit >/dev/null
check "cooldown capped at 240" 240 "$(stget .breaker.cooldown_minutes_current)"
stedit '.breaker.cooldown_until = "2020-01-01T00:00:00Z"'
cxs route write >/dev/null
check "probe blocked frees the slot" "breaker=cooling_down until=" "$(cxs result blocked | sed 's/until=.*/until=/')"
check "next task probes again" probe "$(cxs route write --key T-9)"
check "probe key stored" T-9 "$(stget .breaker.probe_key)"
check "other key's ok is not the probe" "breaker=probing" "$(cxs result ok --key T-8)"
check "other key's limit is only recorded" "breaker=probing|limit" "$(cxs result limit --key T-8)|$(stget .breaker.last_error_class)"
check "probe ok -> available + notice" $'breaker=available\nnotice: Codex is available again; eligible tasks go to Codex' "$(cxs result ok --key T-9)"
check "cooldown reset" 30 "$(stget .breaker.cooldown_minutes_current)"
check "timeout while available keeps breaker" "breaker=available" "$(cxs result timeout --key T-9)"
stedit '.breaker.state = "cooling_down" | .breaker.cooldown_until = "2020-01-01T00:00:00Z"'
cxs route write --key T-10 >/dev/null
check "probe timeout frees the slot" "breaker=cooling_down until=|30" "$(cxs result timeout --key T-10 | sed 's/until=.*/until=/')|$(stget .breaker.cooldown_minutes_current)"
check "limit with parsed reset" "breaker=cooling_down until=2099-11-30T12:05:00Z" "$(cxs result limit reset=2099-11-30T12:05:00Z | head -n1)"
# rateLimits resetsAt of a full window beats the text reset; read failure, no full window or a past one fall back
rlw() { printf '{"rateLimits":{"primary":{"usedPercent":%s,"resetsAt":%s},"secondary":{"usedPercent":%s,"resetsAt":%s}},"rateLimitReachedType":%s}' "$@" > "$cx/rl2.json"; }
rlw 100 4070908800 9 4102444800 '"rate_limit_reached"'
check "resetsAt beats text reset" "breaker=cooling_down until=2099-01-01T00:00:00Z" "$(rl=$cx/rl2.json cxs result limit reset=2099-11-30T12:05:00Z | head -n1)"
rlw 42 4102444800 100 4070995200 '"workspace_member_usage_limit_reached"'
check "full secondary window picked" "breaker=cooling_down until=2099-01-02T00:00:00Z" "$(rl=$cx/rl2.json cxs result limit | head -n1)"
rlw 100 946684800 9 4102444800 null
check "past resetsAt ignored" "breaker=cooling_down until=2099-11-30T12:05:00Z" "$(rl=$cx/rl2.json cxs result limit reset=2099-11-30T12:05:00Z | head -n1)"
printf '{"error":"boom"}' > "$cx/rl2.json"
check "rateLimits failure -> text reset" "breaker=cooling_down until=2099-11-30T12:05:00Z" "$(rl=$cx/rl2.json cxs result limit reset=2099-11-30T12:05:00Z | head -n1)"
rl=$cx/rl2.json cxs result limit >/dev/null; left=$(( $(ep "$(stget .breaker.cooldown_until)") - $(date +%s) ))
check "no reset anywhere -> cooldown" yes "$([ "$left" -gt 1700 ] && [ "$left" -le 1800 ] && echo yes || echo "$left")"
stedit '.breaker.state = "probing" | .breaker.probe_key = null'; rlw 100 4070908800 9 4102444800 null
check "probe with known reset does not double" "2099-01-01T00:00:00Z 30" "$(rl=$cx/rl2.json cxs result limit >/dev/null; stget '"\(.breaker.cooldown_until) \(.breaker.cooldown_minutes_current)"')"
stedit '.breaker.state = "available"'
check "model keeps breaker + notice" $'breaker=available\nnotice: Codex model for tier light is not available; that tier uses the Codex default model this session' "$(cxs result model light)"
check "model sets model_error_seen" true "$(jq -r .model_error_seen "$cache" | tr -d '\r')"
check "model notice once per tier" "breaker=available" "$(cxs result model light)"
for c in transient timeout invalid blocked failed rejected; do cxs result "$c" >/dev/null; done
check "other classes keep breaker" "available rejected" "$(stget '"\(.breaker.state) \(.breaker.last_error_class)"')"
check "sandbox once is silent" "breaker=available" "$(cxs result sandbox)"
check "sandbox once keeps write" codex "$(cxs route write)"
check "sandbox twice disables write" $'breaker=available\nnotice: Codex could not write twice; implementation tasks stay on Claude for the rest of this session' "$(cxs result sandbox)"
check "route write after sandbox" "claude write disabled" "$(cxs route write)"
check "route read after sandbox" codex "$(cxs route read)"
check "re-probe keeps write off after sandbox" "write=false" "$(cxs probe)"
printf 'proactive_usage_check=true\nusage_threshold_percent=60\n' > "$cfile"
cxs usage >/dev/null
check "route usage below threshold" "claude usage below threshold" "$(cxs route read)"
stedit '.usage.remaining_percent = null | .usage.checked_at_tasks = -10'
check "route re-reads usage every 10 tasks" "claude usage below threshold|58" "$(cxs route read)|$(stget .usage.remaining_percent)"
rm -f "$cfile"

# Codex review (size + quota gate) and diagnosis (quota gate); the routing log and stats
lg="$CLAUDE_CONFIG_DIR/foreman/codex-log.jsonl"
lgq() { tr -d '\r' < "$lg" | jq -r "$1" | tr -d '\r' | paste -sd'|' -; }
check "route review below size" "claude below-size" "$(cxs route review --key R-1 --files 2 --lines 50)"
check "route review 3 files" codex "$(cxs route review --key R-2 --files 3 --lines 0)"
check "route review 100 lines" codex "$(cxs route review --key R-3 --files 1 --lines 100)"
cxs route review --key R-x; check "route review needs sizes" 2 "$?"
cxs route review --key R-x --files 3 --lines; check "route flag without value exits 2" 2 "$?"
cxs result ok --key; check "result --key without value exits 2" 2 "$?"
check "review size conf" "claude below-size" "$(printf 'review_min_files=5\n' > "$cfile"; cxs route review --key R-5 --files 4 --lines 0)"
printf 'usage_threshold_percent=60\n' > "$cfile" # proactive_usage_check stays false: review/diagnose read the quota anyway
check "route review quota" "claude quota" "$(cxs route review --key R-4 --files 5 --lines 0)"
check "route diagnose quota" "claude quota" "$(cxs route diagnose --key D-1)"
check "route read has no quota gate without proactive check" codex "$(cxs route read)"
check "quota unknown skips review and diagnose" "claude usage unknown|claude usage unknown" "$(rl=$cx/rl-bad.json cxs route review --key R-6 --files 3 --lines 0)|$(rl=$cx/rl-bad.json cxs route diagnose --key D-2)"
rm -f "$cfile"
check "route diagnose" codex "$(cxs route diagnose --key D-3)"
check "conf review defaults" "review_min_files=3|review_min_lines=100|review_effort=medium" "$(cxs conf | grep '^review_' | paste -sd'|' -)"
check "conf review_effort invalid" "review_effort=medium" "$(printf 'review_effort=max\n' > "$cfile"; cxs conf | grep '^review_effort='; rm -f "$cfile")"
check "log route lines" "review claude below-size|review codex |diagnose claude quota|diagnose claude usage unknown" \
  "$(lgq 'select(.ev == "route" and (.key == "R-1" or .key == "R-2" or .key == "D-1" or .key == "D-2")) | "\(.role) \(.outcome) \(.reason)"')"
check "log route has ts and sid" "eval-sess yes" "$(lgq 'select(.key == "R-2" and .ev == "route") | "\(.sid) \(if (.ts | test("^[0-9-]+T[0-9:]+Z$")) then "yes" else "no" end)"')"
check "below-size reads no quota" "" "$(lgq 'select(.ev == "usage" and .key == "R-1") | .remaining')"
rlw 50 4102444800 9 4102444800 null
check "usage --key after" "remaining=50% secondary=91% resets=2100-01-01T00:00:00Z" "$(rl=$cx/rl2.json cxs usage --key R-2)"
check "log usage before/after" "before 58|after 50" "$(lgq 'select(.ev == "usage" and .key == "R-2") | "\(.phase) \(.remaining)"')"
cxs task R-2 executor=codex tier=review effort=medium model_actual=gpt-6-luna dispatched_at="$(jq -nr 'now - 5 | floor | todate' | tr -d '\r')" >/dev/null
cxs result ok --key R-2 >/dev/null
check "log result line" "ok review medium gpt-6-luna yes" \
  "$(lgq 'select(.ev == "result" and .key == "R-2") | "\(.class) \(.tier) \(.effort) \(.model_actual) \(if (.duration_s | tonumber) >= 5 then "yes" else .duration_s end)"')"
stedit '.sandbox_failures = 0 | .codex_write = true'
cxs result sandbox --key R-3 >/dev/null; cxs result sandbox --key D-3 >/dev/null
check "read-only roles skip the write cut" "0 true" "$(stget '"\(.sandbox_failures) \(.codex_write)"')"
stedit '.sandbox_failures = 2 | .codex_write = false'
rlw 30 4102444800 9 4102444800 null; rl=$cx/rl2.json cxs usage --key R-3 >/dev/null # quota rose (reset): counts as 0, not -12
o=$(cxs stats)
check "stats header counts every entry" "period=all entries=$(wc -l < "$lg" | tr -d ' ')" "$(head -n1 <<<"$o")"
check "stats route review" "route review: claude=5 codex=2" "$(grep '^route review:' <<<"$o")"
check "stats route diagnose" "route diagnose: claude=3 codex=1" "$(grep '^route diagnose:' <<<"$o")"
check "stats fallback reasons" yes "$(grep -q '^fallback reasons: .*below-size=2' <<<"$o" && grep -q 'quota=2' <<<"$o" && grep -q 'usage unknown=2' <<<"$o" && echo yes || echo "$o")"
check "stats results by class" yes "$(grep -qE '^results: .*ok=[0-9]+' <<<"$o" && echo yes || echo "$o")"
check "stats quota spent" "quota spent by review/diagnose: <=8% (shared quota) over 2 tasks" "$(grep '^quota spent' <<<"$o")"
check "stats --days" "period=last 1 days" "$(cxs stats --days 1 | head -n1 | sed 's/ entries=.*//')"
cxs stats --days x >/dev/null; check "stats bad days rejected" 2 "$?"
check "auth -> auth_lost + notice" $'breaker=auth_lost\nnotice: Codex sign-in lost; all tasks run on Claude for the rest of this session (run: !codex login)' "$(cxs result auth)"
check "route auth_lost" "claude auth_lost" "$(cxs route read)"
check "route review/diagnose auth_lost" "claude auth_lost|claude auth_lost" "$(cxs route review --key R-7 --files 9 --lines 900)|$(cxs route diagnose --key D-4)"
check "limit after auth_lost" "breaker=auth_lost" "$(cxs result limit)"
check "show is state JSON" auth_lost "$(cxs show | jq -r .breaker.state | tr -d '\r')"
cxs result bogus; check "result bad class rejected" 2 "$?"
CLAUDE_CODE_SESSION_ID= bash "$here/bin/foreman-codex.sh" route write 2>/dev/null; check "codex no session id exits 1" 1 "$?"
flag on; flag off
check "foreman-state off clears codex state" no "$([ -e "$cst" ] && echo yes || echo no)"
nlog=$(wc -l < "$lg"); cxs clear
check "off and clear keep the routing log" "$nlog" "$(wc -l < "$lg" 2>/dev/null)"
cxs mode on >/dev/null; touch -t 202001010000 "$cst"; oldc="$s/codex-old.json"; touch -t 202001010000 "$oldc"
start startup >/dev/null
check "stale codex state pruned" no "$([ -e "$oldc" ] && echo yes || echo no)"
check "own codex state kept" yes "$([ -e "$cst" ] && echo yes || echo no)"
cxs clear

# The deferred write probe after consent: never beside other Codex jobs; the real chain
# (after the stats checks: these routes would change the fallback-reason ranking)
cxs mode on >/dev/null
for k in W-1 W-2 W-3; do cxs task "$k" executor=codex status=running >/dev/null; done
check "write unknown at max parallel runs no probe" "claude max parallel reached" "$(cxs route write --key W-4)"
cxs task W-2 status=accepted >/dev/null; cxs task W-3 status=accepted >/dev/null
check "write probe waits for running tasks" "claude write probe waits" "$(cxs route write --key W-4)"
cxs task W-1 status=accepted >/dev/null; rm -f "$cache"; n0=$(wc -l < "$cx/plugin/scripts/calls.log")
check "deferred probe chain: unknown, probe, codex" "claude write unknown|write=true|codex|1" \
  "$(cxs route write --key W-4)|$(cxs probe)|$(cxs route write --key W-4)|$(( $(wc -l < "$cx/plugin/scripts/calls.log") - n0 ))"
cxs clear

# Model mapping from the fixture catalog (config model gpt-6.1-terra)
rm -f "$cache"
check "models generates" $'changed=true\nmapping: light=gpt-6-luna/low standard=default/medium deep=default/xhigh' "$(cxs models)"
check "yaml source and models" "model/list|gpt-6.2-sol, gpt-6.2-astra" \
  "$(sed -n 's/^source: \([^ ]*\).*/\1/p' "$yaml" | tr -d '\r')|$(sed -n 's/^available_models: \[\(.*\)\]/\1/p' "$yaml" | cut -d, -f1-2)"
check "hidden mini excluded" no "$(grep -q 'gpt-6-mini' "$yaml" && echo yes || echo no)"
check "tier light" "--model gpt-6-luna --effort low" "$(cxs tier light)"
check "tier standard" "--effort medium" "$(cxs tier standard)"
check "tier deep" "--effort xhigh" "$(cxs tier deep)"
cxs tier huge; check "tier bad name rejected" 2 "$?"
gen() { sed -n 's/^generated_at: //p' "$yaml" | tr -d '\r'; }
setgen() { sed "s/^generated_at: .*/generated_at: $1/" "$yaml" > "$yaml.t" && mv "$yaml.t" "$yaml"; }
recent=$(jq -nr 'now - 86400 | floor | todate' | tr -d '\r')
setgen "$recent"
check "models reused when fresh" "changed=false|$recent" "$(cxs models | head -n1)|$(gen)"
setgen 2020-01-01T00:00:00Z
check "models regenerated when old" "changed=false|new" "$(cxs models | head -n1)|$([ "$(gen)" != 2020-01-01T00:00:00Z ] && echo new)"
setgen "$recent"; echo "codex-cli 1.0.2" > "$cx/bin/version"
cxs models >/dev/null
check "models regenerated on codex version" "new|codex-cli 1.0.2" "$([ "$(gen)" != "$recent" ] && echo new)|$(sed -n 's/^codex_version: //p' "$yaml" | tr -d '\r"')"
setgen "$recent"; echo '{"model_error_seen":true}' > "$cache"
cxs models >/dev/null
check "models regenerated after a model error" "new false" "$([ "$(gen)" != "$recent" ] && echo new) $(jq -r .model_error_seen "$cache" | tr -d '\r')"
setgen "$recent"
check "models --refresh forces" new "$(cxs models --refresh >/dev/null; [ "$(gen)" != "$recent" ] && echo new)"
check "pin a tier" "mapping: light=gpt-6-luna/low standard=default/medium deep=gpt-6.2-astra/high" "$(cxs models --pin deep gpt-6.2-astra high)"
check "pinned tier survives refresh" $'changed=false\nmapping: light=gpt-6-luna/low standard=default/medium deep=gpt-6.2-astra/high' "$(cxs models --refresh)"
check "tier deep pinned" "--model gpt-6.2-astra --effort high" "$(cxs tier deep)"
cxs models --pin deep gpt-6.2-astra mega >/dev/null; check "pin bad effort rejected" 2 "$?"
cxs models --pin light gpt-gone low >/dev/null
check "pinned model gone: rule mapping + warning" $'changed=false\nmapping: light=gpt-6-luna/low standard=default/medium deep=gpt-6.2-astra/high\nwarning: pinned light model gpt-gone is not in the catalog; using gpt-6-luna/low' "$(cxs models --refresh)"
check "pinned entry kept in the file" yes "$(grep -qE '^  light: +\{ model: gpt-gone, effort: low, pinned: true \}' "$yaml" && echo yes || echo no)"
check "tier uses rule for a gone pin" "--model gpt-6-luna --effort low" "$(cxs tier light)"
cxs models --pin light default low >/dev/null
check "pin default model" "--effort low" "$(cxs tier light)"
printf '{"error":"timeout"}' > "$cx/cat-bad.json"
g0=$(gen)
check "catalog failure keeps the existing mapping" $'changed=false\nmapping: light=default/low standard=default/medium deep=gpt-6.2-astra/high\nwarning: catalog read failed; keeping existing mapping' "$(cat=$cx/cat-bad.json cxs models --refresh)"
check "catalog failure leaves the file" "model/list|$g0" "$(sed -n 's/^source: \([^ ]*\).*/\1/p' "$yaml" | tr -d '\r')|$(gen)"
echo '{"model_error_seen":true}' > "$cache"
cat=$cx/cat-bad.json cxs models >/dev/null
check "catalog failure keeps the model-error trigger" true "$(jq -r .model_error_seen "$cache" | tr -d '\r')"
cxs models >/dev/null
check "next good read clears it" false "$(jq -r .model_error_seen "$cache" | tr -d '\r')"
rm -f "$yaml"
check "fallback on catalog error" $'changed=true\nmapping: light=default/low standard=default/medium deep=default/high\nwarning: model catalog unavailable (timeout); fallback mapping written' "$(cat=$cx/cat-bad.json cxs models)"
check "fallback source" fallback "$(sed -n 's/^source: \([^ ]*\).*/\1/p' "$yaml" | tr -d '\r')"
cxs models --pin deep gpt-6.2-astra high >/dev/null
check "fallback rewrite keeps pinned tiers" "mapping: light=default/low standard=default/medium deep=gpt-6.2-astra/high" "$(cat=$cx/cat-bad.json cxs models --refresh | sed -n 2p)"
rm -f "$yaml"; printf '{"models":[]}' > "$cx/cat-empty.json"
check "fallback on empty catalog" "mapping: light=default/low standard=default/medium deep=default/high" "$(cat=$cx/cat-empty.json cxs models | sed -n 2p)"
rm -f "$yaml"
jq '.models |= map(select(.id | test("luna") | not))' "$fx/catalog.json" | tr -d '\r' > "$cx/cat-noluna.json"
check "no light model: default/low" "mapping: light=default/low standard=default/medium deep=default/xhigh" "$(cat=$cx/cat-noluna.json cxs models | sed -n 2p)"
rm -f "$yaml"
jq '.models = [{id: "gpt-5.3-codex-spark", model: "gpt-5.3-codex-spark", hidden: false, isDefault: false, supportedReasoningEfforts: [{reasoningEffort: "low"}]}] + .models' \
  "$fx/catalog.json" | tr -d '\r' > "$cx/cat-spark.json"
check "visible spark listed first is not light" "mapping: light=gpt-6-luna/low standard=default/medium deep=default/xhigh" "$(cat=$cx/cat-spark.json cxs models | sed -n 2p)"
rm -f "$yaml"
jq '.models |= map(if .id == "gpt-6-luna" then .supportedReasoningEfforts = [{reasoningEffort: "high"}, {reasoningEffort: "medium"}] else . end)
  | .models |= map(if .isDefault then .supportedReasoningEfforts = [{reasoningEffort: "low"}, {reasoningEffort: "high"}] else . end)' \
  "$fx/catalog.json" | tr -d '\r' > "$cx/cat-var.json"
printf 'model = "not-in-catalog"\n' > "$cx/home/config.toml"
check "light lowest effort; deep from isDefault" "mapping: light=gpt-6-luna/medium standard=default/medium deep=default/high" "$(cat=$cx/cat-var.json cxs models | sed -n 2p)"
cxs mode on >/dev/null
cxs result model light >/dev/null
check "disabled tier drops the model" "--effort medium" "$(cxs tier light)"
cxs clear; rm -f "$yaml"
check "tier without a mapping file" "--effort high" "$(cxs tier deep)"

# Rollout lookup (model-of) and companion jobs, against fixture rollouts
ra=01a22624-8cc1-7501-a148-000000000001 rb=01a22624-8cc1-7501-a148-000000000002 rc=01a22624-8cc1-7501-a148-000000000003
rd="$cx/home/sessions/2026/11/29"; mkdir -p "$rd"
tc() { printf '{"timestamp":"2026-11-29T07:11:01.410Z","type":"turn_context","payload":{"turn_id":"t","cwd":"C:\\\\repo","model":"%s","effort":"%s","collaboration_mode":{"mode":"default","settings":{"model":"%s","reasoning_effort":"%s"}}}}\n' "$1" "$2" "$1" "$2"; }
msg() { printf '{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"--effort low\\nTASK: %s \\u2014 rename\\nGOAL: x"}]}}\n' "$1"; }
done_ok='{"type":"event_msg","payload":{"type":"task_complete","turn_id":"t","duration_ms":7747}}'
done_err='{"type":"event_msg","payload":{"type":"task_complete","turn_id":"t","error":{"message":"The model is not supported.","codex_error_info":"model_not_found"}}}'
{ echo '{"type":"session_meta","payload":{"id":"x"}}'; msg T-12; tc gpt-6-luna low; echo "$done_ok"; } > "$rd/rollout-2026-11-29T10-11-16-$ra.jsonl"
{ msg T-1; tc gpt-5.3-codex-spark medium; echo "$done_err"; } > "$rd/rollout-2026-11-29T10-10-59-$rb.jsonl"
{ msg T-30; tc gpt-6.2-astra low; echo "$done_ok"; tc gpt-6.2-astra high; echo "$done_ok"; } > "$rd/rollout-2026-11-29T10-12-00-$rc.jsonl"
check "model-of by task key" "model=gpt-6-luna effort=low error=none" "$(cxs model-of T-12)"
check "model-of key is bounded" "model=gpt-5.3-codex-spark effort=medium error=model_not_found" "$(cxs model-of T-1)"
check "model-of by thread id" "model=gpt-6-luna effort=low error=none" "$(cxs model-of $ra)"
check "model-of last turn of a resumed thread" "model=gpt-6.2-astra effort=high error=none" "$(cxs model-of T-30)"
check "model-of unknown key" unknown "$(cxs model-of T-99)"
check "model-of --since" unknown "$(cxs model-of T-12 --since 2099-01-01T00:00:00Z)"
check "job-find by rollout thread" "job=task-a status=completed thread=$ra elapsed=1m5s" "$(cxs job-find T-12)"
check "job-find before the rollout" "job=task-new status=running thread=none elapsed=0s" "$(cxs job-find T-77 --since 2026-11-29T07:30:00Z)"
check "job-find nothing" "job=none" "$(cxs job-find T-77 --since 2099-01-01T00:00:00Z)"
check "job-find two candidates is none" "job=none" "$(cxs job-find T-77 --since 2026-11-29T07:00:00Z)"
check "job-wait done" "job=task-a status=completed elapsed=1m5s" "$(cxs job-wait task-a)"
check "job-wait default timeout" "job=task-run status=running elapsed=1200000ms timeout=true" "$(cxs job-wait task-run)"
check "job-wait minutes" "job=task-run status=running elapsed=60000ms timeout=true" "$(cxs job-wait task-run 1)"
check "job-wait unknown job" "job=task-gone status=unknown" "$(cxs job-wait task-gone)"
o=$(cxs job-result task-a)
check "job-result text + thread" "STATUS: done|thread=$ra" "$(head -n1 <<<"$o")|$(tail -n1 <<<"$o")"
check "job-result classifies ok" ok "$(printf '%s\n' "$o" | cxs classify)"
check "job-result missing job" "thread=none" "$(cxs job-result task-gone)"
check "job-cancel" "cancelled=true" "$(FOREMAN_CODEX_COMPANION="$cx/plugin/scripts/codex-companion.mjs" cxs job-cancel task-run)"
check "job-cancel failure" "cancelled=false" "$(cxs job-cancel task-gone)"

# Behaviour rules: each phrase must stay in SKILL.md or a reference, so moving
# a section into references/ keeps them; lines are joined so rewrapping is fine.
ruletext=$(cat "$here/SKILL.md" "$here"/references/*.md | tr -s '\r\n\t ' ' ')
has_rule() { # name phrase...; every phrase must appear, each searched literally
  local p miss=
  for p in "${@:2}"; do printf '%s' "$ruletext" | grep -qF -- "$p" || miss="$miss[$p]"; done
  check "rule $1" "" "$miss"
}
has_rule "C6 mid-task change" 'The user changes the ask mid-task'
has_rule "C8 PR URL" 'Every PR as its full `https://` URL'
has_rule "C8 final message stands alone" 'stands alone'
has_rule "C9 smallest alternative" 'smallest alternative'
has_rule "C10 effort" 'effort: "low"'
has_rule "C10 bug regression test" 'the reproduction becomes its regression test'
has_rule "D12 verified diff commit" "committing an agent's diff you have verified"
has_rule "A3 paste moments" 'only in the final report'
has_rule "one-shot stays open" 'stays open across gates'
has_rule "gates stay with you" 'gates stay with you'
has_rule "beads plan folder" 'No plan folder means no tracking'
has_rule "contract pointer" 'gives every agent the standing contract (`references/agent-contract.md`'
has_rule "description is job" "Give every Agent call a short \`description\`: it is the row's job"
has_rule "queued claim" 'the hook then takes over that row instead of opening a new one'
has_rule "TaskStop row" 'no hook fires for a stopped agent'
has_rule "vision language" "in the conversation's language"
has_rule "vision hide beside others" 'never offer `stop`' 'On yes run `hide`' 'run `show`'
has_rule "vision show after start" 'once it succeeds run `show` too' 'unless it prints an error'
has_rule "vision failed status" 'A failed `status`' 'pass its message on and ask nothing'
has_rule "mode-on reads no codex.md" 'read `references/codex.md` only at the first Codex dispatch' 'One Bash call'
has_rule "write probe at the first write task" '`claude write unknown` - no write probe yet this session: run `probe`, then `route write` again' 'only while no other Codex task runs' '`claude write probe waits`'
has_rule "plan-marked parallel" 'Plan-marked parallel tasks run in parallel' 'each with `isolation: "worktree"`' 'land them one at a time' 'not a BASE..HEAD range'
has_rule "A2 land reviewed sha" 'land the commit the review passed' 'commits added since get reviewed first'
has_rule "A3 untracked in combined diff" '`git status --untracked-files=all`'
has_rule "A4 silent is not gone" 'Silent is not gone' 'in the same isolation (worktree) as the one it replaces'
has_rule "baseRef ask" 'warns that `worktree.baseRef` is not `head`, ask once per' 'Set `worktree.baseRef` to `head` in your settings.json?' 'step 7 of `${CLAUDE_SKILL_DIR}/INSTALL.md`' 'on `STOP` pass it on and change nothing' 'On no change nothing'
has_rule "parallel readiness check" 'Readiness check at every completion' '`Parallel check: held <task> (<why>)`'
has_rule "board closed on land" 'In the same Bash call as the land, close its board rows:' '`foreman-state.sh set <agentId> done "<sha>"` for its implementer and each reviewer' 'A resumed agent (fix round) reopens its row; close it again once the re-review passes'
has_rule "heavy task limit" 'or use the GPU run at most 2 at a time unless the user says otherwise' "(\`df -h\` on the work's volume) and hold it while under 15 GB free"
has_rule "user-decision finding" 'A finding that touches a decision, threshold or rule the user set goes to the user whatever its severity, even Minor.'
check "SKILL.md step 2 points to heavy task limit" yes "$(tr -s '\r\n\t ' ' ' < "$here/SKILL.md" | grep -qF 'Simulator, native-build and GPU tasks: at most 2 at once' && echo yes || echo no)"
check "SKILL.md step 2 points to called-skills parallel" yes "$(tr -s '\r\n\t ' ' ' < "$here/SKILL.md" | grep -qF "This holds inside a called skill's controller loop too; see references/called-skills.md." && echo yes || echo no)"

# Sections moved out of SKILL.md: the reference exists and SKILL.md points to it
for r in called-skills one-shot wiring; do
  check "reference $r exists" yes "$([ -s "$here/references/$r.md" ] && echo yes || echo no)"
done
for r in called-skills one-shot beads wiring; do
  check "SKILL.md points to $r" yes "$(grep -qF "references/$r.md" "$here/SKILL.md" && echo yes || echo no)"
done

# ceiling = words after the 1.12.0 shrink + 15%, plus 162 for the mode-on call and Codex consent rules
# moved in from references/codex.md (2.6.0) so mode-on reads no reference; prune before raising it
words=$(wc -w < "$here/SKILL.md" | tr -d ' \r')
check "SKILL.md word ceiling" yes "$([ "$words" -le 3120 ] && echo yes || echo "no ($words words > 3120)")"

echo "foreman eval: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
