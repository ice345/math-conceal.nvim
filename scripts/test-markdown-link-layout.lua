-- Run with:
--   nvim --headless -u NONE -i NONE -l scripts/test-markdown-link-layout.lua
--
-- End-to-end cursor and wrap regression for inline conceal. A real TUI Neovim runs in a PTY and is
-- driven by typed keys, because the invariants are about what its redraw cycle leaves on screen:
--   * the first Markdown buffer behaves like any other, although a host such as LazyVim starts the
--     native highlighter synchronously in FileType, before math-conceal attaches;
--   * the glyph under the terminal cursor is the character under the buffer cursor;
--   * concealed lines wrap at their visible width.
-- "source" keeps the source buffer in the window, as image rendering does; "view" uses the
-- projection buffer that opens without it. MC_REPO runs the checks against another checkout.

if vim.fn.has("nvim-0.13") ~= 1 then
  print("markdown-link-layout-skip: requires Neovim 0.13")
  return
end

local repo = vim.env.MC_REPO or vim.fn.getcwd()
local COLUMNS = 100
local herdr = table.concat({
  "- Herdr：[herdr.dev](https://herdr.dev/)",
  "[herdr.dev/download](https://herdr.dev/download/)",
  "https://github.com/ogulcancelik/herdr（現 herdrdev/herdr）· [herdr.dev/docs/concepts](https://herdr.dev/docs/concepts/)",
  "[herdr.dev/docs/socket-api](https://herdr.dev/docs/socket-api/)",
  "[herdr.dev/docs/agents](https://herdr.dev/docs/agents/)",
  "https://docs.rs/herdr",
}, " · ")
local LINK = "[herdr.dev/download](https://herdr.dev/download/)"
local DOWNLOAD_R = 50 -- byte column of the last "r" in "[herdr"
assert(herdr:find("r.dev/download](", 1, true) == DOWNLOAD_R + 1)
local visible_width = vim.fn.strdisplaywidth((herdr:gsub("%[([^%]]+)%]%b()", "%1")))

local child_init = [[
vim.opt.runtimepath:prepend(%q)
local treesitter = vim.fn.stdpath("data") .. "/lazy/nvim-treesitter"
if vim.fn.isdirectory(treesitter) == 1 then
  vim.opt.runtimepath:append(treesitter)
end
vim.o.swapfile, vim.o.shadafile, vim.o.showmode = false, "NONE", false
vim.o.wrap, vim.o.linebreak = true, true
vim.o.conceallevel, vim.o.concealcursor = 2, "n"
-- The image surface only has to attach here; it needs neither a graphics terminal nor a service.
package.loaded["math-conceal.image.projection"] = setmetatable({}, { __index = function() return function() end end })
package.loaded["math-conceal.image.capability"] = { assert_supported = function() end }
vim.cmd("filetype plugin on")
vim.api.nvim_create_autocmd("FileType", {
  pattern = "markdown",
  callback = function(ev) vim.treesitter.start(ev.buf, "markdown") end,
})
require("math-conceal").setup({
  ft = { "markdown" },
  opt = { conceallevel = 2, concealcursor = "n" },
  image = { enabled = %s, live_preview_enabled = false },
})
]]

-- What the child has on screen after its own redraw; the probe itself never redraws.
local probe_source = [[
  local cursor = vim.api.nvim_win_get_cursor(0)
  local line = vim.api.nvim_buf_get_lines(0, cursor[1] - 1, cursor[1], false)[1]
  local position = vim.fn.screenpos(0, cursor[1], cursor[2] + 1)
  local row, col = vim.fn.screenrow(), vim.fn.screencol()
  local screen = {}
  for r = 1, 10 do
    local cells = {}
    for c = 1, vim.o.columns do cells[c] = vim.fn.screenstring(r, c) end
    screen[r] = (table.concat(cells):gsub("%s+$", ""))
  end
  return {
    lnum = cursor[1], byte = cursor[2], last = cursor[2] + #vim.fn.matchstr(line, ".", cursor[2]) >= #line,
    char = vim.fn.matchstr(line, ".", cursor[2]), glyph = vim.fn.screenstring(row, col),
    row = row, col = col, expected_row = position.row, expected_col = position.curscol,
    height = vim.api.nvim_win_text_height(0, { start_row = 2, end_row = 2 }).all,
    mode = vim.api.nvim_get_mode().mode, screen = screen,
  }
]]

