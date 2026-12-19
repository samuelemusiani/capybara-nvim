-- Folds in diff windows (diffview), GitHub-like:
-- - the fold text names the scope (function, class, section, ...) of the next
--   hunk, like the "@@ ... @@ def foo():" hunk headers on GitHub
-- - open_to_scope() opens a fold only from that scope's first line down;
--   pressing it again on the rest of the fold opens up to the next outer scope
--
-- foldmethod=diff cannot open part of a fold, and Neovim keeps folds of diff
-- windows in sync only with foldmethod=diff. So open_to_scope() switches the
-- diff windows to manual folds (Neovim keeps the existing ones) and changes
-- the fold in all of them; diffview's zo, zc, za, ... keymaps already repeat
-- the command in every diff window for manual folds; zM / zR go back to
-- foldmethod=diff.
--
-- diffview-plus avoids diff + foldmethod=manual because of a Neovim redraw
-- freeze reported on 0.10 (sindrets/diffview.nvim#552); its reproduction did
-- not freeze on 0.13.
local M = {}

-- A tree-sitter node is a scope if one of the "_"-separated words of its type
-- is in SCOPE and none is in NOT_SCOPE, e.g. function_definition, method_item,
-- class_declaration are scopes, function_call, class_body are not.
local SCOPE = {}
for _, w in ipairs({
	"function", "func", "method", "constructor", "lambda", "arrow", "closure",
	"class", "struct", "impl", "trait", "interface", "enum", "module", "mod",
	"namespace", "chapter", "section", "subsection", "subsubsection",
}) do
	SCOPE[w] = true
end
local NOT_SCOPE = {}
for _, w in ipairs({
	"call", "invocation", "body", "type", "parameters", "arguments", "declarator",
}) do
	NOT_SCOPE[w] = true
end

local function is_scope(node_type)
	local found = false
	for w in node_type:gmatch("[^_]+") do
		if NOT_SCOPE[w] then
			return false
		end
		found = found or SCOPE[w] == true
	end
	return found
end

-- First lines of the scopes around the first non-blank line after a fold that
-- ends at fold_end, innermost first. Works on the current buffer.
local function next_hunk_scopes(fold_end)
	local lnum = vim.fn.nextnonblank(fold_end + 1)
	if lnum == 0 then
		return {}
	end
	local buf = vim.api.nvim_get_current_buf()
	local ok, parser = pcall(vim.treesitter.get_parser, buf, nil, { error = false })
	if not ok or not parser then
		return {}
	end
	parser:parse({ lnum - 1, lnum })

	local col = #vim.fn.getline(lnum):match("^%s*")
	local scopes, seen = {}, {}
	-- Injected languages first (e.g. <script> in .vue), then the host language
	for _, ignore_injections in ipairs({ false, true }) do
		local node = vim.treesitter.get_node({
			bufnr = buf,
			pos = { lnum - 1, col },
			ignore_injections = ignore_injections,
		})
		-- node:parent() == nil is the root (e.g. Python's "module"): skip it
		while node and node:parent() do
			local first = node:start() + 1
			if is_scope(node:type()) and not seen[first] then
				seen[first] = true
				table.insert(scopes, first)
			end
			node = node:parent()
		end
	end
	return scopes
end

function M.foldtext()
	local fold_start, fold_end = vim.v.foldstart, vim.v.foldend
	local text = ("··· %d lines ···"):format(fold_end - fold_start + 1)
	local ok, scopes = pcall(next_hunk_scopes, fold_end)
	if ok and scopes[1] then
		text = text .. " " .. vim.trim(vim.fn.getline(scopes[1]))
	end
	return text
end

-- Diff windows of the current tabpage
local function diff_wins()
	return vim.tbl_filter(function(win)
		return vim.wo[win].diff
	end, vim.api.nvim_tabpage_list_wins(0))
end

-- Line ranges of the folds in win (diff folds are never nested)
local function fold_ranges(win)
	return vim.api.nvim_win_call(win, function()
		local ranges, lnum, last = {}, 1, vim.fn.line("$")
		while lnum <= last do
			if vim.fn.foldlevel(lnum) > 0 then
				local first = lnum
				while lnum <= last and vim.fn.foldlevel(lnum) > 0 do
					lnum = lnum + 1
				end
				table.insert(ranges, { first, lnum - 1 })
			else
				lnum = lnum + 1
			end
		end
		return ranges
	end)
end

-- Switch to manual folds, remembering the diff folds: they are the unchanged
-- regions, the same in every diff window, so they map lines between windows.
local function to_manual(wins)
	for _, win in ipairs(wins) do
		if vim.wo[win].foldmethod == "diff" then
			vim.w[win].diff_folds = fold_ranges(win)
			vim.wo[win][0].foldmethod = "manual"
		end
	end
end

local function to_diff(wins)
	for _, win in ipairs(wins) do
		if vim.w[win].diff_folds then
			vim.w[win].diff_folds = nil
			vim.wo[win][0].foldmethod = "diff"
		end
	end
end

-- The line in win `to` that corresponds to the unchanged line lnum in `from`
local function map_line(lnum, from, to)
	local src, dst = vim.w[from].diff_folds, vim.w[to].diff_folds
	if not src or not dst or #src ~= #dst then
		return nil
	end
	for i, range in ipairs(src) do
		if lnum >= range[1] and lnum <= range[2] then
			return dst[i][1] + lnum - range[1]
		end
	end
end

-- A fold command run like diffview's own fold keymaps do (they handle zo, zc,
-- za, ... on manual folds): with manual folds in every diff window, whose
-- cursors cursorbind keeps on matching lines. zM / zR go back to diff folds.
function M.fold_cmd(cmd)
	if cmd == "zM" or cmd == "zR" then
		to_diff(diff_wins())
	end
	local cur = vim.api.nvim_get_current_win()
	local wins = vim.wo[cur].foldmethod == "manual" and diff_wins() or { cur }
	for _, win in ipairs(wins) do
		local ok, err = pcall(vim.api.nvim_win_call, win, function()
			vim.cmd.normal({ cmd, bang = true })
		end)
		if not ok and win == cur then
			vim.notify(err:match("E%d+:.*") or err, vim.log.levels.ERROR)
		end
	end
end

-- Open the closed fold under the cursor from the first line of the innermost
-- scope (of the next hunk) that starts inside it; open all of it if none does.
function M.open_to_scope()
	local cur = vim.api.nvim_get_current_win()
	local fold_start = vim.fn.foldclosed(".")
	if fold_start == -1 or not vim.wo[cur].diff then
		return M.fold_cmd("zo")
	end
	local fold_end = vim.fn.foldclosedend(".")
	local target
	for _, lnum in ipairs(next_hunk_scopes(fold_end)) do
		if lnum > fold_start and lnum <= fold_end then
			target = lnum
			break
		end
	end
	if not target then
		return M.fold_cmd("zo")
	end

	local wins = diff_wins()
	for _, win in ipairs(wins) do
		if vim.wo[win].foldmethod ~= "diff" and not vim.w[win].diff_folds then
			return M.fold_cmd("zo") -- manual folds that are not ours
		end
	end
	to_manual(wins)
	-- Map everything first: change all windows or none, so they stay aligned
	local ranges = {}
	for _, win in ipairs(wins) do
		local first, last = fold_start, target - 1
		if win ~= cur then
			first, last = map_line(fold_start, cur, win), map_line(target - 1, cur, win)
		end
		if not first or not last then
			return M.fold_cmd("zo")
		end
		ranges[win] = { first, last }
	end
	for win, range in pairs(ranges) do
		vim.api.nvim_win_call(win, function()
			local view = vim.fn.winsaveview()
			vim.api.nvim_win_set_cursor(0, { range[1], 0 })
			vim.cmd("normal! zd")
			vim.cmd(("%d,%dfold"):format(range[1], range[2]))
			vim.fn.winrestview(view)
		end)
	end
	vim.api.nvim_win_set_cursor(cur, { target, 0 })
end

-- diffview hook diff_buf_win_enter: a new file shows up in a diff window
function M.on_win_enter(winid)
	vim.wo[winid][0].foldtext = "v:lua.require'capybara.diff_fold'.foldtext()"
	if vim.wo[winid].diff then
		to_diff({ winid })
	else
		vim.w[winid].diff_folds = nil
	end
end

-- diffview keymaps.view
M.keymaps = {
	{ "n", "zf", M.open_to_scope, { desc = "Open fold from the function in its text" } },
	{ "n", "zM", function() M.fold_cmd("zM") end, { desc = "Close all folds (back to diff folds)" } },
	{ "n", "zR", function() M.fold_cmd("zR") end, { desc = "Open all folds (back to diff folds)" } },
}

return M
