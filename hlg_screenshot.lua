local utils = require 'mp.utils'
local msg = require 'mp.msg'
local opt = require 'mp.options'

local options = {
    register_command_only = true,
    screenshot_normal_file = true, -- useful consider mpv's own file path handling is more fragile, disable to have mpv handle non-HDR files
    use_mpv_dir = true,
    custom_dir = "",
}
opt.read_options(options, "hlg_screenshot")

function is_hdr_video()
    local gamma = mp.get_property("video-params/gamma")
    local transfer = mp.get_property("video-params/transfer")
    
    -- Debug: log all color properties
    msg.info("=== Video Color Properties ===")
    msg.info("gamma: " .. tostring(gamma))
    msg.info("transfer: " .. tostring(transfer))
    msg.info("=============================")
    
    -- Check for HLG (arib-std-b67 or hlg)
    if gamma == "arib-std-b67" or gamma == "hlg" or 
        transfer == "arib-std-b67" or transfer == "hlg" then
        msg.info("Detected HLG content")
        return true, "HLG"
    end
    
    -- Check for PQ/HDR10 (smpte2084, pq, or smpte-st-2084)
    if gamma == "pq" or gamma == "smpte2084" or gamma == "smpte-st-2084" or
       transfer == "pq" or transfer == "smpte2084" or transfer == "smpte-st-2084" then
        msg.info("Detected PQ/HDR10 content")
        return true, "HDR10"
    end
    
    msg.info("Not HDR content, using normal screenshot")
    return false, "SDR"
end

function hlg_screenshot()
    local path = mp.get_property("path")
    local time_pos = mp.get_property_number("time-pos")
    local filename = mp.get_property("filename/no-ext")

    local is_hdr, hdr_type = is_hdr_video()
    if not is_hdr and not options.screenshot_normal_file then
        mp.commandv("screenshot", "video")
        return
    end

    -- TODO: read mpv.conf 's screenshot template, possible to get the one with conditional profile?
    -- Format: %F_HDR_%tY-%tm-%td_%wH.%wM.%wS.%wT_%n

    -- Determine screenshot directory, create one if doesn't exists(or i should warn only if the path isn't valid?)
    local screenshot_dir = nil

    if options.use_mpv_dir then
        screenshot_dir = mp.get_property("screenshot-directory")
        if screenshot_dir and screenshot_dir ~= "" then
            msg.info("Using mpv screenshot directory: " .. screenshot_dir)
        end
    end

    if (not screenshot_dir or screenshot_dir == "") and options.custom_dir ~= "" then
        screenshot_dir = options.custom_dir
        msg.info("Using custom screenshot directory: " .. screenshot_dir)
    end

    if not screenshot_dir or screenshot_dir == "" then
        screenshot_dir = os.getenv("USERPROFILE") .. "\\Pictures\\mpv"
        msg.info("Using default screenshot directory: " .. screenshot_dir)
    end
    
    -- suppose the path is logically wrong but exist, it should be fine if the wrong path need root, and inconsequential if it doesn't?
    os.execute('mkdir "' .. screenshot_dir .. '" >nul 2>nul')

    -- Get date/time components
    local date_str = os.date("%Y-%m-%d")  -- %tY-%tm-%td format
    local time_str = os.date("%H.%M.%S")  -- %wH.%wM.%wS format
    
    -- Format milliseconds (%wT) - get decimal part of time_pos
    local milliseconds = math.floor((time_pos % 1) * 1000)
    local ms_str = string.format("%03d", milliseconds)
    
    -- Generate sequential number (%n) - find next available number
    local n = 1
    local output
    repeat
        output = string.format("%s\\%s_%s_%s_%s_%04d.jxl",
            screenshot_dir,
            filename,
            hdr_type,
            date_str,
            time_str .. "." .. ms_str,
            n)
        n = n + 1
        local test_file = io.open(output, "r")
        if test_file then
            test_file:close()
        end
    until not io.open(output, "r")
    
    mp.osd_message("Taking " .. hdr_type .. " screenshot...")
    
    -- Determine pixel format based on content
    -- 8-bit RGB for non-HDR
    local pix_fmt = "rgb24" -- Default to 8-bit
    local vid_format = mp.get_property("video-params/format") or ""
    
    -- Check for high bit depth (10/12/16 bit)
    -- Patterns: p10, p12, p16, 10le, 10be, 12le, 12be, etc.
    if is_hdr or 
       string.find(vid_format, "10le") or string.find(vid_format, "10be") or
       string.find(vid_format, "12le") or string.find(vid_format, "12be") or
       string.find(vid_format, "16le") or string.find(vid_format, "16be") or
       string.find(vid_format, "float") then
        pix_fmt = "rgb48be" -- TODO: more efficient format for 10/1 bit?
        msg.info("High bit depth or HDR detected, using 16-bit RGB (rgb48be)")
    else
        msg.info("Standard bit depth detected, using 8-bit RGB (rgb24)")
    end

    msg.info("Taking " .. hdr_type .. " screenshot with FFmpeg to: " .. output)

    -- multiple methods to finds mpv executable dir
    local mpv_exe = mp.get_property("mpv-configuration/exe-dir")
    if not mpv_exe then
        local script_dir = mp.get_script_directory()
        if script_dir then
            mpv_exe = script_dir:match("(.+)\\scripts") or script_dir:match("(.+)/scripts")
        end
    end

    -- assuming ffmpeg is bundled, maybe not true for linux
    -- TODO: in that case the PATH mpv might fail given the build modules, should i warn?
    local ffmpeg_cmd = "ffmpeg"
    if mpv_exe then
        local ffmpeg_path = mpv_exe .. "\\ffmpeg.exe"
        local test_file = io.open(ffmpeg_path, "r")
        if test_file then
            test_file:close()
            ffmpeg_cmd = ffmpeg_path
            msg.info("Using bundled FFmpeg: " .. ffmpeg_cmd)
        else
            msg.info("Bundled FFmpeg not found at: " .. ffmpeg_path)
            msg.info("Using PATH FFmpeg")
        end
    else
        msg.info("Could not determine mpv directory, using PATH FFmpeg")
    end

    -- surpress ffmpeg stderr
    local args = {
        ffmpeg_cmd,
        "-loglevel", "error",  -- Only show actual errors, not progress info
        "-ss", tostring(time_pos),
        "-i", path,
        "-frames:v", "1",
        "-pix_fmt", pix_fmt,
        "-y",
        output
    }

    local res = utils.subprocess({args = args, cancellable = false})

    if res.status == 0 then
        mp.osd_message(hdr_type .. " Screenshot saved")
        msg.info("Screenshot saved: " .. output)
    else
        mp.osd_message("FFmpeg screenshot failed!")
        msg.error("FFmpeg error: " .. (res.stderr or "unknown"))
        msg.error("Command was: " .. table.concat(args, " "))
    end
end

if options.register_command_only then
    mp.add_key_binding(nil, "hlg-screenshot", hlg_screenshot)
else
    mp.add_key_binding("Ctrl+s", "hlg-screenshot", hlg_screenshot)
end