local function run(case)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local first, second, init = dir .. "/first.md", dir .. "/second.md", dir .. "/init.lua"
  vim.fn.writefile({ "# Links", "", herdr, "", "Inline $\\alpha + \\beta$ math.", "", "tail" }, first)
  vim.fn.writefile({ "second", "", herdr, "", "tail" }, second)
  vim.fn.writefile(vim.split(child_init:format(repo, tostring(case == "source")), "\n"), init)

  local socket, chan = dir .. "/nvim.sock", nil
  local job = vim.fn.jobstart({ vim.v.progpath, "-i", "NONE", "-u", init, "--listen", socket, first }, {
    pty = true,
    width = COLUMNS,
    height = 30,
    env = { TERM = "xterm-256color" },
  })
  assert(job > 0, "child Neovim starts")

  local failures = {}
  local function check(label, ok, state)
    if ok then
      return
    end
    if state then
      label = label
        .. ("\n    line %d byte %d %q, glyph %q at %d,%d, expected at %d,%d, height %d, mode %s\n    |%s"):format(
          state.lnum,
          state.byte,
          state.char,
          state.glyph,
          state.row,
          state.col,
          state.expected_row,
          state.expected_col,
          state.height,
          state.mode,
          table.concat(state.screen, "\n    |")
        )
    end
    failures[#failures + 1] = case .. ": " .. label
  end

  local function lua(code, ...)
    return vim.rpcrequest(chan, "nvim_exec_lua", code, { ... })
  end

  -- Poll until two probes agree. With `from`, first give the screen time to leave that state.
  local function settle(from)
    local previous
    local deadline = vim.uv.hrtime() + (from and 150 or 1000) * 1e6
    repeat
      vim.wait(2)
      local now = lua(probe_source)
      if vim.deep_equal(previous, now) and not (from and vim.deep_equal(from, now)) then
        return now
      end
      previous = now
    until vim.uv.hrtime() > deadline
    return previous
  end

  local last
  local function press(keys)
    vim.rpcrequest(chan, "nvim_input", keys)
    last = settle(last)
    return last
  end
  -- Reach a line through real keys, so CursorMoved and the redraw run as they do for a user.
  local function at(lnum, keys)
    press("<Esc>gg0")
    return press(lnum .. "G0" .. (keys or ""))
  end

  local function on_glyph(state)
    return state.glyph == state.char and state.row == state.expected_row and state.col == state.expected_col
  end

  -- Expanding or folding a link can redraw another character into the cursor's old cell.
  local function moved(from, to)
    return from.lnum ~= to.lnum
      or from.byte ~= to.byte
      or from.row ~= to.row
      or from.col ~= to.col
      or from.char ~= to.char
  end

  local function conceal_marks(pattern)
    return lua(
      [[
      local count = 0
      for name, ns in pairs(vim.api.nvim_get_namespaces()) do
        if name:find(...) then
          for _, buf in ipairs(vim.api.nvim_list_bufs()) do
            count = count + #vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, {})
          end
        end
      end
      return count
    ]],
      pattern
    )
  end

  -- Every invariant of one buffer whose third line is the link line.
  local function check_buffer(name)
    local projected = lua([[return vim.api.nvim_buf_get_name(0):find("^math%-conceal://") ~= nil]])
    check(name .. " uses the expected window buffer", projected == (case == "view"))
    local native = lua([[
      local out = {}
      for buf, hl in pairs(vim.treesitter.highlighter.active) do out[#out + 1] = hl._has_conceal or hl._has_conceal_line end
      return out
    ]])
    check(
      name .. ": native highlighter is active without conceal: " .. vim.inspect(native),
      #native > 0 and not vim.list_contains(native, true)
    )
    local native_marks = conceal_marks("^nvim%.treesitter%.highlighter%.conceal$")
    check(name .. ": native conceal marks remain: " .. native_marks, native_marks == 0)

    local state = at(1)
    -- 'linebreak' may leave a partial row, never the room of a concealed URL.
    local rows = math.ceil(visible_width / COLUMNS)
    check(
      ("%s: %d visible cells take %d rows"):format(name, visible_width, state.height),
      state.height >= rows and state.height <= rows + 1,
      state
    )

    -- Character motions: every key makes progress and leaves the cursor on its glyph.
    local expanded
    local function walk(key, done)
      local misplaced, stuck, worst = 0, 0, nil
      for _ = 1, #herdr do
        if done(state) then
          break
        end
        local previous = state
        state = press(key)
        if not moved(previous, state) then
          stuck, worst = stuck + 1, worst or state
        elseif not on_glyph(state) then
          misplaced, worst = misplaced + 1, worst or state
        end
        if case == "view" and not expanded and state.char == "r" and table.concat(state.screen):find(LINK, 1, true) then
          expanded = state
        elseif case == "source" and state.byte == DOWNLOAD_R then
          expanded = state
        end
      end
      check(
        ("%s: %s misplaces the cursor %d times, sticks %d times"):format(name, key, misplaced, stuck),
        misplaced + stuck == 0,
        worst
      )
      check(("%s: %s crosses the whole line"):format(name, key), done(state), state)
    end
    state = at(3)
    walk("l", function(now)
      return now.last
    end)
    local text = expanded and table.concat(expanded.screen) or ""
    check(name .. ": the link under the cursor expands", text:find(LINK, 1, true) ~= nil, expanded)
    check(name .. ": other links stay concealed", not text:find("(https://herdr.dev/)", 1, true), expanded)
    walk("h", function(now)
      return now.byte == 0
    end)

    -- Display-line motions: gj leaves the line downwards and gk upwards. Leaving a link folds it
    -- again, so progress is a new position, not necessarily another screen row.
    for _, motion in ipairs({ { "gj", 5 }, { "gk", 1 } }) do
      local key, target = unpack(motion)
      for _, column in ipairs({ "", "20l", "45l" }) do
        local label = ("%s: %s after 3G0%s"):format(name, key, column)
        state = at(3, column)
        for _ = 1, 12 do
          if state.lnum == target then
            break
          end
          local previous = state
          state = press(key)
          check(label .. " sticks", moved(previous, state), state)
          check(label .. " leaves its glyph", state.char == "" or on_glyph(state), state)
        end
        check(label .. " leaves the line", state.lnum == target, state)
      end
    end

    -- 'concealcursor' without i/v shows the cursor line as source there.
    for _, key in ipairs({ "v", "i" }) do
      at(3, "20l")
      state = press(key)
      check(
        ("%s: the cursor leaves its glyph in mode %s"):format(name, key),
        state.mode == key and on_glyph(state),
        state
      )
    end
    press("<Esc>")
  end

  -- Reveal policy, undo and cleanup of the persistent surface in the source buffer.
  local function check_lifecycle()
    local surface = "^math%-conceal%-render%.surface"
    local function link_expands()
      return table.concat(last.screen):find(LINK, 1, true) ~= nil
    end
    for _, mode in ipairs({ "preview", "presentation", "edit" }) do
      at(1)
      lua([[require("math-conceal.nvim").setup_buffer({ mode = ... })]], mode)
      at(3, vim.fn.charidx(herdr, DOWNLOAD_R) .. "l")
      check(mode .. " mode decides whether the cursor expands a link", link_expands() == (mode == "edit"), last)
      check(mode .. " mode keeps the cursor on its glyph", on_glyph(last), last)
    end
    lua([[require("math-conceal.nvim").setup_buffer({ mode = "presentation" })]])
    press("v")
    check("presentation mode expands the link in Visual mode", link_expands(), last)
    press("<Esc>")
    check("presentation mode conceals the link after Visual mode", not link_expands(), last)
    lua([[require("math-conceal.nvim").setup_buffer({ mode = "edit" })]])

    at(1)
    local marks, undo = conceal_marks(surface), lua("return vim.fn.undotree().seq_last")
    check("the surface installs persistent marks", marks > 0)
    at(3, "20l")
    at(1)
    check("cursor reveal leaves the undo history alone", lua("return vim.fn.undotree().seq_last") == undo)
    press("3Gdd")
    check("deleted text takes its marks along", conceal_marks(surface) == 0)
    press("ugg0")
    check(
      "undo restores the line with the same marks",
      vim.wait(2000, function()
        return conceal_marks(surface) == marks
      end, 10)
    )

    lua([[require("math-conceal.nvim").detach(0)]])
    check("detach clears the surface", conceal_marks(surface) == 0)
    check(
      "detach returns conceal to the native highlighter",
      lua([[
      return vim.treesitter.highlighter.active[vim.api.nvim_get_current_buf()]._has_conceal
    ]])
    )
    lua([[require("math-conceal.nvim").set("markdown", vim.api.nvim_get_current_buf())]])
    settle()
    check(
      "reattaching restores the surface",
      vim.wait(2000, function()
        return conceal_marks(surface) == marks
      end, 10)
    )
    lua("vim.cmd('enew | bufdo if &filetype == \"markdown\" | bdelete | endif')")
    check("closing the buffers clears the surface", conceal_marks("^math%-conceal") == 0)
  end

  local ok, err = xpcall(function()
    assert(
      vim.wait(10000, function()
        local connected, id = pcall(vim.fn.sockconnect, "pipe", socket, { rpc = true })
        chan = connected and id > 0 and id or nil
        return chan ~= nil
      end, 20),
      "child Neovim listens"
    )
    local function attached(source)
      return vim.wait(10000, function()
        return lua(
          [[
          local nvim, source, view = package.loaded["math-conceal.nvim"], ...
          local buf = vim.fn.bufnr(source)
          local attachment = nvim and nvim.get_attachment(buf)
          return attachment ~= nil and attachment.unicode and (vim.api.nvim_get_current_buf() ~= buf) == view
        ]],
          source,
          case == "view"
        )
      end, 20)
    end
    assert(attached(first), "math-conceal attaches to the first buffer")
    last = settle()
    check_buffer("first buffer")
    lua([[vim.cmd.edit((...))]], second)
    assert(attached(second), "math-conceal attaches to the second buffer")
    last = settle()
    check_buffer("second buffer")
    if case == "source" then
      check_lifecycle()
    end
  end, debug.traceback)

  if chan then
    pcall(vim.fn.chanclose, chan)
  end
  vim.fn.jobstop(job)
  vim.fn.delete(dir, "rf")
  if not ok then
    failures[#failures + 1] = case .. ": " .. err
  end
  return failures
end

local failures = {}
for _, case in ipairs(vim.env.MC_CASE and { vim.env.MC_CASE } or { "source", "view" }) do
  vim.list_extend(failures, run(case))
end
if #failures > 0 then
  error(#failures .. " failures\n- " .. table.concat(failures, "\n- "), 0)
end
print("markdown-link-layout-ok")
