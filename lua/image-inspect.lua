-- Neovim frontend for devenv-image-inspect CLI
local M = {}

-- Single reusable browser for merged fs + per-layer explore (no stacked splits).
local browser = {
  buf = nil,
}

local function cli_path()
  if vim.g.image_inspect_cli and vim.g.image_inspect_cli ~= "" then
    return vim.g.image_inspect_cli
  end
  local candidates = {}
  local env = vim.env.DEVENV_IMAGE_INSPECT_DIR
  if env and env ~= "" then
    table.insert(candidates, env .. "/bin/devenv-image-inspect")
  end
  local src = debug.getinfo(1, "S").source
  if src:sub(1, 1) == "@" then
    local root = vim.fn.fnamemodify(src:sub(2), ":h:h")
    table.insert(candidates, root .. "/bin/devenv-image-inspect")
  end
  table.insert(candidates, vim.fn.expand("~/.local/bin/devenv-image-inspect"))
  table.insert(candidates, "/usr/bin/devenv-image-inspect")
  for _, c in ipairs(candidates) do
    if vim.fn.executable(c) == 1 then
      return c
    end
  end
  if vim.fn.executable("devenv-image-inspect") == 1 then
    return "devenv-image-inspect"
  end
  return nil
end

local function resolve_ref(ref)
  if ref and ref ~= "" then
    return ref
  end
  local cword = vim.fn.expand("<cWORD>")
  if cword:match("^[%w._/-]+:[%w._-]+$") or cword:match("^[%w._/-]+$") then
    if not cword:match("^[./]") then
      return cword
    end
  end
  return vim.fn.input("Image ref: ")
end

local function run(args)
  local cli = cli_path()
  if not cli then
    vim.notify("image-inspect: devenv-image-inspect CLI not found", vim.log.levels.ERROR)
    return nil
  end
  local cmd = { cli }
  for _, a in ipairs(args) do
    table.insert(cmd, a)
  end
  local out = vim.fn.systemlist(cmd)
  if vim.v.shell_error ~= 0 then
    vim.notify("image-inspect: " .. table.concat(out, " "), vim.log.levels.ERROR)
    return nil
  end
  return out
end

local function decode_json(lines)
  if not lines then
    return nil
  end
  local ok, data = pcall(vim.json.decode, table.concat(lines, "\n"))
  if not ok then
    vim.notify("image-inspect: failed to parse CLI JSON", vim.log.levels.ERROR)
    return nil
  end
  return data
end

local function compose_ref(repo, choice)
  if not choice or choice == "" then
    return nil
  end
  if choice:sub(1, 1) == "@" then
    return repo .. choice
  end
  if choice:match("^sha256:") then
    return repo .. "@" .. choice
  end
  return repo .. ":" .. choice
end

-- choice is tag, sha256:…, or @sha256:…
local function pick_tag(repo, local_tags, local_digests, remote_tags)
  local labels = {}
  local values = {}
  local seen = {}
  for _, t in ipairs(local_tags or {}) do
    table.insert(labels, t .. " (local tag)")
    table.insert(values, t)
    seen[t] = true
  end
  for _, d in ipairs(local_digests or {}) do
    local key = "@" .. d
    if not seen[key] then
      local short = d:gsub("^sha256:", ""):sub(1, 12)
      table.insert(labels, "@" .. short .. "… (local digest)")
      table.insert(values, key)
      seen[key] = true
    end
  end
  for _, t in ipairs(remote_tags or {}) do
    if not seen[t] then
      table.insert(labels, t)
      table.insert(values, t)
      seen[t] = true
    end
  end
  if #values == 0 then
    vim.notify("image-inspect: no tags/digests for " .. repo, vim.log.levels.ERROR)
    return nil
  end
  if #values == 1 then
    return values[1]
  end
  if #values <= 30 then
    local choices = { "Select tag/digest for " .. repo .. ":" }
    for i, label in ipairs(labels) do
      table.insert(choices, string.format("%d. %s", i, label))
    end
    local n = vim.fn.inputlist(choices)
    if n < 1 or n > #values then
      return nil
    end
    return values[n]
  end
  local default = (local_tags and local_tags[1])
    or (local_digests and local_digests[1] and ("@" .. local_digests[1]))
    or "latest"
  local chosen = vim.fn.input("Tag or @digest for " .. repo .. ": ", default)
  if chosen == nil or chosen == "" then
    return nil
  end
  return chosen
