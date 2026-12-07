-- Floating-window UI over vim.pack: `:PackStatus` for a read-only overview,
-- `:PackUpdate` to mark and apply updates per plugin, `:PackUpdateAll` for the lot.
-- It reads vim.pack.get(), so it needs nothing from the specs in this directory.
-- setup() is only needed to opt into startup update checks, which stay off.
vim.pack.add({
  { src = "https://github.com/jtprogru/pack-ui.nvim" },
})
