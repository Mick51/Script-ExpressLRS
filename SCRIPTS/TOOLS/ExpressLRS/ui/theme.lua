-- ExpressLRS Configurator dark theme & LCD drawing helpers (TX15 480x320)
local gfx = assert(loadScript("/SCRIPTS/TOOLS/ExpressLRS/ui/gfx.lua"))()
gfx.load()
local lcd = gfx

local function rgb(r, g, b)
    if lcd and lcd.RGB then
        return lcd.RGB(r, g, b)
    end
    return 0
end

local T = { gfx = gfx }

-- EdgeTX font flags (never combine two font indices!)
T.FL_STD    = 0
T.FL_SML    = SMLSIZE or 0
T.FL_MID    = MIDSIZE or 0
T.FL_BOLD   = BOLD or 0
T.FL_RIGHT  = RIGHT or 0
T.FL_CENTER = CENTER or 0
T.FL_SOLID  = SOLID or 0
T.FL_DOTTED = DOTTED or 0

-- ExpressLRS Configurator dark slate-blue surfaces
T.BG_APP       = rgb(13, 20, 31)
T.BG_HEADER    = rgb(19, 29, 44)
T.BG_SIDEBAR   = rgb(16, 24, 37)
T.BG_SUBBAR    = rgb(20, 31, 47)
T.BG_CARD      = rgb(25, 38, 56)
T.BG_CARD_ALT  = rgb(33, 49, 71)
T.BG_BTN       = rgb(37, 55, 80)
T.BG_BTN_ACT   = rgb(46, 70, 102)
T.BG_PLOT      = rgb(10, 16, 25)
T.BG_TRACK     = rgb(40, 56, 78)
T.BORDER       = rgb(48, 69, 98)
T.BORDER_HI    = rgb(76, 107, 148)
T.GRID_LINE    = rgb(28, 43, 64)

-- Texts
T.TXT_MAIN     = rgb(238, 245, 252)
T.TXT_MUTED    = rgb(146, 168, 196)
T.TXT_DARK     = rgb(11, 18, 28)

-- Official ExpressLRS semantic color codes
T.ELRS_GREEN   = rgb(41, 199, 111)  -- Primary ELRS Green (Connected / ON / Good LQ)
T.ELRS_BLUE    = rgb(33, 150, 243)  -- Primary ELRS Blue (RF / Devices / Settings)
T.ELRS_CYAN    = rgb(41, 182, 246)  -- ELRS Cyan (Telemetry / Packet Rate / Signal)
T.ELRS_AMBER   = rgb(245, 158, 11)  -- Amber (TX Power / Sync / Warning / Mismatch)
T.ELRS_PURPLE  = rgb(168, 85, 247)  -- Purple (VTX Admin / Backpack)
T.ELRS_RED     = rgb(239, 68, 68)   -- Red (Critical / Bind / Offline)
T.ELRS_SLATE   = rgb(148, 163, 184) -- Neutral / Read-only info

-- Adaptive geometry (TX15 = 480x320, TX16S = 480x272, 800x480, 320x240)
T.W            = gfx.W
T.H            = gfx.H
T.IS_NARROW    = T.W < 400
T.HEADER_H     = 38
T.SIDEBAR_W    = T.IS_NARROW and 0 or 106
T.TOPTAB_H     = T.IS_NARROW and 32 or 0
T.FOOTER_H     = 42
T.CONTENT_X    = T.SIDEBAR_W
T.CONTENT_W    = T.W - T.SIDEBAR_W
T.PAD_L        = 8
T.PAD_R        = 14
T.CARD_W       = T.CONTENT_W - T.PAD_L - T.PAD_R

function T.fieldColor(name)
    local up = string.upper(tostring(name or ""))
    if string.find(up, "WIFI", 1, true) or string.find(up, "BLE", 1, true) or string.find(up, "PACKET", 1, true) or string.find(up, "RATE", 1, true) or string.find(up, "SWITCH", 1, true) or string.find(up, "ANTENNA", 1, true) then
        return T.ELRS_CYAN
    elseif string.find(up, "POWER", 1, true) or string.find(up, "DYN", 1, true) or string.find(up, "FAN", 1, true) then
        return T.ELRS_AMBER
    elseif string.find(up, "VTX", 1, true) or string.find(up, "BACKPACK", 1, true) or string.find(up, "BAND", 1, true) or string.find(up, "CHAN", 1, true) then
        return T.ELRS_PURPLE
    elseif string.find(up, "BIND", 1, true) or string.find(up, "RESET", 1, true) then
        return T.ELRS_RED
    elseif string.find(up, "TELEM", 1, true) or string.find(up, "MATCH", 1, true) or string.find(up, "LINK", 1, true) then
        return T.ELRS_GREEN
    end
    return T.ELRS_BLUE
end

function T.lqColor(lq)
    if not lq or lq <= 0 then return T.ELRS_RED end
    if lq >= 90 then return T.ELRS_GREEN end
    if lq >= 65 then return T.ELRS_AMBER end
    return T.ELRS_RED
end

local function fontPx(fontFlag)
    return gfx.fontH(fontFlag)
end

function T.fill(x, y, w, h, col)
    if w > 0 and h > 0 then
        lcd.drawFilledRectangle(x, y, w, h, col)
    end
end

function T.frame(x, y, w, h, col, thick)
    if w <= 0 or h <= 0 then return end
    lcd.drawRectangle(x, y, w, h, col)
    if thick and thick >= 2 and w > 2 and h > 2 then
        lcd.drawRectangle(x + 1, y + 1, w - 2, h - 2, col)
    end
end

function T.text(x, y, str, col, flags)
    lcd.drawText(x, y, tostring(str or ""), bit32.bor(col, flags or 0))
end

function T.card(x, y, w, h, accentCol, borderCol)
    T.fill(x, y, w, h, T.BG_CARD)
    T.frame(x, y, w, h, borderCol or T.BORDER, 1)
    if accentCol then
        T.fill(x, y + 1, 4, h - 2, accentCol)
    end
end

function T.badge(x, y, w, h, label, bgCol, txtCol, fontFlag)
    local f = fontFlag or T.FL_SML
    T.fill(x, y, w, h, bgCol)
    local ty = y + math.floor((h - fontPx(f)) / 2)
    T.text(x + math.floor(w / 2), ty, label, txtCol or T.TXT_DARK, bit32.bor(T.FL_CENTER, f))
end

function T.button(x, y, w, h, label, bgCol, borderCol, txtCol, accentCol, fontFlag)
    local f = fontFlag or T.FL_BOLD
    T.fill(x, y, w, h, bgCol or T.BG_BTN)
    T.frame(x, y, w, h, borderCol or T.BORDER_HI, 1)
    if accentCol then
        T.fill(x + 1, y + 1, 4, h - 2, accentCol)
    end
    local ty = y + math.floor((h - fontPx(f)) / 2)
    local cx = accentCol and (x + 4 + math.floor((w - 4) / 2)) or (x + math.floor(w / 2))
    T.text(cx, ty, label, txtCol or T.TXT_MAIN, bit32.bor(T.FL_CENTER, f))
end

function T.bar(x, y, w, h, ratio, col)
    T.fill(x, y, w, h, T.BG_TRACK)
    if ratio < 0 then ratio = 0 elseif ratio > 1 then ratio = 1 end
    local fw = math.floor(w * ratio + 0.5)
    if fw < 2 and ratio > 0 then fw = 2 end
    if fw > 0 then
        T.fill(x, y, fw, h, col)
    end
end

return T
