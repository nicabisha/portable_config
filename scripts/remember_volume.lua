local utils = require 'mp.utils'
local state_dir = mp.command_native({"expand-path", "~~/state"})
if not utils.file_info(state_dir) then
    mp.command_native({ name = "subprocess", args = { "cmd", "/c", "mkdir", state_dir }, capture_stdout = true, capture_stderr = true, playback_only = false })
end
local vol_file = utils.join_path(state_dir, "saved_volume.txt")

-- Load saved volume on startup
local f = io.open(vol_file, "r")
if f then
    local saved_vol = f:read("*n")
    if saved_vol then
        mp.set_property_number("volume", saved_vol)
    end
    f:close()
end

-- Save volume when mpv shuts down
mp.register_event("shutdown", function()
    local current_vol = mp.get_property_number("volume")
    if current_vol then
        local out = io.open(vol_file, "w")
        if out then
            out:write(current_vol)
            out:close()
        end
    end
end)