end

-- Resolve ref, optionally pick a tag/digest, confirm remote pull. Returns local ref or nil.
local function ensure_ref(ref)
  ref = resolve_ref(ref)
  if not ref or ref == "" then
    return nil
  end

  local st = decode_json(run({ "--no-remote-tags", "status", ref }))
  if not st then
    return nil
  end

  if not st.Explicit then
    local local_tags = st.LocalTags or {}
    local local_digests = st.LocalDigests or {}
    local remote_tags = {}
    -- Prefer local tags/digests; only hit the registry if nothing local.
    if #local_tags == 0 and #local_digests == 0 then
      vim.notify("image-inspect: checking remote tags for " .. st.Repository .. "…", vim.log.levels.INFO)
      local taginfo = decode_json(run({ "tags", "--json", st.Repository }))
      if not taginfo then
        return nil
      end
      local_tags = taginfo.LocalTags or local_tags
      local_digests = taginfo.LocalDigests or local_digests
      remote_tags = taginfo.RemoteTags or {}
    else
      vim.notify("image-inspect: selecting local tag/digest for " .. st.Repository .. "…", vim.log.levels.INFO)
    end
    local choice = pick_tag(st.Repository, local_tags, local_digests, remote_tags)
    if not choice then
      return nil
    end
    ref = compose_ref(st.Repository, choice)
    if not ref then
      return nil
    end
    st = decode_json(run({ "--no-remote-tags", "status", ref }))
    if not st then
      return nil
    end
  end

  if st.Local then
    return st.Ref
  end

  local ans = vim.fn.confirm(
    "Image not found locally:\n" .. ref .. "\n\nPull from registry?",
    "&Yes\n&No",
    2
  )
  if ans ~= 1 then
    return nil
  end
  vim.notify("image-inspect: pulling " .. ref .. "…", vim.log.levels.INFO)
  local out = run({ "pull", ref })
  if not out then
    return nil
  end
  return out[#out] ~= nil and out[#out] ~= "" and out[#out] or ref
end

-- nvim_buf_set_lines forbids embedded NL/CR; binary/CLI output can introduce them.
local function sanitize_buffer_lines(lines)
  local out = {}
  for _, line in ipairs(lines or {}) do
    if type(line) ~= "string" then
      line = tostring(line)
    end
    line = line:gsub("\r\n", "\n"):gsub("\r", "\n")
    if line:find("\n", 1, true) then
      for _, part in ipairs(vim.split(line, "\n", { plain = true })) do
        table.insert(out, part)
      end
    else
      table.insert(out, line)
    end
  end
  return out
end

local function is_binary_content(lines)
  local n = math.min(#lines, 80)
  local nonprint = 0
  local total = 0
  for i = 1, n do
    local line = lines[i] or ""
    if line:find("\0", 1, true) then
      return true
    end
    for j = 1, #line do
      local b = line:byte(j)
      total = total + 1
      -- allow tab/lf already stripped; flag other controls + DEL
      if b < 32 or b == 127 then
        nonprint = nonprint + 1
      end
    end
  end
  return total > 0 and (nonprint / total) > 0.10
end

local function file_body_lines(content)
  content = content or {}
  if is_binary_content(content) then
    return {
      "(binary file — contents not shown)",
      string.format("(%d line chunks from CLI)", #content),
    }
  end
  return content
end

local function open_buf(name, lines, filetype)
  vim.cmd("silent! botright new " .. vim.fn.fnameescape(name))
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].buflisted = false
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, sanitize_buffer_lines(lines))
  vim.bo[buf].modifiable = false
  if filetype and filetype ~= "" then
    vim.bo[buf].filetype = filetype
  end
  vim.keymap.set("n", "q", "<cmd>close<CR>", { buffer = buf, silent = true })
  return buf
end

local function parse_fs_line(line)
  local typ, path = line:match("^([dfl])\t(.+)$")
  return typ, path
end

local function basename(path)
  path = path:gsub("/$", "")
  if path == "" or path == "/" then
    return "/"
  end
  return path:match("([^/]+)$") or path
end

local function parent_path(path)
  if not path or path == "/" then
    return "/"
  end
  local parent = vim.fn.fnamemodify(path:gsub("/$", ""), ":h")
  if parent == "" then
    return "/"
  end
  return parent
end

local function human_size(n)
  n = tonumber(n) or 0
  local units = { "B", "K", "M", "G", "T" }
  local i = 1
  while n >= 1024 and i < #units do
    n = n / 1024
    i = i + 1
  end
  if i == 1 then
    return string.format("%d%s", n, units[i])
  end
  return string.format("%.1f%s", n, units[i])
end

local function browser_valid()
  return browser.buf and vim.api.nvim_buf_is_valid(browser.buf)
end

local function ensure_browser()
  if browser_valid() then
    local wins = vim.fn.win_findbuf(browser.buf)
    if #wins > 0 then
      vim.api.nvim_set_current_win(wins[1])
    else
      vim.api.nvim_set_current_buf(browser.buf)
    end
    return browser.buf
  end

  vim.cmd("silent! botright new")
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].buflisted = false
  vim.bo[buf].filetype = "imageinspectfs"
  vim.b[buf].image_inspect_kind = "fs"
  browser.buf = buf

  local function map(lhs, rhs, desc)
    vim.keymap.set("n", lhs, rhs, { buffer = buf, silent = true, desc = desc })
  end

  map("q", function()
    local wins = vim.fn.win_findbuf(buf)
    if #wins > 0 then
      vim.api.nvim_win_close(wins[1], true)
    end
  end, "Close image browser")
  map("<CR>", function()
    M.browser_enter()
  end, "Open")
  map("l", function()
    M.browser_enter()
  end, "Open")
  map("o", function()
    M.browser_enter()
  end, "Open")
  map("-", function()
    M.browser_back()
  end, "Back")
  map("<BS>", function()
    M.browser_back()
  end, "Back")
  map("h", function()
    M.browser_back()
  end, "Back")
  map("u", function()
    M.browser_back()
  end, "Back")
  map("s", function()
    M.browser_search()
  end, "Search")
  map("/", function()
    M.browser_search()
  end, "Search")
  map("g", function()
    M.browser_goto()
  end, "Go to path")
  map("R", function()
    M.browser_refresh()
  end, "Refresh")
  map("L", function()
    local ref = vim.b.image_inspect_ref
    if ref then
      M.layers(ref)
    end
  end, "Image layers")
  map("F", function()
    local ref = vim.b.image_inspect_ref
    if ref then
      M.fs(ref, "/")
    end
  end, "Merged filesystem")

  return buf
