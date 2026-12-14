local utils = require 'mp.utils'
local state_dir = mp.command_native({"expand-path", "~~/state"})
if not utils.file_info(state_dir) then
    mp.command_native({ name = "subprocess", args = { "cmd", "/c", "mkdir", state_dir }, capture_stdout = true, capture_stderr = true, playback_only = false })
end
local loop_file = utils.join_path(state_dir, "saved_loop.txt")

-- Load saved loop-file state on startup
local f = io.open(loop_file, "r")
if f then
    local saved_loop = f:read("*l")
    if saved_loop and saved_loop ~= "" then
        mp.set_property("loop-file", saved_loop)
    end
    f:close()
end

-- Save loop-file state when mpv shuts down
mp.register_event("shutdown", function()
    local current_loop = mp.get_property("loop-file")
    if current_loop then
        local out = io.open(loop_file, "w")
        if out then
            out:write(current_loop)
            out:close()
        end
    end
end)
