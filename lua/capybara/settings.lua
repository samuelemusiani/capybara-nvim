-- Settings for vim

-- Numbers and relative numbers for lines
vim.opt.nu = true
vim.opt.relativenumber = true

-- Tabs
vim.opt.tabstop = 2
vim.opt.softtabstop = 2
vim.opt.shiftwidth = 2
vim.opt.expandtab = true

vim.opt.smartindent = true

-- Make the top and bottom borders to be 8 lines
vim.opt.scrolloff = 8

vim.opt.updatetime = 50

-- 80 char limit
vim.opt.colorcolumn = "80"

vim.opt.mouse = ""

vim.opt.spelllang = "en_us"

vim.opt.shortmess:append("I")

vim.wo.wrap = false

-- Remove comments when pressing 'o' if on a commented line
vim.cmd("autocmd BufEnter * set formatoptions-=o")
vim.cmd("autocmd BufEnter * setlocal formatoptions-=o")

-- Disable Copilot by default
vim.cmd(":Copilot disable")
