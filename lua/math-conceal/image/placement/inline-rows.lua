---Screen rows for inline formulas that are taller than their text row.
---
---The inline strategy draws the middle row of such a formula into the text. This
---module adds the rows above and below it, lined up with the formula's column:
---
---  * outside the source line they are virtual lines;
---  * between two screen rows of a wrapped line, where no virtual line can go,
---    they are inline virtual text that fills whole screen rows.
---
---Formulas on one source line share these rows, so they belong to the line and
---not to a placement record. Their columns depend on everything Neovim lays out
---before the formula. They are therefore measured with `screenpos()`, and a
---decoration provider measures them again whenever the window is redrawn.
local grid = require("math-conceal.image.grid")
local surface_api = require("math-conceal.image.placement.surface")
local track_view = require("math-conceal.image.track-view")

local M = {}

local function is_tall(record)
  return record.placed == true
    and record.grid ~= nil
    and record.grid.rows > 1
    and record.request.display_kind == "inline"
    and grid.multi_row_inline()
end

---Image row that goes into the text, and with it the rows above and below.
function M.text_row(rows)
  return math.ceil(rows / 2)
end

local function rows_above(formula)
  return M.text_row(formula.rows) - 1
end

local function rows_below(formula)
  return formula.rows - M.text_row(formula.rows)
end

---Inline formulas by source row, for rows that hold a tall one. `views` are the
---current track views by record, if the caller has them.
local function tall_lines(surface, views)
  local tall = false
  if not vim.wo[surface.win].wrap then
    return {}
  end
  for _, record in pairs(surface.records) do
    if is_tall(record) then
      tall = true
      break
    end
  end
  if not tall then
    return {}
  end

  local lines = {}
  for key, record in pairs(surface.records) do
    if record.placed == true and record.request.display_kind == "inline" then
      local view = views and views[key] or track_view.for_ref(record.request.ref, { require_valid = true })
      if view ~= nil then
        local line = lines[view.row] or { tall = false }
        lines[view.row] = line
        line[#line + 1] = {
          key = key,
          byte = view.col,
          end_byte = view.end_row == view.row and view.end_col or math.huge,
          cols = record.grid.cols,
          rows = record.grid.rows,
          hl = record.hl,
        }
        line.tall = line.tall or is_tall(record)
      end
    end
  end
  for row, line in pairs(lines) do
    if line.tall then
      table.sort(line, function(left, right)
        return left.byte < right.byte
      end)
    else
      lines[row] = nil
    end
  end
  return lines
end

---Text area of a window. `left` is the screen column before its first cell.
local function text_area(surface)
  local info = vim.fn.getwininfo(surface.win)[1]
  local wo = vim.wo[surface.win]
  return {
    left = info.wincol + info.textoff - 1,
    width = math.max(1, info.width - info.textoff),
    top = info.winrow + info.winbar,
    top_line = info.topline - 1,
    -- The line after the last complete one may be partly on screen.
    bottom_line = info.botline,
    indents = wo.breakindent or wo.showbreak ~= "" or vim.o.showbreak ~= "",
    key = table.concat({
      info.width,
      info.textoff,
      tostring(wo.linebreak),
      tostring(wo.breakindent),
      wo.breakindentopt,
      wo.showbreak,
    }, ","),
  }
end

local function spaces(count)
  return { string.rep(" ", math.max(0, count)), "" }
end

---Screen row of the character at `byte` and the cells up to its end, counted
---from the start of the text area. nil when off-screen.
---
---Inline virtual text in front of a character belongs to it. When both take more
---than one screen row, this is the row where they end, so the start of a formula
---follows from its end and its width.
local function end_cell(surface, area, row, byte)
  local pos = vim.fn.screenpos(surface.win, row + 1, byte + 1)
  if pos.row == 0 then
    return nil
  end
  return pos.row, pos.endcol - area.left
end

local function previous_byte(text, byte)
  return byte > 0 and byte - 1 + vim.str_utf_start(text, byte) or nil
end

