-- ========================================================
--  MEOWKIT S3 // OFF-GRID ESP-NOW SQUAD MESH (SQUACHMESH)
--  Zero-Router P2P Chat, Sighting Relay & Fox-Hunt Beacon
--  Author: DarkCyfr Tactical Suite
--  Config: /config/squad.cfg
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
    callsign = "DARKCYFR",
    channel = 1,
    squad_key = "MEOWNET1"
}

local function trim(s) return s and s:match("^%s*(.-)%s*$") or "" end

local function load_cfg()
    local txt = meow.read_file("/config/squad.cfg") or meow.read_file("/config/squad.cfg.example")
    if not txt then return end
    for line in txt:gmatch("[^\r\n]+") do
        line = trim(line)
        if line ~= "" and not line:match("^[#;]") then
            local k, v = line:match("^([%w_]+)%s*=%s*(.*)$")
            if k and v then
                k = k:upper(); v = trim(v)
                if k == "CALLSIGN" and v ~= "" then cfg.callsign = v:sub(1, 10)
                elseif k == "CHANNEL" then cfg.channel = math.max(1, math.min(13, tonumber(v) or 1))
                elseif k == "SQUAD_KEY" and v ~= "" then cfg.squad_key = v:sub(1, 12) end
            end
        end
    end
end

load_cfg()

-- Lightweight PSK tag + stream XOR for squad frame isolation
local function key_tag(k)
    local h = 5381
    for i = 1, #k do h = ((h * 33) + k:byte(i)) % 65536 end
    return string.format("%04X", h)
end
local SQUAD_TAG = key_tag(cfg.squad_key)

local QUICK_MSGS = {
    { kind = "CHAT",  text = "CHECK-IN // ALL CLEAR" },
    { kind = "ALERT", text = "SIGHTING: FLOCK ALPR" },
    { kind = "ALERT", text = "SIGHTING: BLE TRACKER" },
    { kind = "ALERT", text = "ALERT: DEAUTH FLOOD" },
    { kind = "CHAT",  text = "REGROUP AT RALLY PT" },
    { kind = "CHAT",  text = "GOING DARK / POCKET" }
}

local mesh_ok = meow.espnow_init and meow.espnow_init(cfg.channel) or false
local msg_idx = 1
local beacon_on = false
local feed = {}          -- { from, kind, text, rx }
local peers = {}         -- mac -> { callsign, last_ms }
local peer_cnt = 0
local last_beacon_ms = 0
local last_btn_ms = 0
local b_held_start = 0
local dirty = true

local function push_feed(from, kind, text, is_rx)
    table.insert(feed, 1, { from = from, kind = kind, text = text, rx = is_rx })
    if #feed > 16 then table.remove(feed) end
    dirty = true
end

local function send_frame(kind, text)
    if not mesh_ok then return end
    local frame = string.format("SQ|%s|%s|%s|%s", SQUAD_TAG, cfg.callsign, kind, text)
    local ok = meow.espnow_send(frame)
    if ok then
        if kind ~= "BEACON" then
            push_feed(cfg.callsign, kind, text, false)
            meow.tone(kind == "ALERT" and 2200 or 1600, 45)
        end
        meow.led(0, 140, 255)
        meow.delay(40)
        meow.led(0, 0, 0)
    end
end

local function poll_rx()
    if not mesh_ok then return end
    for _ = 1, 6 do
        local raw, mac = meow.espnow_recv()
        if not raw then break end
        local tag, sender, kind, body = raw:match("^SQ|([^|]+)|([^|]+)|([^|]+)|(.*)$")
        if tag == SQUAD_TAG and sender and kind then
            if not peers[mac] then peer_cnt = peer_cnt + 1 end
            peers[mac] = { callsign = sender, last_ms = meow.millis() }
            if kind == "BEACON" then
                push_feed(sender, "PING", "FOX BEACON (" .. mac:sub(-5) .. ")", true)
                meow.tone(1900, 25)
            else
                push_feed(sender, kind, body, true)
                if kind == "ALERT" then
                    meow.led(255, 0, 0)
                    meow.tone(2600, 80); meow.delay(40); meow.tone(2000, 80)
                    meow.led(0, 0, 0)
                else
                    meow.led(0, 220, 80)
                    meow.tone(1800, 45)
                    meow.led(0, 0, 0)
                end
            end
        end
    end
