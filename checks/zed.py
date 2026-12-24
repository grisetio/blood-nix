import json
from pathlib import Path
import sys
import tomllib

from wasmtime import Store
from wasmtime.component import Component, Linker, ResourceHost, ResourceType, Variant

manifest = tomllib.loads(Path("extension.toml").read_text())
assert manifest["id"] == "blood" and manifest["version"] == sys.argv[1]
assert "blood" in manifest["grammars"]
assert manifest["language_servers"]["blood"]["languages"] == ["Blood"]
language = tomllib.loads(Path("languages/blood/config.toml").read_text())
assert language["name"] == "Blood" and language["grammar"] == "blood"
assert "blood" in language["path_suffixes"]

executable = "/project with spaces/bin/blood"
settings = {"nested": {"values": [True, 42, "blood"]}}


def worktree_id(context, worktree):
    return worktree.to_host(context).rep


def which(context, worktree, name):
    assert name == "blood", name
    return executable if worktree_id(context, worktree) == 1 else None


def get_settings(context, location, category, key):
    assert (category, key) == ("lsp", "blood"), (category, key)
    configuration = {"settings": settings} if getattr(location, "worktree-id") == 1 else {}
    return Variant("ok", json.dumps(configuration))


store = Store()
extension = Component.from_file(store.engine, "extension.wasm")
linker = Linker(store.engine)
with linker.root() as root:
    root.add_resource("worktree", ResourceType.host(1), lambda *_: None)
    root.add_func("[method]worktree.id", worktree_id)
    root.add_func("[method]worktree.which", which)
    root.add_func("get-settings", get_settings)
linker.define_unknown_imports_as_traps(extension)
instance = linker.instantiate(store, extension)


def call(name, *args):
    function = instance.get_func(store, name)
    result = function(store, *args)
    function.post_return(store)
    return result


call("init-extension")
project = ResourceHost.own(1, 1).to_any(store)
command = call("language-server-command", "blood", project)
assert not isinstance(command, str), command
assert command.command == executable and command.args == ["lsp"] and not command.env, vars(command)
configuration = call("language-server-workspace-configuration", "blood", project)
assert configuration.tag == "ok" and configuration.payload is not None, configuration
assert json.loads(configuration.payload) == settings, configuration
project.drop(store)

empty = ResourceHost.own(2, 1).to_any(store)
error = call("language-server-command", "blood", empty)
assert isinstance(error, str) and "blood" in error and "PATH" in error, error
configuration = call("language-server-workspace-configuration", "blood", empty)
assert configuration.tag == "ok" and configuration.payload is None, configuration
empty.drop(store)
