local utils = require 'mp.utils'

local SUB_CUT_ITEMS = {
    { title = "Open Cut / clip menu",            hint = "Cut button",   value = "script-binding sub_cut/open" },
    { title = "Set start timestamp",             hint = "W",            value = "script-binding sub_cut/set-start-timestamp" },
    { title = "Set end timestamp",               hint = "E",            value = "script-binding sub_cut/set-end-timestamp" },
    { title = "Replay from start",               hint = "Ctrl+W",       value = "script-binding sub_cut/replay-from-the-start-timestamp" },
    { title = "Replay last n seconds",           hint = "Ctrl+E",       value = "script-binding sub_cut/replay-the-last-n-seconds-until-the-end-timestamp" },
    { title = "Reset timestamps",                hint = "Ctrl+R",       value = "script-binding sub_cut/reset-timestamps" },
    { title = "Cut audio fragment",              hint = "Ctrl+Z",       value = "script-binding sub_cut/cut-audio-fragment" },
    { title = "Cut video fragment (soft subs)",  hint = "Ctrl+X",       value = "script-binding sub_cut/cut-video-fragment" },
    { title = "Cut video fragment (hard subs)",  hint = "Ctrl+C",       value = "script-binding sub_cut/cut-video-fragment-with-subtitles" },
    { title = "Cut video fragment (raw)",        hint = "Ctrl+V",       value = "script-binding sub_cut/cut-video-fragment-raw" },
    { title = "Export subtitle track(s) to files", hint = "Ctrl+Shift+S", value = "script-binding sub_cut/extract-embedded-subtitles" },
    { title = "Hardsub full video",              hint = "Ctrl+Shift+H", value = "script-binding sub_cut/menu-hardsub-full-video" },
    { title = "Cut chapter (pick chapter + mode)", hint = "Alt+Shift+C", value = "script-binding sub_cut/cut-chapter-menu" },
}

local KEY_LABELS = {
    MBTN_RIGHT = "Right-click",
    MBTN_LEFT  = "Left-click",
    MBTN_MID   = "Middle-click",
}

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function format_key(key)
    if KEY_LABELS[key] then return KEY_LABELS[key] end
    if #key == 1 then return key:upper() end
    return key
end

local function read_input_conf_items()
    local items = {}
    local input_conf = mp.get_property_native("input-conf")
    if not input_conf or input_conf == "" then
        input_conf = "~~/input.conf"
    end
    local path = mp.command_native({"expand-path", input_conf})
    local f = io.open(path, "r")
    if not f then return items end

    for line in f:lines() do
        local trimmed = trim(line)
        if trimmed ~= "" and trimmed:sub(1, 1) ~= "#" then
            local key, rest = trimmed:match("^(%S+)%s+(.+)$")
            if key and rest then
                local cmd, comment = rest:match("^(.-)%s*#%s*(.-)$")
                if not cmd then
                    cmd = rest
                    comment = nil
                end
                cmd = trim(cmd)
                if cmd ~= "" and cmd ~= "ignore" then
                    items[#items + 1] = {
                        title = (comment and comment ~= "") and comment or cmd,
                        hint = format_key(key),
                        value = cmd,
                    }
                end
            end
        end
    end

    f:close()
    return items
end

local function header(text)
    return {
        title = text,
        selectable = false,
        muted = true,
        italic = true,
    }
end

local function open_hotkeys_menu()
    local items = {}

    local custom = read_input_conf_items()
    if #custom > 0 then
        items[#items + 1] = header("Custom (input.conf)")
        for _, item in ipairs(custom) do
            items[#items + 1] = item
        end
        items[#items].separator = true
    end

    items[#items + 1] = header("Clipping (sub-cut.lua)")
    for _, item in ipairs(SUB_CUT_ITEMS) do
        items[#items + 1] = item
    end
    items[#items].separator = true

    items[#items + 1] = {
        title = "All bindings (raw mpv list)",
        hint = "uosc",
        value = "script-binding uosc/keybinds",
    }

    mp.commandv("script-message-to", "uosc", "open-menu", utils.format_json({
        type = "hotkeys",
        title = "Hotkeys",
        items = items,
    }))
end

mp.add_key_binding(nil, "open", open_hotkeys_menu)
