-- ========================================================
--  MEOWKIT S3 // TOUCHSCREEN MACRO & WEBHOOK DECK
--  Hardware: FT6336 Touch + Wi-Fi HTTP/UDP + WS2812B
--  Author: DarkCyfr Tactical Suite
--  Config: /config/macros.cfg (and /config/wifi.cfg)
-- ========================================================

local COL_BG      = 0x10A2
local COL_PANEL   = 0x18E4
local COL_SEL     = 0x2965
local COL_BORDER  = 0x31A6
local COL_CYAN    = 0x07FF
local COL_LIME    = 0xBEE7
local COL_ORANGE  = 0xFD20
local COL_RED     = 0xF800
local COL_WHITE   = 0xFFFF
local COL_MUTED   = 0x8410

local function trim(s)
    return s and s:match("^%s*(.-)%s*$") or ""
end

local function load_wifi_cfg()
    local content = meow.read_file("/config/wifi.cfg") or meow.read_file("/wifi.cfg")
    if not content then return nil, nil end
    local ssid, pass = nil, ""
    for line in content:gmatch("[^\r\n]+") do
        line = trim(line)
        if line ~= "" and not line:match("^[#;]") then
            local k, v = line:match("^([%w_]+)%s*=%s*(.*)$")
            if k then
                k = k:upper()
                if k == "SSID" then ssid = trim(v)
                elseif k == "PASSWORD" or k == "PASS" then pass = trim(v) end
            end
        end
    end
    return ssid, pass
end

local function load_macros()
    local list = {}
    local content = meow.read_file("/config/macros.cfg") or
                    meow.read_file("/macros.cfg") or
                    meow.read_file("/config/macros.cfg.example")
    if content then
        for line in content:gmatch("[^\r\n]+") do
            line = trim(line)
            if line ~= "" and not line:match("^[#;]") then
                local parts = {}
                for p in (line .. ","):gmatch("([^,]*),") do
                    table.insert(parts, trim(p))
                end
                if #parts >= 3 and parts[1] ~= "" then
                    table.insert(list, {
                        label  = parts[1]:sub(1, 10),
                        kind   = parts[2]:upper(),
                        target = parts[3],
                        extra  = parts[4] or ""
                    })
                end
            end
            if #list >= 6 then break end
        end
    end
    if #list == 0 then
        list = {
            { label = "PING GW",   kind = "HTTP", target = "http://192.168.1.1/",           extra = "" },
            { label = "HEALTH",    kind = "HTTP", target = "http://192.168.1.10/health",    extra = "" },
            { label = "BACKUP",    kind = "HTTP", target = "http://192.168.1.50/trigger",   extra = "" },
            { label = "MESH PING", kind = "UDP",  target = "192.168.1.255:44555",           extra = "MEOW_PING" },
            { label = "ALERT",     kind = "UDP",  target = "192.168.1.255:44555",           extra = "ALERT" },
            { label = "WAKE LAB",  kind = "WOL",  target = "192.168.1.255",                 extra = "DE:AD:BE:EF:12:34" }
        }
    end
    return list
end

local macros = load_macros()
local sel_idx = 1
local status_msg = "TAP TILE OR PRESS [A] TO FIRE"
local status_col = COL_CYAN
local wifi_ok = false
local udp_ready = false
local last_input_ms = 0
local b_held_start = 0
local dirty = true

-- Tile geometry: 3 columns x 2 rows
local TILE_W, TILE_H = 98, 70
local GAP_X, GAP_Y = 7, 8
local GRID_X0, GRID_Y0 = 6, 30

local function tile_rect(i)
    local col = (i - 1) % 3
    local row = math.floor((i - 1) / 3)
    return GRID_X0 + col * (TILE_W + GAP_X), GRID_Y0 + row * (TILE_H + GAP_Y)
end

local function ensure_wifi()
    local st = meow.wifi_status()
    if st and st.connected then
        wifi_ok = true
        if not udp_ready then udp_ready = meow.udp_bind(44556) end
        return true
    end
    local ssid, pass = load_wifi_cfg()
    if not ssid or ssid == "" then
        status_msg = "NO /config/wifi.cfg FOUND"
        status_col = COL_RED
        return false
    end
    status_msg = "LINKING WIFI: " .. ssid:sub(1, 16)
    status_col = COL_ORANGE
    meow.rect(6, 184, 308, 26, COL_PANEL, true)
    meow.text(12, 189, status_msg, status_col)
    wifi_ok = meow.wifi_connect(ssid, pass)
    if wifi_ok then
        udp_ready = meow.udp_bind(44556)
        return true
    end
    status_msg = "WIFI CONNECT FAILED"
    status_col = COL_RED
    return false
end

local function build_wol(mac_str)
    local bytes = {}
    for h in mac_str:gmatch("%x%x") do
        local v = tonumber(h, 16)
        if v == 0 then return nil, "MAC HAS 00 OCTET" end
        table.insert(bytes, string.char(v))
    end
    if #bytes ~= 6 then return nil, "INVALID MAC FORMAT" end
    local mac_bin = table.concat(bytes)
    return string.rep("\255", 6) .. string.rep(mac_bin, 16), nil
end