---Screen row where a line starts, which is above the window for a line that is
---partly scrolled out. nil when the line is off-screen.
local function first_row(surface, area, row)
  local at = end_cell(surface, area, row, 0)
  if at == nil and row == area.top_line then
    local skipcol = vim.api.nvim_win_call(surface.win, vim.fn.winsaveview).skipcol
    at = skipcol > 0 and area.top - math.ceil(skipcol / area.width) or nil
  end
  return at
end

---Position of the character at `byte` with `count` more cells in front of it.
local function end_cell_after(surface, area, row, byte, count)
  local id = surface_api.add_extmark(surface, row, byte, {
    virt_text = { spaces(count) },
    virt_text_pos = "inline",
    priority = surface_api.SLOT_PRIORITY - 2,
  })
  local at, last = end_cell(surface, area, row, byte)
  vim.api.nvim_buf_del_extmark(surface.bufnr, surface.ns, id)
  return at, last
end

---Cells before the text of a continued screen row ('showbreak', 'breakindent').
---They are measured by moving the start of the line down by one row.
local function continuation_indent(surface, area, row, known)
  if not area.indents then
    return 0
  end
  local before, before_end = end_cell_after(surface, area, row, 0, 1)
  local after, after_end = end_cell_after(surface, area, row, 0, area.width + 1)
  if before == nil or after ~= before + 1 or after_end < before_end then
    return known or vim.fn.strdisplaywidth(vim.wo[surface.win].showbreak)
  end
  return after_end - before_end
end

---Set the screen row and first cell of every visible formula of a line. A
---formula that is split over two screen rows gets the cells of its first part.
local function locate(surface, area, row, line, first, indent)
  for _, formula in ipairs(line) do
    local at, last = end_cell(surface, area, row, formula.byte)
    formula.at, formula.split = at, nil
    if at ~= nil and last == 0 then
      -- It ends with its row, and the position is already on the next one.
      formula.at, formula.x = at - 1, area.width - formula.cols
    elseif at ~= nil then
      local from = at > first and indent or 0
      formula.x = last - formula.cols
      if formula.x < from then
        formula.at, formula.split = at - 1, formula.cols - (last - from)
        formula.x = area.width - formula.split
      end
    end
  end
end

---First byte that is drawn on `screen_row` or below it. Text below the window
---has no position and counts as below.
local function first_byte_on(surface, area, row, text, line, screen_row)
  local function above(byte)
    for _, formula in ipairs(line) do
      if byte >= formula.byte and byte < formula.end_byte then
        return formula.at ~= nil and formula.at < screen_row
      end
    end
    local at = end_cell(surface, area, row, byte)
    return at ~= nil and at < screen_row
  end
  local low, high = 0, #text
  while low < high do
    local middle = math.floor((low + high) / 2)
    if above(middle) then
      low = middle + 1
    else
      high = middle
    end
  end
  return low < #text and low + vim.str_utf_start(text, low + 1) or nil
end

---Whether the first character of a continued screen row has no width. That is
---only the case after a full row, or it would have stayed on the row above.
local function starts_concealed(surface, area, row, byte, indent)
  local pos = vim.fn.screenpos(surface.win, row + 1, byte + 1)
  local text = surface_api.line(surface, row)
  local next_byte = byte + 1 + vim.str_utf_end(text, byte + 1)
  local next_pos = vim.fn.screenpos(surface.win, row + 1, next_byte + 1)
  return pos.col - area.left - 1 < indent or (pos.row == next_pos.row and pos.col == next_pos.col)
end

---Cells left free at the end of the screen row above the one `byte` starts.
---Inline virtual text placed before `byte` starts there.
local function free_cells_before(surface, area, row, text, byte, screen_row, indent)
  local previous = previous_byte(text, byte)
  if previous == nil or starts_concealed(surface, area, row, byte, indent) then
    return 0
  end
  local at, last = end_cell(surface, area, row, previous)
  if at ~= screen_row - 1 then
    return 0
  end
  -- A concealed character has no width but is reported with one cell. Try whether
  -- one more cell fits without moving the text.
  local free = math.max(0, area.width - last)
  local before, before_end = end_cell(surface, area, row, byte)
  local after, after_end = end_cell_after(surface, area, row, byte, free + 1)
  return before == after and before_end == after_end and free + 1 or free
end

