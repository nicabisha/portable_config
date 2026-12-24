-- chapters.lua — popup menu listing all chapters (click to seek) plus export
-- to YouTube-style timestamps or FFmetadata, next to the source file.
--
-- Usage (bound in input.conf):
--     Alt+c - open chapter menu
--
-- Menu:
--     Export all to <name>_chapters.txt        (YouTube-style "0:00 Title" lines)
--     Export all to <name>_chapters.ffmetadata (ffmpeg -map_metadata 1 ...)
--     Append current chapter to _chapters.txt  (build a list manually)
--     Current chapter to clip (mp4, exact)
--     [chapter list] - click to seek, current chapter is highlighted

local utils = require 'mp.utils'

local function is_url(path)
    return path:match('^[%a][%w+.-]*://') ~= nil
end

-- Same output-dir logic as sub-cut.lua: next to the played file, falling
-- back to the process working directory for non-local paths.
local function get_output_directory()
    local path = mp.get_property('path')
    if path and not is_url(path) then
        local dir = utils.split_path(path)
        if dir and dir ~= '' then return dir end
    end
    return mp.get_property('working-directory')
end

local function output_path(stem, ext)
    return utils.join_path(get_output_directory(), stem .. ext)
end

local function format_youtube_time(t)
    local h = math.floor(t / 3600)
    local m = math.floor(t / 60) % 60
    local s = math.floor(t % 60)
    if h > 0 then
        return string.format('%d:%02d:%02d', h, m, s)
    end
    return string.format('%d:%02d', m, s)
end

local function format_ffmetadata_time(t)
    return tostring(math.floor(t * 1000 + 0.5))
end

-- Returns an array of {index, time, end_time, title}, or nil if the file
-- has no chapters.
local function get_chapters()
    local chapters = mp.get_property_native('chapter-list')
    if not chapters or #chapters == 0 then return nil end
    local duration = mp.get_property_number('duration')
    local result = {}
    for i, ch in ipairs(chapters) do
        local title = tostring(ch.title or '')
        title = title:gsub('[\r\n]+', ' '):gsub('^%s*(.-)%s*$', '%1')
        if title == '' then
            title = 'Chapter ' .. i
        end
        result[#result + 1] = {
            index = i - 1, -- mpv chapters are 0-based
            time = ch.time,
            end_time = (chapters[i + 1] and chapters[i + 1].time) or duration or ch.time,
            title = title,
        }
    end
    return result
end

local function get_stem()
    local filename = mp.get_property('filename/no-ext')
    if not filename then return nil end
    return filename:gsub('[%c/\\:*?"<>|]', '_')
end

local function write_file(path, mode, content)
    local f = io.open(path, mode)
    if not f then return false end
    f:write(content)
    f:close()
    return true
end

