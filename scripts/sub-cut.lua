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
--     ctrl+shift+s - export subtitle track(s) to files (with confirmation)
--     (subtitle cuts ask which subtitle to use at export time)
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

-- sub-cut never changes containers: video outputs keep the source
-- file's extension (convert.lua is the tool for changing type/codec).
-- The re-encode paths (chapter cuts, hardsubs) emit H.264/AAC, which
-- are only valid in MP4/MOV-family and Matroska containers; other
-- source containers (WebM, AVI, ...) get a clear error up front
-- instead of an ffmpeg failure 30s later.
local function source_container_ext()
    local filename = mp.get_property("filename") or ""
    local ext = filename:match("^.*(%..+)$")
    return ext and ext:lower() or ".mp4"
end

local function is_mp4_family(ext)
    return ext == ".mp4" or ext == ".m4v"
end

local function is_supported_reencode_container(ext)
    return is_mp4_family(ext) or ext == ".mkv" or ext == ".mov"
end

-- Text subtitle codec to mux softsubs into for a given output container:
-- mov_text where the container is MOV/MP4-family, SRT elsewhere (MKV).
local function softsub_codec_for_container(ext)
    if is_mp4_family(ext) or ext == ".mov" then return "mov_text" end
    return "srt"
end

-- Codec to use for the chosen softsub track: MKV output carries the
-- track over untouched (stream copy) whatever its type -- ASS styling,
-- SRT, WebVTT and bitmap tracks alike. MP4/MOV output must convert
-- text to mov_text and cannot carry image tracks at all (the callers'
-- guards reject those before reaching here).
local function softsub_codec(sub, ext)
    if ext == ".mkv" then return "copy" end
    return softsub_codec_for_container(ext)
end

------- Script Options -------
mpv_path = [[mpv]]
ffmpeg_path = [[ffmpeg]]
srt_file_extensions = {".srt", ".en.srt", ".eng.srt", ".ass", ".vtt", ".sup", ".idx"}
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

------------------------------
-- Subtitle classification / hardsub specs
------------------------------
-- Text-based subs (ass/ssa/srt/...) are rendered by libass via the
-- `subtitles` filter. Image-based subs (PGS, DVD/VobSub, DVB, XSUB) are
-- already bitmaps: libass cannot read them, but they can be composited
-- onto the video with the `overlay` filter as a second video stream.
local IMAGE_SUB_CODECS = {
    pgssub = true, hdmv_pgs_subtitle = true,
    dvd_subtitle = true, vobsub = true,
    dvb_subtitle = true, xsub = true,
}

function subtitle_codec_from_path(path)
    if not path then return "unknown" end
    local ext = (path:lower():match("%.([^.]+)$") or "")
    if ext == "sup" then return "pgssub" end
    if ext == "idx" then return "dvd_subtitle" end
    if ext == "ass" or ext == "ssa" then return "ass" end
    return "subrip"
end

function is_image_sub(sub)
    if not sub then return false end
    if sub.codec and sub.codec ~= "unknown" then
        return IMAGE_SUB_CODECS[sub.codec] or false
    end
    if sub.is_external then
        return IMAGE_SUB_CODECS[subtitle_codec_from_path(sub.external_filename)] or false
    end
    return false
end

-- The subtitle last picked at export time, else an auto-detected external
-- file next to the video. (Exports now ask via pick_subtitle_for_export;
-- this remains as a fallback resolver.)
function resolve_remembered_sub()
    if active_sub_stream then return active_sub_stream end
    local f, path = get_active_subtitle_file()
    if f then
        f:close()
        return { is_external = true, external_filename = path, codec = subtitle_codec_from_path(path) }
    end
    return nil
end

-- Every subtitle track mpv knows about for the current file, in track
-- order, plus a sidecar external file (next to the video) if mpv has not
-- loaded it as a track. Each entry: {index, ff_index, si, lang, title,
-- codec, is_external, external_filename}.
function build_sub_track_list()
    local tracks_count = mp.get_property_number("track-list/count") or 0
    local subs = {}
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

            subs[#subs + 1] = {
                index = i,
                ff_index = ff_index,
                si = sub_si_counter,
                lang = lang,
                title = title,
                codec = codec,
                is_external = is_external,
                external_filename = ext_filename,
            }
            if not is_external then sub_si_counter = sub_si_counter + 1 end
        end
    end

    -- Sidecar file sitting next to the video that mpv did not load.
    local f, path = get_active_subtitle_file()
    if f then
        f:close()
        local norm = function(p) return p and p:gsub("\\", "/"):lower() end
        local already = false
        for _, s in ipairs(subs) do
            if norm(s.external_filename) == norm(path) then already = true break end
        end
        if not already then
            subs[#subs + 1] = {
                index = -1,
                ff_index = nil,
                si = nil,
                lang = "und",
                title = path:match("[^/\\]+$") or path,
                codec = subtitle_codec_from_path(path),
                is_external = true,
                external_filename = path,
            }
        end
    end

    return subs
end

function sub_menu_label(sub)
    local ext_mark = sub.is_external and "[Ext] " or ""
    local label
    if sub.index and sub.index >= 0 then
        if sub.title ~= "" then
            label = string.format("Track %d %s[%s] (%s) - %s", sub.index, ext_mark, sub.lang, sub.title, sub.codec)
        else
            label = string.format("Track %d %s[%s] - %s", sub.index, ext_mark, sub.lang, sub.codec)
        end
    else
        label = string.format("%s%s - %s", ext_mark, sub.title, sub.codec)
    end
    if is_image_sub(sub) then label = label .. " (image)" end
    return label
