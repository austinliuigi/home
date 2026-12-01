vim.g.todo_strict_dates = true -- if true, dates that don't exist will raise an error, otherwise they will roll over e.g. 2025-13-01 becomes 2026-01-01
vim.g.todo_ignore_invalid_args = true

local todo_dir = vim.fn.expand("~") .. "/todo"
local calendar_dir = todo_dir .. "/calendar"
local recurrences_dir = calendar_dir .. "/recurrences"
local todo_ns = vim.api.nvim_create_namespace("todo")

--====================================================================================================
-- Types
--====================================================================================================

---@alias todo.Date string Format: yyyy/mm/dd (e.g. 2020/03/14)

---@alias todo.TodaySpec "today"
---@alias todo.AbsoluteDaySpec string Format: <N>d (e.g. 21d)
---@alias todo.AbsoluteMonthSpec string Format: <N>m (e.g. 8m)
---@alias todo.AbsoluteYearSpec string Format: <N>y (e.g. 2020y)
---@alias todo.RelativeDaySpec string Format: (+|-)<N>d (e.g. +21d)
---@alias todo.RelativeWeekSpec string Format: (+|-)<N>w (e.g. +5w)
---@alias todo.RelativeYearSpec string Format: (+|-)<N>y (e.g. +2y)
---@alias todo.WeekdayNameSpec string Format: "mon[day]"|"tue[sday]"|"wed[nedday]"|"thu[rsday]"|"fri[day]"

---@alias todo.Spec todo.TodaySpec|todo.AbsoluteDaySpec|todo.AbsoluteMonthSpec|todo.AbsoluteYearSpec|todo.RelativeDaySpec|todo.RelativeWeekSpec|todo.RelativeYearSpec|todo.WeekdayNameSpec

--====================================================================================================
-- Utils
--====================================================================================================

---@param date todo.Date
---@param hour? integer
---@param min? integer
---@param sec? integer
---@return integer time
local function date_to_time(date, hour, min, sec)
  local year, month, day = date:match("(%d%d%d%d)/(%d%d)/(%d%d)")
  return os.time({ year = year, month = month, day = day, hour = hour, min = min, sec = sec })
end

--- If current buffer is in calendar, start relative to that day, otherwise start relative to current day
---
---@return integer start_time
local function get_start_time()
  local buf_date = string.match(vim.api.nvim_buf_get_name(0), calendar_dir .. "/(%d%d%d%d/%d%d/%d%d)")
  return (buf_date == nil) and os.time() or date_to_time(buf_date)
end

---@param year string|integer
---@return boolean
local function is_leap_year(year)
  return year % 4 == 0 and (year % 100 ~= 0 or year % 400 == 0)
end

---@param month integer 1-12
---@param year integer
---@return integer days_in_month
local function get_days_in_month(month, year)
  local days_in_month = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
  if month == 2 and is_leap_year(year) then
    return 29
  else
    return days_in_month[month]
  end
end

--- Check if date is valid (exists in the calendar)
---
---@param date todo.Date
---@return boolean
local function is_valid_date(date)
  local year, month, day = date:match("(%d%d%d%d)/(%d%d)/(%d%d)")
  year = tonumber(year)
  month = tonumber(month)
  day = tonumber(day)

  if month < 1 or month > 12 then
    return false
  end
  ---@diagnostic disable-next-line: param-type-mismatch
  if day < 1 or day > get_days_in_month(month, year) then
    return false
  end
  return true
end

--- Get first glob match. Returns empty string if no matches.
--
local function glob_first(globpat)
  return vim.split(vim.fn.glob(globpat), "\n")[1]
end

--- Convert a time string to a number representation. Format of time string is "<hour>:<min>(am|pm)"
--
---@param time_str string
local function time_str_to_num(time_str)
  local hour, min, meridiem = time_str:match("(%d+):(%d%d)(%a%a)")
  hour = tonumber(hour)
  min = tonumber(min)

  -- convert start times to 24-hr format
  if meridiem == "pm" and hour < 12 then
    hour = hour + 12
  end

  local now = os.date("*t")
  return os.time({ year = now.year, month = now.month, day = now.day, hour = hour, min = min })
