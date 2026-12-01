// Which API routes the mainland China edition may use. The app ships in two
// editions under different bundle IDs; the one in the China App Store must not
// let a user point the app at a model or image service outside mainland China,
// or at any address they type. Services in mainland China, reached at their
// official addresses, are allowed, with the user's own key.
//
// The edition comes from the app (DSH_EDITION, written into Info.plist at build
// time and passed by NodeEngine.swift). Anything but `global` is the mainland
// edition: a build that says nothing is held to the stricter rules.
//
// These are pure functions over plain config objects, shared by the boot-time
// cleanup of stored settings (edition-migrate.mjs) and the engine-side guard on
// later writes (plugins/ios-edition).

/** @param {NodeJS.ProcessEnv} [env] */
export const isMainland = (env = process.env) => env.DSH_EDITION !== 'global';

/**
 * `llm-pi-ai` routes allowed in the mainland edition: pi-ai catalog providers
 * whose catalog endpoint is a mainland China service. The route then always
 * uses that catalog endpoint (no `baseURL`, no `api`). Providers of mainland
 * companies listed only at an international address (kimi-coding, xiaomi,
 * ant-ling) are left out until it is confirmed where those endpoints serve from.
 */
export const MAINLAND_PI_AI_PROVIDERS = Object.freeze([
  'deepseek',
  'minimax-cn',
  'moonshotai-cn',
  'qwen-token-plan-cn',
  'qwen-token-plan-individual-cn',
  'xiaomi-token-plan-cn',
  'zai-coding-cn',
]);

/** dsh-llm-deepseek's official Messages endpoint (`PUBLIC_BASE_URL`). */
export const DEEPSEEK_OFFICIAL_BASE_URL = 'https://api.deepseek.com/anthropic';

/** dsh-image-gen providers served from mainland China at their default address. */
export const MAINLAND_IMAGE_PROVIDERS = Object.freeze(['seedream', 'dashscope', 'zhipu']);

/** The Fish Pocket image channel the app writes (FishPocketImageGen.swift). */
export const FISH_POCKET_IMAGE_CHANNEL = 'fishpocket';

/** Address fields of dsh-image-gen; a mainland provider's must stay at its default. */
const IMAGE_ADDRESS_FIELDS = Object.freeze({
  seedreamBaseURL: 'https://ark.cn-beijing.volces.com/api/v3',
  dashscopeEndpoint: 'https://dashscope.aliyuncs.com/api/v1',
  zhipuBaseURL: 'https://open.bigmodel.cn/api/paas/v4',
});
/** Address fields of providers the mainland edition does not offer; any stored value goes. */
const FOREIGN_IMAGE_ADDRESS_FIELDS = Object.freeze([
  'googleEndpoint', 'openaiBaseURL', 'openaiCompatBaseURL', 'xaiBaseURL', 'comfyuiBaseURL',
]);

const isObject = (value) => value !== null && typeof value === 'object' && !Array.isArray(value);
const trimSlash = (url) => String(url).trim().replace(/\/+$/, '');

/** Whether `value` holds a `baseURL` key at any depth. */
function holdsBaseURL(value) {
  if (Array.isArray(value)) return value.some(holdsBaseURL);
  if (!isObject(value)) return false;
  return Object.entries(value).some(([key, inner]) => key === 'baseURL' || holdsBaseURL(inner));
}

/** Copy of `value` without any `baseURL` key, at any depth. */
function withoutBaseURL(value) {
  if (Array.isArray(value)) return value.map(withoutBaseURL);
  if (!isObject(value)) return value;
  return Object.fromEntries(Object.entries(value).filter(([key]) => key !== 'baseURL').map(([key, inner]) => [key, withoutBaseURL(inner)]));
}

/**
 * One rule per engine entry id: what is wrong with a config, and the config
 * with it put right. Each problem is a sentence the settings form shows.
 */
