--  Usage:
--     w - set start timestamp
--     e - set end timestamp
-- 
--     ctrl+z - cut audio fragment
--     ctrl+x - cut video fragment (with softsub subtitles)
--     ctrl+c - cut video fragment with hardsub subtitles
-- 
--     ctrl+w - replay from the start timestamp
--     ctrl+e - replay the last n seconds until the end timestamp
--     ctrl+r - reset timestamps
-- 
--     ctrl+shift+s - select subtitle source for cutting (No extraction)
--     ctrl+shift+h - select subtitle and hardsub the full video

local utils = require "mp.utils"

-- Prefer the played file's directory over the process working directory, which
-- depends on how mpv was launched (shortcut, file association, command line).
local function get_output_directory()
    local path = mp.get_property("path")
    if path and path:sub(1, 4) ~= "http" then
        local dir = utils.split_path(path)
        if dir and dir ~= "" then return dir end
    end
    return mp.get_property("working-directory")
end

------- Script Options -------
mpv_path = [[mpv]]
ffmpeg_path = [[ffmpeg]]
srt_file_extensions = {".srt", ".en.srt", ".eng.srt", ".ass", ".vtt"}
video_encoding_preset = [[ultrafast]]
last_n_seconds_to_replay = 2.25
youtube_title = true
------------------------------

local active_sub_stream = nil
local active_sub_path = nil

function srt_time_to_seconds(time)
    local major, minor = time:match("(%d%d:%d%d:%d%d),(%d%d%d)")
    local hours, mins, secs = major:match("(%d%d):(%d%d):(%d%d)")
    return hours * 3600 + mins * 60 + secs + minor / 1000
end

function seconds_to_time_string(duration, flag)
    local hours = math.floor(duration / 3600)
    local minutes = math.floor(duration / 60 % 60)
    local seconds = math.floor(duration % 60)
    local milliseconds = (duration * 1000) % 1000
    if not flag then
        return string.format("%02d:%02d:%02d.%03d", hours, minutes, seconds, milliseconds)
    else
        return string.format("%02d.%02d.%02d", hours, minutes, seconds)
    end
end

function get_active_subtitle_file()
    if active_sub_path then
        local f = io.open(active_sub_path, "r")
        if f then return f, active_sub_path end
    end

    local video_path = mp.get_property("path")
    if not video_path then return nil, nil end

    local srt_filename = video_path:gsub('\\','/'):match("^(.+)/.+$") .. "/" .. mp.get_property("filename/no-ext")
    for _, ext in ipairs(srt_file_extensions) do
        local f = io.open(srt_filename .. ext, "r")
        if f then
            active_sub_path = srt_filename .. ext
            return f, active_sub_path
        end
    end
    return nil, nil
end

function set_start_timestamp()
    start_timestamp = mp.get_property_number("time-pos")
    mp.osd_message("Start: " .. seconds_to_time_string(start_timestamp), 1)
end

function set_end_timestamp()
    end_timestamp = mp.get_property_number("time-pos")
    mp.osd_message("End: " .. seconds_to_time_string(end_timestamp), 1)
end

function reset_timestamps()
    start_timestamp = nil
    end_timestamp = nil
    player_state = nil
    if timer ~= nil then timer:kill() end
    if periodic_timer ~= nil then periodic_timer:kill() end
    local ass_start = mp.get_property_osd("osd-ass-cc/0")
    mp.osd_message(ass_start .. "{\\1c&HE6E6E6&}●", 0.5)
end

function replay_from_the_start_timestamp()
    if start_timestamp ~= nil then
        mp.commandv("seek", start_timestamp, "absolute+exact")
        mp.set_property("pause", "no")
        player_state = "replay the first seconds"
    end
end

function replay_the_last_n_seconds()
    if end_timestamp ~= nil then
        mp.commandv("seek", end_timestamp - last_n_seconds_to_replay, "absolute+exact")
        mp.set_property("pause", "no")
        player_state = "replay the last seconds"
    end
end

