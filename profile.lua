local hrtime = vim.uv.hrtime
-- timings: {name, milliseconds} per phase in first-recorded order, summed over repeats (nvcat --timings).
-- marks: hrtime (CLOCK_MONOTONIC nanoseconds) when this profile was sourced and when setup began, so nvcat
-- can split Neovim's startup.
local M = { token = 0, timings = {}, marks = { profile = hrtime() }, warnings = {} }
_G.nvcat = M

-- Add the time since start (an hrtime) to phase name; returns now, so consecutive phases can chain.
local function lap(name, start)
  local now = hrtime()
  for _, entry in ipairs(M.timings) do
    if entry[1] == name then
      entry[2] = entry[2] + (now - start) / 1e6
      return now
    end
  end
  table.insert(M.timings, { name, (now - start) / 1e6 })
  return now
end

for name, value in pairs({
  shadafile = "NONE", swapfile = false, undofile = false, backup = false,
  writebackup = false, modeline = false, readonly = true, number = false,
  relativenumber = false, signcolumn = "no", foldcolumn = "0", foldenable = false,
  laststatus = 0, showtabline = 0, showmode = false, ruler = false, cmdheight = 0,
  termguicolors = true, wrap = true, linebreak = true, list = false,
  cursorline = false, scrolloff = 0, sidescrolloff = 0, report = 999999,
}) do
  vim.o[name] = value
end
vim.opt.fillchars = { eob = " " }
vim.g.loaded_python3_provider = 0
vim.g.loaded_node_provider = 0
vim.g.loaded_ruby_provider = 0
vim.g.loaded_perl_provider = 0

-- Put line M.centered in the middle of the screen, or as near to it as the document's ends allow. True when that shows other lines
-- and they are to be rendered first, a few times at most.
function M.center()
  local before = M.first or vim.fn.winsaveview().topline
  vim.api.nvim_win_set_cursor(0, { vim.api.nvim_buf_line_count(0), 0 })
  vim.cmd("normal! zb")
  local lowest = vim.fn.winsaveview()
  vim.api.nvim_win_set_cursor(0, { M.centered, 0 })
  vim.cmd("normal! zz")
  if vim.fn.winsaveview().topline > lowest.topline then
    vim.fn.winrestview({ topline = lowest.topline, topfill = lowest.topfill, lnum = M.centered, col = 0 })
  end
  M.centerings = (M.centerings or 0) + 1
  if vim.fn.winsaveview().topline ~= before and M.centerings <= 4 then
    M.update("Preview", true)
    return true
  end
  return false
end

-- The line that is on top of the screen when it shows the document from line first, and how many virtual lines are above it: those above
-- the document's first line, such as a table's border, and those drawn in place of a wrapped table row, which stand above the next
-- row that is not hidden.
local function above(first)
  local decorator = M.rendered and require("render-markdown.core.ui").get(vim.api.nvim_get_current_buf())
  local replaced = {}
  for _, extmark in ipairs(decorator and decorator.get and decorator:get() or {}) do
    local mark = extmark:get()
    if mark.replace and extmark.id then
      replaced[mark.start_row + 1] = #mark.replace
    end
  end
  local top, fill, last = first, 0, vim.api.nvim_buf_line_count(0)
  while replaced[top] and top < last do
    fill = fill + replaced[top]
    top = top + 1
  end
  if top == 1 then
    fill = vim.api.nvim_win_text_height(0, { start_row = 0, end_row = 0, end_vcol = 0 }).fill
  end
  return top, fill
end

-- Show the virtual lines above the first line shown, which Neovim leaves out.
function M.show_above()
  local view = vim.fn.winsaveview()
  -- A frame calls this up to three times, and the first call may have moved the view.
  M.first = M.centered and view.topline or M.first or view.topline
  local top, fill = above(M.first)
  M.above = fill
  if fill ~= view.topfill or top ~= view.topline then
    vim.fn.winrestview({ topline = top, topfill = fill, lnum = math.max(view.lnum, top) }) -- A cursor above would scroll back up.
  end
end

-- The same in the pager, for the document's first line alone. changed: only when what is above that line has changed, so that
-- a rendering does not undo scrolling past it.
function M.show_first(changed)
  local view = vim.fn.winsaveview()
  local top, fill = above(1)
  if view.topline > top or (changed and M.first_fill == fill) then
    return
  end
  M.first_fill = fill
  if view.topline < top or view.topfill < fill then
    vim.fn.winrestview({ topline = top, topfill = fill })
  end
end

-- Whether a wrapped table row is to be seen as it is in the file, for what is marked in its text: the line to highlight, and in the
-- pager the selected rows, and the cursor's while it has a match of the search.
local function needs_text(row, mode)
  local highlights = vim.api.nvim_create_namespace("nvcat_highlight")
  if #vim.api.nvim_buf_get_extmarks(0, highlights, { row, 0 }, { row, 0 }, { limit = 1 }) > 0 then
    return true
  end
  if M.channel then
    return false
  end
  local cursor = vim.fn.line(".") - 1
  if vim.list_contains({ "v", "V", "\22" }, mode) then
    local start = vim.fn.line("v") - 1
    return row >= math.min(start, cursor) and row <= math.max(start, cursor)
  end
  if row ~= cursor or vim.v.hlsearch == 0 then
    return false
  end
  local pattern = vim.fn.getreg("/")
  local function match(flags)
    local ok, line = pcall(vim.fn.search, pattern, flags, cursor + 1)
    return ok and line == cursor + 1
  end
  return pattern ~= "" and (match("cnW") or match("bnW"))
end

-- Whether Neovim wraps a line by what it shows of it, so that one whose text is all concealed takes one row: from 0.13.
local function wraps_shown_text()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { ("x"):rep(30) })
  vim.api.nvim_buf_set_extmark(buf, vim.api.nvim_create_namespace("nvcat_rows"), 0, 0, { end_col = 30, conceal = "" })
  local win = vim.api.nvim_open_win(buf, false, { relative = "editor", row = 0, col = 0, width = 10, height = 5, style = "minimal", hide = true,
    noautocmd = true })
  vim.wo[win].wrap, vim.wo[win].conceallevel = true, 3
  local rows = vim.api.nvim_win_text_height(win, {}).all
  vim.api.nvim_win_close(win, true)
  vim.api.nvim_buf_delete(buf, { force = true })
  return rows == 1
end

-- render-markdown hides a wrapped table row and draws it as virtual lines above the next row that is not hidden. While the cursor is on it,
-- it shows the row as it is in the file, for editing it. Nothing is edited here, and the cursor is on the first line of printed output and
-- in the middle of the pager's screen, whatever that is.
function M.show_replaced_rows()
  local Updater = require("render-markdown.core.ui").updater
  local loaded, Decorator = pcall(require, "render-markdown.lib.decorator")
  if type(Updater) ~= "table" or type(Updater.hide) ~= "function" then
    return
  end
  local hide = Updater.hide
  if M.channel then
    function Updater:hide(extmark, range)
      local mark = extmark:get()
      if not mark.replace then
        return hide(self, extmark, range)
      end
      return needs_text(mark.start_row, self.mode) or hide(self, {
        get = function() return setmetatable({ replace = false }, { __index = mark }) end,
        overlaps = function() return false end,
      }, range)
    end
    return
  end
  -- The pager scrolls by the rows of the document. Hidden ones have no height, and a table of them would go by in one step, most of it
  -- never on the screen. So draw each in its place: the first of its lines in the row itself, the others below it.
  if not loaded or type(Decorator) ~= "table" or type(Decorator.display) ~= "function" or type(Decorator.clear) ~= "function"
    or not wraps_shown_text() then
    return
  end
  local space = vim.api.nvim_create_namespace("nvcat_rows")
  local display, clear = Decorator.display, Decorator.clear
  function Updater:hide(extmark, range)
    local mark = extmark:get()
    local placed = self.decorator.nvcat_rows or {}
    return mark.replace ~= nil or (placed[mark.start_row] ~= nil and (mark.opts.end_row or mark.start_row) == mark.start_row)
      or hide(self, extmark, range)
  end
  function Decorator:display(...)
    local before, mode = self.nvcat_rows or {}, vim.api.nvim_get_mode().mode
    self.nvcat_rows = {}
    for _, extmark in ipairs(self.marks) do
      local mark = extmark:get()
      local row = mark.start_row
      if mark.replace and not needs_text(row, mode) then
        self.nvcat_rows[row] = before[row] or vim.api.nvim_buf_set_extmark(self.buf, space, row, 0, {
          end_col = #(vim.api.nvim_buf_get_lines(self.buf, row, row + 1, false)[1] or ""), conceal = "", strict = false,
          virt_text = mark.replace[1], virt_text_pos = "inline", virt_lines = vim.list_slice(mark.replace, 2),
        })
      end
    end
    for row, id in pairs(before) do
      if not self.nvcat_rows[row] then
        vim.api.nvim_buf_del_extmark(self.buf, space, id)
      end
    end
    return display(self, ...)
  end
  function Decorator:clear(...)
    self.nvcat_rows = nil
    vim.api.nvim_buf_clear_namespace(self.buf, space, 0, -1)
    return clear(self, ...)
  end
end

-- Highlight a line of the document (--highlight-line) over whatever colors it has.
function M.highlight_line(line)
  vim.api.nvim_buf_set_extmark(0, vim.api.nvim_create_namespace("nvcat_highlight"), line - 1, 0, {
    end_row = line, hl_group = "NvcatHighlight", hl_eol = true, priority = 20000, strict = false,
  })
end

local function notify_ready(win)
  local token = M.token
  if M.update_started then
    lap("render", M.update_started)
    M.update_started = nil
  end
  local scheduled = hrtime()
  vim.schedule(function()
    if token ~= M.token then
      return
    end
    -- render-markdown calls on.render three times per Markdown frame (see PERFORMANCE.md). All three renders
    -- run before the first of these callbacks, so only the first redraw has work to do.
    M.callbacks = (M.callbacks or 0) + 1
    -- Other queued work (render-markdown's own callbacks, Tree-sitter's async parsing) runs before this.
    local start = lap("queued", scheduled)
    local function finish()
      if token ~= M.token then
        return
      end
      if M.centered and M.center() then -- The rendering above the line has moved it: draw where it is now.
        return
      end
      M.show_above()
      vim.cmd("redraw")
      -- While its parse runs, the highlighter draws no colors at all, then asks for a redraw of its own. The field is
      -- private: a boolean since 0.12, one per window in 0.11, and without it this signals at once.
      local highlighter = vim.treesitter.highlighter.active[vim.api.nvim_get_current_buf()]
      local parsing = highlighter and highlighter.parsing
      if type(parsing) == "table" then
        parsing = parsing[win]
      end
      if parsing then
        M.parse_waits = (M.parse_waits or 0) + 1
        vim.defer_fn(finish, 1)
        return
      end
      lap("redraw", start)
      vim.rpcnotify(M.channel, "nvcat_ready", {
        token = token,
        buffer = vim.api.nvim_get_current_buf(),
        topline = vim.fn.winsaveview().topline,
        width = vim.api.nvim_win_get_width(win),
        height = vim.api.nvim_win_get_height(win),
      })
    end
    finish()
  end)
