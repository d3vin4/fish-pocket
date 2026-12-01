// Before the engine starts, the mainland edition puts stored settings right
// (runtime/edition.mjs): providers outside mainland China and custom addresses
// that an earlier build, the web UI or a hand edit left in the profile. Without
// this they would load once, before plugins/ios-edition is there to stop them.
//
// The settings live in the profile's own patch file, the layer 设置 writes. A
// changed entry gets the row a 设置 write of the corrected config would leave.
// The file as it was is copied beside it first (`.bak-edition-<time>`), so
// nothing the user entered is lost. Keys are credentials, not settings, and stay.
//
// Runs on every launch: a plugin switched on since (dsh-image-gen's own profile
// layer says `provider: google`) is put right at the next start.
import { copyFile, readFile } from 'node:fs/promises';
import { composeEntries, loadProfile } from '@deepseek-ai/dsh-app-boot';
import { writeFileAtomic } from '@deepseek-ai/dsh-atomic-write';
import { isMap, isSeq, parseDocument } from 'yaml';
import { RULES, isMainland } from './edition.mjs';

/** Rows of a composed list, with those nested in groups (as the config editor reads them). */
const flatten = (rows) => rows.flatMap((row) => [row, ...(row.group && Array.isArray(row.config) ? flatten(row.config) : [])]);

/**
 * @param {object} options
 * @param {string} options.home - DSH_HOME.
 * @param {string} options.installAnchor - the dsh package's package.json.
 * @param {NodeJS.ProcessEnv} [options.env]
 * @param {() => number} [options.now]
 * @returns {Promise<string[]>} the entry ids whose settings changed.
 */
export async function enforceEdition({ home, installAnchor, env = process.env, now = Date.now }) {
  if (!isMainland(env)) return [];
  const profile = loadProfile('dsh', 'web', installAnchor, home);
  const rows = flatten(composeEntries([...profile.layers.map((layer) => layer.patches), profile.patches]));
  const changes = [];
  for (const [id, rule] of Object.entries(RULES)) {
    const row = rows.find((entry) => entry.id === id);
    if (row === undefined || row.config === undefined || row.config === null) continue;
    if (rule.problems(row.config, env).length === 0) continue;
    changes.push({ id, name: row.name, config: rule.sanitize(row.config, env) });
  }
  if (changes.length === 0) return [];
  await rewrite(profile.patchPath, changes, now());
  return changes.map((change) => change.id);
}

/** Set each entry's config in the patch file, as dsh-config-editor writes one. */
async function rewrite(file, changes, time) {
  let text;
  try {
    text = await readFile(file, 'utf8');
    await copyFile(file, `${file}.bak-edition-${time}`);
  } catch (error) {
    if (error.code !== 'ENOENT') throw error;
    text = '[]\n';
  }
  const document = parseDocument(text, {
    customTags: [{ tag: 'tag:yaml.org,2002:js', resolve: (value) => value }],
  });
  if (document.errors[0] !== undefined) throw document.errors[0];
  if (document.contents === null) document.contents = document.createNode([]);
  if (!isSeq(document.contents)) throw new Error(`${file}: a profile patch must be a YAML sequence`);
  document.contents.flow = false;
  for (const { id, name, config } of changes) {
    const index = document.contents.items.findLastIndex((item, at) => isMap(item)
      && document.getIn([at, 'id']) === id && !item.has('insert'));
    if (index < 0) document.add(document.createNode({ id, name, config }));
    else document.setIn([index, 'config'], document.createNode(config));
  }
  await writeFileAtomic(file, String(document), { mode: 0o600 });
}
