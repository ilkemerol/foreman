// Test stand-in for the plugin's codex-companion.mjs (eval/check.sh copies it to a temp
// dir). Canned output per subcommand; a "mode" file beside the copy switches behaviour.
import { spawn } from 'node:child_process';
import { appendFileSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const mode = existsSync(join(here, 'mode')) ? readFileSync(join(here, 'mode'), 'utf8').trim() : '';
const [cmd, ...a] = process.argv.slice(2);
const opt = (k) => { const i = a.indexOf(k); return i >= 0 ? a[i + 1] : undefined; };
const A = '01a22624-8cc1-7501-a148-000000000001';
const job = (id, status, extra = {}) => ({ id, kind: 'task', kindLabel: 'rescue', status, phase: status, pid: null, write: true, ...extra });
process.stderr.write('(node:1) [DEP0190] DeprecationWarning: test noise\n');
appendFileSync(join(here, 'calls.log'), `${cmd}\n`); // lets check.sh prove a command never ran the companion

if (cmd === 'task' && mode === 'hang') { // a stuck run with a child process: the probe must kill both
  const c = spawn(process.execPath, ['-e', 'setTimeout(() => {}, 30000)'], { stdio: 'ignore' });
  writeFileSync(join(here, 'child.pid'), String(c.pid));
  setTimeout(() => {}, 30000);
} else if (cmd === 'task' && mode === 'crash') {
  process.exit(1);
} else if (cmd === 'task') {
  const tok = a[a.length - 1].match(/foreman-probe-\S+/)?.[0];
  if (tok && mode !== 'nowrite') {
    mkdirSync(join(opt('--cwd'), '.foreman'), { recursive: true });
    writeFileSync(join(opt('--cwd'), '.foreman', 'codex-write-probe.txt'), tok + '\n');
  }
  console.log(mode === 'nowrite' ? 'STATUS: blocked\nPermission denied' : 'STATUS: done');
} else if (cmd === 'status' && a.includes('--all')) {
  const done = job('task-a', 'completed', { threadId: A, createdAt: '2026-11-29T07:10:00.000Z', elapsed: '1m 5s' });
  console.log(JSON.stringify({
    workspaceRoot: here, config: {}, sessionRuntime: {},
    running: [job('task-new', 'running', { threadId: null, createdAt: '2026-11-29T08:00:00.123Z', elapsed: '0s' })],
    latestFinished: done,
    recent: [done, { ...job('review-z', 'completed'), kind: 'review', createdAt: '2026-11-29T09:00:00.000Z' }],
    needsReview: false,
  }, null, 2));
} else if (cmd === 'status') {
  const id = a[0], t = Number(opt('--timeout-ms'));
  if (id === 'task-gone') { console.error(`No job found for "${id}".`); process.exit(1); }
  const running = id === 'task-run';
  console.log(JSON.stringify({ workspaceRoot: here, job: job(id, running ? 'running' : 'completed', { elapsed: running ? `${t} ms` : '1m 5s' }), waitTimedOut: running, timeoutMs: t }, null, 2));
} else if (cmd === 'result') {
  if (a[0] === 'task-gone') { console.error('No job found.'); process.exit(1); }
  process.stdout.write(`STATUS: done\nSUMMARY: renamed the helper\nFILES_CHANGED: src/a.js\n\nCodex session ID: ${A}\nResume in Codex: codex resume ${A}\n`);
} else if (cmd === 'cancel') {
  if (a[0] === 'task-gone') { console.error('No active job found.'); process.exit(1); }
  console.log(JSON.stringify({ jobId: a[0], status: 'cancelled', title: 'x', turnInterruptAttempted: true, turnInterrupted: true }, null, 2));
} else process.exit(1);
