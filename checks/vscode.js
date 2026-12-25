"use strict";

const assert = require("node:assert/strict");
const childProcess = require("node:child_process");
const fs = require("node:fs");
const Module = require("node:module");
const path = require("node:path");
const { PassThrough } = require("node:stream");
const test = require("node:test");
const { setTimeout: sleep } = require("node:timers/promises");
const { fileURLToPath, pathToFileURL } = require("node:url");

const [extension, project, recorder] = process.argv.slice(2).map((argument) => path.resolve(argument));
const manifest = JSON.parse(fs.readFileSync(path.join(extension, "package.json"), "utf8"));
const main = path.join(extension, manifest.main);
const properties = manifest.contributes.configuration.properties;
const minimumVersion = manifest.engines.vscode.replace("^", "");

const BASELINE = {
  Definition: (provider, { document, call, token }) => provider.provideDefinition(document, call, token),
  DocumentSymbol: (provider, { document, token }) => provider.provideDocumentSymbols(document, token),
  FoldingRange: (provider, { document, token }) => provider.provideFoldingRanges(document, {}, token),
  Hover: (provider, { document, call, token }) => provider.provideHover(document, call, token),
  WorkspaceSymbol: (provider, { token }) => provider.provideWorkspaceSymbols("greeting", token),
};
const ADDITIONS = {
  CallHierarchy: { callHierarchyProvider: true },
  CodeActions: { codeActionProvider: { codeActionKinds: ["quickfix", "source.organizeImports", "blood.custom"] } },
  CodeLens: { codeLensProvider: {} },
  Color: { colorProvider: true },
  CompletionItem: { completionProvider: { triggerCharacters: ["."] } },
  Declaration: { declarationProvider: true },
  DocumentFormattingEdit: { documentFormattingProvider: true },
  DocumentHighlight: { documentHighlightProvider: true },
  DocumentLink: { documentLinkProvider: {} },
  DocumentRangeFormattingEdit: { documentRangeFormattingProvider: true },
  DocumentSemanticTokens: { semanticTokensProvider: { legend: { tokenTypes: [], tokenModifiers: [] }, full: true } },
  Implementation: { implementationProvider: true },
  InlayHints: { inlayHintProvider: true },
  InlineCompletionItem: { inlineCompletionProvider: true },
  InlineValues: { inlineValueProvider: true },
  LinkedEditingRange: { linkedEditingRangeProvider: true },
  OnTypeFormattingEdit: { documentOnTypeFormattingProvider: { firstTriggerCharacter: "}" } },
  Reference: { referencesProvider: true },
  Rename: { renameProvider: { prepareProvider: true } },
  SelectionRange: { selectionRangeProvider: true },
  SignatureHelp: { signatureHelpProvider: { triggerCharacters: ["("] } },
  TextDocumentContent: { workspace: { textDocumentContent: { schemes: ["blood"] } } },
  TypeDefinition: { typeDefinitionProvider: true },
  TypeHierarchy: { typeHierarchyProvider: true },
};

const realLoad = Module._load;
const editors = [];

const disposable = () => ({ dispose() {} });
const event = () => disposable();

class Uri {
  constructor(url) {
    this.url = new URL(url);
    this.scheme = this.url.protocol.slice(0, -1);
  }
  static parse(text) {
    return new Uri(text);
  }
  static file(file) {
    return new Uri(pathToFileURL(file));
  }
  get fsPath() {
    return fileURLToPath(this.url);
  }
  toString() {
    return this.url.href;
  }
}

class Disposable {
  constructor(dispose) {
    this.dispose = dispose;
  }
  static from(...disposables) {
    return new Disposable(() => disposables.forEach((item) => item.dispose()));
  }
}

class EventEmitter {
  listeners = new Set();
  event = (listener) => {
    this.listeners.add(listener);
    return { dispose: () => this.listeners.delete(listener) };
  };
  fire(value) {
    return Promise.all([...this.listeners].map((listener) => listener(value)));
  }
  dispose() {
    this.listeners.clear();
  }
}

class CancellationTokenSource {
  token = { isCancellationRequested: false, onCancellationRequested: event };
  cancel() {}
  dispose() {}
}

class DocumentSymbol {
  constructor(name) {
    this.name = name;
  }
}

