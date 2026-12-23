/// Node 侧脚本 UI 校验宿主源码（与运行时 `pluginUi` 契约同源）。
///
/// 宿主把插件源码、允许的动作与组件白名单作为 stdin JSON 传进来，本脚本在
/// `node:vm` 隔离上下文里执行 `pluginUi.onLoad` + `pluginUi.render`，再把
/// 组件树与 onLoad 的 state/form 以 NDJSON 打到 stdout，由 Dart 侧用
/// `parsePluginUiScriptRender`（客户端同一套协议）判定。
///
/// `plugin.*` 全部是空实现，只做校验，不会真的读数据、写文件或发网络。
/// `uiTypes` 由调用方从 `kPluginComponents.keys` 传入，避免组件白名单漂移。
const String kPluginUiRenderHarnessSource = r'''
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
  };
  sandbox.globalThis = sandbox;
  vm.createContext(sandbox);
  vm.runInContext(plugin.source, sandbox, {
    filename: plugin.id + '/main.js',
    timeout: 5000,
  });
  return sandbox;
}

function merge(base, override) {
  if (!override || typeof override !== 'object' || Array.isArray(override)) {
    return base;
  }
  return { ...base, ...override };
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
  if (loaded && loaded.close === true) {
    return {
      id: plugin.id,
      skipped: true,
      reason: 'onLoad 返回 close=true（首屏不渲染）',
    };
  }
  const state = merge(
    loaded && loaded.state && typeof loaded.state === 'object' ? loaded.state : {},
    plugin.state,
  );
  const form = merge(
    loaded && loaded.form && typeof loaded.form === 'object' ? loaded.form : {},
    plugin.form,
  );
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
  let serializedTree;
  let serializedState;
  let serializedForm;
  try {
    serializedTree = JSON.stringify(tree === undefined ? null : tree);
    serializedState = JSON.stringify(state);
    serializedForm = JSON.stringify(form);
  } catch (error) {
    return { id: plugin.id, error: '组件树无法序列化为 JSON：' + String(error) };
  }
  return {
    id: plugin.id,
    tree: serializedTree,
    state: serializedState,
    form: serializedForm,
  };
}

const results = [];
for (const plugin of request.plugins || []) {
  results.push(await runOne(plugin));
}
process.stdout.write(results.map((item) => JSON.stringify(item)).join('\n'));
''';
