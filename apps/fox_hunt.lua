-- ========================================================
--  MEOWKIT S3 // FOX HUNT RSSI DIRECTION FINDER
--  Modes: Wi-Fi Channel-Locked Sniff + BLE RSSI Geiger DF
--  Author: DarkCyfr Tactical Suite
--  Use: Walk down hidden trackers, cameras, or rogue APs
-- ========================================================

local COL_BG      = 0x10A2
local COL_PANEL   = 0x18E4
local COL_BORDER  = 0x31A6
local COL_CYAN    = 0x07FF
local COL_LIME    = 0xBEE7
local COL_ORANGE  = 0xFD20
local COL_RED     = 0xF800
local COL_BLUE    = 0x001F
local COL_WHITE   = 0xFFFF
local COL_MUTED   = 0x8410

local mode = 1         -- 1 = TARGET PICKER, 2 = LOCKED HUNT
local targets = {}     -- { radio="WIFI"|"BLE", mac, name, rssi, ch, vendor }
local sel_idx = 1
local locked = nil
local cur_rssi = -100
local prev_rssi = -100
local peak_rssi = -100
local last_seen_ms = 0
local audio_on = true
local last_poll_ms = -99999
local last_btn_ms = 0
local b_held_start = 0
local dirty = true

-- Load OUI vendor lookup from /config/ouis.cfg (or .example)
local VENDOR_OUI = {}
do
    local txt = meow.read_file("/config/ouis.cfg") or meow.read_file("/config/ouis.cfg.example")
    if txt then
        for line in txt:gmatch("[^\r\n]+") do
            line = line:match("^%s*(.-)%s*$")
            if line ~= "" and not line:match("^[#;]") then
                local pfx, _, _, lbl = line:match("^([^,]+),([^,]+),([^,]+),(.+)$")
                if pfx and lbl then
                    VENDOR_OUI[pfx:match("^%s*(.-)%s*$"):upper()] = lbl:match("^%s*(.-)%s*$")
                end
            end
        end
    end
end

local function lookup_vendor(mac)
    if not mac then return nil end
    return VENDOR_OUI[mac:upper():sub(1, 8)]
end

local function scan_targets()
    targets = {}
    meow.clear(COL_BG)
    meow.rect(20, 90, 280, 56, COL_PANEL, true)
    meow.rect(20, 90, 280, 56, COL_CYAN, false)
    meow.text(36, 108, "SCANNING WI-FI + BLE TARGETS...", COL_CYAN)

    local aps = meow.wifi_scan() or {}
    for _, ap in ipairs(aps) do
        local mac = (ap.bssid or ""):upper()
        table.insert(targets, {
            radio  = "WIFI",
            mac    = mac,
            name   = (ap.ssid and ap.ssid ~= "") and ap.ssid or "<HIDDEN>",
            rssi   = ap.rssi or -99,
            ch     = ap.channel or 1,
            vendor = lookup_vendor(mac)
        })
    end

    if meow.ble_scan then
        local devs = meow.ble_scan(1200)
        if devs then
            for _, d in ipairs(devs) do
                local mac = (d.mac or ""):upper()
                table.insert(targets, {
                    radio  = "BLE",
                    mac    = mac,
                    name   = (d.name and d.name ~= "") and d.name or "BLE Device",
                    rssi   = d.rssi or -99,
                    ch     = 0,
                    vendor = lookup_vendor(mac)
                })
            end
        end
    end

    table.sort(targets, function(a, b) return a.rssi > b.rssi end)
    sel_idx = 1
    dirty = true
end

-- Check for one-tap handoff from surveillance_radar.lua or tracker_sweep.lua
local function try_load_handoff()
    local h = meow.read_file("/config/hunt_target.cfg")
    if not h or #h < 10 then return false end
    local line = h:match("[^\r\n]+")
    if not line then return false end
    local radio, mac, name, ch = line:match("^([^,]+),([^,]+),([^,]+),?(%d*)$")
    if radio and mac and mac:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") then
        mac = mac:upper()
        locked = {
            radio  = radio:upper(),
            mac    = mac,
            name   = name or mac,
            rssi   = -90,
            ch     = tonumber(ch) or 1,
            vendor = lookup_vendor(mac)
        }
        cur_rssi = -90; prev_rssi = -90; peak_rssi = -90
        last_seen_ms = 0
        mode = 2
        dirty = true
        return true
    end
    return false
