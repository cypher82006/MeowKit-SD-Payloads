-- ========================================================
--  MEOWKIT S3 // SURVEILLANCE RADAR & THREAT SENTINEL
--  Inspired by SquachWatch-CYD (2.4GHz Wi-Fi + BLE + Sniff)
--  Detects: FLOCK, AXON, ALPR, META, SKIMMER, RAVEN, DRONE,
--           CAMERA, RING, DEAUTH, EVILTWIN, HACKER, LISTENER
--  Author: DarkCyfr Tactical Suite
--  Config: /config/sentinel.cfg & /config/ignore.cfg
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

local CONF_RANK = { LOW = 1, MED = 2, HIGH = 3 }

local cfg = {
    min_conf = "MED",
    listener_mode = false,
    ibeacon_mode = false,
    audio_alerts = true,
    log_file = "/logs/sentinel.csv",
    my_alerts = {}
}

local ignored = {}

local function trim(s) return s and s:match("^%s*(.-)%s*$") or "" end

local function load_configs()
    local txt = meow.read_file("/config/sentinel.cfg") or meow.read_file("/config/sentinel.cfg.example")
    if txt then
        for line in txt:gmatch("[^\r\n]+") do
            line = trim(line)
            if line ~= "" and not line:match("^[#;]") then
                local k, v = line:match("^([%w_]+)%s*=%s*(.*)$")
                if k and v then
                    k = k:upper(); v = trim(v)
                    if k == "MIN_CONFIDENCE" and CONF_RANK[v:upper()] then cfg.min_conf = v:upper()
                    elseif k == "LISTENER_MODE" then cfg.listener_mode = (v:lower() == "true" or v == "1")
                    elseif k == "IBEACON_MODE" then cfg.ibeacon_mode = (v:lower() == "true" or v == "1")
                    elseif k == "AUDIO_ALERTS" then cfg.audio_alerts = (v:lower() == "true" or v == "1")
                    elseif k == "LOG_FILE" then cfg.log_file = v
                    elseif k == "MY_ALERT" and v ~= "" then table.insert(cfg.my_alerts, v:lower()) end
                end
            end
        end
    end
    local ig = meow.read_file("/config/ignore.cfg") or meow.read_file("/config/ignore.cfg.example")
    if ig then
        for line in ig:gmatch("[^\r\n]+") do
            line = trim(line):upper()
            if line:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") then ignored[line] = true end
        end
    end
end

load_configs()

-- Audited OUI Signature Tables (Prefix -> { type, conf, label })
local WIFI_OUI = {
    -- Flock Safety registered + common ALPR modules
    ["58:8E:81"] = { "FLOCK",  "HIGH", "Flock Safety" },
    ["B4:E3:F9"] = { "FLOCK",  "LOW",  "Flock/SiLabs" },
    ["70:C9:4E"] = { "FLOCK",  "LOW",  "Flock/Liteon" },
    -- Axon Bodycam / TASER
    ["00:25:DF"] = { "AXON",   "HIGH", "Axon Enterprise" },
    ["00:1E:C0"] = { "AXON",   "MED",  "Axon/Microchip" },
    -- ALPR (Motorola / Genetec)
    ["00:04:56"] = { "ALPR",   "HIGH", "Motorola ALPR" },
    ["00:1A:1B"] = { "ALPR",   "HIGH", "Motorola Sol." },
    ["00:1C:C0"] = { "ALPR",   "MED",  "Genetec ALPR" },
    -- Covert / IP Cameras
    ["2C:AA:8E"] = { "CAMERA", "HIGH", "Wyze Cam" },
    ["7C:78:B2"] = { "CAMERA", "HIGH", "Wyze Cam" },
    ["AC:CC:8E"] = { "CAMERA", "HIGH", "Axis Cam" },
    ["00:40:8C"] = { "CAMERA", "HIGH", "Axis Cam" },
    ["70:B3:D5"] = { "CAMERA", "MED",  "Verkada Cam" },
    ["00:18:85"] = { "CAMERA", "HIGH", "Avigilon Cam" },
    ["C0:56:E3"] = { "CAMERA", "HIGH", "Hikvision" },
    ["4C:11:BF"] = { "CAMERA", "HIGH", "Dahua Cam" },
    -- Ring
    ["34:3E:A4"] = { "RING",   "HIGH", "Ring Cam" },
    ["50:14:79"] = { "RING",   "HIGH", "Ring Cam" },
    ["64:9A:63"] = { "RING",   "HIGH", "Ring Cam" },
    ["9C:76:13"] = { "RING",   "HIGH", "Ring Cam" },
    -- Smart Speakers / Listeners (Sonos - opt-in)
    ["00:0E:58"] = { "LISTENER", "HIGH", "Sonos Mic" },
    ["5C:AA:FD"] = { "LISTENER", "HIGH", "Sonos Mic" },
    ["78:28:CA"] = { "LISTENER", "HIGH", "Sonos Mic" },
    ["B8:E9:37"] = { "LISTENER", "HIGH", "Sonos Mic" },
    ["94:9F:3E"] = { "LISTENER", "HIGH", "Sonos Mic" }
}

