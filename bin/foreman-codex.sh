#!/usr/bin/env bash
# Foreman's Codex integration: preflight, model mapping, routing, circuit breaker,
# result classification, rollout lookup and companion job control. Plain English lines
# on stdout; the master translates user notices. Rules: references/codex.md.
#
# Files ($CLAUDE_CONFIG_DIR, default ~/.claude):
#   foreman/state/codex-<sid>.json  session state (breaker, mode, tasks)   — this script only
#   foreman/codex-cache.json        per Codex/plugin version: write probe, model_error_seen
#   foreman/codex-models.yaml       tier -> model/effort (bin/codex-models.mjs)
#   foreman/codex.conf              optional key=value settings (see `conf`)
#   foreman/probe/run.*/            write-probe scratch repos, a fresh one per probe (old ones swept)
#   foreman/codex-log.jsonl         append-only routing log (route, result, usage); `stats` reads it, clear/off keep it
#
# Commands: preflight | probe [--force] | models [--refresh | --pin <tier> <model|default> <effort>]
#   | tier <light|standard|deep> | mode [on|off] | route <write|read|diagnose> [--key <key>]
#   | route review --key <key> --files <n> --lines <n> | classify [file|-]
#   | result <class> [detail] [--key <key>] | task <key> [k=v ...] | model-of <key|thread-id> [--since <iso>]
#   | usage [--key <key>] | stats [--days <n>] | job-find <key> [--since <iso>] | job-wait <jobId> [minutes] | job-result <jobId>
#   | job-cancel <jobId> | conf [<key>] | show | clear
#
# External calls, overridable for tests: codex (PATH), plugin root (CLAUDE_CONFIG_DIR's
# plugins/installed_plugins.json), FOREMAN_CODEX_COMPANION (companion .mjs path),
# FOREMAN_CODEX_CATALOG (model/list fixture), FOREMAN_CODEX_RATELIMITS (rateLimits fixture),
# FOREMAN_CODEX_PROBE_TIMEOUT (seconds, default 150), CODEX_HOME (config.toml, sessions/).

here="$(cd "$(dirname "$0")" && pwd)"
sid=${CLAUDE_CODE_SESSION_ID//[^a-zA-Z0-9-]/} # builtins at startup: every fork costs ~50 ms on Windows
cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
fdir="$cfg/foreman"
sdir="$fdir/state"
st="$sdir/codex-$sid.json"
cache="$fdir/codex-cache.json"
yaml="$fdir/codex-models.yaml"
confile="$fdir/codex.conf"
logf="$fdir/codex-log.jsonl"
probe="$fdir/probe"
chome="${CODEX_HOME:-$HOME/.codex}"
[ -d "$sdir" ] || mkdir -p "$sdir" || exit 1

CONF_KEYS="codex_default cooldown_minutes cooldown_max_minutes max_codex_retries max_parallel_codex proactive_usage_check usage_threshold_percent refresh_days codex_task_timeout_minutes review_min_files review_min_lines review_effort"
FIELDS=" executor tier effort model_requested model_actual dispatched_at attempts status fallback_from reason agent_id "
UUID='[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'

j() { jq "$@" | tr -d '\r'; } # Windows jq ends lines with \r
tmo() { if command -v timeout >/dev/null 2>&1; then timeout "$@"; else shift; "$@"; fi; }
now_iso() { j -nr 'now | floor | todate'; }
iso_of() { j -nr --argjson e "$1" '$e | floor | todate'; }
epoch() { j -nr --arg t "$1" '$t | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601' 2>/dev/null; }
die() { echo "foreman-codex: $1" >&2; exit "${2:-2}"; }
need_sid() { [ -n "$sid" ] || die "no session id" 1; }

conf_load() { # one pass over codex.conf with builtins only (forks are slow on Windows); last line per key wins
  local line k v
  for k in $CONF_KEYS; do unset "cv_$k"; done # an inherited cv_* env var must not pose as a setting
  [ -r "$confile" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line//$'\r'/}
    [[ $line =~ ^[[:space:]]*([a-z_]+)[[:space:]]*=[[:space:]]*(.*)$ ]] || continue
    k=${BASH_REMATCH[1]} v=${BASH_REMATCH[2]}
    case " $CONF_KEYS " in *" $k "*) printf -v "cv_$k" '%s' "${v%"${v##*[![:space:]]}"}" ;; esac
  done < "$confile"
}
conf_load

conf() { # key -> effective value (codex.conf over the built-in default)
  local d v n="cv_$1"
  case "$1" in
    codex_default) d=ask ;; cooldown_minutes) d=30 ;; cooldown_max_minutes) d=240 ;;
    max_codex_retries) d=2 ;; max_parallel_codex) d=3 ;; proactive_usage_check) d=false ;;
    usage_threshold_percent) d=15 ;; refresh_days) d=7 ;; codex_task_timeout_minutes) d=20 ;;
    review_min_files) d=3 ;; review_min_lines) d=100 ;; review_effort) d=medium ;;
    *) return 1 ;;
  esac
  v=${!n:-}
  case "$d" in
    ask) case "$v" in ask|on|off) ;; *) v=$d ;; esac ;;
    false) case "$v" in true|false) ;; *) v=$d ;; esac ;;
    medium) case "$v" in none|minimal|low|medium|high|xhigh) ;; *) v=$d ;; esac ;;
    *) [[ $v =~ ^[0-9]+$ ]] || v=$d ;;
  esac
  echo "$v"
}