class CodeActionKind {
  static Empty = new CodeActionKind("");
  static QuickFix = CodeActionKind.Empty.append("quickfix");
  static Refactor = CodeActionKind.Empty.append("refactor");
  static RefactorExtract = CodeActionKind.Refactor.append("extract");
  static RefactorInline = CodeActionKind.Refactor.append("inline");
  static RefactorMove = CodeActionKind.Refactor.append("move");
  static RefactorRewrite = CodeActionKind.Refactor.append("rewrite");
  static Source = CodeActionKind.Empty.append("source");
  static SourceOrganizeImports = CodeActionKind.Source.append("organizeImports");
  static Notebook = CodeActionKind.Empty.append("notebook");
  constructor(value = "") {
    this.value = value;
  }
  append(parts) {
    return new CodeActionKind(this.value ? `${this.value}.${parts}` : parts);
  }
}

function withFallback(api, pattern, create) {
  return new Proxy(api, {
    get(target, name) {
      if (!(name in target) && pattern.test(String(name))) {
        target[name] = create(name);
      }
      return target[name];
    },
  });
}

function outputChannel(logs) {
  let disposed = false;
  const write = (value = "") => {
    assert(!disposed, "wrote to a disposed output channel");
    logs.push(String(value));
  };
  return {
    logLevel: 3,
    onDidChangeLogLevel: event,
    append: write,
    appendLine: write,
    trace: write,
    debug: write,
    info: write,
    warn: write,
    error: write,
    show: write,
    dispose: () => (disposed = true),
  };
}

function onMessage(stream, listener) {
  let buffer = Buffer.alloc(0);
  stream.on("data", (chunk) => {
    buffer = Buffer.concat([buffer, chunk]);
    for (let body = buffer.indexOf("\r\n\r\n") + 4; body >= 4; body = buffer.indexOf("\r\n\r\n") + 4) {
      const end = body + Number(/Content-Length: (\d+)/i.exec(buffer.subarray(0, body))[1]);
      if (buffer.length < end) {
        return;
      }
      listener(JSON.parse(buffer.subarray(body, end)));
      buffer = buffer.subarray(end);
    }
  });
}

function withCapabilities(stream, capabilities) {
  const changed = new PassThrough();
  onMessage(stream, (message) => {
    if (message.result?.capabilities) {
      const mergedWorkspace = capabilities.workspace
        ? { ...message.result.capabilities.workspace, ...capabilities.workspace }
        : undefined;
      Object.assign(message.result.capabilities, capabilities);
      if (mergedWorkspace) {
        message.result.capabilities.workspace = mergedWorkspace;
      }
    }
    const body = JSON.stringify(message);
    changed.write(`Content-Length: ${Buffer.byteLength(body)}\r\n\r\n${body}`);
  });
  stream.on("end", () => changed.end());
  return changed;
}

