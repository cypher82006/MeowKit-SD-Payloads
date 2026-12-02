-- ========================================================
--  MEOWKIT S3 // MAGNETIC & EMF FIELD SWEEPER
--  Hardware: BMM150 3-Axis Magnetometer + Speaker + LED
--  Author: DarkCyfr Tactical Suite
--  Use: Locate hidden magnets, speakers, wiring & bugs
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

local base_mag = 45.0
local peak_delta = 0.0
local audio_on = true
local history = {}
for i = 1, 56 do history[i] = 0 end

local last_draw_ms = 0
local last_click_ms = 0
local last_btn_ms = 0
local b_held_start = 0

-- Capture initial ambient baseline
do
    local mx, my, mz = meow.mag()
    local m = math.sqrt(mx * mx + my * my + mz * mz)
    if m > 1.0 then base_mag = m end
end

local function draw_frame(mx, my, mz, mag, delta)
    meow.clear(COL_BG)

    local lvl_col = COL_LIME
    local tag = "[NOMINAL]"
    if delta >= 60 then
        lvl_col = COL_RED; tag = "[STRONG!]"
    elseif delta >= 20 then
        lvl_col = COL_ORANGE; tag = "[ANOMALY]"
    elseif delta >= 8 then
        lvl_col = COL_CYAN; tag = "[ELEVATED]"
    end

    -- Header
    meow.rect(0, 0, 320, 24, COL_PANEL, true)
    meow.rect(0, 24, 320, 1, lvl_col, true)
    meow.text(8, 4, "EMF / MAG FIELD SWEEPER", COL_WHITE)
    meow.text(218, 4, tag, lvl_col)

    -- Live Readout Card
    meow.rect(8, 30, 304, 62, COL_PANEL, true)
    meow.rect(8, 30, 304, 62, lvl_col, false)
    meow.text(16, 35, string.format("FIELD: %6.1f uT   DELTA: %+6.1f", mag, delta), COL_WHITE)
    meow.text(16, 54, string.format("X:%+5.1f  Y:%+5.1f  Z:%+5.1f", mx, my, mz), COL_CYAN)
    meow.text(16, 72, string.format("BASE: %5.1f uT   PEAK: %5.1f uT", base_mag, peak_delta), COL_MUTED)

    -- Rolling Waveform Graph
    meow.rect(8, 98, 304, 112, COL_PANEL, true)
    meow.rect(8, 98, 304, 112, COL_BORDER, false)
    meow.text(16, 102, "MAGNETIC FLUX TRACE (0-120 uT)", COL_MUTED)

    local gx, gy_bot, gh = 16, 202, 80
    for i = 1, #history do
        local v = math.min(120, math.max(0, history[i]))
        local bh = math.floor((v / 120) * gh)
        if bh > 0 then
            local bc = (v >= 60) and COL_RED or ((v >= 20) and COL_ORANGE or ((v >= 8) and COL_CYAN or COL_LIME))
            meow.rect(gx + (i - 1) * 5, gy_bot - bh, 4, bh, bc, true)
        end
    end

    -- Footer
    meow.rect(0, 218, 320, 22, COL_PANEL, true)
    meow.text(8, 221, "[A]TARE  [>]SFX:" .. (audio_on and "ON " or "OFF"), COL_CYAN)
    meow.text(224, 221, "[B] EXIT", COL_ORANGE)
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

    local mx, my, mz = meow.mag()
    local mag = math.sqrt(mx * mx + my * my + mz * mz)
    local delta = math.abs(mag - base_mag)
    if delta > peak_delta then peak_delta = delta end

    -- Controls
    if now - last_btn_ms > 220 then
        if meow.btn("A") then
            base_mag = mag
            peak_delta = 0.0
            last_btn_ms = now
            meow.tone(1800, 50)
        elseif meow.btn("RIGHT") or meow.btn("LEFT") then
            audio_on = not audio_on
            last_btn_ms = now
            if audio_on then meow.tone(1500, 30) end
        end
    end

    -- Geiger audio + LED proportional to delta
    if delta >= 8 then
        local interval = math.max(70, math.floor(600 - delta * 6))
        if audio_on and (now - last_click_ms >= interval) then
            last_click_ms = now
            local pitch = math.min(3200, math.floor(1100 + delta * 18))
            meow.tone(pitch, 18)
        end
        if delta >= 60 then meow.led(255, 0, 0)
        elseif delta >= 20 then meow.led(220, 100, 0)
        else meow.led(0, 120, 220) end
    else
        meow.led(0, 0, 0)
    end

    if now - last_draw_ms >= 75 then
        last_draw_ms = now
        table.remove(history, 1)
        table.insert(history, delta)
        draw_frame(mx, my, mz, mag, delta)
    end

    meow.delay(20)
    return true
end
