// 由 packages/plugin_core 生成，请勿手改。
// 重新生成：dart run tool/generate_plugin_sdk.dart

export {};

export type PluginPermission = "audio.output" | "clipboard" | "component.browser" | "component.media" | "files" | "input.keyboard" | "library" | "library.shared" | "native" | "network" | "notifications" | "process" | "satellite" | "storage" | "vault";

export interface PluginActionResult {
  ok?: boolean;
  state?: Record<string, unknown>;
  form?: Record<string, unknown>;
  toast?: string;
  close?: boolean;
  rerender?: boolean;
  code?: string;
  message?: string;
}

export interface PluginNetworkResponse {
  ok: boolean;
  status: number;
  headers: Record<string, string>;
  body: string;
}

export type PluginHostActionId =
  "calendar.dataset.fetch"
  | "calendar.workday"
  | "ui.close"
  | "ui.cancel"
  | "ui.set_form"
  | "ui.set_busy"
  | "plugin.reload"
  | "ui.navigate"
  | "ui.back"
  | "ui.pick_file"
  | "ui.save_file"
  | "files.data.resolve"
  | "files.data.list"
  | "files.data.rename"
  | "motto.load"
  | "motto.status"
  | "motto.save"
  | "network.public_ip"
  | "network.load"
  | "network.clear_history"
  | "system_info.load"
  | "system_info.save"
  | "js_console.load"
  | "js_console.submit"
  | "js_console.clear"
  | "js_console.reset"
  | "js_console.recall"
  | "qr.generate"
  | "qr.save"
  | "web_bookmarks.load"
  | "web_bookmarks.save"
  | "web_bookmarks.delete"
  | "web_bookmarks.open"
  | "web_bookmarks.select"
  | "web_bookmarks.reset"
  | "opencode_tool.load"
  | "opencode_quota.load"
  | "opencode_quota.save"
  | "app_traces.load"
  | "app_traces.save_settings"
  | "app_traces.scan"
  | "app_traces.clean"
  | "app_traces.kill_processes"
  | "app_traces.reinstall"
  | "cleaner.scan"
  | "cleaner.clean"
  | "hosts.load"
  | "hosts.save"
  | "hosts.apply"
  | "startup.load"
  | "startup.set_enabled"
  | "startup.delete"
  | "startup.add"
  | "startup.copy_command"
  | "startup.export"
  | "input.keyboard.start"
  | "input.keyboard.stop"
  | "input.keyboard.diagnostics"
  | "audio.synth.start"
  | "audio.synth.stop"
  | "audio.synth.note_on"
  | "audio.synth.note_off"
  | "audio.synth.set_instrument"
  | "audio.synth.set_volume"
  | "audio.sequence.play"
  | "audio.sequence.stop"
  | "audio.sequence.status"
  | "browser.status"
  | "browser.open"
  | "browser.close"
  | "browser.eval"
  | "browser.navigate"
  | "browser.history"
  | "browser.url"
  | "browser.state"
  | "browser.ua"
  | "browser.cookies"
  | "browser.cef.status"
  | "browser.cef.install"
  | "browser.network"
  | "browser.screenshot"
  | "browser.session.open"
  | "browser.session.close"
  | "browser.session.list"
  | "browser.page.goto"
  | "browser.page.evaluate"
  | "browser.page.wait_for"
  | "browser.page.click"
  | "browser.page.fill"
  | "browser.page.content"
  | "browser.page.screenshot"
  | "browser.page.cookies"
  | "browser.page.network"
  | "media.ffmpeg.status"
  | "media.ffmpeg.install"
  | "media.probe"
  | "media.transcode.start"
  | "media.transcode.status"
  | "media.transcode.cancel"
  | "native.start"
  | "native.call"
  | "native.stop"
  | "native.status"
  | "sqlite.open"
  | "sqlite.close"
  | "sqlite.tables"
  | "sqlite.table"
  | "sqlite.page"
  | "sqlite.row.load"
  | "sqlite.row.blank"
  | "sqlite.row.insert"
  | "sqlite.row.update"
  | "sqlite.row.delete"
  | "sqlite.exec"
  | "server_manager.config.get"
  | "server_manager.config.set"
  | "server_manager.identity.import"
  | "server_manager.ping"
  | "server_manager.env"
  | "server_manager.apps.list"
  | "server_manager.apps.show"
  | "server_manager.apps.deploy"
  | "server_manager.apps.start"
  | "server_manager.apps.stop"
  | "server_manager.apps.restart"
  | "server_manager.apps.rollback"
  | "server_manager.apps.logs"
  | "server_manager.apps.health"
  | "gsm.config.get"
  | "gsm.config.set"
  | "gsm.ping"
  | "gsm.status"
  | "gsm.apps.list"
  | "gsm.apps.get"
  | "gsm.apps.create"
  | "gsm.apps.delete"
  | "gsm.apps.start"
  | "gsm.apps.stop"
  | "gsm.apps.restart"
  | "gsm.apps.rotate"
  | "gsm.apps.logs"
  | "vault.status"
  | "vault.entries.list"
  | "vault.entry.get"
  | "vault.entry.save"
  | "vault.entry.delete"
  | "vault.store.get"
  | "vault.store.set"
  | "vault.store.delete"
  | "vault.store.list"
  | "vault.key.generate"
  | "vault.key.list"
  | "vault.key.sign"
  | "vault.key.delete"
  | "clipboard.write"
  | "library.status"
  | "library.items.list"
  | "library.item.get"
  | "library.item.import"
  | "library.item.update"
  | "library.item.delete"
  | "library.item.share"
  | "library.item.unshare"
  | "library.folders.list"
  | "library.item.metadata"
  | "library.item.resolve"
  | "audio.playback.play"
  | "audio.playback.status"
  | "audio.playback.toggle"
  | "audio.playback.stop"
  | "audio.playback.next"
  | "audio.playback.previous"
  | "audio.playback.cycle_play_mode"
  | "audio.playback.seek"
  | "audio.playback.set_volume"