end

local function set_browser_lines(lines, opts)
  opts = opts or {}
  local buf = ensure_browser()
  lines = sanitize_buffer_lines(lines)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.b[buf].image_inspect_ref = opts.ref
  vim.b[buf].image_inspect_path = opts.path
  vim.b[buf].image_inspect_mode = opts.mode
  vim.b[buf].image_inspect_return_path = opts.return_path
  vim.b[buf].image_inspect_query = opts.query
  vim.b[buf].image_inspect_layer = opts.layer
  local row = 1
  for i, line in ipairs(lines) do
    if not line:match("^#") and line ~= "" then
      row = i
      break
    end
  end
  vim.api.nvim_win_set_cursor(0, { row, 0 })
  return buf
end

local function listing_view(listing, path)
  local shown = {}
  local targets = {}
  if path ~= "/" then
    table.insert(shown, "d  ../")
    table.insert(targets, { typ = "d", path = ".." })
  end
  for _, l in ipairs(listing) do
    local typ, full = parse_fs_line(l)
    if typ and full and full ~= path and full ~= path .. "/" and not (path == "/" and full == "/") then
      local name = basename(full)
      if typ == "d" or (typ ~= "l" and full:sub(-1) == "/") then
        if name ~= "/" and name:sub(-1) ~= "/" then
          name = name .. "/"
        end
        table.insert(shown, "d  " .. name)
      elseif typ == "l" then
        -- Symlink→dir is emitted with a trailing '/' by the CLI.
        if full:sub(-1) == "/" and name:sub(-1) ~= "/" then
          name = name .. "/"
        end
        table.insert(shown, "l  " .. name)
      else
        table.insert(shown, "f  " .. name)
      end
      table.insert(targets, { typ = typ, path = full })
    end
  end
  return shown, targets
