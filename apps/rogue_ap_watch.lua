-- ========================================================
--  MEOWKIT S3 // ROGUE AP & EVIL-TWIN WATCHDOG
--  Hardware: ESP32-S3 2.4GHz Radio + WS2812B + Speaker + SD
--  Author: DarkCyfr Tactical Suite
--  Config: /config/rogue_ap.cfg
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
    interval_ms = 6000,
    alert_open = true,
    spike_dbm = -38,
    log_file = "/logs/rogue_ap.csv"
}

-- trusted[ssid_lower] = { [bssid_upper] = true, ... }
local trusted = {}
local trusted_count = 0

local function add_trusted(ssid, bssid)
    if not ssid or ssid == "" or not bssid then return end
    local k = ssid:lower()
    local b = bssid:upper()
    if not trusted[k] then trusted[k] = {} end
    if not trusted[k][b] then
        trusted[k][b] = true
        trusted_count = trusted_count + 1
    end
end

local function load_config()
    local content = meow.read_file("/config/rogue_ap.cfg") or
                    meow.read_file("/config/rogue_ap.cfg.example")
    if not content then return end
    for line in content:gmatch("[^\r\n]+") do
        line = line:match("^%s*(.-)%s*$")
        if line ~= "" and not line:match("^[#;]") then
            local k, v = line:match("^([%w_]+)%s*=%s*(.*)$")
            if k and v then
                k = k:upper()
                if k == "SCAN_INTERVAL_MS" then cfg.interval_ms = math.max(3000, tonumber(v) or 6000)
                elseif k == "ALERT_OPEN_AP" then cfg.alert_open = (v:lower() == "true" or v == "1")
                elseif k == "RSSI_SPIKE_DBM" then cfg.spike_dbm = tonumber(v) or -38
                elseif k == "LOG_FILE" then cfg.log_file = v
                elseif k == "TRUSTED" then
                    local ssid, bssid = v:match("^([^,]+),(.+)$")
                    if ssid and bssid then add_trusted(ssid:match("^%s*(.-)%s*$"), bssid:match("^%s*(.-)%s*$")) end
                end
            end
        end
    end
end

load_config()

local last_scan = {}
local alerts = {}
local total_scans = 0
local last_scan_ms = -99999
local scroll_idx = 0
local last_btn_ms = 0
local b_held_start = 0
local dirty = true
local log_inited = false

local function log_alert(kind, ssid, bssid, ch, rssi)
    if not meow.append_file then return end
    if not log_inited then
        if not meow.read_file(cfg.log_file) then
            meow.write_file(cfg.log_file, "uptime_ms,alert_type,ssid,bssid,channel,rssi\n")
        end
        log_inited = true
    end
    local line = string.format("%d,%s,%s,%s,%d,%d\n",
        meow.millis(), kind, ssid:gsub(",", "_"), bssid, ch or 0, rssi or 0)
    meow.append_file(cfg.log_file, line)
end

local function learn_baseline()
    local added = 0
    for _, ap in ipairs(last_scan) do
        if ap.ssid and ap.ssid ~= "" and ap.bssid then
            local k, b = ap.ssid:lower(), ap.bssid:upper()
            if not (trusted[k] and trusted[k][b]) then
                add_trusted(ap.ssid, ap.bssid)
                added = added + 1
            end
        end
    end
    -- Persist learned entries into /config/rogue_ap.cfg
    local out = {
        "# Auto-updated Rogue AP Watchdog Baseline",
        "SCAN_INTERVAL_MS=" .. tostring(cfg.interval_ms),
        "ALERT_OPEN_AP=" .. tostring(cfg.alert_open),
        "RSSI_SPIKE_DBM=" .. tostring(cfg.spike_dbm),
        "LOG_FILE=" .. cfg.log_file
    }
    for ssid_k, bmap in pairs(trusted) do
        for bssid, _ in pairs(bmap) do
            table.insert(out, "TRUSTED=" .. ssid_k .. "," .. bssid)
        end
    end
    meow.write_file("/config/rogue_ap.cfg", table.concat(out, "\n") .. "\n")
    meow.tone(2400, 80)
    meow.led(0, 180, 80)
    meow.delay(140)
    meow.led(0, 0, 0)
    return added
end