function load({ settings = {}, trusted = true, capabilities } = {}) {
  const uri = Uri.file(path.join(project, "main.blood"));
  const document = {
    uri,
    languageId: "blood",
    version: 1,
    getText: () => fs.readFileSync(uri.fsPath, "utf8"),
  };
  const editor = { document, errors: [], logs: [], providers: {}, servers: [], trust: new EventEmitter(), closed: false };
  editors.push(editor);

  const languages = {
    createDiagnosticCollection: () => ({ set() {}, delete() {}, clear() {}, dispose() {} }),
    match: (selector, { languageId, uri: { scheme } }) =>
      [selector].flat().some((filter) => filter.language === languageId && filter.scheme === scheme) ? 10 : 0,
  };
  const register =
    (name) =>
    (...registration) => {
      const feature = name.slice("register".length, -"Provider".length);
      editor.providers[feature] = registration.find((value) => !Array.isArray(value));
      return disposable();
    };

  const notify = async () => undefined;
  const api = {
    CancellationTokenSource,
    CodeActionKind,
    Disposable,
    DocumentSymbol,
    EventEmitter,
    Uri,
    LogLevel: { Trace: 1, Info: 3 },
    version: minimumVersion,
    env: { appName: "check", language: "en" },
    languages,
    commands: { registerCommand: disposable },
    window: {
      activeTextEditor: undefined,
      visibleTextEditors: [],
      tabGroups: { all: [], onDidChangeTabs: event },
      createOutputChannel: () => outputChannel(editor.logs),
      showErrorMessage(message) {
        editor.errors.push(message);
        return notify();
      },
      showWarningMessage: notify,
      showInformationMessage: notify,
    },
    workspace: {
      isTrusted: trusted,
      onDidGrantWorkspaceTrust: editor.trust.event,
      workspaceFolders: [{ uri: Uri.file(project), name: "app", index: 0 }],
      textDocuments: [document],
      notebookDocuments: [],
      registerTextDocumentContentProvider: (_scheme, provider) => {
        editor.providers.TextDocumentContent = provider;
        return disposable();
      },
      getConfiguration: (section) => ({
        get(key, fallback) {
          const name = `${section}.${key}`;
          return settings[name] ?? properties[name]?.default ?? fallback;
        },
      }),
    },
  };
  const vscode = withFallback(
    {
      ...api,
      __esModule: true,
      languages: withFallback(languages, /^register\w+Provider$/, register),
      window: withFallback(api.window, /^on(Did|Will)/, () => event),
      workspace: withFallback(api.workspace, /^on(Did|Will)/, () => event),
    },
    /^[A-Z]/,
    () => class {},
  );

  const spawn = (command, args, options) => {
    assert(!editor.closed, "started a server after its test ended");
    const child = childProcess.spawn(command, args, options);
    const exited = new Promise((resolve) => child.once("exit", resolve));
    const received = [];
    onMessage(child.stdout, (message) => received.push(message));
    editor.servers.push({ command, args, child, exited, received });
    if (capabilities) {
      child.stdout = withCapabilities(child.stdout, capabilities);
    }
    return child;
  };
  const modules = { vscode, child_process: { ...childProcess, spawn } };
  Module._load = (request, ...rest) => modules[request] ?? realLoad(request, ...rest);
  delete require.cache[main];
  const { activate, deactivate } = require(main);
  return Object.assign(editor, { activate: () => activate({ subscriptions: [] }), deactivate });
}

function check(name, body) {
  test(name, { timeout: 60000 }, body);
}

test.afterEach(() => {
  for (const editor of editors.splice(0)) {
    editor.closed = true;
    editor.servers.forEach(({ child }) => child.kill("SIGKILL"));
  }
});

async function assertAnswers({ document, errors, providers }) {
  assert.deepEqual(errors, []);
  const lines = document.getText().split("\n");
  const line = lines.findIndex((text) => text.includes('greeting("app")'));
  const call = { line, character: lines[line].indexOf("greeting") };
  const { token } = new CancellationTokenSource();
  const answers = {};
  for (const [feature, ask] of Object.entries(BASELINE)) {
    assert(feature in providers, `blood lsp does not offer ${feature}`);
    answers[feature] = [(await ask(providers[feature], { document, call, token })) ?? []].flat();
    assert(answers[feature].length > 0, `blood lsp does not answer ${feature}`);
  }
  assert.deepEqual(
    answers.DocumentSymbol.map((symbol) => symbol.name),
    ["greeting", "main"],
  );
}

async function assertStops(editor) {
  await editor.deactivate();
  assert.equal(await editor.servers.at(-1).exited, 0);
  assert.deepEqual(editor.errors, []);
}

check("runs blood lsp from PATH by default", async () => {
  const editor = load();
  await editor.activate();
  const [{ command, args, received }] = editor.servers;
  assert.deepEqual([command, args], ["blood", ["lsp"]]);
  const { serverInfo, capabilities } = received[0].result;
  assert.deepEqual(serverInfo, { name: "blood", version: manifest.version });
  assert(capabilities.hoverProvider && capabilities.definitionProvider && capabilities.documentSymbolProvider);
  await assertAnswers(editor);
  await assertStops(editor);
  assert.equal(editor.servers.length, 1);
});

check("accepts features that blood lsp adds", async () => {
  const withoutProviders = {
    diagnosticProvider: { interFileDependencies: true, workspaceDiagnostics: false },
    executeCommandProvider: { commands: ["blood.example"] },
  };
  const editor = load({ capabilities: Object.assign(withoutProviders, ...Object.values(ADDITIONS)) });
  await editor.activate();
  await assertAnswers(editor);
  for (const feature of Object.keys(ADDITIONS)) {
    assert(feature in editor.providers, `the client does not register ${feature}`);
  }
  await assertStops(editor);
});