end

--- Get the first matching treesitter node
--
local function get_first_capture_node(query, tree, lang)
  lang = lang or vim.treesitter.language.get_lang(vim.o.filetype)
  local parsed_query = vim.treesitter.query.parse(lang, query)
  local _, node = parsed_query:iter_captures(tree:root(), 0)()
  return node
end

--- Get line numbers of todo headings
--
---@return integer, integer, integer
local function get_todo_heading_line_idxs()
  local tree = vim.treesitter.get_parser():parse()[1]

  -- TODO: generalize to non-norg filetyeps
  -- local title_node = get_first_capture_node("(heading1 title: (paragraph_segment) @title)", tree)
  -- local event_heading_node =
  --   get_first_capture_node('(heading2 title: (paragraph_segment) @events (#eq? @events "Events"))', tree)
  -- local task_heading_node =
  --   get_first_capture_node('(heading2 title: (paragraph_segment) @tasks (#eq? @tasks "Tasks"))', tree)
  local title_node = get_first_capture_node('(heading "=" (text) @title)', tree)
  local event_heading_node = get_first_capture_node('(heading "==" (text) @events (#eq? @events "Events"))', tree)
  local task_heading_node = get_first_capture_node('(heading "==" (text) @tasks (#eq? @tasks "Tasks"))', tree)

  local title_heading_line_idx = title_node:start()
  local event_heading_line_idx = event_heading_node:start()
  local task_heading_line_idx = task_heading_node:start()

  return title_heading_line_idx, event_heading_line_idx, task_heading_line_idx
end

--====================================================================================================
-- Handlers
--====================================================================================================

------------------------------------------------------------------------------------------------------
-- Today
------------------------------------------------------------------------------------------------------

---@param spec string -- Expected format: "today"
---@return number? computed_time
local function handle_today(spec)
  if spec == "today" then
    ---@diagnostic disable-next-line: return-type-mismatch
    return os.time()
  end
  return nil
end

------------------------------------------------------------------------------------------------------
-- Absolute days, months, years
------------------------------------------------------------------------------------------------------

---@param spec string -- Expected format: <N>d (e.g. 21d)
---@param start_time number -- Time to start from, as encoded by os.time()
---@return number? computed_time
local function handle_absolute_day(spec, start_time)
  local day = spec:match("^(%d+)d$")
  if day == nil then
    return nil
  end

  ---@type string
  ---@diagnostic disable-next-line: assign-type-mismatch
  local computed_date = os.date("%Y/%m/" .. string.format("%02d", day), start_time or get_start_time())
  if not is_valid_date(computed_date) and vim.g.todo_strict_dates then
    return nil
  end
  return date_to_time(computed_date)
end

---@param spec string -- Expected format: <N>m (e.g. 8m)
---@param start_time number -- Time to start from, as encoded by os.time()
---@return number? computed_time
local function handle_absolute_month(spec, start_time)
  local month = spec:match("^(%d+)m$")
  if month == nil then
    return nil
  end

  ---@type string
  ---@diagnostic disable-next-line: assign-type-mismatch
  local computed_date = os.date("%Y/" .. string.format("%02d", month) .. "/%d", start_time or get_start_time())
  if not is_valid_date(computed_date) and vim.g.todo_strict_dates then
    return nil
  end
  return date_to_time(computed_date)
end

---@param spec string -- Expected format: <N>y (e.g. 2020y)
---@param start_time number -- Time to start from, as encoded by os.time()
---@return number? computed_time
local function handle_absolute_year(spec, start_time)
  local year = spec:match("^(%d+)y$")
  if year == nil then
    return nil
  end

  ---@type string
  ---@diagnostic disable-next-line: assign-type-mismatch
  local computed_date = os.date(string.format("%04d", year) .. "/%m/%d", start_time or get_start_time())
  if not is_valid_date(computed_date) and vim.g.todo_strict_dates then
    return nil
  end
  return date_to_time(computed_date)
end

------------------------------------------------------------------------------------------------------
-- Relative days, months, years
------------------------------------------------------------------------------------------------------

