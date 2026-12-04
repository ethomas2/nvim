--- Brain: Telescope picker over `sg search --json <query>` (semantic grep over the default sg vault, ~/notes/Main).
--- sg reranks hits with a decision model and marks the lines that answer the query; the preview
--- highlights those lines and scrolls to them. On <CR> opens the file at the first answer line.
local M = {}

local NOTES_DIR = vim.fn.expand("~/notes/Main")
local NS = vim.api.nvim_create_namespace("brain_answers")
-- Command used to run sg; override (e.g. a worktree build) with `vim.g.brain_sg_cmd`.
local function sg_cmd() return vim.g.brain_sg_cmd or "sg" end

vim.api.nvim_set_hl(0, "BrainAnswer", { default = true, link = "Search" })
vim.api.nvim_set_hl(0, "BrainAnswerSign", { default = true, link = "WarningMsg" })

--- Run `sg search --json` in NOTES_DIR and return the decoded hit list.
--- stderr (e.g. "sync: indexed N file(s)", "+N weaker match(es) hidden") goes to a temp file so it
--- doesn't pollute the JSON; it's returned as the second value for display.
local function run_sg(query)
  local errfile = vim.fn.tempname()
  local shell = string.format(
    "cd %s && %s search -m 50 --json %s 2>%s",
    vim.fn.shellescape(NOTES_DIR),
    sg_cmd(),
    vim.fn.shellescape(query),
    vim.fn.shellescape(errfile)
  )
  local out = table.concat(vim.fn.systemlist(shell), "\n")
  local err = table.concat(vim.fn.readfile(errfile), "\n")
  vim.fn.delete(errfile)
  if vim.v.shell_error ~= 0 then
    return nil, err .. out
  end
  local ok, hits = pcall(vim.json.decode, out)
  if not ok then
    return nil, "could not parse sg --json output: " .. tostring(hits) .. "\n" .. err
  end
  return hits, err
end

--- One picker row: relevance (or cosine when sg skipped the rerank), short path, first answer line.
local function display(hit)
  local pct = hit.relevance ~= vim.NIL and hit.relevance or hit.score
  local short = hit.path:gsub("^" .. vim.pesc(NOTES_DIR) .. "/", "")
  return string.format("%3d%%  %s:%d  — %s", math.floor(pct * 100 + 0.5), short, hit.leafStartLine, hit.preview)
end

--- Telescope previewer: the file, with sg's answer lines highlighted, scrolled to the first one.
local function answer_previewer()
  local previewers = require("telescope.previewers")
  local conf = require("telescope.config").values
  return previewers.new_buffer_previewer({
    title = "brain",
    get_buffer_by_name = function(_, entry) return entry.filename end,
    define_preview = function(self, entry)
      conf.buffer_previewer_maker(entry.filename, self.state.bufnr, {
        bufname = self.state.bufname,
        winid = self.state.winid,
        callback = function(bufnr)
          vim.api.nvim_buf_clear_namespace(bufnr, NS, 0, -1)
          local count = vim.api.nvim_buf_line_count(bufnr)
          for _, line in ipairs(entry.highlight_lines) do
            if line >= 1 and line <= count then
              vim.api.nvim_buf_set_extmark(bufnr, NS, line - 1, 0, {
                line_hl_group = "BrainAnswer",
                sign_text = "▌",
                sign_hl_group = "BrainAnswerSign",
              })
            end
          end
          local winid = self.state.winid
          if winid and vim.api.nvim_win_is_valid(winid) and vim.api.nvim_win_get_buf(winid) == bufnr then
            vim.wo[winid].signcolumn = "yes:1"
            vim.api.nvim_win_set_cursor(winid, { math.min(entry.lnum, count), 0 })
            vim.api.nvim_win_call(winid, function() vim.cmd("normal! zz") end)
          end
        end,
      })
    end,
  })
end

--- Open Telescope picker with sg results for `query`.
function M.fzf(query)
  if not query or query == "" then
    vim.notify("Brain: query required", vim.log.levels.ERROR)
    return
  end

  local hits, err = run_sg(query)
  if not hits then
    vim.notify("sg failed: " .. (err or ""), vim.log.levels.ERROR)
    return
  end
  if #hits == 0 then
    vim.notify("Brain: no results" .. (err ~= "" and ("\n" .. err) or ""), vim.log.levels.INFO)
    return
  end

  local pickers = require("telescope.pickers")
  local finders = require("telescope.finders")
  local conf = require("telescope.config").values
  local actions = require("telescope.actions")
  local action_state = require("telescope.actions.state")

  pickers.new({}, {
    prompt_title = "brain: " .. query,
    finder = finders.new_table({
      results = hits,
      entry_maker = function(hit)
        local row = display(hit)
        return {
          value = hit,
          display = row,
          ordinal = row,
          path = hit.path,
          filename = hit.path,
          lnum = hit.leafStartLine,
          highlight_lines = hit.highlightLines,
        }
      end,
    }),
    -- Keep sg's (decision-model) order; typing still filters.
    sorter = conf.generic_sorter({}),
    previewer = answer_previewer(),
    attach_mappings = function(prompt_bufnr, _)
      actions.select_default:replace(function()
        local entry = action_state.get_selected_entry()
        actions.close(prompt_bufnr)
        if not entry then return end
        vim.cmd(string.format("edit +%d %s", entry.lnum, vim.fn.fnameescape(entry.filename)))
        -- Keep the answer lines marked in the real buffer until the next :Brain.
        local bufnr = vim.api.nvim_get_current_buf()
        vim.api.nvim_buf_clear_namespace(bufnr, NS, 0, -1)
        for _, line in ipairs(entry.highlight_lines) do
          if line <= vim.api.nvim_buf_line_count(bufnr) then
            vim.api.nvim_buf_set_extmark(bufnr, NS, line - 1, 0, { line_hl_group = "BrainAnswer" })
          end
        end
      end)
      return true
    end,
  }):find()
end

vim.api.nvim_create_user_command("Brain", function(opts)
  M.fzf(opts.args)
end, { nargs = 1 })

-- :BrainClear removes the answer highlights :Brain left in the current buffer.
vim.api.nvim_create_user_command("BrainClear", function()
  vim.api.nvim_buf_clear_namespace(0, NS, 0, -1)
end, { nargs = 0 })

return M
