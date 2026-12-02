-- ========================================================
--  MEOWKIT S3 // NFC CAPTURE INSPECTOR & NDEF DECODER
--  Pairs with: App 10 (ST25R3916 NFC) captures in /nfc/
--  Author: DarkCyfr Tactical Suite
--  Config: /config/nfc_list.cfg (optional custom file index)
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

local MEM_STATES = {
    [0] = "Not Read",
    [1] = "Complete Public Area",
    [2] = "Partial / Unverified",
    [3] = "Capture Limit (1 KiB)",
    [4] = "Read Failed"
}

local NDEF_STATES = {
    [0] = "Not Read",
    [1] = "No Readable NDEF",
    [2] = "NDEF Captured",
    [3] = "Exceeds 2 KiB Limit",
    [4] = "Read Failed"
}

local URI_PREFIX = {
    [0] = "", [1] = "http://www.", [2] = "https://www.", [3] = "http://",
    [4] = "https://", [5] = "tel:", [6] = "mailto:", [10] = "sftp://",
    [11] = "smb://", [13] = "ftp://", [29] = "file://", [35] = "urn:nfc:"
}

local function trim(s)
    return s and s:match("^%s*(.-)%s*$") or ""
end

local function hex_to_bytes(str)
    local out = {}
    if not str then return out end
    for h in str:gmatch("%x%x") do
        table.insert(out, tonumber(h, 16))
    end
    return out
end