;

export interface PluginHostActionParams {
  "calendar.dataset.fetch": {
    datasetId: string;
    refresh?: boolean;
  };
  "calendar.workday": {
    op: string;
    calendarId?: string;
    from?: string;
    to?: string;
    refresh?: boolean;
  };
  "ui.close": Record<string, unknown>;
  "ui.cancel": {
    job?: string;
    action?: string;
    params?: Record<string, unknown>;
  };
  "ui.set_form": Record<string, unknown>;
  "ui.set_busy": {
    value?: boolean;
  };
  "plugin.reload": Record<string, unknown>;
  "ui.navigate": {
    page?: string;
    params?: Record<string, unknown>;
  };
  "ui.back": Record<string, unknown>;
  "ui.pick_file": {
    title?: string;
    extensions?: string[];
    multiple?: boolean;
    directory?: boolean;
    initialDirectory?: string;
  };
  "ui.save_file": {
    title?: string;
    fileName?: string;
    extensions?: string[];
    initialDirectory?: string;
  };
  "files.data.resolve": {
    relativePath: string;
  };
  "files.data.list": {
    relativePath?: string;
    recursive?: boolean;
  };
  "files.data.rename": {
    relativePath: string;
    newRelativePath: string;
  };
  "motto.load": Record<string, unknown>;
  "motto.status": {
    compact?: boolean;
  };
  "motto.save": {
    mottos?: string[];
    intervalSeconds?: number;
    fontFamily?: string;
    fontSize?: number;
  };
  "network.public_ip": Record<string, unknown>;
  "network.load": Record<string, unknown>;
  "network.clear_history": Record<string, unknown>;
  "system_info.load": Record<string, unknown>;
  "system_info.save": {
    intervalSeconds?: number;
  };
  "js_console.load": Record<string, unknown>;
  "js_console.submit": {
    input: string;
  };
  "js_console.clear": Record<string, unknown>;
  "js_console.reset": Record<string, unknown>;
  "js_console.recall": {
    text: string;
  };
  "qr.generate": {
    text?: string;
  };
  "qr.save": {
    text?: string;
  };
  "web_bookmarks.load": Record<string, unknown>;
  "web_bookmarks.save": {
    id?: string;
    title?: string;
    url?: string;
    group?: string;
  };
  "web_bookmarks.delete": {
    id?: string;
  };
  "web_bookmarks.open": {
    id?: string;
  };
  "web_bookmarks.select": {
    id?: string;
  };
  "web_bookmarks.reset": Record<string, unknown>;
  "opencode_tool.load": Record<string, unknown>;
  "opencode_quota.load": Record<string, unknown>;
  "opencode_quota.save": {
    apiKey?: string;
    close?: boolean;
  };
  "app_traces.load": Record<string, unknown>;
  "app_traces.save_settings": {
    customPaths?: string;
    reinstallCommand?: string;
  };
  "app_traces.scan": {
    customPaths?: string;
  };
  "app_traces.clean": {
    customPaths?: string;
    uninstall?: boolean;
  };
  "app_traces.kill_processes": Record<string, unknown>;
  "app_traces.reinstall": {
    reinstallCommand?: string;
  };
  "cleaner.scan": Record<string, unknown>;
  "cleaner.clean": {
    ids?: string[];
    selection?: boolean[];
  };
  "hosts.load": Record<string, unknown>;
  "hosts.save": {
    text?: string;
  };
  "hosts.apply": {
    op?: string;
    entry?: Record<string, unknown>;
    enabled?: boolean;
    ip?: string;
    hostnames?: string;
    comment?: string;
    text?: string;
  };
  "startup.load": Record<string, unknown>;
  "startup.set_enabled": {
    item?: Record<string, unknown>;
    enabled?: boolean;
  };
  "startup.delete": {
    item?: Record<string, unknown>;
  };
  "startup.add": {
    name?: string;
    command?: string;
    scope?: string;
  };
  "startup.copy_command": {
    item?: Record<string, unknown>;
  };
  "startup.export": Record<string, unknown>;
  "input.keyboard.start": Record<string, unknown>;
  "input.keyboard.stop": {
    id?: string;
  };
  "input.keyboard.diagnostics": {
    id?: string;
  };
  "audio.synth.start": {
    volume?: number;
    instrument?: string;
  };
  "audio.synth.stop": Record<string, unknown>;
  "audio.synth.note_on": {
    vk?: number;
    scan?: number;
    volume?: number;
  };
  "audio.synth.note_off": {
    vk?: number;
  };
  "audio.synth.set_instrument": {
    instrument?: string;
  };
  "audio.synth.set_volume": {
    volume?: number;
  };
  "audio.sequence.play": {
    notes: Record<string, unknown>[];
    bpm?: number;
    instrument?: string;
    volume?: number;
    label?: string;
  };
  "audio.sequence.stop": {
    runId?: string;
  };
  "audio.sequence.status": Record<string, unknown>;
  "browser.status": Record<string, unknown>;
  "browser.open": {
    url: string;
    title?: string;
    userAgent?: string;
    cookies?: Record<string, unknown>[];
    engine?: string;
  };
  "browser.close": Record<string, unknown>;
  "browser.eval": {
    script: string;
  };
  "browser.navigate": {
    url: string;
  };
  "browser.history": {
    op: string;
  };
  "browser.url": Record<string, unknown>;
  "browser.state": Record<string, unknown>;
  "browser.ua": {
    userAgent?: string;
  };
  "browser.cookies": {
    op?: string;
    url: string;
    name?: string;
    value?: string;
    domain?: string;
    path?: string;
  };
  "browser.cef.status": Record<string, unknown>;
  "browser.cef.install": Record<string, unknown>;
  "browser.network": {
    op?: string;
    urlContains?: string;
    method?: string;
  };
  "browser.screenshot": {
    selector?: string;
    rect?: Record<string, unknown>;
  };
  "browser.session.open": {
    url: string;
    viewportWidth?: number;
    viewportHeight?: number;
    userAgent?: string;
    cookies?: Record<string, unknown>[];
    ephemeral?: boolean;
  };
  "browser.session.close": {
    sessionId: string;
  };
  "browser.session.list": Record<string, unknown>;
  "browser.page.goto": {
    sessionId: string;
    url: string;
    waitUntil?: string;
    timeoutMs?: number;
  };
  "browser.page.evaluate": {
    sessionId: string;
    script: string;
  };
  "browser.page.wait_for": {
    sessionId: string;
    selector?: string;
    function?: string;
    timeoutMs?: number;
  };
  "browser.page.click": {
    sessionId: string;
    selector?: string;
    text?: string;
    waitFor?: string;
    timeoutMs?: number;
  };
  "browser.page.fill": {
    sessionId: string;
    selector: string;
    value?: string;
  };
  "browser.page.content": {
    sessionId: string;
    selector?: string;
    textOnly?: boolean;
  };
  "browser.page.screenshot": {
    sessionId: string;
    selector?: string;
    rect?: Record<string, unknown>;
  };
  "browser.page.cookies": {
    sessionId: string;
    op?: string;
    url?: string;
    name?: string;
    value?: string;
    domain?: string;
    path?: string;
  };
  "browser.page.network": {
    sessionId: string;
    op?: string;
    urlContains?: string;
    method?: string;
  };
  "media.ffmpeg.status": Record<string, unknown>;
  "media.ffmpeg.install": Record<string, unknown>;
  "media.probe": {
    input: string;
  };
  "media.transcode.start": {
    input: string;
    output: string;
    copy?: boolean;
    startSec?: number;
    durationSec?: number;
    videoCodec?: string;
    audioCodec?: string;
    crf?: number;
    preset?: string;
    scale?: string;
  };
  "media.transcode.status": {
    jobId: string;
  };
  "media.transcode.cancel": {
    jobId: string;
  };
  "native.start": Record<string, unknown>;
  "native.call": {
    command?: string;
    params?: Record<string, unknown>;
    id?: string;
  };
  "native.stop": {
    id?: string;
  };
  "native.status": {
    id?: string;
  };
  "sqlite.open": {
    path?: string;
  };
  "sqlite.close": {
    id?: string;
  };
  "sqlite.tables": {
    id?: string;
  };
  "sqlite.table": {
    id?: string;
    table?: string;
    page?: number;
  };
  "sqlite.page": {
    id?: string;
    table?: string;
    page?: number;
    direction?: string;
  };
  "sqlite.row.load": {
    id?: string;
    table?: string;
    rowid?: number;
  };
  "sqlite.row.blank": {
    id?: string;
    table?: string;
  };
  "sqlite.row.insert": {
    id?: string;
    table?: string;
    values?: Record<string, unknown>;
    page?: number;
  };
  "sqlite.row.update": {
    id?: string;
    table?: string;
    rowid?: number;
    values?: Record<string, unknown>;
    page?: number;
  };
  "sqlite.row.delete": {
    id?: string;
    table?: string;
    rowid?: number;
    page?: number;
  };
  "sqlite.exec": {
    id?: string;
    sql?: string;
  };
  "server_manager.config.get": Record<string, unknown>;
  "server_manager.config.set": {
    entryId?: number;
    title?: string;
    host?: string;
    user?: string;
    port?: number;
    identityFile?: string;
    privateKey?: string;
    knownHostsFile?: string;
    remoteBinary?: string;
  };
  "server_manager.identity.import": {
    path: string;
  };
  "server_manager.ping": {
    entryId?: number;
  };
  "server_manager.env": {
    entryId?: number;
  };
  "server_manager.apps.list": {
    entryId?: number;
  };
  "server_manager.apps.show": {
    entryId?: number;
    id?: string;
  };
  "server_manager.apps.deploy": {
    entryId?: number;
    id?: string;
    version?: string;
  };
  "server_manager.apps.start": {
    entryId?: number;
    id?: string;
  };
  "server_manager.apps.stop": {
    entryId?: number;
    id?: string;
  };
  "server_manager.apps.restart": {
    entryId?: number;
    id?: string;
  };
  "server_manager.apps.rollback": {
    entryId?: number;
    id?: string;
  };
  "server_manager.apps.logs": {
    entryId?: number;
    id?: string;
    lines?: number;
  };
  "server_manager.apps.health": {
    entryId?: number;
    id?: string;
  };
  "gsm.config.get": Record<string, unknown>;
  "gsm.config.set": {
    serverUrl?: string;
    appId?: string;
    keyVersion?: number;
    key?: string;
    insecureTls?: boolean;
    timeoutSeconds?: number;
  };
  "gsm.ping": Record<string, unknown>;
  "gsm.status": Record<string, unknown>;
  "gsm.apps.list": Record<string, unknown>;
  "gsm.apps.get": {
    id?: string;
  };
  "gsm.apps.create": {
    id?: string;
    name?: string;
    port?: number;
  };
  "gsm.apps.delete": {
    id?: string;
    keepData?: boolean;
  };
  "gsm.apps.start": {
    id?: string;
  };
  "gsm.apps.stop": {
    id?: string;
  };
  "gsm.apps.restart": {
    id?: string;
  };
  "gsm.apps.rotate": {
    id?: string;
    revokePrevious?: boolean;
  };
  "gsm.apps.logs": {
    id?: string;
    lines?: number;
  };
  "vault.status": Record<string, unknown>;
  "vault.entries.list": Record<string, unknown>;
  "vault.entry.get": {
    id: number;
    includeSecrets?: boolean;
  };
  "vault.entry.save": {
    id?: number;
    title?: string;
    username?: string;
    website?: string;
    group?: string;
    notes?: string;
    options?: {
    key?: string;
    value?: string;
    secret?: boolean;
  }[];
  };
  "vault.entry.delete": {
    id: number;
  };
  "vault.store.get": {
    key: string;
  };
  "vault.store.set": {
    key: string;
    value: string;
  };
  "vault.store.delete": {
    key: string;
  };
  "vault.store.list": Record<string, unknown>;
  "vault.key.generate": {
    label: string;
    target?: string;
    targetKind?: string;
    requireConfirm?: boolean;
  };
  "vault.key.list": Record<string, unknown>;
  "vault.key.sign": {
    id: string;
    challenge: string;
  };
  "vault.key.delete": {
    id: string;
  };
  "clipboard.write": {
    text: string;
  };
  "library.status": Record<string, unknown>;
  "library.items.list": {
    bucket?: string;
    mediaKind?: string;
    extension?: string;
    query?: string;
    favorite?: boolean;
    scope?: string;
    limit?: number;
    offset?: number;
  };
  "library.item.get": {
    id?: string;
    uri?: string;
  };
  "library.item.import": {
    paths: string[];
  };
  "library.item.update": {
    id?: string;
    uri?: string;
    fileName?: string;
    note?: string;
    favorite?: boolean;
  };
  "library.item.delete": {
    id?: string;
    uri?: string;
    confirm?: boolean;
  };
  "library.item.share": {
    id?: string;
    uri?: string;
  };
  "library.item.unshare": {
    id?: string;
    uri?: string;
  };
  "library.folders.list": Record<string, unknown>;
  "library.item.metadata": {
    id?: string;
    uri?: string;
  };
  "library.item.resolve": {
    paths: string[];
  };
  "audio.playback.play": {
    items: string[];
    startIndex?: number;
    positionMs?: number;
  };
  "audio.playback.status": Record<string, unknown>;
  "audio.playback.toggle": Record<string, unknown>;
  "audio.playback.stop": Record<string, unknown>;
  "audio.playback.next": Record<string, unknown>;
  "audio.playback.previous": Record<string, unknown>;
  "audio.playback.cycle_play_mode": Record<string, unknown>;
  "audio.playback.seek": {
    positionMs: number;
  };
  "audio.playback.set_volume": {
    volume: number;
  };
}

