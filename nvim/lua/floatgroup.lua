-- Groups of floating terminals: any number of sessions sharing one floating
-- slot, kept in creation order and numbered by position. Deleting a session
-- shifts every later one down, so numbers never have gaps.
-- The groups themselves (Terminal, Claude) are set up in configs/toggleterm.lua.

local M = {}

local Terminal = require("toggleterm.terminal").Terminal

local Group = {}
Group.__index = Group

---@class FloatGroupSpec
---@field label string shown in the border as "<label> <n>" or "<label> <n>: <name>"
---@field create fun(group: table, name: string?): table toggleterm options for a new session
---@field get_name (fun(term: table): string?)? current name of a session, if it has one

---@param spec FloatGroupSpec
function M.new(spec)
	return setmetatable({ spec = spec, sessions = {}, current = nil }, Group)
end

function Group:index(term)
	for i, session in ipairs(self.sessions) do
		if session == term then return i end
	end
end

-- Bring border titles in line with each session's current number and name.
function Group:refresh_titles()
	for i, term in ipairs(self.sessions) do
		local name = self.spec.get_name and self.spec.get_name(term)
		local title = self.spec.label .. " " .. i .. (name and (": " .. name) or "")
		if title ~= term.display_name then
			term.display_name = title
			if term:is_open() then
				vim.api.nvim_win_set_config(term.window, { title = title, title_pos = "left" })
			end
		end
	end
end

function Group:hide()
	if self.current and self.current:is_open() then self.current:close() end
end

-- Show a session in the floating slot, replacing whichever one is visible.
function Group:show(term)
	if self.current ~= term then self:hide() end
	self.current = term
	if not term:is_open() then term:open() end
	if require("splitterm").autofocus_enabled() then
		term:set_mode("i")
	end
end

function Group:cycle(delta)
	local index = self:index(self.current)
	if index and #self.sessions > 1 then
		self:show(self.sessions[(index - 1 + delta) % #self.sessions + 1])
	end
end

-- Drop a session from the list. If it was current, its neighbour takes over, so
-- the next toggle resumes that one.
function Group:forget(term)
	local index = self:index(term)
	if not index then return end
	table.remove(self.sessions, index)
	if self.current == term then
		self.current = self.sessions[math.min(index, #self.sessions)]
	end
	self:refresh_titles()
end

function Group:delete(term)
	self:forget(term)
	-- shutdown() already closes the float; without this toggleterm closes it
	-- again once the job exits, which would kick a since-opened float out of
	-- terminal mode.
	term.close_on_exit = false
	term:shutdown()
end

-- Start a new session at the end of the list and show it.
function Group:add(name)
	local opts = self.spec.create(self, name)
	local on_open = opts.on_open
	opts.direction = "float"
	opts.close_on_exit = true
	opts.on_open = function(term)
		local function map(lhs, rhs, desc)
			vim.keymap.set({ "n", "t" }, lhs, rhs, {
				noremap = true, silent = true, buffer = term.bufnr, desc = desc .. " " .. self.spec.label .. " session",
			})
		end
		map("<A-n>", function() self:cycle(1) end, "next")
		map("<A-p>", function() self:cycle(-1) end, "previous")
		map("<A-x>", function() self:delete(term) end, "delete")
		if on_open then on_open(term) end
	end
	opts.on_exit = function(term) self:forget(term) end
	if self.spec.get_name then
		-- name changes arrive as terminal output, so check for one on each chunk
		opts.on_stdout = function() self:refresh_titles() end
	end

	local term = Terminal:new(opts)
	table.insert(self.sessions, term)
	self:refresh_titles()
	self:show(term)
end

-- Hide the current session if visible, else show it (starting one if needed).
function Group:toggle()
	if not self.current then
		self:add()
	elseif self.current:is_open() then
		self:hide()
	else
		self:show(self.current)
	end
end

return M
