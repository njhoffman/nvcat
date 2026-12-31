-- nvcat's nvim pager: its status line and scrollbar. profile.lua's M.pager loads this file for the pager only, with
-- the display settings nvcat resolved: {statusline, scrollbar, wrap, nerd_font}.
local M = {}
local bit = require("bit")

local GLYPHS = {
  nerd = { file = "󰈙", tail = "󰞒", wrap = "󰖶", search = "󰍉", files = "󰈢", right = "", left = "",
    thin_right = "", thin_left = "" },
  plain = { file = "", tail = "tail", wrap = "wrap", search = "", files = "file", right = "", left = "", thin_right = "|", thin_left = "|" },
}
-- The scrollbar, as satellite.nvim draws it: a mark grows with the matches in its row, and the thumb is brighter until
-- SCROLLING_MS after the last scroll.
local THUMB, MARKS = "░", { "⠂", "⠅", "⠇", "⠗", "⠟", "⠿" }
local BLEND, SCROLLING_MS = 70, 300

-- The built-in styles, as segments: a segment whose tokens are all empty is left out. powerline draws the same
-- segments as full, in colored blocks.
local STYLES = {
  default = { left = { "{icon} {file}", "{files}" }, right = { "{search}", "{tail}", "{wrap}", "{line}/{lines}", "{percent}" } },
  full = {
    left = { "{icon} {file}", "{files}", "{filetype}", "{size}" },
    right = { "{search}", "{tail}", "{wrap}", "{line}:{column}/{lines}", "{percent}" },
  },
}
STYLES.powerline = STYLES.full

local display, document, index, count, win, glyphs -- document: the one shown, index of count.
local bar = { scrolling = 0 } -- scrolling: the scrolls that ended less than SCROLLING_MS ago.
local search_rows = { key = nil, rows = {} }

local function escape(text)
  return (tostring(text):gsub("%%", "%%%%"))
end

local function size(bytes)
  for _, unit in ipairs({ "B", "K", "M", "G" }) do
    if bytes < 1024 or unit == "G" then
      return unit == "B" and ("%d%s"):format(bytes, unit) or ("%.1f%s"):format(bytes, unit)
    end
    bytes = bytes / 1024
  end
end

-- Each token's text for the status line, already escaped for 'statusline'.
local TOKENS = {
  icon = function()
    if not display.nerd_font then
      return ""
    end
    if _G.MiniIcons then
      local ok, icon = pcall(MiniIcons.get, "filetype", vim.bo.filetype)
      if ok and icon then
        return escape(icon)
      end
    end
    return glyphs.file
  end,
  file = function()
    return escape(vim.fn.fnamemodify(document.name, ":~:."))
  end,
  files = function()
    return count > 1 and ("%s %d/%d"):format(glyphs.files, index, count) or ""
  end,
  filetype = function()
    return escape(vim.bo.filetype)
  end,
  size = function()
    local stat = vim.uv.fs_stat(document.path)
    return stat and size(stat.size) or ""
  end,
  line = function()
    return tostring(vim.fn.line("."))
  end,
  lines = function()
    return tostring(vim.fn.line("$"))
  end,
  column = function()
    return tostring(vim.fn.virtcol("."))
  end,
  percent = function()
    local current, total = vim.fn.line("."), vim.fn.line("$")
    if total == 1 then
      return "All"
    elseif current == 1 then
      return "Top"
    elseif current == total then
      return "Bot"
    end
    return ("%d%%%%"):format(math.floor(current / total * 100))
  end,
  search = function()
    if vim.v.hlsearch == 0 or vim.fn.getreg("/") == "" then
      return ""
    end
    local ok, count = pcall(vim.fn.searchcount, { maxcount = 9999, timeout = 50 })
    if not ok or type(count) ~= "table" or (count.total or 0) == 0 then
      return ""
    end
    local text = ("%d/%d"):format(count.current, count.total)
    return display.nerd_font and glyphs.search .. " " .. text or "[" .. text .. "]"
  end,
  tail = function()
    return nvcat.tail and glyphs.tail or ""
  end,
  wrap = function()
    return vim.wo.wrap and glyphs.wrap or ""
  end,
  ["="] = function()
    return "%="
  end,
}