local function fire_macro(idx)
    local m = macros[idx]
    if not m then return end
    meow.tone(1800, 35)
    meow.led(0, 120, 255)

    if not ensure_wifi() then
        meow.led(255, 0, 0)
        meow.tone(400, 120)
        dirty = true
        return
    end

    if m.kind == "HTTP" then
        status_msg = "GET " .. m.label .. "..."
        status_col = COL_ORANGE
        meow.rect(6, 184, 308, 26, COL_PANEL, true)
        meow.text(12, 189, status_msg, status_col)
        local code, err = meow.http_get(m.target, 3500)
        if code then
            status_msg = string.format("%s -> HTTP %d OK", m.label, code)
            status_col = (code >= 200 and code < 400) and COL_LIME or COL_ORANGE
            meow.led(0, 200, 60)
            meow.tone(2400, 60)
        else
            status_msg = m.label .. " ERR: " .. tostring(err):sub(1, 18)
            status_col = COL_RED
            meow.led(255, 0, 0)
            meow.tone(420, 120)
        end
    elseif m.kind == "UDP" then
        local ip, port = m.target:match("^([^:]+):(%d+)$")
        if ip and port then
            local payload = (m.extra ~= "" and m.extra or m.label)
            local ok = meow.udp_send(ip, tonumber(port), payload)
            status_msg = ok and (m.label .. " -> UDP SENT") or (m.label .. " -> UDP FAIL")
            status_col = ok and COL_LIME or COL_RED
            meow.led(ok and 0 or 255, ok and 200 or 0, ok and 80 or 0)
            meow.tone(ok and 2200 or 420, 70)
        else
            status_msg = "BAD UDP TARGET (IP:PORT)"
            status_col = COL_RED
        end
    elseif m.kind == "WOL" then
        local pkt, err = build_wol(m.extra)
        if not pkt then
            status_msg = "WOL ERR: " .. err
            status_col = COL_RED
            meow.led(255, 0, 0)
            meow.tone(420, 120)
        else
            local ok = meow.udp_send(m.target, 9, pkt)
            status_msg = ok and (m.label .. " -> MAGIC PKT SENT") or "WOL SEND FAILED"
            status_col = ok and COL_LIME or COL_RED
            meow.led(ok and 0 or 255, ok and 200 or 0, ok and 80 or 0)
            meow.tone(ok and 2500 or 420, 80)
        end
    else
        status_msg = "UNKNOWN TYPE: " .. m.kind
        status_col = COL_RED
    end

    meow.delay(140)
    meow.led(0, 0, 0)
    dirty = true
end

local function draw_ui()
    meow.clear(COL_BG)

    -- Header
    local st = meow.wifi_status()
    local linked = st and st.connected
    meow.rect(0, 0, 320, 24, COL_PANEL, true)
    meow.rect(0, 24, 320, 1, COL_CYAN, true)
    meow.text(8, 4, "MACRO DECK // TOUCH", COL_WHITE)
    meow.text(222, 4, linked and "[ONLINE]" or "[OFFLINE]", linked and COL_LIME or COL_ORANGE)

    -- 3x2 Tile Grid
    for i = 1, 6 do
        local x, y = tile_rect(i)
        local m = macros[i]
        local selected = (i == sel_idx)
        meow.rect(x, y, TILE_W, TILE_H, selected and COL_SEL or COL_PANEL, true)
        meow.rect(x, y, TILE_W, TILE_H, selected and COL_CYAN or COL_BORDER, false)
        if m then
            local badge_col = (m.kind == "HTTP") and COL_CYAN or ((m.kind == "WOL") and COL_LIME or COL_ORANGE)
            meow.text(x + 6, y + 6, "[" .. m.kind .. "]", badge_col)
            meow.text(x + 6, y + 28, m.label, COL_WHITE)
            meow.text(x + 6, y + 48, "#" .. tostring(i), COL_MUTED)
        else
            meow.text(x + 12, y + 26, "(EMPTY)", COL_MUTED)
        end
    end

    -- Status Strip
    meow.rect(6, 184, 308, 26, COL_PANEL, true)
    meow.rect(6, 184, 308, 26, COL_BORDER, false)
    meow.text(12, 189, status_msg:sub(1, 36), status_col)

    -- Footer
    meow.rect(0, 218, 320, 22, COL_PANEL, true)
    meow.text(8, 221, "TAP/[A] FIRE  [D-PAD] SEL", COL_CYAN)
    meow.text(224, 221, "[B] EXIT", COL_ORANGE)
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

    if dirty then draw_ui() end

    -- Capacitive Touch Hit-Test
    if now - last_input_ms > 280 then
        local touched, tx, ty = meow.touch()
        if touched and tx >= 0 and ty >= 0 then
            for i = 1, #macros do
                local x, y = tile_rect(i)
                if tx >= x and tx <= x + TILE_W and ty >= y and ty <= y + TILE_H then
                    sel_idx = i
                    last_input_ms = now
                    fire_macro(i)
                    break
                end
            end
        end
    end

    -- D-Pad + Button A Navigation
    if now - last_input_ms > 180 then
        if meow.btn("RIGHT") then
            sel_idx = (sel_idx % #macros) + 1
            last_input_ms = now; dirty = true
        elseif meow.btn("LEFT") then
            sel_idx = (sel_idx == 1) and #macros or (sel_idx - 1)
            last_input_ms = now; dirty = true
        elseif meow.btn("DOWN") then
            sel_idx = ((sel_idx + 2) % #macros) + 1
            last_input_ms = now; dirty = true
        elseif meow.btn("UP") then
            sel_idx = ((sel_idx - 4 + #macros) % #macros) + 1
            last_input_ms = now; dirty = true
        elseif meow.btn("A") then
            last_input_ms = now
            fire_macro(sel_idx)
        end
    end

    meow.delay(25)
    return true
end
