-- ExpressLRS Configurator Touch + Rotary UI for RadioMaster TX15 (480x320)
local deps = ...

local App        = deps.App
local Navigation = deps.Navigation
local session    = deps.session
local crsf       = deps.crsf
local VERSION    = deps.VERSION
local C          = crsf.CONST

local T = assert(loadScript("/SCRIPTS/TOOLS/ExpressLRS/ui/theme.lua"))()

local lcd = T.gfx
local UI = {
    folderWasReady = false,
    visibleFields = nil,
}

-- UI State
local viewMode = "dash"      -- "dash" | "params" | "devices"
local scrollY = 0
local maxScroll = 0
local hitBoxes = {}
local focusIdx = 0
local editField = nil
local editMeta = nil         -- { title, color, mode = "num" | "choice" }
local editOrigVal = nil      -- Original value before opening editor
local editOrigStr = nil      -- Formatted original value for confirmation diff
local pendingConfirm = nil   -- { title, label, detail, color, okText, onOk, onCancel }

-- Radio stick navigation state (uses logical ele / ail / rud; never reads thr)
local STICK_TH      = 550    -- Activation threshold (out of +-1024)
local STICK_REL     = 240    -- Center release hysteresis
local STICK_FAST    = 880    -- Full deflection for faster numeric repeat
local STICK_DELAY   = 28     -- Initial repeat delay (280 ms)
local STICK_REPEAT  = 11     -- Repeat cadence (110 ms)
local STICK_FAST_RP = 5      -- Fast repeat in numeric editor (50 ms)
local stickIds      = nil
local stickInitTS   = nil
local stickAxes     = {
    ele = { dir = 0, nextTS = 0, locked = false },
    ail = { dir = 0, nextTS = 0, locked = false },
    rud = { dir = 0, nextTS = 0, locked = false },
}

local function lockAllSticks()
    stickAxes.ele.locked = true
    stickAxes.ail.locked = true
    stickAxes.rud.locked = true
end

local stickBlockedByThr = false
local wasCmdAskConfirm  = false

local function readStick(name)
    if stickIds == nil then
        stickIds = {}
        if getFieldInfo then
            local axes = { "ele", "ail", "rud", "thr" }
            for i = 1, 4 do
                local info = getFieldInfo(axes[i])
                stickIds[axes[i]] = info and info.id or false
            end
        end
    end
    local id = stickIds[name]
    local ok, v
    if id and id ~= false then
        ok, v = pcall(getValue, id)
    else
        ok, v = pcall(getValue, name)
    end
    return (ok and type(v) == "number") and v or 0
end

local function pollStickAxis(name, allowRepeat, fastRepeat)
    local st = stickAxes[name]
    local val = readStick(name)
    local absV = math.abs(val)
    if absV < STICK_REL then
        st.dir = 0
        st.nextTS = 0
        st.locked = false
        return 0
    end
    if st.locked then
        return 0
    end
    local dir = (val > STICK_TH) and 1 or ((val < -STICK_TH) and -1 or 0)
    if dir == 0 then
        return 0
    end
    local now = getTime()
    if st.dir ~= dir then
        st.dir = dir
        if allowRepeat then
            st.nextTS = now + STICK_DELAY
        else
            st.locked = true
        end
        return dir
    elseif allowRepeat and now >= st.nextTS then
        local fast = fastRepeat and (absV >= STICK_FAST)
        st.nextTS = now + (fast and STICK_FAST_RP or STICK_REPEAT)
        return dir
    end
    return 0
end
local warningDismissedAt = nil
local spinnerIdx = 1
local lastSpinTS = 0

-- Live LQ / RSSI history for Dashboard graph
local HIST_MAX = 28
local lqHist = {}
local rssiHist = {}
local lastHistTS = 0

-- Touch tracking (resilient to nil touchState on BREAK)
local dragActive = false
local dragStartX = 0
local dragStartY = 0
local dragLastY = 0
local dragMoved = false
local tapHandled = false
local lastTapTS = 0
local lastTouchX = 0
local lastTouchY = 0
local contentClipTop = 38
local contentClipBottom = 320

-- ============================================================================
-- Telemetry helpers & field formatting
-- ============================================================================

local function sensorNum(name)
    local v = crsf.getSensorValue(name)
    if type(v) == "number" then return v end
    return nil
end

