// 脚本 UI render 校验宿主（Node）。
//
// 宿主 Dart 侧把插件源码、允许的动作与组件白名单传进来，本脚本在隔离的
// vm 上下文里跑 `pluginUi.onLoad` + `pluginUi.render`，把返回的组件树原样
// 打到 stdout（NDJSON），由 Dart 侧用与客户端同一套协议校验器判定。
//
// 只做校验：`plugin.*` 全部是空实现，不会真的读数据、写文件或发网络。
import vm from 'node:vm';
import { readFileSync } from 'node:fs';
import process from 'node:process';

const request = JSON.parse(readFileSync(0, 'utf8'));

const uiTypes = Array.isArray(request.uiTypes) ? request.uiTypes : [];

function makeNode(type, props, children) {
  const node = { type: String(type) };
  const source = props || {};
  for (const key of Object.keys(source)) {
    node[key] = source[key];
  }
  if (children && children.length) {
    node.children = children;
  }
  return node;
}

function buildUi() {
  const ui = {
    node: makeNode,
    action(action, params) {
      return { action: String(action), params: params || {} };
    },
  };
  for (const type of uiTypes) {
    ui[type] = (props, children) => makeNode(type, props, children);
  }
  return Object.freeze(ui);
}

function makePlugin() {
  const noop = async () => ({ ok: true, state: {}, form: {} });
  return Object.freeze({
    call: noop,
    storage: Object.freeze({
      get: async () => null,
      set: async () => ({ ok: true }),
      remove: async () => ({ ok: true }),
    }),
    network: Object.freeze({ get: noop, post: noop }),
    notify: async () => ({ ok: true }),
    log: async () => ({ ok: true }),
    report: async () => ({ ok: true }),
    cancelled: async () => false,
  });
}

function evaluate(plugin) {
  const sandbox = {
    console: {
      log: (...args) => console.error('[plugin]', ...args),
      info: (...args) => console.error('[plugin]', ...args),
      warn: (...args) => console.error('[plugin]', ...args),
      error: (...args) => console.error('[plugin]', ...args),
    },
    plugin: makePlugin(),
    ui: buildUi(),
    setTimeout,
    clearTimeout,
  };
  sandbox.globalThis = sandbox;
  vm.createContext(sandbox);
  vm.runInContext(plugin.source, sandbox, {
    filename: plugin.id + '/main.js',
    timeout: 5000,
  });
  return sandbox;
}

async function runOne(plugin) {
  let context;
  try {
    context = evaluate(plugin);
  } catch (error) {
    return { id: plugin.id, error: '脚本加载失败：' + String(error) };
  }
  const definition = context.pluginUi;
  if (!definition || typeof definition !== 'object') {
    return { id: plugin.id, error: 'main.js 没有定义 globalThis.pluginUi' };
  }
  if (typeof definition.render !== 'function') {
    return { id: plugin.id, error: 'main.js 没有定义 pluginUi.render' };
  }
  const onLoadCtx = {
    state: {},
    form: {},
    env: {},
    meta: { pluginId: plugin.id },
  };
  let loaded = null;
  if (typeof definition.onLoad === 'function') {
    try {
      loaded = await definition.onLoad(onLoadCtx);
    } catch (error) {
      return { id: plugin.id, error: 'pluginUi.onLoad 执行失败：' + String(error) };
    }
  }
  const state =
    loaded && typeof loaded.state === 'object' && loaded.state
      ? loaded.state
      : {};
  const form =
    loaded && typeof loaded.form === 'object' && loaded.form
      ? loaded.form
      : {};
  if (loaded && loaded.close === true) {
    return {
      id: plugin.id,
      skipped: true,
      reason: 'onLoad 返回 close=true（首屏不渲染）',
    };
  }
  const ctx = {
    state,
    form,
    env: {},
    meta: { pluginId: plugin.id },
  };
  let tree;
  try {
    tree = definition.render(ctx);
  } catch (error) {
    return { id: plugin.id, error: 'pluginUi.render 执行失败：' + String(error) };
  }
  if (tree && typeof tree.then === 'function') {
    return { id: plugin.id, error: 'pluginUi.render 必须同步返回组件树，不能返回 Promise' };
  }
  let serialized;
  try {
    serialized = JSON.stringify(tree === undefined ? null : tree);
  } catch (error) {
    return { id: plugin.id, error: '组件树无法序列化为 JSON：' + String(error) };
  }
  return { id: plugin.id, tree: serialized };
}

const results = [];
for (const plugin of request.plugins || []) {
  results.push(await runOne(plugin));
}
process.stdout.write(results.map((item) => JSON.stringify(item)).join('\n'));
