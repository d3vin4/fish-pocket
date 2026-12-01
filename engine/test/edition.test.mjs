// The mainland China edition's limits on API routes (runtime/edition.mjs): the
// rules, the engine-side guard on settings writes and image calls
// (plugins/ios-edition), and the boot-time cleanup of stored settings
// (runtime/edition-migrate.mjs).
import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { Context } from '@deepseek-ai/cordis';
import { parseDocument } from 'yaml';
import {
  DEEPSEEK_OFFICIAL_BASE_URL, MAINLAND_PI_AI_PROVIDERS, RULES, imageCallProblem, isMainland,
} from '../runtime/edition.mjs';
import { enforceEdition } from '../runtime/edition-migrate.mjs';
import * as Edition from '../plugins/ios-edition/index.mjs';

const engine = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const bin = path.join(engine, 'node_modules/@deepseek-ai/dsh/lib/bin.js');
const installAnchor = path.join(engine, 'node_modules/@deepseek-ai/dsh/package.json');
const API = 'https://fish.example.com';
const env = { FISH_POCKET_API_URL: API };

test('only DSH_EDITION=global lifts the limits', () => {
  assert.equal(isMainland({}), true);
  assert.equal(isMainland({ DSH_EDITION: 'cn' }), true);
  assert.equal(isMainland({ DSH_EDITION: 'global' }), false);
});

test('every mainland pi-ai provider is still in the catalog, at a mainland address', async () => {
  const { builtinProviders, getBuiltinModels } = await import('@earendil-works/pi-ai/providers/all');
  const ids = new Set(builtinProviders().map((provider) => provider.id));
  const mainland = /(^|\.)(deepseek\.com|minimaxi\.com|moonshot\.cn|bigmodel\.cn)$|cn-beijing|token-plan-cn\./;
  for (const id of MAINLAND_PI_AI_PROVIDERS) {
    assert.ok(ids.has(id), `${id} left the pi-ai catalog: update MAINLAND_PI_AI_PROVIDERS`);
    const host = new URL(getBuiltinModels(id)[0].baseUrl).host;
    assert.match(host, mainland, `${id} now serves from ${host}: check it is still in mainland China`);
  }
});

test('the app offers the same mainland providers the engine allows', () => {
  const swift = fs.readFileSync(path.join(engine, '../app/DshIOS/Core/Edition.swift'), 'utf8');
  const block = /mainlandModelProviders: Set<String> = \[([^\]]*)\]/.exec(swift)?.[1];
  assert.ok(block, 'Edition.mainlandModelProviders not found');
  const listed = [...block.matchAll(/"([^"]+)"/g)].map((match) => match[1]).sort();
  assert.deepEqual(listed, [...MAINLAND_PI_AI_PROVIDERS].sort());
});

test('llm-pi-ai: mainland providers stay, at their catalog address', () => {
  const rule = RULES['llm-pi-ai'];
  const config = {
    providers: {
      'moonshotai-cn': { apiKeyEnv: 'MOONSHOT_KEY', models: [{ id: 'kimi-k2' }] },
      'zai-coding-cn': { apiKeyEnv: 'ZAI', baseURL: 'https://relay.example.com/v1', api: 'openai-completions' },
      openai: { apiKeyEnv: 'OPENAI_API_KEY' },
      'my-relay': { baseURL: 'https://relay.example.com/v1', api: 'openai-completions' },
    },
  };
  assert.equal(rule.problems(config).length, 3);
  assert.deepEqual(rule.sanitize(config), {
    providers: {
      'moonshotai-cn': { apiKeyEnv: 'MOONSHOT_KEY', models: [{ id: 'kimi-k2' }] },
      'zai-coding-cn': { apiKeyEnv: 'ZAI' },
    },
  });
  assert.deepEqual(rule.problems(rule.sanitize(config)), []);
  // A per-model address counts as an address too.
  assert.equal(rule.problems({ providers: { deepseek: { models: [{ id: 'x', baseURL: 'https://e.example' }] } } }).length, 1);
  assert.deepEqual(rule.problems({}), []);
});

