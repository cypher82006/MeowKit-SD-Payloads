-- ========================================================
--  MEOWKIT S3 // SYSTEM & HEAP DIAGNOSTICS CONSOLE
--  Hardware: PSRAM/SRAM Allocator + PMU + IMU + Wi-Fi + I2C
--  Author: DarkCyfr Tactical Suite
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

local i2c_count = 0
local has_nfc = false
local gc_runs = 0
local last_draw_ms = 0
local last_btn_ms = 0
local b_held_start = 0

local function scan_bus()
    local devs = meow.i2c_scan() or {}
    i2c_count = #devs
    has_nfc = false
    for _, addr in ipairs(devs) do
        if addr == "0x50" then has_nfc = true end
    end
end

scan_bus()

local function draw_ui()
    local sram_free, sram_blk, psram_free = meow.mem()
    local bat_v, bat_pct, chg, vbus = meow.bat()
    local temp_c = meow.temp() or 0
    local ws = meow.wifi_status() or {}
    local up_s = math.floor(meow.millis() / 1000)

    local sram_kb = math.floor((sram_free or 0) / 1024)
    local blk_kb  = math.floor((sram_blk or 0) / 1024)
    local ps_kb   = math.floor((psram_free or 0) / 1024)

    meow.clear(COL_BG)

    -- Header
    meow.rect(0, 0, 320, 24, COL_PANEL, true)
    meow.rect(0, 24, 320, 1, COL_CYAN, true)
    meow.text(8, 4, "SYS DIAGNOSTICS // v1.0.4", COL_WHITE)
    meow.text(230, 4, string.format("UP %dm%02ds", math.floor(up_s / 60), up_s % 60), COL_CYAN)

    -- Memory Card
    meow.rect(8, 30, 304, 62, COL_PANEL, true)
    meow.rect(8, 30, 304, 62, COL_BORDER, false)
    meow.text(16, 35, "MEMORY ARCHITECTURE (PSRAM + SRAM)", COL_CYAN)
    meow.text(16, 53, string.format("SRAM FREE: %3d KB  MAX BLK: %3d KB", sram_kb, blk_kb),
        (sram_kb < 40) and COL_RED or COL_LIME)
    meow.text(16, 71, string.format("PSRAM FREE: %4d KB   GC RUNS: %d", ps_kb, gc_runs), COL_WHITE)

    -- Power & Thermal Card
    meow.rect(8, 98, 304, 54, COL_PANEL, true)
    meow.rect(8, 98, 304, 54, COL_BORDER, false)
    local pwr_tag = chg and "CHG" or (vbus and "USB" or "BAT")
    meow.text(16, 104, string.format("POWER: %0.2fV (%3.0f%%) [%s]", bat_v or 0, bat_pct or 0, pwr_tag),
        (bat_pct and bat_pct < 20) and COL_RED or COL_LIME)
    meow.text(16, 126, string.format("BOARD TEMP: %0.1f C", temp_c),
        (temp_c > 55) and COL_ORANGE or COL_WHITE)

    -- Hardware & Radio Card
    meow.rect(8, 158, 304, 54, COL_PANEL, true)
    meow.rect(8, 158, 304, 54, COL_BORDER, false)
    local wtxt = ws.connected and ("WIFI: " .. tostring(ws.ip) .. " (" .. tostring(ws.rssi) .. "dBm)")
                              or "WIFI: DISCONNECTED"
    meow.text(16, 164, wtxt, ws.connected and COL_LIME or COL_ORANGE)
    meow.text(16, 186, string.format("I2C BUS: %d DEVS  NFC(0x50): %s",
        i2c_count, has_nfc and "OK" or "N/A"), has_nfc and COL_CYAN or COL_MUTED)

    -- Footer
    meow.rect(0, 218, 320, 22, COL_PANEL, true)
    meow.text(8, 221, "[A]RUN GC  [>]I2C SCAN  [B]EX", COL_CYAN)
end

function on_loop()
    local now = meow.millis()

    if meow.btn("B") then
        if b_held_start == 0 then b_held_start = now
        elseif now - b_held_start > 380 then
            return false
        end
    else
        b_held_start = 0
    end

    if now - last_btn_ms > 240 then
        if meow.btn("A") then
            meow.gc()
            gc_runs = gc_runs + 1
            meow.tone(2000, 40)
            last_btn_ms = now
            last_draw_ms = 0
        elseif meow.btn("RIGHT") then
            scan_bus()
            meow.tone(1600, 40)
            last_btn_ms = now
            last_draw_ms = 0
        end
    end

    if now - last_draw_ms >= 500 then
        last_draw_ms = now
        draw_ui()
    end

    meow.delay(25)
    return true
end