function stop_playback()
    player_state = nil
    mp.set_property("pause", "yes")
    if periodic_timer ~= nil then periodic_timer:kill() end
end

function playback_osd_message()
    mp.osd_message("●", 0.25)
end

function on_pause_change(name, value)
    if player_state == "replay" then
        if value == true then timer:stop() else timer:resume() end
    end
end

function on_seek()
    if timer ~= nil then timer:kill() end
    if periodic_timer ~= nil then periodic_timer:kill() end

    if player_state == "replay the last seconds" then
        periodic_timer = mp.add_periodic_timer(0.05, playback_osd_message)
    elseif player_state == "replay the first seconds" and end_timestamp ~= nil and end_timestamp > start_timestamp then
        periodic_timer = mp.add_periodic_timer(0.05, playback_osd_message)
    else
        player_state = nil
    end
end

function on_playback_restart()
    if player_state == "replay the first seconds" and end_timestamp == nil then
        player_state = nil
    elseif player_state == "replay the first seconds" and end_timestamp ~= nil and end_timestamp > start_timestamp then
        timer = mp.add_timeout(end_timestamp - start_timestamp, stop_playback)
        player_state = "replay"
    elseif player_state == "replay the last seconds" then
        timer = mp.add_timeout(last_n_seconds_to_replay, stop_playback)
        player_state = "replay"
    end
end

