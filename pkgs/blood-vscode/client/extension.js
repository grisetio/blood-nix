"use strict";

const vscode = require("vscode");
const { CloseAction, ErrorAction, LanguageClient } = require("vscode-languageclient/node");

const START_HINT = "Check blood.lsp.path and blood.lsp.arguments, or start the editor from a shell that has blood on its PATH.";

let client;

function readServer(settings) {
  const command = settings.get("path", "");
  if (typeof command !== "string") {
    return { error: "blood.lsp.path must be a string." };
  }
  const args = settings.get("arguments", ["lsp"]);
  if (!Array.isArray(args) || !args.every((value) => typeof value === "string")) {
    return { error: "blood.lsp.arguments must be an array of strings." };
  }
  const env = settings.get("env", {});
  if (typeof env !== "object" || env === null || Array.isArray(env) || !Object.values(env).every((value) => typeof value === "string")) {
    return { error: "blood.lsp.env must be an object of string values." };
  }
  return {
    server: {
      command: command || "blood",
      args,
      options: { env: { ...process.env, ...env } },
    },
  };
}

async function start() {
  const settings = vscode.workspace.getConfiguration("blood.lsp");
  if (!settings.get("enable")) {
    return;
  }
  const { server, error } = readServer(settings);
  if (error) {
    vscode.window.showErrorMessage(error);
    return;
  }
  client = new LanguageClient("blood", "Blood Language Server", server, {
    documentSelector: [
      { scheme: "file", language: "blood" },
      { scheme: "untitled", language: "blood" },
    ],
    initializationFailedHandler: () => false,
    errorHandler: {
      error: (...details) => (client.isRunning() ? crashHandler.error(...details) : { action: ErrorAction.Continue, handled: true }),
      closed: () => (client.isRunning() ? crashHandler.closed() : { action: CloseAction.DoNotRestart, handled: true }),
    },
  });
  const crashHandler = client.createDefaultErrorHandler();
  try {
    await client.start();
  } catch {
    client.error(START_HINT, undefined, false);
  }
}

async function activate(context) {
  if (vscode.workspace.isTrusted) {
    await start();
  } else {
    context.subscriptions.push(vscode.workspace.onDidGrantWorkspaceTrust(start));
  }
}

async function deactivate() {
  if (client?.isRunning()) {
    await client.dispose();
  }
}

module.exports = { activate, deactivate };
