local utils = require 'mp.utils'
local msg = require 'mp.msg'

local GROUPS = {
    {
        header = "Remux (instant, lossless)",
        items = {
            {
                id = "mp4_remux",
                title = "to MP4 (remux)",
                hint = "lossless",
                ext = "mp4",
                args = function(src, out)
                    return { "-i", src, "-c", "copy", "-movflags", "+faststart", out }
                end,
            },
            {
                id = "mkv_remux",
                title = "to MKV (remux)",
                hint = "lossless",
                ext = "mkv",
                args = function(src, out)
                    return { "-i", src, "-c", "copy", out }
                end,
            },
        },
    },
    {
        header = "Re-encode (slower, compatible)",
        items = {
            {
                id = "mp4_h264",
                title = "to MP4 (H.264 / AAC)",
                hint = "compatible",
                ext = "mp4",
                args = function(src, out)
                    return {
                        "-i", src,
                        "-c:v", "libx264", "-preset", "medium", "-crf", "20", "-pix_fmt", "yuv420p",
                        "-c:a", "aac", "-b:a", "192k",
                        "-movflags", "+faststart",
                        out,
                    }
                end,
            },
            {
                id = "webm_vp9",
                title = "to WebM (VP9 / Opus)",
                hint = "web",
                ext = "webm",
                args = function(src, out)
                    return {
                        "-i", src,
                        "-c:v", "libvpx-vp9", "-crf", "30", "-b:v", "0",
                        "-c:a", "libopus", "-b:a", "128k",
                        out,
                    }
                end,
            },
            {
                id = "gif",
                title = "to GIF",
                hint = "15fps, 640w",
                ext = "gif",
                args = function(src, out)
                    return {
                        "-i", src,
                        "-vf", "fps=15,scale=640:-1:flags=lanczos,split[s0][s1];[s0]palettegen[p];[s1][p]paletteuse",
                        "-loop", "0",
                        out,
                    }
                end,
            },
        },
    },
    {
        header = "Audio extraction",
        items = {
            {
                id = "mp3",
                title = "to MP3",
                hint = "VBR ~190k",
                ext = "mp3",
                args = function(src, out)
                    return { "-i", src, "-vn", "-c:a", "libmp3lame", "-q:a", "2", out }
                end,
            },
            {
                id = "flac",
                title = "to FLAC",
                hint = "lossless",
                ext = "flac",
                args = function(src, out)
                    return { "-i", src, "-vn", "-c:a", "flac", out }
                end,
            },
            {
                id = "opus",
                title = "to OPUS",
                hint = "128k",
                ext = "opus",
                args = function(src, out)
                    return { "-i", src, "-vn", "-c:a", "libopus", "-b:a", "128k", out }
                end,
            },
        },
    },
}

local function is_url(path)
    return path:match("^[%a][%w+.-]*://") ~= nil
end

local function unique_output_path(dir, stem, ext)
    local candidate = utils.join_path(dir, stem .. "." .. ext)
    if not utils.file_info(candidate) then
        return candidate, stem .. "." .. ext
    end
    local i = 1
    while true do
        local name = string.format("%s_%d.%s", stem, i, ext)
        candidate = utils.join_path(dir, name)
        if not utils.file_info(candidate) then
            return candidate, name
        end
        i = i + 1
    end
end

-- Silent progress: ffmpeg writes -progress updates to a file; a timer
-- polls it and draws the percentage top-right (ASS alignment).
local convert_jobs = {}
local convert_timer = nil

