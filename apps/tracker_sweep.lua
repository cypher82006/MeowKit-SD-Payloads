-- ========================================================
--  MEOWKIT S3 // BLE TRACKER & ANTI-STALKING SWEEPER
--  Detects: Apple AirTag/FindMy, Samsung SmartTag,
--           Google Find My Device (Moto/Chipolo/Pebblebee), Tile
--  Author: DarkCyfr Tactical Suite
--  Shared Ignore List: /config/ignore.cfg  |  Log: /logs/trackers.csv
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

local ignored = {}
local function load_ignored()
    local txt = meow.read_file("/config/ignore.cfg") or meow.read_file("/config/ignore.cfg.example")
    if not txt then return end
    for line in txt:gmatch("[^\r\n]+") do
        line = line:match("^%s*(.-)%s*$"):upper()
        if line:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") then ignored[line] = true end
    end
end
load_ignored()

local trackers = {}   -- list
local by_mac = {}     -- mac -> record
local sweep_cnt = 0
local sel_idx = 1
local pocket_mode = false
local bt_error = nil
local csv_ready = false
local toast_msg = nil
local toast_until = 0
local last_sweep_ms = -99999
local last_btn_ms = 0
local b_held_start = 0
local dirty = true

local function classify_tracker(d)
    local cid = d.company_id
    local mfg = d.mfg_hex or ""
    -- Apple AirTag / FindMy: Company ID 0x004C + Continuity Type 0x12 (offset 4..5 in hex = 2nd byte after 4C00)
    if cid == 0x004C and (mfg:sub(5, 6) == "12" or mfg:sub(5, 6) == "07") then
        return "AIRTAG", "Apple FindMy"
    end
    if d.uuids then
        for _, u in ipairs(d.uuids) do
            if u == "FD5A" then return "SAMSUNG", "Galaxy SmartTag"
            elseif u == "FEAA" then return "GOOGLE", "Google FindMy"
            elseif u == "FEED" or u == "FEEC" then return "TILE", "Tile Tracker" end
        end
    end
    return nil, nil
end

local function log_tracker(rec)
    if not meow.append_file then return end
    if not csv_ready then
        if not meow.read_file("/logs/trackers.csv") then
            meow.write_file("/logs/trackers.csv", "uptime_ms,kind,mac,rssi,hits,following\n")
        end
        csv_ready = true
    end
    meow.append_file("/logs/trackers.csv", string.format("%d,%s,%s,%d,%d,%s\n",
        meow.millis(), rec.kind, rec.mac, rec.rssi, rec.hits, rec.hits >= 3 and "YES" or "NO"))
end

local function run_sweep()
    sweep_cnt = sweep_cnt + 1
    local devs, err = meow.ble_scan(1600)
    if not devs then
        bt_error = err or "Enable BT in Settings"
        meow.led(255, 0, 0)
        dirty = true
        return
    end
    bt_error = nil

    local following_alert = false
    for _, d in ipairs(devs) do
        local mac = (d.mac or ""):upper()
        if not ignored[mac] then
            local kind, label = classify_tracker(d)
            if kind then
                local rec = by_mac[mac]
                if rec then
                    rec.hits = rec.hits + 1
                    rec.rssi = d.rssi or rec.rssi
                    if rec.rssi > rec.peak then rec.peak = rec.rssi end
                    rec.last_ms = meow.millis()
                    if rec.hits >= 3 then following_alert = true end
                    log_tracker(rec)
                else
                    rec = {
                        kind = kind, label = label, mac = mac,
                        rssi = d.rssi or -99, peak = d.rssi or -99,
                        hits = 1, last_ms = meow.millis()
                    }
                    by_mac[mac] = rec
                    table.insert(trackers, 1, rec)
                    log_tracker(rec)
                end
            end
        end
    end

    table.sort(trackers, function(a, b)
        if a.hits ~= b.hits then return a.hits > b.hits end
        return a.rssi > b.rssi
    end)

    if following_alert then
        meow.led(255, 0, 0)
        meow.tone(2400, 100); meow.delay(50); meow.tone(1800, 100)
    elseif #trackers > 0 then
        meow.led(220, 90, 0)
    else
        meow.led(0, 50, 0)
    end
    dirty = true
end