local function screen_height(surface, row)
  local height = vim.api.nvim_win_text_height(surface.win, { start_row = row, end_row = row })
  return height.all - height.fill
end

---One screen row of image cells: `pieces` are { x, formula, image_row }. Cells
---`from` to `to` are filled with spaces around them.
local function compose(pieces, from, to)
  table.sort(pieces, function(left, right)
    return left.x < right.x
  end)
  local chunks, at = {}, from or 0
  for _, piece in ipairs(pieces) do
    if piece.x > at then
      chunks[#chunks + 1] = spaces(piece.x - at)
    end
    chunks[#chunks + 1] = { grid.placeholder_row(piece.image_row, piece.formula.cols), piece.formula.hl }
    at = piece.x + piece.formula.cols
  end
  if to ~= nil and to > at then
    chunks[#chunks + 1] = spaces(to - at)
  end
  if #chunks == 0 then
    chunks[1] = { "", "" }
  end
  return chunks
end

---Rows between two screen rows: `upper` formulas reach down into them, `lower`
---ones reach up. Both share the rows unless two of them would overlap.
local function gap_rows(upper, lower)
  local down, up, overlap = 0, 0, false
  for _, formula in ipairs(upper) do
    down = math.max(down, rows_below(formula))
  end
  for _, formula in ipairs(lower) do
    up = math.max(up, rows_above(formula))
    for _, other in ipairs(upper) do
      overlap = overlap or (formula.x < other.x + other.cols and other.x < formula.x + formula.cols)
    end
  end
  local height = overlap and down + up or math.max(down, up)
  local rows = {}
  for index = 1, height do
    local pieces = {}
    for _, formula in ipairs(upper) do
      if index <= rows_below(formula) then
        pieces[#pieces + 1] = { x = formula.x, formula = formula, image_row = M.text_row(formula.rows) + index }
      end
    end
    for _, formula in ipairs(lower) do
      local distance = height - index + 1
      if distance <= rows_above(formula) then
        pieces[#pieces + 1] = { x = formula.x, formula = formula, image_row = M.text_row(formula.rows) - distance }
      end
    end
    rows[index] = pieces
  end
  return rows
end

local function clear(surface, state)
  for _, id in ipairs(state.ids) do
    pcall(vim.api.nvim_buf_del_extmark, surface.bufnr, surface.ns, id)
  end
  state.ids = {}
  state.pads = {}
end

---Forget a line. `anchor` is a mark that only remembers which line it is.
local function drop(surface, state)
  clear(surface, state)
  pcall(vim.api.nvim_buf_del_extmark, surface.bufnr, surface.ns, state.anchor)
end

local function mark_position(surface, id)
  local mark = vim.api.nvim_buf_get_extmark_by_id(surface.bufnr, surface.ns, id, { details = true })
  if mark[1] == nil or (mark[3] or {}).invalid == true then
    return nil
  end
  return mark[1], mark[2]
end

---What the rows of a line were laid out for. They stay valid while this and the
---position of every formula and of every filled gap are unchanged.
local function identity(line, area)
  local parts = { area.key }
  for _, formula in ipairs(line) do
    parts[#parts + 1] = table.concat({ formula.key, formula.cols, formula.rows, formula.hl or "" }, ",")
  end
  return table.concat(parts, "|")
end

---Positions the extra rows depend on, by byte, for the part that is on screen.
local function observe(surface, area, row, text, line, state)
  local first = first_row(surface, area, row)
  local seen = { height = screen_height(surface, row) }
  if first == nil then
    return seen
  end
  local function add(byte)
    local at, last = end_cell(surface, area, row, byte)
    seen[byte] = at ~= nil and (at - first) .. ":" .. last or nil
  end
  for _, formula in ipairs(line) do
    add(formula.byte)
  end
  for _, id in ipairs(state.pads) do
    local mark_row, byte = mark_position(surface, id)
    if mark_row ~= row then
      seen.gone = true
    else
      add(byte)
      local previous = previous_byte(text, byte)
      if previous ~= nil then
        add(previous)
      end
    end
  end
  return seen
end

---Whether everything seen now is where it was. What was out of sight before
---has to be laid out first, what is out of sight now does not matter.
local function unchanged(before, now)
  for key, value in pairs(now) do
    if before == nil or before[key] ~= value then
      return false
    end
  end
  return true
end

local function add_mark(surface, state, row, byte, opts)
  opts.invalidate = true
  opts.undo_restore = false
  local id = surface_api.add_extmark(surface, row, byte, opts)
  state.ids[#state.ids + 1] = id
  return id
end

---Inline text sorts by priority, so this comes before the formula at `byte`.
local function add_pad(surface, state, row, byte, chunks)
  local id = add_mark(surface, state, row, byte, {
    virt_text = chunks,
    virt_text_pos = "inline",
    priority = surface_api.SLOT_PRIORITY - 1,
    right_gravity = true,
  })
  state.pads[#state.pads + 1] = id
  return id
end

---Move formulas that would be split over two screen rows to the second one.
---Returns the cells filled in front of each moved formula, by byte.
local function keep_formulas_whole(surface, area, row, line, state, first, indent)
  local moved = {}
  for index = 1, #line do
    locate(surface, area, row, line, first, indent)
    local formula = line[index]
    if formula.split ~= nil and formula.cols <= area.width - indent then
      moved[formula.byte] = {
        cells = formula.split,
        id = add_pad(surface, state, row, formula.byte, { spaces(formula.split) }),
      }
    end
  end
  locate(surface, area, row, line, first, indent)
  return moved
end

---Move a tall formula at the start of a line to where continued rows start, as
---its lower rows cannot be drawn into their indent.
local function clear_indent(surface, area, row, line, state, first, indent)
  if indent == 0 or screen_height(surface, row) == 1 then
    return
  end
  locate(surface, area, row, line, first, indent)
  for _, formula in ipairs(line) do
    if formula.at == first and formula.rows > 1 and formula.x < indent then
      add_pad(surface, state, row, formula.byte, { spaces(indent - formula.x) })
      return
    end
  end
end

---Run `callback` with all rows of a line in view that is partly scrolled out at
---the top. Rows that it adds go out of view, so that the visible ones stay.
local function with_whole_line(surface, row, callback)
  vim.api.nvim_win_call(surface.win, function()
    local view = vim.fn.winsaveview()
    if view.topline ~= row + 1 or view.skipcol == 0 then
      return callback()
    end
    local width = text_area(surface).width
    local height = screen_height(surface, row)
    vim.fn.winrestview({ skipcol = 0 })
    local ok, err = pcall(callback)
    local hidden = math.ceil(view.skipcol / width) + screen_height(surface, row) - height
    vim.fn.winrestview({ skipcol = math.max(0, hidden) * width })
    if not ok then
      error(err, 0)
    end
  end)
end

---Lay out the extra rows of the visible part of a line.
local function build(surface, area, row, text, line, state)
  clear(surface, state)
  local indent = continuation_indent(surface, area, row, state.indent)
  state.indent = indent

  -- Virtual lines above the first line of a buffer are not drawn. Its rows are
  -- filled in front of the text, which may wrap differently after that.
  local lead, first, moved = 0, nil, nil
  for _ = 1, row == 0 and 4 or 1 do
    clear(surface, state)
    if lead > 0 then
      add_pad(surface, state, row, 0, { spaces(area.width + (lead - 1) * (area.width - indent)) })
    end
    first = first_row(surface, area, row)
    if first == nil then
      return clear(surface, state)
    end
    if lead > 0 and end_cell(surface, area, row, 0) ~= nil then
      first = first - lead
    end
    if lead == 0 then
      clear_indent(surface, area, row, line, state, first, indent)
    end
    moved = keep_formulas_whole(surface, area, row, line, state, first, indent)
    local needed = 0
    for _, formula in ipairs(line) do
      if row == 0 and formula.at == first + lead then
        needed = math.max(needed, rows_above(formula))
      end
    end
    if needed == lead then
      break
    end
    lead = needed
  end
  local lead_pad = lead > 0 and state.pads[1] or nil

  local height = screen_height(surface, row)
  local by_row = {}
  for index = 0, height do
    by_row[index] = {}
  end
  for _, formula in ipairs(line) do
    if formula.at ~= nil and formula.rows > 1 and formula.split == nil and by_row[formula.at - first] ~= nil then
      table.insert(by_row[formula.at - first], formula)
    end
  end

  -- Gaps are filled from the last one up, which leaves the rows above in place.
  for index = height - 1, lead + 1, -1 do
    local rows = gap_rows(by_row[index - 1], by_row[index])
    local byte = #rows > 0 and first_byte_on(surface, area, row, text, line, first + index) or nil
    if byte ~= nil then
      local fill = moved[byte] and moved[byte].cells
        or free_cells_before(surface, area, row, text, byte, first + index, indent)
      if moved[byte] ~= nil then
        pcall(vim.api.nvim_buf_del_extmark, surface.bufnr, surface.ns, moved[byte].id)
      end
      local chunks = { spaces(fill) }
      for _, pieces in ipairs(rows) do
        vim.list_extend(chunks, compose(pieces, indent, area.width))
      end
      add_pad(surface, state, row, byte, chunks)
    end
  end

  local above = gap_rows({}, by_row[lead])
  if lead_pad ~= nil then
    local chunks = {}
    for index, pieces in ipairs(above) do
      vim.list_extend(chunks, compose(pieces, index > 1 and indent or 0, area.width))
    end
    pcall(vim.api.nvim_buf_del_extmark, surface.bufnr, surface.ns, lead_pad)
    add_pad(surface, state, row, 0, chunks)
  elseif #above > 0 then
    -- Virtual lines stack in column order. The end of the line keeps these next
    -- to the text, below a live preview that is shown above the same line.
    add_mark(surface, state, row, #text, {
      virt_lines = vim.tbl_map(compose, above),
      virt_lines_above = true,
      priority = surface_api.SLOT_PRIORITY,
    })
  end
  local below = gap_rows(by_row[height - 1], {})
  if #below > 0 then
    add_mark(surface, state, row, 0, {
      virt_lines = vim.tbl_map(compose, below),
      priority = surface_api.SLOT_PRIORITY,
    })
  end

  state.pads = vim.tbl_filter(function(id)
    return mark_position(surface, id) ~= nil
  end, state.pads)
end

---Bring the extra rows of a surface up to date.
local function reconcile(surface, views)
  local states = surface.inline_rows or {}
  local lines = tall_lines(surface, views)
  if next(states) == nil and next(lines) == nil then
    return
  end

  local by_row = {}
  for _, state in ipairs(states) do
    local row = mark_position(surface, state.anchor)
    if row ~= nil and lines[row] ~= nil and by_row[row] == nil then
      by_row[row] = state
    else
      drop(surface, state)
    end
  end
  surface.inline_rows = vim.tbl_values(by_row)

  local area = text_area(surface)
  for row, line in pairs(lines) do
    local state = by_row[row]
    local text = surface_api.line(surface, row)
    local wanted = identity(line, area)
    local visible = row >= area.top_line and row <= area.bottom_line and first_row(surface, area, row) ~= nil
    if state == nil and visible then
      state = { ids = {}, pads = {} }
      state.anchor = surface_api.add_extmark(surface, row, 0, { invalidate = true, undo_restore = false })
      table.insert(surface.inline_rows, state)
    end
    if state ~= nil and not visible and state.identity ~= wanted then
      clear(surface, state)
      state.identity = nil
    elseif
      visible
      and (state.identity ~= wanted or not unchanged(state.observed, observe(surface, area, row, text, line, state)))
    then
      state.identity = wanted
      with_whole_line(surface, row, function()
        local whole = text_area(surface)
        build(surface, whole, row, text, line, state)
        state.observed = observe(surface, whole, row, text, line, state)
      end)
    end
  end
end

---Whether a redraw of rows `top` to `bottom` found the extra rows out of place.
local function outdated(surface, top, bottom)
  local lines = tall_lines(surface)
  local by_row = {}
  for _, state in ipairs(surface.inline_rows or {}) do
    local row = mark_position(surface, state.anchor)
    if row == nil or lines[row] == nil or by_row[row] ~= nil then
      return true
    end
    by_row[row] = state
  end

  local area = next(lines) ~= nil and text_area(surface) or nil
  for row, line in pairs(lines) do
    if row >= top and row <= bottom and first_row(surface, area, row) ~= nil then
      local state = by_row[row]
      if state == nil or state.identity ~= identity(line, area) then
        return true
      end
      local observed = observe(surface, area, row, surface_api.line(surface, row), line, state)
      if unchanged(state.observed, observed) then
        state.rejected = nil
      elseif state.rejected == nil or not unchanged(state.rejected, observed) then
        -- Rebuilding once must settle it. Never chase a layout that does not.
        state.rejected = observed
        return true
      end
    end
  end
  return false
end

function M.sync(surface, views)
  if surface ~= nil and surface.closed ~= true and vim.api.nvim_win_is_valid(surface.win) then
    reconcile(surface, views)
  end
end

---Whether the cursor stopped on a filled row. It is then drawn on the character
---after the fill, while the column it aims for is still inside of it.
local function on_filled_row(surface, pads, view)
  local filled = vim.iter(pads):any(function(id)
    local row, byte = mark_position(surface, id)
    return row == view.lnum - 1 and byte == view.col
  end)
  if not filled then
    return false
  end
  local char = vim.fn.matchstr(vim.api.nvim_get_current_line(), ".", view.col)
  return view.curswant < vim.fn.virtcol(".", 1)[2] - math.max(1, vim.fn.strdisplaywidth(char))
end

local function before(left, right, keys)
  for _, key in ipairs(keys) do
    if left[key] ~= right[key] then
      return left[key] < right[key]
    end
  end
  return false
end

---Motions by screen row (`gj`, `gk`) take the rows filled inside a wrapped line
---for text and stop on them. Carry on to real text in the same direction.
local function leave_filled_rows(surface)
  local pads = {}
  for _, state in ipairs(surface.inline_rows or {}) do
    vim.list_extend(pads, state.pads)
  end
  if #pads == 0 then
    surface.last_view = nil
    return
  end

  local origin, last = vim.fn.winsaveview(), surface.last_view
  local view = origin
  local up = false
  if last ~= nil then
    local scrolled = view.topline ~= last.topline or view.skipcol ~= last.skipcol
    up = before(view, last, scrolled and { "topline", "skipcol" } or { "lnum", "curswant" })
  end
  local turned = false
  for _ = 1, 40 do
    if not on_filled_row(surface, pads, view) then
      break
    end
    vim.cmd.normal({ up and "gk" or "gj", bang = true })
    local now = vim.fn.winsaveview()
    if now.lnum == view.lnum and now.curswant == view.curswant then
      if turned then
        break
      end
      up, turned = not up, true
    end
    view = now
  end
  if view.topline ~= origin.topline or view.skipcol ~= origin.skipcol then
    -- These motions drop a partial scroll of the line. The redraw still scrolls
    -- if the cursor needs it.
    vim.fn.winrestview({ topline = origin.topline, topfill = origin.topfill, skipcol = origin.skipcol })
    view = vim.fn.winsaveview()
  end
  surface.last_view = view
end

local group = vim.api.nvim_create_augroup("math-conceal.image.inline-rows", { clear = true })
-- Not CursorMoved: a motion from the first column of a row onto the fill above
-- it leaves the cursor on the same character.
vim.api.nvim_create_autocmd("SafeState", {
  group = group,
  desc = "keep the cursor off rows filled for tall inline formulas",
  callback = function()
    local surface = surface_api._state().surfaces_by_win[vim.api.nvim_get_current_win()]
    if surface ~= nil and surface.bufnr == vim.api.nvim_get_current_buf() then
      leave_filled_rows(surface)
    end
  end,
})

vim.api.nvim_set_decoration_provider(vim.api.nvim_create_namespace("math-conceal.image.placement.inline-rows"), {
  on_win = function(_, winid, bufnr, top, bottom)
    local surface = surface_api._state().surfaces_by_win[winid]
    if surface == nil or surface.bufnr ~= bufnr or surface.inline_rows_pending then
      return false
    end
    if outdated(surface, top, bottom) then
      surface.inline_rows_pending = true
      vim.schedule(function()
        surface.inline_rows_pending = nil
        if surface_api._state().surfaces_by_win[winid] == surface then
          M.sync(surface)
        end
      end)
    end
    return false
  end,
})

return M