end

local function search_view(hits)
  local shown = {}
  local targets = {}
  for _, row in ipairs(hits) do
    local typ, full = parse_fs_line(row)
    if typ and full then
      table.insert(shown, typ .. "  " .. full)
      table.insert(targets, { typ = typ, path = full })
    end
  end
  return shown, targets
end

local function current_target()
  local buf = vim.api.nvim_get_current_buf()
  local targets = vim.b[buf].image_inspect_targets or {}
  local body_start = vim.b[buf].image_inspect_body_start or 1
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local idx = row - body_start + 1
  if idx < 1 or idx > #targets then
    return nil
  end
  return targets[idx]
end

local function render_dir(ref, path, focus)
  path = path or "/"
  if path == "" then
    path = "/"
  end
  local listing = run({ "fs", ref, path, "1" })
  if not listing then
    return
  end
  local shown, targets = listing_view(listing, path)
  local lines = {
    "# ImageFs (merged): " .. ref,
    "# path: " .. path,
    "# <CR>/l open  -/h back  s search  L layers  g goto  R refresh  q quit",
    "",
  }
  local body_start = #lines + 1
  for _, l in ipairs(shown) do
    table.insert(lines, l)
  end
  local buf = set_browser_lines(lines, {
    ref = ref,
    path = path,
    mode = "list",
    return_path = path,
  })
  vim.b[buf].image_inspect_targets = targets
  vim.b[buf].image_inspect_body_start = body_start
  if focus and focus ~= "" then
    local want = basename(focus):gsub("/$", "")
    for i, t in ipairs(targets) do
      if basename(t.path):gsub("/$", "") == want then
        vim.api.nvim_win_set_cursor(0, { body_start + i - 1, 0 })
        break
      end
    end
  end
end

local function render_file(ref, path, return_path)
  local content = run({ "cat", ref, path })
  if not content then
    return
  end
  local lines = {
    "# ImageFs file (merged): " .. ref,
    "# path: " .. path,
    "# -/h back  s search  L layers  q quit",
    "",
  }
  for _, l in ipairs(file_body_lines(content)) do
    table.insert(lines, l)
  end
  local buf = set_browser_lines(lines, {
    ref = ref,
    path = path,
    mode = "file",
    return_path = return_path or parent_path(path),
  })
  vim.b[buf].image_inspect_targets = {}
end

local function render_search(ref, query, from_path)
  local hits = run({ "find", ref, query, from_path or "/" })
  if not hits then
    return
  end
  local shown, targets = search_view(hits)
  local lines = {
    "# ImageFs search (merged): " .. ref,
    "# query: " .. query .. "  under: " .. (from_path or "/"),
    "# <CR>/l open  -/h back  s new search  L layers  q quit",
    "",
  }
  local body_start = #lines + 1
  if #shown == 0 then
    table.insert(lines, "(no matches)")
  else
    for _, l in ipairs(shown) do
      table.insert(lines, l)
    end
  end
  local buf = set_browser_lines(lines, {
    ref = ref,
    path = from_path or "/",
    mode = "search",
    return_path = from_path or "/",
    query = query,
  })
  vim.b[buf].image_inspect_targets = targets
  vim.b[buf].image_inspect_body_start = body_start
end

