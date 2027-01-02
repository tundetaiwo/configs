local Terminal = require('toggleterm.terminal').Terminal
local floatgroup = require('floatgroup')


require('toggleterm').setup({})


-- Split terminals (<A-v>/<A-h>/<A-p>/<A-o>) live in lua/splitterm.lua;
-- toggleterm only handles the floating terminals and lazygit.
local function _window_toggle(window)
	window:toggle()
	-- change to insert mode when toggling
	if window:is_open() then
		if require("splitterm").autofocus_enabled() then
			window:set_mode("i")
		end
	end
end


-- Float Windows --
-- Two groups of floating sessions, plain terminals and Claude, each with any
-- number of sessions (list handling, numbering and the picker live in
-- lua/floatgroup.lua):
--   <A-i> / <A-c>  toggle the current terminal / Claude session (starts one if
--                  there are none; for Claude that asks for a name, as <A-C> does)
--   <A-I> / <A-C>  create a new terminal / Claude session
--   <A-s>          pick from all sessions of both groups
-- and buffer-local to these floats:
--   <A-n> / <A-p>  next / previous session in the group
--   <A-x>          delete this session and show the previous one (or the next
--                  if it was the first); later ones shift down a number
--   <A-X>          delete this session and hide the float
vim.keymap.set({ "n", "t" }, "<A-s>", floatgroup.pick,
	{ noremap = true, silent = true, desc = "pick a floating terminal/Claude session" })

-- Terminals --
local terminals = floatgroup.new({
	label = "Terminal",
	create = function()
		return {
			float_opts = {
				border = "double",
				size = 40,
			},
		}
	end,
})

vim.keymap.set({ "n", "t" }, "<A-i>", function() terminals:toggle() end,
	{ noremap = true, silent = true, desc = "toggle current floating terminal" })
vim.keymap.set({ "n", "t" }, "<A-I>", function() terminals:add() end,
	{ noremap = true, silent = true, desc = "new floating terminal" })

-- Lazy Git --
local lazygit = Terminal:new({
	display_name = "Lazy Git",
	cmd = "lazygit",
	dir = "git_dir",
	direction = "float",
	float_opts = {
		border = "double",
		title_pos = "center"
	},
})

vim.keymap.set("n", "<A-g>", function() _window_toggle(lazygit) end, { noremap = true, silent = true })
vim.keymap.set("t", "<A-g>", function() _window_toggle(lazygit) end, { noremap = true, silent = true })


-- Claude --
-- New sessions prompt for a name (blank = let Claude name it from the
-- conversation; "res" or "resume" = open Claude's picker of recent sessions in
-- this repo and resume one instead). The name is shown in the border as
-- "Claude 2: fix lsp". It is Claude's own session name, read from the terminal
-- title it sets, so `/rename foo` inside Claude renames the float too, and
-- `claude --resume foo` finds the session again later.

