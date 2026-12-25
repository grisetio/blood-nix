vim.api.nvim_create_autocmd("FileType", {
  group = vim.api.nvim_create_augroup("blood_tree_sitter", {}),
  pattern = "blood",
  callback = function()
    if pcall(vim.treesitter.start) then
      vim.b.undo_ftplugin = (vim.b.undo_ftplugin or "") .. "\n call v:lua.vim.treesitter.stop()"
    end
  end,
})

if vim.g.blood_lsp ~= false and vim.lsp and vim.lsp.enable then
  vim.lsp.enable("blood")
end
