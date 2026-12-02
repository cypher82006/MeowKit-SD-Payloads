-- ========================================================
--  MEOWKIT S3 // ENVIRONMENTAL & VOX ACOUSTIC SENTINEL
--  Hardware: BMI270 Die Temp + ES7210 Dual Mic + SD WAV/CSV
--  Author: DarkCyfr Tactical Suite
--  Config: /config/env.cfg
-- ========================================================

local COL_BG      = 0x10A2
local COL_PANEL   = 0x18E4
local COL_BORDER  = 0x31A6
local COL_CYAN    = 0x07FF
local COL_LIME    = 0xBEE7
local COL_ORANGE  = 0xFD20
local COL_RED     = 0xF800
local COL_WHITE   = 0xFFFF
local COL_MUTED   = 0x8410

local cfg = {
    log_interval_sec = 10,
    log_file = "/logs/env.csv",
    vox_thresh = 45,
    vox_clip_sec = 8,
    out_dir = "/recordings"
}

local function load_cfg()
    local content = meow.read_file("/config/env.cfg") or meow.read_file("/config/env.cfg.example")
    if not content then return end
    for line in content:gmatch("[^\r\n]+") do
        line = line:match("^%s*(.-)%s*$")
        if line ~= "" and not line:match("^[#;]") then
            local k, v = line:match("^([%w_]+)%s*=%s*(.*)$")
            if k and v then
                k = k:upper()
                if k == "LOG_INTERVAL_SEC" then cfg.log_interval_sec = math.max(2, tonumber(v) or 10)
                elseif k == "LOG_FILE" then cfg.log_file = v
                elseif k == "VOX_THRESHOLD" then cfg.vox_thresh = math.max(10, math.min(95, tonumber(v) or 45))
                elseif k == "VOX_CLIP_SEC" then cfg.vox_clip_sec = math.max(3, math.min(60, tonumber(v) or 8))
                elseif k == "OUTPUT_DIR" then cfg.out_dir = v end
            end
        end
    end
end

load_cfg()

local mode = 1 -- 1 = ENV LOGGER, 2 = VOX SENTINEL
local logging_active = false
local vox_armed = false
local log_count = 0
local clip_count = 0
local last_log_ms = 0
local last_draw_ms = 0
local last_btn_ms = 0
local b_held_start = 0
local status_note = "STANDBY"
local csv_ready = false

local mic_hist = {}
for i = 1, 52 do mic_hist[i] = 0 end

local function append_env(temp_c, mic_lvl, bat_v, bat_pct)
    if not meow.append_file then return end
    if not csv_ready then
        if not meow.read_file(cfg.log_file) then
            meow.write_file(cfg.log_file, "uptime_ms,temp_c,mic_level,bat_v,bat_pct\n")
        end
        csv_ready = true
    end
    local row = string.format("%d,%.2f,%d,%.2f,%.0f\n", meow.millis(), temp_c, mic_lvl, bat_v, bat_pct)
    if meow.append_file(cfg.log_file, row) then
        log_count = log_count + 1
    end
end

local function trigger_vox_capture()
    clip_count = clip_count + 1
    local fname = string.format("%s/vox_%d_%d.wav", cfg.out_dir, clip_count, math.floor(meow.millis() / 1000))
    meow.led(255, 0, 0)
    meow.rect(10, 152, 300, 56, COL_PANEL, true)
    meow.rect(10, 152, 300, 56, COL_RED, false)
    meow.text(18, 160, "VOX TRIGGERED! RECORDING...", COL_RED)
    meow.text(18, 180, string.format("%ds -> %s", cfg.vox_clip_sec, fname:sub(-24)), COL_WHITE)

    local ok, msg = meow.record_wav(fname, cfg.vox_clip_sec)
    meow.led(0, 0, 0)
    if ok then
        status_note = "SAVED CLIP #" .. tostring(clip_count)
        meow.tone(1800, 50)
    else
        status_note = "REC ERR: " .. tostring(msg):sub(1, 18)
        meow.tone(400, 120)
    end
end