test('llm-deepseek: only the official address', () => {
  const rule = RULES['llm-deepseek'];
  assert.deepEqual(rule.problems({}), []);
  assert.deepEqual(rule.problems({ baseURL: `${DEEPSEEK_OFFICIAL_BASE_URL}/` }), []);
  assert.equal(rule.problems({ baseURL: 'https://relay.example.com/anthropic' }).length, 1);
  assert.deepEqual(rule.sanitize({ baseURL: 'https://relay.example.com/anthropic', thinking: 'enabled' }), { thinking: 'enabled' });
});

test('image-gen: mainland providers and the Fish Pocket channel only', () => {
  const rule = RULES['image-gen'];
  const fishPocket = { id: 'fishpocket', label: 'Fish Pocket', baseURL: `${API}/v1`, keyRef: 'K' };
  assert.deepEqual(rule.problems({ provider: 'seedream' }, env), []);
  assert.deepEqual(rule.problems({ provider: 'openai-compat', openaiCompatActiveChannel: 'fishpocket', openaiCompatChannels: [fishPocket] }, env), []);
  // The plugin's stock default, and the defaults of foreign fields, are not something the user set.
  assert.deepEqual(rule.problems({ provider: 'zhipu', openaiBaseURL: 'https://api.openai.com/v1', comfyuiBaseURL: 'http://127.0.0.1:8188' }, env), []);
  assert.equal(rule.problems({ provider: 'google' }, env).length, 1);
  assert.equal(rule.problems({ provider: 'seedream', seedreamBaseURL: 'https://relay.example.com/api/v3' }, env).length, 1);
  assert.equal(rule.problems({ provider: 'seedream', openaiCompatBaseURL: 'https://relay.example.com/v1' }, env).length, 1);
  assert.equal(rule.problems({ provider: 'seedream', openaiCompatChannels: [{ id: 'relay', baseURL: 'https://relay.example.com/v1' }] }, env).length, 1);
  // A channel called fishpocket that points somewhere else is not the app's.
  assert.equal(rule.problems({ provider: 'seedream', openaiCompatChannels: [{ ...fishPocket, baseURL: 'https://relay.example.com/v1' }] }, env).length, 1);

  const fixed = rule.sanitize({
    provider: 'openai-compat',
    openaiCompatActiveChannel: 'relay',
    openaiCompatBaseURL: 'https://relay.example.com/v1',
    openaiCompatChannels: [{ id: 'relay', baseURL: 'https://relay.example.com/v1' }, fishPocket],
    seedreamBaseURL: 'https://relay.example.com/api/v3',
    seedreamModel: 'doubao-seedream',
    googleEndpoint: 'https://proxy.example.com',
  }, env);
  assert.deepEqual(fixed, { provider: 'seedream', openaiCompatChannels: [fishPocket], seedreamModel: 'doubao-seedream' });
  assert.deepEqual(rule.problems(fixed, env), []);
});

test('image calls may name only a mainland provider or the Fish Pocket channel', () => {
  assert.equal(imageCallProblem({ prompt: 'a cat' }), undefined);
  assert.equal(imageCallProblem({ prompt: 'a cat', provider: 'dashscope' }), undefined);
  assert.equal(imageCallProblem({ prompt: 'a cat', provider: 'openai-compat', channel: 'fishpocket' }), undefined);
  assert.equal(imageCallProblem({ prompt: 'a cat', provider: 'openai-compat' }), undefined);
  for (const provider of ['google', 'openai', 'xai', 'comfyui', 'chatgpt-sub', 'grok-sub', 'google-sub']) {
    assert.ok(imageCallProblem({ prompt: 'a cat', provider }), provider);
  }
  assert.ok(imageCallProblem({ prompt: 'a cat', provider: 'openai-compat', channel: 'relay' }));
});

/** The guard mounted on a bare context, in the mainland edition unless `edition` says otherwise. */
async function guard(edition) {
  const saved = process.env.DSH_EDITION;
  if (edition === undefined) delete process.env.DSH_EDITION;
  else process.env.DSH_EDITION = edition;
  const ctx = new Context();
  ctx.plugin(Edition);
  await new Promise((done) => setTimeout(done, 10));
  if (saved === undefined) delete process.env.DSH_EDITION;
  else process.env.DSH_EDITION = saved;
  const fiber = (id, state) => ({ entry: { options: { id } }, parent: {}, state });
  return {
    resolve: (id, state, raw) => ctx.waterfall('internal/config', fiber(id, state), () => raw),
    call: (name, args) => ctx.waterfall('tools/pre-execute', { name, arguments: args }, async () => ({ kind: 'allow' })),
  };
}

