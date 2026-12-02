-- ========================================================
--  MEOWKIT S3 // SURVEILLANCE RADAR & THREAT SENTINEL v2
--  External OUI DB (/config/ouis.cfg) + Full ASTM F3411
--  Drone Lat/Lon Decoder + Fox Hunt Handoff + ESP-NOW Relay
--  Author: DarkCyfr Tactical Suite
--  Config: /config/sentinel.cfg, /config/ouis.cfg, /config/ignore.cfg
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
    relay_espnow = false,
    log_file = "/logs/sentinel.csv",
    my_alerts = {},
    squad_call = "DARKCYFR",
    squad_ch = 1,
    squad_key = "MEOWNET1"
}

local ignored = {}
local WIFI_OUI = {}
local oui_count = 0

local function trim(s) return s and s:match("^%s*(.-)%s*$") or "" end

local function key_tag(k)
    local h = 5381
    for i = 1, #k do h = ((h * 33) + k:byte(i)) % 65536 end
    return string.format("%04X", h)
end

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
                    elseif k == "RELAY_ESPNOW" then cfg.relay_espnow = (v:lower() == "true" or v == "1")
                    elseif k == "LOG_FILE" then cfg.log_file = v
                    elseif k == "MY_ALERT" and v ~= "" then table.insert(cfg.my_alerts, v:lower()) end
                end
            end
        end
    end

    local sq = meow.read_file("/config/squad.cfg") or meow.read_file("/config/squad.cfg.example")
    if sq then
        for line in sq:gmatch("[^\r\n]+") do
            line = trim(line)
            local k, v = line:match("^([%w_]+)%s*=%s*(.*)$")
            if k and v and not line:match("^[#;]") then
                k = k:upper(); v = trim(v)
                if k == "CALLSIGN" and v ~= "" then cfg.squad_call = v:sub(1, 10)
                elseif k == "CHANNEL" then cfg.squad_ch = math.max(1, math.min(13, tonumber(v) or 1))
                elseif k == "SQUAD_KEY" and v ~= "" then cfg.squad_key = v:sub(1, 12) end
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

    -- Load external OUI signature DB (/config/ouis.cfg or .example)
    local odb = meow.read_file("/config/ouis.cfg") or meow.read_file("/config/ouis.cfg.example")
    if odb then
        for line in odb:gmatch("[^\r\n]+") do
            line = trim(line)
            if line ~= "" and not line:match("^[#;]") then
                local pfx, kind, conf, label = line:match("^([^,]+),([^,]+),([^,]+),(.+)$")
                if pfx and kind and conf and label then
                    pfx = trim(pfx):upper(); kind = trim(kind):upper(); conf = trim(conf):upper()
                    if kind ~= "VENDOR" and conf ~= "INFO" then
                        WIFI_OUI[pfx] = { kind, conf, trim(label) }
                        oui_count = oui_count + 1
                    end
                end
            end
        end
    end
    -- Fallback core entries if ouis.cfg missing
    if oui_count == 0 then
        WIFI_OUI["58:8E:81"] = { "FLOCK",  "HIGH", "Flock Safety" }
        WIFI_OUI["00:25:DF"] = { "AXON",   "HIGH", "Axon Enterprise" }
        WIFI_OUI["00:06:66"] = { "SKIMMER","HIGH", "RovingNet RN42" }
        WIFI_OUI["34:3E:A4"] = { "RING",   "HIGH", "Ring LLC" }
        oui_count = 4
    end
end

load_configs()
local SQUAD_TAG = key_tag(cfg.squad_key)

local BLE_UUID_SIG = {
    ["FD5F"] = { "META",     "HIGH", "Meta/Ray-Ban" },
    ["FFFA"] = { "DRONE",    "HIGH", "RemoteID Drone" },
    ["1101"] = { "SKIMMER",  "MED",  "BT SPP Skimmer" },
    ["3081"] = { "HACKER",   "HIGH", "Flipper Zero" },
    ["3082"] = { "HACKER",   "HIGH", "Flipper Zero" },
    ["3083"] = { "HACKER",   "HIGH", "Flipper Zero" },
    ["FE07"] = { "LISTENER", "HIGH", "Sonos BLE" }
}