local function run_sweep()
    meow.led(0, 40, 120)
    local nets = meow.wifi_scan() or {}
    last_scan = nets
    total_scans = total_scans + 1
    alerts = {}

    -- Track duplicate SSIDs across distinct BSSIDs in same sweep
    local ssid_seen = {}
    for _, ap in ipairs(nets) do
        local ssid = ap.ssid or ""
        local bssid = (ap.bssid or ""):upper()
        local rssi = ap.rssi or -100
        local ch = ap.channel or 0

        if ssid ~= "" then
            local k = ssid:lower()
            if trusted[k] and not trusted[k][bssid] then
                table.insert(alerts, {
                    sev = "CRIT", tag = "EVIL TWIN", ssid = ssid, bssid = bssid, ch = ch, rssi = rssi
                })
                log_alert("EVIL_TWIN", ssid, bssid, ch, rssi)
            end
            if cfg.alert_open and not ap.encrypted then
                table.insert(alerts, {
                    sev = "WARN", tag = "OPEN AP", ssid = ssid, bssid = bssid, ch = ch, rssi = rssi
                })
                log_alert("OPEN_AP", ssid, bssid, ch, rssi)
            end
            if rssi >= cfg.spike_dbm and not (trusted[k] and trusted[k][bssid]) then
                table.insert(alerts, {
                    sev = "WARN", tag = "HOT RSSI", ssid = ssid, bssid = bssid, ch = ch, rssi = rssi
                })
                log_alert("HOT_RSSI", ssid, bssid, ch, rssi)
            end
            ssid_seen[k] = (ssid_seen[k] or 0) + 1
        elseif ap.hidden then
            table.insert(alerts, {
                sev = "INFO", tag = "HIDDEN", ssid = "<CLOAKED>", bssid = bssid, ch = ch, rssi = rssi
            })
        end
    end

    local has_crit = false
    for _, a in ipairs(alerts) do
        if a.sev == "CRIT" then has_crit = true; break end
    end

    if has_crit then
        meow.led(255, 0, 0)
        meow.tone(2800, 120)
        meow.delay(60)
        meow.tone(2000, 120)
    elseif #alerts > 0 then
        meow.led(200, 90, 0)
    else
        meow.led(0, 60, 0)
    end
    scroll_idx = 0
    dirty = true
end

local function draw_ui()
    meow.clear(COL_BG)

    local has_crit = false
    for _, a in ipairs(alerts) do if a.sev == "CRIT" then has_crit = true; break end end
    local hcol = has_crit and COL_RED or (#alerts > 0 and COL_ORANGE or COL_LIME)

    meow.rect(0, 0, 320, 24, COL_PANEL, true)
    meow.rect(0, 24, 320, 1, hcol, true)
    meow.text(8, 4, "ROGUE AP WATCHDOG", COL_WHITE)
    meow.text(226, 4, has_crit and "[ALERT!]" or (#alerts > 0 and "[WARN]" or "[CLEAN]"), hcol)

    -- Summary bar
    meow.rect(6, 30, 308, 24, COL_PANEL, true)
    meow.rect(6, 30, 308, 24, COL_BORDER, false)
    meow.text(12, 34, string.format("APs:%d  TRUST:%d  ALERTS:%d  #%d",
        #last_scan, trusted_count, #alerts, total_scans), COL_CYAN)

    -- Alert Feed
    meow.rect(6, 58, 308, 154, COL_PANEL, true)
    meow.rect(6, 58, 308, 154, hcol, false)

    if #alerts == 0 then
        meow.text(18, 92, "NO ANOMALIES DETECTED", COL_LIME)
        if trusted_count == 0 then
            meow.text(18, 118, "Press [A] to snapshot current", COL_ORANGE)
            meow.text(18, 136, "APs as your trusted baseline.", COL_ORANGE)
        else
            meow.text(18, 118, "Monitoring " .. tostring(trusted_count) .. " trusted BSSIDs", COL_MUTED)
            meow.text(18, 136, "for Evil-Twin clones & spikes.", COL_MUTED)
        end
    else
        local max_rows = 4
        for r = 1, max_rows do
            local a = alerts[scroll_idx + r]
            if not a then break end
            local y = 64 + (r - 1) * 36
            local col = (a.sev == "CRIT") and COL_RED or ((a.sev == "WARN") and COL_ORANGE or COL_CYAN)
            meow.text(12, y, string.format("[%s] %s", a.tag, a.ssid:sub(1, 18)), col)
            meow.text(12, y + 16, string.format("  %s CH%d %ddBm", a.bssid, a.ch, a.rssi), COL_MUTED)
        end
    end

    -- Footer
    meow.rect(0, 218, 320, 22, COL_PANEL, true)
    meow.text(8, 221, "[A]LEARN  [>]SCAN  [B]EXIT", COL_CYAN)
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

    if now - last_scan_ms >= cfg.interval_ms then
        last_scan_ms = now
        run_sweep()
    end

    if now - last_btn_ms > 200 then
        if meow.btn("A") then
            last_btn_ms = now
            learn_baseline()
            run_sweep()
        elseif meow.btn("RIGHT") then
            last_btn_ms = now
            last_scan_ms = now
            run_sweep()
        elseif meow.btn("DOWN") and scroll_idx + 4 < #alerts then
            last_btn_ms = now; scroll_idx = scroll_idx + 1; dirty = true
        elseif meow.btn("UP") and scroll_idx > 0 then
            last_btn_ms = now; scroll_idx = scroll_idx - 1; dirty = true
        end
    end

    if dirty then draw_ui() end
    meow.delay(30)
    return true
end