local function export_youtube(chapters)
    local lines = {}
    for _, ch in ipairs(chapters) do
        lines[#lines + 1] = format_youtube_time(ch.time) .. ' ' .. ch.title
    end
    local path = output_path(get_stem(), '_chapters.txt')
    if write_file(path, 'w', table.concat(lines, '\n') .. '\n') then
        mp.osd_message('Chapters → ' .. path, 3)
    else
        mp.osd_message('Chapters: failed to write ' .. path, 3)
    end
end

local function export_ffmetadata(chapters)
    local out = { ';FFMETADATA1' }
    for _, ch in ipairs(chapters) do
        out[#out + 1] = '[CHAPTER]'
        out[#out + 1] = 'TIMEBASE=1/1000'
        out[#out + 1] = 'START=' .. format_ffmetadata_time(ch.time)
        out[#out + 1] = 'END=' .. format_ffmetadata_time(ch.end_time)
        out[#out + 1] = 'title=' .. ch.title
    end
    local path = output_path(get_stem(), '_chapters.ffmetadata')
    if write_file(path, 'w', table.concat(out, '\n') .. '\n') then
        mp.osd_message('FFmetadata → ' .. path, 3)
    else
        mp.osd_message('Chapters: failed to write ' .. path, 3)
    end
end

local function append_current(chapters)
    local current = mp.get_property_number('chapter')
    if not current or not chapters[current + 1] then
        mp.osd_message('Chapters: no current chapter', 2)
        return
    end
    local ch = chapters[current + 1]
    local line = format_youtube_time(ch.time) .. ' ' .. ch.title .. '\n'
    local path = output_path(get_stem(), '_chapters.txt')
    if write_file(path, 'a', line) then
        mp.osd_message(string.format('Appended %d/%d → %s',
            current + 1, #chapters, path), 3)
    else
        mp.osd_message('Chapters: failed to write ' .. path, 3)
    end
end

-- Collapse a chapter title into a safe filename component.
local function sanitize_filename(name)
    local valid = '-_.() abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789'
    local t = {}
    for i = 1, #name do
        local c = name:sub(i, i)
        if string.find(valid, c, 1, true) then
            t[#t + 1] = c
        else
            t[#t + 1] = '_'
        end
    end
    local s = table.concat(t):gsub('_+', '_'):gsub('^_+', ''):gsub('_+$', '')
    return s ~= '' and s or ''
end

local function unique_output_path(dir, stem, ext)
    local candidate = utils.join_path(dir, stem .. '.' .. ext)
    if not utils.file_info(candidate) then return candidate end
    local i = 2
    while true do
        candidate = utils.join_path(dir, string.format('%s_%d.%s', stem, i, ext))
        if not utils.file_info(candidate) then return candidate end
        i = i + 1
    end
end

-- Cut the current chapter out of the file with ffmpeg, sub-cut style but with
-- the timestamps taken from the chapter list. Re-encodes to H.264/AAC with
-- the ultrafast preset: frame-exact boundaries, still fast. (Stream copy was
-- tried and removed: unless the chapter mark sits exactly on a keyframe, the
-- cut produces broken timestamps — video/audio starting seconds apart.)
--
-- Guardrails: ffmpeg writes to <name>.mp4.part and a -progress file; a timer
-- polls it for the OSD percentage and renames the file to its final name only
-- after ffmpeg reports 'progress=end'. Quitting mpv does NOT kill the export
-- (it runs detached) — an unfinished/unverified export simply stays .part.

local export_jobs = {}
local export_timer = mp.add_periodic_timer(0.5, function()
    for i = #export_jobs, 1, -1 do
        local job = export_jobs[i]
        local f = io.open(job.progress_path, 'r')
        local pct, done = nil, false
        if f then
            local content = f:read('*a')
            f:close()
            -- ffmpeg appends progress blocks, so take the LAST out_time value,
            -- not the first (match would freeze the percentage at the initial
            -- sample). out_time_us / out_time_ms are both microseconds.
            local t
            for v in content:gmatch('out_time_us=(-?%d+)') do t = v end
            if not t then
                for v in content:gmatch('out_time_ms=(-?%d+)') do t = v end
            end
            if t and job.duration > 0 then
                pct = math.min(99, math.floor(t / 1000000 / job.duration * 100))
            end
            done = content:match('progress=end') ~= nil
        end
        if done then
            os.remove(job.progress_path)
            local ok = os.rename(job.part_path, job.final_path)
            if ok and utils.file_info(job.final_path) then
                mp.osd_message('Chapters: exported ' .. job.label, 3)
            else
                mp.msg.error('chapters.lua: rename failed: ' ..
                    job.part_path .. ' to ' .. job.final_path)
                mp.osd_message('Chapters: encoded, but rename failed (.part kept)', 3)
            end
            table.remove(export_jobs, i)
        elseif pct then
            job.stall = 0
            mp.osd_message(string.format('Chapters: exporting %s… %d%%', job.label, pct), 0.6)
        else
            -- No progress movement: allow ~30s (startup on slow discs, etc.)
            -- before declaring the export dead and cleaning up.
            job.stall = (job.stall or 0) + 1
            if job.stall > 60 then
                os.remove(job.progress_path)
                os.remove(job.part_path)
                mp.osd_message('Chapters: export failed (' .. job.label .. ')', 3)
                table.remove(export_jobs, i)
            end
        end
    end
    if #export_jobs == 0 then export_timer:kill() end
end)
export_timer:kill()

local function export_clip_current(chapters)
    local src = mp.get_property('path')
    if not src or is_url(src) then
        mp.osd_message('Chapters: streams are not supported', 2)
        return
    end
    local current = mp.get_property_number('chapter')
    if not current or not chapters[current + 1] then
        mp.osd_message('Chapters: no current chapter', 2)
        return
    end
    local ch = chapters[current + 1]
    local duration = ch.end_time - ch.time
    if duration <= 0 then
        mp.osd_message('Chapters: invalid chapter length', 2)
        return
    end

    local name = sanitize_filename(ch.title)
    if name == '' then
        name = 'chapter_' .. string.format('%02d', current + 1)
    end
    local stem = get_stem() .. '_ch' .. string.format('%02d', current + 1) .. '_' .. name
    local final_path = unique_output_path(get_output_directory(), stem, 'mp4')
    local part_path = final_path .. '.part'
    local progress_path = final_path .. '.progress'

    local args = {
        'ffmpeg', '-hide_banner', '-loglevel', 'error', '-y',
        '-progress', progress_path, '-nostats',
        '-ss', string.format('%.3f', ch.time),
        '-i', src,
        '-t', string.format('%.3f', duration),
        '-map', '0:v:0', '-map', '0:a:0',
        '-map_chapters', '-1',
        '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '20', '-pix_fmt', 'yuv420p',
        '-c:a', 'aac', '-b:a', '192k',
        '-movflags', '+faststart',
        '-f', 'mp4', -- .part extension is unguessable, muxer must be explicit
        part_path,
    }

    export_jobs[#export_jobs + 1] = {
        label = string.format('%d/%d', current + 1, #chapters),
        duration = duration,
        part_path = part_path,
        final_path = final_path,
        progress_path = progress_path,
    }
    export_timer:resume()
    mp.osd_message(string.format('Chapters: exporting %d/%d…',
        current + 1, #chapters), 3)
    utils.subprocess_detached({ args = args, cancellable = false })
end

local function header(text)
    return { title = text, selectable = false, muted = true, italic = true }
end

local function open_menu()
    if is_url(mp.get_property('path') or '') then
        mp.osd_message('Chapters: streams are not supported', 2)
        return
    end
    if not get_stem() then
        mp.osd_message('Chapters: no file loaded', 2)
        return
    end

    local chapters = get_chapters()
    if not chapters then
        mp.osd_message('Chapters: this file has no chapters', 2)
        return
    end
    local current = mp.get_property_number('chapter')

    local items = {
        header('Export (' .. #chapters .. ' chapters)'),
        { title = 'All to ' .. get_stem() .. '_chapters.txt',
          hint = 'YouTube', value = 'script-binding chapters/export-youtube' },
        { title = 'All to ' .. get_stem() .. '_chapters.ffmetadata',
          hint = 'ffmpeg', value = 'script-binding chapters/export-ffmetadata' },
        { title = 'Append current chapter to _chapters.txt',
          hint = current ~= nil and format_youtube_time(chapters[current + 1].time) or '-',
          value = 'script-binding chapters/append-current' },
        { title = 'Current chapter to clip (mp4, exact)',
          hint = 'encode', value = 'script-binding chapters/export-clip' },
        { title = '', selectable = false, separator = true },
        header('Chapters'),
    }

    for _, ch in ipairs(chapters) do
        items[#items + 1] = {
            title = ch.title,
            hint = format_youtube_time(ch.time),
            value = 'set chapter ' .. ch.index,
            active = current == ch.index,
        }
    end

    mp.commandv('script-message-to', 'uosc', 'open-menu', utils.format_json({
        type = 'chapters',
        title = 'Chapters',
        items = items,
    }))
end

local function require_chapters()
    local chapters = get_chapters()
    if not chapters then
        mp.osd_message('Chapters: this file has no chapters', 2)
        return nil
    end
    return chapters
end

mp.add_key_binding(nil, 'menu', open_menu)
mp.add_key_binding(nil, 'export-youtube', function() local c = require_chapters() if c then export_youtube(c) end end)
mp.add_key_binding(nil, 'export-ffmetadata', function() local c = require_chapters() if c then export_ffmetadata(c) end end)
mp.add_key_binding(nil, 'append-current', function() local c = require_chapters() if c then append_current(c) end end)
mp.add_key_binding(nil, 'export-clip', function() local c = require_chapters() if c then export_clip_current(c) end end)
