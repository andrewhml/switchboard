-- Prints one line of JSON: every session, its windows, and each pane's reported status.
-- Status is read through rex.block(id). rex.block.call would read the caller's own pane instead.
local list, err = rex.call("session.list")
if not list then error(rex.json.encode(err)) end
local out = {}
for _, s in ipairs(list.sessions or {}) do
  local attached = rex.call("session.attach", { session_id = s.session_id })
  if attached then
    local found = rex.call("session.list_blocks", { session_id = s.session_id })
    local blocks = {}
    for _, b in ipairs(found and found.blocks or {}) do
      local status
      if b.creator_name == "com.superlogical.terminal" then
        local ok, r = pcall(function() return rex.block(b.block_id):program_status{} end)
        status = ok and r or nil
      end
      blocks[#blocks + 1] = { id = b.block_id, window = b.window_id, records = status and status.records or nil }
    end
    local windows = {}
    for _, w in ipairs(attached.view.windows or {}) do
      windows[#windows + 1] = { id = w.window_id, focused = w.focused_block_id }
    end
    out[#out + 1] = { id = s.session_id, label = s.label, active = attached.view.active_window_id, windows = windows, blocks = blocks }
  end
end
print("SNAP " .. rex.json.encode({ sessions = out }))
