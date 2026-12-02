-- ========================================================
--  MEOWKIT S3 // POCKET ANALOG VOLTMETER & SIGNAL GEN
--  Hardware: ESP32-S3 12-bit ADC + GPIO Output Driver
--  Author: DarkCyfr Tactical Suite
--  Mode 1: Rolling 0-3.3V ADC Oscilloscope (meow.adc_read)
--  Mode 2: Manual / Pulsed GPIO Signal Generator (pin_write)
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

-- Safe ESP32-S3 ADC1 / header GPIO candidates (avoid I2C 1/2, SPI, Flash, USB)
local PINS = { 8, 9, 10, 11, 12 }
local pin_idx = 1

local mode = 1 -- 1 = ADC Voltmeter, 2 = Signal Generator
local trace = {}
for i = 1, 56 do trace[i] = 0 end

local vmin, vmax = 3.30, 0.00
local sig_state = 0
local pulse_mode = 0 -- 0=MANUAL, 1=1Hz, 2=5Hz, 3=10Hz, 4=20Hz
local PULSE_HZ = { 0, 1, 5, 10, 20 }
local PULSE_LABELS = { "MANUAL", "1 Hz", "5 Hz", "10 Hz", "20 Hz" }

local last_draw_ms = 0
local last_pulse_ms = 0
local last_btn_ms = 0
local b_held_start = 0

local function configure_pin()
    local p = PINS[pin_idx]
    if mode == 1 then
        meow.pin_mode(p, "in")
        vmin, vmax = 3.30, 0.00
    else
        meow.pin_mode(p, "out")
        meow.pin_write(p, sig_state)
    end
end

configure_pin()

local function draw_adc(raw, volts, avg_v)
    meow.clear(COL_BG)
    local p = PINS[pin_idx]

    meow.rect(0, 0, 320, 24, COL_PANEL, true)
    meow.rect(0, 24, 320, 1, COL_CYAN, true)
    meow.text(8, 4, "ANALOG BENCH // SCOPE", COL_WHITE)
    meow.text(218, 4, string.format("[GPIO %d]", p), COL_CYAN)

    -- Metrics Card
    meow.rect(8, 30, 304, 58, COL_PANEL, true)
    meow.rect(8, 30, 304, 58, COL_BORDER, false)
    meow.text(16, 35, string.format("VOLTAGE: %0.3f V   RAW: %4d/4095", volts, raw), COL_LIME)
    meow.text(16, 54, string.format("MIN:%0.2fV  AVG:%0.2fV  MAX:%0.2fV", vmin, avg_v, vmax), COL_CYAN)
    meow.text(16, 70, "REF: 3.30V 12-BIT ADC1  [UP/DN] PIN", COL_MUTED)

    -- Rolling Trace
    meow.rect(8, 94, 304, 118, COL_PANEL, true)
    meow.rect(8, 94, 304, 118, COL_BORDER, false)
    meow.text(16, 98, "3.3V", COL_MUTED)
    meow.text(16, 146, "1.6V", COL_MUTED)
    meow.text(16, 192, "0.0V", COL_MUTED)

    -- Midline guide
    meow.rect(56, 152, 248, 1, COL_BORDER, true)

    local gx, gy_bot, gh = 56, 202, 98
    for i = 1, #trace - 1 do
        local y1 = gy_bot - math.floor((trace[i] / 3.3) * gh)
        local y2 = gy_bot - math.floor((trace[i + 1] / 3.3) * gh)
        local x1 = gx + (i - 1) * 4
        meow.rect(x1, y1, 4, 2, COL_LIME, true)
        if y1 ~= y2 then
            local top = math.min(y1, y2)
            local h = math.max(2, math.abs(y1 - y2))
            meow.rect(x1 + 3, top, 2, h, COL_CYAN, true)
        end
    end

    meow.rect(0, 218, 320, 22, COL_PANEL, true)
    meow.text(8, 221, "[A]SIG-GEN  [<]RST  [B]EXIT", COL_CYAN)
end