---@param spec string -- Expected format: (+|-)<N>d (e.g. +21d)
---@param start_time number -- Time to start from, as encoded by os.time()
---@return number? computed_time
local function handle_relative_day(spec, start_time)
  local direction, n_days = spec:match("^([+-])(%d+)d$")
  if direction == nil then
    return nil
  end

  local computed_time = (direction == "+") and (start_time + (60 * 60 * 24 * n_days))
    or (start_time - (60 * 60 * 24 * n_days))
  return computed_time
end

---@param spec string -- Expected format: (+|-)<N>w (e.g. +5w)
---@param start_time number -- Time to start from, as encoded by os.time()
---@return number? computed_time
local function handle_relative_week(spec, start_time)
  local direction, n_weeks = spec:match("^([+-])(%d+)w$")
  if direction == nil then
    return nil
  end

  local computed_time = (direction == "+") and (start_time + (60 * 60 * 24 * 7 * n_weeks))
    or (start_time - (60 * 60 * 24 * 7 * n_weeks))
  return computed_time
end

---@param spec string -- Expected format: (+|-)<N>y (e.g. +2y)
---@param start_time number -- Time to start from, as encoded by os.time()
---@return number? computed_time
local function handle_relative_year(spec, start_time)
  local direction, n_years = spec:match("^([+-])(%d+)y$")
  if direction == nil then
    return nil
  end

  -- account for leap years
  ---@type string
  ---@diagnostic disable-next-line: assign-type-mismatch
  local start_year = os.date("%Y", start_time)
  local n_leap_days = 0
  if is_leap_year(start_year) then
    ---@diagnostic disable-next-line: param-type-mismatch
    if start_time > date_to_time(os.date(start_year .. "/02/29", start_time)) then
      n_leap_days = (direction == "+") and 0 or 1
    else
      n_leap_days = (direction == "-") and 0 or 1
    end
  end
  for year = start_year + 1, start_year + n_years do
    if is_leap_year(year) then
      n_leap_days = n_leap_days + 1
    end
  end

  local computed_time = (direction == "+")
      and (start_time + (60 * 60 * 24 * 365 * n_years) + (60 * 60 * 24 * n_leap_days))
    or (start_time - (60 * 60 * 24 * 365 * n_years) - (60 * 60 * 24 * n_leap_days))
  return computed_time
end

------------------------------------------------------------------------------------------------------
-- Weekday names
------------------------------------------------------------------------------------------------------

--- Go to the closest date in the future with given weekday name
--- If already at that day, don't move
--
---@param spec string -- Expected format: "mon[day]"|"tue[sday]"|"wed[nedday]"|"thu[rsday]"|"fri[day]"
---@param start_time number -- Time to start from, as encoded by os.time()
---@return number? computed_time
local function handle_weekday_name(spec, start_time)
  local weekdays = {
    Sunday = 0,
    Monday = 1,
    Tuesday = 2,
    Wednesday = 3,
    Thursday = 4,
    Friday = 5,
    Saturday = 6,
  }

  local target_day
  if spec:match("^sun") then
    target_day = "Sunday"
  elseif spec:match("^mon") then
    target_day = "Monday"
  elseif spec:match("^tue") then
    target_day = "Tuesday"
  elseif spec:match("^wed") then
    target_day = "Wednesday"
  elseif spec:match("^thu") then
    target_day = "Thursday"
  elseif spec:match("^fri") then
    target_day = "Friday"
  elseif spec:match("^sat") then
    target_day = "Saturday"
  else
    return nil
  end

  local start_day = os.date("%A", start_time)

  local delta_days = (weekdays[target_day] - weekdays[start_day]) % 7
  return handle_relative_day("+" .. delta_days .. "d", start_time)
end

------------------------------------------------------------------------------------------------------
-- Exact dates
------------------------------------------------------------------------------------------------------

---@param spec string -- Expected format: (+|-)<N>y (e.g. +2y)
---@return number? computed_time
local function handle_exact_date(spec)
  local year, month, day = spec:match("^(%d%d%d%d)[-/]?(%d%d)[-/]?(%d%d)$")
  if year == nil then
    return nil
  end
  return date_to_time(string.format("%s/%s/%s", year, month, day))
