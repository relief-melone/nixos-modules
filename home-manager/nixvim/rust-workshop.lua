local root = vim.fs.root(vim.fn.getcwd(), "Cargo.toml")
if not root or vim.g.aoc_workshop_loaded then return end
vim.g.aoc_workshop_loaded = true
vim.diagnostic.config({
  update_in_insert = true,
  virtual_text = {
    severity = { min = vim.diagnostic.severity.WARN },
    format = function(diagnostic)
      return diagnostic.message:match("[^\n]+")
    end,
  },
})

local function rust_view()
  vim.opt_local.shiftwidth = 4
  vim.opt_local.tabstop = 4
  vim.opt_local.cursorline = true
  vim.opt_local.signcolumn = "yes"
end

vim.api.nvim_create_autocmd("FileType", { pattern = "rust", callback = rust_view })
if vim.bo.filetype == "rust" then
  rust_view()
end

-- Cargo reads files from disk. Check a temporary project with unsaved edits
-- overlaid on its sources, leaving both the real files and target/ alone.
local scratch = vim.fn.tempname()
local ns = vim.api.nvim_create_namespace("workshop-cargo")
local revision = 0

local function check(buf, file, version)
  vim.fn.mkdir(scratch, "p")
  for _, name in ipairs({ "samples", "inputs" }) do
    if not vim.uv.fs_lstat(scratch .. "/" .. name) then
      assert(vim.uv.fs_symlink(root .. "/" .. name, scratch .. "/" .. name))
    end
  end
  assert(vim.uv.fs_copyfile(root .. "/Cargo.toml", scratch .. "/Cargo.toml"))
  local locked = vim.fn.filereadable(root .. "/Cargo.lock") == 1
  if locked then
    assert(vim.uv.fs_copyfile(root .. "/Cargo.lock", scratch .. "/Cargo.lock"))
  end
  for name, kind in vim.fs.dir(root .. "/src", { depth = math.huge }) do
    local path = "src/" .. name
    local dest = scratch .. "/" .. path
    if kind == "directory" then
      vim.fn.mkdir(dest, "p")
    elseif kind == "file" then
      local source = root .. "/" .. path
      local id = vim.fn.bufnr(source)
      if id > 0 and vim.bo[id].modified then
        vim.fn.writefile(vim.api.nvim_buf_get_lines(id, 0, -1, false), dest)
      else
        assert(vim.uv.fs_copyfile(source, dest))
      end
    end
  end

  local cmd = { "cargo", "check", "--offline", "--message-format=json" }
  if locked then table.insert(cmd, "--locked") end
  local day = file:match("^src/(day%d+)/")
  if day then
    vim.list_extend(cmd, { "--bin", day })
  end
  vim.system(cmd, { cwd = scratch, text = true }, vim.schedule_wrap(function(result)
    if revision ~= version or not vim.api.nvim_buf_is_loaded(buf) then return end
    local errors = {}
    for line in result.stdout:gmatch("[^\n]+") do
      local msg = vim.json.decode(line).message
      if msg and msg.level == "error" then
        for _, span in ipairs(msg.spans) do
          if span.is_primary and span.file_name == file then
            table.insert(errors, {
              lnum = span.line_start - 1,
              col = vim.str_byteindex(span.text[1].text, "utf-32", span.column_start - 1),
              severity = vim.diagnostic.severity.ERROR,
              source = "cargo (unsaved)",
              code = msg.code ~= vim.NIL and msg.code.code or nil,
              message = msg.message,
            })
          end
        end
      end
    end
    vim.diagnostic.set(ns, buf, errors)
  end))
end

vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP", "BufWritePost", "BufEnter" }, {
  pattern = "*.rs",
  callback = function(event)
    local file = vim.fs.relpath(root, event.file)
    if not file or not file:match("^src/") then return end
    revision = revision + 1
    local version = revision
    vim.diagnostic.reset(ns, event.buf)
    if not vim.bo[event.buf].modified then return end
    vim.defer_fn(function()
      if version == revision and vim.api.nvim_buf_is_loaded(event.buf) then
        check(event.buf, file, version)
      end
    end, 450)
  end,
})