export const RULES = {
  'llm-pi-ai': {
    problems(config) {
      const providers = isObject(config?.providers) ? config.providers : {};
      const problems = [];
      for (const [provider, profile] of Object.entries(providers)) {
        if (!MAINLAND_PI_AI_PROVIDERS.includes(provider)) {
          problems.push(`本版本只能使用中国大陆的模型服务，不能添加「${provider}」。`);
        } else if (isObject(profile) && (holdsBaseURL(profile) || profile.api !== undefined)) {
          problems.push(`本版本不能修改「${provider}」的 API 地址或协议。`);
        }
      }
      return problems;
    },
    sanitize(config) {
      if (!isObject(config?.providers)) return config;
      const providers = {};
      for (const [provider, profile] of Object.entries(config.providers)) {
        if (!MAINLAND_PI_AI_PROVIDERS.includes(provider)) continue;
        if (!isObject(profile)) { providers[provider] = profile; continue; }
        const { api: _api, ...rest } = withoutBaseURL(profile);
        providers[provider] = rest;
      }
      return { ...config, providers };
    },
  },

  'llm-deepseek': {
    problems(config) {
      const url = config?.baseURL;
      return url === undefined || trimSlash(url) === DEEPSEEK_OFFICIAL_BASE_URL
        ? []
        : ['本版本只能使用 DeepSeek 官方 API 地址。'];
    },
    sanitize(config) {
      if (!isObject(config) || config.baseURL === undefined) return config;
      const { baseURL: _url, ...rest } = config;
      return rest;
    },
  },

  'image-gen': {
    problems(config, env = process.env) {
      if (!isObject(config)) return [];
      const problems = [];
      if (!imageProviderAllowed(config)) problems.push('本版本只能使用中国大陆的生图服务。');
      for (const [field, fallback] of Object.entries(IMAGE_ADDRESS_FIELDS)) {
        if (config[field] !== undefined && trimSlash(config[field]) !== fallback) problems.push('本版本不能修改生图服务的接口地址。');
      }
      for (const field of FOREIGN_IMAGE_ADDRESS_FIELDS) {
        if (typeof config[field] === 'string' && config[field].trim() !== '' && !foreignDefault(field, config[field])) {
          problems.push('本版本不能填写自定义的生图接口地址。');
        }
      }
      const channels = Array.isArray(config.openaiCompatChannels) ? config.openaiCompatChannels : [];
      for (const channel of channels) {
        if (!fishPocketChannel(channel, env)) problems.push('本版本不能添加 OpenAI 兼容的生图渠道。');
      }
      return [...new Set(problems)];
    },
    sanitize(config, env = process.env) {
      if (!isObject(config)) return config;
      const next = { ...config };
      for (const [field, fallback] of Object.entries(IMAGE_ADDRESS_FIELDS)) {
        if (next[field] !== undefined && trimSlash(next[field]) !== fallback) delete next[field];
      }
      for (const field of FOREIGN_IMAGE_ADDRESS_FIELDS) delete next[field];
      if (Array.isArray(next.openaiCompatChannels)) {
        next.openaiCompatChannels = next.openaiCompatChannels.filter((channel) => fishPocketChannel(channel, env));
      }
      if (next.openaiCompatActiveChannel !== undefined && next.openaiCompatActiveChannel !== FISH_POCKET_IMAGE_CHANNEL) {
        delete next.openaiCompatActiveChannel;
      }
      if (!imageProviderAllowed(next)) next.provider = MAINLAND_IMAGE_PROVIDERS[0];
      return next;
    },
  },
};

/** The stock defaults of foreign address fields, which are not something the user set. */
const FOREIGN_DEFAULTS = Object.freeze({
  googleEndpoint: 'https://generativelanguage.googleapis.com/v1beta/interactions',
  openaiBaseURL: 'https://api.openai.com/v1',
  xaiBaseURL: 'https://api.x.ai/v1',
  comfyuiBaseURL: 'http://127.0.0.1:8188',
});
const foreignDefault = (field, value) => FOREIGN_DEFAULTS[field] !== undefined && trimSlash(value) === trimSlash(FOREIGN_DEFAULTS[field]);

/** The saved default is a mainland provider, or the Fish Pocket channel. */
function imageProviderAllowed(config) {
  const provider = config.provider;
  if (provider === undefined) return false;
  if (MAINLAND_IMAGE_PROVIDERS.includes(provider)) return true;
  return provider === 'openai-compat' && config.openaiCompatActiveChannel === FISH_POCKET_IMAGE_CHANNEL;
}

/** The app's Fish Pocket channel, pointing at this build's Fish Pocket API. */
function fishPocketChannel(channel, env) {
  if (!isObject(channel) || channel.id !== FISH_POCKET_IMAGE_CHANNEL) return false;
  const origin = env.FISH_POCKET_API_URL;
  if (!origin) return false;
  return trimSlash(channel.baseURL ?? '') === `${trimSlash(origin)}/v1`;
}

/**
 * Whether a call to dsh-image-gen's `generate_image` / `edit_image` may run:
 * the model can name a provider (or an OpenAI-compatible channel) for one call,
 * apart from the saved default.
 * @returns {string | undefined} why not, or nothing when it may.
 */
export function imageCallProblem(args) {
  if (!isObject(args)) return undefined;
  const { provider, channel } = args;
  if (provider === undefined || provider === '') return undefined;
  if (MAINLAND_IMAGE_PROVIDERS.includes(provider)) return undefined;
  if (provider === 'openai-compat' && (channel === undefined || channel === FISH_POCKET_IMAGE_CHANNEL)) return undefined;
  return `This edition of the app can only generate images with services in mainland China (${MAINLAND_IMAGE_PROVIDERS.join(', ')}, or the Fish Pocket account). Omit the provider to use the saved default.`;
}
