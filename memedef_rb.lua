-- Meme Defense - Cloud Rollback (standalone, no key, no external server)
-- Potassium. Run in Lobby.
-- Freeze = profile memory gets invalid UTF-8 -> autosave fails.
-- Rollback = rejoin same server -> old cloud loads back.
-- Save = clear invalid value -> autosave writes current profile.

local CONFIG = {
    key        = "pinnedEvolution",  -- string setting, default ""
    bad        = "\255\254",          -- never valid UTF-8
    clean      = "",
    lobbyPlace = 84239731451245,
    freezeWait = 3.0,
    cleanWait  = 3.0,
}

local RS      = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local TPS     = game:GetService("TeleportService")
local LP      = Players.LocalPlayer

local STATE = "clean"    -- clean | frozen | busy
local LOG   = {}
local ui    = {}

local function log(msg)
    table.insert(LOG, 1, os.date("%H:%M:%S") .. "  " .. tostring(msg))
    while #LOG > 8 do table.remove(LOG) end
    if ui.log then ui.log.Text = table.concat(LOG, "\n") end
    pcall(print, "[MD-RB] " .. tostring(msg))
end

local function reqAt(...)
    local cur = RS
    for i = 1, select("#", ...) do
        if not cur then return nil end
        local name = select(i, ...)
        cur = cur:FindFirstChild(name)
    end
    if not cur then return nil end
    local ok, m = pcall(require, cur)
    if ok and type(m) == "table" then return m end
    return nil
end

local function inLobby()
    return game.PlaceId == CONFIG.lobbyPlace
end

local function profile()
    local s
    if inLobby() then
        s = reqAt("Lobby", "Shared", "UI", "Stores", "Store")
    else
        s = reqAt("Shared", "UI", "Stores", "UIStore")
    end
    if not s or type(s.getData) ~= "function" then return nil end
    local ok, d = pcall(s.getData)
    if ok and type(d) == "table" then return d end
    return nil
end

local function utf8ok(s)
    if type(s) ~= "string" then return true end
    if utf8 and utf8.len then return utf8.len(s) ~= nil end
    return true
end

local function scanBad(t, depth, seen)
    if type(t) ~= "table" or depth > 6 then return nil end
    if seen[t] then return nil end
    seen[t] = true
    for k, v in pairs(t) do
        if not utf8ok(k) then return tostring(k) end
        if type(v) == "string" then
            if not utf8ok(v) then return v end
        elseif type(v) == "table" then
            local hit = scanBad(v, depth + 1, seen)
            if hit then return hit end
        end
    end
    return nil
end

local function isFrozen()
    local p = profile()
    if not p then return false end
    return scanBad(p, 0, {}) ~= nil
end

local function settingsEv()
    local ev = reqAt("Shared", "Events", "settings")
    if ev and ev.adjust and type(ev.adjust.FireServer) == "function" then return ev.adjust end
    return nil
end

local function fireSetting(v)
    local ev = settingsEv()
    if not ev then return false end
    pcall(function() ev:FireServer(CONFIG.key, v) end)
    return true
end

local SRC_FILE = "memedef_rb.lua"

local function armReexec()
    if type(readfile) ~= "function" then return false end
    local ok, s = pcall(readfile, SRC_FILE)
    if not ok or type(s) ~= "string" or #s < 500 then return false end
    local q = (type(queue_on_teleport) == "function" and queue_on_teleport)
        or (type(syn) == "table" and syn.queue_on_teleport)
        or (type(fluxus) == "table" and fluxus.queue_on_teleport)
    if type(q) ~= "function" then return false end
    pcall(q, 'task.wait(1.5) loadstring(readfile("' .. SRC_FILE .. '"))()')
    return true
end

local function freeze()
    if not inLobby() then log("зайди в лобби"); return false end
    if isFrozen() then STATE = "frozen"; return true end
    if not profile() then log("профиль ещё не загружен"); return false end
    if not settingsEv() then log("нет settings.adjust"); return false end
    fireSetting(CONFIG.bad)
    local t0 = os.clock()
    repeat task.wait(0.05) until os.clock() - t0 > CONFIG.freezeWait or isFrozen()
    if isFrozen() then
        STATE = "frozen"
        log("FROZEN - сохранение не пройдёт")
        return true
    end
    log("сервер не принял freeze")
    return false
end

local function unfreeze()
    if not isFrozen() then STATE = "clean"; return true end
    fireSetting(CONFIG.clean)
    local t0 = os.clock()
    repeat task.wait(0.05) until os.clock() - t0 > CONFIG.cleanWait or not isFrozen()
    if isFrozen() then
        fireSetting(CONFIG.clean)
        task.wait(0.6)
    end
    if not isFrozen() then
        STATE = "clean"
        log("CLEAN - идёт автосейв")
        return true
    end
    log("всё ещё frozen - повтори Save")
    return false
end

local function rollback()
    if not inLobby() then log("rollback только в лобби"); return end
    if not isFrozen() then log("сначала Freeze"); return end
    local q = armReexec()
    log(q and "rejoin: меню вернётся само" or "rejoin: запусти скрипт снова")
    pcall(TPS.TeleportToPlaceInstance, TPS, CONFIG.lobbyPlace, game.JobId, LP)