# shortcut: no rotation, and appends take no lock, so concurrent writers can tear a line (stats skips
# torn lines); add rotation and a lock once the file passes ~5 MB or stats gets slow
logev() { j -cn --arg ts "$(now_iso)" --arg sid "$sid" "$@" '$ARGS.named' >> "$logf" 2>/dev/null; }

lock() { # serialize state writes; a lock dir older than ~6s is a dead writer's
  until mkdir "$st.lock" 2>/dev/null; do
    m=$(stat -c %Y "$st.lock" 2>/dev/null || stat -f %m "$st.lock" 2>/dev/null)
    case "$m" in ''|*[!0-9]*) ;; *) [ $(($(date +%s) - m)) -gt 6 ] && rmdir "$st.lock" 2>/dev/null ;; esac
    sleep 0.05
  done
  trap 'rmdir "$st.lock" 2>/dev/null' EXIT
}

init_state() {
  j -n --arg now "$(now_iso)" --argjson cd "$(conf cooldown_minutes)" '{session_started_at: $now,
    preflight: null, codex_mode: "off", codex_write: null, sandbox_failures: 0, disabled_tiers: [],
    breaker: {state: "available", cooldown_until: null, cooldown_minutes_current: $cd, last_error_class: null},
    usage: {last_checked_at: null, remaining_percent: null, checked_at_tasks: 0}, tasks: {}}'
}
state() { if jq -e . "$st" >/dev/null 2>&1; then tr -d '\r' < "$st"; else init_state; fi; }
get() { state | j -r "$@"; }
put() { # jq args + filter; rewrites the session state
  local out; out=$(state | j "$@") && [ -n "$out" ] && printf '%s\n' "$out" > "$st.tmp" && mv "$st.tmp" "$st"
}
cache_get() { j -r "$1" "$cache" 2>/dev/null; }
cache_put() {
  local out; out=$( { jq -e . "$cache" >/dev/null 2>&1 && tr -d '\r' < "$cache" || echo '{}'; } | j "$@") &&
    [ -n "$out" ] && printf '%s\n' "$out" > "$cache.tmp" && mv "$cache.tmp" "$cache"
}

plugins_json="$cfg/plugins/installed_plugins.json"
plugin_root() {
  local p; p=$(j -r '.plugins["codex@openai-codex"][0].installPath // empty' "$plugins_json" 2>/dev/null)
  [ -n "$p" ] || return 1
  command -v cygpath >/dev/null 2>&1 && p=$(cygpath -u "$p")
  [ -f "$p/agents/codex-rescue.md" ] && echo "$p"
}
plugin_version() { j -r '.plugins["codex@openai-codex"][0].version // empty' "$plugins_json" 2>/dev/null; }
companion() { if [ -n "${FOREMAN_CODEX_COMPANION:-}" ]; then echo "$FOREMAN_CODEX_COMPANION"; else echo "$(plugin_root)/scripts/codex-companion.mjs"; fi; }
codex_version() { tmo 20 codex --version 2>/dev/null | tr -d '\r' | head -n1; }
config_model() { # top-level model = "..." in Codex's config.toml (read only, never written)
  sed -n '/^[[:space:]]*\[/q; s/^[[:space:]]*model[[:space:]]*=[[:space:]]*["'\'']\([^"'\'']*\)["'\''].*/\1/p' "$chome/config.toml" 2>/dev/null | tr -d '\r' | head -n1
}

run_tree() { # <seconds> <cmd...>: run, and at the deadline kill the whole process tree (exit 124)
  local secs=$1 pid w; shift
  "$@" & pid=$!
  for ((w = 0; w < secs * 10; w++)); do kill -0 "$pid" 2>/dev/null || { wait "$pid"; return; }; sleep 0.1; done
  # Git Bash: node and the codex it starts are Windows processes, so kill them by Windows pid
  if [ -r "/proc/$pid/winpid" ] && command -v taskkill >/dev/null 2>&1; then taskkill //PID "$(cat "/proc/$pid/winpid")" //T //F >/dev/null 2>&1
  else pkill -TERM -P "$pid" 2>/dev/null; kill "$pid" 2>/dev/null; fi
  wait "$pid" 2>/dev/null
  return 124
}

