// The mainland China edition's limits on API routes (runtime/edition.mjs), held
// in the engine rather than only in the app's screens: the web UI, the agent and
// plugins reach the same settings through the engine, not through the app.
//
// - Settings writes. Every write from a settings form (the app's, the web UI's)
//   is validated through the entry's `internal/config` hooks before it is saved
//   (dsh-config-editor `edit`). A write that adds a provider outside mainland
//   China or changes an address is refused there, with the reason the form
//   shows. Stored settings are put right before the engine starts
//   (runtime/edition-migrate.mjs); this hook is registered after the entries it
//   guards first resolve their config, so it is for what comes later.
// - Image tools. dsh-image-gen's `generate_image` and `edit_image` take a
//   provider for one call, apart from the saved default; a call naming one
//   outside mainland China is denied before it runs.
//
// The global edition registers nothing.
import { RULES, imageCallProblem, isMainland } from '../../runtime/edition.mjs';

export const name = 'ios-edition';

/** cordis `FiberState.ACTIVE` (a const enum, inlined in cordis's own build). */
const ACTIVE = 2;

const IMAGE_TOOLS = new Set(['generate_image', 'edit_image']);

export function apply(ctx) {
  if (!isMainland()) return;

  ctx.on('internal/config', (fiber, next) => {
    const raw = next();
    const id = fiber.entry?.options?.id;
    const rule = id === undefined ? undefined : RULES[id];
    // Group carriers pass their children's config through; only the entry's own fiber counts.
    if (rule === undefined || fiber.parent?.fiber?.entry === fiber.entry) return raw;
    const problems = rule.problems(raw);
    if (problems.length === 0) return raw;
    // A running entry being written to: refuse the write. Anything else (a load,
    // a restart) runs with the config put right rather than failing to start.
    if (fiber.state === ACTIVE) throw new Error(problems.join(' '));
    ctx.logger.warn(`ios-edition: ${id}: ${problems.join(' ')} (left out)`);
    return rule.sanitize(raw);
  });

  ctx.on('tools/pre-execute', (exec, next) => {
    if (!IMAGE_TOOLS.has(exec.name)) return next();
    const problem = imageCallProblem(exec.arguments);
    return problem === undefined ? next() : Promise.resolve({ kind: 'deny', reason: problem });
  });
}