local function read_convert_progress(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    if not text then return nil end
    local last_us = nil
    for us in text:gmatch("out_time_us=(%d+)") do last_us = tonumber(us) end
    if last_us == nil then
        for us in text:gmatch("out_time_ms=(%d+)") do last_us = tonumber(us) end
    end
    return last_us
end

local function draw_convert_progress()
    if #convert_jobs == 0 then return end
    local ass_start = mp.get_property_osd("osd-ass-cc/0")
    local ass = ass_start .. "{\\an9\\b1}"
    for i, job in ipairs(convert_jobs) do
        local pct = ""
        if job.duration and job.duration > 0 and job.us then
            local p = math.floor(job.us / (job.duration * 1000000) * 100 + 0.5)
            if p > 100 then p = 100 end
            pct = " " .. p .. "%"
        end
        ass = ass .. job.label .. ":" .. pct
        if i < #convert_jobs then ass = ass .. "\\N" end
    end
    mp.osd_message(ass, 1)
end

local function poll_convert_jobs()
    for i = #convert_jobs, 1, -1 do
        local job = convert_jobs[i]
        local us = read_convert_progress(job.progress_path)
        if us and us ~= job.us then
            job.us = us
            job.stall = 0
        else
            job.stall = job.stall + 1
        end
        if job.stall > 60 then -- ~30s without progress: stop drawing
            table.remove(convert_jobs, i)
            os.remove(job.progress_path)
            mp.osd_message(job.label .. " stalled (see console log)", 4)
        end
    end
    draw_convert_progress()
    if #convert_jobs == 0 and convert_timer then convert_timer:kill() end
end

local function forget_convert_job(progress_path)
    for i = #convert_jobs, 1, -1 do
        if convert_jobs[i].progress_path == progress_path then
            table.remove(convert_jobs, i)
        end
    end
    if #convert_jobs == 0 and convert_timer then convert_timer:kill() end
end

local function run_preset(preset)
    local src = mp.get_property("path")
    if not src or src == "" then
        mp.osd_message("Convert: no file loaded", 3)
        return
    end
    if is_url(src) then
        mp.osd_message("Convert: streams/URLs are not supported", 3)
        return
    end

    local dir, filename = utils.split_path(src)
    local stem = filename:match("^(.*)%.[^%.]+$") or filename
    local out_path, out_name = unique_output_path(dir, stem, preset.ext)

    local progress_path = out_path .. ".progress"

    local ffmpeg_args = { "ffmpeg", "-hide_banner", "-loglevel", "error", "-progress", progress_path, "-nostats", "-n" }
    for _, a in ipairs(preset.args(src, out_path)) do
        ffmpeg_args[#ffmpeg_args + 1] = a
    end

    convert_jobs[#convert_jobs + 1] = {
        label = preset.title,
        progress_path = progress_path,
        duration = mp.get_property_number("duration"),
        stall = 0,
    }
    if not convert_timer then
        convert_timer = mp.add_periodic_timer(0.5, poll_convert_jobs)
    end
    convert_timer:resume()

    mp.osd_message("Converting " .. preset.title .. " (" .. out_name .. ")...", 2)
    msg.info("Running: " .. table.concat(ffmpeg_args, " "))

    mp.command_native_async({
        name = "subprocess",
        args = ffmpeg_args,
        playback_only = false,
        capture_stdout = true,
        capture_stderr = true,
    }, function(success, result, err)
        forget_convert_job(progress_path)
        os.remove(progress_path)
        if success and result and result.status == 0 then
            mp.osd_message("Converted: " .. out_name, 4)
            msg.info("Saved: " .. out_path)
        else
            -- Remove the partial output so it cannot be mistaken for a
            -- finished conversion.
            os.remove(out_path)
            local reason = err or (result and result.stderr) or ("exit " .. tostring(result and result.status))
            msg.error("Conversion failed for " .. out_name .. ": " .. tostring(reason))
            mp.osd_message("Conversion failed (see console)", 4)
        end
    end)
end

local function open_convert_menu()
    local src = mp.get_property("path")
    if not src or src == "" then
        mp.osd_message("Convert: no file loaded", 3)
        return
    end
    if is_url(src) then
        mp.osd_message("Convert: streams/URLs are not supported", 3)
        return
    end

    local items = {}
    for g_idx, group in ipairs(GROUPS) do
        items[#items + 1] = {
            title = group.header,
            selectable = false,
            muted = true,
            italic = true,
        }
        for _, preset in ipairs(group.items) do
            items[#items + 1] = {
                title = preset.title,
                hint = preset.hint,
                value = "script-binding convert/run_" .. preset.id,
            }
        end
        if g_idx < #GROUPS then
            items[#items].separator = true
        end
    end

    mp.commandv("script-message-to", "uosc", "open-menu", utils.format_json({
        type = "convert",
        title = "Convert file",
        items = items,
    }))
end

mp.add_key_binding(nil, "open", open_convert_menu)

for _, group in ipairs(GROUPS) do
    for _, preset in ipairs(group.items) do
        mp.add_key_binding(nil, "run_" .. preset.id, function()
            run_preset(preset)
        end)
    end
end
