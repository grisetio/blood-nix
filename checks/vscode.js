"use strict";

const assert = require("node:assert/strict");
const childProcess = require("node:child_process");
const fs = require("node:fs");
const Module = require("node:module");
const path = require("node:path");
const test = require("node:test");
const { setTimeout: sleep } = require("node:timers/promises");
const { fileURLToPath, pathToFileURL } = require("node:url");

const [extension, project, recorder] = process.argv.slice(2).map((argument) => path.resolve(argument));
const manifest = JSON.parse(fs.readFileSync(path.join(extension, "package.json"), "utf8"));
const main = path.join(extension, manifest.main);
const properties = manifest.contributes.configuration.properties;
const minimumVersion = manifest.engines.vscode.replace("^", "");
const FEATURES = ["Definition", "DocumentSymbol", "FoldingRange", "Hover", "WorkspaceSymbol"];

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

const EXTENDED_CLASSES = [
  "CallHierarchyItem",
  "CancellationError",
  "CodeAction",
  "CodeLens",
  "CompletionItem",
  "Diagnostic",
  "DocumentLink",
  "InlayHint",
  "Position",
  "Range",
  "SymbolInformation",
  "TypeHierarchyItem",
];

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

function messages(stream) {
  const received = [];
  let buffer = Buffer.alloc(0);
  stream.on("data", (chunk) => {
    buffer = Buffer.concat([buffer, chunk]);
    for (let body = buffer.indexOf("\r\n\r\n") + 4; body >= 4; body = buffer.indexOf("\r\n\r\n") + 4) {
      const end = body + Number(/Content-Length: (\d+)/i.exec(buffer.subarray(0, body))[1]);
      if (buffer.length < end) {
        return;
      }
      received.push(JSON.parse(buffer.subarray(body, end)));
      buffer = buffer.subarray(end);
    }
  });
  return received;
}

function load({ settings = {}, trusted = true } = {}) {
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
  for (const feature of FEATURES) {
    languages[`register${feature}Provider`] = (...registration) => {
      editor.providers[feature] = registration.find((value) => !Array.isArray(value));
      return disposable();
    };
  }

  const notify = async () => undefined;
  const vscode = {
    ...Object.fromEntries(EXTENDED_CLASSES.map((name) => [name, class {}])),
    CancellationTokenSource,
    DocumentSymbol,
    EventEmitter,
    Uri,
    CodeActionKind: {},
    LogLevel: { Trace: 1, Info: 3 },
    version: minimumVersion,
    env: { appName: "check", language: "en" },
    languages,
    commands: { registerCommand: disposable },
    window: {
      activeTextEditor: undefined,
      visibleTextEditors: [],
      tabGroups: { all: [], onDidChangeTabs: event },
      onDidChangeActiveTextEditor: event,
      onDidChangeVisibleTextEditors: event,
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
      getConfiguration: (section) => ({
        get(key, fallback) {
          const name = `${section}.${key}`;
          return settings[name] ?? properties[name]?.default ?? fallback;
        },
      }),
    },
  };
  for (const name of [
    "onDidChangeConfiguration",
    "onDidChangeTextDocument",
    "onDidChangeWorkspaceFolders",
    "onDidCloseTextDocument",
    "onDidOpenTextDocument",
    "onDidSaveTextDocument",
    "onWillSaveTextDocument",
  ]) {
    vscode.workspace[name] = event;
  }

  const spawn = (command, args, options) => {
    assert(!editor.closed, "started a server after its test ended");
    const child = childProcess.spawn(command, args, options);
    const exited = new Promise((resolve) => child.once("exit", resolve));
    editor.servers.push({ command, args, child, exited, received: messages(child.stdout) });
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

async function assertAnswers(editor) {
  assert.deepEqual(Object.keys(editor.providers).sort(), FEATURES);
  const token = new CancellationTokenSource().token;
  const symbols = await editor.providers.DocumentSymbol.provideDocumentSymbols(editor.document, token);
  assert.deepEqual(
    symbols.map((symbol) => symbol.name),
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
  while (Object.keys(editor.providers).length < FEATURES.length) {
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