do_probe() { # [--force] -> write=true|false, cached per Codex + plugin version; write=unknown (not cached) when the run did not finish
  local cv pv w tok ok=false comp pd rc=1
  cv=$(codex_version); pv=$(plugin_version)
  if [ "${1:-}" != --force ] && [ "$(cache_get '.codex_version // ""')" = "$cv" ] && [ "$(cache_get '.plugin_version // ""')" = "$pv" ]; then
    w=$(cache_get '.codex_write'); case "$w" in true|false) echo "write=$w"; return ;; esac
  fi
  comp=$(companion)
  # A fresh repo per run: an interrupted run can leave its dir locked ("Device or resource busy" on
  # Windows), so old runs are only swept, best effort; past 10 min, so another session's run keeps its own.
  find "$probe" -mindepth 1 -maxdepth 1 -mmin +10 -exec rm -rf {} + >/dev/null 2>&1
  pd=$(mkdir -p "$probe" && mktemp -d "$probe/run.XXXXXX") || { echo "write=unknown"; return; }
  git -C "$pd" init -q >/dev/null 2>&1
  tok="foreman-probe-$(date +%s)-$RANDOM$RANDOM"
  # Run from the probe repo so the companion files the job under it, not the user's workspace.
  if [ -f "$comp" ]; then
    ( cd "$pd" && run_tree "${FOREMAN_CODEX_PROBE_TIMEOUT:-150}" node "$comp" task --write --effort low --cwd "$pd" \
      "Create the file .foreman/codex-write-probe.txt containing exactly this one line: $tok
Do nothing else. Do not commit. Do not use skills, plugins or their workflows (e.g. superpowers brainstorming/planning); do the task directly." ) >/dev/null 2>&1
    rc=$?
  fi
  grep -qsF "$tok" "$pd/.foreman/codex-write-probe.txt" && ok=true
  # Only a finished run (companion exit 0) without the file is a real negative worth caching.
  [ "$ok" = true ] || [ "$rc" -eq 0 ] || { echo "write=unknown"; return; }
  cache_put --arg cv "$cv" --arg pv "$pv" --argjson w "$ok" --arg at "$(now_iso)" \
    '.codex_version = $cv | .plugin_version = $pv | .codex_write = $w | .probed_at = $at | .model_error_seen //= false'
  echo "write=$ok"
}

usage_fetch() { # quota line from the app-server (slow: run it outside the state lock)
  local a=() l
  [ -n "${FOREMAN_CODEX_RATELIMITS:-}" ] && a=(--fixture "$FOREMAN_CODEX_RATELIMITS")
  l=$(tmo 30 node "$here/codex-usage.mjs" "${a[@]}" 2>/dev/null | tr -d '\r' | head -n1)
  echo "${l:-unknown}"
}
limit_reset() { # ISO end of the full rateLimits window, or nothing (slow: outside the lock)
  local a=(--reset)
  [ -n "${FOREMAN_CODEX_RATELIMITS:-}" ] && a+=(--fixture "$FOREMAN_CODEX_RATELIMITS")
  tmo 30 node "$here/codex-usage.mjs" "${a[@]}" 2>/dev/null | tr -d '\r' | head -n1
}
usage_store() { # quota line [key] [phase] -> session state + log (caller holds the lock)
  local r; r=$(printf '%s' "$1" | sed -n 's/^remaining=\([0-9]*\)%.*/\1/p')
  logev --arg ev usage --arg key "${2:-}" --arg phase "${3:-}" --arg remaining "${r:-unknown}"
  put --arg at "$(now_iso)" --arg r "$r" '.usage.last_checked_at = $at
    | .usage.remaining_percent = (if $r == "" then null else ($r | tonumber) end)
    | .usage.checked_at_tasks = ([.tasks[] | select(.executor == "codex")] | length)'
}

mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }
find_rollout() { # <key|thread-id> [since] -> newest rollout path holding "TASK: <key>" (bounded)
  local root="$chome/sessions" k="$1" nf=() f
  [ -d "$root" ] || return 0
  [ -n "${2:-}" ] && nf=(-newermt "$2")
  if [[ $k =~ ^$UUID$ ]]; then find "$root" -type f -name "rollout-*-$k.jsonl" "${nf[@]}" 2>/dev/null | head -n1; return; fi
  k=$(printf '%s' "$k" | tr -cd 'A-Za-z0-9_.-'); [ -n "$k" ] || return 0
  find "$root" -type f -name 'rollout-*.jsonl' "${nf[@]}" -exec grep -lE "TASK: ${k//./\\.}([^A-Za-z0-9_.-]|\$)" {} + 2>/dev/null |
    while IFS= read -r f; do printf '%s\t%s\n' "$(mtime "$f")" "$f"; done | sort -rn | head -n1 | cut -f2-
}
since_arg() { [ "${1:-}" = --since ] && printf '%s' "${2:-}"; }

