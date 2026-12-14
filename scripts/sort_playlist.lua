local utils = require 'mp.utils'

local state_dir = mp.command_native({"expand-path", "~~/state"})
if not utils.file_info(state_dir) then
    mp.command_native({ name = "subprocess", args = { "cmd", "/c", "mkdir", state_dir }, capture_stdout = true, capture_stderr = true, playback_only = false })
end
local state_file = utils.join_path(state_dir, "saved_playlist_sort.txt")

local MODES = {
    { id = "name-asc",  label = "Name (A-Z)" },
    { id = "name-desc", label = "Name (Z-A)" },
    { id = "date-desc", label = "Date (Newest first)" },
    { id = "date-asc",  label = "Date (Oldest first)" },
}

local mode_labels = {}
for _, m in ipairs(MODES) do
    mode_labels[m.id] = m.label
end

local current_mode = "name-asc"

local function load_mode()
    local f = io.open(state_file, "r")
    if not f then return end
    local saved = f:read("*l")
    f:close()
    if saved and mode_labels[saved] then
        current_mode = saved
    end
end

local function save_mode()
    local out = io.open(state_file, "w")
    if out then
        out:write(current_mode)
        out:close()
    end
end

local function basename(path)
    return path:match("([^/\\]+)$") or path
end

-- Split string into numeric and non-numeric chunks for natural sorting (ep2 < ep10)
local function natural_chunks(s)
    local chunks = {}
    local i = 1
    local len = #s
    while i <= len do
        local num_start, num_end = s:find("^%d+", i)
        if num_start then
            local raw = s:sub(num_start, num_end)
            chunks[#chunks + 1] = { is_num = true, num = tonumber(raw), len = #raw }
            i = num_end + 1
        else
            local txt_start, txt_end = s:find("^%D+", i)
            chunks[#chunks + 1] = { is_num = false, text = s:sub(txt_start, txt_end):lower() }
            i = txt_end + 1
        end
    end
    return chunks
end

local function compare_natural(a_name, b_name)
    local a_chunks = natural_chunks(a_name)
    local b_chunks = natural_chunks(b_name)
    local n = math.min(#a_chunks, #b_chunks)
    for i = 1, n do
        local ac, bc = a_chunks[i], b_chunks[i]
        if ac.is_num and bc.is_num then
            if ac.num ~= bc.num then
                return ac.num < bc.num
            end
            if ac.len ~= bc.len then
                return ac.len < bc.len
            end
        elseif ac.is_num ~= bc.is_num then
            return ac.is_num
        else
            if ac.text ~= bc.text then
                return ac.text < bc.text
            end
        end
    end
    if #a_chunks ~= #b_chunks then
        return #a_chunks < #b_chunks
    end
    return a_name < b_name
end

local function sort_playlist(force)
    local playlist = mp.get_property_native("playlist")
    if not playlist or #playlist < 2 then return end

    -- On initial load, mpv already sorts autocreate-playlist by name ascending
    if not force and current_mode == "name-asc" then return end

    local need_mtime = (current_mode == "date-asc" or current_mode == "date-desc")
    local entries = {}
    local current_ids = {}

    for i, item in ipairs(playlist) do
        local path = item.filename or ""
        local mtime = 0
        if need_mtime and path ~= "" then
            local info = utils.file_info(path)
            if info and info.mtime then
                mtime = info.mtime
            end
        end
        entries[i] = {
            id = item.id,
            path = path,
            name = basename(path),
            mtime = mtime,
        }
        current_ids[i] = item.id
    end

    table.sort(entries, function(a, b)
        if current_mode == "name-asc" then
            if a.name ~= b.name then return compare_natural(a.name, b.name) end
            return a.path < b.path
        elseif current_mode == "name-desc" then
            if a.name ~= b.name then return compare_natural(b.name, a.name) end
            return a.path > b.path
        elseif current_mode == "date-asc" then
            if a.mtime ~= b.mtime then return a.mtime < b.mtime end
            if a.name ~= b.name then return compare_natural(a.name, b.name) end
            return a.path < b.path
        elseif current_mode == "date-desc" then
            if a.mtime ~= b.mtime then return a.mtime > b.mtime end
            if a.name ~= b.name then return compare_natural(a.name, b.name) end
            return a.path < b.path
        end
    end)

    -- Reorder in-place using playlist-move (forward pass ensures cur >= pos)
    for pos = 1, #entries do
        local target_id = entries[pos].id
        if current_ids[pos] ~= target_id then
            local cur = nil
            for j = pos + 1, #current_ids do
                if current_ids[j] == target_id then
                    cur = j
                    break
                end
            end
            if cur then
                mp.commandv("playlist-move", cur - 1, pos - 1)
                table.remove(current_ids, cur)
                table.insert(current_ids, pos, target_id)
            end
        end
    end
end

local function update_uosc_buttons()
    local is_name = (current_mode == "name-asc" or current_mode == "name-desc")
    local is_date = (current_mode == "date-asc" or current_mode == "date-desc")

    local name_btn = {
        icon = (current_mode == "name-asc" and "arrow_upward")
            or (current_mode == "name-desc" and "arrow_downward")
            or "sort_by_alpha",
        active = is_name,
        tooltip = is_name and ("Sort: " .. mode_labels[current_mode]) or "Sort by name",
        command = "script-binding sort_playlist/toggle-name",
    }

    local date_btn = {
        icon = (current_mode == "date-asc" and "arrow_upward")
            or (current_mode == "date-desc" and "arrow_downward")
            or "schedule",
        active = is_date,
        tooltip = is_date and ("Sort: " .. mode_labels[current_mode]) or "Sort by date",
        command = "script-binding sort_playlist/toggle-date",
    }

    mp.commandv("script-message-to", "uosc", "set-button", "sort_name", utils.format_json(name_btn))
    mp.commandv("script-message-to", "uosc", "set-button", "sort_date", utils.format_json(date_btn))
end

local function set_mode(mode_id)
    if not mode_labels[mode_id] then return end
    current_mode = mode_id
    save_mode()
    sort_playlist(true)
    update_uosc_buttons()
    mp.osd_message("Playlist sort: " .. mode_labels[current_mode])
end

local function toggle_name()
    if current_mode == "name-asc" then
        set_mode("name-desc")
    else
        set_mode("name-asc")
    end
end

local function toggle_date()
    if current_mode == "date-desc" then
        set_mode("date-asc")
    else
        set_mode("date-desc")
    end
end

local function cycle_mode()
    local next_idx = 1
    for i, m in ipairs(MODES) do
        if m.id == current_mode then
            next_idx = (i % #MODES) + 1
            break
        end
    end
    set_mode(MODES[next_idx].id)
end

load_mode()
update_uosc_buttons()
mp.add_timeout(0.5, update_uosc_buttons)

mp.register_event("file-loaded", function()
    sort_playlist(false)
    update_uosc_buttons()
end)

mp.add_key_binding(nil, "cycle", cycle_mode)
mp.add_key_binding(nil, "toggle-name", toggle_name)
mp.add_key_binding(nil, "toggle-date", toggle_date)
for _, m in ipairs(MODES) do
    mp.add_key_binding(nil, m.id, function()
        set_mode(m.id)
    end)
end