local function render_layers(ref, focus_idx)
  vim.notify("image-inspect: loading layers (cached after first extract)…", vim.log.levels.INFO)
  local rows = run({ "layers", ref })
  if not rows then
    return
  end
  local shown = {}
  local targets = {}
  for _, line in ipairs(rows) do
    if line:match("^#") or line == "" then
      goto continue
    end
    local idx, digest, size, created = line:match("^(%d+)\t([^\t]+)\t([^\t]+)\t(.*)$")
    if not idx then
      goto continue
    end
    created = created or ""
    if #created > 72 then
      created = created:sub(1, 69) .. "..."
    end
    local short = digest:gsub("^sha256:", ""):sub(1, 12)
    table.insert(shown, string.format("L%-3s %s  %6s  %s", idx, short, human_size(size), created))
    table.insert(targets, { typ = "layer", path = idx, layer = idx })
    ::continue::
  end
  local lines = {
    "# ImageLayers: " .. ref,
    "# <CR>/l open layer  s search in layer under cursor  F merged fs  q quit",
    "# index  digest      size    created_by",
    "",
  }
  local body_start = #lines + 1
  for _, l in ipairs(shown) do
    table.insert(lines, l)
  end
  if #shown == 0 then
    table.insert(lines, "(no layers)")
  end
  local buf = set_browser_lines(lines, {
    ref = ref,
    path = "/",
    mode = "layers",
    return_path = "/",
  })
  vim.b[buf].image_inspect_targets = targets
  vim.b[buf].image_inspect_body_start = body_start
  if focus_idx ~= nil then
    local want = tostring(focus_idx)
    for i, t in ipairs(targets) do
      if t.layer == want then
        vim.api.nvim_win_set_cursor(0, { body_start + i - 1, 0 })
        break
      end
    end
  end
end

local function render_layer_dir(ref, layer, path, focus)
  path = path or "/"
  local listing = run({ "layer-fs", ref, tostring(layer), path, "1" })
  if not listing then
    return
  end
  local shown, targets = listing_view(listing, path)
  local lines = {
    "# ImageLayer " .. tostring(layer) .. ": " .. ref,
    "# path: " .. path,
    "# <CR>/l open  -/h back  s search  L all layers  F merged  q quit",
    "",
  }
  local body_start = #lines + 1
  for _, l in ipairs(shown) do
    table.insert(lines, l)
  end
  local buf = set_browser_lines(lines, {
    ref = ref,
    path = path,
    mode = "layer-list",
    return_path = path,
    layer = tostring(layer),
  })
  vim.b[buf].image_inspect_targets = targets
  vim.b[buf].image_inspect_body_start = body_start
  if focus and focus ~= "" then
    local want = basename(focus):gsub("/$", "")
    for i, t in ipairs(targets) do
      if basename(t.path):gsub("/$", "") == want then
        vim.api.nvim_win_set_cursor(0, { body_start + i - 1, 0 })
        break
      end
    end
  end
end

local function render_layer_file(ref, layer, path, return_path)
  local content = run({ "layer-cat", ref, tostring(layer), path })
  if not content then
    return
  end
  local lines = {
    "# ImageLayer " .. tostring(layer) .. " file: " .. ref,
    "# path: " .. path,
    "# -/h back  L layers  F merged  q quit",
    "",
  }
  for _, l in ipairs(file_body_lines(content)) do
    table.insert(lines, l)
  end
  local buf = set_browser_lines(lines, {
    ref = ref,
    path = path,
    mode = "layer-file",
    return_path = return_path or parent_path(path),
    layer = tostring(layer),
  })
  vim.b[buf].image_inspect_targets = {}
end

local function render_layer_search(ref, layer, query, from_path)
  local hits = run({ "layer-find", ref, tostring(layer), query, from_path or "/" })
  if not hits then
    return
  end
  local shown, targets = search_view(hits)
  local lines = {
    "# ImageLayer " .. tostring(layer) .. " search: " .. ref,
    "# query: " .. query .. "  under: " .. (from_path or "/"),
    "# <CR>/l open  -/h back  s new search  L layers  q quit",
    "",
  }
  local body_start = #lines + 1
  if #shown == 0 then
    table.insert(lines, "(no matches)")
  else
    for _, l in ipairs(shown) do
      table.insert(lines, l)
    end
  end
  local buf = set_browser_lines(lines, {
    ref = ref,
    path = from_path or "/",
    mode = "layer-search",
    return_path = from_path or "/",
    query = query,
    layer = tostring(layer),
  })
  vim.b[buf].image_inspect_targets = targets
  vim.b[buf].image_inspect_body_start = body_start