export interface PluginHostApi {
  call<K extends PluginHostActionId>(
    action: K,
    params?: PluginHostActionParams[K],
  ): Promise<PluginActionResult>;
  storage: {
    get(key: string): Promise<unknown>;
    set(key: string, value: unknown): Promise<boolean>;
    remove(key: string): Promise<boolean>;
  };
  network: {
    get(url: string, headers?: Record<string, string>):
      Promise<PluginNetworkResponse>;
    post(url: string, body: string, headers?: Record<string, string>):
      Promise<PluginNetworkResponse>;
  };
  notify(title: string, body: string): Promise<boolean>;
  log(level: 'debug' | 'info' | 'warn' | 'error', message: string): Promise<boolean>;
  report(progress: {
    state?: Record<string, unknown>;
    form?: Record<string, unknown>;
    toast?: string;
  }): Promise<boolean>;
  cancelled(): Promise<boolean>;
}

export type PluginActionHandler = (
  params: Record<string, unknown>,
) => PluginActionResult | Promise<PluginActionResult>;

export type PluginUiProps = Record<string, unknown>;

export interface PluginUiCondition {
  path?: string;
  equals?: unknown;
  notEquals?: unknown;
  in?: unknown[];
  exists?: boolean;
  empty?: boolean;
  gt?: number;
  gte?: number;
  lt?: number;
  lte?: number;
  contains?: string | unknown[];
  all?: PluginUiCondition[];
  any?: PluginUiCondition[];
  not?: PluginUiCondition;
}

