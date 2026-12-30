-- Run with:
--   nvim --headless -u NONE -i NONE -l scripts/test-inline-rows.lua
--
-- Tall inline formulas on a real screen. A Neovim TUI runs in a PTY, formulas are placed through the
-- placement layer, and the image cells are read back from the screen: every formula must be drawn as
-- one whole rectangle, whatever is in front of it and wherever the line wraps. The terminal and the
-- tracker are replaced, so neither graphics support nor the render service is needed.

local WIDTH, HEIGHT = 60, 40

local function child_source(root)
  return ([[
local root = %q
vim.opt.runtimepath:append(root)
vim.o.termguicolors, vim.o.number, vim.o.laststatus = true, true, 0
vim.o.swapfile, vim.o.more, vim.o.ruler, vim.o.showcmd = false, false, false, false
vim.o.conceallevel, vim.o.concealcursor = 2, "n"
vim.o.display = "lastline"

package.loaded["math-conceal.image.terminal"] = {
  place_image = function() return true end,
  delete_placement = function() end,
}
local ids = vim.api.nvim_create_namespace("test.formulas")
package.loaded["math-conceal.image.tracker"] = {
  source_line = function(buf, row) return vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or "" end,
  track_ref_key = function(ref) return tostring(ref.track_id) end,
}
package.loaded["math-conceal.image.track-view"] = {
  for_ref = function(ref)
    local mark = vim.api.nvim_buf_get_extmark_by_id(ref.bufnr, ids, ref.track_id, { details = true })
    if mark[1] == nil or mark[3].invalid then return nil end
    return { row = mark[1], col = mark[2], end_row = mark[3].end_row, end_col = mark[3].end_col }
  end,
}
local placement = require("math-conceal.image.placement")
local codes = require("math-conceal.image.kitty-codes")
local links = vim.api.nvim_create_namespace("test.links")
local win = vim.api.nvim_get_current_win()
local formulas = {}

function _G.refresh()
  placement.reconcile_window(win, {})
end
vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "ModeChanged" }, {
  callback = function() vim.schedule(refresh) end,
})

-- Lines hold `<id:cols:rows>` for a formula. Link targets and backticks are hidden.
function _G.show(lines)
  local buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_win_set_buf(win, buf)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.api.nvim__ns_set(links, { wins = { win } })
  formulas = {}
  local upsert = {}
  for row, line in ipairs(lines) do
    for from, id, cols, rows, to in line:gmatch("()<(%%d+):(%%d+):(%%d+)>()") do
      id, cols, rows = tonumber(id), tonumber(cols), tonumber(rows)
      vim.api.nvim_buf_set_extmark(buf, ids, row - 1, from - 1, {
        id = id, end_row = row - 1, end_col = to - 1, invalidate = true, undo_restore = false,
      })
      formulas[id] = { cols = cols, rows = rows }
      upsert[tostring(id)] = {
        state = "ready", ref = { bufnr = buf, track_id = id }, realization_key = "r" .. id,
        image_id = 1000 + id, natural_grid = { cols = cols, rows = rows }, display_kind = "inline",
      }
    end
    for from, to in line:gmatch("%%]()%%(.-%%)()") do
      vim.api.nvim_buf_set_extmark(buf, links, row - 1, from - 1, { end_col = to - 1, conceal = "" })
    end
    for from in line:gmatch("()`") do
      vim.api.nvim_buf_set_extmark(buf, links, row - 1, from - 1, { end_col = from, conceal = "" })
    end
  end
  placement.reconcile_window(win, { upsert = upsert })
end

local index = {}
for i, mark in ipairs(codes.diacritics) do index[vim.fn.char2nr(mark)] = i end

-- Image cells on the screen, by image: { { screen row, screen column, image row, image column } }.
function _G.scan()
  vim.cmd("redraw!")
  local out = {}
  for id in pairs(formulas) do out[tostring(id)] = {} end
  local by_color = {}
  for id in pairs(formulas) do by_color[1000 + id] = tostring(id) end
  for row = 1, vim.o.lines do
    for col = 1, vim.o.columns do
      local text = vim.fn.screenstring(row, col)
      if vim.startswith(text, codes.placeholder) then
        local marks = vim.fn.str2list(text:sub(#codes.placeholder + 1))
        local attr = vim.api.nvim__inspect_cell(1, row - 1, col - 1)[2] or {}
        local id = by_color[attr.foreground]
        if id then table.insert(out[id], { row, col, index[marks[1] ], index[marks[2] ] }) end
      end
    end
  end
  return out
end

vim.api.nvim_create_autocmd("VimEnter", { callback = function() _G.ready = true end })

function _G.where()
  local cursor, view = vim.api.nvim_win_get_cursor(win), vim.fn.winsaveview()
  return { cursor[1], cursor[2], vim.fn.winline(), vim.fn.wincol(), view.curswant }
end
function _G.mark_ids()
  local name = "math-conceal.image.placement.surface." .. vim.api.nvim_get_current_buf() .. "." .. win
  local ns = vim.api.nvim_get_namespaces()[name]
  local ids = {}
  for _, mark in ipairs(ns and vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {}) or {}) do ids[#ids + 1] = mark[1] end
  table.sort(ids)
  return ids
end
]]):format(root)
end

