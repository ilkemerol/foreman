// Codex model catalog (app-server model/list) and foreman's tier mapping file.
// Called by foreman-codex.sh; plain-line output on stdout, nothing on stderr that matters.
//   node codex-models.mjs                       catalog JSON {models:[...]} or {error}
//   node codex-models.mjs ensure --file F --codex-version V [--config-model M]
//        [--refresh-days N] [--force] [--model-error] [--catalog fixture.json]
//   node codex-models.mjs pin --file F <tier> <model|default> <effort>
//   node codex-models.mjs tier --file F <tier> [--no-model]
// --catalog reads a JSON file ({models:[...]} or {error}) instead of starting codex (tests).
import { spawn, spawnSync } from 'node:child_process';
import { readFileSync, writeFileSync, renameSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const TIERS = ['light', 'standard', 'deep'];
const EFFORTS = ['none', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max', 'ultra'];
const FALLBACK = { light: 'low', standard: 'medium', deep: 'high' };

// One JSON-RPC session with `codex app-server`; fn(call) runs after initialize.
export function appServer(fn, ms = 20000) {
  return new Promise((resolve) => {
    const p = spawn('codex', ['app-server'], { stdio: ['pipe', 'pipe', 'ignore'], shell: process.platform === 'win32' });
    const pending = new Map();
    let buf = '', nextId = 1;
    const finish = (v) => {
      clearTimeout(t);
      try { p.stdin.end(); } catch {}
      // shell:true on Windows: p is cmd.exe, so kill the whole tree or codex.exe stays behind
      if (process.platform === 'win32' && p.pid && p.exitCode === null) spawnSync('taskkill', ['/pid', String(p.pid), '/T', '/F'], { stdio: 'ignore' });
      else try { p.kill(); } catch {}
      resolve(v);
    };
    const t = setTimeout(() => finish({ error: 'timeout' }), ms);
    p.on('error', (e) => finish({ error: e.message }));
    p.on('exit', () => finish({ error: 'app-server exited' }));
    p.stdin.on('error', () => {});
    const call = (method, params) => new Promise((res, rej) => {
      const id = nextId++;
      pending.set(id, { res, rej });
      p.stdin.write(JSON.stringify({ id, method, params }) + '\n');
    });
    p.stdout.on('data', (d) => {
      buf += d;
      let i;
      while ((i = buf.indexOf('\n')) >= 0) {
        const line = buf.slice(0, i); buf = buf.slice(i + 1);
        let m; try { m = JSON.parse(line); } catch { continue; }
        const w = pending.get(m.id);
        if (!w) continue;
        pending.delete(m.id);
        if (m.error) w.rej(m.error); else w.res(m.result);
      }
    });
    call('initialize', { clientInfo: { name: 'foreman', version: '1.0.0' } })
      .then(() => { p.stdin.write(JSON.stringify({ method: 'initialized' }) + '\n'); return fn(call); })
      .then(finish, (e) => finish({ error: e?.message ?? e }));
  });
}

const readJson = (f) => { try { return JSON.parse(readFileSync(f, 'utf8')); } catch (e) { return { error: e.message }; } };

async function catalog(fixture) {
  if (fixture) return readJson(fixture);
  return appServer(async (call) => {
    const models = [];
    let cursor = null;
    do {
      const r = await call('model/list', { cursor, includeHidden: false });
      models.push(...(r?.data ?? []));
      cursor = r?.nextCursor ?? null;
    } while (cursor);
    return { models };
  });
}

const efforts = (m) => (m?.supportedReasoningEfforts ?? []).map((e) => e.reasoningEffort ?? e)
  .filter((e) => EFFORTS.includes(e)).sort((a, b) => EFFORTS.indexOf(a) - EFFORTS.indexOf(b));

// Rule mapping from the visible catalog (user decisions, see references/codex.md).
function rules(models, configModel) {
  const base = models.find((m) => m.id === configModel || m.model === configModel) ?? models.find((m) => m.isDefault);
  const deep = efforts(base).filter((e) => EFFORTS.indexOf(e) <= EFFORTS.indexOf('xhigh')).pop() ?? 'high';
  const lm = models.find((m) => /mini|luna/i.test(m.id)); // not spark: unsupported on ChatGPT accounts
  const le = lm ? efforts(lm) : [];
  return {
    light: lm ? { model: lm.id, effort: le.includes('low') ? 'low' : (le[0] ?? 'low') } : { model: '', effort: 'low' },
    standard: { model: '', effort: 'medium' },
    deep: { model: '', effort: deep },
  };
}

const unq = (v) => (v ?? '').trim().replace(/^["']|["']$/g, '');

export function parseYaml(text) {
  const y = { tiers: {}, rules: {}, available_models: [] };
  let sect = null;
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.replace(/\s+#.*$/, '');
    let m;
    if ((m = line.match(/^(tiers|rules):\s*$/))) { sect = m[1]; continue; }
    if (sect && (m = line.match(/^\s+(\w+):\s*\{(.*)\}\s*$/))) {
      const e = {};
      for (const kv of m[2].split(',')) {
        const [k, ...v] = kv.split(':');
        if (k.trim()) e[k.trim()] = unq(v.join(':'));
      }
      if (e.model === 'default') e.model = '';
      e.pinned = e.pinned === 'true';
      y[sect][m[1]] = e;
      continue;
    }
    if ((m = line.match(/^(\w+):\s*(.*)$/))) {
      sect = null;
      if (m[1] === 'available_models') y.available_models = m[2].replace(/[[\]]/g, '').split(',').map(unq).filter(Boolean);
      else y[m[1]] = unq(m[2]);
    }
  }
  return y;
}

const q = (v) => (v === '' ? '""' : /^[\w.\-]+$/.test(v) ? v : JSON.stringify(v));

function writeYaml(file, y) {
  const row = (t, e, pin) => `  ${(t + ':').padEnd(10)}{ model: ${q(e.model)}, effort: ${e.effort}${pin ? `, pinned: ${e.pinned ? 'true' : 'false'}` : ''} }`;
  const text = [
    '# codex-models.yaml — generated by foreman, safe to edit by hand',
    '# Pin a tier with: foreman-codex.sh models --pin <tier> <model|default> <effort> (pinned tiers survive refresh)',
    `generated_at: ${y.generated_at}`,
    `codex_version: ${q(y.codex_version)}`,
    `source: ${y.source}          # or: fallback`,
    `refresh_days: ${y.refresh_days}`,
    `config_model: ${q(y.config_model)}`,
    'tiers:',
    ...TIERS.map((t) => row(t, y.tiers[t], true)),
    'rules:   # rule mapping; used for a pinned tier whose model left the catalog',
    ...TIERS.map((t) => row(t, y.rules[t], false)),
    `available_models: [${y.available_models.join(', ')}]`,
    '',
  ].join('\n');
  writeFileSync(file + '.tmp', text);
  renameSync(file + '.tmp', file);
}

// The mapping a tier really uses: a pinned model gone from the catalog falls back to its rule.
function effective(y, t) {
  const e = y.tiers[t] ?? y.rules[t] ?? { model: '', effort: FALLBACK[t] };
  if (e.pinned && e.model && y.source === 'model/list' && !y.available_models.includes(e.model) && y.rules[t]) return y.rules[t];
  return e;
}

const mappingLine = (y) => 'mapping: ' + TIERS.map((t) => { const e = effective(y, t); return `${t}=${e.model || 'default'}/${e.effort}`; }).join(' ');

function warnings(y) {
  return TIERS.filter((t) => effective(y, t) !== (y.tiers[t] ?? null) && y.tiers[t]?.pinned)
    .map((t) => `warning: pinned ${t} model ${y.tiers[t].model} is not in the catalog; using ${y.rules[t].model || 'default'}/${y.rules[t].effort}`);
}

function load(file) {
  try { return parseYaml(readFileSync(file, 'utf8')); } catch { return null; }
}

function args(argv) {
  const o = { _: [] };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a.startsWith('--')) {
      const k = a.slice(2);
      if (['force', 'model-error', 'no-model'].includes(k)) o[k] = true; else o[k] = argv[++i] ?? '';
    } else o._.push(a);
  }
  return o;
}

async function ensure(o) {
  const old = load(o.file);
  const days = Number(o['refresh-days'] ?? 7) || 7;
  const age = old ? Date.now() - Date.parse(old.generated_at) : Infinity;
  const stale = !old || o.force || o['model-error'] || old.codex_version !== (o['codex-version'] ?? '')
    || !(age <= days * 86400000);
  if (!stale) { console.log('changed=false'); console.log(mappingLine(old)); warnings(old).forEach((w) => console.log(w)); return; }

  const cat = await catalog(o.catalog);
  const visible = (cat?.models ?? []).filter((m) => m && !m.hidden);
  const ok = !cat?.error && visible.length > 0;
  if (!ok && old?.source === 'model/list') { // keep a real mapping; the trigger still holds, so the next call retries
    console.log('changed=false'); console.log(mappingLine(old));
    console.log('warning: catalog read failed; keeping existing mapping');
    warnings(old).forEach((w) => console.log(w));
    return;
  }
  const r = ok ? rules(visible, o['config-model'] ?? '') : Object.fromEntries(TIERS.map((t) => [t, { model: '', effort: FALLBACK[t] }]));
  const y = {
    generated_at: new Date().toISOString().replace(/\.\d+Z$/, 'Z'),
    codex_version: o['codex-version'] ?? '',
    source: ok ? 'model/list' : 'fallback',
    refresh_days: days,
    config_model: o['config-model'] ?? '',
    tiers: Object.fromEntries(TIERS.map((t) => [t, old?.tiers[t]?.pinned ? old.tiers[t] : { ...r[t], pinned: false }])),
    rules: r,
    available_models: ok ? visible.map((m) => m.id) : [],
  };
  writeYaml(o.file, y);
  console.log(`changed=${old ? mappingLine(old) !== mappingLine(y) : true}`);
  console.log(mappingLine(y));
  if (!ok) console.log(`warning: model catalog unavailable (${typeof cat?.error === 'string' ? cat.error : cat?.error ? JSON.stringify(cat.error) : 'empty'}); fallback mapping written`);
  warnings(y).forEach((w) => console.log(w));
}

function pin(o) {
  const [t, model, effort] = o._;
  if (!TIERS.includes(t) || !model || !EFFORTS.includes(effort)) {
    console.log(`error: usage: --pin <${TIERS.join('|')}> <model|default> <${EFFORTS.join('|')}>`);
    return 2;
  }
  const y = load(o.file);
  if (!y) { console.log('error: no mapping file; run models first'); return 2; }
  y.tiers[t] = { model: model === 'default' ? '' : model, effort, pinned: true };
  for (const k of TIERS) { y.tiers[k] ??= { ...(y.rules[k] ?? { model: '', effort: FALLBACK[k] }), pinned: false }; y.rules[k] ??= { model: '', effort: FALLBACK[k] }; }
  writeYaml(o.file, y);
  console.log(mappingLine(y));
  warnings(y).forEach((w) => console.log(w));
  return 0;
}

function tier(o) {
  const t = o._[0];
  if (!TIERS.includes(t)) { console.log(`error: tier must be ${TIERS.join('|')}`); return 2; }
  const y = load(o.file);
  const e = y ? effective(y, t) : { model: '', effort: FALLBACK[t] }; // fail open: no file, Codex default model
  console.log(`${e.model && !o['no-model'] ? `--model ${e.model} ` : ''}--effort ${e.effort}`);
  return 0;
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [cmd, ...rest] = process.argv.slice(2);
  const o = args(rest);
  let code = 0;
  if (!cmd) { const c = await catalog(o.catalog); console.log(JSON.stringify(c, null, 2)); code = c.error ? 1 : 0; }
  else if (cmd === 'ensure') await ensure(o);
  else if (cmd === 'pin') code = pin(o);
  else if (cmd === 'tier') code = tier(o);
  else { console.log('error: usage: codex-models.mjs [ensure|pin|tier] ...'); code = 2; }
  process.exit(code);
}
