-- Codex Micro: dial and stick on the Rex layer.
-- A full-screen program such as Claude Code has no scrollback for Rex to move, so it gets mouse
-- wheel events, or Page Up and Page Down when its pane can't be reached from this machine.
local micro_lines = 3
local function micro_full_screen(ctx)
  local ok, modes = pcall(function() return rex.block(ctx.block_id):modes{} end)
  if not ok or not modes then return nil end
  return modes.screen == "alternate"
end
local function micro_scroll(name, title, direction, page_key)
  rex.action{ name = name, title = title, run = function(ctx)
    local full = micro_full_screen(ctx)
    if full == false then return rex.client.queue("client.scroll.lines", { count = direction * micro_lines }) end
    if full == nil then return rex.client.queue("pane.send_key", { key = page_key }) end
    for _ = 1, micro_lines do
      rex.call("block.event", { session_id = ctx.session_id, block_id = ctx.block_id,
        event = { type = "wheel", payload = { x = 10, y = 10, delta_y = direction * 3 } } })
    end
  end }
end
micro_scroll("micro_scroll_up", "Micro: Scroll Up", -1, "pageup")
micro_scroll("micro_scroll_down", "Micro: Scroll Down", 1, "pagedown")
rex.action{ name = "micro_latest", title = "Micro: Latest Output", run = function(ctx)
  local full = micro_full_screen(ctx)
  if full == false then return rex.client.queue("client.scroll.bottom") end
  if full then return rex.block(ctx.block_id):input{ parts = { { key = "ctrl+end" } } } end
  rex.client.queue("pane.send_key", { key = "ctrl+end" })
end }
-- Tells the bridge which pane is on screen. Only an action that runs in the app knows it.
rex.action{ name = "micro_where", title = "Micro: Report Pane", run = function(ctx)
  local file = io.open(os.getenv("HOME") .. "/.local/state/codex-micro-rex/screen", "w")
  if not file then return end
  file:write(tostring(ctx.session_id) .. " " .. tostring(ctx.block_id))
  file:close()
end }
rex.bind("ctrl+alt+shift+f13", "micro_scroll_up")
rex.bind("ctrl+alt+shift+f16", "micro_scroll_down")
rex.bind("ctrl+alt+shift+f17", "micro_latest")
rex.bind("ctrl+alt+shift+left", "pane.focus.left")
rex.bind("ctrl+alt+shift+right", "pane.focus.right")
rex.bind("ctrl+alt+shift+up", "pane.focus.up")
rex.bind("ctrl+alt+shift+down", "pane.focus.down")