local root = vim.env.MC_REPO or vim.fn.getcwd()
if vim.fn.has("nvim-0.13") == 0 then
  print("inline-rows-skipped")
  return
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
local init, socket = dir .. "/init.lua", dir .. "/nvim.sock"
vim.fn.writefile(vim.split(child_source(root), "\n"), init)
local job = vim.fn.jobstart({ vim.v.progpath, "-u", init, "-i", "NONE", "--listen", socket }, {
  pty = true,
  width = WIDTH,
  height = HEIGHT,
  env = { TERM = "xterm-256color" },
})
assert(
  vim.wait(5000, function()
    return vim.uv.fs_stat(socket) ~= nil
  end, 20),
  "child Neovim did not start"
)
local channel = vim.fn.sockconnect("pipe", socket, { rpc = true })

local function lua(code, ...)
  return vim.rpcrequest(channel, "nvim_exec_lua", code, { ... })
end
assert(
  vim.wait(5000, function()
    local ready, value = pcall(lua, "return _G.ready == true")
    return ready and value
  end, 20),
  "child Neovim did not load its config"
)

local function settle()
  -- Rows are corrected after a redraw, so redraw until nothing is pending.
  for _ = 1, 3 do
    lua("vim.cmd.redraw()")
    vim.uv.sleep(4)
  end
end
local function press(keys)
  vim.rpcrequest(channel, "nvim_input", keys)
  vim.uv.sleep(12)
  settle()
end
local function screen()
  return table.concat(
    lua([[
      local out = {}
      for row = 1, vim.o.lines do
        local line = {}
        for col = 1, vim.o.columns do line[col] = vim.fn.strcharpart(vim.fn.screenstring(row, col), 0, 1) end
        out[row] = table.concat(line)
      end
      return out
    ]]),
    "\n"
  )
end