end

-- Read render-markdown options from a file that either calls require("render-markdown").setup(opts), as an
-- editor config does, or returns the options table. The editor's plugin manager is never started.
local function markdown_options(file)
  if not file then
    return {}
  end
  local captured
  package.loaded["render-markdown"] = { setup = function(value) captured = value end }
  local ok, returned = pcall(dofile, file)
  package.loaded["render-markdown"] = nil
  assert(ok, "markdown_options " .. file .. ": " .. tostring(returned))
  local options = captured or (type(returned) == "table" and returned)
  assert(options, "markdown_options " .. file .. " neither called setup() nor returned a table")
  return options
end

-- "Query error at 1:2. Invalid node type "x"" from an error raised with a Lua location and a source excerpt.
local function first_line(err)
  return (tostring(err):gsub("^.-%.lua:%d+: ", ""):match("^[^\n]*"):gsub(":$", ""))
end

-- The patterns of a query that could match somewhere in a text, or nil when that is all of them. One that requires of a
-- capture to be a word (#eq?, #any-of?) that is not in the text cannot, and compiling it can take as long as all the rest.
-- Errors on a syntax it does not know.
local function matchable_patterns(source, text)
  local position = 1
  local predicates

  local function peek()
    while true do
      local after = source:match("^%s+()", position) or source:match("^;[^\n]*()", position)
      if not after then
        return source:sub(position, position)
      end
      position = after
    end
  end

  local function take(pattern)
    local token, after = source:match("^(" .. pattern .. ")()", position)
    position = assert(after, "unknown query syntax")
    return token
  end

  -- What a string says, or nil when it has an escape.
  local function string_token()
    local start = position
    position = position + 1
    while true do
      local after = assert(source:match('^[^"\\]*()', position))
      local stop = source:sub(after, after)
      if stop == "\\" then
        position = after + 2
      else
        assert(stop == '"', "unknown query syntax")
        position = after + 1
        local text_inside = source:sub(start + 1, after - 1)
        return not text_inside:find("\\", 1, true) and text_inside or nil
      end
    end
  end

  local item
  -- The captures that every match of a group has: of an alternation, those that all of its branches have.
  local function group(close, alternation)
    local captures
    while peek() ~= close do
      local before = position
      local branch = item()
      assert(position > before, "unknown query syntax")
      if branch and alternation and captures then
        for name in pairs(captures) do
          captures[name] = branch[name]
        end
      elseif branch then
        captures = vim.tbl_extend("force", captures or {}, branch)
      end
    end
    position = position + 1
    return captures or {}
  end

  local function predicate()
    local operator = take("#[%w_.-]+[?!]")
    local capture, words = nil, {}
    while peek() ~= ")" do
      local first = peek()
      local before = position
      if first == "@" then
        local name = take("@[%w_.-]+")
        if capture then -- Compared with another capture's text.
          words.unknown = true
        end
        capture = capture or name
      elseif first == '"' then
        local word = string_token()
        if word then
          table.insert(words, word)
        else
          words.unknown = true
        end
      else
        take("[^%s()]+")
        words.unknown = true
      end
      assert(position > before, "unknown query syntax")
    end
    position = position + 1
    table.insert(predicates, { operator = operator, capture = capture, words = words })
  end

  -- The captures of a node with its quantifiers, or nil for what is no node of its own: an anchor, a field, a predicate.
  function item()
    local first = peek()
    local captures = {}
    if first == "(" then
      position = position + 1
      if peek() == "#" then
        return predicate()
      end
      captures = group(")", false)
    elseif first == "[" then
      position = position + 1
      captures = group("]", true)
    elseif first == '"' then
      string_token()
    elseif first == "!" then
      take("![%w_.-]+")
      return nil
    else
      local name = take("[%w_./-]+:?")
      if name == "." or name:sub(-1) == ":" then
        return nil
      end
    end
    local optional = false
    while true do
      local after = peek()
      if after == "@" then
        captures[take("@[%w_.-]+")] = true
      elseif after == "?" or after == "*" then
        optional = true
        position = position + 1
      elseif after == "+" then
        position = position + 1
      else
        return optional and {} or captures
      end
    end
  end

  local function possible(captures)
    for _, required in ipairs(predicates) do
      if required.operator == "#gsub!" then -- What the predicates compare is not in the text.
        return true
      end
    end
    for _, required in ipairs(predicates) do
      local words = required.words
      if (required.operator == "#eq?" or required.operator == "#any-of?")
        and captures[required.capture or ""] and #words > 0 and not words.unknown
        and not vim.iter(words):any(function(word) return text:find(word, 1, true) ~= nil end)
      then
        return false
      end
    end
    return true
  end

  local kept, dropped = {}, false
  while peek() ~= "" do
    local start = position
    predicates = {}
    local captures = assert(item(), "unknown query syntax")
    assert(position > start, "unknown query syntax")
    if possible(captures) then
      table.insert(kept, source:sub(start, position - 1))
    else
      dropped = true
    end
  end
  return dropped and table.concat(kept, "\n") or nil
end
M.matchable_patterns = matchable_patterns

-- The compile error of a query, naming the file that causes it (each of the query's files compiled alone).
local function query_problem(lang, name, err)
  for _, file in ipairs(vim.treesitter.query.get_files(lang, name)) do
    local handle = io.open(file, "r")
    if handle then
      local ok, file_err = pcall(vim.treesitter.query.parse, lang, handle:read("*a"))
      handle:close()
      if not ok then
        return first_line(file_err) .. " in " .. file
      end
    end
  end
  return first_line(err)
end

-- A query written for another version of its parser fails to compile ("Invalid node type"). Neovim's
-- ftplugins, the highlighter and injections all call query.get, so the error would abort the render with a
-- stack trace. Report it once as a warning and treat the query as missing: the language loses Tree-sitter
-- highlighting (highlight() switches it to regex syntax) and the rest of the document still renders.
local get_query = vim.treesitter.query.get
local reported = {}
local matchable_injections
local function guarded_get(lang, name)
  local matchable = name == "injections" and M.document and matchable_injections(lang)
  if matchable then
    return matchable
  end
  local ok, result = pcall(get_query, lang, name)
  if ok then
    return result
  end
  local key = lang .. "/" .. name
  if not reported[key] then
    reported[key] = true
    local problem = query_problem(lang, name, result)
    local advice = problem:find("Query error", 1, true)
        and "; update the " .. lang .. " parser and its queries together (see parser_dir in nvcat --check)"
      or ""
    table.insert(M.warnings, ("%s %s query failed: %s%s"):format(lang, name, problem, advice))
  end
  return nil
end

-- A language's injections query without the patterns that cannot match in the document (M.document is true), or nil when the
-- query serves as it is. Only for a Neovim that renders one document, since the next may have other words.
local document_text
local document_queries = {}
function matchable_injections(lang)
  if document_queries[lang] ~= nil then
    return document_queries[lang]
  end
  document_text = document_text or table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  if document_text == "" then -- Not read yet.
    document_text = nil
    return nil
  end
  local ok, query = pcall(function()
    local sources = {}
    for _, file in ipairs(vim.treesitter.query.get_files(lang, "injections")) do
      local handle = assert(io.open(file, "r"))
      table.insert(sources, handle:read("*a"))
      handle:close()
    end
    local patterns = matchable_patterns(table.concat(sources, "\n"), document_text)
    return patterns and vim.treesitter.query.parse(lang, patterns)
  end)
  document_queries[lang] = ok and query or false
  return document_queries[lang]
end

-- query.get is a memoized callable table on recent Neovim (query.set calls get:clear()), a function before.
if type(get_query) == "table" then
  vim.treesitter.query.get = setmetatable({}, {
    __index = get_query,
    __call = function(_, lang, name) return guarded_get(lang, name) end,
  })
else
  vim.treesitter.query.get = guarded_get
end

-- A parser file that exists but does not load (built for another Tree-sitter ABI, corrupt, missing symbol)
-- makes language.add raise. Report it once as a warning and keep raising, since Neovim's injection code tests
-- for a usable parser with pcall(language.add). A missing parser returns nil and is not reported; --check
-- lists those languages.
local add_language = vim.treesitter.language.add
vim.treesitter.language.add = function(lang, opts)
  local ok, loaded, err = pcall(add_language, lang, opts)
  if ok then
    return loaded, err
  end
  if not reported["parser/" .. lang] then
    reported["parser/" .. lang] = true
    local message = first_line(loaded)
    local advice = message:find("ABI version mismatch", 1, true)
        and "; rebuild it for this Neovim or update Neovim (see parser_dir in nvcat --check)"
      or "; reinstall it (see parser_dir in nvcat --check)"
    table.insert(M.warnings, ("%s parser failed to load: %s%s"):format(lang, message, advice))
  end
  error(loaded, 0)
end

local function parser_loads(lang)
  local ok, loaded = pcall(vim.treesitter.language.add, lang)
  return ok and loaded == true
end

-- ftplugins such as Neovim's own for Lua call vim.treesitter.start() unguarded, which raises without a
-- parser that loads; skip it then, so the buffer keeps regex syntax.
local start_treesitter = vim.treesitter.start
vim.treesitter.start = function(buf, lang)
  local buffer = (buf == nil or buf == 0) and vim.api.nvim_get_current_buf() or buf
  local name = lang or vim.treesitter.language.get_lang(vim.bo[buffer].filetype)
  if name and not parser_loads(name) then
    return
  end
  return start_treesitter(buf, lang)
end

local SPAN_LIMIT = 64 -- Trees over more rows than this are not kept by row (index_conceal).

local function uses(fn, names)
  local ok, code = pcall(string.dump, fn)
  if not ok then
    return names[1]
  end
  for _, name in ipairs(names) do
    if not code:find(name, 1, true) then
      return name
    end
  end
end

-- A link's url as it may leave nvcat, or nil when it may not. As link_target() in nvcat_cli.py: no control bytes, no Markdown
-- <angle brackets>, the rest percent-encoded, and of a scheme in schemes.
local function link_target(url, schemes)
  if url:find("[%c\127]") or url:find("\194[\128-\159]") then
    return nil
  end
  url = (url:match("^<(.*)>$") or url):gsub("[^\33-\126]", function(byte)
    return ("%%%02X"):format(byte:byte())
  end)
  local scheme = url:match("^(%a[%w+.-]*):")
  local permitted = vim.list_contains(schemes, "all") or (scheme and vim.list_contains(schemes, scheme:lower()))
  return permitted and url ~= "" and url or nil
end

-- The highlighter's link url comes from the document, and one with a control byte (or invalid UTF-8) is not safe to
-- send to a terminal. Printed output filters them in nvcat_cli.py; for the pager, which Neovim draws, drop them where
-- the highlighter hands them over.
function M.filter_link_urls(schemes)
  local set_extmark = vim.api.nvim_buf_set_extmark
  vim.api.nvim_buf_set_extmark = function(buf, ns, row, col, opts)
    local url = opts.url
    if url then
      opts.url = vim.fn.iconv(url, "utf-8", "utf-8") ~= "" and link_target(url, schemes or {}) or nil
    end
    return set_extmark(buf, ns, row, col, opts)
  end
end

-- The lines of a Markdown text with letters in the empty cells that its parser fails on, and as long as before; nil when it has none.
local function mend_rows(lines)
  local mended, in_table, before = nil, false, ""
  for number, line in ipairs(lines) do
    local start = line:match("^[%s>]*()")
    local row = line:sub(start)
    if row == "" then
      in_table = false
    elseif not in_table then
      in_table = before:find("|", 1, true) and row:find("|", 1, true) and row:find("^[|:%s%-]+$") and row:find("-", 1, true) and true or false
    else
      local cells = row
      if cells:find("^[|%s]+$") then
        cells = cells:gsub("|%s", "|x", 1)
      end
      cells = (" " .. cells):gsub("([^\\|]|)(|+)", function(pipe, more) return pipe .. ("x"):rep(#more) end):sub(2)
      if cells ~= row then
        mended = mended or vim.list_slice(lines)
        mended[number] = line:sub(1, start - 1) .. cells
      end
    end
    before = row
  end
  return mended
end

-- The Markdown parser fails on a table row whose cells are all empty, and on a cell without even a space. The rest of the table and much of
-- what follows it are then no Markdown either. Where a parse has failed, parse the text with letters in such cells: it is as long, so the
-- tree fits the document, and all else is read from the document itself.
function M.mend_tables()
  local ok, LanguageTree = pcall(require, "vim.treesitter.languagetree")
  if not ok or type(LanguageTree.new) ~= "function" then
    return
  end
  local new = LanguageTree.new
  function LanguageTree.new(source, lang, ...)
    local self = new(source, lang, ...)
    local parser = self._parser
    if lang ~= "markdown" or type(parser) ~= "userdata" then
      return self
    end
    local proxy = setmetatable({}, { __index = function(methods, name)
      local method = parser[name]
      methods[name] = type(method) == "function" and function(_, ...) return method(parser, ...) end or method
      return methods[name]
    end })
    function proxy:parse(old, text, include_bytes, timeout)
      local result = { parser:parse(old, text, include_bytes, timeout) }
      if not result[1] or not result[1]:root():has_error() then
        return unpack(result)
      end
      local lines = type(text) == "number" and vim.api.nvim_buf_get_lines(text, 0, -1, false) or vim.split(text, "\n", { plain = true })
      local mended = mend_rows(lines)
      if not mended then
        return unpack(result)
      end
      if type(text) == "number" then
        for number, line in ipairs(mended) do
          mended[number] = line:gsub("\n", "\0") -- As Neovim keeps a NUL in a line.
        end
        mended[#mended + 1] = ""
      end
      if parser.set_timeout then -- 0.11. Not in parts: the next one would go on with the other text.
        parser:set_timeout(0)
      end
      return parser:parse(old, table.concat(mended, "\n"), include_bytes)
    end
    self._parser = proxy
    return self
  end
end

-- Neovim visits the languages injected into a text in the order of a hash table, which differs from one process to the next. Where two
-- color the same text, as doxygen and comment do in a C++ comment, so did the colors. Visit them by name.
function M.order_injections()
  local ok, LanguageTree = pcall(require, "vim.treesitter.languagetree")
  if not ok or type(LanguageTree.children) ~= "function" or type(LanguageTree.for_each_tree) ~= "function" then
    return
  end
  function LanguageTree:for_each_tree(visit)
    for _, tree in pairs(self:trees()) do
      visit(tree, self)
    end
    local children = self:children()
    local languages = vim.tbl_keys(children)
    table.sort(languages)
    for _, language in ipairs(languages) do
      children[language]:for_each_tree(visit)
    end
  end
end

-- From 0.14, Neovim measures a line's height with what it conceals, and asks the highlighter for each line
-- (TSHighlighter._on_conceal). For that one row prepare_highlight_states walks every tree of the document, which for a long
-- table costs more than drawing it. Answer single rows from the states of the whole document, kept by row until a tree or
-- the text changes. They are Neovim's own states, in its order, so the marks are the same. They are private
-- internals, so it checks each one it relies on and leaves the highlighter alone when one is missing. NVCAT_HIGHLIGHT_INDEX=0
-- turns it off. Returns "on", "off", "not needed: <reason>" or "unavailable: <reason>", shown as highlight_index in --timings.
function M.index_conceal()
  if vim.env.NVCAT_HIGHLIGHT_INDEX == "0" then
    return "off"
  end
  local ok, H = pcall(require, "vim.treesitter.highlighter")
  if not ok or type(H) ~= "table" then
    return "unavailable: vim.treesitter.highlighter does not load"
  end
  if H._nvcat_conceal_indexed then
    return "on"
  end
  if type(H._on_conceal) ~= "function" then
    return "not needed: Neovim's line heights do not ask the highlighter"
  end
  for _, name in ipairs({ "prepare_highlight_states", "on_changedtree" }) do
    if type(H[name]) ~= "function" then
      return "unavailable: TSHighlighter." .. name .. " is missing"
    end
  end
  local missing = uses(H.prepare_highlight_states, { "_highlight_states", "for_each_tree", "root_range" })
    or uses(H._on_conceal, { "prepare_highlight_states" })
    or uses(H.new, { "on_changedtree", "register_cbs" })
  if missing then
    return "unavailable: the highlighter no longer uses " .. missing
  end

  local caches = setmetatable({}, { __mode = "k" })
  local changed = H.on_changedtree
  H.on_changedtree = function(self, ...)
    caches[self] = nil
    return changed(self, ...)
  end

  local prepare = H.prepare_highlight_states
  -- Every state of the document; which of them a row has, for those of few rows; and the others, e.g. the document's own.
  local function build(self, tick)
    prepare(self, 0, math.huge)
    local cache = { tick = tick, states = self._highlight_states, rows = {}, long = {} }
    for i, state in ipairs(cache.states) do
      local first, _, last = unpack(state.root_range)
      if last - first > SPAN_LIMIT then
        cache.long[#cache.long + 1] = i
      else
        for row = first, last do
          cache.rows[row] = cache.rows[row] or {}
          table.insert(cache.rows[row], i)
        end
      end
    end
    caches[self] = cache
    return cache
  end

  H.prepare_highlight_states = function(self, srow, erow)
    if srow ~= erow then
      return prepare(self, srow, erow)
    end
    local tick = vim.api.nvim_buf_get_changedtick(self.bufnr)
    local cache = caches[self]
    if not cache or cache.tick ~= tick then
      cache = build(self, tick)
    end
    local chosen = vim.list_slice(cache.rows[srow] or {})
    for _, i in ipairs(cache.long) do
      local range = cache.states[i].root_range
      if range[1] <= srow and range[3] >= srow then
        chosen[#chosen + 1] = i
      end
    end
    table.sort(chosen)
    local states = {}
    for k, i in ipairs(chosen) do
      states[k] = {} -- A copy: drawing the row moves a state's position forward.
      for field, value in pairs(cache.states[i]) do
        states[k][field] = value
      end
    end
    self._highlight_states = states
  end
  H._nvcat_conceal_indexed = true
  return "on"
end

-- paths: settings from config.py runtime_paths(); every key except render_markdown may be nil.
-- channel: the RPC channel for the screen grab, or nil for the pager.
function M.setup(channel, paths)
  if vim.fn.has("nvim-0.11") == 0 then
    error(("Neovim 0.11 or later is required, found %s"):format(tostring(vim.version())), 0)
  end
  local start = hrtime()
  M.marks.setup = start
  M.channel = channel
  M.one_document = channel ~= nil and not paths.reused
  -- Parse in one go. Asynchronous parsing races render-markdown's synchronous parse when the grid grows or the view
  -- jumps: injected trees go missing while the parser reports them valid, and paragraphs lose their inline
  -- highlights. A screen grab waits for the finished frame anyway, and the pager's moves redraw no slower. Only
  -- --follow keeps asynchronous parsing (M.following), since each reload of a growing file parses it again.
  if channel or not M.following then
    vim.g._ts_force_sync_parsing = true
  end
  vim.opt.runtimepath:append(paths.render_markdown)
  if paths.icons then
    vim.opt.runtimepath:append(paths.icons)
  end
  vim.opt.runtimepath:append(paths.root) -- queries/ shipped with nvcat
  -- Prefer an installed parser/query directory over stale copies in plugin checkouts and the bundled ones.
  if paths.parser_dir then
    vim.opt.runtimepath:prepend(paths.parser_dir)
  end
  vim.treesitter.language.register("cpp", { "cxx", "cc" })
  vim.treesitter.language.register("bash", { "sh", "shell" })
  vim.treesitter.language.register("javascript", "js")
  vim.treesitter.language.register("python", "py")
  if paths.lua_path then
    package.path = paths.lua_path .. "/?.lua;" .. paths.lua_path .. "/?/init.lua;" .. package.path
  end
  start = lap("setup: runtimepath", start)
  if not channel then
    M.filter_link_urls(paths.link_schemes)
  end
  M.order_injections()
  M.mend_tables()
  M.conceal_index = M.index_conceal()
  start = lap("setup: highlighter index", start)
  if paths.background and vim.o.background ~= paths.background then
    vim.o.background = paths.background
  end
  vim.cmd("highlight clear")
  if paths.theme then
    dofile(paths.theme).apply()
  elseif paths.colorscheme then
    vim.cmd.colorscheme(paths.colorscheme)
  end
  vim.api.nvim_set_hl(0, "NvcatHighlight", { link = "Visual", default = true })
  start = lap("setup: theme", start)

  local config = markdown_options(paths.markdown_options)
  -- render-markdown's debounce is a throttle: an update within `debounce` ms of the previous one is
  -- dropped, so the forced update after an --all resize could vanish and the render never signalled.
  config.debounce = 0
  config.log_level = "error"
  config.log_runtime = false
  config.completions = { lsp = { enabled = false } }
  -- --syntax regex: keep render-markdown off Markdown buffers. The flag is set before :edit, whose filetype
  -- detection already attaches the plugin.
  local ignore = config.ignore
  config.ignore = function(buf)
    return M.syntax == "regex" or not parser_loads("markdown") or (ignore ~= nil and ignore(buf) or false)
  end
  -- Anti-conceal shows the cursor line's raw Markdown, and the cursor sits on the first row shown: off on every
  -- path, whatever the options file says.
  config.anti_conceal = { enabled = false }
  if M.channel then
    config.on = {
      render = function(context)
        if context.buf == vim.api.nvim_get_current_buf() then
          notify_ready(context.win)
        end
      end,
    }
  else
    -- Pager: render in every mode. M.pager() waits for the first on.render before the screen is drawn.
    config.render_modes = true
    config.on = {
      render = function(context)
        M.pager_rendered = true
        if context.win == vim.api.nvim_get_current_win() then
          M.show_first(true)
        end
      end,
    }
  end
  start = lap("setup: render-markdown options", start)
  if paths.icons then
    require("mini.icons").setup()
  end
  start = lap("setup: icons", start)
  require("render-markdown").setup(config)
  dofile(paths.render_markdown .. "/plugin/render-markdown.lua")
  M.open_tables()
  M.border_headers()
  M.color_quoted_rows()
  M.link_drawn_rows()
  M.show_replaced_rows()
  start = lap("setup: render-markdown", start)
  M.tune_markdown_queries()
  lap("setup: query tuning", start)
end

-- Neovim's Tree-sitter highlighter does per-line work proportional to the number of injected trees, and
-- Markdown injects one markdown_inline tree per paragraph and per table cell. conceal_lines in the
-- highlights query enables a per-line hook that re-parses and walks every tree, so line-height queries cost
-- rows x trees: a 20-line viewport of a 600-row table never finished. render-markdown draws code fences
-- itself, so drop conceal_lines. (Combining the inline injections was tried and hangs on some documents.)
local function rewrite_query(lang, name, rewrite)
  local sources = {}
  for _, file in ipairs(vim.treesitter.query.get_files(lang, name)) do
    local handle = assert(io.open(file, "r"))
    table.insert(sources, rewrite(handle:read("*a")))
    handle:close()
  end
  if #sources > 0 then
    vim.treesitter.query.set(lang, name, table.concat(sources, "\n"))
  end
end

function M.tune_markdown_queries()
  rewrite_query("markdown", "highlights", function(text)
    return (text:gsub('%(#set! conceal_lines ""%)', ""))
  end)
end

-- render-markdown draws a table row whose cells wrap from the highlights it finds on the row's line, and it notes one that covers several lines
-- on the first of them only. In a quote, such a row lost the quote's. Put it below the line's others, as the text in the quote has it.
function M.color_quoted_rows()
  local loaded, Highlights = pcall(require, "render-markdown.request.highlights")
  if not loaded or type(Highlights) ~= "table" or type(Highlights.line) ~= "function" then
    return
  end
  local line = Highlights.line
  function Highlights:line(row)
    local found = line(self, row)
    if not self.nvcat_quotes then
      self.nvcat_quotes = {}
      local query = vim.treesitter.query.get("markdown", "highlights")
      local parser = vim.treesitter.highlighter.active[self.buf] and vim.treesitter.get_parser(self.buf, nil, { error = false })
      if parser and query and vim.tbl_contains(query.captures, "markup.quote") then
        local quotes = vim.treesitter.query.parse("markdown", "(block_quote) @quote")
        parser:for_each_tree(function(tree, language_tree)
          if language_tree:lang() == "markdown" then
            for _, node in quotes:iter_captures(tree:root(), self.buf) do
              local first, _, last, last_col = node:range()
              table.insert(self.nvcat_quotes, { first, last_col == 0 and last - 1 or last })
            end
          end
        end)
      end
    end
    for _, quote in ipairs(self.nvcat_quotes) do
      if quote[1] <= row and row <= quote[2] then
        local groups = { { 0, math.huge, priority = 0, highlight = "@markup.quote.markdown" } }
        return setmetatable({ groups = vim.list_extend(groups, found.groups) }, { __index = found })
      end
    end
    return found
  end
end

-- Such a row is virtual text, which Neovim gives no link target. Printed output is written from the cells' highlights, so mark a link's cells there:
-- with an underline color of its own, whose target and the color it replaces nvcat_cli.py is told. Neovim draws the pager itself: no targets there.
function M.link_drawn_rows()
  local loaded, display = pcall(require, "render-markdown.lib.display")
  if not M.channel or not loaded or type(display) ~= "table" or type(display.line) ~= "function" then
    return
  end
  local most, marker = 10000, 0xf0f000 -- Neovim has room for 20,000 highlight groups. A color is never used for a second target.
  local function group(url, color)
    M.links = M.links or { count = 0 } -- Of this document: the next one uses the groups again.
    local key = color .. " " .. url
    if not M.links[key] then
      if M.links.count == most or marker == 0xffffff then
        return nil
      end
      M.links.count, marker = M.links.count + 1, marker + 1
      M.links[key] = "NvcatLink" .. M.links.count
      vim.rpcnotify(M.channel, "nvcat_link", marker, url, tonumber(color:sub(2), 16) or -1)
      vim.api.nvim_set_hl(0, M.links[key], { sp = marker })
    end
    return M.links[key]
  end

  -- The links on a row: their columns and url, which the highlights query sets as the highlighter reads it.
  local function links(buf, row)
    local found = {}
    local query = vim.treesitter.query.get("markdown_inline", "highlights")
    local parser = query and vim.treesitter.highlighter.active[buf] and vim.treesitter.get_parser(buf, nil, { error = false })
    if not parser then
      return found
    end
    parser:for_each_tree(function(tree, language_tree)
      local first, _, last = tree:root():range()
      if language_tree:lang() ~= "markdown_inline" or row < first or row > last then
        return
      end
      for id, node, metadata, match in query:iter_captures(tree:root(), buf, row, row + 1) do
        local url = metadata[id] and metadata[id].url
        if type(url) == "number" then
          local target = match:captures()[url]
          url = target and vim.treesitter.get_node_text(target[1], buf, { metadata = metadata[url] })
        end
        local start_row, start_col, end_row, end_col = node:range()
        if url and start_row == row and end_row == row then
          found[#found + 1] = { start_col, end_col, url = url }
        end
      end
    end)
    return found
  end

  local line = display.line
  function display.line(context, body)
    local highlights = context.highlights
    if not body.text:find("[%[<]") or type(highlights.line) ~= "function" then
      return line(context, body)
    end
    local row = highlights:line(body.start_row)
    local groups = vim.list_extend({}, row.groups)
    for _, link in ipairs(links(context.buf, body.start_row)) do
      if link[1] >= body.start_col and link[2] <= body.end_col then
        local color = ""
        for _, other in ipairs(row.groups) do
          if other[1] <= link[1] and link[1] < other[2] and type(other.highlight) == "string" then
            local special = vim.fn.synIDattr(vim.fn.synIDtrans(vim.fn.hlID(other.highlight)), "sp#", "gui")
            color = special ~= "" and special or color
          end
        end
        groups[#groups + 1] = { link[1], link[2], priority = math.huge, highlight = group(link.url, color) }
      end
    end
    local marked = setmetatable({ groups = groups }, { __index = row })
    return line(setmetatable({ highlights = { line = function() return marked end } }, { __index = context }), body)
  end
end

-- render-markdown draws a table's bottom border below its last row, and none when the header is all there is.
function M.border_headers()
  local loaded, Render = pcall(require, "render-markdown.render.markdown.table")
  if not loaded or type(Render) ~= "table" or type(Render.run) ~= "function" or type(Render.border_row) ~= "function" then
    return
  end
  local run = Render.run
  function Render:run()
    run(self)
    local data = self.data
    local rows = 0
    self.node:for_each_child(function(child)
      rows = rows + (child.type == "pipe_table_row" and 1 or 0)
    end)
    if rows > 0 or not self.config.border_enabled or not data.layout.valid or not self:border_equal(data.rows[1]) then
      return
    end
    local lines -- Those drawn in place of a delimiter row that is too wide, which hide what is attached to it.
    for _, mark in ipairs(self.marks:get()) do
      lines = mark.replace and mark.start_row == data.delim.start_row and mark.replace or lines
    end
    self:border_row({ node = data.delim }, "below", lines)
  end
end

-- GitHub draws table rows without a first or a last pipe, and Tree-sitter reads them, but render-markdown leaves such a row, and a table
-- whose delimiter row is one, as it is (render-markdown#673). Give its parser the missing pipe, of no width at the row's edge, and draw it as
-- inline text. These are its internals: without one of them, or once it reads such rows itself, nothing changes.
function M.open_tables()
  local found, Parser = pcall(require, "render-markdown.parser.table")
  local loaded, Render = pcall(require, "render-markdown.render.markdown.table")
  local has_env, env = pcall(require, "render-markdown.lib.env")
  if not (found and loaded and has_env and type(Parser) == "table" and type(Render) == "table"
    and type(Parser.row_parts) == "function" and type(Parser.row) == "function" and type(Render.row) == "function" and type(Render.shift) == "function"
    and type(Render.row_fits) == "function" and type(vim.tbl_get(env, "win", "width")) == "function") then
    return
  end
  local row_parts, draw_row, shift, row_fits = Parser.row_parts, Render.row, Render.shift, Render.row_fits

  function Parser:row_parts(node, cell_type)
    if cell_type == "pipe_table_delimiter_cell" then
      self.nvcat_column = node:col()
    end
    local parts = row_parts(self, node, cell_type)
    if parts then
      return parts
    end
    local pipes, cells = {}, {}
    node:for_each_child(function(child)
      if child.type == "|" then
        table.insert(pipes, child)
      elseif child.type == cell_type then
        table.insert(cells, child)
      end
    end)
    if #pipes == 0 or #cells == 0 then
      return nil
    end
    table.sort(pipes)
    table.sort(cells)
    local first, last = cells[1], cells[#cells]
    if first.start_col < pipes[1].start_col then
      -- Below the delimiter row's start, also where the text is indented further.
      local column, start = self.nvcat_column, first.start_col
      local line = vim.api.nvim_buf_get_lines(self.context.buf, node.start_row, node.start_row + 1, false)[1] or ""
      if column and column < start and line:sub(column + 1, start):find("^ +$") then
        start = column
        node.start_col = column
        node.col = function() return column end
      else
        first.nvcat_open = "left"
      end
      table.insert(pipes, 1, { nvcat_missing = true, start_col = start, end_col = start, indented = start < first.start_col })
    end
    if last.end_col > pipes[#pipes].end_col then
      last.nvcat_open = last.nvcat_open and "both" or "right"
      table.insert(pipes, { nvcat_missing = true, start_col = last.end_col, end_col = last.end_col })
    end
    return #pipes == #cells + 1 and { pipes = pipes, cells = cells } or nil
  end

  function Render:row(row)
    if row.nvcat_uneven then
      return -- The table does not fit the screen, and no cell is drawn apart from its text.
    end
    local pipes = row.pipes
    row.pipes = vim.tbl_filter(function(pipe) return not pipe.nvcat_missing end, pipes)
    if #row.pipes < #pipes then
      self.nvcat_highlight = row.node.type == "pipe_table_header" and self.config.head or self.config.row
      if not vim.tbl_contains({ "trimmed", "padded" }, self.config.cell) then -- It shifts no cells then.
        self:shift(row.cells[1].node, "left", 0)
        self:shift(row.cells[#row.cells].node, "right", 0)
      end
    end
    draw_row(self, row)
    row.pipes = pipes
    if pipes[1].indented then
      self.marks:add(self.config, true, row.node.start_row, pipes[1].start_col, {
        priority = 0, virt_text = self:line():text(self.config.border[10], self.nvcat_highlight):get(), virt_text_pos = "inline",
      })
    end
  end

  -- The padding beside a missing pipe and the pipe are one mark: two at the same place would have no certain order.
  function Render:shift(node, side, amount)
    if node.nvcat_open ~= side and node.nvcat_open ~= "both" then
      return shift(self, node, side, amount)
    end
    if amount < 0 then
      shift(self, node, side, amount)
    end
    local line = self:line()
    if side == "left" then
      line:text(self.config.border[10], self.nvcat_highlight):pad(amount)
    else
      line:pad(amount):text(self.config.border[10], self.nvcat_highlight)
    end
    self.marks:add(self.config, true, node.start_row, side == "left" and node.start_col or node.end_col, {
      priority = 0, virt_text = line:get(), virt_text_pos = "inline",
    })
  end

  -- GitHub fills up a row that has fewer cells than the header with empty ones, and leaves out those past it. render-markdown draws a row whose
  -- cells wrap from its cells alone, so have it draw these that way. Not a line without any pipe, which most often is the text below a table.
  local parse_row = Parser.row
  function Parser:row(node, columns)
    local row = parse_row(self, node, columns)
    if row or not self.config.wrap or self.context.conceal.level < 2 then
      return row
    end
    local parts = self:row_parts(node, "pipe_table_cell")
    if not parts then
      return nil
    end
    local count = math.min(#parts.cells, columns)
    self.row_parts = function() -- Of this parser alone, for this call.
      return { pipes = vim.list_slice(parts.pipes, 1, count + 1), cells = vim.list_slice(parts.cells, 1, count) }
    end
    local ok, uneven = pcall(parse_row, self, node, count)
    self.row_parts = nil
    if not ok or not uneven then
      return nil
    end
    local last = uneven.cells[count].node
    for column = count + 1, columns do
      local empty = { type = last.type, text = "", start_row = last.start_row, end_row = last.end_row, start_col = last.end_col, end_col = last.end_col }
      uneven.cells[column] = { node = empty, width = 0, space = { left = 0, right = 0 } }
    end
    uneven.nvcat_uneven = true
    return uneven
  end

  function Render:row_fits(row)
    if row.nvcat_uneven then
      return false
    end
    local missing = #vim.tbl_filter(function(pipe) return pipe.nvcat_missing end, row.pipes)
    if missing == 0 then
      return row_fits(self, row)
    end
    local width = env.win.width
    env.win.width = function(...) return width(...) - missing end -- What the pipes add to the row.
    local ok, fits = pcall(row_fits, self, row)
    env.win.width = width
    return ok and fits
  end
end

-- Whether a line of the buffer could start an HTML block, also one quoted, listed or in another language's comment:
-- no letter before the tag, but for a task's [x]. Wrong only towards true, as for a tag in a code block.
local function may_have_html()
  for _, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    if line:find("^[^%a<]*<[%a/!?]") or line:find("^[^%a<]*%[[xX]%][^%a<]*<[%a/!?]") then
      return true
    end
  end
  return false
end

-- Which injections Neovim looks for in a Markdown document. The installed query combines HTML blocks, and for a query that
-- combines anything Neovim scans the whole document, so that one screen loads every language fenced below it. With no HTML
-- there is nothing to combine, and the scan can keep to the rows asked for. The flag is Neovim's own (0.11 to 0.14), read at
-- each parse; a Neovim without it scans as it likes.
local function limit_injections(limited)
  local query = vim.treesitter.query.get("markdown", "injections")
  if query and M.combined_injections == nil then
    M.combined_injections = query.has_combined_injections == true
  end
  if query and M.combined_injections then
    query.has_combined_injections = not limited
  end
  M.limited_injections = limited and M.combined_injections or false
end

local function has_highlights(lang)
  return parser_loads(lang) and #vim.treesitter.query.get_files(lang, "highlights") > 0
end

-- Highlight a non-Markdown buffer with Tree-sitter when the language has a highlights query,
-- otherwise with Neovim's regex syntax file for the filetype.
-- syntax: "auto" uses Tree-sitter when lang has a highlights query, "regex" always uses Vim's syntax files.
-- A hand-built `log` parser's query captures @log.* groups, which link to nothing, and an editor links them in an
-- ftplugin that nvcat does not load. `default` leaves a theme's own groups alone.
local LOG_LINKS = {
  date = "Identifier", time = "Function", timezone = "Identifier", duration = "Operator", syslog = "Statement",
  ["level.error"] = "ErrorMsg", ["level.warning"] = "WarningMsg", ["level.notice"] = "Exception",
  ["level.info"] = "Repeat", ["level.debug"] = "Debug", ["level.trace"] = "Comment", ["level.success"] = "String",
  string = "String", number = "Number", float = "Float", boolean = "Boolean", null = "Constant", url = "Underlined",
  hash = "Label", path = "Conditional", domain = "Label", reference = "Operator", ["xml.header"] = "Function",
  ["xml.tag"] = "Identifier", ["xml.comment"] = "Comment", ["xml.cdata"] = "String", ["xml.entity"] = "Special",
  separator = "Comment", operator = "Operator", bracket = "Comment",
}

-- :edit has detected the filetype and run its autocommands, most of the time the same one: running them again takes 20 ms.
local function set_filetype(filetype)
  if vim.bo.filetype ~= filetype then
    vim.bo.filetype = filetype
  end
end

-- rows: the first and last the parser has to cover, for a viewport; every row without.
local function highlight(filetype, lang, syntax, rows)
  local start = hrtime()
  set_filetype(filetype)
  start = lap("open: filetype", start)
  local treesitter = syntax ~= "regex" and has_highlights(lang)
  start = lap("open: parser load", start)
  if treesitter then
    if lang == "log" then
      for group, link in pairs(LOG_LINKS) do
        vim.api.nvim_set_hl(0, "@log." .. group, { link = link, default = true })
      end
    end
    vim.treesitter.start(0, lang)
    start = lap("open: treesitter start", start)
    if vim.treesitter.query.get(lang, "highlights") == nil then -- Did not compile (warned); memoized otherwise.
      vim.treesitter.stop(0)
      treesitter = false
    end
  end
  if treesitter then
    -- Parse synchronously, injections included, so the captured screen is fully highlighted.
    vim.treesitter.get_parser(0, lang):parse(rows or true)
    lap("open: parse", start)
    M.engine = "treesitter"
  else
    if vim.treesitter.highlighter.active[vim.api.nvim_get_current_buf()] then
      vim.treesitter.stop(0) -- Started by the filetype's ftplugin, e.g. Neovim's own for Lua.
    end
    vim.cmd("syntax enable")
    vim.bo.syntax = filetype
    lap("open: regex syntax", start)
    M.engine = "syntax"
  end
end

-- Time the parsers and queries Tree-sitter loads for injected languages, which otherwise count as parsing or redraw.
-- Neovim's callers look these functions up in their tables on each call. The primary language has its own phases.
local function attribute_injection_loads(primary)
  M.primary_lang = primary
  if M.attributing then -- A worker opens many documents in one Neovim.
    return
  end
  M.attributing = true
  local loading = false
  local function timed(owner, key)
    local load = owner[key]
    owner[key] = function(lang, ...)
      if loading or lang == M.primary_lang then
        return load(lang, ...)
      end
      loading = true
      local start = hrtime()
      local ok, first, second = pcall(load, lang, ...)
      loading = false
      lap(M.open_done and "frames: neovim injected languages" or "open: injected languages", start)
      if not ok then
        error(first, 0)
      end
      return first, second
    end
  end
  timed(vim.treesitter.language, "add")
  timed(vim.treesitter.query, "get")
end

-- Whether the buffer's file, which Neovim read as latin1 because not all of it is valid UTF-8, is UTF-8 but for some bytes, as
-- a log can be. Read as latin1, every other character of it is garbled; read as UTF-8, only those bytes show, as <ff>.
local ENCODING_SAMPLE = 10 * 1024 * 1024
local function mostly_utf8(path)
  if vim.bo.fileencoding ~= "latin1" then
    return false
  end
  local handle = io.open(path, "rb")
  if not handle then
    return false
  end
  local text = handle:read(ENCODING_SAMPLE) or ""
  handle:close()
  local characters = 0
  for _, sequence in ipairs({ "[\240-\244][\128-\191][\128-\191][\128-\191]", "[\224-\239][\128-\191][\128-\191]",
    "[\194-\223][\128-\191]" }) do
    local found
    text, found = text:gsub(sequence, ".") -- Not removed, which could join the bytes around it to a character.
    characters = characters + found
  end
  local _, invalid = text:gsub("[\128-\255]", "")
  return characters > invalid
end

-- Edit path and highlight it. spec: {filetype, lang} from nvcat, or nil to use Neovim's detection with a
-- Markdown fallback, or {accept} (--filetype auto and any) to use Neovim's detection only for a filetype in accept.
-- syntax: "auto" (default) or "regex"; regex Markdown skips render-markdown.
-- Returns the detected filetype ("" for none) when accept rules it out, before any highlighting.
local function load(path, spec, syntax, rows)
  M.syntax = syntax
  if M.limited_injections then -- By the last document of a worker.
    limit_injections(false)
  end
  M.document = M.one_document
  local start = hrtime()
  vim.api.nvim_cmd({ cmd = "edit", args = { path }, magic = { file = false, bar = false }, mods = { silent = true } }, {})
  M.utf8 = mostly_utf8(path)
  if M.utf8 then
    vim.cmd("silent edit! ++enc=utf-8 ++bad=keep")
  end
  start = lap("open: edit", start)
  if spec == vim.NIL then
    spec = nil
  end
  if spec == nil or spec.accept then
    local detected = vim.filetype.match({ buf = 0, filename = path })
    if spec and not vim.list_contains(spec.accept, detected) then
      lap("open: filetype detection", start)
      return detected or ""
    end
    spec = { filetype = detected or "markdown", lang = vim.treesitter.language.get_lang(detected or "markdown") }
    lap("open: filetype detection", start)
  end
  M.filetype = spec.filetype
  M.lang = spec.lang or spec.filetype
  attribute_injection_loads(M.lang)
  -- render-markdown needs the Markdown parser; without one that loads, show Vim's markdown syntax instead.
  M.rendered = M.filetype == "markdown" and syntax ~= "regex" and parser_loads("markdown")
  if M.filetype == "markdown" and not M.rendered and syntax ~= "regex" then
    syntax = "regex"
    M.syntax = "regex" -- Keeps render-markdown off this buffer (see config.ignore in M.setup).
  end
  if M.rendered then
    start = hrtime()
    set_filetype("markdown")
    start = lap("open: filetype", start)
    if rows and not may_have_html() then
      limit_injections(true)
    end
    vim.treesitter.start(0, "markdown")
    lap("open: treesitter start", start)
    M.engine = "render-markdown"
  else
    highlight(M.filetype, M.lang, syntax, rows)
  end
  M.painted = spec.ansi and M.paint(spec.ansi, 0) or nil
end

-- Show the colors that ansi.py found in the input, from the file of its marks. from: where in the file to go on, 0 at first. Returns
-- where the next call goes on.
local ansi_space = vim.api.nvim_create_namespace("nvcat_ansi")
function M.paint(file, from)
  local handle = assert(io.open(file, "rb"))
  handle:seek("set", from)
  local text = handle:read("*a")
  handle:close()
  text = text:match("^.*\n") or "" -- The process that adds to it may be in the middle of a line.
  local buf = vim.api.nvim_get_current_buf()
  local function color(value)
    if value and value < 0 then -- One of the first 16: the theme's, as in Neovim's own terminal.
      local number = -1 - value
      return vim.g["terminal_color_" .. number] or M.palette[number + 1]
    end
    return value and ("#%06x"):format(value)
  end
  for line in text:gmatch("[^\n]+") do
    local mark = vim.json.decode(line)
    if #mark == 2 then
      local attributes = mark[2]
      attributes.fg, attributes.bg, attributes.sp = color(attributes.fg), color(attributes.bg), color(attributes.sp)
      vim.api.nvim_set_hl(0, "NvcatAnsi" .. mark[1], attributes)
    else
      local row, first, last, number = unpack(mark)
      vim.api.nvim_buf_set_extmark(buf, ansi_space, row, first, {
        end_row = last < 0 and row + 1 or row, end_col = last < 0 and 0 or last, hl_eol = last < 0, hl_group = "NvcatAnsi" .. number,
        strict = false,
      })
    end
  end
  return from + #text
end
-- xterm's, for a theme without terminal_color_0 to terminal_color_15.
M.palette = { "#000000", "#cd0000", "#00cd00", "#cdcd00", "#0000ee", "#cd00cd", "#00cdcd", "#e5e5e5", "#7f7f7f", "#ff0000", "#00ff00",
  "#ffff00", "#5c5cff", "#ff00ff", "#00ffff", "#ffffff" }

-- A worker's clean slate between documents: nothing of the last one stays.
function M.reset()
  M.open_done = false
  M.warnings, reported = {}, {} -- A query or parser that fails again for the next document is reported for that one.
  M.timings = {}
  vim.cmd("silent! %bwipeout!")
end

function M.open(path, line, token, spec, syntax, viewport, display)
  M.token = token
  M.centered, M.centerings, M.links = nil, nil, nil
  M.page_line = nil
  vim.v.errmsg = ""
  -- A few rows more than the screen: the highlighter asks for one or two past it, and would parse those asynchronously.
  local unsupported = load(path, spec, syntax, viewport and {
    math.max(0, line - 2 - (display.center and vim.o.lines or 0)), line + vim.o.lines + 10,
  } or nil)
  if unsupported then
    return { unsupported = unsupported }
  end
  local last = vim.api.nvim_buf_line_count(0)
  assert(line <= last, "Requested line exceeds document length (" .. last .. ")")
  vim.wo.number = display.number == true
  local highlighted = display.highlight ~= vim.NIL and display.highlight or nil
  if highlighted and highlighted <= last then
    M.highlight_line(highlighted)
  end
  vim.api.nvim_win_set_cursor(0, { line, 0 })
  vim.fn.winrestview({ topline = line, leftcol = 0, skipcol = 0 })
  M.first = line
  if display.center then
    M.centered, M.centerings = line, 4 -- No rendering yet to wait for: only the first guess at the view.
    M.center()
    M.first = vim.fn.winsaveview().topline
    M.centerings = 0
  end
  -- Not forced: :edit already scheduled render-markdown's forced Initial update, which runs after this returns
  -- and so sees the view set above. A forced update here would run every handler a second time.
  M.update("Preview", false)
  M.open_done = true
  return vim.api.nvim_get_current_buf()
end

function M.update(event, force)
  M.update_started = hrtime()
  if M.rendered then
    require("render-markdown.core.ui").update(
      vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win(), event, force
    )
  else
    notify_ready(vim.api.nvim_get_current_win())
  end
end

-- Complete output of what is not Markdown goes screen by screen (Renderer.pages). What the screen shows: the first line of
-- this page, the rows above it that the page before had, the rows of the page (its last line is the last one on the screen
-- whole), and the line after it, if any.
function M.page()
  local top, first = vim.fn.line("w0"), M.page_line or 1
  local last = math.max(first, vim.fn.line("w$"))
  local function height(from, to)
    return to < from and 0 or vim.api.nvim_win_text_height(0, { start_row = from - 1, end_row = to - 1 }).all
  end
  return {
    first = first,
    above = height(top, first - 1),
    rows = height(first, last),
    next = last < vim.api.nvim_buf_line_count(0) and last + 1 or nil,
  }
end

-- Lines of the page before that a page starts with, as far as a quarter of the screen and its first line allow. Neovim looks for
-- highlights from the screen's first row, and some depend on the lines above, such as a Haskell function's on its type.
local PAGE_OVERLAP = 5

-- Scroll to the page that starts with a line.
function M.turn_page(token, line)
  M.token = token
  if M.engine == "treesitter" then
    vim.treesitter.get_parser(0, M.lang):parse({ math.max(0, line - 2 - PAGE_OVERLAP), line + vim.o.lines + 10 })
  elseif not M.page_line then
    vim.cmd("syntax sync fromstart") -- As from a screen that shows the document from its first line.
  end
  M.page_line = line
  local top = line
  local function height(from, to)
    return vim.api.nvim_win_text_height(0, { start_row = from - 1, end_row = to - 1 }).all
  end
  local room = math.min(vim.o.lines / 4, vim.o.lines - height(line, line))
  while top > 1 and line - top < PAGE_OVERLAP and height(top - 1, line - 1) <= room do
    top = top - 1
  end
  vim.api.nvim_win_set_cursor(0, { top, 0 })
  vim.fn.winrestview({ topline = top, leftcol = 0, skipcol = 0 })
  M.first = top
  M.update("Page", true)
end

-- The first line that takes more than limit rows, which no screen can show, or nil.
function M.line_over(limit)
  local shortest = vim.api.nvim_win_get_width(0) * limit / 8 -- Bytes: a tab takes up to 8 cells.
  for number, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    if #line > shortest
      and vim.api.nvim_win_text_height(0, { start_row = number - 1, end_row = number - 1 }).all > limit then
      return number
    end
  end
end

function M.resized(token)
  M.token = token
  vim.fn.winrestview({ topline = M.first or 1, leftcol = 0, skipcol = 0 })
  M.update("PreviewResize", true)
end

-- Parse the lines a height is about to be counted over. Neovim 0.14 would parse them one by one as it counts, and each
-- paragraph's new tree drops the index of index_conceal, which then costs lines x trees.
local function parse_ahead(first, rows)
  local active = M.conceal_index == "on" and vim.treesitter.highlighter.active[vim.api.nvim_get_current_buf()]
  if active then
    active.tree:parse(rows and { first, math.min(first + rows, vim.api.nvim_buf_line_count(0)) } or true)
  end
end

-- limit: the most rows worth counting, or nil to count the whole document. Neovim 0.14 (neovim#42370) parses each line
-- it measures, so a viewport counts only a little past the screen. 0.11 has no max_height, and none of that cost.
function M.info(limit)
  local max_height = vim.fn.has("nvim-0.12") == 1 and limit or nil
  local view = vim.fn.winsaveview()
  local namespace = vim.api.nvim_get_namespaces()["render-markdown.nvim"]
  parse_ahead(0, max_height)
  if view.topline > 1 then
    parse_ahead(view.topline - 1, max_height)
  end
  return {
    total_height = vim.api.nvim_win_text_height(0, { max_height = max_height }).all,
    -- Of the virtual lines above the first line, only those shown.
    remaining_height = view.topfill
      + vim.api.nvim_win_text_height(0, { start_row = view.topline - 1, start_vcol = 0, max_height = max_height }).all,
    -- What does not fit above the first line, for which Neovim keeps a row; a view centered on a line is as good as it gets.
    missing_above = M.centered and 0 or math.max(0, (M.above or 0) - view.topfill),
    bottom_line = vim.fn.line("w$"),
    buffer_lines = vim.api.nvim_buf_line_count(0),
    width = vim.api.nvim_win_get_width(0),
    height = vim.api.nvim_win_get_height(0),
    topline = view.topline,
    error = vim.v.errmsg,
    filetype = M.filetype,
    engine = M.engine,
    highlight_index = M.conceal_index,
    extmarks = #vim.api.nvim_buf_get_extmarks(0, namespace, 0, -1, {}),
    normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false }),
    timings = M.timings,
    warnings = M.warnings,
    marks = M.marks,
    callbacks = M.callbacks,
    parse_waits = M.parse_waits,
    render_passes = M.rendered and require("render-markdown.core.ui").get(vim.api.nvim_get_current_buf()).n or nil,
  }
end

-- nvcat --check: compile the highlights and injections queries of each language, and write a JSON report
-- to stdout: languages whose queries compile, those without a parser or a highlights query (shown with regex
-- syntax), and the compile failures (M.warnings).
-- installed: also every parser on the runtimepath, since code fences can inject any of them (slow).
function M.check_queries(langs, installed)
  local report = { ok = {}, no_parser = {}, no_highlights = {} }
  local seen = {}
  for _, lang in ipairs(langs) do
    seen[lang] = true
  end
  for _, file in ipairs(installed and vim.api.nvim_get_runtime_file("parser/*.so", true) or {}) do
    local lang = vim.fn.fnamemodify(file, ":t:r")
    if not seen[lang] then
      seen[lang] = true
      table.insert(langs, lang)
    end
  end
  for _, lang in ipairs(langs) do
    if not pcall(vim.treesitter.language.add, lang) then
      table.insert(report.no_parser, lang)
    elseif #vim.treesitter.query.get_files(lang, "highlights") == 0 then
      table.insert(report.no_highlights, lang)
    else
      local before = #M.warnings
      vim.treesitter.query.get(lang, "highlights")
      vim.treesitter.query.get(lang, "injections")
      if #M.warnings == before then
        table.insert(report.ok, lang)
      end
    end
  end
  report.warnings = M.warnings
  io.stdout:write(vim.json.encode(report))
end

-- What tells a change of the file: its inode, size and modification time.
local function signature(path)
  local stat = vim.uv.fs_stat(path)
  return stat and table.concat({ stat.ino, stat.size, stat.mtime.sec, stat.mtime.nsec }, ":") or nil
end

-- Keys that change the buffer, in normal mode and in visual mode: the pager maps them to nothing.
M.EDITING_KEYS = {
  normal = { "i", "I", "a", "A", "o", "O", "x", "X", "s", "S", "c", "C", "r", "R", "p", "P", "J", "d", "D", ".",
    "~", "U", "<Del>", "<Insert>", "<C-a>", "<C-x>", "<", ">", "=", "!", "&", "gi", "gI", "gJ", "gp", "gP", "gr", "gR",
    "g~", "gu", "gU", "g?", "g&" },
  visual = { "c", "C", "d", "D", "x", "X", "s", "S", "r", "R", "p", "P", "J", "u", "U", "~", "<", ">", "=", "!",
    "I", "A", "<Del>", "<C-a>", "<C-x>", "gJ", "g?", "g<C-a>", "g<C-x>" },
}

-- Add to the document what nvcat goes on writing to its file: input from a pipe whose writer is not done. ansi: the file of its marks,
-- of which nvcat writes those of a line before the line. As when following, the view stays at the end while the cursor is there.
function M.stream(path, ansi)
  local buf = vim.api.nvim_get_current_buf()
  local position = vim.fn.wordcount().bytes
  local handle = assert(io.open(path, "rb"))
  position = handle:seek("end") < position and 0 or position
  handle:seek("set", position)
  local timer = vim.uv.new_timer()
  timer:start(50, 100, vim.schedule_wrap(function()
    if vim.api.nvim_get_current_buf() ~= buf then
      return -- The list of keys is open.
    end
    handle:seek("set", position)
    local text = (handle:read("*a") or ""):match("^.*\n") -- nvcat ends the last line when the writer has not.
    if not text then
      return
    end
    position = position + #text
    local last = vim.api.nvim_buf_line_count(buf)
    local at_end = last > 1 and vim.api.nvim_win_get_cursor(0)[1] == last
    local lines = vim.split(text, "\n", { plain = true })
    lines[#lines] = nil
    for i, line in ipairs(lines) do
      lines[i] = line:gsub("%z", "\n") -- As Neovim keeps a NUL in a line.
    end
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, last, last, false, lines)
    vim.bo[buf].modifiable = false
    vim.bo[buf].modified = false
    if ansi then
      M.painted = M.paint(ansi, M.painted)
    end
    if M.rendered then
      require("render-markdown.api").render({ buf = buf, win = vim.api.nvim_get_current_win(), event = "Pager" })
    end
    if at_end then
      vim.cmd("normal! G")
    end
    if M.ui then
      M.ui.refresh()
    end
  end))
end

-- What M has about the document shown; with several, each has its own.
local DOCUMENT_FIELDS = { "filetype", "lang", "syntax", "rendered", "engine", "signature", "utf8" }

-- Open a document of the pager in a buffer of its own: {path, name, filetype, syntax, file} from nvcat's page_nvim().
local function open_document(document)
  local detected = load(document.path, document.filetype, document.syntax)
  if detected then
    -- --filetype auto or any leaves this one to bat, which cannot take over here: show it as Vim does.
    M.filetype = detected ~= "" and detected or "text"
    M.lang = vim.treesitter.language.get_lang(M.filetype) or M.filetype
    M.rendered = false
    highlight(M.filetype, M.lang, document.syntax)
  end
  if M.rendered then
    -- render-markdown renders from a scheduled callback, which would run after Neovim has drawn the raw text
    -- once. Process events until its on.render fires, so the first screen is the rendered one; this runs from
    -- -c, before the first draw. After the timeout the raw text shows briefly and renders when it can.
    M.pager_rendered = false
    M.first_fill = nil
    require("render-markdown.api").render({
      buf = vim.api.nvim_get_current_buf(), win = vim.api.nvim_get_current_win(), event = "Pager",
    })
    vim.wait(1000, function() return M.pager_rendered end, 5)
  end
  vim.bo.modifiable = false
  vim.bo.modified = false
  M.signature = signature(document.path)
  document.buf = vim.api.nvim_get_current_buf()
end

-- The current buffer's own mappings: {mode, lhs} joined -> mapping.
local function buffer_keys()
  local keys = {}
  for _, mode in ipairs({ "n", "x", "o" }) do
    for _, key in ipairs(vim.api.nvim_buf_get_keymap(0, mode)) do
      keys[mode .. key.lhs] = { mode = mode, key = key }
    end
  end
  return keys
end

-- Give the current buffer mappings that buffer_keys() returned for another.
local function set_buffer_keys(keys)
  for _, entry in pairs(keys) do
    local key = entry.key
    vim.api.nvim_buf_set_keymap(0, entry.mode, key.lhs, key.rhs or "", {
      callback = key.callback, desc = key.desc, expr = key.expr == 1, noremap = key.noremap == 1,
      nowait = key.nowait == 1, silent = key.silent == 1, script = key.script == 1,
      replace_keycodes = key.expr == 1 and key.replace_keycodes == 1 or nil,
    })
  end
end

-- gx: Neovim's own finds the link and calls vim.ui.open(), but a browser started from here would run in nvcat's sandbox, with
-- its temporary XDG directories. So write the url to the pipe that nvcat's process outside the sandbox reads (edit_loop()).
local function open_links(pipe, schemes)
  local opened = {} -- By this gx, which can find one link twice.
  local function say(text)
    local room = vim.o.columns - 12 -- 'showcmd' takes the rest; a longer message would wait for a key.
    if vim.fn.strdisplaywidth(text) > room then
      text = vim.fn.strcharpart(text, 0, room - 1) .. "…"
    end
    vim.api.nvim_echo({ { text } }, false, {})
  end
  vim.ui.open = function(url)
    local target = link_target(url, schemes)
    if not target then
      if not next(opened) then
        say("nvcat: not a link that gx may open (link_schemes): " .. url:gsub("[%c\127-\255]", "?"))
      end
    elseif not opened[target] then
      if not next(opened) then
        vim.schedule(function() opened = {} end)
      end
      opened[target] = true
      local descriptor = pipe and vim.uv.fs_open(pipe, "w", 0)
      if descriptor then
        vim.uv.fs_write(descriptor, target .. "\n")
        vim.uv.fs_close(descriptor)
        say("nvcat: opening " .. target)
      else
        say("nvcat: xdg-open is not installed")
      end
    end
  end
end

-- After :nohlsearch, which fires no event of its own.
function M.search_cleared()
  if M.ui then
    M.ui.refresh()
  end
  if M.rendered then
    require("render-markdown.core.ui").update(vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win(), "Pager", false)
  end
end

-- Built-in pager: the documents in this Neovim, attached to the user's terminal. session, from nvcat's page_nvim():
-- {paths, documents, follow, view, display, edit, links}. Keys follow less where Neovim's own would edit the buffer.
function M.pager(session)
  vim.o.shortmess = vim.o.shortmess .. "IF"
  -- The cursor stays in the middle of the screen, so that scrolling moves the text in both directions at once.
  vim.o.scrolloff = 999
  -- A g waits for the key after it, as it does without mappings: after 'timeoutlen', gu would be the command that edits, not the mapping
  -- to nothing. Escape sequences have a time of their own, 'ttimeoutlen'.
  vim.o.timeout = false
  M.following = session.follow -- Read by M.setup: --follow keeps asynchronous parsing.
  M.setup(nil, session.paths)
  local view = session.view ~= vim.NIL and session.view or nil
  local documents, index = session.documents, view and view.index or 1
  local document = documents[index]
  for i, saved in ipairs(view and view.views or {}) do
    documents[i].view = saved ~= vim.NIL and saved or nil
  end
  open_document(document)
  local own_keys = buffer_keys() -- An ftplugin's, which are not for the other files.
  -- Keys with a description are listed by Ctrl-/, one line for each description, in this order.
  local descriptions = {}
  local map = function(lhs, rhs, desc)
    vim.keymap.set("n", lhs, rhs, { buffer = true, nowait = true, silent = true, desc = desc })
    if desc and not vim.list_contains(descriptions, desc) then
      descriptions[#descriptions + 1] = desc
    end
  end
  map("q", "<Cmd>qa!<CR>", "Quit")
  map("<C-d>", "<Cmd>qa!<CR>", "Quit")
  map("<M-{>", "<Cmd>qa!<CR>", "Quit")
  map("<Space>", "<C-f>", "Page down")
  map("f", "<C-f>", "Page down")
  map("b", "<C-b>", "Page up")
  map("u", "<C-u>", "Half a page up")
  descriptions[#descriptions + 1] = "Command line"
  vim.keymap.set("n", ";", ":", { buffer = true, nowait = true, desc = "Command line" }) -- Not silent, which would leave the command line undrawn.
  map("<Esc>", "<Cmd>nohlsearch<Bar>lua nvcat.search_cleared()<CR>", "Clear search highlights")
  map("<M-w>", function()
    vim.wo.wrap = not vim.wo.wrap
  end, "Wrapping on or off")
  -- Set window options, which Neovim keeps for each buffer that a window shows.
  local function set_window(options)
    local changed = vim.wo.number ~= options.number
    for name, value in pairs(options) do
      vim.wo[name] = value
    end
    if changed and M.rendered then -- Tables and full-width blocks fit the text's width, which has changed.
      require("render-markdown.api").render({
        buf = vim.api.nvim_get_current_buf(), win = vim.api.nvim_get_current_win(), event = "Pager",
      })
    end
  end
  -- Relative numbers, with the line's own at the cursor, in CursorLineNr. That color needs 'cursorline', here for the
  -- number alone unless pager_init highlights the line.
  local number_only = false
  local function set_numbers(on)
    local options = { number = on, relativenumber = on }
    if on and not vim.wo.cursorline then
      number_only, options.cursorline, options.cursorlineopt = true, true, "number"
    elseif not on and number_only then
      number_only, options.cursorline = false, false
    end
    set_window(options)
  end
  map("<M-n>", function()
    set_numbers(not vim.wo.number)
  end, "Line numbers on or off")
  -- The status line and scrollbar (pager_ui.lua), before pager_init so that it can change their colors.
  local display = session.display ~= vim.NIL and session.display or nil
  if display then
    M.ui = dofile(session.paths.root .. "/pager_ui.lua").setup(display, document, index, #documents)
    map("<M-s>", M.ui.toggle_statusline, "Status line on or off")
    map("<M-b>", M.ui.toggle_scrollbar, "Scrollbar on or off")
    for _, lhs in ipairs(M.ui.LIST_KEYS) do
      map(lhs, function()
        M.ui.keys(M.pager_keys)
      end, "This list")
    end
  end
  -- Keys that would change the buffer do nothing, rather than say that it cannot be changed.
  for _, lhs in ipairs(M.EDITING_KEYS.normal) do
    map(lhs, "<Nop>")
  end
  for _, lhs in ipairs(M.EDITING_KEYS.visual) do
    vim.keymap.set("x", lhs, "<Nop>", { buffer = true, nowait = true, silent = true })
  end
  -- A register of this Neovim is gone when it quits, so what is yanked without naming one also goes to the clipboard.
  -- Not with 'clipboard', which turns off Neovim's own choice of OSC 52 where there is no clipboard tool.
  vim.api.nvim_create_autocmd("TextYankPost", {
    group = vim.api.nvim_create_augroup("nvcat_clipboard", {}),
    callback = function()
      local event = vim.v.event
      if event.operator == "y" and event.regname == "" and vim.fn.has("clipboard") == 1 then
        vim.fn.setreg("+", event.regcontents, event.regtype)
      end
      if M.ui then
        M.ui.pulse()
      end
    end,
  })
  open_links(session.links ~= vim.NIL and session.links or nil, session.paths.link_schemes)
  -- After the keys, so that its mappings win. It is the user's code: a failure must not cost them the document.
  local init_error
  if session.paths.pager_init then
    local ok, problem = pcall(function()
      dofile(session.paths.pager_init).apply()
    end)
    -- One line, without the directories, so that the error itself fits the width.
    init_error = not ok and tostring(problem):gsub("\n.*", ""):gsub("^.-([^/]+:%d+:)", "%1") or nil
  end
  if #M.warnings > 0 or init_error then
    -- One line that fits the screen: a longer message would stop at "Press ENTER" before the document is seen.
    -- The full text is in nvcat --check.
    local failed = {}
    for _, warning in ipairs(M.warnings) do
      failed[#failed + 1] = warning:match("^(.- query) failed") or warning:match("^(%S+ parser) failed") or warning
    end
    local parts = {}
    if #failed > 0 then
      parts[1] = ("%s failed (details: nvcat --check)"):format(table.concat(failed, ", "))
    end
    if init_error then
      parts[#parts + 1] = "pager_init: " .. init_error
    end
    local message = "nvcat: " .. table.concat(parts, "; ")
    -- Echoed during startup, before the first screen, even one line waits for a key; echo after VimEnter.
    vim.api.nvim_create_autocmd("VimEnter", { once = true, callback = vim.schedule_wrap(function()
      -- 'showcmd' keeps the last 11 columns: a message reaching into them waits for a key too.
      local room = vim.o.columns - 12
      if vim.fn.strdisplaywidth(message) > room then
        message = vim.fn.strcharpart(message, 0, room - 1) .. "…"
      end
      vim.api.nvim_echo({ { message, "WarningMsg" } }, true, {})
    end) })
  end
  local function restore_view(saved)
    vim.fn.winrestview({ lnum = math.min(saved.line, vim.api.nvim_buf_line_count(0)), topline = saved.top })
    M.show_first()
  end
  local function save_view()
    local saved = vim.fn.winsaveview()
    document.view = { line = saved.lnum, top = saved.topline, tail = M.tail ~= nil }
  end
  if display and display.number then
    set_window({ number = true })
  end
  local highlighted = display and display.highlight ~= vim.NIL and display.highlight or nil
  if highlighted and highlighted <= vim.api.nvim_buf_line_count(0) then
    M.highlight_line(highlighted)
    if not view then
      vim.api.nvim_win_set_cursor(0, { highlighted, 0 })
    end
  end
  if view then -- Back from Ctrl-e's editor: where the pager was.
    vim.wo.wrap = view.wrap
    if view.numbers and not (display and display.number) then
      set_numbers(true)
    end
    restore_view(view)
  end
  -- Back at the top, as with gg. Not on the way down, where Ctrl-e scrolls those lines away first.
  vim.api.nvim_create_autocmd("WinScrolled", { group = vim.api.nvim_create_augroup("nvcat_first", {}), callback = function()
    local change = vim.v.event[tostring(vim.api.nvim_get_current_win())]
    if M.rendered and change and change.topline < 0 then
      M.show_first()
    end
  end })
  -- Ctrl-o: quit, and nvcat prints the document as --cat does.
  map("<C-o>", "<Cmd>cquit 100<CR>", #documents > 1 and "Quit and print all the files" or "Quit and print the file")
  -- Write what nvcat is to know when the pager quits: which document is shown, and the view of each.
  local function report_view()
    save_view()
    local views = {}
    for i, other in ipairs(documents) do
      views[i] = other.view or vim.NIL
    end
    vim.fn.writefile({ vim.json.encode(vim.tbl_extend("error", document.view, {
      wrap = vim.wo.wrap, numbers = vim.wo.number, index = index, views = views,
    })) }, session.edit)
  end
  -- :w: quit, and nvcat prints the document shown, as --cat does. An abbreviation, since Neovim refuses to write a
  -- readonly buffer before any autocommand could take over. Only for a w alone: not in a search, a range or another command.
  vim.api.nvim_create_user_command("NvcatPrint", function()
    if #documents == 1 then
      vim.cmd("cquit 100")
    end
    report_view()
    vim.cmd("cquit 102")
  end, { bang = true, desc = "Quit and print the file shown" })
  vim.cmd([[cnoreabbrev <expr> w getcmdtype() == ":" && getcmdline() ==# "w" ? "NvcatPrint" : "w"]])
  -- Ctrl-e: quit, and nvcat opens the file in the editor, then pages it again at this view.
  map("<C-e>", function()
    if not document.file or not session.edit or session.edit == vim.NIL then
      vim.api.nvim_echo({ { "nvcat: nothing to edit: the document came from stdin" } }, false, {})
      return
    end
    report_view()
    vim.cmd("cquit 101")
  end, "Edit the file, then come back")
  if session.follow then
    M.tail = M.follow(document.path)
  end
  if session.streamed then
    M.stream(document.path, document.filetype ~= vim.NIL and document.filetype.ansi or nil)
  end
  map("F", "G", "To the end; follow again") -- less: follow again.
  -- Alt-f starts or stops following the file, as --follow does; stdin was read once, so there is nothing to follow.
  map("<M-f>", function()
    local message
    if not document.file then
      message = "nvcat: tail needs a file, not stdin"
    elseif M.tail then
      M.tail.stop()
      M.tail = nil
      message = "nvcat: tail off"
    else
      M.tail = M.follow(document.path)
      message = "nvcat: tail on"
    end
    -- A status line shows it already; and a message after the reload would wait for Enter, below a status line.
    if document.file and M.ui and vim.o.laststatus ~= 0 then
      M.ui.refresh()
    else
      vim.api.nvim_echo({ { message } }, false, {})
    end
  end, "Follow the file as it grows, on or off")
  -- What Ctrl-/ lists: nvcat's keys by description, then pager_init's by theirs, or by what they run.
  local function list_keys()
    local keys, others = {}, {}
    for name, entry in pairs(buffer_keys()) do
      local key = entry.key
      local rhs = key.rhs or ""
      if entry.mode == "n" and not vim.deep_equal(entry, own_keys[name]) and (key.callback or (rhs ~= "" and rhs ~= "<Nop>")) then
        local text = key.desc or (key.callback and "A function of pager_init's") or rhs:gsub("^<Plug>%(?(.-)%)?$", "%1")
        if not keys[text] then
          keys[text] = {}
          if not vim.list_contains(descriptions, text) then
            others[#others + 1] = text
          end
        end
        table.insert(keys[text], key.lhs)
      end
    end
    table.sort(others)
    M.pager_keys = { nvcat = {}, pager_init = {} }
    for _, text in ipairs(descriptions) do
      if keys[text] then
        table.insert(M.pager_keys.nvcat, { keys = keys[text], text = text })
      end
    end
    for _, text in ipairs(others) do
      table.insert(M.pager_keys.pager_init, { keys = keys[text], text = text })
    end
  end
  if #documents == 1 then
    list_keys()
    return
  end
  -- Several files: L and H show the next and the previous one, round the ends. Each opens when it is first shown, and
  -- keeps its place. Only the one shown is followed: Alt-f's following stops when it is left and goes on when it is back.
  local keys
  local function turn(step)
    save_view()
    if M.tail then
      M.tail.stop()
      M.tail = nil
    end
    for _, field in ipairs(DOCUMENT_FIELDS) do
      document[field .. "_shown"] = M[field]
    end
    local options = {}
    for _, name in ipairs({ "wrap", "number", "relativenumber", "cursorline", "cursorlineopt" }) do
      options[name] = vim.wo[name]
    end
    index = (index - 1 + step) % #documents + 1
    document = documents[index]
    if document.buf and vim.api.nvim_buf_is_valid(document.buf) then
      vim.api.nvim_set_current_buf(document.buf)
      for _, field in ipairs(DOCUMENT_FIELDS) do
        M[field] = document[field .. "_shown"]
      end
    else
      open_document(document)
      set_buffer_keys(keys)
    end
    set_window(options)
    if document.view then
      restore_view(document.view)
      if document.view.tail then
        M.tail = M.follow(document.path)
      end
    end
    if M.ui then
      M.ui.show(document, index)
    end
    if not M.ui or vim.o.laststatus == 0 then
      vim.api.nvim_echo({ { ("%s (%d/%d)"):format(document.name, index, #documents) } }, false, {})
    end
  end
  local next_key, previous_key = function() turn(vim.v.count1) end, function() turn(-vim.v.count1) end
  local mapped = buffer_keys()
  for _, turning in ipairs({ { "L", next_key, "Next file" }, { "H", previous_key, "Previous file" } }) do
    local name = "n" .. turning[1]
    if not mapped[name] or vim.deep_equal(mapped[name], own_keys[name]) then -- Not pager_init's own.
      map(unpack(turning))
    end
  end
  list_keys()
  -- The keys of the first file's buffer, pager_init's too, for the others: they are set for a buffer, and pager_init runs once.
  keys = {}
  for name, entry in pairs(buffer_keys()) do
    if not vim.deep_equal(entry, own_keys[name]) then
      keys[name] = entry
    end
  end
end

-- Follow mode (--follow, Alt-f): reload the file when it changes, like less +F or tail -f. While the cursor is on
-- the last line the view stays at the end; moving up pauses that, and G or F resumes it. An inotify watch reacts
-- at once and a one-second poll covers filesystems without events and a file that was replaced or removed.
-- M.signature is the file as the buffer shows it, so a change made before following started is reloaded too.
-- Returns {stop = function}.
function M.follow(path)
  local buf, win = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win()
  local following = true
  local stopped = false -- What an event has queued still runs after stop(), when another document may be shown.
  vim.cmd("normal! G")
  local moved = vim.api.nvim_create_autocmd("CursorMoved", { buffer = buf, callback = function()
    following = vim.api.nvim_win_get_cursor(win)[1] == vim.api.nvim_buf_line_count(buf)
  end })

  local watcher
  local function reload()
    if stopped then
      return
    end
    local current = signature(path)
    if current == nil or current == M.signature then
      return -- Removed (wait for it to come back) or unchanged.
    end
    if vim.api.nvim_get_current_win() ~= win then
      return -- The list of keys is open: the timer reloads the file once it is closed.
    end
    M.signature = current
    local view = vim.fn.winsaveview()
    vim.bo[buf].modifiable = true
    vim.cmd(M.utf8 and "silent edit! ++enc=utf-8 ++bad=keep" or "silent edit!")
    if not M.utf8 and mostly_utf8(path) then -- The first such byte has just been written.
      M.utf8 = true
      vim.cmd("silent edit! ++enc=utf-8 ++bad=keep")
    end
    -- :edit! leaves a non-Markdown buffer on the filetype's regex syntax, which would change its colors
    if not M.rendered then
      highlight(M.filetype, M.lang, M.syntax)
    end
    vim.bo[buf].modifiable = false
    vim.bo[buf].modified = false
    -- render-markdown re-renders after :edit! by itself (pager.bats checks the reloaded screen).
    if following then
      vim.cmd("normal! G")
    else
      vim.fn.winrestview(view)
    end
  end

  local function watch()
    if stopped then
      return
    end
    if watcher then
      watcher:close()
    end
    watcher = vim.uv.new_fs_event()
    -- A rename or replacement leaves the watch on the old file: watch the path again after each event.
    watcher:start(path, {}, vim.schedule_wrap(function()
      reload()
      watch()
    end))
  end
  watch()
  local timer = vim.uv.new_timer()
  timer:start(1000, 1000, vim.schedule_wrap(function()
    if not stopped and signature(path) ~= M.signature then
      reload()
      watch()
    end
  end))
  reload()
  return { stop = function()
    stopped = true
    watcher:close()
    timer:stop()
    timer:close()
    vim.api.nvim_del_autocmd(moved)
  end }
end
