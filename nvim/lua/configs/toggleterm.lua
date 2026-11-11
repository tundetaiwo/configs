local Terminal = require('toggleterm.terminal').Terminal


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


-- Float Window --
-- Three persistent plain terminal sessions sharing one floating slot, mirroring
-- the Claude sessions below. <A-i> toggles the current session; <A-n>/<A-p>
-- (buffer-local, so they only act inside a terminal float) cycle to the
-- next/previous session, swapping the visible float.
local NUM_TERM = 3
local term_current = 1
local term_sessions = {}

local function term_cycle(delta)
	local from = term_sessions[term_current]
	term_current = ((term_current - 1 + delta) % NUM_TERM) + 1
	local to = term_sessions[term_current]
	if from and from ~= to and from:is_open() then
		from:close()
	end
	to:open()
	if require("splitterm").autofocus_enabled() then
		to:set_mode("i")
	end
end

for i = 1, NUM_TERM do
	term_sessions[i] = Terminal:new({
		display_name = "Terminal " .. i,
		direction = "float",
		float_opts = {
			border = "double",
			size = 40,
		},
		close_on_exit = true,
		on_open = function(term)
			vim.keymap.set({ "n", "t" }, "<A-n>", function() term_cycle(1) end,
				{ noremap = true, silent = true, buffer = term.bufnr })
			vim.keymap.set({ "n", "t" }, "<A-p>", function() term_cycle(-1) end,
				{ noremap = true, silent = true, buffer = term.bufnr })
		end,
	})
end

local function term_job_alive(term)
	return term.job_id and vim.fn.jobwait({ term.job_id }, 0)[1] == -1
end

-- <A-x> (mappings.lua) force-kills whichever session is visible, which leaves
-- term_current pointing at a dead slot. If the current slot is still alive,
-- this is a normal toggle (close if visible, resume if hidden). If it died
-- (e.g. via <A-x>), go to the lowest-numbered slot that still has a job alive
-- in the background (1, then 2, then 3); if none are alive, open a fresh
-- Terminal 1.
local function term_toggle()
	local current = term_sessions[term_current]

	-- job_id == nil means this slot has never been spawned yet (first-ever
	-- toggle, or a slot no one has visited) -- just open it, don't hunt for others.
	if current.job_id == nil or term_job_alive(current) then
		if current:is_open() then
			current:close()
		else
			current:open()
			if require("splitterm").autofocus_enabled() then
				current:set_mode("i")
			end
		end
		return
	end

	for i = 1, NUM_TERM do
		local term = term_sessions[i]
		if term_job_alive(term) then
			term_current = i
			term:open()
			if require("splitterm").autofocus_enabled() then
				term:set_mode("i")
			end
			return
		end
	end

	term_current = 1
	term_sessions[1]:open()
	if require("splitterm").autofocus_enabled() then
		term_sessions[1]:set_mode("i")
	end
end

vim.keymap.set({ "n", "t" }, "<A-i>", term_toggle, { noremap = true, silent = true })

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
-- Three persistent Claude sessions sharing one floating slot. <A-c> toggles the
-- current session; <A-n>/<A-p> (buffer-local, so they only act inside a Claude
-- float) cycle to the next/previous session, swapping the visible float.
local NUM_CLAUDE = 3
local claude_current = 1
local claude_sessions = {}
-- per-session border colours so each Claude float is distinguishable at a glance
local claude_border_colors = { "#f38ba8", "#a6e3a1", "#89b4fa" }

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

local function claude_cycle(delta)
	local from = claude_sessions[claude_current]
	claude_current = ((claude_current - 1 + delta) % NUM_CLAUDE) + 1
	local to = claude_sessions[claude_current]
	if from and from ~= to and from:is_open() then
		from:close()
	end
	to:open()
	if require("splitterm").autofocus_enabled() then
		to:set_mode("i")
	end
end

for i = 1, NUM_CLAUDE do
	claude_sessions[i] = Terminal:new({
		display_name = "Claude " .. i,
		cmd = "claude",
		dir = "git_dir",
		direction = "float",
		close_on_exit = true,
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
			FloatBorder = { guifg = claude_border_colors[i] },
		},
		on_open = function(term)
			vim.keymap.set({ "n", "t" }, "<A-n>", function() claude_cycle(1) end,
				{ noremap = true, silent = true, buffer = term.bufnr })
			vim.keymap.set({ "n", "t" }, "<A-p>", function() claude_cycle(-1) end,
				{ noremap = true, silent = true, buffer = term.bufnr })
			claude_scroll_maps(term)
		end,
	})
end

local function claude_job_alive(term)
	return term.job_id and vim.fn.jobwait({ term.job_id }, 0)[1] == -1
end

-- <A-x> (mappings.lua) force-kills whichever session is visible, which leaves
-- claude_current pointing at a dead slot. If the current slot is still alive,
-- this is a normal toggle (close if visible, resume if hidden). If it died
-- (e.g. via <A-x>), go to the lowest-numbered slot that still has a job alive
-- in the background (1, then 2, then 3); if none are alive, open a fresh
-- Claude 1.
local function claude_toggle()
	local current = claude_sessions[claude_current]

	-- job_id == nil means this slot has never been spawned yet (first-ever
	-- toggle, or a slot no one has visited) -- just open it, don't hunt for others.
	if current.job_id == nil or claude_job_alive(current) then
		if current:is_open() then
			current:close()
		else
			current:open()
			if require("splitterm").autofocus_enabled() then
				current:set_mode("i")
			end
		end
		return
	end

	for i = 1, NUM_CLAUDE do
		local term = claude_sessions[i]
		if claude_job_alive(term) then
			claude_current = i
			term:open()
			if require("splitterm").autofocus_enabled() then
				term:set_mode("i")
			end
			return
		end
	end

	claude_current = 1
	claude_sessions[1]:open()
	if require("splitterm").autofocus_enabled() then
		claude_sessions[1]:set_mode("i")
	end
end

vim.keymap.set({ "n", "t" }, "<A-c>", claude_toggle, { noremap = true, silent = true })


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