function format_filename(filename)
    local valid_characters = "-_.() abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    local t = {}
    for i = 1, #filename do
        local c = filename:sub(i,i)
        if string.find(valid_characters, c, 1, true) then
            t[#t+1] = c
        else
            t[#t+1] = "#"
        end
    end
    local str = table.concat(t, "")
    str = str:gsub("^%s*(.-)%s*$", "%1")
    str = str:gsub("^[# -]*(.-)[# ]*$", "%1")
    str = str:gsub("#", "_")
    str = str:gsub("__+", "_")
    return str
end

function escape_ffmpeg_path(path)
    if path:sub(2,2) == ":" or package.config:sub(1,1) == '\\' then
        path = string.gsub(path, "\\", "\\\\\\\\")
        path = string.gsub(path, ":", "\\\\:")
        path = string.gsub(path, ",", "\\\\\\,")
        path = string.gsub(path, "'", "\\\\\\'")
    end
    return path
end

function cut_audio_fragment()
    local working_dir = get_output_directory()
    local video_path = mp.get_property("path")
    local video_filename = mp.get_property("filename/no-ext")

    if start_timestamp ~= nil and end_timestamp ~= nil and start_timestamp < end_timestamp then
        mp.osd_message("Encoding Audio from " .. seconds_to_time_string(start_timestamp) .. " to " .. seconds_to_time_string(end_timestamp), 2)
        local aid = mp.get_property("aid")

        if string.find(video_path, "youtube.com") then
            video_filename = string.gsub(video_filename, "watch%?v=", "")
        end

        local filename = table.concat{
            working_dir, "/", video_filename, ".",
            seconds_to_time_string(start_timestamp, true), "-",
            seconds_to_time_string(end_timestamp, true), ".m4a"
        }

        local args = {
            mpv_path, video_path,
            "--start", start_timestamp,
            "--end", end_timestamp,
            "--aid", aid,
            "--video=no",
            "--o=" .. filename
        }

        if video_path:sub(1, 4) == "http" and mp.get_property("ytdl-format") ~= "" then
            table.insert(args, #args, "--ytdl-format=" .. mp.get_property("ytdl-format"))
        end

        utils.subprocess_detached({ args = args, cancellable = false })
    end
end

function cut_video_fragment()
    local working_dir = get_output_directory()
    local video_path = mp.get_property("path")
    local video_filename = mp.get_property("filename/no-ext")
    local full_filename = mp.get_property("filename")

    local original_ext = full_filename:match("^.+(%..+)$")
    if not original_ext then original_ext = ".mp4" end
    original_ext = original_ext:lower()

    if start_timestamp ~= nil and end_timestamp ~= nil and start_timestamp < end_timestamp then
        
        -- Smart Check: Embedded memory or External file
        local sub_source = "none"
        local ext_sub_path = nil
        
        if active_sub_stream then
            if active_sub_stream.is_external then
                sub_source = "external"
                ext_sub_path = active_sub_stream.external_filename
            else
                sub_source = "embedded"
            end
        else
            local f, path = get_active_subtitle_file()
            if f then
                ext_sub_path = path
                sub_source = "external"
                f:close()
            end
        end

        if sub_source == "none" then
            mp.osd_message("Error: No active subtitle found. Press Ctrl+Shift+S first.", 3)
            return
        end

        mp.osd_message("Encoding Softsub Video from " .. seconds_to_time_string(start_timestamp) .. " to " .. seconds_to_time_string(end_timestamp), 2)
        local d = 0.2
        local t = end_timestamp - start_timestamp
        
        if string.find(video_path, "youtube.com") then
            video_filename = string.gsub(video_filename, "watch%?v=", "")
        end

        local filename = table.concat{
            working_dir, "/", video_filename, ".",
            seconds_to_time_string(start_timestamp, true), "-",
            seconds_to_time_string(end_timestamp, true), original_ext
        }

        local sub_codec = (original_ext == ".mp4") and "mov_text" or "srt"
        local args = {}

        if sub_source == "embedded" then
            args = {
                ffmpeg_path, "-y",
                "-ss", tostring(start_timestamp),
                "-i", video_path,
                "-t", tostring(t),
                "-map", "0:v:0",
                "-map", "0:a:0",
                "-map", "0:" .. active_sub_stream.ff_index,
                "-af", "afade=t=in:st=0:d=" .. d .. ",afade=t=out:st=" .. (t - d) .. ":d=" .. d,
                "-c:v", "copy",
                "-c:a", "aac",
                "-ac", "2",
                "-c:s", sub_codec, 
                filename
            }
        else
            args = {
                ffmpeg_path, "-y",
                "-ss", tostring(start_timestamp),
                "-i", video_path,
                "-ss", tostring(start_timestamp),
                "-i", ext_sub_path, 
                "-t", tostring(t),
                "-map", "0:v:0",
                "-map", "0:a:0",
                "-map", "1:0", 
                "-af", "afade=t=in:st=0:d=" .. d .. ",afade=t=out:st=" .. (t - d) .. ":d=" .. d,
                "-c:v", "copy",
                "-c:a", "aac",
                "-ac", "2",
                "-c:s", sub_codec, 
                filename
            }
        end

        utils.subprocess_detached({ args = args, cancellable = false })
    end
end

function cut_video_fragment_with_subtitles()
    local working_dir = get_output_directory()
    local video_path = mp.get_property("path")
    local video_filename = mp.get_property("filename/no-ext")
    local full_filename = mp.get_property("filename")

    local original_ext = full_filename:match("^.+(%..+)$")
    if not original_ext then original_ext = ".mp4" end
    original_ext = original_ext:lower()

    if start_timestamp ~= nil and end_timestamp ~= nil and start_timestamp < end_timestamp then
        
        -- Smart Check: Embedded memory or External file
        local sub_source = "none"
        local ext_sub_path = nil
        
        if active_sub_stream then
            if active_sub_stream.is_external then
                sub_source = "external"
                ext_sub_path = active_sub_stream.external_filename
            else
                sub_source = "embedded"
            end
        else
            local f, path = get_active_subtitle_file()
            if f then
                ext_sub_path = path
                sub_source = "external"
                f:close()
            end
        end

        if sub_source == "none" then
            mp.osd_message("Error: No active subtitle found. Press Ctrl+Shift+S first.", 3)
            return
        end

        mp.osd_message("Encoding Hardsub Fragment from " .. seconds_to_time_string(start_timestamp) .. " to " .. seconds_to_time_string(end_timestamp), 2)
        local d = 0.2
        local t = end_timestamp - start_timestamp

        local filename = table.concat{
            working_dir, "/", video_filename, ".",
            seconds_to_time_string(start_timestamp, true), "-",
            seconds_to_time_string(end_timestamp, true), ".hardsub", original_ext
        }

        local af = "afade=t=in:st=" .. start_timestamp .. ":d=" .. d .. ",afade=t=out:st=" .. (end_timestamp - d) .. ":d=" .. d .. ",asetpts=PTS-STARTPTS"
        local vf = ""
        if sub_source == "embedded" then
            vf = "subtitles=" .. escape_ffmpeg_path(video_path) .. ":si=" .. active_sub_stream.si .. ":force_style=\'FontName=Arial,FontSize=22\',setpts=PTS-STARTPTS"
        else
            vf = "subtitles=" .. escape_ffmpeg_path(ext_sub_path) .. ":force_style=\'FontName=Arial,FontSize=22\',setpts=PTS-STARTPTS"
        end

        -- Adaptive Mirror Detection
        local v_codec = mp.get_property("video-format")
        local out_codec = "h264_nvenc"
        if v_codec and string.match(v_codec, "hevc") then out_codec = "hevc_nvenc" end

        local primaries = mp.get_property("video-params/primaries")
        local is_hdr = (primaries and string.match(primaries, "bt2020"))
        local pix_fmt = is_hdr and "p010le" or "yuv420p"

        local args = {
            "cmd", "/c", "start", "cmd", "/c", 
            ffmpeg_path, "-y",
            "-hide_banner", "-v", "warning", "-stats",
            "-ss", tostring(start_timestamp),
            "-i", video_path,
            "-t", tostring(t),
            "-map", "0:v:0",
            "-map", "0:a:0",
            "-c:v", out_codec, 
            "-pix_fmt", pix_fmt,
            "-preset", "p4",
            "-cq", "23"
        }

        if is_hdr then
            table.insert(args, "-color_primaries")
            table.insert(args, "bt2020")
            table.insert(args, "-color_trc")
            table.insert(args, "smpte2084")
            table.insert(args, "-colorspace")
            table.insert(args, "bt2020nc")
        end

        table.insert(args, "-c:a")
        table.insert(args, "aac")
        table.insert(args, "-ac")
        table.insert(args, "2")
        table.insert(args, "-vf")
        table.insert(args, vf)
        table.insert(args, "-af")
        table.insert(args, af)
        table.insert(args, "-copyts")
        table.insert(args, filename)

        utils.subprocess_detached({ args = args, cancellable = false })
    end
end

------------------------------
-- Interactive Menu Handlers
------------------------------
local menu_active = false
local menu_cursor = 1
local menu_options = {}
local menu_title = "Select Subtitle:"

function close_menu()
    menu_active = false
    mp.remove_key_binding("menu-up")
    mp.remove_key_binding("menu-down")
    mp.remove_key_binding("menu-enter")
    mp.remove_key_binding("menu-esc")
    mp.osd_message("")
end

function draw_menu()
    local ass_start = mp.get_property_osd("osd-ass-cc/0")
    local ass = ass_start .. "{\\q2}{\\b1}" .. menu_title .. "{\\b0}\\N\\N"
    
    for i, opt in ipairs(menu_options) do
        if i == menu_cursor then
            ass = ass .. "{\\c&H00FFFF&}▶ " .. opt.label .. "\\N"
        else
            ass = ass .. "{\\c&HFFFFFF&}  " .. opt.label .. "\\N"
        end
    end
    mp.osd_message(ass, 1000)
end

function menu_up()
    if menu_cursor > 1 then menu_cursor = menu_cursor - 1 end
    draw_menu()
end

function menu_down()
    if menu_cursor < #menu_options then menu_cursor = menu_cursor + 1 end
    draw_menu()
end

function menu_enter()
    local selected = menu_options[menu_cursor]
    close_menu()
    if selected and selected.action then selected.action() end
end

------------------------------
-- Subtitle Selection Menu
------------------------------

function extract_all_to_folder(working_dir, video_path, video_filename, embedded_subs)
    local subs_folder = table.concat({working_dir, "/", video_filename, "_extracted_subs"})

    if package.config:sub(1,1) == '\\' then
        local win_folder = subs_folder:gsub("/", "\\")
        utils.subprocess({ args = {"cmd", "/c", "mkdir", win_folder}, cancellable = false })
    else
        utils.subprocess({ args = {"mkdir", "-p", subs_folder}, cancellable = false })
    end

    for _, sub in ipairs(embedded_subs) do
        local ext = (sub.codec == "subrip" or sub.codec == "srt") and ".srt" or ".ass"
        local out_filename = table.concat({
            subs_folder, "/", video_filename, "_track", sub.index, "_", sub.lang, ext
        })
        
        local args = { ffmpeg_path, "-y", "-i", video_path, "-map", "0:" .. sub.ff_index, out_filename }
        utils.subprocess_detached({ args = args, cancellable = false })
    end
    mp.osd_message("Extracted " .. #embedded_subs .. " track(s) to subfolder.", 3)
end

function extract_embedded_subtitles()
    local working_dir = get_output_directory()
    local video_path = mp.get_property("path")
    local video_filename = mp.get_property("filename/no-ext")

    if video_path == nil or video_path:sub(1, 4) == "http" then
        mp.osd_message("Cannot select subtitles from a web stream", 2)
        return
    end

    local tracks_count = mp.get_property_number("track-list/count")
    local available_subs = {}
    local sub_si_counter = 0

    for i = 0, tracks_count - 1 do
        local track_type = mp.get_property(string.format("track-list/%d/type", i))
        local is_external = mp.get_property_bool(string.format("track-list/%d/external", i))
        
        if track_type == "sub" then
            local ff_index = mp.get_property_number(string.format("track-list/%d/ff-index", i))
            local lang = mp.get_property(string.format("track-list/%d/lang", i))
            local title = mp.get_property(string.format("track-list/%d/title", i))
            local codec = mp.get_property(string.format("track-list/%d/codec", i))
            local ext_filename = nil

            if is_external then
                ext_filename = mp.get_property(string.format("track-list/%d/external-filename", i))
            end
            
            if lang == nil or lang == "" then lang = "und" end
            if title == nil then title = "" end
            if codec == nil then codec = "unknown" end
            
            table.insert(available_subs, {
                index = i,
                ff_index = ff_index,
                si = sub_si_counter,
                lang = lang,
                title = title,
                codec = codec,
                is_external = is_external,
                external_filename = ext_filename
            })
            
            if not is_external then
                sub_si_counter = sub_si_counter + 1
            end
        end
    end

    if #available_subs == 0 then
        mp.osd_message("No subtitles found", 2)
        return
    end

    menu_options = {}
    table.insert(menu_options, {
        label = "Extract ALL embedded tracks to subfolder",
        action = function()
            local embeds = {}
            for _, s in ipairs(available_subs) do
                if not s.is_external then table.insert(embeds, s) end
            end
            extract_all_to_folder(working_dir, video_path, video_filename, embeds)
        end
    })

    for _, sub in ipairs(available_subs) do
        local label_text
        local ext_mark = sub.is_external and "[Ext] " or ""
        if sub.title ~= "" then
            label_text = string.format("Remember Track %d %s[%s] (%s) - %s", sub.index, ext_mark, sub.lang, sub.title, sub.codec)
        else
            label_text = string.format("Remember Track %d %s[%s] - %s", sub.index, ext_mark, sub.lang, sub.codec)
        end
        
        table.insert(menu_options, {
            label = label_text,
            action = function()
                if sub.codec == "pgssub" or sub.codec == "dvd_subtitle" then
                    mp.osd_message("Error: Image subtitle (" .. sub.codec .. ") cannot be cut.", 4)
                else
                    active_sub_stream = sub
                    active_sub_path = nil
                    mp.osd_message("Track " .. sub.index .. " memorized for cuts!", 3)
                end
            end
        })
    end

    menu_title = "Select Subtitle to MEMORIZE:"
    menu_cursor = 1
    menu_active = true
    
    mp.add_forced_key_binding("UP", "menu-up", menu_up)
    mp.add_forced_key_binding("DOWN", "menu-down", menu_down)
    mp.add_forced_key_binding("ENTER", "menu-enter", menu_enter)
    mp.add_forced_key_binding("ESC", "menu-esc", close_menu)
    
    draw_menu()
end

------------------------------
-- Full Video Hardsub Logic
------------------------------

function encode_full_video_with_hardsub(working_dir, video_path, video_filename, sub_si)
    mp.osd_message("Encoding Full Video with Hardsub (Stream " .. sub_si .. ")...", 3)

    local ff_aid = 0
    local filename = table.concat{
        working_dir, "/", video_filename, ".full_hardsub.mp4"
    }

    local vf = "subtitles=" .. escape_ffmpeg_path(video_path) .. ":si=" .. sub_si .. ":force_style=\'FontName=Arial,FontSize=22\'"

    -- Adaptive Mirror Detection
    local v_codec = mp.get_property("video-format")
    local out_codec = "h264_nvenc"
    if v_codec and string.match(v_codec, "hevc") then out_codec = "hevc_nvenc" end

    local primaries = mp.get_property("video-params/primaries")
    local is_hdr = (primaries and string.match(primaries, "bt2020"))
    local pix_fmt = is_hdr and "p010le" or "yuv420p"

    local args = {
        "cmd", "/c", "start", "cmd", "/c",
        ffmpeg_path, "-y",
        "-hide_banner", "-v", "warning", "-stats", 
        "-i", video_path,
        "-map", "0:v:0",
        "-map", "0:a:" .. ff_aid,
        "-c:v", out_codec, 
        "-pix_fmt", pix_fmt,
        "-preset", "p4",
        "-cq", "23"
    }

    if is_hdr then
        table.insert(args, "-color_primaries")
        table.insert(args, "bt2020")
        table.insert(args, "-color_trc")
        table.insert(args, "smpte2084")
        table.insert(args, "-colorspace")
        table.insert(args, "bt2020nc")
    end

    table.insert(args, "-c:a")
    table.insert(args, "aac")
    table.insert(args, "-ac")
    table.insert(args, "2")
    table.insert(args, "-vf")
    table.insert(args, vf)
    table.insert(args, filename)

    utils.subprocess_detached({ args = args, cancellable = false })
end

function menu_hardsub_full_video()
    local working_dir = get_output_directory()
    local video_path = mp.get_property("path")
    local video_filename = mp.get_property("filename/no-ext")

    if video_path == nil or video_path:sub(1, 4) == "http" then
        mp.osd_message("Cannot hardsub directly from a web stream", 2)
        return
    end

    local tracks_count = mp.get_property_number("track-list/count")
    local embedded_subs = {}
    local sub_si_counter = 0

    for i = 0, tracks_count - 1 do
        local track_type = mp.get_property(string.format("track-list/%d/type", i))
        local is_external = mp.get_property_bool(string.format("track-list/%d/external", i))
        
        if track_type == "sub" then
            if not is_external then
                local lang = mp.get_property(string.format("track-list/%d/lang", i))
                local title = mp.get_property(string.format("track-list/%d/title", i))
                local codec = mp.get_property(string.format("track-list/%d/codec", i))
                
                if lang == nil or lang == "" then lang = "und" end
                if title == nil then title = "" end
                if codec == nil then codec = "unknown" end
                
                table.insert(embedded_subs, {
                    index = i,
                    si = sub_si_counter,
                    lang = lang,
                    title = title,
                    codec = codec
                })
                sub_si_counter = sub_si_counter + 1
            end
        end
    end

    if #embedded_subs == 0 then
        mp.osd_message("No embedded subtitles found to hardsub", 2)
        return
    end

    menu_options = {}
    for _, sub in ipairs(embedded_subs) do
        local label_text
        if sub.title ~= "" then
            label_text = string.format("Hardsub Track %d [%s] (%s) - %s", sub.index, sub.lang, sub.title, sub.codec)
        else
            label_text = string.format("Hardsub Track %d [%s] - %s", sub.index, sub.lang, sub.codec)
        end
        
        table.insert(menu_options, {
            label = label_text,
            action = function()
                if sub.codec == "pgssub" or sub.codec == "dvd_subtitle" then
                    mp.osd_message("Error: Unsupported image-based subtitle (" .. sub.codec .. "). Select an SRT track.", 4)
                else
                    encode_full_video_with_hardsub(working_dir, video_path, video_filename, sub.si)
                end
            end
        })
    end

    menu_title = "Select Subtitle to Hardsub (Full Video):"
    menu_cursor = 1
    menu_active = true
    
    mp.add_forced_key_binding("UP", "menu-up", menu_up)
    mp.add_forced_key_binding("DOWN", "menu-down", menu_down)
    mp.add_forced_key_binding("ENTER", "menu-enter", menu_enter)
    mp.add_forced_key_binding("ESC", "menu-esc", close_menu)
    
    draw_menu()
end

mp.register_event("seek", on_seek)
mp.register_event("playback-restart", on_playback_restart)
mp.observe_property("pause", "bool", on_pause_change)

function cut_video_fragment_raw()
    local working_dir = get_output_directory()
    local video_path = mp.get_property("path")
    local video_filename = mp.get_property("filename/no-ext")
    local full_filename = mp.get_property("filename")

    local original_ext = full_filename:match("^.+(%..+)$")
    if not original_ext then original_ext = ".mp4" end
    original_ext = original_ext:lower()

    if start_timestamp ~= nil and end_timestamp ~= nil and start_timestamp < end_timestamp then
        mp.osd_message("Encoding Raw Fragment (No Subs) from " .. seconds_to_time_string(start_timestamp) .. " to " .. seconds_to_time_string(end_timestamp), 2)
        local t = end_timestamp - start_timestamp

        local filename = table.concat{
            working_dir, "/", video_filename, ".",
            seconds_to_time_string(start_timestamp, true), "-",
            seconds_to_time_string(end_timestamp, true), ".raw", original_ext
        }

        local args = {
            "cmd", "/c", "start", "cmd", "/c", 
            ffmpeg_path, "-y",
            "-hide_banner", "-v", "warning", "-stats",
            "-ss", tostring(start_timestamp),
            "-i", video_path,
            "-t", tostring(t),
            "-map", "0:v:0",
            "-map", "0:a:0",
            "-c", "copy", -- Bypasses encoding for an instant, perfect copy
            filename      -- Removed -copyts so the video starts at 0:00
        }

        utils.subprocess_detached({ args = args, cancellable = false })
    end
end

------------------------------
-- Keybindings
------------------------------

mp.add_key_binding("ctrl+shift+s", "extract-embedded-subtitles", extract_embedded_subtitles)
mp.add_key_binding("ctrl+shift+h", "menu-hardsub-full-video", menu_hardsub_full_video)

mp.add_key_binding("w", "set-start-timestamp", set_start_timestamp)
mp.add_key_binding("e", "set-end-timestamp", set_end_timestamp)

mp.add_key_binding("ctrl+w", "replay-from-the-start-timestamp", replay_from_the_start_timestamp)
mp.add_key_binding("ctrl+e", "replay-the-last-n-seconds-until-the-end-timestamp", replay_the_last_n_seconds)
mp.add_key_binding("ctrl+r", "reset-timestamps", reset_timestamps)

mp.add_key_binding("ctrl+z", "cut-audio-fragment", cut_audio_fragment)
mp.add_key_binding("ctrl+x", "cut-video-fragment", cut_video_fragment)
mp.add_key_binding("ctrl+c", "cut-video-fragment-with-subtitles", cut_video_fragment_with_subtitles)
mp.add_key_binding("ctrl+v", "cut-video-fragment-raw", cut_video_fragment_raw)