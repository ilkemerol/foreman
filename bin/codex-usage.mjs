// Codex quota via app-server account/rateLimits/read. One line on stdout:
//   remaining=<100-usedPercent of primary>% secondary=<..>% resets=<iso>   or   unknown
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
const left = (w) => (Number.isFinite(w?.usedPercent) ? `${Math.max(0, Math.round(100 - w.usedPercent))}%` : 'unknown');
if (r?.error || !Number.isFinite(primary?.usedPercent)) console.log('unknown');
else {
  const resets = Number.isFinite(primary.resetsAt) ? new Date(primary.resetsAt * 1000).toISOString().replace(/\.\d+Z$/, 'Z') : 'unknown';
  console.log(`remaining=${left(primary)} secondary=${left(secondary)} resets=${resets}`);
}
process.exit(0);
