// Codex quota via app-server account/rateLimits/read. One line on stdout:
//   remaining=<100-usedPercent of primary>% secondary=<..>% resets=<iso>   or   unknown
// --reset prints only the resetsAt of a full (100%) window, if in the future, else nothing.
// --fixture reads a JSON file (the method's result, or {error}) instead of starting codex (tests).
import { readFileSync } from 'node:fs';
import { appServer } from './codex-models.mjs';

const i = process.argv.indexOf('--fixture');
let r;
try {
  r = i > 0 ? JSON.parse(readFileSync(process.argv[i + 1], 'utf8'))
    : await appServer((call) => call('account/rateLimits/read', null));
} catch { r = null; }
const { primary, secondary } = r?.rateLimits ?? {};
const iso = (s) => new Date(s * 1000).toISOString().replace(/\.\d+Z$/, 'Z');
if (process.argv.includes('--reset')) {
  // rateLimitReachedType names no window, so the full one hit the limit; both full: the later reset
  const end = Math.max(0, ...[primary, secondary].filter((w) => w?.usedPercent >= 100 && Number.isFinite(w.resetsAt)).map((w) => w.resetsAt));
  if (!r?.error && end * 1000 > Date.now()) console.log(iso(end));
  process.exit(0);
}
const left = (w) => (Number.isFinite(w?.usedPercent) ? `${Math.max(0, Math.round(100 - w.usedPercent))}%` : 'unknown');
if (r?.error || !Number.isFinite(primary?.usedPercent)) console.log('unknown');
else {
  const resets = Number.isFinite(primary.resetsAt) ? iso(primary.resetsAt) : 'unknown';
  console.log(`remaining=${left(primary)} secondary=${left(secondary)} resets=${resets}`);
}
process.exit(0);
