local timeout = 60000

local function check_buffer(buffer)
  assert(vim.v.errmsg == "", vim.v.errmsg)
  local expected = { filetype = "blood", commentstring = "// %s", shiftwidth = 4, expandtab = true }
  for option, value in pairs(expected) do
    local actual = vim.bo[buffer][option]
    assert(actual == value, ("%s is %s"):format(option, vim.inspect(actual)))
  end
  assert(vim.bo[buffer].indentexpr ~= "", "indentation is off")
end

local function check_tree_sitter(buffer)
  assert(vim.treesitter.highlighter.active[buffer], "Tree-sitter highlighting is off")
  local root = vim.treesitter.get_parser(buffer, "blood"):parse()[1]:root()
  assert(root:named_child_count() > 0, "the syntax tree is empty")
  assert(not root:has_error(), root:sexpr())

  for _, name in ipairs({ "highlights", "folds" }) do
    local path = assert(vim.api.nvim_get_runtime_file(("queries/blood/%s.scm"):format(name), false)[1], name)
    local query = vim.treesitter.query.parse("blood", table.concat(vim.fn.readfile(path), "\n"))
    assert(query:iter_captures(root, buffer)(), name .. ".scm captured nothing")
  end
end

local function check_filetype_change(buffer)
  vim.bo[buffer].filetype = "text"
  assert(not vim.treesitter.highlighter.active[buffer], "Tree-sitter highlighting is still on")
  assert(vim.bo[buffer].indentexpr == "", vim.bo[buffer].indentexpr)
end

local function check_language_server(buffer)
  local client
  vim.wait(timeout, function()
    client = vim.lsp.get_clients({ bufnr = buffer, name = "blood" })[1]
    return client ~= nil
  end, 20)
  assert(client, "blood lsp did not attach")
  local project = vim.fs.dirname(vim.api.nvim_buf_get_name(buffer))
  assert(vim.uv.fs_realpath(client.root_dir) == vim.uv.fs_realpath(project), client.root_dir)
  assert(client.server_capabilities.hoverProvider, "blood lsp has no hover support")

  local document = { textDocument = vim.lsp.util.make_text_document_params(buffer) }
  local response, failure = client:request_sync("textDocument/documentSymbol", document, timeout, buffer)
  assert(response and response.result, failure or vim.inspect(response))
  local names = vim.tbl_map(function(symbol)
    return symbol.name
  end, response.result)
  assert(vim.deep_equal(names, { "greeting", "main" }), vim.inspect(names))

  client:stop()
  assert(vim.wait(timeout, function()
    return client:is_stopped()
  end, 20), "blood lsp did not stop")
end

local function check_no_language_server()
  assert(not vim.lsp.is_enabled("blood"), "blood lsp is enabled")
  assert(#vim.lsp.get_clients() == 0, "a language server is running")
end

local passed, failure = xpcall(function()
  local buffer = vim.api.nvim_get_current_buf()
  check_buffer(buffer)
  check_tree_sitter(buffer)
  if vim.g.expect_blood_lsp then
    check_language_server(buffer)
  else
    check_no_language_server()
  end
  check_filetype_change(buffer)
end, debug.traceback)

if not passed then
  io.stderr:write(failure, "\n")
  vim.cmd("cquit 1")
end
vim.cmd("qall!")