local function draw_ui()
    if toast_msg and now >= toast_until then
        toast_msg = nil; dirty = true
    end

    if pocket_mode then return end
    meow.clear(COL_BG)

    local has_follow = false
    for _, t in ipairs(trackers) do if t.hits >= 3 then has_follow = true; break end end
    local hcol = bt_error and COL_RED or (has_follow and COL_RED or (#trackers > 0 and COL_ORANGE or COL_LIME))

    meow.rect(0, 0, 320, 24, COL_PANEL, true)
    meow.rect(0, 24, 320, 1, hcol, true)
    meow.text(8, 4, "TRACKER SWEEPER #" .. tostring(sweep_cnt), COL_WHITE)
    meow.text(224, 4, has_follow and "[FOLLOW!]" or string.format("[%d FOUND]", #trackers), hcol)

    meow.rect(6, 30, 308, 182, COL_PANEL, true)
    meow.rect(6, 30, 308, 182, hcol, false)

    if bt_error then
        meow.text(18, 86, "BLE SCANNER UNAVAILABLE", COL_RED)
        meow.text(18, 112, "ERR: " .. bt_error, COL_ORANGE)
        meow.text(18, 140, "Enable Bluetooth in Settings!", COL_WHITE)
    elseif #trackers == 0 then
        meow.text(18, 86, "NO TRACKERS DETECTED", COL_LIME)
        meow.text(18, 114, "Watching: AirTag, SmartTag,", COL_MUTED)
        meow.text(18, 134, "Google FindMy, & Tile BLE.", COL_MUTED)
    else
        if sel_idx > #trackers then sel_idx = #trackers end
        local start_i = math.max(1, sel_idx - 3)
        for row = 0, 3 do
            local idx = start_i + row
            local t = trackers[idx]
            if not t then break end
            local y = 36 + row * 42
            if idx == sel_idx then meow.rect(8, y, 304, 40, 0x2965, true) end
            local col = (t.hits >= 3) and COL_RED or COL_CYAN
            local tag = (t.hits >= 3) and "FOLLOW!" or ("x" .. tostring(t.hits))
            meow.text(12, y + 3, string.format("[%s] %s (%s)", t.kind, t.label, tag), col)
            meow.text(12, y + 21, string.format("%s  %ddBm (pk %d)", t.mac, t.rssi, t.peak), COL_MUTED)
        end
    end

    meow.rect(0, 218, 320, 22, COL_PANEL, true)
    meow.text(6, 221, "[<]HUNT [A]IGN [>]PCKT [^v]S", COL_CYAN)
    if toast_msg and meow.millis() < toast_until then
        meow.rect(30, 96, 260, 44, COL_PANEL, true)
        meow.rect(30, 96, 260, 44, COL_LIME, false)
        meow.text(44, 110, toast_msg, COL_LIME)
    end
    dirty = false
end

function on_loop()
    local now = meow.millis()

    if meow.btn("B") then
        if b_held_start == 0 then b_held_start = now
        elseif now - b_held_start > 380 then
            if meow.backlight then meow.backlight(nil) end
            meow.led(0, 0, 0)
            return false
        end
    else
        b_held_start = 0
    end

    if toast_msg and now >= toast_until then
        toast_msg = nil; dirty = true
    end

    if pocket_mode then
        if meow.btn("A") or meow.btn("LEFT") or meow.btn("RIGHT") or meow.btn("UP") or meow.btn("DOWN") then
            pocket_mode = false
            if meow.backlight then meow.backlight(nil) end
            meow.tone(1600, 30)
            last_btn_ms = now; dirty = true
        end
    elseif now - last_btn_ms > 200 then
        if meow.btn("DOWN") and sel_idx < #trackers then
            sel_idx = sel_idx + 1; last_btn_ms = now; dirty = true
        elseif meow.btn("UP") and sel_idx > 1 then
            sel_idx = sel_idx - 1; last_btn_ms = now; dirty = true
        elseif meow.btn("LEFT") and #trackers > 0 then
            local t = trackers[sel_idx]
            if t then
                local line = string.format("BLE,%s,%s_%s,0\n", t.mac, t.kind, (t.label or "Tag"):gsub(",", "_"))
                meow.write_file("/config/hunt_target.cfg", line)
                toast_msg = "SENT TO FOX_HUNT!"
                toast_until = now + 1500
                meow.tone(2200, 60)
                dirty = true
            end
            last_btn_ms = now
        elseif meow.btn("RIGHT") then
            pocket_mode = true
            if meow.backlight then meow.backlight(0) end
            last_btn_ms = now
        elseif meow.btn("A") and #trackers > 0 then
            local t = trackers[sel_idx]
            if t then
                ignored[t.mac] = true
                by_mac[t.mac] = nil
                table.remove(trackers, sel_idx)
                meow.append_file("/config/ignore.cfg", t.mac .. "\n")
                meow.tone(1300, 50)
                dirty = true
            end
            last_btn_ms = now
        end
    end

    if now - last_sweep_ms >= 4500 then
        last_sweep_ms = now
        run_sweep()
    end

    if dirty then draw_ui() end
    meow.delay(30)
    return true
end