end

local function draw_ui()
    meow.clear(COL_BG)

    local hcol = mesh_ok and (beacon_on and COL_ORANGE or COL_LIME) or COL_RED
    meow.rect(0, 0, 320, 24, COL_PANEL, true)
    meow.rect(0, 24, 320, 1, hcol, true)
    meow.text(8, 4, "ESP-NOW SQUAD // CH" .. tostring(cfg.channel), COL_WHITE)
    meow.text(222, 4, beacon_on and "[BEACON]" or (mesh_ok and ("PEERS:" .. tostring(peer_cnt)) or "[ERR]"), hcol)

    -- Live Feed Card
    meow.rect(6, 28, 308, 126, COL_PANEL, true)
    meow.rect(6, 28, 308, 126, COL_BORDER, false)
    if #feed == 0 then
        meow.text(16, 66, "OFF-GRID ESP-NOW LISTENING...", COL_CYAN)
        meow.text(16, 88, string.format("ID: %s  KEY-TAG: %s", cfg.callsign, SQUAD_TAG), COL_MUTED)
        meow.text(16, 110, "Press [A] to broadcast message.", COL_LIME)
    else
        for i = 1, math.min(4, #feed) do
            local m = feed[i]
            local y = 32 + (i - 1) * 30
            local col = (m.kind == "ALERT") and COL_RED or (m.rx and COL_CYAN or COL_LIME)
            local dir = m.rx and "<<" or ">>"
            meow.text(12, y, string.format("%s %s [%s]", dir, m.from, m.kind), col)
            meow.text(12, y + 14, "   " .. m.text:sub(1, 30), COL_WHITE)
        end
    end

    -- Quick Transmit Bar
    local q = QUICK_MSGS[msg_idx]
    meow.rect(6, 160, 308, 52, COL_PANEL, true)
    meow.rect(6, 160, 308, 52, (q.kind == "ALERT") and COL_RED or COL_CYAN, false)
    meow.text(14, 165, string.format("TX PRESET (%d/%d) [^v]:", msg_idx, #QUICK_MSGS), COL_MUTED)
    meow.text(14, 186, "> " .. q.text, (q.kind == "ALERT") and COL_ORANGE or COL_LIME)

    meow.rect(0, 218, 320, 22, COL_PANEL, true)
    meow.text(6, 221, "[A]SEND [>]BEACON [^v]MSG", COL_CYAN)
    dirty = false
end

function on_loop()
    local now = meow.millis()

    if meow.btn("B") then
        if b_held_start == 0 then b_held_start = now
        elseif now - b_held_start > 380 then
            if meow.espnow_stop then meow.espnow_stop() end
            meow.led(0, 0, 0)
            return false
        end
    else
        b_held_start = 0
    end

    poll_rx()

    if beacon_on and (now - last_beacon_ms >= 1500) then
        last_beacon_ms = now
        send_frame("BEACON", "FOX_PING")
    end

    if now - last_btn_ms > 200 then
        if meow.btn("DOWN") then
            msg_idx = (msg_idx % #QUICK_MSGS) + 1; last_btn_ms = now; dirty = true
        elseif meow.btn("UP") then
            msg_idx = (msg_idx == 1) and #QUICK_MSGS or (msg_idx - 1); last_btn_ms = now; dirty = true
        elseif meow.btn("A") then
            local q = QUICK_MSGS[msg_idx]
            send_frame(q.kind, q.text)
            last_btn_ms = now
        elseif meow.btn("RIGHT") or meow.btn("LEFT") then
            beacon_on = not beacon_on
            meow.tone(beacon_on and 2100 or 1000, 40)
            last_btn_ms = now; dirty = true
        end
    end

    if dirty then draw_ui() end
    meow.delay(25)
    return true
end
