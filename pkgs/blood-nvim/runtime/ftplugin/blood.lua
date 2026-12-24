if vim.b.did_ftplugin then
  return
end
vim.b.did_ftplugin = true

vim.bo.commentstring = "// %s"
vim.bo.shiftwidth = 4
vim.bo.tabstop = 4
vim.bo.expandtab = true
pcall(vim.treesitter.start)

vim.b.undo_ftplugin = "setlocal commentstring< shiftwidth< tabstop< expandtab<"
  .. " | lua pcall(vim.treesitter.stop)"