end

function M.meta(ref)
  ref = ensure_ref(ref)
  if not ref or ref == "" then
    return
  end
  local lines = run({ "--no-remote-tags", "meta", ref })
  if not lines then
    return
  end
  open_buf("image-meta://" .. ref, lines, "json")
end

function M.history(ref)
  ref = ensure_ref(ref)
  if not ref or ref == "" then
    return
  end
  local lines = run({ "--no-remote-tags", "history", ref })
  if not lines then
    return
  end
  open_buf("image-history://" .. ref, lines, "dockerfile")
end

function M.inspect(ref)
  ref = ensure_ref(ref)
  if not ref or ref == "" then
    return
  end
  local meta = run({ "--no-remote-tags", "meta", ref })
  if not meta then
    return
  end
  local lines = {
    "# ImageInspect: " .. ref,
    "# Commands: :ImageMeta :ImageHistory :ImageFs :ImageLayers :ImageFind :ImageExport",
    "# Keys: m=meta  h=history  f=fs  L=layers  e=export  q=quit",
    "",
  }
  for _, l in ipairs(meta) do
    table.insert(lines, l)
  end
  local buf = open_buf("image-inspect://" .. ref, lines, "json")
  vim.b[buf].image_inspect_ref = ref
  vim.keymap.set("n", "m", function()
    M.meta(vim.b[buf].image_inspect_ref)
  end, { buffer = buf, silent = true })
  vim.keymap.set("n", "h", function()
    M.history(vim.b[buf].image_inspect_ref)
  end, { buffer = buf, silent = true })
  vim.keymap.set("n", "f", function()
    M.fs(vim.b[buf].image_inspect_ref, "/")
  end, { buffer = buf, silent = true })
  vim.keymap.set("n", "L", function()
    M.layers(vim.b[buf].image_inspect_ref)
  end, { buffer = buf, silent = true })
  vim.keymap.set("n", "e", function()
    M.export(vim.b[buf].image_inspect_ref)
  end, { buffer = buf, silent = true })
end

function M.fs(ref, path)
  ref = ensure_ref(ref)
  if not ref or ref == "" then
    return
  end
  render_dir(ref, path or "/", nil)
end

function M.layers(ref)
  ref = ensure_ref(ref)
  if not ref or ref == "" then
    return
  end
  render_layers(ref, nil)
end

function M.layer_fs(ref, layer, path)
  ref = ensure_ref(ref)
  if not ref or ref == "" then
    return
  end
  if layer == nil or layer == "" then
    vim.notify("image-inspect: layer index required", vim.log.levels.ERROR)
    return
  end
  render_layer_dir(ref, layer, path or "/", nil)
end

function M.browser_enter()
  local ref = vim.b.image_inspect_ref
  local mode = vim.b.image_inspect_mode
  if not ref or mode == "file" or mode == "layer-file" then
    return
  end
  local t = current_target()
  if not t then
    return
  end
  if mode == "layers" then
    render_layer_dir(ref, t.layer, "/", nil)
    return
  end
  if t.path == ".." then
    M.browser_back()
    return
  end
  local path = t.path
  local layer = vim.b.image_inspect_layer
  local as_dir = t.typ == "d" or path:sub(-1) == "/"
  if mode == "layer-list" or mode == "layer-search" then
    if as_dir then
      local p = path:gsub("/$", "")
      if p == "" then
        p = "/"
      end
      render_layer_dir(ref, layer, p, nil)
    else
      render_layer_file(ref, layer, path, vim.b.image_inspect_path or parent_path(path))
    end
    return
  end
  -- merged fs list/search (symlink→dir paths end with '/')
  if as_dir then
    local p = path:gsub("/$", "")
    if p == "" then
      p = "/"
    end
    render_dir(ref, p, nil)
  else
    render_file(ref, path, vim.b.image_inspect_path or parent_path(path))
  end
