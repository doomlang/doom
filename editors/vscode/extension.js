// Starts `doom lsp` for DOOM files.
const { workspace } = require("vscode");
const { LanguageClient } = require("vscode-languageclient/node");

let client;

exports.activate = () => {
  const command = workspace.getConfiguration("doom").get("path");
  client = new LanguageClient(
    "doom",
    "DOOM",
    { command, args: ["lsp"] },
    { documentSelector: [{ scheme: "file", language: "doom" }] },
  );
  return client.start();
};

exports.deactivate = () => client?.stop();