local catches = {}
local catch_map = {}
local ch_counts = {}
for i = 1, 13 do ch_counts[i] = 0 end
local last_deauth = 0
local last_mgmt = 0
local ble_status = "OK"
local sweep_num = 0
local view_mode = 1
local sort_mode = 1
local sel_row = 1
local ctrl_sel = 1
local pocket_mode = false
local csv_ready = false
local toast_msg = nil
local toast_until = 0
local last_sweep_ms = -99999
local last_btn_ms = 0
local b_held_start = 0
local dirty = true

local function relay_alert_espnow(rec)
    if not cfg.relay_espnow or not meow.espnow_init then return end
    if meow.espnow_init(cfg.squad_ch) then
        local msg = string.format("SQ|%s|%s|ALERT|%s %s (%ddBm)",
            SQUAD_TAG, cfg.squad_call, rec.kind, (rec.name or rec.mac):sub(1, 16), rec.rssi or -99)
        meow.espnow_send(msg)
        meow.delay(25)
        meow.espnow_stop()
    end
end

local function log_csv(rec)
    if not meow.append_file then return end
    if not csv_ready then
        if not meow.read_file(cfg.log_file) then
            meow.write_file(cfg.log_file, "uptime_ms,type,conf,radio,mac,name,rssi,detail\n")
        end
        csv_ready = true
    end
    local row = string.format("%d,%s,%s,%s,%s,%s,%d,%s\n",
        meow.millis(), rec.kind, rec.conf, rec.radio or "WIFI", rec.mac,
        (rec.name or ""):gsub(",", "_"), rec.rssi or -100, (rec.detail or ""):gsub(",", "_"))
    meow.append_file(cfg.log_file, row)
end

local function record_catch(kind, conf, mac, name, rssi, detail, radio, ch)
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
        if ch and ch > 0 then existing.ch = ch end
    else
        is_new = true
        local rec = {
            kind = kind, conf = conf, mac = mac,
            radio = radio or "WIFI", ch = ch or 0,
            name = (name and name ~= "") and name or detail,
            rssi = rssi or -99, detail = detail or "",
            hits = 1, last_ms = meow.millis()
        }
        catch_map[key] = rec
        table.insert(catches, 1, rec)
        if #catches > 60 then table.remove(catches) end
        log_csv(rec)
        if conf == "HIGH" then relay_alert_espnow(rec) end
    end
    return is_new
end

-- Helper: read little-endian signed 32-bit int and unsigned 16-bit int from hex string
local function hex_u8(hex, byte_idx)
    local p = byte_idx * 2 + 1
    if p + 1 > #hex then return 0 end
    return tonumber(hex:sub(p, p + 1), 16) or 0
end

local function hex_i32_le(hex, byte_idx)
    local v = hex_u8(hex, byte_idx)
            + hex_u8(hex, byte_idx + 1) * 256
            + hex_u8(hex, byte_idx + 2) * 65536
            + hex_u8(hex, byte_idx + 3) * 16777216
    if v >= 2147483648 then v = v - 4294967296 end
    return v
end

local function hex_u16_le(hex, byte_idx)
    return hex_u8(hex, byte_idx) + hex_u8(hex, byte_idx + 1) * 256
end