export type PluginUiTransition = {
  type?: 'none' | 'fade' | 'slide';
  durationMs?: number;
  curve?: string;
  offset?: number;
  direction?: 'up' | 'down' | 'left' | 'right';
};

export interface PluginUiAction {
  action: string;
  params?: Record<string, unknown>;
}

export interface PluginUiNode {
  type: string;
  id?: string;
  key?: string;
  flex?: number;
  width?: number;
  height?: number;
  padding?: number | 'xs' | 'sm' | 'md' | 'lg' | 'xl';
  testKey?: string;
  visibleIf?: PluginUiCondition;
  disabledIf?: PluginUiCondition;
  onTap?: PluginUiAction;
  onLongPress?: PluginUiAction;
  transition?: 'none' | 'fade' | 'slide' | PluginUiTransition;
  children?: PluginUiNode[];
  [prop: string]: unknown;
}

export interface PluginUiEnv {
  pane: 'main' | 'side' | 'single';
  viewportClass?: 'xs' | 'sm' | 'md' | 'lg';
  sizeClass?: 'xs' | 'sm' | 'md' | 'lg';
  width?: number;
  height?: number;
  textScale?: number;
  minWidth?: number;
  minHeight?: number;
  /** 槽位类型（顶部紧凑槽 / 页面大卡）；不是宽度档位 */
  compact?: boolean;
  /** @deprecated 请改用 viewportClass（页面）或 sizeClass（卡片） */
  layoutClass?: 'compact' | 'medium' | 'expanded';
  brightness?: string;
  [key: string]: unknown;
}