end

if not try_load_handoff() then
    scan_targets()
end

local function rssi_to_pct(rssi)
    -- Map -100 dBm .. -30 dBm -> 0 .. 100%
    return math.max(0, math.min(100, math.floor(((rssi + 100) / 70.0) * 100)))
end

local function poll_locked()
    if not locked then return end
    local found_rssi = nil

    if locked.radio == "WIFI" then
        if meow.wifi_sniff then
            local sn = meow.wifi_sniff(450, locked.ch) or {}
            if sn.seen then
                for _, s in ipairs(sn.seen) do
                    if (s.mac or ""):upper() == locked.mac then
                        found_rssi = s.rssi
                        break
                    end
                end
            end
        end
        if not found_rssi then
            local aps = meow.wifi_scan() or {}
            for _, ap in ipairs(aps) do
                if (ap.bssid or ""):upper() == locked.mac then
                    found_rssi = ap.rssi
                    locked.ch = ap.channel or locked.ch
                    break
                end
            end
        end
    else
        local devs = meow.ble_scan(750)
        if devs then
            for _, d in ipairs(devs) do
                if (d.mac or ""):upper() == locked.mac then
                    found_rssi = d.rssi
                    break
                end
            end
        end
    end

    if found_rssi then
        prev_rssi = cur_rssi
        cur_rssi = found_rssi
        if cur_rssi > peak_rssi then peak_rssi = cur_rssi end
        last_seen_ms = meow.millis()

        local pct = rssi_to_pct(cur_rssi)
        if pct >= 80 then meow.led(255, 0, 0)
        elseif pct >= 60 then meow.led(255, 90, 0)
        elseif pct >= 40 then meow.led(0, 220, 60)
        elseif pct >= 20 then meow.led(0, 160, 255)
        else meow.led(0, 0, 120) end

        if audio_on then
            local pitch = math.floor(700 + pct * 24)
            meow.tone(pitch, 35)
        end
    else
        meow.led(0, 0, 0)
    end
    dirty = true
end