end

--====================================================================================================
-- Commands
--====================================================================================================

local handlers = {
  -- PERF: order by most common to least common
  handle_today,
  handle_relative_day,
  handle_relative_week,
  handle_weekday_name,
  handle_absolute_day,
  handle_absolute_month,
  handle_absolute_year,
  handle_exact_date,
  handle_relative_year,
}

---@param spec_list todo.Spec[] List of specs to handle sequentially
---@return integer computed_time Resulting time after handling all specs, or -1 if aborted due to invalid spec
local function process_specs(spec_list)
  local time = get_start_time()

  for _, spec in ipairs(spec_list) do
    local handler_succeeded = false
    for _, handler in ipairs(handlers) do
      ---@diagnostic disable-next-line: redundant-parameter
      local computed_time = handler(spec, time)
      if computed_time then
        time = computed_time
        handler_succeeded = true
        break
      end
    end

    -- handle invalid spec
    if not handler_succeeded then
      if vim.g.todo_ignore_invalid_args then
        vim.notify(
          string.format("unable to parse argument '%s', ignoring and continuing", spec),
          vim.log.levels.WARN,
          { title = "TODO" }
        )
      else
        vim.notify(
          string.format("unable to parse argument '%s', aborting", spec),
          vim.log.levels.ERROR,
          { title = "TODO" }
        )
        return -1
      end
    end
  end

  return time
end

------------------------------------------------------------------------------------------------------
--- :Todo <ARG>...
--    - arg can be in any of the following forms
--      - "today"
--      - "mon[day]"|"tues[day]"|"wed[nedday]"|"thurs[day]"|"fri[day]"
--      - "<N>d"
--      - "<N>m"
--      - "<N>y"
--      - "(+|-)<N>d"
--      - "(+|-)<N>m"
--      - "(+|-)<N>y"
--      - "<Y><M><D>"
--      - "<Y>-<M>-<D>"
--      - "<Y>/<M>/<D>"
--    - if multiple args are supplied, they will be executed in sequence, one after another
------------------------------------------------------------------------------------------------------
vim.api.nvim_create_user_command("Todo", function(attrs)
  local nargs = #attrs.fargs

  -- :Todo
  --------------------------------------------------
  if nargs == 0 then
    local cell_aspect_ratio = 2.2 / 1 -- heuristic; it actually depends on the font
    vim.cmd(string.format("edit %s", glob_first(calendar_dir .. "/" .. os.date("%Y/%m/%d") .. "*")))
    if vim.api.nvim_win_get_height(0) * cell_aspect_ratio < vim.api.nvim_win_get_width(0) then
      vim.cmd(string.format("topleft vsplit %s", glob_first(todo_dir .. "/inbox.*")))
      vim.cmd("wincmd p")
    end
    return
  end

  -- :Todo <arg>...
  --------------------------------------------------
  local time = process_specs(attrs.fargs)
  if time == -1 then
    return
  end

  -- navigate to computed date file
  local date = os.date("%Y/%m/%d", time)
  local date_file = glob_first(string.format("%s/%s.*", calendar_dir, date))
  if date_file == "" then
    vim.notify(string.format("File for %s does not exist", date), vim.log.levels.WARN, { title = "TODO" })
  else
    vim.cmd(string.format("edit %s", date_file))
  end
end, { nargs = "*" })