-- Each token's highlight group, NvcatStatus<Name>: its color over the status line. line, lines and column share one.
local GROUPS = { icon = "Icon", file = "File", files = "Files", filetype = "Filetype", size = "Size", line = "Position", lines = "Position",
  column = "Position", percent = "Percent", search = "Search", tail = "Tail", wrap = "Wrap" }

-- The group that draws a token over a base group: the token's colors on the base's background.
local function over(token_group, base)
  return ("%sOn%s"):format(token_group, base)
end

-- A format with its tokens filled in; the rest is literal text. Also whether every token in it was empty. With a
-- base group, each token is drawn in its own color, and the text after it in the base's.
local function fill(format, base)
  local any, filled = false, false
  local text = format:gsub("({?)([^{}]*)(}?)", function(open, inner, close)
    if open == "{" and close == "}" and TOKENS[inner] then
      any = true
      local value = TOKENS[inner]()
      filled = filled or value ~= ""
      if base and value ~= "" and GROUPS[inner] then
        return ("%%#%s#%s%%#%s#"):format(over("NvcatStatus" .. GROUPS[inner], base), value, base)
      end
      return value
    end
    return escape(open .. inner .. close)
  end)
  return text, any and not filled
end

local function segments(list, base)
  local out = {}
  for _, format in ipairs(list) do
    local text, empty = fill(format, base)
    if not empty then
      out[#out + 1] = text
    end
  end
  return out
end

local function powerline(style)
  -- The indicators, in C blocks, are drawn in their own colors; A and B blocks keep theirs.
  local left, right = segments(style.left), segments(style.right)
  local colored = segments(style.right, "NvcatPowerC")
  -- Left: an A block, then B blocks; right: C blocks for the indicators, then B for the position and A for the
  -- percentage. A separator between blocks of two colors points from one into the other.
  local function block(side, i)
    if side == "left" then
      return i == 1 and "A" or "B"
    end
    return i == #right and "A" or (i == #right - 1 and "B" or "C")
  end
  local parts = {}
  for i, text in ipairs(left) do
    local this, after = block("left", i), i < #left and block("left", i + 1) or "C"
    -- Between blocks of one color, a thin separator in the block's own colors.
    parts[#parts + 1] = this == after and ("%%#NvcatPower%s# %s %s"):format(this, text, glyphs.thin_right)
      or ("%%#NvcatPower%s# %s %%#NvcatPower%sTo%s#%s"):format(this, text, this, after, glyphs.right)
  end
  parts[#parts + 1] = "%#NvcatPowerC#%="
  for i, text in ipairs(right) do
    local this, before = block("right", i), i > 1 and block("right", i - 1) or "C"
    if this ~= before then
      parts[#parts + 1] = ("%%#NvcatPower%sTo%s#%s"):format(before, this, glyphs.left)
    elseif i > 1 then
      parts[#parts + 1] = ("%%#NvcatPower%s#%s"):format(this, glyphs.thin_left)
    end
    parts[#parts + 1] = ("%%#NvcatPower%s# %s "):format(this, this == "C" and colored[i] or text)
  end
  return table.concat(parts)
end

local last_line = ""
function M.statusline()
  if vim.api.nvim_get_current_win() ~= win then
    return last_line -- The list of keys is open, and the tokens are the current window's.
  end
  local ok, line = pcall(function()
    local style = STYLES[display.statusline]
    if display.statusline == "powerline" then
      return powerline(style)
    elseif style then
      return "%#NvcatStatusLine# " .. table.concat(segments(style.left, "NvcatStatusLine"), "  ") .. "%=" ..
        table.concat(segments(style.right, "NvcatStatusLine"), "  ") .. " "
    end
    return "%#NvcatStatusLine#" .. fill(display.statusline, "NvcatStatusLine")
  end)
  last_line = ok and line or escape("nvcat: " .. tostring(line))
  return last_line
end

local function color(name, attribute)
  local hl = vim.api.nvim_get_hl(0, { name = name, link = false })
  return hl[attribute]
end

-- A highlight group of nvcat's: defined anew from the current theme, unless something else has changed it since.
local defined = {}
local function define(name, value)
  local current = vim.api.nvim_get_hl(0, { name = name })
  if next(current) == nil or (defined[name] and vim.deep_equal(current, defined[name])) then
    vim.api.nvim_set_hl(0, name, value)
    defined[name] = vim.api.nvim_get_hl(0, { name = name })
  end
end

-- Highlight groups, as defaults that a theme or pager_init can replace. Powerline's blocks take their colors from the
-- theme, and the separators between blocks are made from the blocks' own colors.
function M.colors()
  local normal_bg = color("Normal", "bg") or 0
  local defaults = {
    NvcatStatusLine = { link = "StatusLine" },
    NvcatKey = { link = "Special" },
    NvcatPowerA = { fg = normal_bg, bg = color("Directory", "fg") or color("Function", "fg") or 0x8888ff, bold = true },
    NvcatPowerB = { fg = color("Normal", "fg"), bg = color("Visual", "bg") or color("CursorLine", "bg") or 0x444444 },
    NvcatPowerC = { fg = color("StatusLine", "fg"), bg = color("StatusLine", "bg") or normal_bg },
    NvcatScrollbar = vim.fn.hlexists("SatelliteBar") == 1 and { link = "SatelliteBar" }
      or { fg = color("PmenuThumb", "bg") or color("Comment", "fg") },
    NvcatScrollbarScrolling = { bg = color("SatelliteBarScrolling", "bg"), blend = 0,
      fg = color("SatelliteBarScrolling", "fg") or (not color("SatelliteBarScrolling", "bg") and color("Normal", "fg") or nil) },
    NvcatScrollbarCurrent = vim.fn.hlexists("SatelliteSearchCurrent") == 1 and { link = "SatelliteSearchCurrent" }
      or { link = "CurSearch" },
    NvcatScrollbarMark = vim.fn.hlexists("SatelliteMark") == 1 and { link = "SatelliteMark" } or { link = "Normal" },
    NvcatYank = vim.fn.hlexists("VisualAlt") == 1 and { link = "VisualAlt" } or { link = "IncSearch" },
    NvcatScrollbarSearch = vim.fn.hlexists("SatelliteSearch") == 1 and { link = "SatelliteSearch" } or { link = "Search" },
  }
  for name, value in pairs(defaults) do
    define(name, value)
  end
  -- Each token's color, from the theme: the first of its groups with a foreground.
  local icon_group = "Directory"
  if _G.MiniIcons then
    local ok, _, group = pcall(MiniIcons.get, "filetype", vim.bo.filetype)
    icon_group = ok and group or icon_group
  end
  local tokens = {
    Icon = { icon_group, "Directory" },
    File = { "Directory", "Function" },
    Files = { "Special", "Constant" },
    Filetype = { "Type" },
    Size = { "Comment" },
    Position = { "Constant", "Number" },
    Percent = { "MoreMsg", "Special" },
    Search = { "IncSearch:bg", "Search:bg", "Search", "WarningMsg" },
    Tail = { "WarningMsg", "DiagnosticWarn" },
    Wrap = { "DiagnosticOk", "String" },
  }
  local bold = { File = true, Percent = true }
  for name, sources in pairs(tokens) do
    local fg
    for _, source in ipairs(sources) do
      local group, attribute = source:match("^([^:]+):?(%a*)$")
      fg = fg or color(group, attribute ~= "" and attribute or "fg")
    end
    define("NvcatStatus" .. name, { fg = fg, bold = bold[name] })
  end
  for name in pairs(tokens) do
    local token = vim.api.nvim_get_hl(0, { name = "NvcatStatus" .. name, link = false })
    for _, base in ipairs({ "NvcatStatusLine", "NvcatPowerC" }) do
      local under = vim.api.nvim_get_hl(0, { name = base, link = false })
      vim.api.nvim_set_hl(0, over("NvcatStatus" .. name, base), vim.tbl_extend("force", under,
        { fg = token.fg or under.fg, bg = token.bg or under.bg, bold = token.bold or under.bold }))
    end
  end
  for _, from in ipairs({ "A", "B", "C" }) do
    for _, to in ipairs({ "A", "B", "C" }) do
      vim.api.nvim_set_hl(0, ("NvcatPower%sTo%s"):format(from, to),
        { fg = color("NvcatPower" .. from, "bg"), bg = color("NvcatPower" .. to, "bg") })
    end
  end
end

function M.toggle_statusline()
  if display.statusline == "none" then
    return
  end
  vim.o.laststatus = vim.o.laststatus == 0 and 2 or 0
  M.refresh()
end

-- Ctrl-/ and Ctrl-Shift-/ as Neovim may get them: a terminal without modified keys sends Ctrl-_ for the first, and one
-- can be set to send Alt-/ and Alt-? for the two. The list names only the first two of these.
M.LIST_KEYS = { "<C-/>", "<C-S-/>", "<C-_>", "<C-S-_>", "<C-?>", "<M-/>", "<M-?>" }

-- A mapping's keys as the README writes them: <C-D> is Ctrl-d.
local function key_name(lhs)
  if lhs == " " then
    return "Space"
  end
  local inner = lhs:match("^<(.+)>$")
  if not inner then
    return lhs
  end
  local names, modifiers = { C = "Ctrl-", M = "Alt-", A = "Alt-", S = "Shift-", T = "Alt-", D = "Super-" }, ""
  while inner:match("^%u%-.") do
    modifiers, inner = modifiers .. names[inner:sub(1, 1)], inner:sub(3)
  end
  if modifiers:find("Ctrl") and #inner == 1 then
    inner = inner:lower()
  end
  return modifiers .. inner
end

-- Keys of Neovim's own worth knowing in a pager.
local NEOVIM_KEYS = {
  { "gg G", "Top, end" }, { "/ ? n N", "Search, next, previous" }, { "v V y", "Select, copy to the clipboard" },
  { "ma 'a", "Set mark a, go to it" }, { "gx", "Open the link at the cursor" },
}

-- Ctrl-/: a window that lists the keys, from {nvcat, pager_init}, each {keys, text}. It closes with those keys, q or Esc.
function M.keys(list)
  local sections = { { "nvcat", {} }, { "pager_init", {} }, { "Neovim", NEOVIM_KEYS } }
  for i, name in ipairs({ "nvcat", "pager_init" }) do
    for _, entry in ipairs(list[name]) do
      local names = vim.tbl_map(key_name, entry.text == "This list" and { M.LIST_KEYS[1], M.LIST_KEYS[2] } or entry.keys)
      table.sort(names, function(a, b)
        if #a ~= #b then
          return #a < #b
        end
        return a < b
      end)
      table.insert(sections[i][2], { table.concat(names, " "), entry.text })
    end
  end
  table.insert(sections[1][2], { ":w", count > 1 and "Quit and print the file shown" or "Quit and print the file" })
  local key_width, lines, titles, width = 0, {}, {}, 0
  for _, section in ipairs(sections) do
    for _, row in ipairs(section[2]) do
      key_width = math.max(key_width, vim.fn.strdisplaywidth(row[1]))
    end
  end
  for _, section in ipairs(sections) do
    if #section[2] > 0 then
      lines[#lines + 1] = " " .. section[1]
      titles[#lines] = true
      for _, row in ipairs(section[2]) do
        lines[#lines + 1] = ("  %s%s  %s "):format(row[1], (" "):rep(key_width - vim.fn.strdisplaywidth(row[1])), row[2])
        width = math.max(width, vim.fn.strdisplaywidth(lines[#lines]))
      end
    end
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  local namespace = vim.api.nvim_create_namespace("nvcat_keys")
  for i, line in ipairs(lines) do
    vim.api.nvim_buf_set_extmark(buf, namespace, i - 1, 0,
      { end_col = titles[i] and #line or 2 + key_width, hl_group = titles[i] and "Title" or "NvcatKey" })
  end
  local room_down, room_across = vim.o.lines - 4, vim.o.columns - 4
  if room_down < 1 or room_across < 1 then
    return
  end
  local height = math.min(#lines, room_down)
  width = math.min(width, room_across)
  local popup = vim.api.nvim_open_win(buf, true, { relative = "editor", style = "minimal", border = "rounded",
    title = " Keys ", title_pos = "center", width = width, height = height, zindex = 60,
    footer = height < #lines and " j k scroll " or nil, footer_pos = height < #lines and "center" or nil,
    row = math.floor((vim.o.lines - height - 2) / 2), col = math.floor((vim.o.columns - width - 2) / 2) })
  vim.wo[popup].scrolloff, vim.wo[popup].wrap = 0, false
  local function close()
    if vim.api.nvim_win_is_valid(popup) then
      vim.api.nvim_win_close(popup, true)
    end
  end
  for _, lhs in ipairs(vim.list_extend({ "q", "<Esc>" }, M.LIST_KEYS)) do
    vim.keymap.set("n", lhs, close, { buffer = buf, nowait = true, silent = true })
  end
  -- Neovim scrolls a window until only its last line is left; this one stops with that line at the bottom, so a list
  -- that is all in view does not scroll.
  local last_top = #lines - height + 1
  local function show_from(top)
    top = math.max(1, math.min(top, last_top))
    vim.fn.winrestview({ topline = top, lnum = math.max(top, math.min(vim.fn.line("."), top + height - 1)) })
  end
  local page, half = math.max(1, height - 1), math.max(1, math.floor(height / 2))
  for step, keys in pairs({
    [1] = { "j", "<Down>", "<C-e>", "<C-n>", "<CR>", "+" }, [-1] = { "k", "<Up>", "<C-y>", "<C-p>", "-" },
    [3] = { "<ScrollWheelDown>" }, [-3] = { "<ScrollWheelUp>" },
  }) do
    for _, lhs in ipairs(keys) do
      vim.keymap.set("n", lhs, function() show_from(vim.fn.line("w0") + step * vim.v.count1) end,
        { buffer = buf, nowait = true, silent = true })
    end
  end
  for lhs, step in pairs({ ["<Space>"] = page, ["<C-f>"] = page, ["<PageDown>"] = page, ["<C-b>"] = -page,
    ["<PageUp>"] = -page, ["<C-d>"] = half, ["<C-u>"] = -half }) do
    vim.keymap.set("n", lhs, function() show_from(vim.fn.line("w0") + step) end, { buffer = buf, nowait = true, silent = true })
  end
  -- Any other way to scroll, such as zt.
  vim.api.nvim_create_autocmd("WinScrolled", { buffer = buf, callback = function()
    if vim.api.nvim_get_current_win() == popup and vim.fn.line("w0") > last_top then
      show_from(last_top)
    end
  end })
  vim.api.nvim_create_autocmd({ "WinLeave", "VimResized" }, { buffer = buf, once = true, callback = vim.schedule_wrap(close) })
end

-- How many matches of the search each row of the scrollbar has, up to #MARKS, while its matches are highlighted.
local function matches(height, total)
  local pattern = vim.fn.getreg("/")
  if vim.v.hlsearch == 0 or pattern == "" or total > 200000 then
    return {}
  end
  -- vim.regex knows 'ignorecase' but not 'smartcase'.
  if vim.o.ignorecase and vim.o.smartcase and pattern:gsub("\\.", ""):find("%u") then
    pattern = "\\C" .. pattern
  end
  local buf = vim.api.nvim_win_get_buf(win)
  local key = table.concat({ pattern, buf, vim.b[buf].changedtick, height, tostring(vim.o.ignorecase) }, "\0")
  if search_rows.key ~= key then
    local rows = {}
    local ok, regex = pcall(vim.regex, pattern)
    if ok then
      for line = 0, total - 1 do
        local row, from = math.floor(line / total * height), 0
        while (rows[row] or 0) < #MARKS do
          local matched, first, last = pcall(regex.match_line, regex, buf, line, from)
          if not matched or not first then
            break
          end
          rows[row] = (rows[row] or 0) + 1
          if last == 0 then
            break -- An empty match: one for the line.
          end
          from = from + last
        end
      end
    end
    search_rows = { key = key, rows = rows }
  end
  return search_rows.rows
end

-- The scrollbar's row for each mark set with m, as {row = letter}.
local function letters(height, total)
  local rows, buf = {}, vim.api.nvim_win_get_buf(win)
  for _, list in ipairs({ vim.fn.getmarklist(), vim.fn.getmarklist(buf) }) do
    for _, mark in ipairs(list) do
      local letter, line = mark.mark:sub(2), mark.pos[2]
      if letter:match("^%a$") and mark.pos[1] == buf and line >= 1 and line <= total then
        rows[math.floor((line - 1) / total * height)] = letter
      end
    end
  end
  return rows
end

local function hide_bar()
  if bar.win and vim.api.nvim_win_is_valid(bar.win) then
    vim.api.nvim_win_close(bar.win, true)
  end
  bar.win = nil
end

-- The scrollbar: a column at the window's right edge, with the thumb where the view is in the file, a mark on each row
-- with a search match and the letter of each m mark. Hidden while the whole file is in view.
function M.scrollbar()
  if not display.scrollbar or not vim.api.nvim_win_is_valid(win) then
    hide_bar()
    return
  end
  local height, width = vim.api.nvim_win_get_height(win), vim.api.nvim_win_get_width(win)
  local total = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
  local top, bottom = vim.fn.line("w0", win), vim.fn.line("w$", win)
  if (top <= 1 and bottom >= total) or height < 1 or width < 2 then
    hide_bar()
    return
  end
  local thumb = math.max(1, math.floor(height * (bottom - top + 1) / total + 0.5))
  local start = math.min(math.floor((top - 1) / total * height), height - thumb)
  if bottom >= total then
    start = height - thumb
  end
  bar.buf = bar.buf and vim.api.nvim_buf_is_valid(bar.buf) and bar.buf or vim.api.nvim_create_buf(false, true)
  local config = { relative = "win", win = win, row = 0, col = width - 1, width = 1, height = height,
    focusable = false, style = "minimal", zindex = 40 }
  if bar.win and vim.api.nvim_win_is_valid(bar.win) then
    vim.api.nvim_win_set_config(bar.win, config)
  else
    config.noautocmd = true
    bar.win = vim.api.nvim_open_win(bar.buf, false, config)
    vim.wo[bar.win].winblend = BLEND
    vim.wo[bar.win].winhighlight = "Normal:Normal"
  end
  local found, set = matches(height, total), letters(height, total)
  local current = math.floor((vim.api.nvim_win_get_cursor(win)[1] - 1) / total * height)
  local rows = {}
  for row = 1, height do
    rows[row] = " "
  end
  vim.api.nvim_buf_set_lines(bar.buf, 0, -1, false, rows)
  local namespace = vim.api.nvim_create_namespace("nvcat_scrollbar")
  vim.api.nvim_buf_clear_namespace(bar.buf, namespace, 0, -1)
  local function draw(row, text, group, priority)
    vim.api.nvim_buf_set_extmark(bar.buf, namespace, row, 0,
      { virt_text = { { text, group } }, virt_text_pos = "overlay", hl_mode = "combine", priority = priority })
  end
  for row = 0, height - 1 do
    if row >= start and row < start + thumb then
      draw(row, THUMB, bar.scrolling > 0 and "NvcatScrollbarScrolling" or "NvcatScrollbar", 1)
    end
    if found[row] then
      draw(row, MARKS[found[row]], row == current and "NvcatScrollbarCurrent" or "NvcatScrollbarSearch", 10)
    end
    if set[row] then
      draw(row, set[row], "NvcatScrollbarMark", 60)
    end
  end
end

function M.toggle_scrollbar()
  display.scrollbar = not display.scrollbar
  M.scrollbar()
end

-- The window scrolled: the thumb is bright, until SCROLLING_MS without another scroll.
local function scrolled()
  bar.scrolling = bar.scrolling + 1
  vim.defer_fn(function()
    bar.scrolling = bar.scrolling - 1
    if bar.scrolling == 0 then
      pcall(M.scrollbar)
    end
  end, SCROLLING_MS)
end

-- A yank pulses: the yanked text takes NvcatYank's background, which fades into Normal's (like tiny-glimmer.nvim).
local PULSE_MS, PULSE_STEPS = 600, 15
local pulse_timer

local function mix(from, to, t)
  local out = 0
  for shift = 0, 16, 8 do
    local a, b = bit.band(bit.rshift(from, shift), 0xff), bit.band(bit.rshift(to, shift), 0xff)
    out = out + bit.lshift(math.floor(a + (b - a) * t + 0.5), shift)
  end
  return out
end

function M.pulse()
  local event = vim.v.event
  if event.operator ~= "y" or not event.regtype or event.regtype == "" then
    return
  end
  local buf = vim.api.nvim_get_current_buf()
  local namespace = vim.api.nvim_create_namespace("nvcat_yank")
  vim.api.nvim_buf_clear_namespace(buf, namespace, 0, -1)
  if pulse_timer then
    pulse_timer:stop()
    pulse_timer:close()
  end
  local from, to = color("NvcatYank", "bg") or 0xffff00, color("Normal", "bg") or 0
  local fg = color("NvcatYank", "fg")
  vim.api.nvim_set_hl(0, "NvcatYankFade", { fg = fg, bg = from })
  local range = (vim.hl or vim.highlight).range
  range(buf, namespace, "NvcatYankFade", "'[", "']", { regtype = event.regtype, inclusive = true, priority = 10000 })
  vim.cmd.redraw() -- Else a Neovim that is busy now would show it only when it has begun to fade.
  local timer, step = vim.uv.new_timer(), 0
  pulse_timer = timer
  local interval = math.floor(PULSE_MS / PULSE_STEPS)
  timer:start(interval, interval, vim.schedule_wrap(function()
    if pulse_timer ~= timer then
      return
    end
    step = step + 1
    if step >= PULSE_STEPS then
      timer:stop()
      timer:close()
      pulse_timer = nil
      if vim.api.nvim_buf_is_valid(buf) then
        vim.api.nvim_buf_clear_namespace(buf, namespace, 0, -1)
      end
    else
      vim.api.nvim_set_hl(0, "NvcatYankFade", { fg = step < PULSE_STEPS / 2 and fg or nil, bg = mix(from, to, step / PULSE_STEPS) })
    end
    vim.cmd.redraw()
  end))
end

function M.refresh()
  if display then
    pcall(M.scrollbar)
    vim.cmd.redrawstatus()
  end
end

-- Another of the documents is shown.
function M.show(shown, position)
  document, index = shown, position
  M.colors() -- The icon's color is the filetype's.
  M.refresh()
end

function M.setup(settings, shown, position, total)
  display, document, index, count, win = settings, shown, position, total, vim.api.nvim_get_current_win()
  glyphs = GLYPHS[display.nerd_font and "nerd" or "plain"]
  vim.wo.wrap = display.wrap
  M.colors()
  if display.statusline ~= "none" then
    vim.o.laststatus = 2
    vim.o.statusline = "%!v:lua.nvcat.ui.statusline()"
  end
  local group = vim.api.nvim_create_augroup("nvcat_pager_ui", {})
  -- After pager_init, so that its colors are the ones powerline's separators are made from.
  vim.api.nvim_create_autocmd({ "VimEnter", "ColorScheme" }, { group = group, callback = function()
    M.colors()
    M.refresh()
  end })
  vim.api.nvim_create_autocmd("WinScrolled", { group = group, pattern = tostring(win), callback = scrolled })
  local events = { "WinScrolled", "CursorMoved", "VimResized", "WinResized", "BufReadPost", "CmdlineLeave", "OptionSet" }
  if vim.fn.exists("##MarkSet") == 1 then
    events[#events + 1] = "MarkSet" -- Without it (before Neovim 0.12), a new mark shows at the next move.
  end
  vim.api.nvim_create_autocmd(events, { group = group, callback = vim.schedule_wrap(function()
    pcall(M.scrollbar)
  end) })
  return M
end

return M