end

-- ============ UI ============
local parent = (gethui and gethui()) or game:GetService("CoreGui")
local old = parent:FindFirstChild("MD_Rollback")
if old then old:Destroy() end

local gui = Instance.new("ScreenGui")
gui.Name = "MD_Rollback"
gui.ResetOnSpawn = false
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
gui.Parent = parent

local win = Instance.new("Frame")
win.Size = UDim2.fromOffset(300, 292)
win.Position = UDim2.new(0.5, -150, 0.5, -146)
win.BackgroundColor3 = Color3.fromRGB(18, 19, 24)
win.BorderSizePixel = 0
win.Active = true
win.Draggable = true
win.Parent = gui
ui.win = win

local title = Instance.new("TextLabel")
title.Size = UDim2.new(1, -16, 0, 34)
title.Position = UDim2.fromOffset(12, 2)
title.BackgroundTransparency = 1
title.Text = "Meme Defense  |  Rollback"
title.TextColor3 = Color3.fromRGB(235, 235, 240)
title.Font = Enum.Font.GothamBold
title.TextSize = 15
title.TextXAlignment = Enum.TextXAlignment.Left
title.Parent = win

local status = Instance.new("TextLabel")
status.Size = UDim2.new(1, -24, 0, 18)
status.Position = UDim2.fromOffset(12, 34)
status.BackgroundTransparency = 1
status.Text = "clean"
status.TextColor3 = Color3.fromRGB(140, 200, 150)
status.Font = Enum.Font.Code
status.TextSize = 13
status.TextXAlignment = Enum.TextXAlignment.Left
status.Parent = win
ui.status = status

local function setState(s, text, col)
    STATE = s
    if ui.status then
        ui.status.Text = text or s
        ui.status.TextColor3 = col or Color3.fromRGB(140, 200, 150)
    end
end

local busy = false

local function button(text, y, col, fn)
    local b = Instance.new("TextButton")
    b.Size = UDim2.new(1, -24, 0, 34)
    b.Position = UDim2.fromOffset(12, y)
    b.BackgroundColor3 = col
    b.BorderSizePixel = 0
    b.Text = text
    b.TextColor3 = Color3.fromRGB(15, 15, 18)
    b.Font = Enum.Font.GothamBold
    b.TextSize = 14
    b.AutoButtonColor = true
    b.Parent = win
    b.MouseButton1Click:Connect(function()
        if busy then return end
        busy = true
        task.spawn(function()
            local ok, err = xpcall(fn, function(e) return tostring(e) .. " @ " .. tostring(debug.traceback("", 2)):gsub("\n", " | "):sub(1, 140) end)
            if not ok then log("err: " .. tostring(err)) end
            busy = false
        end)
    end)
    return b
end

button("FREEZE  (заморозить сейв)", 58, Color3.fromRGB(250, 205, 90), function()
    setState(STATE, "freezing...", Color3.fromRGB(250, 205, 90))
    if freeze() then
        setState("frozen", "FROZEN - игра не сохраняется", Color3.fromRGB(250, 205, 90))
    else
        setState(isFrozen() and "frozen" or "clean", isFrozen() and "FROZEN" or "clean", Color3.fromRGB(140, 200, 150))
    end
end)

button("SAVE  (оставить как есть)", 98, Color3.fromRGB(120, 220, 140), function()
    setState(STATE, "saving...", Color3.fromRGB(120, 220, 140))
    if unfreeze() then
        setState("clean", "SAVED - изменения ушли в облако", Color3.fromRGB(120, 220, 140))
    end
end)

button("ROLLBACK  (вернуть сейв)", 138, Color3.fromRGB(240, 110, 110), function()
    rollback()
end)

local logLabel = Instance.new("TextLabel")
logLabel.Size = UDim2.new(1, -24, 0, 100)
logLabel.Position = UDim2.fromOffset(12, 184)
logLabel.BackgroundColor3 = Color3.fromRGB(12, 13, 17)
logLabel.BorderSizePixel = 0
logLabel.Text = ""
logLabel.TextColor3 = Color3.fromRGB(150, 155, 168)
logLabel.Font = Enum.Font.Code
logLabel.TextSize = 11
logLabel.TextXAlignment = Enum.TextXAlignment.Left
logLabel.TextYAlignment = Enum.TextYAlignment.Top
logLabel.TextWrapped = true
logLabel.Parent = win
ui.log = logLabel

win.Size = UDim2.fromOffset(300, 296)

getgenv().MDRollback = {
    freeze   = freeze,
    save     = unfreeze,
    rollback = rollback,
    frozen   = isFrozen,
    config   = CONFIG,
}

task.spawn(function()
    task.wait(0.4)
    if isFrozen() then
        setState("frozen", "FROZEN - игра не сохраняется", Color3.fromRGB(250, 205, 90))
    else
        setState("clean", "clean - автосейв активен", Color3.fromRGB(140, 200, 150))
    end
    log("готов. ключ заморозки: " .. CONFIG.key)
    if not profile() then log("профиль пока не виден - подожди загрузки") end
end)