------------------------------------------------------------------------------------------------------
--- :TodoReschedule <ARG>...
--    - same arguments as :Todo
------------------------------------------------------------------------------------------------------
vim.api.nvim_create_user_command("TodoReschedule", function(attrs)
  if attrs.range == 0 then
    return
  end

  local time = process_specs(attrs.fargs)
  if time == -1 then
    return
  end

  local date = os.date("%Y/%m/%d", time)
  local date_file = glob_first(string.format("%s/%s.*", calendar_dir, date))
  if date_file == "" then
    vim.notify(string.format("File for %s does not exist", date), vim.log.levels.WARN, { title = "TODO" })
  end

  local items_to_reschedule = vim.api.nvim_buf_get_lines(0, attrs.line1 - 1, attrs.line2, true)

  -- remove items from original file
  local is_src_modified = vim.o.modified
  vim.api.nvim_buf_set_lines(0, attrs.line1 - 1, attrs.line2, true, {})
  if is_src_modified then
    vim.notify(
      "Source was in a modified state before rescheduling; not writing changes to disk",
      vim.log.levels.WARN,
      { title = "TODO" }
    )
  else
    vim.cmd("w")
  end

  -- set items in target file
  vim.cmd(string.format("edit %s", date_file))
  local is_target_modified = vim.o.modified
  local prev_last_line = vim.fn.line("$")
  vim.api.nvim_buf_set_lines(0, -1, -1, true, items_to_reschedule)
  if is_target_modified then
    vim.notify(
      "Target was in a modified state before rescheduling; not writing changes to disk",
      vim.log.levels.WARN,
      { title = "TODO" }
    )
  else
    vim.cmd("w")
  end
  vim.cmd(string.format("normal! %sGjVG$", prev_last_line)) -- visually select rescheduled changes
end, { nargs = "+", range = true })

--====================================================================================================
-- Recurrences
--====================================================================================================

--- Get recurrences for the current todo file
--
---@return string[], string[], string[]
local function todo_get_recurrences()
  local bufname = vim.api.nvim_buf_get_name(0)
  local buf_date = bufname:match(calendar_dir .. "/(%d%d%d%d/%d%d/%d%d)")
  if not buf_date then
    return {}, {}, {}
  end

  local obj = vim.system({ "remind", recurrences_dir, buf_date }, { text = true }):wait()

  local stdout = vim.split(obj.stdout, "\n")

  -- clean `remind` output to leave just a list of reminders (remove banner and empty lines)
  --------------------------------------------------------------------------------
  local recurrences = vim
    .iter(stdout)
    :skip(1)
    :filter(function(line)
      return line ~= ""
    end)
    :totable()

  -- categorize each reminder
  --------------------------------------------------------------------------------
  local bulletin_recurrences = {}
  local event_recurrences = {}
  local task_recurrences = {}
  for _, recurrence in ipairs(recurrences) do
    local type, msg = recurrence:match("^%((%a+)%)%s+(.*)")
    if not type then
      msg = recurrence:match("(.*)")
      table.insert(bulletin_recurrences, msg)
    else
      if type == "event" then
        table.insert(event_recurrences, msg)
      elseif type == "task" then
        table.insert(task_recurrences, msg)
      end
    end
  end

  return bulletin_recurrences, event_recurrences, task_recurrences
end