local BLE_UUID_SIG = {
    ["FD5F"] = { "META",     "HIGH", "Meta/Ray-Ban" },
    ["FFFA"] = { "DRONE",    "HIGH", "RemoteID Drone" },
    ["1101"] = { "SKIMMER",  "MED",  "BT SPP Skimmer" },
    ["3081"] = { "HACKER",   "HIGH", "Flipper Zero" },
    ["3082"] = { "HACKER",   "HIGH", "Flipper Zero" },
    ["3083"] = { "HACKER",   "HIGH", "Flipper Zero" },
    ["FE07"] = { "LISTENER", "HIGH", "Sonos BLE" }
}

local catches = {}       -- list of records
local catch_map = {}     -- key -> record
local ch_counts = {}
for i = 1, 13 do ch_counts[i] = 0 end
local last_deauth = 0
local last_mgmt = 0
local ble_status = "OK"
local sweep_num = 0
local view_mode = 1      -- 1=LOG, 2=AIRWAVES, 3=CONTROLS
local sort_mode = 1      -- 1=LATEST, 2=RSSI, 3=TYPE
local sel_row = 1
local ctrl_sel = 1
local pocket_mode = false
local csv_ready = false
local last_sweep_ms = -99999
local last_btn_ms = 0
local b_held_start = 0
local dirty = true

local function log_csv(rec)
    if not meow.append_file then return end
    if not csv_ready then
        if not meow.read_file(cfg.log_file) then
            meow.write_file(cfg.log_file, "uptime_ms,type,conf,mac,name,rssi,detail\n")
        end
        csv_ready = true
    end
    local row = string.format("%d,%s,%s,%s,%s,%d,%s\n",
        meow.millis(), rec.kind, rec.conf, rec.mac,
        (rec.name or ""):gsub(",", "_"), rec.rssi or -100, (rec.detail or ""):gsub(",", "_"))
    meow.append_file(cfg.log_file, row)
end

local function record_catch(kind, conf, mac, name, rssi, detail)
    mac = (mac or "00:00:00:00:00:00"):upper()
    if ignored[mac] then return false end
    if kind == "LISTENER" and not cfg.listener_mode then return false end
    if kind == "IBEACON" and not cfg.ibeacon_mode then return false end
    if (CONF_RANK[conf] or 1) < (CONF_RANK[cfg.min_conf] or 2) then return false end

    local key = kind .. "|" .. mac
    local existing = catch_map[key]
    local is_new = false
    if existing then
        existing.hits = existing.hits + 1
        existing.last_ms = meow.millis()
        if (rssi or -100) > existing.rssi then existing.rssi = rssi end
        if name and name ~= "" then existing.name = name end
        if detail and detail ~= "" then existing.detail = detail end
    else
        is_new = true
        local rec = {
            kind = kind, conf = conf, mac = mac,
            name = (name and name ~= "") and name or detail,
            rssi = rssi or -99, detail = detail or "",
            hits = 1, last_ms = meow.millis()
        }
        catch_map[key] = rec
        table.insert(catches, 1, rec)
        if #catches > 60 then table.remove(catches) end
        log_csv(rec)
    end
    return is_new