local function bytes_to_ascii(bytes, s, e)
    local t = {}
    for i = s, math.min(e, #bytes) do
        local b = bytes[i]
        table.insert(t, (b >= 32 and b <= 126) and string.char(b) or ".")
    end
    return table.concat(t)
end

local function decode_ndef(hex_str)
    local b = hex_to_bytes(hex_str)
    if #b < 3 then return "No NDEF payload" end
    local at = 1
    local out = {}
    local rec = 0
    while at <= #b and rec < 8 do
        rec = rec + 1
        if #b - at + 1 < 3 then break end
        local flags = b[at]; at = at + 1
        local tlen = b[at]; at = at + 1
        local sr = (math.floor(flags / 16) % 2) == 1
        local il = (math.floor(flags / 8) % 2) == 1
        local me = (math.floor(flags / 64) % 2) == 1
        local tnf = flags % 8
        local plen = 0
        if sr then
            plen = b[at] or 0; at = at + 1
        else
            if at + 3 > #b then break end
            plen = b[at] * 16777216 + b[at + 1] * 65536 + b[at + 2] * 256 + b[at + 3]
            at = at + 4
        end
        local idlen = 0
        if il then idlen = b[at] or 0; at = at + 1 end
        local rtype = bytes_to_ascii(b, at, at + tlen - 1)
        at = at + tlen + idlen
        local pstart = at
        local pend = at + plen - 1
        at = at + plen

        if tnf == 1 and rtype == "U" and plen >= 1 then
            local code = b[pstart] or 0
            local pfx = URI_PREFIX[code] or ""
            table.insert(out, "URI: " .. pfx .. bytes_to_ascii(b, pstart + 1, pend))
        elseif tnf == 1 and rtype == "T" and plen >= 1 then
            local lang_len = (b[pstart] or 0) % 64
            table.insert(out, "TXT: " .. bytes_to_ascii(b, pstart + 1 + lang_len, pend))
        else
            table.insert(out, string.format("REC[%s]: %dB", rtype, plen))
        end
        if me then break end
    end
    return (#out > 0) and table.concat(out, " | ") or "Unparsed NDEF"
end

local function parse_nfc(fname, text)
    local info = {
        name = fname,
        filetype = "?",
        devtype = "Unknown",
        uid = "N/A",
        atqa = "--",
        sak = "--",
        mem_state = 0,
        mem_hex = "",
        ndef_state = 0,
        ndef_hex = "",
        ndef_text = "None"
    }
    for line in text:gmatch("[^\r\n]+") do
        line = trim(line)
        if line ~= "" and not line:match("^#") then
            local k, v = line:match("^([^:]+):(.*)$")
            if k and v then
                k = trim(k); v = trim(v)
                if k == "Filetype" then info.filetype = v
                elseif k == "Device type" then info.devtype = v
                elseif k == "UID" then info.uid = v
                elseif k == "ATQA" then info.atqa = v
                elseif k == "SAK" then info.sak = v
                elseif k == "Meow memory state" then info.mem_state = tonumber(v) or 0
                elseif k == "Meow memory" then info.mem_hex = v
                elseif k == "Meow NDEF state" then info.ndef_state = tonumber(v) or 0
                elseif k == "Meow NDEF" then info.ndef_hex = v end
            end
        end
    end
    if info.ndef_hex ~= "" then
        info.ndef_text = decode_ndef(info.ndef_hex)
    else
        info.ndef_text = NDEF_STATES[info.ndef_state] or "None"
    end
    return info
end

local captures = {}

local function scan_captures()
    captures = {}
    local candidates = {}
    local seen = {}
    local function add_cand(name)
        name = trim(name)
        if name == "" or name:match("^[#;]") then return end
        if not name:match("%.nfc$") then name = name .. ".nfc" end
        if not seen[name] then
            seen[name] = true
            table.insert(candidates, name)
        end
    end

    local idx_txt = meow.read_file("/config/nfc_list.cfg") or meow.read_file("/config/nfc_list.cfg.example")
    if idx_txt then
        for line in idx_txt:gmatch("[^\r\n]+") do add_cand(line) end
    end

    -- Auto-probe common App 10 default capture names
    local defaults = { "demo_ntag.nfc", "Card.nfc", "Tag.nfc", "Badge.nfc", "Key.nfc" }
    for _, d in ipairs(defaults) do add_cand(d) end
    for i = 2, 12 do add_cand("Card" .. tostring(i) .. ".nfc") end

    for _, fname in ipairs(candidates) do
        local raw = meow.read_file("/nfc/" .. fname)
        if raw and #raw > 10 then
            table.insert(captures, parse_nfc(fname, raw))
        end
    end
end

scan_captures()

local cur_idx = 1
local view_mode = 1 -- 1 = Overview/NDEF, 2 = Hex Dump
local last_btn_ms = 0
local b_held_start = 0
local dirty = true

local function draw_ui()
    meow.clear(COL_BG)

    meow.rect(0, 0, 320, 24, COL_PANEL, true)
    meow.rect(0, 24, 320, 1, COL_CYAN, true)
    meow.text(8, 4, "NFC CAPTURE INSPECTOR", COL_WHITE)
    local tag = (#captures > 0) and string.format("[%d/%d]", cur_idx, #captures) or "[EMPTY]"
    meow.text(244, 4, tag, COL_CYAN)

    if #captures == 0 then
        meow.rect(10, 40, 300, 160, COL_PANEL, true)
        meow.rect(10, 40, 300, 160, COL_ORANGE, false)
        meow.text(20, 62, "NO .NFC CAPTURES FOUND IN /nfc/", COL_ORANGE)
        meow.text(20, 92, "1. Scan & save a tag in App 10 (NFC)", COL_WHITE)
        meow.text(20, 114, "2. Add custom names to:", COL_MUTED)
        meow.text(20, 134, "   /config/nfc_list.cfg", COL_CYAN)
        meow.text(20, 164, "Press [A] to rescan SD card", COL_LIME)
    else
        local c = captures[cur_idx]
        if view_mode == 1 then
            -- Identity Card
            meow.rect(8, 30, 304, 86, COL_PANEL, true)
            meow.rect(8, 30, 304, 86, COL_BORDER, false)
            meow.text(16, 35, "FILE: " .. c.name:sub(1, 26), COL_LIME)
            meow.text(16, 54, "TYPE: " .. c.devtype:sub(1, 26), COL_CYAN)
            meow.text(16, 73, "UID:  " .. c.uid:sub(1, 26), COL_WHITE)
            meow.text(16, 92, string.format("ATQA: %s   SAK: %s", c.atqa, c.sak), COL_MUTED)

            -- NDEF & Memory Card
            meow.rect(8, 122, 304, 90, COL_PANEL, true)
            meow.rect(8, 122, 304, 90, (c.ndef_hex ~= "") and COL_LIME or COL_BORDER, false)
            meow.text(16, 128, "MEM:  " .. (MEM_STATES[c.mem_state] or "?"), COL_CYAN)
            meow.text(16, 148, "NDEF DECODED:", COL_ORANGE)
            meow.text(16, 168, c.ndef_text:sub(1, 34), COL_WHITE)
            if #c.ndef_text > 34 then
                meow.text(16, 186, c.ndef_text:sub(35, 68), COL_WHITE)
            end
        else
            -- Raw Hex View
            meow.rect(8, 30, 304, 182, COL_PANEL, true)
            meow.rect(8, 30, 304, 182, COL_CYAN, false)
            meow.text(16, 36, "HEX VIEW // " .. c.name:sub(1, 20), COL_LIME)
            local src = (c.ndef_hex ~= "") and c.ndef_hex or c.mem_hex
            local lbl = (c.ndef_hex ~= "") and "NDEF HEX:" or "MEMORY HEX:"
            meow.text(16, 56, lbl, COL_ORANGE)
            if src == "" then
                meow.text(16, 80, "(No hex payload in capture)", COL_MUTED)
            else
                local clean = src:gsub("%s+", " ")
                for line_i = 0, 5 do
                    local s = line_i * 30 + 1
                    if s > #clean then break end
                    meow.text(16, 76 + line_i * 20, clean:sub(s, s + 29), COL_WHITE)
                end
            end
        end
    end

    meow.rect(0, 218, 320, 22, COL_PANEL, true)
    meow.text(8, 221, "[<>]FILE  [A]HEX/INFO  [B]EX", COL_CYAN)
    dirty = false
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

    if now - last_btn_ms > 200 then
        if meow.btn("A") then
            last_btn_ms = now
            if #captures == 0 then
                scan_captures()
            else
                view_mode = (view_mode == 1) and 2 or 1
            end
            meow.tone(1600, 35)
            dirty = true
        elseif #captures > 1 and meow.btn("RIGHT") then
            last_btn_ms = now
            cur_idx = (cur_idx % #captures) + 1
            meow.tone(1400, 25)
            dirty = true
        elseif #captures > 1 and meow.btn("LEFT") then
            last_btn_ms = now
            cur_idx = (cur_idx == 1) and #captures or (cur_idx - 1)
            meow.tone(1200, 25)
            dirty = true
        end
    end

    if dirty then draw_ui() end
    meow.delay(25)
    return true
end