-- Full ASTM F3411 Open Drone ID decoder (Msg 0 Basic ID, Msg 1 Location/Alt/Spd, Msg 4 Operator Loc)
local function decode_remote_id(hex, is_ble)
    if not hex or #hex < 16 then return "ASTM F3411" end
    -- BLE 0x16 0xFFFA: [0..1]=FAFF [2]=0x0D [3]=counter [4..]=25B msg
    -- Wi-Fi Beacon IE: [0]=counter [1..]=25B msg
    local base = is_ble and 4 or 1
    if (base + 1) * 2 > #hex then return "ASTM F3411" end
    local mtype = math.floor(hex_u8(hex, base) / 16)

    if mtype == 0 then
        local chars = {}
        for b = base + 2, base + 21 do
            local c = hex_u8(hex, b)
            if c >= 32 and c <= 126 then table.insert(chars, string.char(c)) end
        end
        local id = table.concat(chars)
        return (#id > 2) and ("ID:" .. id:sub(1, 14)) or "Drone BasicID"
    elseif mtype == 1 and (base + 15) * 2 <= #hex then
        local lat = hex_i32_le(hex, base + 5) * 1e-7
        local lon = hex_i32_le(hex, base + 9) * 1e-7
        local alt = (hex_u16_le(hex, base + 13) * 0.5) - 1000.0
        local spd = hex_u8(hex, base + 3) * 0.25
        return string.format("%.4f,%.4f %.0fm %.0fm/s", lat, lon, alt, spd)
    elseif mtype == 4 and (base + 10) * 2 <= #hex then
        local olat = hex_i32_le(hex, base + 2) * 1e-7
        local olon = hex_i32_le(hex, base + 6) * 1e-7
        return string.format("OP:%.4f,%.4f", olat, olon)
    end
    return "Drone Msg#" .. tostring(mtype)
end

local function run_sweep()
    sweep_num = sweep_num + 1
    local new_high = false

    -- 1. Active Wi-Fi Scan
    local aps = meow.wifi_scan() or {}
    local ssid_enc = {}
    for _, ap in ipairs(aps) do
        local bssid = (ap.bssid or ""):upper()
        local ssid = ap.ssid or ""
        local sl = ssid:lower()
        local oui = bssid:sub(1, 8)
        local rssi = ap.rssi or -99
        local ch = ap.channel or 0

        if WIFI_OUI[oui] then
            local s = WIFI_OUI[oui]
            if record_catch(s[1], s[2], bssid, ssid, rssi, s[3], "WIFI", ch) and s[2] == "HIGH" then
                new_high = true
            end
        end

        if sl:match("^flock%-") or sl == "flock" then
            if record_catch("FLOCK", "HIGH", bssid, ssid, rssi, "Flock SSID", "WIFI", ch) then new_high = true end
        elseif sl:match("^ab[234]%-") or sl:match("^axon%-") then
            if record_catch("AXON", "HIGH", bssid, ssid, rssi, "Axon Bodycam", "WIFI", ch) then new_high = true end
        elseif sl:match("^dji%-") or sl:match("^tello%-") or sl:match("^anafi%-") or sl:find("skydio", 1, true) then
            if record_catch("DRONE", "HIGH", bssid, ssid, rssi, "Drone Wi-Fi", "WIFI", ch) then new_high = true end
        elseif sl:match("^pineapple_") or sl:find("pwned", 1, true) or sl:find("marauder", 1, true)
               or sl:find("evilportal", 1, true) or sl:find("deauth", 1, true) then
            if record_catch("HACKER", "HIGH", bssid, ssid, rssi, "Pentest AP", "WIFI", ch) then new_high = true end
        elseif sl:match("^googlehome") then
            record_catch("LISTENER", "HIGH", bssid, ssid, rssi, "GoogleHome Setup", "WIFI", ch)
        end

        for _, pat in ipairs(cfg.my_alerts) do
            if sl:find(pat, 1, true) then
                if record_catch("MY_ALERT", "HIGH", bssid, ssid, rssi, "Match:" .. pat, "WIFI", ch) then new_high = true end
            end
        end

        if ssid ~= "" then
            local prev = ssid_enc[sl]
            if prev and prev.bssid ~= bssid and prev.enc ~= ap.encrypted then
                if record_catch("EVILTWIN", "HIGH", bssid, ssid, rssi, "Enc Mismatch", "WIFI", ch) then new_high = true end
            else
                ssid_enc[sl] = { bssid = bssid, enc = ap.encrypted }
            end
        end
    end

    -- 2. 802.11 Promiscuous Sniff
    if meow.wifi_sniff then
        local sn = meow.wifi_sniff(1050, 0) or {}
        last_mgmt = sn.mgmt_total or 0
        last_deauth = sn.deauth_count or 0
        if sn.ch_counts then
            for c = 1, 13 do ch_counts[c] = sn.ch_counts[c] or 0 end
        end
        if (sn.deauth_count or 0) >= 12 or (sn.bcast_deauth or 0) >= 6 then
            if record_catch("DEAUTH", "HIGH", sn.top_deauth_mac, "DEAUTH FLOOD", -50,
                string.format("%d frm (%d bc)", sn.deauth_count, sn.bcast_deauth or 0), "WIFI", 0) then
                new_high = true
            end
        end
        if sn.pwnagotchi then
            if record_catch("HACKER", "HIGH", "DE:AD:BE:EF:DE:AD", "Pwnagotchi", -60, "Beacon Match", "WIFI", 0) then
                new_high = true
            end
        end
        if sn.remote_id then
            for _, rid in ipairs(sn.remote_id) do
                if record_catch("DRONE", "HIGH", rid.mac, "WiFi Drone", rid.rssi,
                    decode_remote_id(rid.hex, false), "WIFI", 0) then
                    new_high = true
                end
            end
        end
    end

    -- 3. BLE Passive/Active Scan
    if meow.ble_scan then
        local devs, berr = meow.ble_scan(1100)
        if not devs then
            ble_status = berr or "BT OFF"
        else
            ble_status = string.format("%d BLE", #devs)
            for _, d in ipairs(devs) do
                local mac = (d.mac or ""):upper()
                local oui = mac:sub(1, 8)
                local name = d.name or ""
                local nl = name:lower()
                local cid = d.company_id
                local mfg = d.mfg_hex or ""
                local rssi = d.rssi or -99

                -- BLE OUI match (catches BT card skimmers like RN42 / HC-05)
                if WIFI_OUI[oui] then
                    local s = WIFI_OUI[oui]
                    if record_catch(s[1], s[2], mac, name, rssi, s[3], "BLE", 0) and s[2] == "HIGH" then
                        new_high = true
                    end
                end

                -- Company ID matches
                if cid == 0x09C8 then
                    if record_catch("FLOCK", "HIGH", mac, name, rssi, "Flock CID", "BLE", 0) then new_high = true end
                elseif cid == 0x01AB or cid == 0x058E or cid == 0x03C2 then
                    if record_catch("META", "HIGH", mac, name, rssi, "Smart Glasses", "BLE", 0) then new_high = true end
                elseif cid == 0x05A7 then
                    record_catch("LISTENER", "HIGH", mac, name, rssi, "Sonos BLE", "BLE", 0)
                elseif cid == 0x004C then
                    if mfg:sub(1, 8) == "4C000215" then
                        record_catch("IBEACON", "LOW", mac, name, rssi, "Apple iBeacon", "BLE", 0)
                    elseif mfg:sub(5, 6) == "0E" or mfg:sub(5, 6) == "0F" then
                        record_catch("LISTENER", "HIGH", mac, name, rssi, "HomePod Siri", "BLE", 0)
                    end
                end

                -- Advertised Name matches (including Flock bare 10-digit battery serial)
                if nl:find("flock", 1, true) or nl:find("penguin", 1, true) or nl:find("pigvision", 1, true)
                   or name:match("^%d%d%d%d%d%d%d%d%d%d$") then
                    if record_catch("FLOCK", "HIGH", mac, name, rssi, "Flock BLE", "BLE", 0) then new_high = true end
                elseif nl:match("^hc%-0[356]") or nl:match("^rn42") or nl:match("^bt04%-a") then
                    if record_catch("SKIMMER", "HIGH", mac, name, rssi, "Card Skimmer", "BLE", 0) then new_high = true end
                elseif nl:find("flipper", 1, true) then
                    if record_catch("HACKER", "HIGH", mac, name, rssi, "Flipper Zero", "BLE", 0) then new_high = true end
                end

                -- 16-bit Service UUID matches
                if d.uuids then
                    for _, u in ipairs(d.uuids) do
                        local sig = BLE_UUID_SIG[u]
                        if sig then
                            local det = (u == "FFFA") and decode_remote_id(d.service_data_hex, true) or sig[3]
                            if record_catch(sig[1], sig[2], mac, name, rssi, det, "BLE", 0) and sig[2] == "HIGH" then
                                new_high = true
                            end
                        else
                            local unum = tonumber(u, 16)
                            if unum and unum >= 0x3100 and unum <= 0x3500 then
                                if record_catch("RAVEN", "HIGH", mac, name, rssi, "Raven Gunshot", "BLE", 0) then new_high = true end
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
    meow.text(6, 4, "SENTINEL #" .. tostring(sweep_num) .. " (" .. tostring(oui_count) .. " OUI)", COL_WHITE)
    meow.text(250, 4, tabs[view_mode], COL_CYAN)

    if view_mode == 1 then
        local list = sorted_catches()
        local s_lbl = ({ "TIME", "RSSI", "TYPE" })[sort_mode]
        meow.rect(6, 28, 308, 22, COL_PANEL, true)
        meow.text(10, 31, string.format("HITS:%d  BLE:%s  SORT:%s", #list, ble_status, s_lbl), COL_CYAN)

        meow.rect(6, 54, 308, 158, COL_PANEL, true)
        meow.rect(6, 54, 308, 158, COL_BORDER, false)
        if #list == 0 then
            meow.text(18, 96, "AIRWAVES CLEAN (MIN:" .. cfg.min_conf .. ")", COL_LIME)
            meow.text(18, 120, "Loaded " .. tostring(oui_count) .. " OUI signatures.", COL_MUTED)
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
                local sub = (r.kind == "DRONE" and r.detail ~= "") and r.detail:sub(1, 28)
                            or string.format("%s %ddBm x%d", r.mac, r.rssi, r.hits)
                meow.text(12, y + 19, sub, COL_MUTED)
            end
        end
        meow.rect(0, 218, 320, 22, COL_PANEL, true)
        meow.text(6, 221, "[A]SORT [^v]SEL [<>]TAB [B]EX", COL_CYAN)

    elseif view_mode == 2 then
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
        local opts = {
            "MIN CONFIDENCE: " .. cfg.min_conf,
            "HOTEL LISTENER: " .. (cfg.listener_mode and "ON" or "OFF"),
            "IBEACON DETECT: " .. (cfg.ibeacon_mode and "ON" or "OFF"),
            "ESP-NOW RELAY:  " .. (cfg.relay_espnow and "ON" or "OFF"),
            "POCKET MODE (SCREEN OFF)",
            "SEND SELECTED TO FOX HUNT",
            "IGNORE SELECTED LOG MAC"
        }
        meow.rect(6, 30, 308, 182, COL_PANEL, true)
        meow.rect(6, 30, 308, 182, COL_BORDER, false)
        for i, label in ipairs(opts) do
            local y = 34 + (i - 1) * 24
            local sel = (i == ctrl_sel)
            if sel then meow.rect(10, y - 1, 300, 22, 0x2965, true) end
            meow.text(16, y + 1, (sel and "> " or "  ") .. label, sel and COL_LIME or COL_WHITE)
        end
        meow.rect(0, 218, 320, 22, COL_PANEL, true)
        meow.text(6, 221, "[A]EXEC  [^v]SEL  [<>]TAB", COL_CYAN)
    end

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
        if meow.btn("A") or meow.btn("UP") or meow.btn("DOWN") or meow.btn("LEFT") or meow.btn("RIGHT") then
            pocket_mode = false
            if meow.backlight then meow.backlight(nil) end
            meow.tone(1600, 30)
            last_btn_ms = now; dirty = true
        end
    elseif now - last_btn_ms > 200 then
        if meow.btn("RIGHT") then
            view_mode = (view_mode % 3) + 1; last_btn_ms = now; dirty = true
        elseif meow.btn("LEFT") then
            view_mode = (view_mode == 1) and 3 or (view_mode - 1); last_btn_ms = now; dirty = true
        elseif meow.btn("DOWN") then
            if view_mode == 1 then sel_row = math.min(#catches, sel_row + 1)
            elseif view_mode == 3 then ctrl_sel = (ctrl_sel % 7) + 1 end
            last_btn_ms = now; dirty = true
        elseif meow.btn("UP") then
            if view_mode == 1 then sel_row = math.max(1, sel_row - 1)
            elseif view_mode == 3 then ctrl_sel = (ctrl_sel == 1) and 7 or (ctrl_sel - 1) end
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
                elseif ctrl_sel == 4 then cfg.relay_espnow = not cfg.relay_espnow
                elseif ctrl_sel == 5 then
                    pocket_mode = true
                    if meow.backlight then meow.backlight(0) end
                elseif ctrl_sel == 6 and #catches > 0 then
                    local t = sorted_catches()[sel_row]
                    if t then
                        local line = string.format("%s,%s,%s,%d\n",
                            t.radio or "WIFI", t.mac, (t.name or t.kind):gsub(",", "_"), t.ch or 1)
                        meow.write_file("/config/hunt_target.cfg", line)
                        toast_msg = "SENT TO FOX_HUNT!"
                        toast_until = now + 1500
                        meow.tone(2200, 60)
                    end
                elseif ctrl_sel == 7 and #catches > 0 then
                    local t = sorted_catches()[sel_row]
                    if t then
                        ignored[t.mac] = true
                        meow.append_file("/config/ignore.cfg", t.mac .. "\n")
                        toast_msg = "MAC IGNORED!"
                        toast_until = now + 1200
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