end

-- Minimal ASTM F3411 Remote ID basic-ID / location decoder from hex
local function decode_remote_id(hex)
    if not hex or #hex < 12 then return "ASTM F3411" end
    local msg_type = tonumber(hex:sub(5, 6), 16) or 0
    local mtype = math.floor(msg_type / 16)
    if mtype == 0 then
        -- Basic ID: bytes 4..23 are ASCII serial
        local chars = {}
        for i = 9, math.min(#hex, 44), 2 do
            local b = tonumber(hex:sub(i, i + 1), 16) or 0
            if b >= 32 and b <= 126 then table.insert(chars, string.char(b)) end
        end
        local id = table.concat(chars)
        return (#id > 2) and ("ID:" .. id:sub(1, 14)) or "Drone BasicID"
    elseif mtype == 1 then
        return "Drone Location"
    end
    return "Drone Msg#" .. tostring(mtype)
end

local function run_sweep()
    sweep_num = sweep_num + 1
    local new_high = false

    -- 1. Active Wi-Fi Scan (OUI, SSID, Evil-Twin, Custom Patterns)
    local aps = meow.wifi_scan() or {}
    local ssid_enc = {}
    for _, ap in ipairs(aps) do
        local bssid = (ap.bssid or ""):upper()
        local ssid = ap.ssid or ""
        local sl = ssid:lower()
        local oui = bssid:sub(1, 8)
        local rssi = ap.rssi or -99

        if WIFI_OUI[oui] then
            local s = WIFI_OUI[oui]
            if record_catch(s[1], s[2], bssid, ssid, rssi, s[3]) and s[2] == "HIGH" then new_high = true end
        end

        if sl:match("^flock%-") or sl == "flock" then
            if record_catch("FLOCK", "HIGH", bssid, ssid, rssi, "Flock SSID") then new_high = true end
        elseif sl:match("^ab[234]%-") or sl:match("^axon%-") then
            if record_catch("AXON", "HIGH", bssid, ssid, rssi, "Axon Bodycam") then new_high = true end
        elseif sl:match("^pineapple_") or sl:find("pwned", 1, true) then
            if record_catch("HACKER", "HIGH", bssid, ssid, rssi, "Pentest AP") then new_high = true end
        elseif sl:match("^googlehome") then
            record_catch("LISTENER", "HIGH", bssid, ssid, rssi, "GoogleHome Setup")
        end

        for _, pat in ipairs(cfg.my_alerts) do
            if sl:find(pat, 1, true) then
                if record_catch("MY_ALERT", "HIGH", bssid, ssid, rssi, "Match:" .. pat) then new_high = true end
            end
        end

        -- Evil-Twin encryption mismatch check
        if ssid ~= "" then
            local prev = ssid_enc[sl]
            if prev and prev.bssid ~= bssid and prev.enc ~= ap.encrypted then
                if record_catch("EVILTWIN", "HIGH", bssid, ssid, rssi, "Enc Mismatch") then new_high = true end
            else
                ssid_enc[sl] = { bssid = bssid, enc = ap.encrypted }
            end
        end
    end

    -- 2. 802.11 Promiscuous Sniff (Deauth flood, Pwnagotchi, Wi-Fi Remote ID, Airwaves)
    if meow.wifi_sniff then
        local sn = meow.wifi_sniff(1050, 0) or {}
        last_mgmt = sn.mgmt_total or 0
        last_deauth = sn.deauth_count or 0
        if sn.ch_counts then
            for c = 1, 13 do ch_counts[c] = sn.ch_counts[c] or 0 end
        end
        if (sn.deauth_count or 0) >= 12 or (sn.bcast_deauth or 0) >= 6 then
            if record_catch("DEAUTH", "HIGH", sn.top_deauth_mac, "DEAUTH FLOOD", -50,
                string.format("%d frm (%d bc)", sn.deauth_count, sn.bcast_deauth or 0)) then
                new_high = true
            end
        end
        if sn.pwnagotchi then
            if record_catch("HACKER", "HIGH", "DE:AD:BE:EF:DE:AD", "Pwnagotchi", -60, "Beacon Match") then
                new_high = true
            end
        end
        if sn.remote_id then
            for _, rid in ipairs(sn.remote_id) do
                if record_catch("DRONE", "HIGH", rid.mac, "WiFi Drone", rid.rssi, decode_remote_id(rid.hex)) then
                    new_high = true
                end
            end
        end
    end

    -- 3. BLE Passive/Active Scan (Flock, Meta, Skimmer, Raven, Drone, Flipper, iBeacon)
    if meow.ble_scan then
        local devs, berr = meow.ble_scan(1100)
        if not devs then
            ble_status = berr or "BT OFF"
        else
            ble_status = string.format("%d BLE", #devs)
            for _, d in ipairs(devs) do
                local mac = (d.mac or ""):upper()
                local name = d.name or ""
                local nl = name:lower()
                local cid = d.company_id
                local mfg = d.mfg_hex or ""
                local rssi = d.rssi or -99

                -- Company ID matches
                if cid == 0x09C8 then
                    if record_catch("FLOCK", "HIGH", mac, name, rssi, "Flock CID") then new_high = true end
                elseif cid == 0x01AB or cid == 0x058E or cid == 0x03C2 then
                    if record_catch("META", "HIGH", mac, name, rssi, "Smart Glasses") then new_high = true end
                elseif cid == 0x05A7 then
                    record_catch("LISTENER", "HIGH", mac, name, rssi, "Sonos BLE")
                elseif cid == 0x004C and mfg:sub(1, 8) == "4C000215" then
                    record_catch("IBEACON", "LOW", mac, name, rssi, "Apple iBeacon")
                end

                -- Advertised Name matches
                if nl:find("flock", 1, true) or nl:find("penguin", 1, true) or nl:find("pigvision", 1, true) then
                    if record_catch("FLOCK", "HIGH", mac, name, rssi, "Flock BLE") then new_high = true end
                elseif nl:match("^hc%-0[356]") or nl:match("^rn42") or nl:match("^bt04%-a") then
                    if record_catch("SKIMMER", "HIGH", mac, name, rssi, "Card Skimmer") then new_high = true end
                elseif nl:find("flipper", 1, true) then
                    if record_catch("HACKER", "HIGH", mac, name, rssi, "Flipper Zero") then new_high = true end
                end

                -- 16-bit Service UUID matches
                if d.uuids then
                    for _, u in ipairs(d.uuids) do
                        local sig = BLE_UUID_SIG[u]
                        if sig then
                            local det = (u == "FFFA") and decode_remote_id(d.service_data_hex) or sig[3]
                            if record_catch(sig[1], sig[2], mac, name, rssi, det) and sig[2] == "HIGH" then
                                new_high = true
                            end
                        else
                            local unum = tonumber(u, 16)
                            if unum and unum >= 0x3100 and unum <= 0x3500 then
                                if record_catch("RAVEN", "HIGH", mac, name, rssi, "Raven Gunshot") then new_high = true end
                            end
                        end
                    end
                end
            end
        end
    end

    if new_high then
        meow.led(255, 0, 0)
        if cfg.audio_alerts then
            meow.tone(2600, 90); meow.delay(40); meow.tone(1900, 90)
        end
    elseif #catches > 0 then
        meow.led(180, 70, 0)
    else
        meow.led(0, 40, 0)
    end
    dirty = true
end

local function sorted_catches()
    local copy = {}
    for i, v in ipairs(catches) do copy[i] = v end
    if sort_mode == 2 then
        table.sort(copy, function(a, b) return (a.rssi or -99) > (b.rssi or -99) end)
    elseif sort_mode == 3 then
        table.sort(copy, function(a, b) return a.kind < b.kind end)
    else
        table.sort(copy, function(a, b) return (a.last_ms or 0) > (b.last_ms or 0) end)
    end
    return copy
end

local function draw_ui()
    if pocket_mode then return end
    meow.clear(COL_BG)

    local tabs = { "[LOG]", "[AIR]", "[OPS]" }
    local hcol = (#catches > 0) and COL_ORANGE or COL_LIME
    meow.rect(0, 0, 320, 24, COL_PANEL, true)
    meow.rect(0, 24, 320, 1, hcol, true)
    meow.text(6, 4, "SENTINEL RADAR #" .. tostring(sweep_num), COL_WHITE)
    meow.text(250, 4, tabs[view_mode], COL_CYAN)

    if view_mode == 1 then
        local list = sorted_catches()
        local s_lbl = ({ "TIME", "RSSI", "TYPE" })[sort_mode]
        meow.rect(6, 28, 308, 22, COL_PANEL, true)
        meow.text(10, 31, string.format("HITS:%d  BLE:%s  SORT:%s", #list, ble_status, s_lbl), COL_CYAN)

        meow.rect(6, 54, 308, 158, COL_PANEL, true)
        meow.rect(6, 54, 308, 158, COL_BORDER, false)
        if #list == 0 then
            meow.text(18, 100, "AIRWAVES CLEAN (MIN:" .. cfg.min_conf .. ")", COL_LIME)
            meow.text(18, 124, "Sniffing Wi-Fi + 802.11 + BLE...", COL_MUTED)
        else
            if sel_row > #list then sel_row = #list end
            local start_i = math.max(1, sel_row - 3)
            for row = 0, 3 do
                local idx = start_i + row
                local r = list[idx]
                if not r then break end
                local y = 58 + row * 38
                local sel = (idx == sel_row)
                if sel then meow.rect(8, y, 304, 36, 0x2965, true) end
                local ccol = (r.conf == "HIGH") and COL_RED or ((r.conf == "MED") and COL_ORANGE or COL_CYAN)
                meow.text(12, y + 2, string.format("[%s|%s] %s", r.kind:sub(1, 8), r.conf:sub(1, 1), (r.name or ""):sub(1, 15)), ccol)
                meow.text(12, y + 19, string.format("%s %ddBm x%d", r.mac, r.rssi, r.hits), COL_MUTED)
            end
        end
        meow.rect(0, 218, 320, 22, COL_PANEL, true)
        meow.text(6, 221, "[A]SORT [^v]SEL [<>]TAB [B]EX", COL_CYAN)

    elseif view_mode == 2 then
        -- Airwaves Channel Utilization Bar Graph (CH 1-13)
        meow.rect(6, 30, 308, 182, COL_PANEL, true)
        meow.rect(6, 30, 308, 182, COL_CYAN, false)
        meow.text(14, 36, string.format("2.4GHz MGMT:%d  DEAUTH:%d", last_mgmt, last_deauth),
            (last_deauth >= 6) and COL_RED or COL_LIME)
        local max_c = 10
        for c = 1, 13 do if ch_counts[c] > max_c then max_c = ch_counts[c] end end
        for c = 1, 13 do
            local x = 14 + (c - 1) * 22
            local bh = math.floor((ch_counts[c] / max_c) * 110)
            local bc = (ch_counts[c] > max_c * 0.7) and COL_ORANGE or COL_CYAN
            if bh > 0 then meow.rect(x, 184 - bh, 16, bh, bc, true) end
            meow.text(x + 2, 188, tostring(c), COL_MUTED)
        end
        meow.rect(0, 218, 320, 22, COL_PANEL, true)
        meow.text(6, 221, "[A]SWEEP  [<>]TAB  HOLD[B]EX", COL_CYAN)

    else
        -- Controls & Pocket Mode
        local opts = {
            "MIN CONFIDENCE: " .. cfg.min_conf,
            "HOTEL LISTENER: " .. (cfg.listener_mode and "ON" or "OFF"),
            "IBEACON DETECT: " .. (cfg.ibeacon_mode and "ON" or "OFF"),
            "AUDIO ALERTS:   " .. (cfg.audio_alerts and "ON" or "OFF"),
            "POCKET MODE (SCREEN OFF)",
            "IGNORE SELECTED LOG MAC"
        }
        meow.rect(6, 30, 308, 182, COL_PANEL, true)
        meow.rect(6, 30, 308, 182, COL_BORDER, false)
        for i, label in ipairs(opts) do
            local y = 38 + (i - 1) * 28
            local sel = (i == ctrl_sel)
            if sel then meow.rect(10, y - 2, 300, 24, 0x2965, true) end
            meow.text(16, y + 2, (sel and "> " or "  ") .. label, sel and COL_LIME or COL_WHITE)
        end
        meow.rect(0, 218, 320, 22, COL_PANEL, true)
        meow.text(6, 221, "[A]TOGGLE [^v]SEL [<>]TAB", COL_CYAN)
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

    -- Wake from Pocket Mode on any button press
    if pocket_mode then
        if meow.btn("A") or meow.btn("UP") or meow.btn("DOWN") or meow.btn("LEFT") or meow.btn("RIGHT") then
            pocket_mode = false
            if meow.backlight then meow.backlight(nil) end
            meow.tone(1600, 30)
            last_btn_ms = now
            dirty = true
        end
    elseif now - last_btn_ms > 200 then
        if meow.btn("RIGHT") then
            view_mode = (view_mode % 3) + 1; last_btn_ms = now; dirty = true
        elseif meow.btn("LEFT") then
            view_mode = (view_mode == 1) and 3 or (view_mode - 1); last_btn_ms = now; dirty = true
        elseif meow.btn("DOWN") then
            if view_mode == 1 then sel_row = math.min(#catches, sel_row + 1)
            elseif view_mode == 3 then ctrl_sel = (ctrl_sel % 6) + 1 end
            last_btn_ms = now; dirty = true
        elseif meow.btn("UP") then
            if view_mode == 1 then sel_row = math.max(1, sel_row - 1)
            elseif view_mode == 3 then ctrl_sel = (ctrl_sel == 1) and 6 or (ctrl_sel - 1) end
            last_btn_ms = now; dirty = true
        elseif meow.btn("A") then
            last_btn_ms = now
            if view_mode == 1 then
                sort_mode = (sort_mode % 3) + 1; dirty = true
            elseif view_mode == 2 then
                last_sweep_ms = now; run_sweep()
            elseif view_mode == 3 then
                if ctrl_sel == 1 then
                    cfg.min_conf = (cfg.min_conf == "HIGH") and "MED" or ((cfg.min_conf == "MED") and "LOW" or "HIGH")
                elseif ctrl_sel == 2 then cfg.listener_mode = not cfg.listener_mode
                elseif ctrl_sel == 3 then cfg.ibeacon_mode = not cfg.ibeacon_mode
                elseif ctrl_sel == 4 then cfg.audio_alerts = not cfg.audio_alerts
                elseif ctrl_sel == 5 then
                    pocket_mode = true
                    if meow.backlight then meow.backlight(0) end
                elseif ctrl_sel == 6 and #catches > 0 then
                    local list = sorted_catches()
                    local target = list[sel_row]
                    if target then
                        ignored[target.mac] = true
                        meow.append_file("/config/ignore.cfg", target.mac .. "\n")
                        meow.tone(1200, 50)
                    end
                end
                dirty = true
            end
        end
    end

    if now - last_sweep_ms >= 5500 then
        last_sweep_ms = now
        run_sweep()
    end

    if dirty then draw_ui() end
    meow.delay(30)
    return true
end
