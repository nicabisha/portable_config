local utils = require 'mp.utils'

-- Helper function: strips out all spaces, brackets, dashes, and makes text lowercase 
local function normalize(s)
    return s:lower():gsub("[%W_]", "")
end

-- Map filename language tokens to ISO codes so mpv's track selection
-- (slang) can rank external subs instead of falling back to file order
local lang_codes = {
    { "en", { "en", "eng", "english" } },
    { "ja", { "ja", "jp", "jpn", "japanese" } },
    { "zh", { "zh", "zhs", "zht", "chi", "cn", "chinese" } },
    { "ko", { "ko", "kor", "korean" } },
}

-- Split the name on non-word characters and look for an exact token match
local function detect_lang(name)
    local words = " " .. name:lower():gsub("[%W_]+", " ") .. " "
    for _, entry in ipairs(lang_codes) do
        for _, token in ipairs(entry[2]) do
            if words:find(" " .. token .. " ", 1, true) then
                return entry[1]
            end
        end
    end
end

-- Recursive function to find subtitles deep inside a targeted folder
local function load_subs_from_dir(target_dir)
    -- 1. Grab all files in the current folder
    local files = utils.readdir(target_dir, "files")
    if files then
        for _, file in ipairs(files) do
            local ext = file:match("%.([^%.]+)$")
            if ext == "srt" or ext == "ass" or ext == "vtt" then
                local sub_path = utils.join_path(target_dir, file)
                local lang = detect_lang(file)
                if lang then
                    mp.commandv("sub-add", sub_path, "auto", file, lang)
                else
                    mp.commandv("sub-add", sub_path, "auto", file)
                end
            end
        end
    end
    
    -- 2. Check for deeper folders and run this function on them too
    local subdirs = utils.readdir(target_dir, "dirs")
    if subdirs then
        for _, subdir in ipairs(subdirs) do
            if string.sub(subdir, 1, 1) ~= "." then
                load_subs_from_dir(utils.join_path(target_dir, subdir))
            end
        end
    end
end

mp.register_event("file-loaded", function()
    local vid_path = mp.get_property("path")
    if not vid_path then return end
    
    local dir, _ = utils.split_path(vid_path)
    local vid_name = mp.get_property("filename/no-ext")
    local vid_name_norm = normalize(vid_name)
    
    -- Places to look for subfolders: the main folder, and inside a "Subs" folder
    local search_paths = {dir}
    local dirs = utils.readdir(dir, "dirs")
    
    if dirs then
        for _, d in ipairs(dirs) do
            local d_norm = normalize(d)
            if d_norm == "subs" or d_norm == "subtitles" then
                table.insert(search_paths, utils.join_path(dir, d))
            end
        end
    end

    for _, search_path in ipairs(search_paths) do
        local subfolders = utils.readdir(search_path, "dirs")
        if subfolders then
            for _, subfolder in ipairs(subfolders) do
                -- Ignore hidden folders
                if string.sub(subfolder, 1, 1) ~= "." then
                    local subfolder_norm = normalize(subfolder)
                    
                    if subfolder_norm ~= "" and subfolder_norm ~= "subs" and subfolder_norm ~= "subtitles" then
                        -- THE LESS AGGRESSIVE MATCH: Exact normalized match only
                        if subfolder_norm == vid_name_norm then
                            local full_target_dir = utils.join_path(search_path, subfolder)
                            
                            -- Trigger the deep search on the matching folder
                            load_subs_from_dir(full_target_dir)
                        end
                    end
                end
            end
        end
    end
end)