--- Bake recurrences into the current todo file
--
local function todo_bake_recurrences()
  local bufnr = vim.api.nvim_get_current_buf()
  local bulletin_recurrences, event_recurrences, task_recurrences = todo_get_recurrences()
  local title_line_idx, event_heading_line_idx, task_heading_line_idx = get_todo_heading_line_idxs()

  -- clear any old extmarks
  vim.api.nvim_buf_clear_namespace(0, todo_ns, 0, -1)

  local did_bake_recurrences = false

  -- NOTE: we go bottom up (tasks then events then bullets) b/c otherwise the stored heading line numbers will be wrong

  local next_task_line_idx = task_heading_line_idx + 2
  for _, task_reminder in ipairs(task_recurrences) do
    local new_line = "- [ ] " .. task_reminder
    local line_exists = false
    for _, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, true)) do
      if vim.trim(line):gsub("%- %(.%) ", "") == vim.trim(new_line):gsub("%- %(.%) ", "") then
        line_exists = true
        break
      end
    end
    if not line_exists then
      vim.api.nvim_buf_set_lines(bufnr, next_task_line_idx, next_task_line_idx, true, { new_line })
      next_task_line_idx = next_task_line_idx + 1
      did_bake_recurrences = true
    end
  end

  local next_event_line_idx = event_heading_line_idx + 2
  for _, event_reminder in ipairs(event_recurrences) do
    local new_line = "- [ ] " .. event_reminder
    local line_exists = false
    for _, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, true)) do
      if vim.trim(line):gsub("%- %(.%) ", "") == vim.trim(new_line):gsub("%- %(.%) ", "") then
        line_exists = true
        break
      end
    end
    if not line_exists then
      vim.api.nvim_buf_set_lines(bufnr, next_event_line_idx, next_event_line_idx, true, { new_line })
      next_event_line_idx = next_event_line_idx + 1
      did_bake_recurrences = true
    end
  end

  local next_bullet_line_idx = title_line_idx + 1
  for _, bulletin_reminder in ipairs(bulletin_recurrences) do
    local new_line = "- " .. bulletin_reminder
    local line_exists = false
    for _, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, true)) do
      if vim.trim(line):gsub("%- %(.%) ", "") == vim.trim(new_line):gsub("%- %(.%) ", "") then
        line_exists = true
        break
      end
    end
    if not line_exists then
      vim.api.nvim_buf_set_lines(bufnr, next_bullet_line_idx, next_bullet_line_idx, true, { new_line })
      next_bullet_line_idx = next_bullet_line_idx + 1
      did_bake_recurrences = true
    end
  end

  -- add empty line between title and bulletins
  if not string.match(vim.fn.getline(title_line_idx + 2), "^%s*$") then
    vim.api.nvim_buf_set_lines(bufnr, title_line_idx + 1, title_line_idx + 1, true, { "" })
  end

  if did_bake_recurrences then
    -- update treesitter info
    title_line_idx, event_heading_line_idx, task_heading_line_idx = get_todo_heading_line_idxs()

    -- sort events by start time
    --------------------------------------------------------------------------------
    local events_start_line_idx = event_heading_line_idx + 2 -- inclusive
    local events_end_line_idx = task_heading_line_idx - 1 -- exclusive

    if events_start_line_idx < events_end_line_idx then
      local events = vim.api.nvim_buf_get_lines(bufnr, events_start_line_idx, events_end_line_idx, true)

      table.sort(events, function(e1, e2)
        local start_time_str_1 = e1:match(": (%d+:%d%d%a%a).*$")
        local start_time_str_2 = e2:match(": (%d+:%d%d%a%a).*$")

        local start_time_1 = time_str_to_num(start_time_str_1)
        local start_time_2 = time_str_to_num(start_time_str_2)

        if start_time_1 ~= start_time_2 then
          return start_time_1 < start_time_2
        end

        -- NOTE: for events without an end time, this captures the start time
        local end_time_str_1 = e1:match(": .*(%d+:%d%d%a%a)$")
        local end_time_str_2 = e2:match(": .*(%d+:%d%d%a%a)$")

        local end_time_1 = time_str_to_num(end_time_str_1)
        local end_time_2 = time_str_to_num(end_time_str_2)

        return end_time_1 < end_time_2
      end)

      vim.api.nvim_buf_set_lines(bufnr, events_start_line_idx, events_end_line_idx, true, events)
    end

    -- schedule ensures that plugins (liek conform) are loaded before writing if triggered by early autocmd
    vim.schedule(function()
      vim.cmd("silent w")
    end)
    vim.notify("Baked recurrences", vim.log.levels.INFO, { title = "TODO" })
  end
end

--- Transform recurrences to their virtual line format accepted by extmarks
--
local function get_recurrences_virt_lines(lines, map_fn)
  if map_fn then
    lines = vim.iter(lines):map(map_fn):totable()
  end

  table.insert(lines, 1, "")
  local virt_lines = vim
    .iter(lines)
    :map(function(line)
      return { { line, "Normal" } }
    end)
    :totable()

  return virt_lines
end