end

function M.browser_back()
  local ref = vim.b.image_inspect_ref
  if not ref then
    return
  end
  local mode = vim.b.image_inspect_mode
  local path = vim.b.image_inspect_path
  local ret = vim.b.image_inspect_return_path
  local layer = vim.b.image_inspect_layer

  if mode == "layers" then
    return
  end
  if mode == "layer-file" or mode == "layer-search" then
    local focus = mode == "layer-file" and path or nil
    render_layer_dir(ref, layer, ret or parent_path(path or "/"), focus)
    return
  end
  if mode == "layer-list" then
    if not path or path == "/" then
      render_layers(ref, layer)
      return
    end
    render_layer_dir(ref, layer, parent_path(path), path)
    return
  end
  if mode == "file" or mode == "search" then
    local focus = mode == "file" and path or nil
    render_dir(ref, ret or parent_path(path or "/"), focus)
    return
  end
  if not path or path == "/" then
    return
  end
  render_dir(ref, parent_path(path), path)
end

function M.fs_enter()
  M.browser_enter()
end

function M.fs_back()
  M.browser_back()
end

function M.fs_parent()
  M.browser_back()
end

function M.browser_search(query)
  local ref = vim.b.image_inspect_ref
  if not ref then
    ref = resolve_ref(nil)
  end
  if not ref or ref == "" then
    return
  end
  if not query or query == "" then
    query = vim.fn.input("Search: ")
  end
  if not query or query == "" then
    return
  end
  local mode = vim.b.image_inspect_mode
  local under = "/"
  if (mode == "list" or mode == "layer-list") and vim.b.image_inspect_path then
    under = vim.b.image_inspect_path
  elseif vim.b.image_inspect_return_path then
    under = vim.b.image_inspect_return_path
  end
  if mode == "layer-list" or mode == "layer-file" or mode == "layer-search" or mode == "layers" then
    local layer = vim.b.image_inspect_layer
    if mode == "layers" then
      -- search is per-layer; prompt for index if needed
      if not layer or layer == "" then
        local t = current_target()
        if t and t.layer then
          layer = t.layer
        else
          layer = vim.fn.input("Layer index to search: ")
        end
      end
      if not layer or layer == "" then
        return
      end
      under = "/"
    end
    render_layer_search(ref, layer, query, under)
    return
  end
  render_search(ref, query, under)
end

function M.fs_search(query)
  M.browser_search(query)
end

function M.browser_goto(path)
  local ref = vim.b.image_inspect_ref
  if not ref then
    ref = resolve_ref(nil)
  end
  if not ref or ref == "" then
    return
  end
  if not path or path == "" then
    path = vim.fn.input("Go to path: ", vim.b.image_inspect_path or "/")
  end
  if not path or path == "" then
    return
  end
  if path:sub(1, 1) ~= "/" then
    path = "/" .. path
  end
  local mode = vim.b.image_inspect_mode
  local layer = vim.b.image_inspect_layer
  if mode == "layer-list" or mode == "layer-file" or mode == "layer-search" then
    local listing = run({ "layer-fs", ref, tostring(layer), path, "1" })
    if listing then
      render_layer_dir(ref, layer, path, nil)
      return
    end
    render_layer_file(ref, layer, path, parent_path(path))
    return
  end
  local listing = run({ "fs", ref, path, "1" })
  if listing then
    render_dir(ref, path, nil)
    return
  end
  render_file(ref, path, parent_path(path))
end

function M.fs_goto(path)
  M.browser_goto(path)
end