local function draw_siggen()
    meow.clear(COL_BG)
    local p = PINS[pin_idx]
    local scol = (sig_state == 1) and COL_LIME or COL_ORANGE

    meow.rect(0, 0, 320, 24, COL_PANEL, true)
    meow.rect(0, 24, 320, 1, COL_ORANGE, true)
    meow.text(8, 4, "ANALOG BENCH // SIG-GEN", COL_WHITE)
    meow.text(218, 4, string.format("[GPIO %d]", p), COL_ORANGE)

    meow.rect(10, 34, 300, 74, COL_PANEL, true)
    meow.rect(10, 34, 300, 74, scol, false)
    meow.text(18, 42, "OUTPUT LEVEL: " .. (sig_state == 1 and "HIGH (3.3V)" or "LOW  (0.0V)"), scol)
    meow.text(18, 64, "WAVEFORM:     " .. PULSE_LABELS[pulse_mode + 1], COL_CYAN)
    meow.text(18, 86, "ACTIVE PIN:   GPIO " .. tostring(p) .. " (PUSH-PULL)", COL_WHITE)

    -- Square wave visual preview
    meow.rect(10, 116, 300, 92, COL_PANEL, true)
    meow.rect(10, 116, 300, 92, COL_BORDER, false)
    meow.text(18, 122, "SIGNAL STATE MONITOR", COL_MUTED)
    if pulse_mode == 0 then
        local y = (sig_state == 1) and 152 or 188
        meow.rect(22, y, 276, 4, scol, true)
        meow.text(22, 162, "PRESS [RIGHT] TO TOGGLE HIGH/LOW", COL_WHITE)
    else
        local cycles = pulse_mode + 2
        local step = math.floor(260 / (cycles * 2))
        for c = 0, cycles - 1 do
            local x = 24 + c * step * 2
            meow.rect(x, 150, step, 3, COL_LIME, true)
            meow.rect(x + step, 150, 2, 40, COL_CYAN, true)
            meow.rect(x + step, 188, step, 3, COL_ORANGE, true)
            meow.rect(x + step * 2, 150, 2, 40, COL_CYAN, true)
        end
    end

    meow.rect(0, 218, 320, 22, COL_PANEL, true)
    meow.text(8, 221, "[A]SCOPE [<>]WAVE [^v]PIN", COL_CYAN)
end

function on_loop()
    local now = meow.millis()

    if meow.btn("B") then
        if b_held_start == 0 then b_held_start = now
        elseif now - b_held_start > 380 then
            meow.pin_mode(PINS[pin_idx], "in")
            meow.led(0, 0, 0)
            return false
        end
    else
        b_held_start = 0
    end

    -- Input Handling
    if now - last_btn_ms > 200 then
        if meow.btn("A") then
            mode = (mode == 1) and 2 or 1
            configure_pin()
            meow.tone(1600, 40)
            last_btn_ms = now
        elseif meow.btn("UP") then
            meow.pin_mode(PINS[pin_idx], "in")
            pin_idx = (pin_idx % #PINS) + 1
            configure_pin()
            meow.tone(1400, 25)
            last_btn_ms = now
        elseif meow.btn("DOWN") then
            meow.pin_mode(PINS[pin_idx], "in")
            pin_idx = (pin_idx == 1) and #PINS or (pin_idx - 1)
            configure_pin()
            meow.tone(1200, 25)
            last_btn_ms = now
        elseif meow.btn("RIGHT") then
            last_btn_ms = now
            if mode == 2 then
                if pulse_mode == 0 then
                    sig_state = (sig_state == 1) and 0 or 1
                    meow.pin_write(PINS[pin_idx], sig_state)
                    meow.tone(sig_state == 1 and 2000 or 900, 30)
                else
                    pulse_mode = (pulse_mode + 1) % #PULSE_HZ
                    meow.tone(1700, 30)
                end
            end
        elseif meow.btn("LEFT") then
            last_btn_ms = now
            if mode == 1 then
                vmin, vmax = 3.30, 0.00
                meow.tone(1100, 30)
            else
                pulse_mode = (pulse_mode + 1) % #PULSE_HZ
                meow.tone(1500, 30)
            end
        end
    end

    if mode == 1 then
        local raw = meow.adc_read(PINS[pin_idx]) or 0
        local volts = (raw / 4095.0) * 3.3
        if volts < vmin then vmin = volts end
        if volts > vmax then vmax = volts end

        if now - last_draw_ms >= 65 then
            last_draw_ms = now
            table.remove(trace, 1)
            table.insert(trace, volts)
            local sum = 0
            for i = 1, #trace do sum = sum + trace[i] end
            draw_adc(raw, volts, sum / #trace)
        end
    else
        local hz = PULSE_HZ[pulse_mode + 1]
        if hz > 0 then
            local half_ms = math.floor(500 / hz)
            if now - last_pulse_ms >= half_ms then
                last_pulse_ms = now
                sig_state = (sig_state == 1) and 0 or 1
                meow.pin_write(PINS[pin_idx], sig_state)
            end
        end
        if sig_state == 1 then meow.led(0, 80, 0) else meow.led(0, 0, 0) end
        if now - last_draw_ms >= 100 then
            last_draw_ms = now
            draw_siggen()
        end
    end

    meow.delay(15)
    return true
end