--- Add virtual lines for recurrences in the current todo file
--
local function todo_virt_recurrences()
  local bufnr = vim.api.nvim_get_current_buf()
  local bulletin_recurrences, event_recurrences, task_recurrences = todo_get_recurrences()
  local title_line_idx, event_heading_line_idx, task_heading_line_idx = get_todo_heading_line_idxs()

  -- clear any old extmarks
  vim.api.nvim_buf_clear_namespace(0, todo_ns, 0, -1)

  if not vim.tbl_isempty(bulletin_recurrences) then
    vim.api.nvim_buf_set_extmark(bufnr, todo_ns, title_line_idx, 0, {
      virt_lines = get_recurrences_virt_lines(bulletin_recurrences, function(rem)
        return "  • " .. rem
      end),
    })
  end

  if not vim.tbl_isempty(event_recurrences) then
    vim.api.nvim_buf_set_extmark(bufnr, todo_ns, event_heading_line_idx, 0, {
      virt_lines = get_recurrences_virt_lines(event_recurrences, function(rem)
        return "   • ( ) " .. rem
      end),
    })
  end

  if not vim.tbl_isempty(task_recurrences) then
    vim.api.nvim_buf_set_extmark(bufnr, todo_ns, task_heading_line_idx, 0, {
      virt_lines = get_recurrences_virt_lines(task_recurrences, function(rem)
        return "   • ( ) " .. rem
      end),
    })
  end
end

------------------------------------------------------------------------------------------------------
-- Autocmds
------------------------------------------------------------------------------------------------------

local events = {
  { name = "BufEnter" },
  { name = "User", pattern = "MidnightPost" },
}

for _, event in ipairs(events) do
  vim.api.nvim_create_autocmd(event.name, {
    pattern = event.pattern,
    callback = function()
      -- TODO: iterate through all todo bufs instead of just the current buf (only for MidnightPost?)
      local bufname = vim.api.nvim_buf_get_name(0)
      local buf_date = bufname:match(calendar_dir .. "/(%d%d%d%d/%d%d/%d%d)")

      -- only process current and future days
      if buf_date and (date_to_time(buf_date, 23, 59, 59) > os.time()) then
        -- bake reminders if they're for the current day
        if os.date("%Y/%m/%d") == buf_date then
          todo_bake_recurrences()

        -- set extmarks if recurrences are not for the current day
        else
          todo_virt_recurrences()
        end
      end
    end,
  })
end

------------------------------------------------------------------------------------------------------
-- Midnight autocmds
------------------------------------------------------------------------------------------------------

local function ms_until_midnight()
  local now = os.date("*t")
  local current_time = os.time(now)

  local tomorrow = os.date("*t", current_time + 86400)
  tomorrow.hour = 0
  tomorrow.min = 0
  tomorrow.sec = 0

  return (os.time(tomorrow) - current_time) * 1000
end

local function schedule_midnight_autocmd_events()
  local timer = vim.uv.new_timer()
  local delay = ms_until_midnight() + 1000

  -- MidnightPost
  timer:start(
    delay,
    0,
    vim.schedule_wrap(function()
      vim.api.nvim_exec_autocmds("User", { pattern = "MidnightPost" })

      timer:stop()
      timer:close()
      schedule_midnight_autocmd_events()
    end)
  )
end

schedule_midnight_autocmd_events()

------------------------------------------------------------------------------------------------------
--- :TodoBakeRecurrences
------------------------------------------------------------------------------------------------------

vim.api.nvim_create_user_command("TodoBakeRecurrences", function(attrs)
  todo_bake_recurrences()
end, { nargs = 0 })

--====================================================================================================
-- Mappings
--====================================================================================================

vim.api.nvim_create_autocmd("BufRead", {
  callback = function()
    if string.match(vim.api.nvim_buf_get_name(0), todo_dir) then
      vim.keymap.set("n", "(", function()
        vim.cmd(string.format("Todo -%dd", vim.v.count1))
      end, { buffer = 0 })
      vim.keymap.set("n", ")", function()
        vim.cmd(string.format("Todo +%dd", vim.v.count1))
      end, { buffer = 0 })
      vim.keymap.set("x", "(", function()
        local count = vim.v.count1 -- save the count because the next line resets it
        vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, true, true), "nx", false) -- leave visual mode so '< and '> marks get set
        vim.cmd(string.format("'<,'>TodoReschedule -%dd", count))
      end, { buffer = 0 })
      vim.keymap.set("x", ")", function()
        local count = vim.v.count1 -- save the count because the next line resets it
        vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, true, true), "nx", false) -- leave visual mode so '< and '> marks get set
        print("count " .. vim.v.count1)
        vim.cmd(string.format("'<,'>TodoReschedule +%dd", count))
      end, { buffer = 0 })
    end
  end,
})
