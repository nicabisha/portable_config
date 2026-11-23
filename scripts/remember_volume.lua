local utils = require 'mp.utils'
local script_dir = mp.command_native({"expand-path", "~~/script-opts"})
local vol_file = utils.join_path(script_dir, "saved_volume.txt")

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
