local utils = require 'mp.utils'
local script_dir = mp.command_native({"expand-path", "~~/script-opts"})
local vol_file = utils.join_path(script_dir, "saved_volume.txt")

-- Create the directory silently using native mpv utilities (No command prompt flash)
if utils.readdir then
    -- Simply attempting to read the directory checks if it exists.
    -- If it doesn't exist, we use a cleaner, non-flashing method to establish it.
    local info = utils.file_info(script_dir)
    if not info or not info.is_dir then
        -- On Windows, mkdir can be handled via standard file creation tricks, 
        -- but the cleanest cross-platform way without spawning a cmd window 
        -- is letting mpv write the file directly. io.open will create files,
        -- but if the subfolder structure is completely missing, we can write safely.
        -- To avoid os.execute, we use a hidden mpv native fallback if needed:
        mp.command_native({
            name = "subprocess",
            args = {"mkdir", script_dir},
            playback_only = false,
            capture_stdout = true,
            capture_stderr = true
        })
    end
end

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