-- per-session border colours so each Claude float is distinguishable at a glance
local claude_border_colors = { "#f38ba8", "#a6e3a1", "#89b4fa", "#f9e2af", "#cba6f7", "#94e2d5" }
-- toggleterm caches border highlights per terminal id, so ids are never reused
-- (a new session would otherwise inherit a deleted one's colour). The offset
-- keeps them clear of the ids toggleterm hands out itself.
local claude_next_id = 1001

-- Claude runs with "tui": "fullscreen" (alternate screen), so the terminal
-- buffer has no scrollback and nvim's own <C-u>/<C-d> have nothing to scroll.
-- Instead send PageUp/PageDown escape codes straight to the job so Claude
-- scrolls its own transcript. chansend works from terminal-normal mode too,
-- so <A-d> then <C-u>/<C-d> still scrolls (overrides the global "t" <C-u>).
local function claude_scroll_maps(term)
	local keys = { ["<C-u>"] = "\27[5~", ["<C-d>"] = "\27[6~" }
	for lhs, seq in pairs(keys) do
		vim.keymap.set({ "n", "t" }, lhs, function()
			if term.job_id then vim.fn.chansend(term.job_id, seq) end
		end, { noremap = true, silent = true, buffer = term.bufnr, desc = "scroll Claude transcript" })
	end

	-- <C-j>/<C-k>: finer scrolling. Claude has no line-scroll key, so send SGR
	-- mouse-wheel events (button 65 = down, 64 = up) at the float's centre,
	-- same as a trackpad scroll. Buffer-local, so this only shadows the global
	-- <C-j>/<C-k> wincmd maps (mappings.lua) inside Claude floats, where
	-- moving to the window below/above just drops focus out of the float.
	local wheel = { ["<C-j>"] = 65, ["<C-k>"] = 64 }
	for lhs, button in pairs(wheel) do
		vim.keymap.set({ "n", "t" }, lhs, function()
			if not term.job_id then return end
			local win = term.window
			local row, col = 1, 1
			if win and vim.api.nvim_win_is_valid(win) then
				row = math.floor(vim.api.nvim_win_get_height(win) / 2) + 1
				col = math.floor(vim.api.nvim_win_get_width(win) / 2) + 1
			end
			vim.fn.chansend(term.job_id, string.format("\27[<%d;%d;%dM", button, col, row))
		end, { noremap = true, silent = true, buffer = term.bufnr, desc = "scroll Claude transcript by line" })
	end
end

-- Claude's terminal title is "<status glyph> <session name>", where the glyph is
-- a dingbat when idle and an animated braille spinner when busy. Until Claude
-- sets one, b:term_title is nvim's default "term://..." buffer name.
local function claude_name(term)
	-- no buffer yet: the session is still being created
	if not (term.bufnr and vim.api.nvim_buf_is_valid(term.bufnr)) then return term.session_name end
	local title = vim.b[term.bufnr].term_title
	if not title or vim.startswith(title, "term://") then return term.session_name end
	local glyph = vim.fn.char2nr(title)
	if glyph >= 0x2700 and glyph <= 0x28FF then
		title = vim.trim(vim.fn.strcharpart(title, 1))
	end
	-- "Claude Code" is the placeholder title of a session with no name yet
	if title == "" or title == "Claude Code" then return term.session_name end
	return title
end

-- First border colour no live session is using (repeats once they run out).
local function claude_pick_color(sessions)
	local used = {}
	for _, session in ipairs(sessions) do
		used[session.highlights.FloatBorder.guifg] = true
	end
	for _, color in ipairs(claude_border_colors) do
		if not used[color] then return color end
	end
	return claude_border_colors[#sessions % #claude_border_colors + 1]
end

-- Typed at the name prompt, these open Claude's resume picker instead.
local claude_resume_words = { res = true, resume = true }

local claude = floatgroup.new({
	label = "Claude",
	get_name = claude_name,
	create = function(group, name)
		name = name and vim.trim(name)
		if name == "" then name = nil end
		local cmd = "claude"
		if name and claude_resume_words[name:lower()] then
			cmd = "claude --resume"
			name = nil -- the resumed session brings its own
		elseif name then
			cmd = "claude " .. vim.fn.shellescape("--name=" .. name)
		end
		local id = claude_next_id
		claude_next_id = claude_next_id + 1
		return {
			id = id,
			session_name = name, -- ours, not toggleterm's: read by claude_name
			cmd = cmd,
			dir = "git_dir",
			-- Hide tmux from Claude: when it sees $TMUX it wraps its copy-on-select
			-- clipboard write in a tmux passthrough sequence, which nvim's terminal
			-- can't parse and prints over the prompt as "52;c;<base64>".
			env = { TMUX = "" },
			-- toggleterm's auto_scroll runs `G` on every output chunk, and each
			-- <C-u>/<C-d> (claude_scroll_maps) makes Claude redraw, so the
			-- terminal-normal cursor got yanked to the bottom. Fullscreen Claude
			-- has no scrollback to follow anyway.
			auto_scroll = false,
			float_opts = {
				border = "double",
				title_pos = "left",
			},
			highlights = {
				FloatBorder = { guifg = claude_pick_color(group.sessions) },
			},
			on_open = claude_scroll_maps,
		}
	end,
})

local function claude_new()
	vim.ui.input({ prompt = "New Claude session name (blank = auto, res = resume): " }, function(name)
		if name then claude:add(name) end -- nil = cancelled
	end)
end

vim.keymap.set({ "n", "t" }, "<A-c>", function()
	if claude.current then claude:toggle() else claude_new() end
end, { noremap = true, silent = true, desc = "toggle current Claude session" })
vim.keymap.set({ "n", "t" }, "<A-C>", claude_new, { noremap = true, silent = true, desc = "new named Claude session" })


vim.keymap.set("t", "<C-u>", "<C-\\><C-n><C-u>",
	{ noremap = true, silent = true, desc = "scroll up in terminal" })

vim.keymap.set("t", "<A-d>", "<C-\\><C-n>", { noremap = true, desc = "escape terminal mode" })

-- Function to echo the current terminal ID
function _G.echo_terminal_id()
	local term_id = vim.b.toggle_number
	if term_id then
		print("Terminal ID: " .. term_id)
	else
		print("Not in a ToggleTerm buffer.")
	end
end