local failures = {}
local function fail(label, message)
  failures[#failures + 1] = label .. ": " .. message
  if #failures <= (tonumber(vim.env.MC_SHOW) or 3) then
    io.stderr:write(label .. ": " .. message .. "\n" .. screen() .. "\n")
  end
end

---Every formula in `sizes` must be one whole rectangle of its image.
local function check(label, sizes)
  -- New highlight groups only show up in the inspected cells on the second redraw.
  lua("scan()")
  local cells = lua("return scan()")
  for id, size in pairs(sizes) do
    local found = cells[tostring(id)] or {}
    if #found ~= size[1] * size[2] then
      return fail(label, ("formula %d has %d of %d cells"):format(id, #found, size[1] * size[2]))
    end
    local top, left = found[1][1] - found[1][3], found[1][2] - found[1][4]
    for _, cell in ipairs(found) do
      if cell[1] - cell[3] ~= top or cell[2] - cell[4] ~= left then
        return fail(label, ("formula %d is torn at screen row %d"):format(id, cell[1]))
      end
    end
  end
end

---In a scrolled window: the rows of a formula between the window edges must all be there.
local function check_visible(label, sizes, height)
  lua("scan()")
  local cells = lua("return scan()")
  for id, size in pairs(sizes) do
    local found = cells[tostring(id)] or {}
    if #found > 0 then
      local top, left = found[1][1] - found[1][3], found[1][2] - found[1][4]
      local expected = 0
      for image_row = 1, size[2] do
        expected = expected + ((top + image_row >= 1 and top + image_row <= height) and size[1] or 0)
      end
      if #found ~= expected then
        return fail(label, ("formula %d shows %d of %d cells"):format(id, #found, expected))
      end
      for _, cell in ipairs(found) do
        if cell[1] - cell[3] ~= top or cell[2] - cell[4] ~= left then
          return fail(label, ("formula %d is torn at screen row %d"):format(id, cell[1]))
        end
      end
    end
  end
end

---Formulas of the lines that hold a tall one. Other lines are left as they are.
local function sizes_of(lines)
  local sizes = {}
  for _, line in ipairs(lines) do
    local found, tall = {}, false
    for id, cols, rows in line:gmatch("<(%d+):(%d+):(%d+)>") do
      found[tonumber(id)] = { tonumber(cols), tonumber(rows) }
      tall = tall or tonumber(rows) > 1
    end
    sizes = tall and vim.tbl_extend("error", sizes, found) or sizes
  end
  return sizes
end

local function run()
  local wrapped = {
    "start",
    "alpha beta gamma <1:4:3> delta [epsilon](https://example.com/hidden/target) zeta eta theta iota "
      .. "kappa <2:6:3> lambda <3:3:1> mu nu xi omicron pi rho sigma tau <4:5:5> upsilon phi chi psi omega.",
    "end",
  }
  lua("show(...)", wrapped)
  settle()
  check("wrapped", sizes_of(wrapped))

  -- `gj` and `gk` pass the filled rows in one step each and keep their column.
  for _, motion in ipairs({
    { "gj", { 1, 3 }, 3 },
    { "gk", { 3, 2 }, 1 },
    { "gj", { 1, 0 }, 3 },
    { "gk", { 3, 0 }, 1 },
  }) do
    local key, from, last = motion[1], motion[2], motion[3]
    lua("vim.api.nvim_win_set_cursor(0, ...)", from)
    settle()
    local rows = {}
    for _ = 1, 12 do
      press(key)
      local at = lua("return where()")
      rows[#rows + 1] = at[3]
      if at[1] == last then
        break
      end
      if #rows > 1 and at[3] == rows[#rows - 1] then
        fail(key, "stuck on screen row " .. at[3])
      end
    end
    if lua("return where()")[1] ~= last then
      fail(key, "did not cross the line: " .. table.concat(rows, " "))
    end
    if #rows > 4 then
      fail(key, "stopped on filled rows: " .. table.concat(rows, " "))
    end
  end

  -- Edits in front of a formula, and undoing them.
  lua("vim.api.nvim_win_set_cursor(0, { 2, 0 }); vim.bo.undolevels = vim.bo.undolevels")
  settle()
  local before = #lua("return mark_ids()")
  for _, keys in ipairs({ "iwide ", "中文字", "<BS><BS>", "more words here ", "<Esc>" }) do
    press(keys)
    if keys == "<Esc>" then
      check("edited", sizes_of(wrapped))
    end
  end
  press("u")
  check("undone", sizes_of(wrapped))
  if #lua("return mark_ids()") ~= before then
    fail("undone", "marks were left behind")
  end

  -- Formulas in one row share their rows; the first line has no virtual lines above it.
  local first = { "<1:5:3> and <2:4:5> with <3:3:3>", "", "tail" }
  lua("show(...)", first)
  press("G")
  check("first line", sizes_of(first))
  local height = lua("return vim.api.nvim_win_text_height(0, { start_row = 0, end_row = 1 }).all")
  if height ~= 6 then
    fail("first line", "takes " .. height - 1 .. " rows instead of 5")
  end

  -- Without 'wrap', and when wider than the window, a formula is shrunk into its text row.
  lua("vim.wo.wrap = false")
  lua("show(...)", { "head", "one <1:6:3> two", "tail" })
  settle()
  check("nowrap", { [1] = { 2, 1 } })
  lua("vim.wo.wrap = true")
  lua("show(...)", { "head", "one <1:90:3> two", "tail" })
  settle()
  check("too wide", { [1] = { 30, 1 } })

  -- Lines that are only partly on screen, laid out while scrolling into them from either side.
  lua("vim.wo.smoothscroll, vim.o.cmdheight = true, 1")
  vim.fn.jobresize(job, WIDTH, 12)
  vim.wait(1000, function()
    return lua("return vim.o.lines") == 12
  end, 2)
  local long = {}
  for index = 0, 5 do
    long[#long + 1] = (
      "some words to start with <%d:4:3> and then a few more of them until the line wraps <%d:6:5> around "
      .. "and goes on for another row or two, `x` <%d:3:3> with a last one here <%d:8:3> and the end."
    ):format(index * 4 + 1, index * 4 + 2, index * 4 + 3, index * 4 + 4)
  end
  lua("show(...)", long)
  settle()
  for _, step in ipairs({ { "", "<C-e>" }, { "G", "<C-y>" }, { "gg", "<C-d>" }, { "G", "<C-u>" } }) do
    press(step[1])
    local down, last = step[2] == "<C-e>" or step[2] == "<C-d>", nil
    for count = 1, #step[2] > 0 and 45 or 0 do
      press(step[2])
      local label = ("scroll %s %d"):format(step[2], count)
      check_visible(label, sizes_of(long), 11)
      -- Laying lines out must not turn a scroll around.
      local view = lua("local v = vim.fn.winsaveview() return { v.topline, v.skipcol }")
      local at = view[1] * 100000 + view[2]
      if last ~= nil and at ~= last and (at > last) ~= down then
        fail(label, ("went from %d to %d"):format(last, at))
      end
      last = at
    end
  end
  -- Walking over the same lines takes one step for each of their four text rows.
  for _, scrolloff in ipairs({ 0, 4 }) do
    lua("vim.o.scrolloff = ...", scrolloff)
    for _, walk in ipairs({ { "gg0", "gj", 6 }, { "G$h", "gk", 1 } }) do
      press(walk[1])
      local steps, seen = 0, {}
      while steps < 60 do
        local at = lua("return where()")
        local key = at[1] .. ":" .. at[5]
        if seen[key] then
          break
        end
        seen[key] = true
        steps = steps + 1
        press(walk[2])
      end
      if lua("return where()")[1] ~= walk[3] or steps > 26 then
        fail(walk[2] .. " scrolloff " .. scrolloff, ("%d steps to line %d"):format(steps, lua("return where()")[1]))
      end
    end
  end
  lua("vim.o.scrolloff = 0")
  lua("vim.wo.smoothscroll = false")
  vim.fn.jobresize(job, WIDTH, HEIGHT)

  -- Random paragraphs, widths and wrap options.
  math.randomseed(tonumber(vim.env.MC_SEED) or 20261230)
  local words = {
    "a",
    "of",
    "the",
    "wrap",
    "words",
    "formula",
    "paragraph",
    "中",
    "双宽字符",
    "折行，",
    "[link](https://example.com/x/y)",
    "`x`",
    "`双`",
  }
  for round = 1, tonumber(vim.env.MC_ROUNDS) or 60 do
    local id, lines = 0, math.random() < 0.5 and { "top" } or {}
    for _ = 1, 2 do
      local parts = {}
      for _ = 1, math.random(8, 26) do
        if id < 9 and math.random() < 0.2 then
          id = id + 1
          parts[#parts + 1] = ("<%d:%d:%d>"):format(id, math.random(1, 9), ({ 1, 2, 3, 3, 4, 5 })[math.random(6)])
        else
          parts[#parts + 1] = words[math.random(#words)]
        end
      end
      local lead = math.random() < 0.3 and string.rep(" ", math.random(1, 4)) or ""
      lines[#lines + 1] = lead .. table.concat(parts, math.random() < 0.5 and " " or "")
      lines[#lines + 1] = "bottom"
    end
    local options = {
      linebreak = math.random() < 0.6,
      breakindent = math.random() < 0.4,
      breakindentopt = math.random() < 0.5 and "shift:2" or "",
      showbreak = math.random() < 0.3 and "> " or "",
      number = math.random() < 0.5,
    }
    local columns = math.random(34, WIDTH)
    lua("local o = ...; for k, v in pairs(o) do vim.o[k] = v end", options)
    vim.fn.jobresize(job, columns, HEIGHT)
    vim.wait(1000, function()
      return lua("return vim.o.columns") == columns
    end, 2)
    lua("show(...)", lines)
    lua("vim.api.nvim_win_set_cursor(0, { ..., 0 })", #lines)
    settle()
    local used = lua([[
      vim.cmd.redraw()
      return vim.api.nvim_win_text_height(0, {}).all
    ]])
    local ids = table.concat(lua("return mark_ids()"), " ")
    settle()
    if table.concat(lua("return mark_ids()"), " ") ~= ids then
      fail("round " .. round, "rows are laid out again without a change")
    end
    if used <= HEIGHT - 2 then
      check(
        ("round %d %s %s"):format(round, vim.inspect(options):gsub("%s+", " "), table.concat(lines, " / ")),
        sizes_of(lines)
      )
    end
  end

  -- Nothing stays behind when the formulas go away.
  lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'empty' })")
  settle()
  if #lua("return mark_ids()") ~= 0 then
    fail("deleted", "marks were left behind")
  end
end

local ok, err = xpcall(run, debug.traceback)
local messages = pcall(lua, "return 1") and lua("return vim.fn.execute('messages')") or ""
vim.fn.jobstop(job)
vim.fn.delete(dir, "rf")
if messages:find("Error", 1, true) or messages:find("stack traceback", 1, true) then
  failures[#failures + 1] = messages
end
if not ok or #failures > 0 then
  io.stderr:write((ok and "" or err .. "\n") .. table.concat(failures, "\n") .. "\n")
  os.exit(1)
end
print("inline-rows-ok")