for (const feature of Object.keys(BASELINE)) {
  check(`notices when blood lsp drops ${feature}`, async () => {
    const capability = `${feature[0].toLowerCase()}${feature.slice(1)}Provider`;
    const editor = load({ capabilities: { [capability]: undefined } });
    await editor.activate();
    await assert.rejects(assertAnswers(editor), { message: `blood lsp does not offer ${feature}` });
    await assertStops(editor);
  });
}

check("starts nothing when disabled", async () => {
  const editor = load({ settings: { "blood.lsp.enable": false } });
  await editor.activate();
  await editor.deactivate();
  assert.deepEqual([editor.servers, editor.errors], [[], []]);
});

check("passes the configured path, arguments and environment to the server", async () => {
  const args = ["--db", path.resolve("custom-store"), "lsp"];
  const record = path.resolve("custom-arguments");
  process.env.BLOOD_CHECK_RECORD = path.resolve("inherited-arguments");
  const editor = load({
    settings: {
      "blood.lsp.path": recorder,
      "blood.lsp.arguments": args,
      "blood.lsp.env": { BLOOD_CHECK_RECORD: record },
    },
  });
  await editor.activate();
  assert.equal(editor.servers[0].command, recorder);
  assert.deepEqual(fs.readFileSync(record, "utf8").trimEnd().split("\n"), args);
  assert(!fs.existsSync(process.env.BLOOD_CHECK_RECORD));
  await assertAnswers(editor);
  await assertStops(editor);
});

check("treats an empty path as blood on PATH", async () => {
  const editor = load({ settings: { "blood.lsp.path": "" } });
  await editor.activate();
  await assertStops(editor);
});

for (const [name, settings, message] of [
  ["path is not a string", { "blood.lsp.path": ["blood"] }, /blood\.lsp\.path must be a string/],
  ["arguments is not an array of strings", { "blood.lsp.arguments": ["lsp", 1] }, /blood\.lsp\.arguments must be an array of strings/],
  ["env is not an object of strings", { "blood.lsp.env": { A: 1 } }, /blood\.lsp\.env must be an object of string values/],
]) {
  check(`rejects invalid settings without leaking environment when ${name}`, async () => {
    const sentinel = "blood-check-env-sentinel";
    process.env.BLOOD_CHECK_SENTINEL = sentinel;
    try {
      const editor = load({ settings });
      await editor.activate();
      await editor.deactivate();
      assert.deepEqual(editor.servers, []);
      assert.equal(editor.errors.length, 1, editor.errors.join("\n"));
      assert.match(editor.errors[0], message);
      assert(![...editor.errors, ...editor.logs].some((text) => text.includes(sentinel)));
    } finally {
      delete process.env.BLOOD_CHECK_SENTINEL;
    }
  });
}

for (const [name, settings, message] of [
  ["the executable is missing", { "blood.lsp.path": "/nonexistent/blood" }, /spawn \/nonexistent\/blood ENOENT/],
  ["the server exits at once", { "blood.lsp.arguments": ["lsp", "--unknown"] }, /couldn't create connection/],
]) {
  check(`reports one error when ${name}`, async () => {
    const editor = load({ settings });
    await editor.activate();
    await sleep(1000);
    await editor.deactivate();
    assert.equal(editor.servers.length, 1);
    assert.equal(editor.errors.length, 1, editor.errors.join("\n"));
    assert.match(editor.errors[0], message);
  });
}

check("restarts a server that crashes", async ({ signal }) => {
  const editor = load();
  await editor.activate();
  await assertAnswers(editor);
  editor.providers = {};
  editor.servers[0].child.kill("SIGKILL");
  while (!Object.keys(BASELINE).every((feature) => feature in editor.providers)) {
    await sleep(20, undefined, { signal });
  }
  await assertAnswers(editor);
  await assertStops(editor);
  assert.equal(editor.servers.length, 2);
});

check("waits for workspace trust", async () => {
  const editor = load({ trusted: false });
  await editor.activate();
  assert.deepEqual(editor.servers, []);
  await editor.trust.fire();
  await assertAnswers(editor);
  await assertStops(editor);
});