end

-- Ask which subtitle to use for an export. allow_image=false hides
-- image-based tracks (used for softsub into MP4/MOV, whose muxers have
-- no bitmap subtitle codec; MKV softsub allows them -- see below).
-- on_pick(sub) runs with the chosen track; ESC cancels the whole
-- export. The menu opens on the track picked last time (or the
-- currently displayed subtitle), so ENTER twice is enough in the
-- common case.
function pick_subtitle_for_export(allow_image, on_pick, allow_all)
    local subs = build_sub_track_list()
    local options = {}
    local default_cursor = 1
    local wanted = (active_sub_stream and active_sub_stream.index) or mp.get_property_number("sid")

    -- Softsub only: an "All embedded tracks" entry, when there are at
    -- least two embedded tracks the picker may offer. It passes a
    -- sentinel {all=true, tracks={...}} to on_pick instead of one track.
    local eligible_embedded = {}
    for _, sub in ipairs(subs) do
        if not sub.is_external and (allow_image or not is_image_sub(sub)) then
            eligible_embedded[#eligible_embedded + 1] = sub
        end
    end
    if allow_all and #eligible_embedded >= 2 then
        options[#options + 1] = {
            label = string.format("All embedded subtitle tracks (%d)", #eligible_embedded),
            action = function()
                active_sub_stream = { all = true, index = -2 }
                on_pick({ all = true, index = -2, tracks = eligible_embedded })
            end,
        }
        default_cursor = 2 -- first real track, keeping ENTER-ENTER quick
    end

    for _, sub in ipairs(subs) do
        if allow_image or not is_image_sub(sub) then
            if sub.index == wanted then default_cursor = #options + 1 end
            options[#options + 1] = {
                label = sub_menu_label(sub),
                action = function()
                    active_sub_stream = sub
                    on_pick(sub)
                end,
            }
        end
    end

    if #options == 0 then
        if allow_image then
            mp.osd_message("No subtitle tracks found in this file", 3)
        else
            mp.osd_message("No text subtitle tracks found in this file", 3)
        end
        return
    end

    open_subcut_menu(allow_image and "Which subtitle?" or "Which subtitle? (softsub)", options, default_cursor)
end

-- Build everything needed to burn `sub` into an encode:
--   text:  spec.vf     -> pass as `-vf`
--   image: spec.filter -> pass as `-filter_complex`, map spec.map ("[vout]")
--          spec.extra_inputs -> extra `-ss ... -i ...` arguments to insert
--                               right after the main input
-- seek_seconds: when the encode is input-seeked (fragment/chapter cuts),
-- an external image sub is seeked by the same amount to stay in sync.
function build_hardsub_spec(sub, video_path, seek_seconds, shift_pts)
    if not sub then return nil end

    if is_image_sub(sub) then
        local spec = { kind = "image", map = "[vout]" }
        if sub.is_external then
            if shift_pts then
                spec.filter = "[0:v]setpts=PTS-STARTPTS[v0];[1:0]setpts=PTS-STARTPTS[s0];[v0][s0]overlay=0:0:format=rgb[vout]"
            else
                spec.filter = "[0:v][1:0]overlay=0:0:format=rgb[vout]"
            end
            spec.extra_inputs = {}
            if seek_seconds then
                table.insert(spec.extra_inputs, "-ss")
                table.insert(spec.extra_inputs, string.format("%.3f", seek_seconds))
            end
            table.insert(spec.extra_inputs, "-i")
            table.insert(spec.extra_inputs, sub.external_filename)
        else
            local sub_spec = sub.ff_index and ("0:" .. sub.ff_index) or ("0:s:" .. (sub.si or 0))
            if shift_pts then
                -- Both inputs get the same shift so overlay sync is kept
                -- while output timestamps start at zero (input-seeked cuts
                -- with -copyts would otherwise start at the seek point).
                spec.filter = "[0:v]setpts=PTS-STARTPTS[v0];[" .. sub_spec .. "]setpts=PTS-STARTPTS[s0];[v0][s0]overlay=0:0:format=rgb[vout]"
            else
                spec.filter = "[0:v][" .. sub_spec .. "]overlay=0:0:format=rgb[vout]"
            end
        end
        return spec
    end

    local vf
    if sub.is_external then
        vf = "subtitles=" .. escape_ffmpeg_path(sub.external_filename)
    else
        vf = "subtitles=" .. escape_ffmpeg_path(video_path) .. ":si=" .. (sub.si or 0)
    end
    vf = vf .. ":force_style=\'FontName=Arial,FontSize=22\'"
    if shift_pts then vf = vf .. ",setpts=PTS-STARTPTS" end
    return { kind = "text", vf = vf, map = "0:v:0" }
end

-- Insert extra input arguments right after `anchor` (the main input path),
-- so they land before any output options.
function insert_args_after(args, anchor, new_args)
    if not new_args then return end
    for i, v in ipairs(args) do
        if v == anchor then
            for j = #new_args, 1, -1 do table.insert(args, i + 1, new_args[j]) end
            return
        end
    end
end

------------------------------
-- Silent encode progress (no console window)
------------------------------
-- Re-encode jobs run detached (no terminal) and report progress through
-- an ffmpeg -progress file. A periodic timer polls it and draws the
-- percentage top-right (ASS alignment). Output is written to
-- "<final>.part" and renamed only after ffmpeg reports progress=end
-- with a stable file size, so a leftover .part always means the encode
-- never verified as complete (mpv closed, stall, crash).
local encode_jobs = {}
local encode_timer = nil

local function container_format_for_ext(ext)
    local map = { mp4 = "mp4", m4v = "mp4", mkv = "matroska", mov = "mov", avi = "avi", webm = "webm" }
    return map[(ext or ""):lower():gsub("^%.", "")]
end

local function read_encode_progress(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    if not text then return nil end
    -- ffmpeg appends one block per update: only the last sample counts.
    local last_us = nil
    for us in text:gmatch("out_time_us=(%d+)") do last_us = tonumber(us) end
    if last_us == nil then
        for us in text:gmatch("out_time_ms=(%d+)") do last_us = tonumber(us) end
    end
    local finished = text:find("\nprogress=end") ~= nil or text:match("^progress=end") ~= nil
    return { us = last_us, finished = finished }
end

local function draw_encode_progress()
    if #encode_jobs == 0 then return end
    local ass_start = mp.get_property_osd("osd-ass-cc/0")
    local ass = ass_start .. "{\\an9\\b1}"
    for i, job in ipairs(encode_jobs) do
        local pct = ""
        if job.duration and job.duration > 0 and job.us then
            local p = math.floor(job.us / (job.duration * 1000000) * 100 + 0.5)
            if p > 100 then p = 100 end
            pct = " " .. p .. "%"
        end
        ass = ass .. job.label .. ":" .. pct
        if i < #encode_jobs then ass = ass .. "\\N" end
    end
    mp.osd_message(ass, 1)
end

local function poll_encode_jobs()
    for i = #encode_jobs, 1, -1 do
        local job = encode_jobs[i]
        local prog = read_encode_progress(job.progress_path)
        if prog and prog.us and prog.us ~= job.us then
            job.us = prog.us
            job.stall = 0
        elseif not (prog and prog.finished) then
            job.stall = job.stall + 1
        end

        if prog and prog.finished then
            -- progress=end lands just before the muxer closes; rename
            -- once the output size is stable across two polls.
            local info = job.part_path and utils.file_info(job.part_path)
            local size = info and info.size or nil
            if size ~= nil and size == job.last_size then
                job.stable = job.stable + 1
            else
                job.stable = 0
                job.last_size = size
            end
            if job.stable >= 1 then
                os.remove(job.progress_path)
                if job.part_path then os.rename(job.part_path, job.final_path) end
                table.remove(encode_jobs, i)
                mp.osd_message(job.label .. " done: " .. job.final_name, 4)
            end
        elseif job.stall > 60 then -- ~30s without any progress
            os.remove(job.progress_path)
            if job.part_path then os.remove(job.part_path) end
            table.remove(encode_jobs, i)
            mp.osd_message(job.label .. " failed (stalled): " .. job.final_name, 5)
        end
    end
    draw_encode_progress()
    if #encode_jobs == 0 and encode_timer then encode_timer:kill() end
end

-- Decide output/progress paths for an encode. Does not start tracking;
-- call register_encode() right before launching ffmpeg (after every
-- validation that might abort the cut).
local function encode_paths(final_path, force_ext)
    local ext = force_ext or final_path:match("%.([^.]+)$")
    local fmt = container_format_for_ext(ext)
    local part_path = fmt and (final_path .. ".part") or nil
    return {
        final_path = final_path,
        final_name = final_path:match("[^/\\]+$") or final_path,
        part_path = part_path,
        out_path = part_path or final_path,
        format = fmt,
        progress_path = final_path .. ".progress",
    }
end

local function register_encode(label, paths, duration)
    paths.label = label
    paths.duration = duration
    paths.stall = 0
    paths.stable = 0
    encode_jobs[#encode_jobs + 1] = paths
    if not encode_timer then
        encode_timer = mp.add_periodic_timer(0.5, poll_encode_jobs)
    end
    encode_timer:resume()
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
            seconds_to_time_string(end_timestamp, true), (source_container_ext() == ".mkv" and ".mka" or ".m4a")
        }

        -- mpv's CLI requires --opt=value form (separate argv entries
        -- make the child exit with "option requires parameter").
        local args = {
            mpv_path, video_path,
            "--start=" .. start_timestamp,
            "--end=" .. end_timestamp,
            "--aid=" .. aid,
            "--video=no",
            "--o=" .. filename
        }

        if video_path:sub(1, 4) == "http" and mp.get_property("ytdl-format") ~= "" then
            table.insert(args, #args, "--ytdl-format=" .. mp.get_property("ytdl-format"))
        end

        utils.subprocess_detached({ args = args, cancellable = false })
    end
end

function cut_video_fragment(preset_sub)
    local working_dir = get_output_directory()
    local video_path = mp.get_property("path")
    local video_filename = mp.get_property("filename/no-ext")

    local original_ext = source_container_ext()

    if start_timestamp ~= nil and end_timestamp ~= nil and start_timestamp < end_timestamp then
        
        -- Ask which subtitle to use. Image-based tracks are only
        -- offered for MKV output, where they stream-copy across
        -- untouched; MP4/MOV muxers cannot hold bitmap subs.
        -- The choice is passed back in on retry.
        if not preset_sub then
            pick_subtitle_for_export(original_ext == ".mkv", function(chosen) cut_video_fragment(chosen) end, true)
            return
        end
        active_sub_stream = preset_sub

        -- Safety net (the picker already hides them for MP4/MOV):
        -- bitmap subs cannot be muxed into MP4/MOV softsub. Burn them
        -- instead, or use an MKV source where they copy across as-is.
        if is_image_sub(preset_sub) and original_ext ~= ".mkv" then
            mp.osd_message("Error: Image-based subtitles cannot be muxed into MP4/MOV. Use Hardsub (Ctrl+C) instead.", 4)
            return
        end

        local sub_source = preset_sub.is_external and "external" or "embedded"
        local ext_sub_path = preset_sub.external_filename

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

        local sub_codec = softsub_codec(preset_sub, original_ext)
        local args = {}

        if sub_source == "embedded" then
            args = {
                ffmpeg_path, "-y",
                "-ss", tostring(start_timestamp),
                "-i", video_path,
                "-t", tostring(t),
                "-map", "0:v:0",
                "-map", "0:a:0",
                "-af", "afade=t=in:st=0:d=" .. d .. ",afade=t=out:st=" .. (t - d) .. ":d=" .. d,
                "-c:v", "copy",
                "-c:a", "aac",
                "-ac", "2",
                "-c:s", sub_codec,
                filename
            }
            -- Single chosen track, or every eligible embedded track
            -- when the picker's "All" entry was chosen. Maps are
            -- inserted just before the output filename.
            local tracks = preset_sub.all and preset_sub.tracks or { preset_sub }
            for _, tr in ipairs(tracks) do
                table.insert(args, #args, "-map")
                table.insert(args, #args, "0:" .. tr.ff_index)
            end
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

function cut_video_fragment_with_subtitles(preset_sub)
    local working_dir = get_output_directory()
    local video_path = mp.get_property("path")
    local video_filename = mp.get_property("filename/no-ext")

    local original_ext = source_container_ext()

    if start_timestamp ~= nil and end_timestamp ~= nil and start_timestamp < end_timestamp then

        if not is_supported_reencode_container(original_ext) then
            mp.osd_message("Cannot hardsub into a " .. original_ext .. " file (H.264/AAC needs MP4/MKV/MOV). Use Convert to change type first.", 4)
            return
        end

        -- Ask which subtitle to use; the choice is passed back on retry.
        if not preset_sub then
            pick_subtitle_for_export(true, function(chosen) cut_video_fragment_with_subtitles(chosen) end)
            return
        end
        local sub = preset_sub
        local hs = build_hardsub_spec(sub, video_path, start_timestamp, true)

        mp.osd_message("Encoding Hardsub Fragment from " .. seconds_to_time_string(start_timestamp) .. " to " .. seconds_to_time_string(end_timestamp), 2)
        local d = 0.2
        local t = end_timestamp - start_timestamp

        local filename = table.concat{
            working_dir, "/", video_filename, ".",
            seconds_to_time_string(start_timestamp, true), "-",
            seconds_to_time_string(end_timestamp, true), ".hardsub", original_ext
        }

        local af = "afade=t=in:st=" .. start_timestamp .. ":d=" .. d .. ",afade=t=out:st=" .. (end_timestamp - d) .. ":d=" .. d .. ",asetpts=PTS-STARTPTS"

        -- Adaptive Mirror Detection
        local v_codec = mp.get_property("video-format")
        local out_codec = "h264_nvenc"
        if v_codec and string.match(v_codec, "hevc") then out_codec = "hevc_nvenc" end

        local primaries = mp.get_property("video-params/primaries")
        local is_hdr = (primaries and string.match(primaries, "bt2020"))
        local pix_fmt = is_hdr and "p010le" or "yuv420p"

        local enc = encode_paths(filename, original_ext)

        local args = {
            ffmpeg_path, "-y",
            "-hide_banner", "-loglevel", "error", "-progress", enc.progress_path, "-nostats",
            "-ss", tostring(start_timestamp),
            "-i", video_path,
            "-t", tostring(t),
            "-map", hs.map,
            "-map", "0:a:0",
            "-c:v", out_codec, 
            "-pix_fmt", pix_fmt,
            "-preset", "p4",
            "-cq", "23"
        }
        insert_args_after(args, video_path, hs.extra_inputs)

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
        if hs.kind == "image" then
            table.insert(args, "-filter_complex")
            table.insert(args, hs.filter)
        else
            table.insert(args, "-vf")
            table.insert(args, hs.vf)
        end
        table.insert(args, "-af")
        table.insert(args, af)
        table.insert(args, "-copyts")
        if enc.format then
            table.insert(args, "-f")
            table.insert(args, enc.format)
        end
        table.insert(args, enc.out_path)

        register_encode("Hardsub cut", enc, t)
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
-- Sliding-window scrolling: draw_menu only renders this many entries at a
-- time and scrolls the window when the cursor hits an edge, so long menus
-- (e.g. 40+ chapters) never run off the bottom of the screen.
local MENU_WINDOW = 15
local menu_top = 1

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
    local total = #menu_options

    -- Keep the cursor visible; only move the window when it hits an edge.
    local first = menu_top
    if total <= MENU_WINDOW then
        first = 1
    else
        if menu_cursor < first then first = menu_cursor end
        if menu_cursor > first + MENU_WINDOW - 1 then first = menu_cursor - MENU_WINDOW + 1 end
        if first > total - MENU_WINDOW + 1 then first = total - MENU_WINDOW + 1 end
        if first < 1 then first = 1 end
    end
    menu_top = first
    local last = math.min(total, first + MENU_WINDOW - 1)

    local title = menu_title
    if total > MENU_WINDOW then
        title = string.format("%s (%d-%d of %d)", menu_title, first, last, total)
    end
    local ass = ass_start .. "{\\q2}{\\b1}" .. title .. "{\\b0}\\N\\N"

    for i = first, last do
        local opt = menu_options[i]
        if i == menu_cursor then
            ass = ass .. "{\\c&H00FFFF&}> " .. opt.label .. "\\N"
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

-- (Re)open the OSD menu. Re-adding the forced key bindings makes chained
-- menus possible: menu_enter closes the current menu before running the
-- selected action, so an action that calls this helper opens the next page.
function open_subcut_menu(title, options, start_cursor)
    menu_title = title
    menu_options = options
    menu_cursor = start_cursor or 1
    if menu_cursor < 1 then menu_cursor = 1 end
    if menu_cursor > #options then menu_cursor = #options end
    menu_top = 1
    menu_active = true

    mp.add_forced_key_binding("UP", "menu-up", menu_up)
    mp.add_forced_key_binding("DOWN", "menu-down", menu_down)
    mp.add_forced_key_binding("ENTER", "menu-enter", menu_enter)
    mp.add_forced_key_binding("ESC", "menu-esc", close_menu)

    draw_menu()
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
        -- Image-based tracks are copied out as bitmap files (.sup/.sub);
        -- they cannot be converted to a text format.
        local ext
        if sub.codec == "pgssub" or sub.codec == "hdmv_pgs_subtitle" then
            ext = ".sup"
        elseif sub.codec == "dvd_subtitle" or sub.codec == "vobsub" then
            ext = ".sub"
        elseif sub.codec == "subrip" or sub.codec == "srt" then
            ext = ".srt"
        else
            ext = ".ass"
        end
        local out_filename = table.concat({
            subs_folder, "/", video_filename, "_track", sub.index, "_", sub.lang, ext
        })
        
        local args = { ffmpeg_path, "-y", "-i", video_path, "-map", "0:" .. sub.ff_index }
        if is_image_sub(sub) then
            table.insert(args, "-c:s")
            table.insert(args, "copy")
        end
        table.insert(args, out_filename)
        utils.subprocess_detached({ args = args, cancellable = false })
    end
    mp.osd_message("Extracted " .. #embedded_subs .. " track(s) to subfolder.", 3)
end

function extract_embedded_subtitles()
    local working_dir = get_output_directory()
    local video_path = mp.get_property("path")
    local video_filename = mp.get_property("filename/no-ext")

    if video_path == nil or video_path:sub(1, 4) == "http" then
        mp.osd_message("Cannot export subtitles from a web stream", 2)
        return
    end

    local available_subs = build_sub_track_list()

    if #available_subs == 0 then
        mp.osd_message("No embedded subtitles to export", 2)
        return
    end

    local embeds = {}
    for _, s in ipairs(available_subs) do
        if not s.is_external then table.insert(embeds, s) end
    end
    if #embeds == 0 then
        mp.osd_message("No embedded subtitles to export", 2)
        return
    end

    -- Standalone subtitle export: picking a track asks for confirmation
    -- before anything is written to disk.
    local function confirm_extract(title, tracks)
        open_subcut_menu(title, {
            { label = "Yes, extract", action = function() extract_all_to_folder(working_dir, video_path, video_filename, tracks) end },
            { label = "No, cancel", action = function() end },
        })
    end

    menu_options = {}
    table.insert(menu_options, {
        label = "Extract ALL embedded tracks to subfolder",
        action = function()
            confirm_extract("Extract all " .. #embeds .. " subtitle tracks?", embeds)
        end
    })

    for _, sub in ipairs(embeds) do
        table.insert(menu_options, {
            label = "Export " .. sub_menu_label(sub),
            action = function()
                confirm_extract(string.format("Extract Track %d [%s] %s?", sub.index, sub.lang, sub.codec), { sub })
            end
        })
    end

    open_subcut_menu("Export Subtitles:", menu_options)
end

------------------------------
-- Full Video Hardsub Logic
------------------------------

function encode_full_video_with_hardsub(working_dir, video_path, video_filename, sub)
    local original_ext = source_container_ext()
    local hs = build_hardsub_spec(sub, video_path, nil, false)
    mp.osd_message("Encoding Full Video with Hardsub (" .. (sub.codec or "subtitle") .. ")...", 3)

    local ff_aid = 0
    local filename = table.concat{
        working_dir, "/", video_filename, ".full_hardsub", original_ext
    }

    -- Adaptive Mirror Detection
    local v_codec = mp.get_property("video-format")
    local out_codec = "h264_nvenc"
    if v_codec and string.match(v_codec, "hevc") then out_codec = "hevc_nvenc" end

    local primaries = mp.get_property("video-params/primaries")
    local is_hdr = (primaries and string.match(primaries, "bt2020"))
    local pix_fmt = is_hdr and "p010le" or "yuv420p"

    local enc = encode_paths(filename, original_ext)

    local args = {
        ffmpeg_path, "-y",
        "-hide_banner", "-loglevel", "error", "-progress", enc.progress_path, "-nostats",
        "-i", video_path,
        "-map", hs.map,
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
    if hs.kind == "image" then
        table.insert(args, "-filter_complex")
        table.insert(args, hs.filter)
    else
        table.insert(args, "-vf")
        table.insert(args, hs.vf)
    end
    if enc.format then
        table.insert(args, "-f")
        table.insert(args, enc.format)
    end
    table.insert(args, enc.out_path)

    register_encode("Full hardsub", enc, mp.get_property_number("duration"))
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

    local original_ext = source_container_ext()
    if not is_supported_reencode_container(original_ext) then
        mp.osd_message("Cannot hardsub a " .. original_ext .. " file (H.264/AAC needs MP4/MKV/MOV). Use Convert to change type first.", 4)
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
                local ff_index = mp.get_property_number(string.format("track-list/%d/ff-index", i))
                
                if lang == nil or lang == "" then lang = "und" end
                if title == nil then title = "" end
                if codec == nil then codec = "unknown" end
                
                table.insert(embedded_subs, {
                    index = i,
                    ff_index = ff_index,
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
                encode_full_video_with_hardsub(working_dir, video_path, video_filename, sub)
            end
        })
    end

    open_subcut_menu("Select Subtitle to Hardsub (Full Video):", menu_options)
end

mp.register_event("seek", on_seek)
mp.register_event("playback-restart", on_playback_restart)
mp.observe_property("pause", "bool", on_pause_change)

function cut_video_fragment_raw()
    local working_dir = get_output_directory()
    local video_path = mp.get_property("path")
    local video_filename = mp.get_property("filename/no-ext")

    local original_ext = source_container_ext()

    if start_timestamp ~= nil and end_timestamp ~= nil and start_timestamp < end_timestamp then
        mp.osd_message("Encoding Raw Fragment (No Subs) from " .. seconds_to_time_string(start_timestamp) .. " to " .. seconds_to_time_string(end_timestamp), 2)
        local t = end_timestamp - start_timestamp

        local filename = table.concat{
            working_dir, "/", video_filename, ".",
            seconds_to_time_string(start_timestamp, true), "-",
            seconds_to_time_string(end_timestamp, true), ".raw", original_ext
        }

        local enc = encode_paths(filename, original_ext)

        local args = {
            ffmpeg_path, "-y",
            "-hide_banner", "-loglevel", "error", "-progress", enc.progress_path, "-nostats",
            "-ss", tostring(start_timestamp),
            "-i", video_path,
            "-t", tostring(t),
            "-map", "0:v:0",
            "-map", "0:a:0",
            "-c", "copy", -- Bypasses encoding for an instant, perfect copy
            enc.out_path  -- Removed -copyts so the video starts at 0:00
        }
        if enc.format then
            table.insert(args, #args, "-f")
            table.insert(args, #args, enc.format)
        end

        register_encode("Raw cut", enc, t)
        utils.subprocess_detached({ args = args, cancellable = false })
    end
end

------------------------------
-- Chapter Cutting
------------------------------

-- Returns an array of {index, start_time, end_time, title}, or nil if the
-- file has no chapters.
function get_chapter_list()
    local chapters = mp.get_property_native("chapter-list")
    if not chapters or #chapters == 0 then return nil end
    local duration = mp.get_property_number("duration")
    local result = {}
    for i, ch in ipairs(chapters) do
        local title = tostring(ch.title or ""):gsub("[\r\n]+", " ")
        if title == "" then title = "Chapter " .. i end
        result[#result + 1] = {
            index = i,
            start_time = ch.time,
            end_time = (chapters[i + 1] and chapters[i + 1].time) or duration or ch.time,
            title = title,
        }
    end
    return result
end

function sanitize_chapter_title(name)
    local valid_characters = "-_.() abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    local t = {}
    for i = 1, #name do
        local c = name:sub(i, i)
        if string.find(valid_characters, c, 1, true) then
            t[#t + 1] = c
        else
            t[#t + 1] = "_"
        end
    end
    local s = table.concat(t)
    s = s:gsub("_+", "_"):gsub("^_+", ""):gsub("_+$", "")
    return s
end

function unique_chapter_output(path)
    if not utils.file_info(path) then return path end
    local stem, ext = path:match("^(.*)(%.[^.]+)$")
    local i = 2
    while true do
        local candidate = string.format("%s_%d%s", stem, i, ext)
        if not utils.file_info(candidate) then return candidate end
        i = i + 1
    end
end

-- Chapter cuts use the same remembered/auto-detected subtitle resolution
-- as the fragment cuts (see resolve_remembered_sub).

-- Cut a single chapter out of the file. Unlike the manual fragment cuts
-- (which stream-copy the video and break on non-keyframe boundaries),
-- chapter cuts always re-encode with input seeking, so boundaries are
-- frame-exact regardless of where the chapter mark sits.
--   mode "raw":  no subtitles, x264 veryfast crf20
--   mode "soft": x264 veryfast crf20 + subtitle muxed in (mov_text for
--                MP4/MOV output, SRT for MKV -- see softsub_codec_for_container)
--   mode "hard": subtitle burned in via nvenc, mirroring the manual hardsub
function cut_chapter_fragment(ch, mode, preset_sub)
    local video_path = mp.get_property("path")
    if video_path == nil or video_path:sub(1, 4) == "http" then
        mp.osd_message("Cannot cut chapters from a web stream", 2)
        return
    end

    -- Output keeps the source container (sub-cut never changes type;
    -- convert.lua does that). Unsupported containers fail up front.
    local out_ext = source_container_ext()
    if not is_supported_reencode_container(out_ext) then
        mp.osd_message("Cannot cut chapters from a " .. out_ext .. " file (needs MP4/MKV/MOV). Use Convert to change type first.", 4)
        return
    end

    local t = ch.end_time - ch.start_time
    if t <= 0 then
        mp.osd_message("Invalid chapter length", 2)
        return
    end

    -- Store as the active fragment so ctrl+w / ctrl+e replay this chapter too
    start_timestamp = ch.start_time
    end_timestamp = ch.end_time

    local safe_title = sanitize_chapter_title(ch.title)
    if safe_title == "" then safe_title = "chapter_" .. string.format("%02d", ch.index) end

    local suffix = ""
    if mode == "raw" then suffix = ".raw" end
    if mode == "soft" then suffix = ".softsub" end
    if mode == "hard" then suffix = ".hardsub" end

    local out_path = unique_chapter_output(table.concat({
        get_output_directory(), "/", mp.get_property("filename/no-ext"),
        ".ch", string.format("%02d", ch.index), "_", safe_title, suffix, out_ext
    }))

    local primaries = mp.get_property("video-params/primaries")
    local is_hdr = (primaries and string.match(primaries, "bt2020"))
    local pix_fmt = is_hdr and "p010le" or "yuv420p"

    -- Resolve the hardsub spec up front: image-based subs need the video
    -- mapped from the overlay filter output instead of the raw stream.
    local hard_spec = nil
    if mode == "hard" then
        -- Ask which subtitle to burn; the choice is passed back on retry.
        if not preset_sub then
            pick_subtitle_for_export(true, function(chosen) cut_chapter_fragment(ch, mode, chosen) end)
            return
        end
        hard_spec = build_hardsub_spec(preset_sub, video_path, ch.start_time, true)
    end

    local enc = encode_paths(out_path, out_ext)

    local args = {
        ffmpeg_path, "-y",
        "-hide_banner", "-loglevel", "error", "-progress", enc.progress_path, "-nostats",
        "-ss", string.format("%.3f", ch.start_time),
        "-i", video_path,
        "-t", string.format("%.3f", t),
        "-map", hard_spec and hard_spec.map or "0:v:0",
        "-map", "0:a:0",
        "-map_chapters", "-1",
    }
    if hard_spec then insert_args_after(args, video_path, hard_spec.extra_inputs) end

    if mode == "hard" then

        -- Adaptive Mirror Detection (same as the manual hardsub cut)
        local v_codec = mp.get_property("video-format")
        local out_codec = "h264_nvenc"
        if v_codec and string.match(v_codec, "hevc") then out_codec = "hevc_nvenc" end

        table.insert(args, "-c:v")
        table.insert(args, out_codec)
        table.insert(args, "-pix_fmt")
        table.insert(args, pix_fmt)
        table.insert(args, "-preset")
        table.insert(args, "p4")
        table.insert(args, "-cq")
        table.insert(args, "23")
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
        if hard_spec.kind == "image" then
            table.insert(args, "-filter_complex")
            table.insert(args, hard_spec.filter)
        else
            table.insert(args, "-vf")
            table.insert(args, hard_spec.vf)
            -- Preserve the original timestamps: the subtitles filter
            -- renders on the file's own timeline, and the setpts in the
            -- filter then shifts everything to zero. Without -copyts the
            -- burned text would be offset by the chapter start time.
            table.insert(args, "-copyts")
        end
    else
        table.insert(args, "-c:v")
        table.insert(args, "libx264")
        table.insert(args, "-preset")
        table.insert(args, "veryfast")
        table.insert(args, "-crf")
        table.insert(args, "20")
        table.insert(args, "-pix_fmt")
        table.insert(args, pix_fmt)
        table.insert(args, "-c:a")
        table.insert(args, "aac")
        table.insert(args, "-ac")
        table.insert(args, "2")

        if mode == "soft" then
            -- Ask which subtitle to embed; choice passed back on retry.
            -- (Runs mid-args-build, but retrying from scratch is safe:
            -- nothing has been written yet on this attempt.)
            if not preset_sub then
                -- MKV output can carry image tracks over untouched;
                -- MP4/MOV cannot (picker hides them there).
                pick_subtitle_for_export(out_ext == ".mkv", function(chosen) cut_chapter_fragment(ch, mode, chosen) end, true)
                return
            end
            local sub = preset_sub
            if is_image_sub(sub) and out_ext ~= ".mkv" then
                mp.osd_message("Error: Image-based subtitles cannot be muxed into MP4/MOV. Use Hardsub mode instead.", 4)
                return
            end
            local sub_codec = softsub_codec(sub, out_ext)
            if not sub.is_external then
                local tracks = sub.all and sub.tracks or { sub }
                for _, tr in ipairs(tracks) do
                    table.insert(args, "-map")
                    table.insert(args, "0:" .. tr.ff_index)
                end
                table.insert(args, "-c:s")
                table.insert(args, sub_codec)
            else
                -- external file as second input, seeked to the chapter start
                insert_args_after(args, video_path, {
                    "-ss", string.format("%.3f", ch.start_time), "-i", sub.external_filename,
                })
                table.insert(args, "-map")
                table.insert(args, "1:0")
                table.insert(args, "-c:s")
                table.insert(args, sub_codec)
            end
        end

        if is_mp4_family(out_ext) or out_ext == ".mov" then
            table.insert(args, "-movflags")
            table.insert(args, "+faststart")
        end
    end

    if enc.format then
        table.insert(args, "-f")
        table.insert(args, enc.format)
    end
    table.insert(args, enc.out_path)

    register_encode("Chapter " .. ch.index .. " cut", enc, t)
    mp.osd_message("Cutting chapter " .. ch.index .. " (" .. mode .. ")...", 2)
    utils.subprocess_detached({ args = args, cancellable = false })
end

function menu_cut_chapter()
    local video_path = mp.get_property("path")
    if video_path == nil or video_path:sub(1, 4) == "http" then
        mp.osd_message("Cannot cut chapters from a web stream", 2)
        return
    end

    local chapters = get_chapter_list()
    if not chapters then
        mp.osd_message("This file has no chapters", 2)
        return
    end

    local function format_chapter_time(t)
        local h = math.floor(t / 3600)
        local m = math.floor(t / 60) % 60
        local s = math.floor(t % 60)
        if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
        return string.format("%d:%02d", m, s)
    end

    local function chapter_mode_menu(ch)
        open_subcut_menu("Cut Chapter " .. ch.index .. " with:", {
            { label = "No subs (re-encode)",       action = function() cut_chapter_fragment(ch, "raw") end },
            { label = "Softsub (embed subtitle)",  action = function() cut_chapter_fragment(ch, "soft") end },
            { label = "Hardsub (burn subtitle)",   action = function() cut_chapter_fragment(ch, "hard") end },
        })
    end

    -- mpv's "chapter" property is 0-based; our list indices are 1-based.
    local current_number = mp.get_property_number("chapter")
    local current_ch = current_number and chapters[current_number + 1] or nil

    local options = {}
    -- Shortcut at the top: cut whatever chapter you're sitting in, without
    -- having to find/know its name or number in the list below.
    if current_ch then
        options[#options + 1] = {
            label = string.format("Current chapter: %d. [%s] %s",
                current_ch.index, format_chapter_time(current_ch.start_time), current_ch.title),
            action = function() chapter_mode_menu(current_ch) end,
        }
    end
    for _, ch in ipairs(chapters) do
        local marker = (current_ch and ch.index == current_ch.index) and " (current)" or ""
        options[#options + 1] = {
            label = string.format("%2d. [%s] %s%s", ch.index, format_chapter_time(ch.start_time), ch.title, marker),
            action = function() chapter_mode_menu(ch) end,
        }
    end

    open_subcut_menu("Cut Which Chapter?", options)
end

-- Clickable launcher menu (the "Cut" button in uosc's bottom bar).
-- Mirrors the convert/chapters uosc menus on purpose, for longevity:
-- same open-menu JSON schema (title/hint/value/selectable/muted/italic),
-- muted header rows instead of separator items (uosc pads separators
-- into oversized gaps), and items that invoke our own script-binding
-- names rather than synthetic keypresses -- so remapping the keyboard
-- bindings later cannot break the menu.
function open_cut_menu()
    local path = mp.get_property("path")
    if not path or path == "" then
        mp.osd_message("Cut: no file loaded", 3)
        return
    end

    local function header(title)
        return { title = title, selectable = false, muted = true, italic = true }
    end
    local function item(title, hint, binding)
        return { title = title, hint = hint, value = "script-binding sub_cut/" .. binding }
    end
    local function mark(ts) return ts and seconds_to_time_string(ts) or "--" end

    local items = {
        header("Fragment marks"),
        item("Set start here", "w  " .. mark(start_timestamp), "set-start-timestamp"),
        item("Set end here", "e  " .. mark(end_timestamp), "set-end-timestamp"),
        item("Replay from start", "ctrl+w", "replay-from-the-start-timestamp"),
        item("Replay last seconds", "ctrl+e", "replay-the-last-n-seconds-until-the-end-timestamp"),
        item("Reset marks", "ctrl+r", "reset-timestamps"),
        header("Cut fragment"),
        item("Audio only", "ctrl+z", "cut-audio-fragment"),
        item("Video + soft subtitles", "ctrl+x", "cut-video-fragment"),
        item("Video + hard subtitles", "ctrl+c", "cut-video-fragment-with-subtitles"),
        item("Video, no subtitles", "ctrl+v", "cut-video-fragment-raw"),
        header("Chapters & full video"),
        item("Cut a chapter...", "alt+shift+c", "cut-chapter-menu"),
        item("Hardsub full video...", "ctrl+shift+h", "menu-hardsub-full-video"),
        item("Export subtitles...", "ctrl+shift+s", "extract-embedded-subtitles"),
    }

    mp.commandv("script-message-to", "uosc", "open-menu", utils.format_json({
        type = "sub_cut",
        title = "Cut / clip",
        items = items,
    }))
end

------------------------------
-- Keybindings
------------------------------

-- No default key: opened from the uosc "Cut" button (or script-binding).
mp.add_key_binding(nil, "open", open_cut_menu)

mp.add_key_binding("ctrl+shift+s", "extract-embedded-subtitles", extract_embedded_subtitles)
mp.add_key_binding("ctrl+shift+h", "menu-hardsub-full-video", menu_hardsub_full_video)
mp.add_key_binding("alt+shift+c", "cut-chapter-menu", menu_cut_chapter)

mp.add_key_binding("w", "set-start-timestamp", set_start_timestamp)
mp.add_key_binding("e", "set-end-timestamp", set_end_timestamp)

mp.add_key_binding("ctrl+w", "replay-from-the-start-timestamp", replay_from_the_start_timestamp)
mp.add_key_binding("ctrl+e", "replay-the-last-n-seconds-until-the-end-timestamp", replay_the_last_n_seconds)
mp.add_key_binding("ctrl+r", "reset-timestamps", reset_timestamps)

mp.add_key_binding("ctrl+z", "cut-audio-fragment", cut_audio_fragment)
mp.add_key_binding("ctrl+x", "cut-video-fragment", cut_video_fragment)
mp.add_key_binding("ctrl+c", "cut-video-fragment-with-subtitles", cut_video_fragment_with_subtitles)
mp.add_key_binding("ctrl+v", "cut-video-fragment-raw", cut_video_fragment_raw)