local function draw_picker()
    meow.clear(COL_BG)
    meow.rect(0, 0, 320, 24, COL_PANEL, true)
    meow.rect(0, 24, 320, 1, COL_CYAN, true)
    meow.text(8, 4, "FOX HUNT // PICK TARGET", COL_WHITE)
    meow.text(230, 4, string.format("[%d FOUND]", #targets), COL_CYAN)

    meow.rect(6, 30, 308, 182, COL_PANEL, true)
    meow.rect(6, 30, 308, 182, COL_BORDER, false)

    if #targets == 0 then
        meow.text(20, 100, "NO TARGETS FOUND", COL_ORANGE)
        meow.text(20, 124, "Press [RIGHT] to rescan.", COL_MUTED)
    else
        local start_i = math.max(1, sel_idx - 3)
        for row = 0, 3 do
            local idx = start_i + row
            local t = targets[idx]
            if not t then break end
            local y = 36 + row * 42
            if idx == sel_idx then meow.rect(8, y, 304, 40, 0x2965, true) end
            local rcol = (t.radio == "WIFI") and COL_CYAN or COL_ORANGE
            local vtag = t.vendor and (" [" .. t.vendor:sub(1, 10) .. "]") or ""
            meow.text(12, y + 3, string.format("[%s] %s", t.radio, (t.name:sub(1, 14) .. vtag):sub(1, 24)), rcol)
            meow.text(12, y + 21, string.format("%s  %ddBm", t.mac, t.rssi), COL_MUTED)
        end
    end

    meow.rect(0, 218, 320, 22, COL_PANEL, true)
    meow.text(6, 221, "[A]LOCK  [>]RESCAN  [B]EXIT", COL_CYAN)
    dirty = false
end

local function draw_hunt()
    meow.clear(COL_BG)
    local pct = rssi_to_pct(cur_rssi)
    local age = math.floor((meow.millis() - last_seen_ms) / 1000)
    local lost = (last_seen_ms == 0 or age > 6)

    local mcol = lost and COL_MUTED or (pct >= 80 and COL_RED or (pct >= 60 and COL_ORANGE or (pct >= 40 and COL_LIME or COL_CYAN)))

    meow.rect(0, 0, 320, 24, COL_PANEL, true)
    meow.rect(0, 24, 320, 1, mcol, true)
    meow.text(8, 4, "FOX HUNT // LOCKED", COL_WHITE)
    meow.text(230, 4, "[" .. locked.radio .. "]", mcol)

    -- Target Card
    meow.rect(8, 30, 304, 52, COL_PANEL, true)
    meow.rect(8, 30, 304, 52, COL_BORDER, false)
    local vlbl = locked.vendor and (" [" .. locked.vendor:sub(1, 12) .. "]") or ""
    meow.text(16, 35, (locked.name:sub(1, 16) .. vlbl):sub(1, 28), COL_WHITE)
    meow.text(16, 55, locked.mac .. (locked.ch > 0 and (" CH" .. tostring(locked.ch)) or ""), COL_MUTED)

    -- Giant Proximity Meter
    meow.rect(8, 88, 304, 122, COL_PANEL, true)
    meow.rect(8, 88, 304, 122, mcol, false)

    local trend = (cur_rssi > prev_rssi + 1) and "CLOSER +" or ((cur_rssi < prev_rssi - 1) and "FARTHER -" or "STEADY")
    meow.text(16, 96, lost and "SIGNAL: SEARCHING..." or string.format("RSSI: %d dBm   (%s)", cur_rssi, trend), mcol)
    meow.text(16, 118, string.format("PEAK: %d dBm   PROX: %d%%   AGE: %ds", peak_rssi, pct, age), COL_CYAN)

    -- Segmented Bar
    meow.rect(16, 146, 288, 28, COL_BG, true)
    meow.rect(16, 146, 288, 28, COL_BORDER, false)
    local bw = math.floor((pct / 100.0) * 282)
    if bw > 0 and not lost then
        meow.rect(19, 149, bw, 22, mcol, true)
    end

    meow.text(16, 184, "GEIGER AUDIO: " .. (audio_on and "ON" or "MUTED") .. "  ([>] TOGGLE)", COL_MUTED)

    meow.rect(0, 218, 320, 22, COL_PANEL, true)
    meow.text(6, 221, "[A]UNLOCK  [>]SFX  HOLD[B]EX", COL_CYAN)
    dirty = false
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

    if now - last_btn_ms > 200 then
        if mode == 1 then
            if meow.btn("DOWN") and sel_idx < #targets then
                sel_idx = sel_idx + 1; last_btn_ms = now; dirty = true
            elseif meow.btn("UP") and sel_idx > 1 then
                sel_idx = sel_idx - 1; last_btn_ms = now; dirty = true
            elseif meow.btn("RIGHT") then
                last_btn_ms = now; scan_targets()
            elseif meow.btn("A") and #targets > 0 then
                locked = targets[sel_idx]
                cur_rssi = locked.rssi
                prev_rssi = locked.rssi
                peak_rssi = locked.rssi
                last_seen_ms = now
                mode = 2
                last_poll_ms = -99999
                meow.tone(2000, 50)
                last_btn_ms = now; dirty = true
            end
        else
            if meow.btn("A") then
                mode = 1; locked = nil; meow.led(0, 0, 0)
                meow.write_file("/config/hunt_target.cfg", "")
                if #targets == 0 then scan_targets() end
                meow.tone(1100, 40)
                last_btn_ms = now; dirty = true
            elseif meow.btn("RIGHT") or meow.btn("LEFT") then
                audio_on = not audio_on
                last_btn_ms = now; dirty = true
            end
        end
    end

    if mode == 2 and (now - last_poll_ms >= 900) then
        last_poll_ms = now
        poll_locked()
    end

    if dirty then
        if mode == 1 then draw_picker() else draw_hunt() end
    end
    meow.delay(25)
    return true
end