local function sampleLinkHistory()
    local now = getTime()
    if now - lastHistTS < 40 then return end
    lastHistTS = now
    local rqly = sensorNum("RQly") or 0
    local r1 = sensorNum("1RSS")
    local r2 = sensorNum("2RSS")
    local rssi = r1
    if r2 and r2 ~= 0 and (not r1 or r1 == 0 or r2 > r1) then
        rssi = r2
    end
    local rPct = 0
    if rssi and rssi < 0 then
        rPct = math.floor(((rssi + 120) / 75) * 100 + 0.5)
        if rPct < 0 then rPct = 0 elseif rPct > 100 then rPct = 100 end
    end
    lqHist[#lqHist + 1] = rqly
    rssiHist[#rssiHist + 1] = rPct
    if #lqHist > HIST_MAX then
        table.remove(lqHist, 1)
        table.remove(rssiHist, 1)
    end
end

local function stripSuffix(name)
    if not name then return "" end
    local p = string.find(name, " (", 1, true)
    if p then return string.sub(name, 1, p - 1) end
    return name
end

local function isBooleanField(f)
    if f.type ~= C.FIELD_TEXT_SELECTION or not f.values or #f.values ~= 2 then
        return false
    end
    local a = string.upper(tostring(f.values[1] or ""))
    local b = string.upper(tostring(f.values[2] or ""))
    return (a == "OFF" and b == "ON") or (a == "DISABLE" and b == "ENABLE")
end

local function formatValue(f)
    local ft = f.type
    if ft == C.FIELD_TEXT_SELECTION then
        local txt = (f.values and f.values[(f.value or 0) + 1]) or "---"
        return txt .. (f.unit or "")
    elseif ft == C.FIELD_FLOAT then
        local val = (f.value or 0) / (f.prec or 1)
        return string.format(f.fmt or "%.1f", val) .. (f.unit or "")
    elseif ft <= C.FIELD_INT16 then
        return tostring(f.value or 0) .. (f.unit or "")
    elseif ft == C.FIELD_STRING or ft == C.FIELD_INFO then
        return tostring(f.value or "")
    end
    return ""
end

-- ============================================================================
-- Hitboxes & Rotary Focus
-- ============================================================================

local function addHit(x, y, w, h, fn, layer, focusable, isSlider)
    hitBoxes[#hitBoxes + 1] = {
        x = x, y = y, w = w, h = h,
        fn = fn,
        layer = layer or 1,
        focusable = (focusable ~= false),
        isSlider = isSlider or false,
    }
end

local function findHit(tx, ty, minLayer)
    local best = nil
    local floor = minLayer or 1
    for i = #hitBoxes, 1, -1 do
        local b = hitBoxes[i]
        if b.layer >= floor and tx >= b.x and tx <= (b.x + b.w) and ty >= b.y and ty <= (b.y + b.h) then
            if not best or b.layer > best.layer then
                best = b
            end
        end
    end
    return best
end

local function dispatchTap(tx, ty, minLayer)
    local best = findHit(tx, ty, minLayer)
    if best and best.fn then
        focusIdx = 0
        best.fn(tx, ty)
        return true
    end
    return false
end

local function focusOrder(b)
    if b.layer >= 4 then return 0 end
    if b.layer == 2 and b.x < T.SIDEBAR_W then return 1 end
    if b.layer == 1 then return 2 end
    return 3
end

local function focusableList()
    local minL = 1
    if pendingConfirm then
        minL = 6
    elseif session.command or session.commandResult or (session.status.modelMismatch and not warningDismissedAt) or session.status.criticalError then
        minL = 5
    elseif editField then
        minL = 4
    end
    local list = {}
    for i = 1, #hitBoxes do
        local b = hitBoxes[i]
        if b.focusable and b.layer >= minL and not b.isSlider then
            list[#list + 1] = b
        end
    end
    if minL == 1 and #list > 1 then
        table.sort(list, function(a, b)
            local oa, ob = focusOrder(a), focusOrder(b)
            if oa ~= ob then return oa < ob end
            if a.y ~= b.y then return a.y < b.y end
            return a.x < b.x
        end)
    end
    return list
end

-- ============================================================================
-- Navigation & ExpressLRS/main.lua interface callbacks
-- ============================================================================

local function openConfirm(opts)
    pendingConfirm = opts
    -- Default focus = 1 (Annuler) so an accidental double-tap never confirms
    focusIdx = 1
    lockAllSticks()
end

local function cancelPendingConfirm()
    local pc = pendingConfirm
    pendingConfirm = nil
    focusIdx = 0
    lockAllSticks()
    if pc and pc.onCancel then
        pc.onCancel()
    end
end

local function acceptPendingConfirm()
    local pc = pendingConfirm
    pendingConfirm = nil
    focusIdx = 0
    lockAllSticks()
    if pc and pc.onOk then
        pc.onOk()
    end
end

local function closeEditor(commit)
    local f = editField
    local meta = editMeta
    local origVal = editOrigVal
    local origStr = editOrigStr
    editField = nil
    editMeta = nil
    editOrigVal = nil
    editOrigStr = nil
    focusIdx = 0
    lockAllSticks()

    if not f then return end

    if commit and origVal ~= nil and f.value ~= origVal then
        local newVal = f.value
        local newStr = formatValue(f)
        -- Restore original value until the user explicitly confirms
        f.value = origVal
        openConfirm({
            title  = "CONFIRMER MODIFICATION",
            label  = (meta and meta.title) or f.name or "Parametre",
            detail = (origStr or tostring(origVal)) .. "  -->  " .. newStr,
            color  = (meta and meta.color) or T.ELRS_AMBER,
            okText = "CONFIRMER",
            onOk   = function()
                f.value = newVal
                session:writeField(f)
            end,
            onCancel = function()
                f.value = origVal
            end,
        })
    elseif not commit and origVal ~= nil then
        f.value = origVal
    end
end

local function goDashboard()
    closeEditor(false)
    Navigation.reset()
    viewMode = "dash"
    scrollY = 0
    focusIdx = 0
end

local function ensureTxDevice()
    if session.deviceId ~= C.ADDRESS_TX then
        local tx = session:getDevice(C.ADDRESS_TX)
        if tx then
            App.loadDevice(tx)
        end
    end
end

local function goRootParams(forceTx)
    closeEditor(false)
    if forceTx then
        ensureTxDevice()
    end
    Navigation.reset()
    viewMode = "params"
    scrollY = 0
    focusIdx = 0
end

local function goDevices()
    closeEditor(false)
    Navigation.reset()
    viewMode = "devices"
    scrollY = 0
    focusIdx = 0
    session:discoverDevices()
end

local function openFolderField(field)
    if not field or not field.id then return end
    closeEditor(false)
    viewMode = "params"
    App.enterFolder(field.id, stripSuffix(field.name))
    scrollY = 0
    focusIdx = 0
end

local function openNamedFolder(keyword, skipFallback)
    ensureTxDevice()
    local rootFields = session:fieldsInFolder(nil)
    local upKw = string.upper(keyword)
    for i = 1, #rootFields do
        local f = rootFields[i]
        if f.type == C.FIELD_FOLDER and not f.hidden then
            if string.find(string.upper(f.name or ""), upKw, 1, true) then
                Navigation.reset()
                openFolderField(f)
                return true
            end
        end
    end
    if not skipFallback then
        goRootParams(true)
    end
    return false
end

local function requestExecCommand(f)
    if not f then return end
    openConfirm({
        title  = "CONFIRMER COMMANDE",
        label  = f.name or "Commande ELRS",
        detail = "Executer cette action maintenant ?",
        color  = T.fieldColor(f.name),
        okText = "LANCER",
        onOk   = function()
            session:execCommand(f)
        end,
    })
end

local function execNamedCommand(keyword, forceTx)
    if forceTx then
        ensureTxDevice()
    end
    local rootFields = session:fieldsInFolder(nil)
    local upKw = string.upper(keyword)
    for i = 1, #rootFields do
        local f = rootFields[i]
        if f.type == C.FIELD_COMMAND and not f.hidden then
            if string.find(string.upper(f.name or ""), upKw, 1, true) then
                requestExecCommand(f)
                return true
            end
        end
    end
    return false
end

local function openWifi()
    -- Opens WiFi Connectivity folder on TX (Enable WiFi TX + Enable RX WiFi)
    if openNamedFolder("WiFi", true) then
        return true
    end
    -- Fallback if current device exposes a direct WiFi command
    if execNamedCommand("WiFi", false) then
        return true
    end
    goRootParams(true)
    return false
end

-- Cycle main ELRS sidebar sections via Yaw Left / Right or PAGE keys
local function currentSectionIndex()
    if viewMode == "dash" then return 1 end
    if viewMode == "devices" or (viewMode == "params" and session.deviceId ~= C.ADDRESS_TX) then return 7 end
    if viewMode == "params" and not Navigation.isAtRoot() then
        local top = Navigation.stack[#Navigation.stack]
        local up = string.upper((top and top.name) or "")
        if string.find(up, "POWER", 1, true) then return 3 end
        if string.find(up, "VTX", 1, true) then return 4 end
        if string.find(up, "WIFI", 1, true) then return 5 end
        if string.find(up, "BACKPACK", 1, true) then return 6 end
    end
    return 2
end

local function stepSidebarSection(delta)
    local actions = {
        goDashboard,
        function() goRootParams(true) end,
        function() openNamedFolder("Power") end,
        function() openNamedFolder("VTX") end,
        openWifi,
        function() openNamedFolder("Backpack") end,
        goDevices,
    }
    local cur = currentSectionIndex()
    local nxt = ((cur - 1 + delta) % #actions) + 1
    actions[nxt]()
    lockAllSticks()
end

local function handleBack()
    if editField then
        closeEditor(false)
        return
    end
    if viewMode == "devices" then
        goDashboard()
        return
    end
    if viewMode == "params" then
        if not Navigation.isAtRoot() then
            local entry = App.goBack()
            if entry and entry.type == Navigation.TYPE_DEVICE and entry.prevDeviceId then
                local prev = session:getDevice(entry.prevDeviceId)
                if prev then session:setDevice(prev) end
            end
            scrollY = 0
            focusIdx = 0
        else
            goDashboard()
        end
        return
    end
    App.shouldExit = true
end

function UI.init()
    viewMode = "dash"
    scrollY = 0
    focusIdx = 0
end

function UI.preCheck(event)
    if not App.checkCrsfModule() then
        T.fill(0, 0, T.W, T.H, T.BG_APP)
        T.card(36, 92, T.W - 72, 136, T.ELRS_RED, T.ELRS_RED)
        T.text(math.floor(T.W / 2), 116, "AUCUN MODULE CRSF / ELRS", T.ELRS_RED, bit32.bor(T.FL_BOLD, T.FL_CENTER))
        T.text(math.floor(T.W / 2), 148, "Activez le module interne ou externe CRSF", T.TXT_MAIN, bit32.bor(T.FL_SML, T.FL_CENTER))
        T.text(math.floor(T.W / 2), 172, "dans les parametres du modele.", T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_CENTER))
        T.text(math.floor(T.W / 2), 202, "[EXIT] pour quitter", T.ELRS_CYAN, bit32.bor(T.FL_SML, T.FL_CENTER))
        if event == EVT_VIRTUAL_EXIT then
            App.shouldExit = true
            return 2
        end
        return 0
    end
    return nil
end

function UI.invalidate()
    UI.visibleFields = nil
end

function UI.onDeviceLoaded()
    scrollY = 0
    focusIdx = 0
    UI.invalidate()
end

function UI.onNewDevice()
    UI.invalidate()
end

function UI.handleUnsupported()
    T.fill(0, 0, T.W, T.H, T.BG_APP)
    T.card(40, 96, T.W - 80, 128, T.ELRS_AMBER, T.ELRS_AMBER)
    T.text(math.floor(T.W / 2), 118, "VERSION ELRS NON SUPPORTEE", T.ELRS_AMBER, bit32.bor(T.FL_BOLD, T.FL_CENTER))
    T.text(math.floor(T.W / 2), 152, "ExpressLRS 3.5.4 ou plus recent requis.", T.TXT_MAIN, bit32.bor(T.FL_SML, T.FL_CENTER))
    T.text(math.floor(T.W / 2), 186, "[EXIT] pour quitter", T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_CENTER))
end

-- ============================================================================
-- CRSF field editing
-- ============================================================================

local function activateField(f)
    if not f then return end
    local ft = f.type
    if ft == C.FIELD_FOLDER then
        openFolderField(f)
    elseif ft == C.FIELD_COMMAND then
        requestExecCommand(f)
    elseif ft == App.DEVICE then
        if App.switchDevice(f.id) then
            viewMode = "params"
            scrollY = 0
            focusIdx = 0
        end
    elseif ft == C.FIELD_TEXT_SELECTION then
        if f.disabled then return end
        if isBooleanField(f) then
            local oldVal = f.value or 0
            local newVal = (oldVal == 1) and 0 or 1
            local oldStr = (f.values and f.values[oldVal + 1]) or (oldVal == 1 and "On" or "Off")
            local newStr = (f.values and f.values[newVal + 1]) or (newVal == 1 and "On" or "Off")
            openConfirm({
                title  = "CONFIRMER MODIFICATION",
                label  = f.name or "Option",
                detail = oldStr .. "  -->  " .. newStr,
                color  = T.fieldColor(f.name),
                okText = "CONFIRMER",
                onOk   = function()
                    f.value = newVal
                    session:writeField(f)
                end,
            })
        else
            editField = f
            editOrigVal = f.value
            editOrigStr = formatValue(f)
            editMeta = { title = f.name or "Choix", color = T.fieldColor(f.name), mode = "choice" }
            focusIdx = 1
            lockAllSticks()
        end
    elseif ft <= C.FIELD_FLOAT then
        if f.disabled then return end
        editField = f
        editOrigVal = f.value
        editOrigStr = formatValue(f)
        editMeta = { title = f.name or "Reglage", color = T.fieldColor(f.name), mode = "num" }
        focusIdx = 0
        lockAllSticks()
    end
end

local function stepNumeric(f, delta)
    local step = f.step or 1
    local lo = f.min or 0
    local hi = f.max or 255
    local nv = (f.value or lo) + delta * step
    if nv < lo then nv = lo elseif nv > hi then nv = hi end
    f.value = nv
end

-- ============================================================================
-- Content views: Dashboard, CRSF Params, Devices
-- ============================================================================

local function drawLinkGraph(x, y, w, h)
    T.fill(x, y, w, h, T.BG_CARD)
    T.frame(x, y, w, h, T.BORDER, 1)
    T.fill(x, y, w, 3, T.ELRS_CYAN)

    T.text(x + 8, y + 5, "SIGNAL LIVE (LQ / RSSI)", T.ELRS_CYAN, T.FL_SML)
    T.fill(x + w - 114, y + 8, 7, 7, T.ELRS_GREEN)
    T.text(x + w - 104, y + 5, "LQ%", T.ELRS_GREEN, T.FL_SML)
    T.fill(x + w - 62, y + 8, 7, 7, T.ELRS_CYAN)
    T.text(x + w - 52, y + 5, "RSSI", T.ELRS_CYAN, T.FL_SML)

    local px, py = x + 8, y + 21
    local pw, ph = w - 16, h - 27
    T.fill(px, py, pw, ph, T.BG_PLOT)
    T.frame(px, py, pw, ph, T.BORDER, 1)

    lcd.drawLine(px + 1, py + math.floor(ph / 2), px + pw - 2, py + math.floor(ph / 2), T.FL_DOTTED, T.GRID_LINE)

    local n = #lqHist
    if n >= 2 then
        for i = 1, n - 1 do
            local x1 = px + 2 + math.floor(((i - 1) / (HIST_MAX - 1)) * (pw - 4))
            local x2 = px + 2 + math.floor((i / (HIST_MAX - 1)) * (pw - 4))
            local r1 = py + ph - 2 - math.floor((rssiHist[i] / 100) * (ph - 4))
            local r2 = py + ph - 2 - math.floor((rssiHist[i + 1] / 100) * (ph - 4))
            lcd.drawLine(x1, r1, x2, r2, T.FL_SOLID, T.ELRS_CYAN)

            local q1 = py + ph - 2 - math.floor((lqHist[i] / 100) * (ph - 4))
            local q2 = py + ph - 2 - math.floor((lqHist[i + 1] / 100) * (ph - 4))
            lcd.drawLine(x1, q1, x2, q2, T.FL_SOLID, T.ELRS_GREEN)
            lcd.drawLine(x1, q1 + 1, x2, q2 + 1, T.FL_SOLID, T.ELRS_GREEN)
        end
    end
end

local function drawDashboard(x, topY, bottomY)
    local cw = T.CARD_W
    local y = topY + 6 - scrollY
    local st = session.status
    local connected = st.connected or crsf.hasTelemetry
    local rqly = sensorNum("RQly")
    local r1 = sensorNum("1RSS")
    local r2 = sensorNum("2RSS")
    local tpwr = sensorNum("TPWR")
    local rxbt = sensorNum("RxBt")

    -- 1. Link Status Card (80px)
    local h1 = 80
    if y + h1 > topY and y < bottomY then
        local stCol = T.ELRS_RED
        local stLbl = "HORS LIGNE"
        if st.modelMismatch then
            stCol = T.ELRS_AMBER
            stLbl = "MISMATCH"
        elseif connected then
            stCol = T.ELRS_GREEN
            stLbl = "CONNECTE"
        end
        T.card(x, y, cw, h1, stCol)
        T.text(x + 12, y + 5, session.deviceName or "MODULE EXPRESSLRS", T.ELRS_CYAN, T.FL_SML)
        T.badge(x + cw - 88, y + 4, 80, 17, stLbl, stCol, T.TXT_DARK, T.FL_SML)

        local rssiVal = "---"
        if r1 and r1 < 0 then
            if r2 and r2 < 0 then
                rssiVal = tostring(r1) .. "/" .. tostring(r2)
            else
                rssiVal = tostring(r1) .. "dBm"
            end
        end

        local tw = math.floor((cw - 20 - 12) / 4)
        local tiles = {
            { lbl = "LQ",     col = T.lqColor(rqly), val = rqly and (rqly .. "%") or "---" },
            { lbl = "RSSI",   col = T.ELRS_CYAN,     val = rssiVal },
            { lbl = "TX PWR", col = T.ELRS_AMBER,    val = tpwr and (tpwr .. "mW") or "---" },
            { lbl = "BATT",   col = T.ELRS_GREEN,    val = (rxbt and rxbt > 0.5) and string.format("%.2fV", rxbt) or "---" },
        }
        for i = 1, 4 do
            local tx = x + 10 + (i - 1) * (tw + 4)
            T.fill(tx, y + 25, tw, 47, T.BG_CARD_ALT)
            T.frame(tx, y + 25, tw, 47, T.BORDER, 1)
            T.text(tx + math.floor(tw / 2), y + 29, tiles[i].lbl, tiles[i].col, bit32.bor(T.FL_SML, T.FL_CENTER))
            T.text(tx + math.floor(tw / 2), y + 47, tiles[i].val, T.TXT_MAIN,   bit32.bor(T.FL_BOLD, T.FL_CENTER))
        end
    end
    y = y + h1 + 6

    -- 2. Live LQ / RSSI Graph (84px)
    local h2 = 84
    if y + h2 > topY and y < bottomY then
        drawLinkGraph(x, y, cw, h2)
    end
    y = y + h2 + 6

    -- 3. Quick Access Buttons (2x2 large touch targets: total height = 270px <= 282px)
    local bw = math.floor((cw - 6) / 2)
    local bh = 38
    local shortcuts = {
        { lbl = "Parametres RF", col = T.ELRS_BLUE,   fn = function() goRootParams(true) end },
        { lbl = "VTX Admin",     col = T.ELRS_PURPLE, fn = function() openNamedFolder("VTX") end },
        { lbl = "WiFi TX/RX",    col = T.ELRS_CYAN,   fn = openWifi },
        { lbl = "Bind",          col = T.ELRS_RED,    fn = function() if not execNamedCommand("Bind", true) then goRootParams(true) end end },
    }
    for r = 0, 1 do
        if y + bh > topY and y < bottomY then
            for c = 0, 1 do
                local sc = shortcuts[r * 2 + c + 1]
                local bx = x + c * (bw + 6)
                T.button(bx, y, bw, bh, sc.lbl, T.BG_CARD_ALT, T.BORDER_HI, T.TXT_MAIN, sc.col, T.FL_BOLD)
                addHit(bx, y, bw, bh, sc.fn, 1)
            end
        end
        y = y + bh + 6
    end

    local totalH = (y + scrollY) - topY
    maxScroll = math.max(0, totalH - (bottomY - topY))
    if scrollY > maxScroll then scrollY = maxScroll end
end

local function drawDevicesPage(x, topY, bottomY)
    local cw = T.CARD_W
    local y = topY + 6 - scrollY

    if y + 22 > topY and y < bottomY then
        T.fill(x, y + 3, 4, 14, T.ELRS_BLUE)
        T.text(x + 10, y + 3, "APPAREILS CRSF DETECTES", T.ELRS_BLUE, T.FL_SML)
    end
    y = y + 24

    if #session.devices == 0 then
        T.card(x, y, cw, 56, T.ELRS_AMBER)
        T.text(x + math.floor(cw / 2), y + 20, "Recherche d'appareils CRSF...", T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_CENTER))
        maxScroll = 0
        return
    end

    for i = 1, #session.devices do
        local dev = session.devices[i]
        local bh = 44
        if y + bh > topY and y < bottomY then
            local isCur = (dev.id == session.deviceId)
            local col = isCur and T.ELRS_GREEN or T.ELRS_BLUE
            local tag = isCur and " (ACTIF)" or ""
            T.button(x, y, cw, bh, (dev.name or "CRSF") .. tag, isCur and T.BG_BTN_ACT or T.BG_CARD, isCur and T.ELRS_GREEN or T.BORDER_HI, T.TXT_MAIN, col, T.FL_BOLD)
            addHit(x, y, cw, bh, function()
                if dev.id == session.deviceId then
                    goRootParams()
                elseif App.switchDevice(dev.id) then
                    viewMode = "params"
                    scrollY = 0
                    focusIdx = 0
                end
            end, 1)
        end
        y = y + bh + 6
    end

    local totalH = (y + scrollY) - topY + 4
    maxScroll = math.max(0, totalH - (bottomY - topY))
    if scrollY > maxScroll then scrollY = maxScroll end
end

local function drawParamsPage(x, topY, bottomY)
    local cw = T.CARD_W
    local y = topY + 6 - scrollY
    local curFolder = Navigation.getCurrent()
    local fields = session:fieldsInFolder(curFolder)

    if #fields == 0 then
        T.card(x, topY + 20, cw, 64, T.ELRS_CYAN)
        T.text(x + math.floor(cw / 2), topY + 34, "Chargement des parametres ELRS...", T.ELRS_CYAN, bit32.bor(T.FL_BOLD, T.FL_CENTER))
        T.text(x + math.floor(cw / 2), topY + 56, "Interrogation CRSF en cours", T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_CENTER))
        maxScroll = 0
        return
    end

    for i = 1, #fields do
        local f = fields[i]
        if not f.hidden and f.name then
            local ft = f.type
            local col = T.fieldColor(f.name)
            local ch = 42

            if ft == C.FIELD_FOLDER then
                if y + ch > topY and y < bottomY then
                    T.card(x, y, cw, ch, col, T.BORDER_HI)
                    T.text(x + 12, y + 12, f.name, T.TXT_MAIN, T.FL_BOLD)
                    T.text(x + cw - 14, y + 12, ">", col, bit32.bor(T.FL_BOLD, T.FL_RIGHT))
                    addHit(x, y, cw, ch, function() activateField(f) end, 1)
                end
            elseif ft == C.FIELD_COMMAND then
                if y + ch > topY and y < bottomY then
                    T.button(x, y, cw, ch, "[ " .. f.name .. " ]", T.BG_CARD_ALT, col, T.TXT_MAIN, col, T.FL_BOLD)
                    addHit(x, y, cw, ch, function() activateField(f) end, 1)
                end
            elseif ft == C.FIELD_INFO or ft == C.FIELD_STRING then
                local ih = 36
                ch = ih
                if y + ih > topY and y < bottomY then
                    T.card(x, y, cw, ih, T.ELRS_SLATE, T.BORDER)
                    T.text(x + 11, y + 10, f.name, T.TXT_MUTED, T.FL_SML)
                    T.text(x + cw - 10, y + 10, formatValue(f), T.TXT_MAIN, bit32.bor(T.FL_SML, T.FL_RIGHT))
                end
            else
                if y + ch > topY and y < bottomY then
                    local selected = (editField == f)
                    T.card(x, y, cw, ch, col, selected and T.ELRS_GREEN or T.BORDER)
                    if selected then T.frame(x, y, cw, ch, T.ELRS_GREEN, 2) end
                    T.text(x + 11, y + 12, f.name, f.disabled and T.TXT_MUTED or T.TXT_MAIN, T.FL_STD)

                    local vw = T.IS_NARROW and 104 or 126
                    local vx = x + cw - vw - 8
                    local vy = y + 5
                    local vh = 32

                    if isBooleanField(f) then
                        local isOn = (f.value == 1)
                        local bg = isOn and T.ELRS_GREEN or T.BG_TRACK
                        T.fill(vx + 28, vy + 2, vw - 28, vh - 4, bg)
                        T.frame(vx + 28, vy + 2, vw - 28, vh - 4, isOn and T.ELRS_GREEN or T.BORDER_HI, 1)
                        T.text(vx + 28 + math.floor((vw - 28) / 2), vy + 7, isOn and "ON" or "OFF", isOn and T.TXT_DARK or T.TXT_MUTED, bit32.bor(T.FL_BOLD, T.FL_CENTER))
                    else
                        T.fill(vx, vy, vw, vh, selected and T.BG_BTN_ACT or T.BG_BTN)
                        T.frame(vx, vy, vw, vh, selected and T.ELRS_GREEN or T.BORDER_HI, 1)
                        T.text(vx + math.floor(vw / 2), vy + 9, formatValue(f), f.disabled and T.TXT_MUTED or T.TXT_MAIN, bit32.bor(T.FL_SML, T.FL_CENTER))
                    end

                    if not f.disabled then
                        addHit(x, y, cw, ch, function() activateField(f) end, 1)
                    end
                end
            end
            y = y + ch + 5
        end
    end

    local totalH = (y + scrollY) - topY + 6
    maxScroll = math.max(0, totalH - (bottomY - topY))
    if scrollY > maxScroll then scrollY = maxScroll end
end

-- ============================================================================
-- Chrome: Header, Sidebar, Footer, Scrollbar
-- ============================================================================

local menuOpen = false
local function drawLangMenu()
    hitBoxes = {}
    local w, h = 260, 150
    local x, y = math.floor((T.W - w) / 2), math.floor((T.H - h) / 2)
    T.card(x, y, w, h, nil, T.BORDER_HI)
    local fr = T.gfx.lang == "fr"
    T.text(x + 12, y + 10, fr and "Parametres - Langue" or "Settings - Language", T.TXT_MAIN, T.FL_BOLD)
    local function item(iy, label, code)
        local on = T.gfx.lang == code
        T.button(x + 12, iy, w - 24, 34, label, on and T.BG_BTN_ACT or T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_BOLD)
        addHit(x + 12, iy, w - 24, 34, function() T.gfx.save(code); menuOpen = false end, 9)
    end
    item(y + 40, "English", "en")
    item(y + 80, "Francais", "fr")
    addHit(x + 12, y + 120, w - 24, 24, function() menuOpen = false end, 9)
    T.text(x + math.floor(w / 2), y + 124, fr and "Fermer" or "Close", T.TXT_MUTED, bit32.bor(T.FL_CENTER, T.FL_SML))
end

local function drawHeader()
    T.fill(0, 0, T.W, T.HEADER_H - 2, T.BG_HEADER)
    T.fill(0, T.HEADER_H - 2, T.W, 2, T.ELRS_GREEN)

    T.badge(6, 6, 42, 24, "ELRS", T.ELRS_GREEN, T.TXT_DARK, T.FL_BOLD)

    local title = "EXPRESSLRS"
    if viewMode == "devices" then
        title = "APPAREILS CRSF"
    elseif viewMode == "params" then
        if not Navigation.isAtRoot() then
            local top = Navigation.stack[#Navigation.stack]
            title = (top and top.name) or "DOSSIER"
        else
            title = session.deviceName or "MODULE TX"
        end
    end

    local st = session.status
    local sub = "v" .. tostring(VERSION)
    local subWarn = (st.flags and st.flags > C.ELRS_FLAGS_STATUS_MASK)
    if stickBlockedByThr then
        sub = "Baissez gaz (sticks bloques)"
        subWarn = true
    elseif st.flags and st.flags > C.ELRS_FLAGS_STATUS_MASK and st.warning and st.warning ~= "" then
        sub = st.warning
    elseif st.receivedPackets then
        sub = string.format("Pkt %u/%u | v%s", st.lostPackets or 0, st.receivedPackets or 0, tostring(VERSION))
    end
    local loaded, total = session:folderLoadProgress(Navigation.getCurrent())
    if not stickBlockedByThr and loaded and total and total > 0 and loaded < total then
        sub = string.format("Chargement %d%% (%d/%d)", math.floor(loaded * 100 / total), loaded, total)
    end

    T.text(54, 2,  title, T.TXT_MAIN,  T.FL_BOLD)
    T.text(54, 20, sub,   subWarn and T.ELRS_AMBER or T.TXT_MUTED, T.FL_SML)

    if (session:isWriting() or session:isLoading()) and not T.IS_NARROW then
        T.badge(T.W - 252, 7, 74, 22, "SYNC...", T.ELRS_AMBER, T.TXT_DARK, T.FL_SML)
    end

    local rqly = sensorNum("RQly")
    local connected = st.connected or crsf.hasTelemetry
    local telW = T.IS_NARROW and 70 or 86
    local telX = T.W - telW - 48
    local telCol = connected and T.lqColor(rqly or 100) or T.ELRS_RED
    local telTxt = connected and ("LQ " .. tostring(rqly or 100) .. "%") or "NO LINK"
    T.badge(telX, 6, telW, 24, telTxt, telCol, T.TXT_DARK, T.FL_BOLD)

    T.button(telX - 34, 6, 28, 24, "...", T.BG_BTN, T.BORDER, T.TXT_MUTED, nil, T.FL_SML)
    addHit(telX - 34, 6, 28, 24, function() menuOpen = true; focusIdx = 0 end, 2)

    local ex = T.W - 42
    local exLbl = (viewMode == "params" and not Navigation.isAtRoot()) and "<" or "X"
    T.button(ex, 4, 36, 28, exLbl, T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_BOLD)
    addHit(ex, 4, 36, 28, handleBack, 2, false)
end

local function drawSidebar()
    local items = {
        { id = "dash",     lbl = "Tableau",   col = T.ELRS_GREEN,  act = (viewMode == "dash"), fn = goDashboard },
        { id = "params",   lbl = "Module TX", col = T.ELRS_BLUE,   act = (viewMode == "params" and Navigation.isAtRoot() and session.deviceId == C.ADDRESS_TX), fn = function() goRootParams(true) end },
        { id = "power",    lbl = "TX Power",  col = T.ELRS_AMBER,  act = false, fn = function() openNamedFolder("Power") end },
        { id = "vtx",      lbl = "VTX Admin", col = T.ELRS_PURPLE, act = false, fn = function() openNamedFolder("VTX") end },
        { id = "wifi",     lbl = "WiFi",      col = T.ELRS_CYAN,   act = false, fn = openWifi },
        { id = "backpack", lbl = "Backpack",  col = T.ELRS_PURPLE, act = false, fn = function() openNamedFolder("Backpack") end },
        { id = "devices",  lbl = "Appareils", col = T.ELRS_BLUE,   act = (viewMode == "devices" or (viewMode == "params" and session.deviceId ~= C.ADDRESS_TX)), fn = goDevices },
        { id = "reload",   lbl = "Recharger", col = T.ELRS_SLATE,  act = false, fn = function() App.reloadAtRoot() end },
    }

    if viewMode == "params" and not Navigation.isAtRoot() then
        local top = Navigation.stack[#Navigation.stack]
        local up = string.upper((top and top.name) or "")
        for i = 3, 6 do
            if string.find(up, string.upper(items[i].id), 1, true) then
                items[i].act = true
            end
        end
    end

    if T.IS_NARROW then
        T.fill(0, T.HEADER_H, T.W, T.TOPTAB_H, T.BG_SIDEBAR)
        local topIds = { items[1], items[2], items[4], items[5], items[7] }
        local n = #topIds
        local tw = math.floor((T.W - 8) / n)
        for i = 1, n do
            local it = topIds[i]
            local bx = 4 + (i - 1) * tw
            T.fill(bx, T.HEADER_H + 2, tw - 2, T.TOPTAB_H - 4, it.act and T.BG_BTN_ACT or T.BG_CARD)
            if it.act then T.fill(bx, T.HEADER_H + T.TOPTAB_H - 4, tw - 2, 2, it.col) end
            T.text(bx + math.floor((tw - 2) / 2), T.HEADER_H + 9, string.sub(it.lbl, 1, 6), it.act and T.TXT_MAIN or T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_CENTER))
            addHit(bx, T.HEADER_H, tw - 2, T.TOPTAB_H, it.fn, 2)
        end
        return
    end

    local sideH = T.H - T.HEADER_H
    T.fill(0, T.HEADER_H, T.SIDEBAR_W, sideH, T.BG_SIDEBAR)
    T.fill(T.SIDEBAR_W - 1, T.HEADER_H, 1, sideH, T.BORDER)

    local n = #items
    local padTop = 4
    local gap = 3
    local btnH = math.min(34, math.floor((sideH - padTop * 2 - gap * (n - 1)) / n))

    for i = 1, n do
        local it = items[i]
        local by = T.HEADER_H + padTop + (i - 1) * (btnH + gap)
        T.fill(4, by, T.SIDEBAR_W - 9, btnH, it.act and T.BG_BTN_ACT or T.BG_CARD)
        T.frame(4, by, T.SIDEBAR_W - 9, btnH, it.act and it.col or T.BORDER, 1)
        T.fill(4, by + 1, 4, btnH - 2, it.act and it.col or T.BG_TRACK)
        T.text(13, by + math.floor((btnH - 17) / 2), it.lbl, it.act and T.TXT_MAIN or T.TXT_MUTED, it.act and T.FL_BOLD or T.FL_STD)
        addHit(2, by, T.SIDEBAR_W - 4, btnH, it.fn, 2)
    end
end

local function drawFooter()
    local fy = T.H - T.FOOTER_H
    T.fill(T.CONTENT_X, fy, T.CONTENT_W, T.FOOTER_H, T.BG_HEADER)
    T.fill(T.CONTENT_X, fy, T.CONTENT_W, 2, T.BORDER)

    local by = fy + 5
    local bh = 32
    local bx = T.CONTENT_X + 6

    local backLbl = Navigation.isAtRoot() and "Tableau" or "< Retour"
    T.button(bx, by, 92, bh, backLbl, T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_SML)
    addHit(bx, by, 92, bh, handleBack, 2)

    local nextX = bx + 98
    if maxScroll > 0 then
        T.button(nextX, by, 32, bh, "^", T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_BOLD)
        addHit(nextX, by, 32, bh, function() scrollY = math.max(0, scrollY - 80) end, 2, false)
        nextX = nextX + 36
        T.button(nextX, by, 32, bh, "v", T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_BOLD)
        addHit(nextX, by, 32, bh, function() scrollY = math.min(maxScroll, scrollY + 80) end, 2, false)
        nextX = nextX + 38
    end

    local rw = (T.W - 8) - nextX
    T.button(nextX, by, rw, bh, "Actualiser CRSF", T.BG_BTN, T.ELRS_CYAN, T.TXT_MAIN, T.ELRS_CYAN, T.FL_SML)
    addHit(nextX, by, rw, bh, function() App.reloadAtRoot() end, 2)
end

local function drawScrollbar(topY, bottomY)
    if maxScroll <= 0 then return end
    local trackH = bottomY - topY - 8
    if trackH < 20 then return end
    local sx = T.W - 7
    local sy = topY + 4
    T.fill(sx, sy, 4, trackH, T.BG_TRACK)
    local thumbH = math.max(18, math.floor(trackH * ((bottomY - topY) / (bottomY - topY + maxScroll))))
    local thumbY = sy + math.floor((trackH - thumbH) * (scrollY / maxScroll))
    T.fill(sx, thumbY, 4, thumbH, T.ELRS_GREEN)
end

-- ============================================================================
-- Overlays: Numeric Editor, Choice Grid, CRSF Commands, Alerts
-- ============================================================================

local function drawNumericEditor()
    local f = editField
    local ey = T.H - 134
    local eh = 134
    local ex = T.CONTENT_X + 2
    local ew = T.CONTENT_W - 4
    local col = (editMeta and editMeta.color) or T.ELRS_GREEN

    addHit(T.CONTENT_X, T.HEADER_H, T.CONTENT_W, ey - T.HEADER_H, function() closeEditor(false) end, 3, false)

    T.fill(ex, ey, ew, eh, T.BG_HEADER)
    T.frame(ex, ey, ew, eh, col, 2)
    T.fill(ex, ey, ew, 3, col)

    local lo = f.min or 0
    local hi = f.max or 255
    local cur = f.value or lo
    local big = math.max(1, math.floor((hi - lo) / 20))
    if big > 10 then big = 10 end

    T.text(ex + 10, ey + 9, (editMeta and editMeta.title) or "Reglage", col, T.FL_SML)
    T.text(ex + ew - 10, ey + 5, formatValue(f), T.TXT_MAIN, bit32.bor(T.FL_MID, T.FL_RIGHT))

    local slX, slY, slW, slH = ex + 10, ey + 34, ew - 20, 18
    local ratio = (hi > lo) and ((cur - lo) / (hi - lo)) or 0
    T.bar(slX, slY, slW, slH, ratio, col)
    T.frame(slX, slY, slW, slH, T.BORDER_HI, 1)
    addHit(slX, slY - 4, slW, slH + 8, function(tx)
        local r = (tx - slX) / slW
        if r < 0 then r = 0 elseif r > 1 then r = 1 end
        f.value = math.floor(lo + r * (hi - lo) + 0.5)
    end, 4, false, true)

    local by, bh, gap = ey + 58, 36, 6
    local bw = math.floor((ew - 20 - gap * 3) / 4)
    local btns = {
        { txt = "-" .. big, fn = function() stepNumeric(f, -big) end },
        { txt = "-",        fn = function() stepNumeric(f, -1) end },
        { txt = "+",        fn = function() stepNumeric(f, 1) end },
        { txt = "+" .. big, fn = function() stepNumeric(f, big) end },
    }
    for i = 1, 4 do
        local bx = ex + 10 + (i - 1) * (bw + gap)
        T.button(bx, by, bw, bh, btns[i].txt, T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_BOLD)
        addHit(bx, by, bw, bh, btns[i].fn, 4)
    end

    local okW = math.floor((ew - 26) / 2)
    T.button(ex + 10, ey + 98, okW, 30, "Annuler", T.BG_CARD, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_SML)
    addHit(ex + 10, ey + 98, okW, 30, function() closeEditor(false) end, 4)

    T.button(ex + 16 + okW, ey + 98, okW, 30, "APPLIQUER", T.ELRS_GREEN, T.ELRS_GREEN, T.TXT_DARK, nil, T.FL_BOLD)
    addHit(ex + 16 + okW, ey + 98, okW, 30, function() closeEditor(true) end, 4)
end

local function drawChoiceEditor()
    local f = editField
    local opts = {}
    if f.values then
        for i = 1, #f.values do
            if f.values[i] and f.values[i] ~= "" then
                opts[#opts + 1] = { val = i - 1, label = tostring(f.values[i]) }
            end
        end
    end

    local cols = (#opts <= 4) and 2 or ((#opts <= 15) and 3 or 4)
    local rows = math.ceil(#opts / cols)
    local btnH = (rows > 4) and 28 or 34
    local gap = (cols == 4) and 4 or 5
    local mw = math.min(358, T.CONTENT_W - 10)
    local mh = math.min(T.H - T.HEADER_H - 12, 42 + rows * (btnH + gap) + 36)
    local mx = T.CONTENT_X + math.floor((T.CONTENT_W - mw) / 2)
    local my = T.HEADER_H + math.floor((T.H - T.HEADER_H - mh) / 2)
    local col = (editMeta and editMeta.color) or T.ELRS_CYAN

    addHit(0, T.HEADER_H, T.W, T.H - T.HEADER_H, function() closeEditor(false) end, 3, false)

    T.fill(mx, my, mw, mh, T.BG_HEADER)
    T.frame(mx, my, mw, mh, col, 2)
    T.fill(mx, my, mw, 3, col)
    T.text(mx + math.floor(mw / 2), my + 9, (editMeta and editMeta.title) or "Choisir", col, bit32.bor(T.FL_BOLD, T.FL_CENTER))

    local bw = math.floor((mw - 20 - gap * (cols - 1)) / cols)
    for i = 1, #opts do
        local o = opts[i]
        local r = math.floor((i - 1) / cols)
        local c = (i - 1) % cols
        local bx = mx + 10 + c * (bw + gap)
        local by = my + 34 + r * (btnH + gap)
        if by + btnH <= my + mh - 36 then
            local isSel = (f.value == o.val)
            T.button(bx, by, bw, btnH, o.label, isSel and col or T.BG_BTN, isSel and col or T.BORDER_HI, isSel and T.TXT_DARK or T.TXT_MAIN, nil, T.FL_SML)
            addHit(bx, by, bw, btnH, function()
                f.value = o.val
                closeEditor(true)
            end, 4)
        end
    end

    T.button(mx + 10, my + mh - 32, mw - 20, 26, "Fermer", T.BG_CARD, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_SML)
    addHit(mx + 10, my + mh - 32, mw - 20, 26, function() closeEditor(false) end, 4)
end

local function drawCommandModal()
    local cmd = session.command
    if not cmd then return end
    local now = getTime()
    if now - lastSpinTS > 15 then
        lastSpinTS = now
        spinnerIdx = (spinnerIdx % 4) + 1
    end
    local spin = string.sub("|/-\\", spinnerIdx, spinnerIdx)

    local mw, mh = 340, 174
    local mx = math.floor((T.W - mw) / 2)
    local my = math.floor((T.H + T.HEADER_H - mh) / 2)
    local isConfirm = (cmd.status == C.CMD_ASKCONFIRM)
    local col = isConfirm and T.ELRS_AMBER or T.ELRS_CYAN

    T.fill(mx, my, mw, mh, T.BG_HEADER)
    T.frame(mx, my, mw, mh, col, 2)
    T.fill(mx, my, mw, 4, col)

    T.text(mx + math.floor(mw / 2), my + 14, cmd.name or "Commande ELRS", col, bit32.bor(T.FL_BOLD, T.FL_CENTER))
    local infoTxt = (cmd.info and cmd.info ~= "") and cmd.info or (isConfirm and "Confirmer cette action ?" or ("En cours... [" .. spin .. "]"))
    T.text(mx + math.floor(mw / 2), my + 56, infoTxt, T.TXT_MAIN, bit32.bor(T.FL_SML, T.FL_CENTER))

    -- Backdrop prevents taps from leaking through to buttons underneath
    addHit(0, T.HEADER_H, T.W, T.H - T.HEADER_H, function()
        if isConfirm then
            session:cancelCommand()
            focusIdx = 0
            lockAllSticks()
        end
    end, 4, false)

    if isConfirm then
        -- Left = Annuler (index 1, safe default), Right = Confirmer (index 2)
        local bw = math.floor((mw - 36) / 2)
        T.button(mx + 12, my + mh - 50, bw, 38, "Annuler", T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_BOLD)
        addHit(mx + 12, my + mh - 50, bw, 38, function()
            session:cancelCommand()
            focusIdx = 0
            lockAllSticks()
        end, 5)
        T.button(mx + 24 + bw, my + mh - 50, bw, 38, "Confirmer", T.ELRS_GREEN, T.ELRS_GREEN, T.TXT_DARK, nil, T.FL_BOLD)
        addHit(mx + 24 + bw, my + mh - 50, bw, 38, function()
            session:confirmCommand()
            focusIdx = 0
            lockAllSticks()
        end, 5)
    else
        T.button(mx + 20, my + mh - 50, mw - 40, 38, "Annuler / Fermer", T.BG_BTN, T.ELRS_RED, T.TXT_MAIN, T.ELRS_RED, T.FL_BOLD)
        addHit(mx + 20, my + mh - 50, mw - 40, 38, function()
            session:cancelCommand()
            focusIdx = 0
            lockAllSticks()
        end, 5)
    end
end

local function drawResultModal()
    local res = session.commandResult
    if not res then return end
    local mw, mh = 330, 154
    local mx = math.floor((T.W - mw) / 2)
    local my = math.floor((T.H + T.HEADER_H - mh) / 2)

    T.fill(mx, my, mw, mh, T.BG_HEADER)
    T.frame(mx, my, mw, mh, T.ELRS_GREEN, 2)
    T.fill(mx, my, mw, 4, T.ELRS_GREEN)

    T.text(mx + math.floor(mw / 2), my + 14, res.name or "Termine", T.ELRS_GREEN, bit32.bor(T.FL_BOLD, T.FL_CENTER))
    T.text(mx + math.floor(mw / 2), my + 52, res.info or "OK", T.TXT_MAIN, bit32.bor(T.FL_SML, T.FL_CENTER))

    addHit(0, T.HEADER_H, T.W, T.H - T.HEADER_H, function() session.commandResult = nil end, 4, false)
    T.button(mx + 40, my + mh - 48, mw - 80, 36, "OK", T.ELRS_GREEN, T.ELRS_GREEN, T.TXT_DARK, nil, T.FL_BOLD)
    addHit(mx + 40, my + mh - 48, mw - 80, 36, function() session.commandResult = nil end, 5)
end

local function drawAlertModal()
    local st = session.status
    if st.modelMismatch and not warningDismissedAt then
        local mw, mh = 356, 178
        local mx = math.floor((T.W - mw) / 2)
        local my = math.floor((T.H + T.HEADER_H - mh) / 2)
        T.fill(mx, my, mw, mh, T.BG_HEADER)
        T.frame(mx, my, mw, mh, T.ELRS_AMBER, 2)
        T.fill(mx, my, mw, 4, T.ELRS_AMBER)

        T.text(mx + math.floor(mw / 2), my + 12, "MODEL MISMATCH", T.ELRS_AMBER, bit32.bor(T.FL_BOLD, T.FL_CENTER))
        T.text(mx + math.floor(mw / 2), my + 42, "RX connecte mais Model ID different.", T.TXT_MAIN, bit32.bor(T.FL_SML, T.FL_CENTER))
        T.text(mx + math.floor(mw / 2), my + 62, "Basculez Model Match ou changez de modele.", T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_CENTER))

        addHit(0, T.HEADER_H, T.W, T.H - T.HEADER_H, function() end, 4, false)
        local bw = math.floor((mw - 36) / 2)
        T.button(mx + 12, my + mh - 50, bw, 38, "Continuer", T.ELRS_AMBER, T.ELRS_AMBER, T.TXT_DARK, nil, T.FL_BOLD)
        addHit(mx + 12, my + mh - 50, bw, 38, function() warningDismissedAt = getTime() end, 5)
        T.button(mx + 24 + bw, my + mh - 50, bw, 38, "Quitter", T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_BOLD)
        addHit(mx + 24 + bw, my + mh - 50, bw, 38, function() App.shouldExit = true end, 5)
        return true
    elseif st.criticalError then
        local mw, mh = 340, 160
        local mx = math.floor((T.W - mw) / 2)
        local my = math.floor((T.H + T.HEADER_H - mh) / 2)
        T.fill(mx, my, mw, mh, T.BG_HEADER)
        T.frame(mx, my, mw, mh, T.ELRS_RED, 2)
        T.fill(mx, my, mw, 4, T.ELRS_RED)
        T.text(mx + math.floor(mw / 2), my + 14, "ALERTE ELRS", T.ELRS_RED, bit32.bor(T.FL_BOLD, T.FL_CENTER))
        T.text(mx + math.floor(mw / 2), my + 52, st.warning or "Erreur critique", T.TXT_MAIN, bit32.bor(T.FL_SML, T.FL_CENTER))
        addHit(0, T.HEADER_H, T.W, T.H - T.HEADER_H, function() end, 4, false)
        T.button(mx + 50, my + mh - 48, mw - 100, 36, "Acquitter (OK)", T.ELRS_RED, T.ELRS_RED, T.TXT_DARK, nil, T.FL_BOLD)
        addHit(mx + 50, my + mh - 48, mw - 100, 36, function() session:suppressCriticalErrors() end, 5)
        return true
    end
    return false
end

local function drawConfirmActionModal()
    local pc = pendingConfirm
    if not pc then return end

    local mw = math.min(358, T.W - 20)
    local mh = 158
    local mx = math.floor((T.W - mw) / 2)
    local my = math.floor((T.H + T.HEADER_H - mh) / 2)
    local col = pc.color or T.ELRS_AMBER

    -- Backdrop tap cancels safely
    addHit(0, T.HEADER_H, T.W, T.H - T.HEADER_H, cancelPendingConfirm, 5, false)

    T.fill(mx, my, mw, mh, T.BG_HEADER)
    T.frame(mx, my, mw, mh, col, 2)
    T.fill(mx, my, mw, 4, col)

    T.text(mx + math.floor(mw / 2), my + 11, pc.title or "CONFIRMER MODIFICATION", col, bit32.bor(T.FL_BOLD, T.FL_CENTER))
    T.text(mx + math.floor(mw / 2), my + 36, pc.label or "", T.TXT_MAIN, bit32.bor(T.FL_BOLD, T.FL_CENTER))

    -- Highlighted Old --> New diff box
    T.fill(mx + 14, my + 60, mw - 28, 30, T.BG_CARD_ALT)
    T.frame(mx + 14, my + 60, mw - 28, 30, T.BORDER_HI, 1)
    T.text(mx + math.floor(mw / 2), my + 67, pc.detail or "", T.ELRS_AMBER, bit32.bor(T.FL_SML, T.FL_CENTER))

    local bw = math.floor((mw - 36) / 2)
    local by = my + mh - 48
    -- Left = Annuler (focusIdx 1 by default for safety), Right = CONFIRMER (focusIdx 2)
    T.button(mx + 12, by, bw, 38, "Annuler", T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_BOLD)
    addHit(mx + 12, by, bw, 38, cancelPendingConfirm, 6)

    T.button(mx + 24 + bw, by, bw, 38, pc.okText or "CONFIRMER", T.ELRS_GREEN, T.ELRS_GREEN, T.TXT_DARK, nil, T.FL_BOLD)
    addHit(mx + 24 + bw, by, bw, 38, acceptPendingConfirm, 6)
end

local function drawFocusRing()
    if focusIdx <= 0 then return end
    local list = focusableList()
    if #list == 0 then focusIdx = 0 return end
    if focusIdx > #list then focusIdx = #list end
    local b = list[focusIdx]
    T.frame(b.x, b.y, b.w, b.h, T.ELRS_GREEN, 2)
end

-- ============================================================================
-- Input Handling: Instant Touch + Full Rotary Wheel
-- ============================================================================

local function hasActiveAlert()
    local st = session.status
    return (st.modelMismatch and not warningDismissedAt) or st.criticalError
end

local function handleTouch(event, touchState)
    if event == 0 or event == nil then return end

    local tx = touchState and touchState.x or lastTouchX
    local ty = touchState and touchState.y or lastTouchY
    if touchState and touchState.x and touchState.y then
        lastTouchX = touchState.x
        lastTouchY = touchState.y
    end

    if event == EVT_TOUCH_FIRST then
        dragActive = true
        dragStartX = tx
        dragStartY = ty
        dragLastY = ty
        dragMoved = false
        tapHandled = false

        local minL = (maxScroll == 0) and 1 or 2
        if pendingConfirm then
            minL = 5
        elseif session.command or session.commandResult or hasActiveAlert() then
            minL = 4
        elseif editField then
            minL = 3
        end
        if dispatchTap(tx, ty, minL) then
            tapHandled = true
            lastTapTS = getTime()
        end

    elseif event == EVT_TOUCH_SLIDE then
        if editField and touchState and touchState.x and touchState.y then
            local sl = findHit(tx, ty, 4)
            if sl and sl.isSlider and sl.fn then
                sl.fn(tx, ty)
                tapHandled = true
                return
            end
        end
        if not tapHandled and touchState and touchState.y then
            if not dragActive then
                dragActive = true
                dragStartX = touchState.startX or tx
                dragStartY = touchState.startY or ty
                dragLastY = ty
            end
            local dy = ty - dragLastY
            dragLastY = ty
            if math.abs(ty - dragStartY) > 20 or math.abs(tx - dragStartX) > 20 then
                dragMoved = true
            end
            if not pendingConfirm and not editField and not session.command and not session.commandResult and not hasActiveAlert() and tx >= T.CONTENT_X and ty >= contentClipTop and ty <= contentClipBottom and maxScroll > 0 then
                scrollY = scrollY - dy
                if scrollY < 0 then scrollY = 0 end
                if scrollY > maxScroll then scrollY = maxScroll end
            end
        end

    elseif event == EVT_TOUCH_TAP or event == EVT_TOUCH_BREAK then
        local canFire = (not tapHandled and not dragMoved) or ((getTime() - lastTapTS) > 25 and not dragActive and not dragMoved)
        if canFire then
            if dispatchTap(tx, ty, 1) then
                tapHandled = true
                lastTapTS = getTime()
            end
        end
        if event == EVT_TOUCH_BREAK then
            dragActive = false
            dragMoved = false
        end
    end
end

-- Shared focus movement helper for both Rotary Wheel and Radio Sticks
local function stepFocus(delta)
    local list = focusableList()
    if #list == 0 then
        if maxScroll > 0 then
            scrollY = math.max(0, math.min(maxScroll, scrollY + delta * 40))
        end
        return
    end

    if focusIdx <= 0 then
        if delta > 0 then
            local firstContent = 1
            for i = 1, #list do
                if list[i].layer == 1 then
                    firstContent = i
                    break
                end
            end
            focusIdx = firstContent
        else
            focusIdx = #list
        end
    else
        local cur = list[focusIdx]
        if cur and cur.layer == 1 and maxScroll > 0 then
            local nxtIdx = (delta > 0) and (focusIdx + 1) or (focusIdx - 1)
            local nxt = list[nxtIdx]
            if delta > 0 and scrollY < maxScroll and (not nxt or nxt.layer ~= 1) then
                scrollY = math.min(maxScroll, scrollY + 52)
                return
            elseif delta < 0 and scrollY > 0 and (not nxt or nxt.layer ~= 1) then
                scrollY = math.max(0, scrollY - 52)
                return
            end
        end

        if delta > 0 then
            focusIdx = (focusIdx % #list) + 1
        else
            focusIdx = (focusIdx <= 1) and #list or (focusIdx - 1)
        end
    end

    local b = list[focusIdx]
    if b and b.layer == 1 and maxScroll > 0 then
        if b.y + b.h > contentClipBottom - 16 then
            scrollY = math.min(maxScroll, scrollY + (b.y + b.h - contentClipBottom) + 22)
        elseif b.y < contentClipTop + 16 then
            scrollY = math.max(0, scrollY - (contentClipTop - b.y) - 22)
        end
    end
end



local function handleKeys(event)
    if event == 0 or event == nil then return end
    if event == EVT_TOUCH_FIRST or event == EVT_TOUCH_BREAK or event == EVT_TOUCH_SLIDE or event == EVT_TOUCH_TAP then
        return
    end

    if pendingConfirm then
        local list = focusableList()
        if event == EVT_VIRTUAL_EXIT then
            cancelPendingConfirm()
        elseif (event == EVT_VIRTUAL_NEXT or event == EVT_VIRTUAL_NEXT_REPT) and #list > 0 then
            focusIdx = (focusIdx % #list) + 1
        elseif (event == EVT_VIRTUAL_PREV or event == EVT_VIRTUAL_PREV_REPT) and #list > 0 then
            focusIdx = (focusIdx <= 1) and #list or (focusIdx - 1)
        elseif event == EVT_VIRTUAL_ENTER and focusIdx >= 1 and list[focusIdx] then
            list[focusIdx].fn()
        end
        return
    end

    if session.command then
        local list = focusableList()
        if event == EVT_VIRTUAL_EXIT then
            session:cancelCommand()
            focusIdx = 0
            lockAllSticks()
        elseif session.command.status == C.CMD_ASKCONFIRM then
            if (event == EVT_VIRTUAL_NEXT or event == EVT_VIRTUAL_NEXT_REPT) and #list > 0 then
                focusIdx = (focusIdx % #list) + 1
            elseif (event == EVT_VIRTUAL_PREV or event == EVT_VIRTUAL_PREV_REPT) and #list > 0 then
                focusIdx = (focusIdx <= 1) and #list or (focusIdx - 1)
            elseif event == EVT_VIRTUAL_ENTER then
                if focusIdx >= 1 and list[focusIdx] then
                    list[focusIdx].fn()
                else
                    focusIdx = 1
                end
            end
        end
        return
    end

    if session.commandResult then
        if event == EVT_VIRTUAL_ENTER or event == EVT_VIRTUAL_EXIT then
            session.commandResult = nil
        end
        return
    end

    if hasActiveAlert() then
        local list = focusableList()
        if event == EVT_VIRTUAL_EXIT then
            if session.status.modelMismatch then warningDismissedAt = getTime()
            elseif session.status.criticalError then session:suppressCriticalErrors() end
        elseif event == EVT_VIRTUAL_ENTER then
            if focusIdx >= 1 and list[focusIdx] then
                list[focusIdx].fn()
            elseif session.status.modelMismatch then
                warningDismissedAt = getTime()
            elseif session.status.criticalError then
                session:suppressCriticalErrors()
            end
        elseif (event == EVT_VIRTUAL_NEXT or event == EVT_VIRTUAL_NEXT_REPT) and #list > 0 then
            focusIdx = (focusIdx % #list) + 1
        elseif (event == EVT_VIRTUAL_PREV or event == EVT_VIRTUAL_PREV_REPT) and #list > 0 then
            focusIdx = (focusIdx <= 1) and #list or (focusIdx - 1)
        end
        return
    end

    if editField then
        if editMeta and editMeta.mode == "choice" then
            local list = focusableList()
            if event == EVT_VIRTUAL_EXIT then
                closeEditor(false)
            elseif (event == EVT_VIRTUAL_NEXT or event == EVT_VIRTUAL_NEXT_REPT) and #list > 0 then
                focusIdx = (focusIdx % #list) + 1
            elseif (event == EVT_VIRTUAL_PREV or event == EVT_VIRTUAL_PREV_REPT) and #list > 0 then
                focusIdx = (focusIdx <= 1) and #list or (focusIdx - 1)
            elseif event == EVT_VIRTUAL_ENTER and focusIdx >= 1 and list[focusIdx] then
                list[focusIdx].fn()
            end
        else
            if event == EVT_VIRTUAL_EXIT then
                closeEditor(false)
            elseif event == EVT_VIRTUAL_ENTER then
                closeEditor(true)
            elseif event == EVT_VIRTUAL_INC or event == EVT_VIRTUAL_INC_REPT or event == EVT_VIRTUAL_NEXT or event == EVT_VIRTUAL_NEXT_REPT then
                stepNumeric(editField, 1)
            elseif event == EVT_VIRTUAL_DEC or event == EVT_VIRTUAL_DEC_REPT or event == EVT_VIRTUAL_PREV or event == EVT_VIRTUAL_PREV_REPT then
                stepNumeric(editField, -1)
            end
        end
        return
    end

    if event == EVT_VIRTUAL_EXIT then
        if focusIdx > 0 then
            focusIdx = 0
        else
            handleBack()
        end
    elseif event == EVT_VIRTUAL_NEXT or event == EVT_VIRTUAL_NEXT_REPT then
        stepFocus(1)
    elseif event == EVT_VIRTUAL_PREV or event == EVT_VIRTUAL_PREV_REPT then
        stepFocus(-1)
    elseif event == EVT_VIRTUAL_ENTER then
        local list = focusableList()
        if focusIdx >= 1 and list[focusIdx] then
            list[focusIdx].fn()
        end
    elseif event == EVT_VIRTUAL_PREV_PAGE then
        stepSidebarSection(-1)
        killEvents(event)
    elseif event == EVT_VIRTUAL_NEXT_PAGE then
        stepSidebarSection(1)
    end
end

-- Radio Stick Navigation (Pitch=Up/Down, Roll=Enter/Back or -/+ in editor, Yaw=Sections or OK/Cancel)
local function handleSticks()
    -- Safety guard 1: never navigate by sticks if ELRS status reports armed (bit 3 = 0x08)
    if session.status and bit32.btest(session.status.flags or 0, 8) then
        stickBlockedByThr = false
        return
    end

    local now = getTime()
    if not stickInitTS then
        stickInitTS = now
        lockAllSticks()
        return
    end
    if (now - stickInitTS) < 25 then
        return
    end

    -- Safety guard 2: throttle MUST be low (<= -600) so moving sticks never triggers
    -- Betaflight's native High-Throttle stick commands (Acc Calibration / Acc Trim on the FC!)
    local thrVal = readStick("thr")
    if thrVal > -600 then
        stickBlockedByThr = true
        lockAllSticks()
        return
    end
    stickBlockedByThr = false

    -- Safety guard 3: ignore simultaneous multi-axis stick combos (prevents Betaflight
    -- Gyro Calibration or PID Profile switching while the craft is powered & disarmed)
    local activeAxes = 0
    if math.abs(readStick("ele")) >= STICK_REL then activeAxes = activeAxes + 1 end
    if math.abs(readStick("ail")) >= STICK_REL then activeAxes = activeAxes + 1 end
    if math.abs(readStick("rud")) >= STICK_REL then activeAxes = activeAxes + 1 end
    if activeAxes > 1 then
        lockAllSticks()
        return
    end

    -- 0. User Confirmation Modal (every parameter edit & command)
    if pendingConfirm then
        local list = focusableList()
        local ele = pollStickAxis("ele", true, false)
        local ail = pollStickAxis("ail", false, false)
        local rud = pollStickAxis("rud", false, false)
        if ele ~= 0 and #list > 0 then
            if ele < 0 then
                focusIdx = (focusIdx % #list) + 1
            else
                focusIdx = (focusIdx <= 1) and #list or (focusIdx - 1)
            end
        elseif ail > 0 or rud > 0 then
            if focusIdx >= 1 and list[focusIdx] then
                list[focusIdx].fn()
            else
                cancelPendingConfirm()
            end
        elseif ail < 0 or rud < 0 then
            cancelPendingConfirm()
        end
        return
    end

    -- 1. Active CRSF Command modal (Bind, WiFi, etc.)
    --    Safe behavior: focusIdx defaults to 1 (Annuler); NEVER auto-confirms!
    if session.command then
        local list = focusableList()
        local ele = pollStickAxis("ele", true, false)
        local ail = pollStickAxis("ail", false, false)
        local rud = pollStickAxis("rud", false, false)
        if session.command.status == C.CMD_ASKCONFIRM then
            if ele ~= 0 and #list > 0 then
                if ele < 0 then
                    focusIdx = (focusIdx % #list) + 1
                else
                    focusIdx = (focusIdx <= 1) and #list or (focusIdx - 1)
                end
            elseif ail > 0 or rud > 0 then
                if focusIdx >= 1 and list[focusIdx] then
                    list[focusIdx].fn()
                else
                    session:cancelCommand()
                    focusIdx = 0
                    lockAllSticks()
                end
            elseif ail < 0 or rud < 0 then
                session:cancelCommand()
                focusIdx = 0
                lockAllSticks()
            end
        elseif ail < 0 or rud < 0 then
            session:cancelCommand()
            focusIdx = 0
            lockAllSticks()
        end
        return
    end

    -- 2. Command result popup
    if session.commandResult then
        local ail = pollStickAxis("ail", false, false)
        local rud = pollStickAxis("rud", false, false)
        if ail ~= 0 or rud ~= 0 then
            session.commandResult = nil
            lockAllSticks()
        end
        return
    end

    -- 3. Alert modal (Model Mismatch / Critical error)
    if hasActiveAlert() then
        local list = focusableList()
        local ele = pollStickAxis("ele", true, false)
        local ail = pollStickAxis("ail", false, false)
        local rud = pollStickAxis("rud", false, false)
        if ele ~= 0 and #list > 0 then
            if ele < 0 then
                focusIdx = (focusIdx % #list) + 1
            else
                focusIdx = (focusIdx <= 1) and #list or (focusIdx - 1)
            end
        elseif ail > 0 or rud > 0 then
            if focusIdx >= 1 and list[focusIdx] then
                list[focusIdx].fn()
            elseif session.status.modelMismatch then
                warningDismissedAt = getTime()
            elseif session.status.criticalError then
                session:suppressCriticalErrors()
            end
            focusIdx = 0
            lockAllSticks()
        elseif ail < 0 or rud < 0 then
            if session.status.modelMismatch then
                warningDismissedAt = getTime()
            elseif session.status.criticalError then
                session:suppressCriticalErrors()
            end
            focusIdx = 0
            lockAllSticks()
        end
        return
    end

    -- 4. Active Field Editor (Choice Grid or Numeric)
    if editField then
        if editMeta and editMeta.mode == "choice" then
            local list = focusableList()
            local ele = pollStickAxis("ele", true, false)
            local ail = pollStickAxis("ail", false, false)
            local rud = pollStickAxis("rud", false, false)
            if ele ~= 0 and #list > 0 then
                if ele < 0 then
                    focusIdx = (focusIdx % #list) + 1
                else
                    focusIdx = (focusIdx <= 1) and #list or (focusIdx - 1)
                end
            elseif ail > 0 or rud > 0 then
                if focusIdx >= 1 and list[focusIdx] then
                    list[focusIdx].fn()
                    lockAllSticks()
                elseif #list > 0 then
                    focusIdx = 1
                end
            elseif ail < 0 or rud < 0 then
                closeEditor(false)
            end
        else
            -- Numeric editor: Roll = fine -/+, Pitch = big -/+, Yaw Right = Apply, Yaw Left = Cancel
            local ail = pollStickAxis("ail", true, true)
            local ele = pollStickAxis("ele", true, false)
            local rud = pollStickAxis("rud", false, false)
            if ail ~= 0 then
                stepNumeric(editField, ail)
            elseif ele ~= 0 then
                local lo = editField.min or 0
                local hi = editField.max or 255
                local big = math.max(1, math.floor((hi - lo) / 20))
                if big > 10 then big = 10 end
                stepNumeric(editField, ele * big)
            elseif rud > 0 then
                closeEditor(true)
            elseif rud < 0 then
                closeEditor(false)
            end
        end
        return
    end

    -- 5. Normal Menu / Parameters Navigation
    local ele = pollStickAxis("ele", true, false)
    local ail = pollStickAxis("ail", false, false)
    local rud = pollStickAxis("rud", false, false)

    if ele < 0 then
        stepFocus(1)
    elseif ele > 0 then
        stepFocus(-1)
    elseif ail > 0 then
        local list = focusableList()
        if focusIdx >= 1 and list[focusIdx] then
            list[focusIdx].fn()
            lockAllSticks()
        elseif #list > 0 then
            stepFocus(1)
        end
    elseif ail < 0 then
        if focusIdx > 0 then
            focusIdx = 0
        elseif viewMode ~= "dash" then
            handleBack()
            lockAllSticks()
        end
    elseif rud > 0 then
        stepSidebarSection(1)
    elseif rud < 0 then
        stepSidebarSection(-1)
    end
end

-- ============================================================================
-- Main Frame Loop
-- ============================================================================

function UI.render(event, touchState)
    if warningDismissedAt and (getTime() - warningDismissedAt) > 6000 then
        warningDismissedAt = nil
    end

    sampleLinkHistory()
    touchState = T.gfx.touch(touchState)
    if menuOpen then
        lockAllSticks()
        if event == EVT_VIRTUAL_EXIT then
            menuOpen = false
        elseif event == EVT_VIRTUAL_NEXT or event == EVT_VIRTUAL_NEXT_REPT
            or event == EVT_VIRTUAL_PREV or event == EVT_VIRTUAL_PREV_REPT then
            -- wheel only moves the focus; ENTER applies
            local list = focusableList()
            local step = (event == EVT_VIRTUAL_NEXT or event == EVT_VIRTUAL_NEXT_REPT) and 1 or -1
            if #list > 0 then
                if focusIdx < 1 then focusIdx = (step == 1) and 1 or #list
                else focusIdx = (focusIdx - 1 + step) % #list + 1 end
            end
        elseif event == EVT_VIRTUAL_ENTER then
            local b = focusableList()[focusIdx]
            if b then b.fn() else menuOpen = false end
            focusIdx = 0
        else
            handleTouch(event, touchState)
        end
    else
        handleTouch(event, touchState)
        handleKeys(event)
        handleSticks()
    end

    hitBoxes = {}
    T.fill(0, 0, T.W, T.H, T.BG_APP)

    local hasFooter = (viewMode ~= "dash")
    contentClipTop = T.HEADER_H + T.TOPTAB_H
    contentClipBottom = T.H - (hasFooter and T.FOOTER_H or 0)

    local cx = T.CONTENT_X + T.PAD_L
    if viewMode == "dash" then
        drawDashboard(cx, contentClipTop, contentClipBottom)
    elseif viewMode == "devices" then
        drawDevicesPage(cx, contentClipTop, contentClipBottom)
    else
        drawParamsPage(cx, contentClipTop, contentClipBottom)
    end
    drawScrollbar(contentClipTop, contentClipBottom)

    if hasFooter then
        drawFooter()
    end
    drawSidebar()
    drawHeader()

    local isAskConfirm = (session.command ~= nil and session.command.status == C.CMD_ASKCONFIRM)
    if isAskConfirm and not wasCmdAskConfirm then
        focusIdx = 1
        lockAllSticks()
    end
    wasCmdAskConfirm = isAskConfirm

    if session.command then
        drawCommandModal()
    elseif session.commandResult then
        drawResultModal()
    elseif not drawAlertModal() and editField then
        if editMeta and editMeta.mode == "choice" then
            drawChoiceEditor()
        else
            drawNumericEditor()
        end
    end

    if pendingConfirm then
        drawConfirmActionModal()
    end

    if menuOpen then drawLangMenu() end
    drawFocusRing()
end

return UI
