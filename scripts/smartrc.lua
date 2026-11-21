mp.add_key_binding(nil, "smart_right_click", function()
    -- Check if the video has hit the very end
    if mp.get_property_bool("eof-reached") then
        -- If yes: rewind to 0 and unpause
        mp.command("seek 0 absolute")
        mp.set_property_bool("pause", false)
    else
        -- If no: just do a normal play/pause toggle
        mp.command("cycle pause")
    end
end)