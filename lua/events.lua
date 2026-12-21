-- Prints a line whenever something the lights depend on changes.
for _, name in ipairs({
  "terminal.program_status_changed", "terminal.program_status_removed",
  "session_view_changed", "session_created", "session_destroyed", "session_label_changed",
}) do
  rex.on(name, function() print("CHANGED") end)
end