test('the guard refuses a write that adds a foreign provider, and corrects a load', async () => {
  const { resolve } = await guard();
  const foreign = { providers: { openai: { apiKeyEnv: 'OPENAI_API_KEY' } } };
  assert.throws(() => resolve('llm-pi-ai', 2, foreign), /中国大陆/);
  assert.deepEqual(resolve('llm-pi-ai', 1, foreign), { providers: {} });
  const fine = { providers: { deepseek: { apiKeyEnv: 'DEEPSEEK_API_KEY' } } };
  assert.equal(resolve('llm-pi-ai', 2, fine), fine);
  assert.throws(() => resolve('llm-deepseek', 2, { baseURL: 'https://relay.example.com/anthropic' }), /官方/);
  // Entries it does not guard pass through untouched.
  const other = { baseURL: 'https://anything.example.com' };
  assert.equal(resolve('web-search', 2, other), other);
});

test('the guard denies an image call naming a foreign provider', async () => {
  const { call } = await guard();
  assert.equal((await call('generate_image', { prompt: 'a cat', provider: 'google' })).kind, 'deny');
  assert.equal((await call('edit_image', { prompt: 'a cat', provider: 'xai' })).kind, 'deny');
  assert.equal((await call('generate_image', { prompt: 'a cat', provider: 'seedream' })).kind, 'allow');
  assert.equal((await call('bash', { command: 'ls' })).kind, 'allow');
});

test('the global edition registers nothing', async () => {
  const { resolve, call } = await guard('global');
  const foreign = { providers: { openai: { apiKeyEnv: 'OPENAI_API_KEY' } } };
  assert.equal(resolve('llm-pi-ai', 2, foreign), foreign);
  assert.equal((await call('generate_image', { prompt: 'a cat', provider: 'google' })).kind, 'allow');
});

/** `id`'s composed config under `home`, as `dsh web` would load it. */
function composed(home, id) {
  const dump = execFileSync(process.execPath, [bin, 'web', '--dump-config'], {
    encoding: 'utf8',
    env: { ...process.env, DSH_HOME: home, DSH_IOS_DOCUMENTS: home },
  });
  return parseDocument(dump, { logLevel: 'silent' }).toJS().find((entry) => entry.id === id)?.config;
}

test('stored settings are put right before the engine starts, and the old file kept', async (t) => {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'dsh-edition-'));
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  // A first run creates the profile, like `dsh web` does.
  assert.deepEqual(await enforceEdition({ home, installAnchor, env: {} }), []);
  const patchFile = path.join(home, 'profiles/web/cordis.patch.yml');
  fs.writeFileSync(patchFile, [
    '- id: llm-pi-ai',
    "  name: '@deepseek-ai/dsh-llm-pi-ai'",
    '  config:',
    '    providers:',
    '      openai: { apiKeyEnv: OPENAI_API_KEY }',
    '      minimax-cn: { apiKeyEnv: MINIMAX_CN_API_KEY, baseURL: "https://relay.example.com" }',
    '- id: llm-deepseek',
    "  name: '@deepseek-ai/dsh-llm-deepseek-api-key'",
    '  config:',
    '    baseURL: https://relay.example.com/anthropic',
    '    thinking: enabled',
    '',
  ].join('\n'));
  const before = fs.readFileSync(patchFile, 'utf8');

  // The global edition leaves them.
  assert.deepEqual(await enforceEdition({ home, installAnchor, env: { DSH_EDITION: 'global' } }), []);
  assert.equal(fs.readFileSync(patchFile, 'utf8'), before);

  assert.deepEqual(await enforceEdition({ home, installAnchor, env: {}, now: () => 42 }), ['llm-pi-ai', 'llm-deepseek']);
  assert.equal(fs.readFileSync(`${patchFile}.bak-edition-42`, 'utf8'), before);
  assert.deepEqual(composed(home, 'llm-pi-ai'), { providers: { 'minimax-cn': { apiKeyEnv: 'MINIMAX_CN_API_KEY' } } });
  assert.deepEqual(composed(home, 'llm-deepseek'), { thinking: 'enabled' });

  // Nothing left to do on the next launch.
  assert.deepEqual(await enforceEdition({ home, installAnchor, env: {} }), []);
});