function M.browser_refresh()
  local ref = vim.b.image_inspect_ref
  if not ref then
    return
  end
  local mode = vim.b.image_inspect_mode
  local layer = vim.b.image_inspect_layer
  if mode == "layers" then
    render_layers(ref, layer)
  elseif mode == "layer-search" and vim.b.image_inspect_query then
    render_layer_search(ref, layer, vim.b.image_inspect_query, vim.b.image_inspect_path or "/")
  elseif mode == "layer-file" then
    render_layer_file(ref, layer, vim.b.image_inspect_path, vim.b.image_inspect_return_path)
  elseif mode == "layer-list" then
    render_layer_dir(ref, layer, vim.b.image_inspect_path or "/", nil)
  elseif mode == "search" and vim.b.image_inspect_query then
    render_search(ref, vim.b.image_inspect_query, vim.b.image_inspect_path or "/")
  elseif mode == "file" then
    render_file(ref, vim.b.image_inspect_path, vim.b.image_inspect_return_path)
  else
    render_dir(ref, vim.b.image_inspect_path or "/", nil)
  end
end

function M.fs_refresh()
  M.browser_refresh()
end

function M.find(ref, pattern, path)
  ref = ensure_ref(ref)
  if not ref or ref == "" then
    return
  end
  if not pattern or pattern == "" then
    pattern = vim.fn.input("Search image files: ")
  end
  if not pattern or pattern == "" then
    return
  end
  render_search(ref, pattern, path or "/")
end

function M.export(ref, outdir)
  ref = ensure_ref(ref)
  if not ref or ref == "" then
    return
  end
  local args = { "--no-remote-tags", "export", ref }
  if outdir and outdir ~= "" then
    table.insert(args, outdir)
  end
  local lines = run(args)
  if not lines then
    return
  end
  vim.notify("image-inspect: exported to " .. table.concat(lines, " "), vim.log.levels.INFO)
end

function M.setup(opts)
  opts = opts or {}
  local map_keys = opts.map_keys
  if map_keys == nil then
    map_keys = true
  end

  vim.api.nvim_create_user_command("ImageInspect", function(o)
    M.inspect(o.args)
  end, { nargs = "?" })
  vim.api.nvim_create_user_command("ImageMeta", function(o)
    M.meta(o.args)
  end, { nargs = "?" })
  vim.api.nvim_create_user_command("ImageHistory", function(o)
    M.history(o.args)
  end, { nargs = "?" })
  vim.api.nvim_create_user_command("ImageFs", function(o)
    local parts = vim.split(o.args, "%s+", { trimempty = true })
    M.fs(parts[1], parts[2])
  end, { nargs = "*" })
  vim.api.nvim_create_user_command("ImageLayers", function(o)
    local parts = vim.split(o.args, "%s+", { trimempty = true })
    if parts[2] then
      M.layer_fs(parts[1], parts[2], parts[3])
    else
      M.layers(parts[1])
    end
  end, { nargs = "*" })
  vim.api.nvim_create_user_command("ImageFind", function(o)
    local parts = vim.split(o.args, "%s+", { trimempty = true })
    if #parts >= 2 then
      M.find(parts[1], parts[2], parts[3])
    elseif #parts == 1 then
      M.find(nil, parts[1], "/")
    else
      M.find(nil, nil, "/")
    end
  end, { nargs = "*" })
  vim.api.nvim_create_user_command("ImageExport", function(o)
    local parts = vim.split(o.args, "%s+", { trimempty = true })
    M.export(parts[1], parts[2])
  end, { nargs = "*" })

  if map_keys then
    local leader = opts.leader or "<Leader>"
    vim.keymap.set("n", leader .. "ii", function()
      M.inspect()
    end, { silent = true, desc = "ImageInspect" })
    vim.keymap.set("n", leader .. "im", function()
      M.meta()
    end, { silent = true, desc = "ImageMeta" })
    vim.keymap.set("n", leader .. "ih", function()
      M.history()
    end, { silent = true, desc = "ImageHistory" })
    vim.keymap.set("n", leader .. "if", function()
      M.fs()
    end, { silent = true, desc = "ImageFs" })
    vim.keymap.set("n", leader .. "il", function()
      M.layers()
    end, { silent = true, desc = "ImageLayers" })
    vim.keymap.set("n", leader .. "i/", function()
      M.find()
    end, { silent = true, desc = "ImageFind" })
    vim.keymap.set("n", leader .. "ie", function()
      M.export()
    end, { silent = true, desc = "ImageExport" })
  end
end

return M