export interface PluginUiRenderContext {
  state: Record<string, unknown>;
  form: Record<string, unknown>;
  env: PluginUiEnv;
  meta: { pluginId: string; [key: string]: unknown };
}

export interface PluginUiApi {
  node(type: string, props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  action(action: string, params?: Record<string, unknown>): PluginUiAction;
  column(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  row(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  section(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  divider(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  spacer(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  text(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  status(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  progress(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  slider(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  keyValue(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  image(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  list(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  tabs(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  tab(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  textField(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  codeEditor(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  dataGrid(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  keyGrid(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  dynamicForm(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  numberField(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  chips(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  select(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  "switch"(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  checkbox(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  segmented(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  dialog(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  repeater(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  radioGroup(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  badge(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  datePicker(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  timePicker(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  grid(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
  button(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;
}

export interface PluginUiDefinition {
  title?: string;
  onLoad?(
    ctx: PluginUiRenderContext,
  ): PluginActionResult | null | Promise<PluginActionResult | null>;
  render(ctx: PluginUiRenderContext): PluginUiNode | Promise<PluginUiNode>;
}

declare global {
  const plugin: PluginHostApi;
  var pluginActions: Record<string, PluginActionHandler>;
  const ui: PluginUiApi;
  var pluginUi: PluginUiDefinition;
}