local function draw_ui(temp_c, mic_lvl, bat_v, bat_pct)
    meow.clear(COL_BG)

    local active_flag = (mode == 1 and logging_active) or (mode == 2 and vox_armed)
    local hcol = active_flag and COL_LIME or COL_CYAN
    local badge = (mode == 1) and (logging_active and "[LOGGING]" or "[ENV LOG]")
                              or (vox_armed and "[VOX ARM]" or "[VOX OFF]")

    meow.rect(0, 0, 320, 24, COL_PANEL, true)
    meow.rect(0, 24, 320, 1, hcol, true)
    meow.text(8, 4, "ENV & VOX SENTINEL", COL_WHITE)
    meow.text(218, 4, badge, hcol)

    -- Sensor Summary Card
    meow.rect(8, 30, 304, 54, COL_PANEL, true)
    meow.rect(8, 30, 304, 54, COL_BORDER, false)
    meow.text(16, 36, string.format("BOARD TEMP: %5.1f C   BAT: %0.2fV", temp_c, bat_v), COL_WHITE)
    meow.text(16, 56, string.format("MIC LEVEL:  %3d/100   THR: %2d%%", mic_lvl, cfg.vox_thresh),
        (mic_lvl >= cfg.vox_thresh) and COL_RED or COL_CYAN)

    -- Acoustic Level Waveform + Threshold Line
    meow.rect(8, 90, 304, 68, COL_PANEL, true)
    meow.rect(8, 90, 304, 68, COL_BORDER, false)
    local thr_y = 152 - math.floor((cfg.vox_thresh / 100.0) * 54)
    meow.rect(14, thr_y, 292, 1, COL_RED, true)
    for i = 1, #mic_hist do
        local bh = math.floor((mic_hist[i] / 100.0) * 54)
        if bh > 0 then
            local bc = (mic_hist[i] >= cfg.vox_thresh) and COL_RED or COL_LIME
            meow.rect(14 + (i - 1) * 5, 152 - bh, 4, bh, bc, true)
        end
    end

    -- Mode Details Card
    meow.rect(8, 164, 304, 48, COL_PANEL, true)
    meow.rect(8, 164, 304, 48, active_flag and COL_LIME or COL_BORDER, false)
    if mode == 1 then
        meow.text(16, 170, string.format("CSV LOGS: %d  (EVERY %ds)", log_count, cfg.log_interval_sec), COL_CYAN)
        meow.text(16, 190, "FILE: " .. cfg.log_file .. " | " .. status_note, COL_MUTED)
    else
        meow.text(16, 170, string.format("VOX CLIPS: %d  (LEN: %ds)", clip_count, cfg.vox_clip_sec), COL_ORANGE)
        meow.text(16, 190, "[^v] THRESH  |  " .. status_note, COL_MUTED)
    end

    meow.rect(0, 218, 320, 22, COL_PANEL, true)
    meow.text(8, 221, "[A]START/STOP [<>]MODE [B]EX", COL_CYAN)
end

function on_loop()
    local now = meow.millis()

    if meow.btn("B") then
        if b_held_start == 0 then b_held_start = now
        elseif now - b_held_start > 380 then
            meow.led(0, 0, 0)
            return false
        end
    else
        b_held_start = 0
    end

    if now - last_btn_ms > 220 then
        if meow.btn("A") then
            last_btn_ms = now
            if mode == 1 then
                logging_active = not logging_active
                status_note = logging_active and "LOGGING" or "PAUSED"
                meow.tone(logging_active and 2000 or 1000, 50)
            else
                vox_armed = not vox_armed
                status_note = vox_armed and "VOX ARMED" or "DISARMED"
                meow.tone(vox_armed and 2200 or 900, 60)
            end
        elseif meow.btn("LEFT") or meow.btn("RIGHT") then
            last_btn_ms = now
            mode = (mode == 1) and 2 or 1
            meow.tone(1500, 35)
        elseif meow.btn("UP") then
            last_btn_ms = now
            cfg.vox_thresh = math.min(95, cfg.vox_thresh + 5)
        elseif meow.btn("DOWN") then
            last_btn_ms = now
            cfg.vox_thresh = math.max(10, cfg.vox_thresh - 5)
        end
    end

    if now - last_draw_ms >= 220 then
        last_draw_ms = now
        local temp_c = meow.temp() or 0
        local mic_lvl = meow.mic_level() or 0
        local bat_v, bat_pct = meow.bat()
        bat_v = bat_v or 0; bat_pct = bat_pct or 0

        table.remove(mic_hist, 1)
        table.insert(mic_hist, mic_lvl)

        if mode == 1 and logging_active then
            if now - last_log_ms >= cfg.log_interval_sec * 1000 then
                last_log_ms = now
                append_env(temp_c, mic_lvl, bat_v, bat_pct)
                meow.led(0, 60, 120)
                meow.delay(30)
                meow.led(0, 0, 0)
            end
        elseif mode == 2 and vox_armed then
            if mic_lvl >= cfg.vox_thresh then
                trigger_vox_capture()
            else
                meow.led(0, (math.floor(now / 1200) % 2 == 0) and 25 or 0, 0)
            end
        else
            meow.led(0, 0, 0)
        end

        draw_ui(temp_c, mic_lvl, bat_v, bat_pct)
    end

    meow.delay(25)
    return true
end
