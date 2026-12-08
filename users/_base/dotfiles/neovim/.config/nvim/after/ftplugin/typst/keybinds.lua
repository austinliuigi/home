--==============================================================================
-- LIST CONTINUATION
--==============================================================================

local function newline_list(before)
  local cursor_linenr = vim.api.nvim_win_get_cursor(0)[1]
  local new_linenr = before and cursor_linenr or cursor_linenr + 1
  local preceding_line_str = ""
  if new_linenr > 1 then
    preceding_line_str = vim.api.nvim_buf_get_lines(0, new_linenr - 2, new_linenr - 1, true)[1]
  end

  -- TODO: Use treesitter since list items can span multiple lines, so the last line of an list
  -- item isn't guaranteed to have the list marker, even though its part of a list
  local list_start_str = preceding_line_str:match("^%s*(%- %[.%])")
    or preceding_line_str:match("^%s*(%+ %[.%])")
    or preceding_line_str:match("^%s*(%+)")
    or "-"

  vim.api.nvim_feedkeys(
    vim.api.nvim_replace_termcodes(
      string.format("<ESC>%s%s ", before and "O" or "o", list_start_str),
      true,
      false,
      true
    ),
    "n",
    true
  )
end

vim.keymap.set("i", "<C-CR>", function()
  newline_list()
end, { buffer = 0, noremap = true })

vim.keymap.set("n", "<leader>o", function()
  newline_list()
end, { buffer = 0, noremap = true })

vim.keymap.set("n", "<leader>O", function()
  newline_list(true)
end, { buffer = 0, noremap = true })

--==============================================================================
-- LIST MARKERS
--==============================================================================

-- TODO: allow for dot repeat
local function mark_list(marker, linenr)
  linenr = linenr or vim.api.nvim_win_get_cursor(0)[1]
  local line = vim.api.nvim_buf_get_lines(0, linenr - 1, linenr, false)[1]

  if line:match("^%s*%- %[.%]") then
    local replacement_line = line:gsub("%- %[.%]", string.format("- [%s]", marker), 1)
    if line ~= replacement_line then
      vim.api.nvim_buf_set_lines(0, linenr - 1, linenr, false, { replacement_line })
    end
  end
end

local function mark_list_tree(marker)
  local root = vim.treesitter.get_parser(0, "typst"):parse()[1]:root()
  local cursor = vim.api.nvim_win_get_cursor(0)
  local line = vim.api.nvim_get_current_line()
  local row = cursor[1] - 1
  local col = math.max(cursor[2], (line:find("%S") or 1) - 1)
  local node = root:descendant_for_range(row, col, row, col + 1)
  while node and node:type() ~= "item" do
    node = node:parent()
  end
  if not node then
    return
  end

  local function status(item)
    local row = item:start()
    local line = vim.api.nvim_buf_get_lines(0, row, row + 1, false)[1]
    return line:match("^%s*%- %[(.)%]")
  end
  if not status(node) then
    return
  end

  -- mark the given node and any children nodes
  local function visit(item, new_marker)
    if item:type() == "item" and new_marker then
      mark_list(new_marker, item:start() + 1)
    end
    local item_status = status(item)
    local all_done = not item_status or item_status == "x"
    for child in item:iter_children() do
      if child:type() == "item" and not visit(child, new_marker) then
        all_done = false
      end
    end
    return all_done
  end

  visit(node, marker)

  -- update ancestors
  node = node:parent()
  while node and node:type() == "item" do
    local all_done = true
    for child in node:iter_children() do
      if child:type() == "item" and not visit(child) then
        all_done = false
      end
    end
    mark_list(all_done and "x" or " ", node:start() + 1)
    node = node:parent()
  end
end

vim.keymap.set({ "n" }, "<CR>", function()
  mark_list_tree("x")
end, { buffer = 0, noremap = true })

vim.keymap.set({ "x" }, "<CR>", function()
  -- exit visual mode to set the visual marks
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<ESC>", true, false, true), "nx", true)

  local start_linenr = vim.api.nvim_buf_get_mark(0, "<")[1]
  local end_linenr = vim.api.nvim_buf_get_mark(0, ">")[1]

  for linenr = start_linenr, end_linenr do
    mark_list("x", linenr)
  end
end, { buffer = 0, noremap = true })

vim.keymap.set({ "n" }, "<leader><CR>", function()
  mark_list_tree(" ")
end, { buffer = 0, noremap = true })

vim.keymap.set({ "x" }, "<leader><CR>", function()
  -- exit visual mode to set the visual marks
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<ESC>", true, false, true), "nx", true)

  local start_linenr = vim.api.nvim_buf_get_mark(0, "<")[1]
  local end_linenr = vim.api.nvim_buf_get_mark(0, ">")[1]

  for linenr = start_linenr, end_linenr do
    mark_list(" ", linenr)
  end
end, { buffer = 0, noremap = true })