parse_reset() { # text -> ISO time from "try again at <time>", or nothing
  local x e now
  x=$(printf '%s\n' "$1" | grep -ioE 'try again at [^!?]*' | head -n1 | sed -E 's/^[Tt]ry again at //; s/\.( |$).*//; s/\.$//; s/([0-9])(st|nd|rd|th)/\1/g')
  [ -n "$x" ] || return 0
  e=$(date -d "$x" +%s 2>/dev/null) || return 0 # GNU date; elsewhere no reset, cooldown applies
  now=$(date +%s)
  [ "$e" -lt "$now" ] && [ "$e" -gt $((now - 86400)) ] && e=$((e + 86400)) # bare clock time already past today
  [ "$e" -gt "$now" ] && iso_of "$e"
}

breaker_line() { get '"breaker=\(.breaker.state)" + (if .breaker.state == "cooling_down" then " until=\(.breaker.cooldown_until)" else "" end)'; }

cmd=${1:-show}
case "$cmd" in
  preflight)
    need_sid
    cli=false plugin=false reason= hint=
    if ! command -v codex >/dev/null 2>&1; then
      reason=not-installed hint="Install the Codex CLI: npm install -g @openai/codex"
    else
      cli=true
      if ! plugin_root >/dev/null; then
        reason=plugin-missing hint="/plugin marketplace add openai/codex-plugin-cc, /plugin install codex@openai-codex, /reload-plugins, /codex:setup"
      else
        plugin=true
        tmo 30 codex login status >/dev/null 2>&1 || reason=not-logged-in hint='!codex login'
      fi
    fi
    # No write probe here: it runs only after consent (`probe`).
    if [ -n "$reason" ]; then
      lock
      put --argjson c "$cli" --argjson p "$plugin" --arg r "$reason" \
        '.preflight = {cli: $c, plugin: $p, auth: false, reason: $r} | .codex_mode = "off"'
      echo "off $reason"; echo "$hint"; exit 0
    fi
    l=; [ "$(conf proactive_usage_check)" = true ] && l=$(usage_fetch) # slow reads stay outside the lock
    lock
    put '.preflight = {cli: true, plugin: true, auth: true, reason: null}'
    echo ok
    if [ -n "$l" ]; then
      usage_store "$l"
      echo "usage=$(printf '%s\n' "$l" | sed -n 's/^remaining=\([0-9]*%\).*/\1/p; /^unknown$/p')"
    fi
    ;;
  probe)
    [ -z "${2:-}" ] || [ "$2" = --force ] || die "usage: probe [--force]"
    w=$(do_probe "${2:-}" | sed 's/^write=//') # minutes at most: runs outside the state lock
    if [ -n "$sid" ]; then
      lock
      [ "$(get '.sandbox_failures // 0')" -ge 2 ] && w=false # the session's sandbox cut outlives a re-probe
      # unknown (the run did not finish): no Codex writes this session, nothing cached
      put --argjson w "$([ "$w" = true ] && echo true || echo false)" '.codex_write = $w'
    fi
    echo "write=$w"
    ;;
  models)
    if [ "${2:-}" = --pin ]; then
      node "$here/codex-models.mjs" pin --file "$yaml" "${@:3}" 2>/dev/null | tr -d '\r'
      exit "${PIPESTATUS[0]}"
    fi
    [ -z "${2:-}" ] || [ "$2" = --refresh ] || die "usage: models [--refresh | --pin <tier> <model|default> <effort>]"
    a=()
    [ "${2:-}" = --refresh ] && a+=(--force)
    me=$(cache_get '.model_error_seen // false')
    [ "$me" = true ] && a+=(--model-error)
    [ -n "${FOREMAN_CODEX_CATALOG:-}" ] && a+=(--catalog "$FOREMAN_CODEX_CATALOG")
    out=$(tmo 60 node "$here/codex-models.mjs" ensure --file "$yaml" --codex-version "$(codex_version)" \
      --config-model "$(config_model)" --refresh-days "$(conf refresh_days)" "${a[@]}" 2>/dev/null | tr -d '\r')
    if [ -z "$out" ]; then
      echo "changed=false"
      if [ -s "$yaml" ]; then echo "warning: mapping generator failed; keeping existing mapping"
      else echo "mapping: light=default/low standard=default/medium deep=default/high"; echo "warning: mapping generator failed; Codex defaults used"; fi
      exit 0
    fi
    # a failed catalog read left the file as it was, so the model-error trigger must stay for the retry
    [ "$me" = true ] && ! grep -q '^warning: catalog read failed' <<< "$out" && cache_put '.model_error_seen = false'
    echo "$out"
    ;;
  tier)
    case "${2:-}" in light|standard|deep) ;; *) die "usage: tier light|standard|deep" ;; esac
    a=()
    [ -n "$sid" ] && [ "$(get --arg t "$2" '.disabled_tiers | index($t) != null')" = true ] && a=(--no-model)
    node "$here/codex-models.mjs" tier --file "$yaml" "$2" "${a[@]}" 2>/dev/null | tr -d '\r'
    ;;
  mode)
    need_sid
    case "${2:-}" in on|off) lock; put --arg m "$2" '.codex_mode = $m' ;; '') ;; *) die "usage: mode [on|off]" ;; esac
    get '.codex_mode'
    ;;
  route)
    need_sid
    role=${2:-}
    case "$role" in write|read|review|diagnose) ;; *) die "usage: route write|read|diagnose [--key <key>] | route review --key <key> --files <n> --lines <n>" ;; esac
    key= files= lines=
    set -- "${@:3}"
    while [ $# -gt 0 ]; do
      [ $# -ge 2 ] || die "route: $1 needs a value"
      case "$1" in
        --key) key=$(printf '%s' "${2:-}" | tr -cd 'A-Za-z0-9_.-') ;;
        --files) files=${2:-} ;;
        --lines) lines=${2:-} ;;
        *) die "route: unknown argument $1" ;;
      esac
      shift 2
    done
    [ "$role" = review ] && { [[ $files =~ ^[0-9]+$ ]] && [[ $lines =~ ^[0-9]+$ ]] || die "usage: route review --key <key> --files <n> --lines <n>"; }
    rout() { # print the decision, log it, stop
      local o=${1%% *} r=; [ "$o" != "$1" ] && r=${1#* }
      # a read-only role's record lets `result` keep its sandbox class off the write cut
      case "$role:$o" in review:codex|review:probe|diagnose:codex|diagnose:probe)
        [ -n "$key" ] && put --arg k "$key" --arg r "$role" '.tasks[$k] = ((.tasks[$k] // {}) + {role: $r})' ;; esac
      logev --arg ev route --arg key "$key" --arg role "$role" --arg outcome "$o" --arg reason "$r"
      echo "$1"; exit 0
    }
    rd() { get '[.codex_mode, .breaker.state, (.breaker.cooldown_until // ""), (.codex_write | tostring),
      (.usage.remaining_percent // "" | tostring), ([.tasks[] | select(.executor == "codex" and .status == "running")] | length),
      ([.tasks[] | select(.executor == "codex")] | length), (.usage.checked_at_tasks // 0)] | join("|")'; }
    small=false
    [ "$role" = review ] && [ "$files" -lt "$(conf review_min_files)" ] && [ "$lines" -lt "$(conf review_min_lines)" ] && small=true
    # The quota read is slow, so it runs before the lock; its result is stored under the lock.
    # review and diagnose always read it (quota gate); write and read only with proactive_usage_check.
    l= gate=false
    IFS='|' read -r mode _ _ _ _ _ ntasks checked <<< "$(rd)"
    case "$role" in
      review|diagnose) gate=true; [ "$mode" = on ] && [ "$small" = false ] && l=$(usage_fetch) ;;
      *) [ "$(conf proactive_usage_check)" = true ] && { gate=true; [ "$mode" = on ] && [ $((ntasks - checked)) -ge 10 ] && l=$(usage_fetch); } ;;
    esac
    lock
    case "$role" in review|diagnose) [ -n "$l" ] && usage_store "$l" "$key" before ;; *) [ -n "$l" ] && usage_store "$l" ;; esac
    IFS='|' read -r mode bst until cw rem running ntasks checked <<< "$(rd)"
    [ "$mode" = on ] || rout "claude mode off"
    [ "$bst" = auth_lost ] && rout "claude auth_lost"
    ue=$(epoch "$until"); now=$(date +%s)
    [ "$bst" = cooling_down ] && [ "${ue:-0}" -gt "$now" ] && rout "claude cooling until $until"
    [ "$role" = write ] && [ "$cw" != true ] && [ "$cw" != null ] && rout "claude write disabled"
    [ "$small" = true ] && rout "claude below-size"
    case "$role" in review|diagnose) [ -z "$rem" ] && rout "claude usage unknown" ;; esac
    if [ "$gate" = true ] && [ -n "$rem" ] && [ "$rem" -lt "$(conf usage_threshold_percent)" ]; then
      case "$role" in review|diagnose) rout "claude quota" ;; *) rout "claude usage below threshold" ;; esac
    fi
    [ "$running" -ge "$(conf max_parallel_codex)" ] && rout "claude max parallel reached"
    if [ "$role" = write ] && [ "$cw" = null ]; then # not probed this session: the write probe is one more Codex job, so it runs alone
      [ "$running" -eq 0 ] && [ "$bst" = available ] && rout "claude write unknown"
      rout "claude write probe waits"
    fi
    case "$bst" in
      cooling_down) # cooldown over: this task is the one probe, sent alone
        [ "$running" -gt 0 ] && rout "claude probe waits for running tasks"
        put --arg k "$key" '.breaker.state = "probing" | .breaker.probe_key = (if $k == "" then null else $k end)'
        rout probe ;;
      probing) rout "claude probe in flight" ;;
      *) rout codex ;;
    esac
    ;;
  classify)
    if [ "${2:--}" = - ]; then txt=$(cat); else txt=$(cat "$2" 2>/dev/null); fi
    # job-result's trailer (thread=, Codex session ID:, Resume in Codex:) is not Codex's answer
    txt=$(printf '%s\n' "$txt" | tr -d '\r' | tr '[:upper:]' '[:lower:]' | grep -vE '^[[:space:]]*(thread=|codex session id:|resume in codex:)')
    has() { printf '%s' "$txt" | grep -qE -- "$1"; }
    [ -n "$(printf '%s' "$txt" | tr -d '[:space:]')" ] || { echo transient; exit 0; }
    s=$(printf '%s\n' "$txt" | grep -oE '^[[:space:]>*`#-]*status:[[:space:]*`]*(done|blocked|failed)' | head -n1 | grep -oE '(done|blocked|failed)$')
    if [ -n "$s" ]; then
      # Codex answered: its own text may mention 401, rate limits or networks as part of the work,
      # so only a write failure counts as a signal.
      [ "$s" != done ] && has 'permission denied|read-only' && { echo sandbox; exit 0; }
      case "$s" in done) echo ok ;; *) echo "$s" ;; esac
      exit 0
    fi
    # No STATUS line: companion or Codex error text.
    if has '(^|[^0-9a-z])401([^0-9a-z]|$)|unauthorized|not logged in|token_invalidated|access token could not be refreshed|sign in again|was revoked|has expired'; then echo auth; exit 0; fi
    if has 'usage limit|usage_limit|rate limit|rate_limit|(^|[^0-9a-z])429([^0-9a-z]|$)|try again at|reached your'; then
      r=$(parse_reset "$txt"); echo "limit${r:+ reset=$r}"; exit 0
    fi
    if has 'model_not_found|model not found|model .*not supported'; then echo model; exit 0; fi
    # "network error" is a transient signal, so the bare "network" sandbox signal skips it
    if printf '%s' "$txt" | sed 's/network error//g' | grep -qE 'permission denied|read-only|sandbox|approval|network'; then echo sandbox; exit 0; fi
    if has '(^|[^0-9a-z.])5[0-9]{2}([^0-9a-z.]|$)|timeout|timed out|econnreset|network error|server overloaded|serveroverloaded'; then echo transient; exit 0; fi
    echo invalid
    ;;
  result)
    need_sid
    cls=${2:-}; det= key=
    set -- "${@:3}"
    while [ $# -gt 0 ]; do
      case "$1" in
        --key) [ $# -ge 2 ] || die "result: --key needs a value"; key=$(printf '%s' "$2" | tr -cd 'A-Za-z0-9_.-'); shift 2 ;;
        *) det=$1; shift ;;
      esac
    done
    case "$cls" in ok|limit|auth|model|sandbox|transient|timeout|invalid|blocked|failed|rejected) ;;
      *) die "usage: result ok|limit|auth|model|sandbox|transient|timeout|invalid|blocked|failed|rejected [detail] [--key <key>]" ;; esac
    # the rateLimits reset beats the text one: same on every OS, read before taking the lock
    [ "$cls" = limit ] && { r=$(limit_reset); [ -n "$r" ] && det="reset=$r"; }
    lock
    IFS='|' read -r bst cur sf pk <<< "$(get '[.breaker.state, .breaker.cooldown_minutes_current, .sandbox_failures // 0, .breaker.probe_key // ""] | join("|")')"
    base=$(conf cooldown_minutes); max=$(conf cooldown_max_minutes); notice=
    # Probe transitions apply only to the probe's own result (its key, when route was given one).
    isprobe=false; [ "$bst" = probing ] && { [ -z "$pk" ] || [ "$key" = "$pk" ]; } && isprobe=true
    [ "$cls" = ok ] || put --arg c "$cls" '.breaker.last_error_class = $c'
    case "$cls" in
      ok)
        if [ "$isprobe" = true ]; then
          put --argjson b "$base" '.breaker |= (.state = "available" | .cooldown_until = null | .cooldown_minutes_current = $b | .probe_key = null)'
          notice="Codex is available again; eligible tasks go to Codex"
        fi ;;
      limit)
        # another task's limit during a probe is only recorded: the probe decides
        if [ "$bst" != auth_lost ] && { [ "$bst" != probing ] || [ "$isprobe" = true ]; }; then
          r=${det#reset=}; re=$(epoch "$r")
          if [ -n "$re" ] && [ "$re" -gt "$(date +%s)" ]; then until=$(iso_of "$re") # a known reset: no cap, no doubling
          else
            [ "$isprobe" = true ] && { cur=$((cur * 2)); [ "$cur" -gt "$max" ] && cur=$max; }
            until=$(iso_of $(( $(date +%s) + cur * 60 )))
          fi
          put --arg u "$until" --argjson c "$cur" '.breaker |= (.state = "cooling_down" | .cooldown_until = $u | .cooldown_minutes_current = $c | .probe_key = null)'
          [ "$bst" = cooling_down ] || notice="Codex usage limit reached; new tasks run on Claude until $until"
        fi ;;
      auth)
        put '.breaker.state = "auth_lost" | .breaker.cooldown_until = null | .breaker.probe_key = null'
        [ "$bst" = auth_lost ] || notice="Codex sign-in lost; all tasks run on Claude for the rest of this session (run: !codex login)" ;;
      sandbox)
        # review and diagnose run read-only by design: their denials say nothing about writing
        case "$(get --arg k "$key" '.tasks[$k].role // ""')" in review|diagnose) ;; *)
        sf=$((sf + 1))
        put --argjson n "$sf" '.sandbox_failures = $n | if $n >= 2 then .codex_write = false else . end'
        [ "$sf" -eq 2 ] && notice="Codex could not write twice; implementation tasks stay on Claude for the rest of this session" ;;
        esac ;;
      model)
        case "$det" in light|standard|deep) ;; *) die "usage: result model <light|standard|deep>" ;; esac
        cache_put '.model_error_seen = true'
        if [ "$(get --arg t "$det" '.disabled_tiers | index($t) != null')" != true ]; then
          put --arg t "$det" '.disabled_tiers += [$t]'
          notice="Codex model for tier $det is not available; that tier uses the Codex default model this session"
        fi ;;
    esac
    # A probe that ended without proving anything frees its slot: the next eligible task probes again.
    case "$cls" in ok|limit|auth) ;; *) [ "$isprobe" = true ] && put --arg u "$(now_iso)" '.breaker.state = "cooling_down" | .breaker.cooldown_until = $u | .breaker.probe_key = null' ;; esac
    # duration: this round, from the task's dispatched_at (empty when unknown)
    IFS='|' read -r tt te tm td <<< "$(get --arg k "$key" '.tasks[$k] // {} | [.tier // "", .effort // "", .model_actual // "", .dispatched_at // ""] | join("|")')"
    de=$(epoch "$td"); dur=; [ -n "$de" ] && dur=$(( $(date +%s) - de ))
    logev --arg ev result --arg key "$key" --arg class "$cls" --arg tier "$tt" --arg effort "$te" --arg model_actual "$tm" --arg duration_s "$dur"
    breaker_line
    [ -n "$notice" ] && echo "notice: $notice"
    ;;
  task)
    need_sid
    key=$(printf '%s' "${2:-}" | tr -cd 'A-Za-z0-9_.-')
    [ -n "$key" ] || die "usage: task <key> [field=value ...]"
    a=()
    for kv in "${@:3}"; do
      k=${kv%%=*}
      [ "$k" != "$kv" ] && [[ $FIELDS == *" $k "* ]] || die "task: field must be one of:$FIELDS(as field=value)"
      a+=(--arg "$k" "${kv#*=}")
    done
    if [ ${#a[@]} -gt 0 ]; then
      lock
      put --arg key "$key" "${a[@]}" '.tasks[$key] = ((.tasks[$key] // {}) +
        ($ARGS.named | del(.key) | if has("attempts") then .attempts |= (tonumber? // .) else . end))'
    fi
    get -c --arg k "$key" '.tasks[$k] // {}'
    ;;
  model-of)
    [ -n "${2:-}" ] || die "usage: model-of <key|thread-id> [--since <iso>]"
    f=$(find_rollout "$2" "$(since_arg "${3:-}" "${4:-}")")
    [ -n "$f" ] || { echo unknown; exit 0; }
    tc=$(grep '"type":"turn_context"' "$f" | tail -n1) # last turn: a resumed thread appends turns
    m=$(printf '%s' "$tc" | grep -o '"model":"[^"]*"' | head -n1 | cut -d'"' -f4)
    e=$(printf '%s' "$tc" | grep -o '"effort":"[^"]*"' | head -n1 | cut -d'"' -f4)
    err=$(grep '"type":"task_complete"' "$f" | tail -n1 | grep -oE '"codex_error_info":\{?"[^"]*"' | head -n1 | sed -E 's/.*"([^"]*)"$/\1/')
    [ -n "$m" ] || { echo unknown; exit 0; }
    echo "model=$m effort=${e:-unknown} error=${err:-none}"
    ;;
  usage)
    key=; [ "${2:-}" = --key ] && key=$(printf '%s' "${3:-}" | tr -cd 'A-Za-z0-9_.-') # --key: the read after a review/diagnosis
    l=$(usage_fetch)
    if [ -n "$sid" ]; then lock; usage_store "$l" "$key" "${key:+after}"; else logev --arg ev usage --arg remaining "$(printf '%s' "$l" | sed -n 's/^remaining=\([0-9]*\)%.*/\1/p')"; fi
    echo "$l" ;;
  stats)
    days=; [ "${2:-}" = --days ] && days=${3:-}
    [ -z "${2:-}" ] || [[ $days =~ ^[0-9]+$ ]] || die "usage: stats [--days <n>]"
    [ -s "$logf" ] || { echo "no log yet: $logf"; exit 0; }
    tr -d '\r' < "$logf" | j -nrR --arg days "$days" '
      def ep: (. // "" | fromdateiso8601? // 0);
      def cnt(f): group_by(f) | map("\(.[0] | f)=\(length)") | join(" ");
      (if $days == "" then 0 else now - ($days | tonumber) * 86400 end) as $since
      | [inputs | fromjson? // empty | select(type == "object" and (.ts | ep) >= $since)] as $e
      | ($e | map(select(.ev == "route"))) as $r
      | ([$r[] | select(.role == "review" or .role == "diagnose") | .key] | unique) as $ab
      | ([$e[] | select(.ev == "usage" and ((.key // "") | IN($ab[]))) | select(.remaining | test("^[0-9]+$"))]
         | group_by(.key) | map(select(length > 1) | [(.[0].remaining | tonumber) - (.[-1].remaining | tonumber), 0] | max)) as $spent
      | "period=\(if $days == "" then "all" else "last \($days) days" end) entries=\($e | length)",
        ($r | group_by(.role)[] | "route \(.[0].role): \(cnt(.outcome))"),
        "fallback reasons: \([$r[] | select(.outcome == "claude") | .reason |= sub(" until .*"; "")] | group_by(.reason) | sort_by(-length) | .[:5]
          | map("\(.[0].reason)=\(length)") | join(", ") | if . == "" then "none" else . end)",
        "results: \([$e[] | select(.ev == "result")] | cnt(.class) | if . == "" then "none" else . end)",
        "quota spent by review/diagnose: \(if ($spent | length) == 0 then "unknown" else "<=\($spent | add)% (shared quota) over \($spent | length) tasks" end)"'
    ;;
  job-find)
    [ -n "${2:-}" ] || die "usage: job-find <key> [--since <iso>]"
    since=$(since_arg "${3:-}" "${4:-}")
    f=$(find_rollout "$2" "$since")
    th=$(basename "${f:-x}" .jsonl | grep -oE "$UUID\$")
    out=$(node "$(companion)" status --all --json 2>/dev/null | tr -d '\r' | j -r --arg th "$th" --arg since "$since" '
      def ep: (. // "" | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601? // 0);
      [.running[]?, .recent[]?, (.latestFinished | if type == "array" then .[] elif type == "object" then . else empty end)] as $all
      | (if $th != "" then first($all[] | select(.threadId == $th)) // null
         else [$all[] | select(.kind == "task" and ((.createdAt | ep) >= ($since | ep)))] | unique_by(.id)
           | if length == 1 then .[0] else null end end) as $j
      | if $j then "job=\($j.id) status=\($j.status) thread=\($j.threadId // (if $th == "" then "none" else $th end))"
          + " elapsed=\($j.elapsed // "-" | gsub(" "; ""))" else "job=none" end' 2>/dev/null)
    echo "${out:-job=none}"
    ;;
  job-wait)
    [ -n "${2:-}" ] || die "usage: job-wait <jobId> [minutes]"
    min=${3:-$(conf codex_task_timeout_minutes)}; [[ $min =~ ^[0-9]+$ ]] || die "job-wait: minutes must be a number"
    out=$(node "$(companion)" status "$2" --wait --timeout-ms $((min * 60000)) --json 2>/dev/null | tr -d '\r' |
      j -r '"job=\(.job.id) status=\(.job.status) elapsed=\(.job.elapsed // "-" | gsub(" "; ""))" + (if .waitTimedOut then " timeout=true" else "" end)' 2>/dev/null)
    echo "${out:-job=$2 status=unknown}"
    ;;
  job-result)
    [ -n "${2:-}" ] || die "usage: job-result <jobId>"
    txt=$(node "$(companion)" result "$2" 2>/dev/null | tr -d '\r')
    [ -n "$txt" ] && printf '%s\n' "$txt"
    th=$(printf '%s\n' "$txt" | sed -nE "s/^Codex session ID: *($UUID).*/\\1/p" | tail -n1)
    echo "thread=${th:-none}"
    ;;
  job-cancel)
    [ -n "${2:-}" ] || die "usage: job-cancel <jobId>"
    out=$(node "$(companion)" cancel "$2" --json 2>/dev/null | tr -d '\r' |
      j -r 'if .status == "cancelled" then "cancelled=true" else "cancelled=false" end' 2>/dev/null)
    echo "${out:-cancelled=false}"
    ;;
  conf) # [key]: key=value lines, every key or the one asked
    [ -z "${2:-}" ] || [[ " $CONF_KEYS " == *" $2 "* ]] || die "usage: conf [$(printf '%s' "$CONF_KEYS" | tr ' ' '|')]"
    for k in ${2:-$CONF_KEYS}; do printf '%s=' "$k"; conf "$k"; done ;;
  show) need_sid; state | j . ;;
  clear) need_sid; rm -f "$st" "$st.tmp" ;;
  *) die "usage: foreman-codex.sh preflight|probe|models|tier|mode|route|classify|result|task|model-of|usage|stats|job-find|job-wait|job-result|job-cancel|conf|show|clear" ;;
esac
