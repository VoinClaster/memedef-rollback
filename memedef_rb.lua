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
    autoTeleport = true,   -- rollback сам кидает на другой сервер (на слабых сетях возможен чёрный экран - тогда выйди/зайди руками)
}

local RS      = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local TPS     = game:GetService("TeleportService")
local LP      = Players.LocalPlayer

local STATE = "clean"    -- clean | frozen | busy
local LOG   = {}
local ui    = {}
local setState   -- assigned in the UI section

local autoActive = false
local traitAutoActive = false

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
        or (type(queueonteleport) == "function" and queueonteleport)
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

local rollbackBusy = false

-- sameServer=false -> переход в другой сервер лобби (без чёрного экрана same-instance глюка)
local function pickOtherServer()
    local ok, body = pcall(game.HttpGet, game, "https://games.roblox.com/v1/games/" .. tostring(CONFIG.lobbyPlace) .. "/servers/Public?limit=100&sortOrder=Desc")
    if not ok or type(body) ~= "string" or #body < 2 then return nil end
    local hs = game:GetService("HttpService")
    local ok2, data = pcall(hs.JSONDecode, hs, body)
    if not ok2 or type(data) ~= "table" or type(data.data) ~= "table" then return nil end
    local pick = {}
    for _, s in ipairs(data.data) do
        if type(s) == "table" and type(s.id) == "string" and s.id ~= game.JobId
            and (tonumber(s.playing) or 0) < ((tonumber(s.maxPlayers) or 0) - 1) then
            pick[#pick + 1] = s.id
        end
    end
    if #pick == 0 then return nil end
    return pick[math.random(1, #pick)]
end

local function rejoinTeleport(sameServer)
    if sameServer and type(TPS.TeleportToPlaceInstance) == "function" then
        local ok, err = pcall(TPS.TeleportToPlaceInstance, TPS, CONFIG.lobbyPlace, game.JobId, LP)
        if ok then return true end
        log("teleport error: " .. tostring(err))
        return false
    end
    local jid = pickOtherServer()
    if jid and type(TPS.TeleportToPlaceInstance) == "function" then
        log("реджойн на другой сервер: " .. string.sub(jid, 1, 8))
        local ok, err = pcall(TPS.TeleportToPlaceInstance, TPS, CONFIG.lobbyPlace, jid, LP)
        if ok then return true end
        log("teleport error: " .. tostring(err))
    end
    local ok, err = pcall(TPS.Teleport, TPS, CONFIG.lobbyPlace, LP)
    if ok then return true end
    log("teleport error: " .. tostring(err))
    return false
end

local function rollback()
    if not inLobby() then log("rollback только в лобби"); return end
    if not isFrozen() then log("сначала Freeze"); return end
    if rollbackBusy then log("rejoin уже идёт..."); return end
    if not CONFIG.autoTeleport then
        autoActive = false
        traitAutoActive = false
        if ui.autoBtn then ui.autoBtn.Text = "AUTO ROLL: OFF" end
            if ui.traitStartBtn then ui.traitStartBtn.Text = "СТАРТ" end
        setState("manual", "ROLLBACK: ВЫЙДИ И ЗАЙДИ СНОВА", Color3.fromRGB(250, 205, 90))
        log("ROLLBACK: выйди из игры (Esc > Leave) и зайди снова - облако старое, AUTO продолжится")
        local holder = ui.win and ui.win.Parent
        if holder and not holder:FindFirstChild("MD_RB_Banner") then
            local b = Instance.new("TextLabel")
            b.Name = "MD_RB_Banner"
            b.Size = UDim2.new(0, 540, 0, 78)
            b.Position = UDim2.new(0.5, -270, 0.1, 0)
            b.BackgroundColor3 = Color3.fromRGB(30, 24, 12)
            b.BorderSizePixel = 0
            b.Text = "ROLLBACK: выйди из игры (Esc > Leave) и зайди снова.\nОблако старое. AUTO продолжится после перезапуска скрипта."
            b.TextColor3 = Color3.fromRGB(255, 210, 110)
            b.Font = Enum.Font.GothamBold
            b.TextSize = 16
            b.TextWrapped = true
            b.Parent = holder
        end
        return
    end
    rollbackBusy = true
    local q = armReexec()
    log(q and "rejoin: меню вернётся само" or "rejoin: запусти скрипт снова")
    log("ROLLBACK: реджойн...")

    local fails = 0
    local conn
    local okConn, c = pcall(function()
        return TPS.TeleportInitFailed:Connect(function(plr, res)
            if plr ~= LP then return end
            fails = fails + 1
            log("teleport fail: " .. tostring(res) .. " (попытка " .. fails .. ")")
            task.delay(1.2, function()
                if not rollbackBusy then return end
                if fails <= 4 then
                    if not rejoinTeleport(false) then rejoinTeleport(true) end
                else
                    rejoinTeleport(true)
                end
            end)
        end)
    end)
    if okConn then conn = c end
    if not rejoinTeleport(false) then rejoinTeleport(true) end

    task.delay(12, function()
        if not rollbackBusy then return end
        log("телепорт завис - перехожу на другой сервер")
        if not rejoinTeleport(true) then rejoinTeleport(false) end
    end)
    task.delay(30, function()
        rollbackBusy = false
        if conn then pcall(function() conn:Disconnect() end) end
    end)
end

-- ============ AUTO ============
local AUTO = {
    on      = false,
    mode    = "summon", -- "summon" | "trait" (что продолжать после реджойна)
    targets = "Mythic, Legendary, Shiny",  -- legacy text mode (если pairs пустой)
    pulls   = 0,
    max     = 100000,
    pairs   = {},   -- {id=<unitId>, trait=<traitKey|"">, name=<имя>, traitText=<текст>}
    traitPairs = {}, -- {uid=<uuid>, trait=<traitKey>, name=<имя>, traitText=<текст>}
    traitRolls = 0,
    traitMax   = 100000,
    selUid = "",
}
local STATE_FILE = "mdrb_auto.txt"
local unitsConst, traitsConst, unitByNum, bannersConst, itemType
local SEP = "\30"

local function saveAuto()
    local out = { tostring(AUTO.on), AUTO.targets, tostring(AUTO.pulls) }
    for _, p in ipairs(AUTO.pairs) do
        out[#out + 1] = "U" .. SEP .. table.concat({ tostring(p.id), tostring(p.trait), tostring(p.name), tostring(p.traitText) }, SEP)
    end
    for _, p in ipairs(AUTO.traitPairs) do
        out[#out + 1] = "T" .. SEP .. table.concat({ tostring(p.uid), tostring(p.trait), tostring(p.name), tostring(p.traitText) }, SEP)
    end
    out[#out + 1] = "S" .. SEP .. tostring(AUTO.selUid or "")
    out[#out + 1] = "M" .. SEP .. tostring(AUTO.mode or "summon")
    pcall(writefile, STATE_FILE, table.concat(out, "\n"))
end

local function loadAuto()
    if type(readfile) ~= "function" then return end
    local ok, t = pcall(readfile, STATE_FILE)
    if not ok or type(t) ~= "string" then return end
    local lines = {}
    for line in string.gmatch(t, "[^\n]+") do lines[#lines + 1] = line end
    if lines[1] ~= nil then AUTO.on = (lines[1] == "true") end
    if lines[2] and #lines[2] > 0 then AUTO.targets = lines[2] end
    if lines[3] then AUTO.pulls = tonumber(lines[3]) or 0 end
    AUTO.pairs = {}
    AUTO.traitPairs = {}
    AUTO.selUid = ""
    for i = 4, #lines do
        local kind, rest = string.match(lines[i], "^(.)" .. SEP .. "(.*)$")
        if kind == "S" then
            AUTO.selUid = rest or ""
        elseif kind == "M" then
            AUTO.mode = (rest == "trait") and "trait" or "summon"
        elseif rest then
            local a, b, c, d = string.match(rest, "^(.-)" .. SEP .. "(.-)" .. SEP .. "(.-)" .. SEP .. "(.*)$")
            if a then
                local ent = { trait = b, name = c, traitText = d }
                if kind == "U" then ent.id = a; AUTO.pairs[#AUTO.pairs + 1] = ent
                elseif kind == "T" then ent.uid = a; AUTO.traitPairs[#AUTO.traitPairs + 1] = ent end
            end
        end
    end
end

local function ensureConsts()
    if not unitsConst then unitsConst = reqAt("Shared", "Shared", "Constants", "Units") end
    if not traitsConst then traitsConst = reqAt("Shared", "Shared", "Constants", "Traits") end
    if not bannersConst then bannersConst = reqAt("Lobby", "Shared", "Constants", "Banners") end
    if not itemType then itemType = reqAt("Shared", "Shared", "Types", "ItemType") end
    if not unitByNum then
        unitByNum = {}
        if type(unitsConst) == "table" then
            for k, info in pairs(unitsConst) do
                if type(info) == "table" then
                    if info.Id ~= nil then unitByNum[tostring(info.Id)] = info end
                    unitByNum[tostring(k)] = info
                end
            end
        end
    end
end

local function countOf(key)
    local d = profile()
    local inv = d and d.inventory
    if type(inv) ~= "table" then return 0 end
    return tonumber(inv[key]) or 0
end

local function gems() return countOf((itemType and itemType.GEMS) or "gems") end
local function tickets() return countOf((itemType and itemType.SUMMON_TICKET) or "summon_ticket") end

local function bannerId()
    local bt = reqAt("Shared", "Shared", "Types", "BannerType")
    return (bt and bt.MEME_VERSE) or "memeverse"
end

local function pullCost()
    local bc = bannersConst
    local id = bannerId()
    local cfg = bc and bc.banners and bc.banners[id]
    return (cfg and tonumber(cfg.cost)) or (bc and tonumber(bc.SUMMON_COST)) or 50
end

local function traitShards()
    ensureConsts()
    local keys = {
        (itemType and itemType.TRAIT_SHARDS), (itemType and itemType.TRAIT_SHARD),
        "trait_shards", "trait_shard", "traitShards", "TRAIT_SHARDS",
    }
    local best = 0
    for _, k in ipairs(keys) do
        if k ~= nil then
            local n = countOf(k)
            if type(n) == "number" and n > best then best = n end
        end
    end
    return best
end

local function rerollTraitOnce(uid)
    local net = reqAt("Shared", "Shared", "Network")
    local lobby = net and net.lobby
    local fn = lobby and lobby.tower_rerollTrait
    if not fn or type(fn.Call) ~= "function" then return false, "нет tower_rerollTrait" end
    local okCall, res = pcall(function()
        local prom = fn:Call(uid, false)
        if type(prom) == "table" and type(prom.Await) == "function" then
            return prom:Await()
        end
        return prom
    end)
    if not okCall then return false, tostring(res) end
    local rolled = type(res) == "table" and res[1] or (type(res) == "string" and res or nil)
    if not rolled then
        local d = profile()
        local u = d and d.tower and d.tower.inventory and d.tower.inventory[uid]
        rolled = u and type(u.traits) == "table" and u.traits[1] or nil
    end
    if not rolled then return false, "сервер не отдал трейт" end
    return true, tostring(rolled)
end

local function invUUIDs()
    local d = profile()
    local out = {}
    local inv = d and d.tower and d.tower.inventory
    if type(inv) == "table" then
        for uid in pairs(inv) do out[tostring(uid)] = true end
    end
    return out
end

local function parseTargets(str)
    local out = {}
    for tok in string.gmatch(str or "", "[^,]+") do
        tok = tok:match("^%s*(.-)%s*$")
        if #tok > 0 then out[#out + 1] = tok:lower() end
    end
    return out
end

local function unitInfo(u)
    ensureConsts()
    local info = unitByNum and unitByNum[tostring(u.id)]
    local name = info and tostring(info.DisplayName or info.Name or ("Unit " .. tostring(u.id))) or ("Unit " .. tostring(u.id))
    local rarity = info and tostring(info.Rarity or info.rarity or "") or ""
    local traits = {}
    if type(u.traits) == "table" then
        for _, tk in ipairs(u.traits) do
            local ti = traitsConst and traitsConst.METADATA and traitsConst.METADATA[tk]
            traits[#traits + 1] = {
                key = tostring(tk),
                text = ti and tostring(ti.text or tk) or tostring(tk),
                rarity = ti and tostring(ti.rarity or "") or "",
            }
        end
    end
    return name, rarity, traits
end

local function unitMatches(u, toks)
    local name, rarity, traits = unitInfo(u)
    local hay = { name:lower(), rarity:lower() }
    if u.shiny or u.Shiny then hay[#hay + 1] = "shiny" end
    for _, t in ipairs(traits) do
        hay[#hay + 1] = t.key:lower()
        hay[#hay + 1] = t.text:lower()
        hay[#hay + 1] = t.rarity:lower()
    end
    for _, tok in ipairs(toks) do
        for _, h in ipairs(hay) do
            if h == tok or h:find(tok, 1, true) then
                return true, name, rarity, traits
            end
        end
    end
    return false, name, rarity, traits
end

local function fmtUnit(name, rarity, traits, shiny)
    local ts = {}
    for _, t in ipairs(traits or {}) do ts[#ts + 1] = t.text end
    return name .. " [" .. rarity .. "]" .. (shiny and " SHINY" or "") ..
        (#ts > 0 and (" " .. table.concat(ts, ", ")) or "")
end

local function traitLabel(key)
    ensureConsts()
    if key == "" or key == nil then return "любой трейт" end
    local ti = traitsConst and traitsConst.METADATA and traitsConst.METADATA[key]
    return ti and tostring(ti.text or key) or tostring(key)
end

local function unitMatchesPairs(u, pairs)
    local name, rarity, traits = unitInfo(u)
    local id = tostring(u.id)
    for _, p in ipairs(pairs) do
        if tostring(p.id) == id then
            if p.trait == "" then return true, name, rarity, traits end
            for _, t in ipairs(traits) do
                if t.key == p.trait then return true, name, rarity, traits end
            end
        end
    end
    return false, name, rarity, traits
end

local function inventoryMap()
    local d = profile()
    local out = {}
    local inv = d and d.tower and d.tower.inventory
    if type(inv) == "table" then
        for uid, u in pairs(inv) do out[tostring(uid)] = u end
    end
    return out
end

local function summonOnce()
    local ev = reqAt("Shared", "Events", "summon")
    if not ev or not ev.request or type(ev.request.FireServer) ~= "function" then
        return false, "нет summon.request"
    end
    local before = inventoryMap()
    local useTicket = tickets() > 0
    local ok = pcall(function()
        ev.request:FireServer({
            bannerId = bannerId(),
            amount = 1,
            useTicket = useTicket,
        })
    end)
    if not ok then return false, "FireServer error" end
    local t0 = os.clock()
    local fresh = {}
    repeat
        task.wait(0.1)
        local now = inventoryMap()
        fresh = {}
        for uid, u in pairs(now) do
            if not before[uid] then fresh[#fresh + 1] = u end
        end
    until #fresh > 0 or os.clock() - t0 > 5
    return true, fresh
end

autoActive = false

local function stopAuto(reason)
    autoActive = false
    AUTO.on = false
    AUTO.pulls = 0
    saveAuto()
    log("AUTO STOP: " .. tostring(reason))
    if ui.autoBtn then ui.autoBtn.Text = "AUTO ROLL: OFF" end
end

local function autoSaveOnHit(tag)
    setState("frozen", tag .. ": цель есть, сохраняю...", Color3.fromRGB(120, 220, 140))
    log(tag .. ": цель выпала - снимаю заморозку (SAVE)")
    local ok = unfreeze()
    if ok then
        setState("clean", "СОХРАНЕНО - жди 15-30с и заходи", Color3.fromRGB(120, 220, 140))
        log(tag .. ": SAVE отправлен, изменения уйдут в облако автосейвом. подожди 15-30 сек")
    else
        log(tag .. ": SAVE не прошёл - жми SAVE вручную")
    end
    return ok
end

local function autoLoop()
    for _ = 1, 120 do
        local p = profile()
        if p and type(p.inventory) == "table" then break end
        if not autoActive then return end
        task.wait(0.5)
    end
    local pairsMode = #AUTO.pairs > 0
    local toks = pairsMode and {} or parseTargets(AUTO.targets)
    log("AUTO start: pairs=" .. #AUTO.pairs .. " tokens=" .. #toks .. " gems=" .. tostring(gems()) .. " tickets=" .. tostring(tickets()) .. " banner=" .. tostring(bannerId()) .. " cost=" .. tostring(pullCost()))
    if not pairsMode and #toks == 0 then stopAuto("пустой список целей") return end
    if tickets() <= 0 and gems() < pullCost() then
        stopAuto("нет валюты на ролл") return
    end
    if not freeze() then stopAuto("freeze не встал") return end
    setState("frozen", "AUTO: кручу...", Color3.fromRGB(250, 205, 90))
    log("AUTO: заморожено, начинаю пулы")
    local pulls = 0
    while autoActive do
        if AUTO.pulls >= AUTO.max then
            stopAuto("лимит " .. AUTO.max .. " пулов - жми SAVE или ROLLBACK")
            return
        end
        local cost = pullCost()
        if tickets() <= 0 and gems() < cost then
            log("валюта в памяти кончилась - ROLLBACK")
            return "rejoin"
        end
        local ok, fresh = summonOnce()
        if not ok then stopAuto(tostring(fresh)) return end
        pulls = pulls + 1
        AUTO.pulls = AUTO.pulls + 1
        saveAuto()
        local hit, desc = false, ""
        for _, u in ipairs(fresh) do
            local m, name, rarity, traits
            if pairsMode then
                m, name, rarity, traits = unitMatchesPairs(u, AUTO.pairs)
            else
                m, name, rarity, traits = unitMatches(u, toks)
            end
            desc = desc .. (desc ~= "" and "; " or "") ..
                fmtUnit(name, rarity, traits, u.shiny or u.Shiny)
            if m then hit = true end
        end
        log("pull " .. pulls .. ": " .. (desc ~= "" and desc or "нет юнита"))
        if hit then
            log("ЦЕЛЬ ВЫПАЛА: " .. desc)
            autoSaveOnHit("AUTO")
            stopAuto("успех - авто-SAVE")
            return "keep"
        end
    end
end
local function startAuto()
    if autoActive then return end
    if not inLobby() then log("AUTO: только в лобби") return end
    autoActive = true
    AUTO.on = true
    AUTO.mode = "summon"
    saveAuto()
    if ui.autoBtn then ui.autoBtn.Text = "AUTO ROLL: ON" end
    task.spawn(function()
        local ok, res = xpcall(autoLoop, function(e) return tostring(e) .. " | " .. tostring(debug.traceback("", 2)):gsub("\n", " | "):sub(1, 220) end)
        if not ok then
            log("AUTO ERR: " .. tostring(res))
            stopAuto("ошибка")
            return
        end
        if res == "rejoin" and autoActive then
            log("AUTO: реджойн, продолжаю")
            rollback()
        end
    end)
end

traitAutoActive = false

local function stopTraitAuto(reason)
    traitAutoActive = false
    AUTO.on = false
    if AUTO.mode == "trait" then AUTO.traitRolls = 0 end
    saveAuto()
    log("TRAIT STOP: " .. tostring(reason))
    if ui.traitStartBtn then ui.traitStartBtn.Text = "СТАРТ" end
end

local function traitTargetsFor(uid)
    local key = tostring(uid)
    local anyUid, out = {}, {}
    for _, p in ipairs(AUTO.traitPairs) do
        if p.uid == "" then
            anyUid[#anyUid + 1] = p.trait
        elseif tostring(p.uid) == key then
            out[#out + 1] = p.trait
        end
    end
    if #out == 0 then out = anyUid end
    return out
end

local function traitAutoLoop()
    local uid = tostring(AUTO.selUid or "")
    if uid == "" then stopTraitAuto("юнит не выбран") return end
    local d
    for _ = 1, 120 do
        d = profile()
        if d and d.tower and d.tower.inventory then break end
        if not traitAutoActive then return end
        task.wait(0.5)
    end
    local u = d and d.tower and d.tower.inventory and d.tower.inventory[uid]
    if not u then stopTraitAuto("выбранный юнит не найден в инвентаре") return end
    local targets = traitTargetsFor(uid)
    if #targets == 0 then stopTraitAuto("добавь трейты-цели") return end
    if traitShards() < 1 then stopTraitAuto("нет Trait Shards") return end
    if not freeze() then stopTraitAuto("freeze не встал") return end
    setState("frozen", "TRAIT: кручу...", Color3.fromRGB(250, 205, 90))
    log("TRAIT: заморожено, кручу " .. table.concat(targets, ","))
    local rolls = 0
    while traitAutoActive do
        if AUTO.traitRolls >= AUTO.traitMax then
            stopTraitAuto("лимит " .. AUTO.traitMax .. " роллов - жми SAVE или ROLLBACK")
            return
        end
        if traitShards() < 1 then
            log("шарды в памяти кончились - ROLLBACK")
            return "rejoin"
        end
        local ok, rolled = rerollTraitOnce(uid)
        if not ok then stopTraitAuto(tostring(rolled)) return end
        rolls = rolls + 1
        AUTO.traitRolls = AUTO.traitRolls + 1
        saveAuto()
        local hit = false
        for _, tk in ipairs(targets) do if tk == rolled then hit = true break end end
        log("roll " .. rolls .. ": " .. rolled .. (hit and "  <-- ЦЕЛЬ" or ""))
        if hit then
            log("ТРЕЙТ-ЦЕЛЬ: " .. rolled)
            autoSaveOnHit("TRAIT")
            stopTraitAuto("успех - авто-SAVE")
            return "keep"
        end
    end
end

local function startTraitAuto()
    if traitAutoActive then return end
    if not inLobby() then log("TRAIT: только в лобби") return end
    traitAutoActive = true
    AUTO.on = true
    AUTO.mode = "trait"
    AUTO.traitRolls = 0
    saveAuto()
    log("TRAIT start: uid=" .. tostring(AUTO.selUid):sub(1, 8) .. " shards=" .. tostring(traitShards()) .. " targets=" .. tostring(#traitTargetsFor(AUTO.selUid)))
    if ui.traitStartBtn then ui.traitStartBtn.Text = "СТОП" end
    task.spawn(function()
        local ok, res = xpcall(traitAutoLoop, function(e) return tostring(e) .. " | " .. tostring(debug.traceback("", 2)):gsub("\n", " | "):sub(1, 220) end)
        if not ok then
            log("TRAIT ERR: " .. tostring(res))
            stopTraitAuto("ошибка")
            return
        end
        if res == "rejoin" and traitAutoActive then
            log("TRAIT: реджойн, продолжаю")
            rollback()
        end
    end)
end

-- ============ THEME ============
local THEMES = {
    { name = "NEON", bg = Color3.fromRGB(10, 12, 18), panel = Color3.fromRGB(16, 20, 30), panel2 = Color3.fromRGB(22, 28, 42),
      row = Color3.fromRGB(23, 29, 44), rowHL = Color3.fromRGB(25, 44, 58), faint = Color3.fromRGB(38, 48, 68),
      accent = Color3.fromRGB(70, 235, 200), accent2 = Color3.fromRGB(105, 160, 255), accentText = Color3.fromRGB(8, 16, 20),
      title = Color3.fromRGB(236, 244, 252), text = Color3.fromRGB(208, 220, 236), dim = Color3.fromRGB(116, 134, 160),
      ok = Color3.fromRGB(110, 235, 150), warn = Color3.fromRGB(250, 205, 90), danger = Color3.fromRGB(250, 105, 118) },
    { name = "VAPOR", bg = Color3.fromRGB(15, 11, 22), panel = Color3.fromRGB(24, 17, 36), panel2 = Color3.fromRGB(32, 22, 48),
      row = Color3.fromRGB(32, 23, 50), rowHL = Color3.fromRGB(54, 30, 72), faint = Color3.fromRGB(58, 42, 84),
      accent = Color3.fromRGB(255, 105, 205), accent2 = Color3.fromRGB(140, 115, 255), accentText = Color3.fromRGB(20, 8, 22),
      title = Color3.fromRGB(248, 238, 255), text = Color3.fromRGB(228, 212, 245), dim = Color3.fromRGB(150, 128, 175),
      ok = Color3.fromRGB(130, 240, 190), warn = Color3.fromRGB(255, 195, 110), danger = Color3.fromRGB(255, 100, 120) },
    { name = "ACID", bg = Color3.fromRGB(8, 13, 10), panel = Color3.fromRGB(13, 21, 16), panel2 = Color3.fromRGB(18, 30, 22),
      row = Color3.fromRGB(18, 32, 23), rowHL = Color3.fromRGB(26, 52, 32), faint = Color3.fromRGB(36, 62, 42),
      accent = Color3.fromRGB(170, 245, 90), accent2 = Color3.fromRGB(70, 215, 150), accentText = Color3.fromRGB(10, 20, 8),
      title = Color3.fromRGB(238, 250, 232), text = Color3.fromRGB(212, 236, 208), dim = Color3.fromRGB(118, 150, 124),
      ok = Color3.fromRGB(150, 250, 140), warn = Color3.fromRGB(250, 215, 95), danger = Color3.fromRGB(250, 110, 110) },
    { name = "BLOOD", bg = Color3.fromRGB(15, 9, 10), panel = Color3.fromRGB(25, 14, 16), panel2 = Color3.fromRGB(36, 19, 22),
      row = Color3.fromRGB(38, 21, 24), rowHL = Color3.fromRGB(64, 26, 30), faint = Color3.fromRGB(76, 38, 42),
      accent = Color3.fromRGB(255, 85, 95), accent2 = Color3.fromRGB(255, 150, 80), accentText = Color3.fromRGB(22, 6, 8),
      title = Color3.fromRGB(255, 238, 238), text = Color3.fromRGB(240, 214, 214), dim = Color3.fromRGB(162, 124, 128),
      ok = Color3.fromRGB(150, 230, 140), warn = Color3.fromRGB(255, 200, 100), danger = Color3.fromRGB(255, 100, 100) },
    { name = "GOLD", bg = Color3.fromRGB(14, 12, 8), panel = Color3.fromRGB(24, 20, 13), panel2 = Color3.fromRGB(35, 29, 18),
      row = Color3.fromRGB(36, 30, 19), rowHL = Color3.fromRGB(60, 49, 26), faint = Color3.fromRGB(72, 60, 34),
      accent = Color3.fromRGB(255, 205, 95), accent2 = Color3.fromRGB(255, 150, 70), accentText = Color3.fromRGB(20, 14, 4),
      title = Color3.fromRGB(255, 248, 230), text = Color3.fromRGB(240, 232, 210), dim = Color3.fromRGB(160, 148, 118),
      ok = Color3.fromRGB(150, 230, 140), warn = Color3.fromRGB(255, 200, 100), danger = Color3.fromRGB(255, 110, 100) },
}
local THEME_SLOTS = {}
local THEME_IDX = 1
do
    local ok, t = pcall(readfile, "mdrb_theme.txt")
    local n = ok and tonumber(t) or nil
    if n and THEMES[n] then THEME_IDX = n end
end
local function th() return THEMES[THEME_IDX] end
local function B(inst, prop, key)
    THEME_SLOTS[#THEME_SLOTS + 1] = { i = inst, p = prop, k = key }
    inst[prop] = type(key) == "function" and key(th()) or th()[key]
    return inst
end
local function applyTheme(idx)
    THEME_IDX = ((idx - 1) % #THEMES) + 1
    local t = th()
    for _, s in ipairs(THEME_SLOTS) do
        pcall(function() s.i[s.p] = type(s.k) == "function" and s.k(t) or t[s.k] end)
    end
    pcall(writefile, "mdrb_theme.txt", tostring(THEME_IDX))
    if ui.themeBtn then ui.themeBtn.Text = t.name end
    log("тема: " .. t.name)
end
local function onNextTheme()
    applyTheme(THEME_IDX + 1)
end

-- ============ UI ============
local hui = (gethui and gethui()) or game:GetService("CoreGui")
local oldGui = hui:FindFirstChild("MD_Rollback")
if oldGui then oldGui:Destroy() end

local gui = Instance.new("ScreenGui")
gui.Name = "MD_Rollback"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.DisplayOrder = 999
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
gui.Parent = hui

local function mk(cls, props)
    local o = Instance.new(cls)
    for k, v in pairs(props or {}) do o[k] = v end
    return o
end

local function round(inst, r)
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0, r)
    c.Parent = inst
    return inst
end

local function stroke(inst, key, thick, alpha)
    local s = Instance.new("UIStroke")
    s.Thickness = thick or 1
    s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    s.Transparency = alpha or 0
    s.Color = type(key) == "function" and key(th()) or th()[key]
    THEME_SLOTS[#THEME_SLOTS + 1] = { i = s, p = "Color", k = key }
    s.Parent = inst
    return s
end

local function gradient(inst, k1, k2, rot)
    local g = Instance.new("UIGradient")
    g.Rotation = rot or 0
    g.Color = ColorSequence.new(
        type(k1) == "function" and k1(th()) or th()[k1],
        type(k2) == "function" and k2(th()) or th()[k2])
    THEME_SLOTS[#THEME_SLOTS + 1] = { i = g, p = "Color", k = function(t)
        return ColorSequence.new(
            type(k1) == "function" and k1(t) or t[k1],
            type(k2) == "function" and k2(t) or t[k2])
    end }
    g.Parent = inst
    return g
end

local win = mk("Frame", {
    Size = UDim2.fromOffset(336, 588),
    Position = UDim2.new(0.5, -168, 0.5, -294),
    BorderSizePixel = 0,
    Active = true,
    ClipsDescendants = true,
    Parent = gui,
})
B(win, "BackgroundColor3", "bg")
round(win, 16)
stroke(win, "faint", 1.5, 0)
ui.win = win

local head = mk("Frame", {
    Size = UDim2.new(1, 0, 0, 62),
    BackgroundColor3 = Color3.fromRGB(16, 20, 30),
    BorderSizePixel = 0,
    Parent = win,
})
B(head, "BackgroundColor3", "panel")

local headLine = mk("Frame", {
    Size = UDim2.new(1, 0, 0, 3),
    BackgroundColor3 = Color3.fromRGB(255, 255, 255),
    BorderSizePixel = 0,
    Parent = win,
})
gradient(headLine, "accent", "accent2")

local title = mk("TextLabel", {
    Position = UDim2.fromOffset(14, 9),
    Size = UDim2.fromOffset(170, 24),
    BackgroundTransparency = 1,
    Text = "MEME DEFENSE",
    Font = Enum.Font.GothamBlack,
    TextSize = 18,
    TextXAlignment = Enum.TextXAlignment.Left,
    Parent = win,
})
B(title, "TextColor3", "title")

local sub = mk("TextLabel", {
    Position = UDim2.fromOffset(15, 35),
    Size = UDim2.fromOffset(170, 16),
    BackgroundTransparency = 1,
    Text = "rollback  ·  auto roll  ·  traits",
    Font = Enum.Font.Code,
    TextSize = 11,
    TextXAlignment = Enum.TextXAlignment.Left,
    Parent = win,
})
B(sub, "TextColor3", "accent")

local themeBtn = mk("TextButton", {
    Position = UDim2.new(1, -128, 0, 10),
    Size = UDim2.fromOffset(58, 22),
    BackgroundTransparency = 0,
    BorderSizePixel = 0,
    Text = th().name,
    Font = Enum.Font.GothamBold,
    TextSize = 10,
    AutoButtonColor = false,
    Parent = win,
})
B(themeBtn, "BackgroundColor3", "panel2")
B(themeBtn, "TextColor3", "accent")
round(themeBtn, 8)
stroke(themeBtn, "accent", 1, 0.35)
themeBtn.MouseButton1Click:Connect(onNextTheme)
ui.themeBtn = themeBtn

local minBtn = mk("TextButton", {
    Position = UDim2.new(1, -64, 0, 10),
    Size = UDim2.fromOffset(22, 22),
    BorderSizePixel = 0,
    BackgroundTransparency = 0,
    Text = "–",
    Font = Enum.Font.GothamBold,
    TextSize = 15,
    AutoButtonColor = false,
    Parent = win,
})
B(minBtn, "BackgroundColor3", "panel2")
B(minBtn, "TextColor3", "dim")
round(minBtn, 8)

local closeBtn = mk("TextButton", {
    Position = UDim2.new(1, -34, 0, 10),
    Size = UDim2.fromOffset(22, 22),
    BorderSizePixel = 0,
    BackgroundTransparency = 0,
    Text = "×",
    Font = Enum.Font.GothamBold,
    TextSize = 16,
    AutoButtonColor = false,
    Parent = win,
})
B(closeBtn, "BackgroundColor3", "panel2")
B(closeBtn, "TextColor3", "danger")
round(closeBtn, 8)
closeBtn.MouseButton1Click:Connect(function() gui.Enabled = false end)

local body = mk("Frame", {
    Position = UDim2.fromOffset(0, 66),
    Size = UDim2.new(1, 0, 1, -66),
    BackgroundTransparency = 1,
    Parent = win,
})

local dragging, dragStart, startPos = false, nil, nil
win.InputBegan:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
        dragging = true
        dragStart = input.Position
        startPos = win.Position
        input.Changed:Connect(function()
            if input.UserInputState == Enum.UserInputState.End then dragging = false end
        end)
    end
end)
win.InputChanged:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then
        if dragging and dragStart then
            local d = input.Position - dragStart
            win.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
        end
    end
end)

local statusPill = mk("Frame", {
    Size = UDim2.new(1, -24, 0, 30),
    Position = UDim2.fromOffset(12, 10),
    BackgroundColor3 = Color3.fromRGB(23, 29, 44),
    BorderSizePixel = 0,
    Parent = body,
})
B(statusPill, "BackgroundColor3", "row")
round(statusPill, 10)

local dot = mk("Frame", {
    Size = UDim2.fromOffset(8, 8),
    Position = UDim2.fromOffset(11, 11),
    BackgroundColor3 = Color3.fromRGB(140, 200, 150),
    BorderSizePixel = 0,
    Parent = statusPill,
})
round(dot, 99)
ui.dot = dot

local status = mk("TextLabel", {
    Size = UDim2.new(1, -34, 1, 0),
    Position = UDim2.fromOffset(26, 0),
    BackgroundTransparency = 1,
    Text = "clean",
    Font = Enum.Font.Code,
    TextSize = 12,
    TextXAlignment = Enum.TextXAlignment.Left,
    TextTruncate = Enum.TextTruncate.AtEnd,
    Parent = statusPill,
})
B(status, "TextColor3", function(t) return t.ok end)
ui.status = status
ui.statusPill = statusPill

setState = function(s, text, col)
    STATE = s
    if ui.status then
        ui.status.Text = text or s
        ui.status.TextColor3 = col or th().ok
    end
    if ui.dot then ui.dot.BackgroundColor3 = col or th().ok end
end

local busy = false

local function button(text, y, colKey, fn)
    local base = type(colKey) == "Color3" and colKey or th()[colKey]
    local txtKey = (colKey == "row" or colKey == "panel2") and "title" or "accentText"
    local b = mk("TextButton", {
        Size = UDim2.new(1, -24, 0, 36),
        Position = UDim2.fromOffset(12, y),
        BackgroundColor3 = base,
        BorderSizePixel = 0,
        Text = text,
        Font = Enum.Font.GothamBold,
        TextSize = 14,
        AutoButtonColor = false,
        TextColor3 = th()[txtKey],
        Parent = body,
    })
    if type(colKey) ~= "Color3" then
        THEME_SLOTS[#THEME_SLOTS + 1] = { i = b, p = "BackgroundColor3", k = colKey }
        THEME_SLOTS[#THEME_SLOTS + 1] = { i = b, p = "TextColor3", k = txtKey }
    end
    round(b, 10)
    b.MouseEnter:Connect(function() b.Size = UDim2.new(1, -20, 0, 36); b.Position = UDim2.fromOffset(10, y) end)
    b.MouseLeave:Connect(function() b.Size = UDim2.new(1, -24, 0, 36); b.Position = UDim2.fromOffset(12, y) end)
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

button("FREEZE  ·  заморозить сейв", 48, "warn", function()
    setState(STATE, "freezing...", th().warn)
    if freeze() then
        setState("frozen", "FROZEN - игра не сохраняется", th().warn)
    else
        setState(isFrozen() and "frozen" or "clean", isFrozen() and "FROZEN" or "clean", isFrozen() and th().warn or th().ok)
    end
end)

local saveBtn = button("SAVE", 90, "ok", function()
    setState(STATE, "saving...", th().ok)
    if unfreeze() then
        setState("clean", "SAVED - изменения ушли в облако", th().ok)
    else
        setState(STATE, "SAVE не применился", th().danger)
        log("SAVE не прошёл: " .. tostring(STATE))
    end
end)
saveBtn.Size = UDim2.new(0.5, -16, 0, 34)
saveBtn.Position = UDim2.fromOffset(12, 90)

local rollBtn = button("ROLLBACK", 90, "danger", function()
    log("ROLLBACK: выхожу на другой сервер...")
    rollback()
end)
rollBtn.Size = UDim2.new(0.5, -16, 0, 34)
rollBtn.Position = UDim2.new(0.5, 4, 0, 90)
rollBtn.MouseLeave:Connect(function() rollBtn.Size = UDim2.new(0.5, -16, 0, 34); rollBtn.Position = UDim2.new(0.5, 4, 0, 90) end)

local autoBtn = button("AUTO ROLL: OFF", 132, "accent", function()
    if autoActive then stopAuto("выключено вручную") return end
    local tok = parseTargets(AUTO.targets)
    if #AUTO.pairs == 0 and #tok == 0 then
        log("выбери цель: кнопка ЦЕЛИ (персонаж + трейт)")
        return
    end
    AUTO.pulls = 0
    startAuto()
end)
ui.autoBtn = autoBtn

local tbox = mk("TextBox", {
    Size = UDim2.new(1, -24, 0, 28),
    Position = UDim2.fromOffset(12, 174),
    BackgroundColor3 = Color3.fromRGB(23, 29, 44),
    BorderSizePixel = 0,
    Text = AUTO.targets,
    PlaceholderText = "цели: Mythic, Legendary, Shiny, <трейт>, <имя>",
    TextColor3 = Color3.fromRGB(225, 230, 240),
    PlaceholderColor3 = Color3.fromRGB(110, 115, 130),
    Font = Enum.Font.Code,
    TextSize = 12,
    ClearTextOnFocus = false,
    Parent = body,
})
B(tbox, "BackgroundColor3", "row")
B(tbox, "TextColor3", "text")
round(tbox, 8)
stroke(tbox, "faint", 1, 0.4)
tbox.FocusLost:Connect(function()
    AUTO.targets = tbox.Text
    saveAuto()
end)
ui.targets = tbox

button("ЦЕЛИ  ·  персонаж + трейт", 208, "row", function()
    if ui.toggleTargets then ui.toggleTargets() end
end)

local traitBtn = button("TRAIT WISHES  ·  выбрать юнита + трейт", 252, "row", function()
    if ui.toggleTraitWin then ui.toggleTraitWin() end
end)
ui.traitBtn = traitBtn

local logBox = mk("Frame", {
    Size = UDim2.new(1, -24, 0, 112),
    Position = UDim2.fromOffset(12, 300),
    BackgroundColor3 = Color3.fromRGB(11, 14, 20),
    BorderSizePixel = 0,
    Parent = body,
})
B(logBox, "BackgroundColor3", "bg")
round(logBox, 10)
stroke(logBox, "faint", 1, 0.5)

local logLabel = mk("TextLabel", {
    Size = UDim2.new(1, -16, 1, -12),
    Position = UDim2.fromOffset(8, 6),
    BackgroundTransparency = 1,
    Text = "",
    TextColor3 = Color3.fromRGB(150, 155, 168),
    Font = Enum.Font.Code,
    TextSize = 11,
    TextXAlignment = Enum.TextXAlignment.Left,
    TextYAlignment = Enum.TextYAlignment.Top,
    TextWrapped = true,
    Parent = logBox,
})
B(logLabel, "TextColor3", "text")
ui.log = logLabel

local footer = mk("TextLabel", {
    Size = UDim2.new(1, -24, 0, 18),
    Position = UDim2.fromOffset(12, 418),
    BackgroundTransparency = 1,
    Text = "F=freeze  G=save  R=rollback  ·  hotkey: RightShift",
    Font = Enum.Font.Code,
    TextSize = 10,
    TextXAlignment = Enum.TextXAlignment.Center,
    Parent = body,
})
B(footer, "TextColor3", "dim")

win.Size = UDim2.fromOffset(336, 588)

getgenv().MDRollback = {
    freeze   = freeze,
    save     = unfreeze,
    rollback = rollback,
    frozen   = isFrozen,
    config   = CONFIG,
    auto     = AUTO,
    startAuto = startAuto,
    stopAuto  = stopAuto,
    startTraitAuto = startTraitAuto,
    stopTraitAuto  = stopTraitAuto,
    theme = applyTheme,
}

loadAuto()
tbox.Text = AUTO.targets

local uis = game:GetService("UserInputService")
uis.InputBegan:Connect(function(inp, gp)
    if gp or uis:GetFocusedTextBox() then return end
    local k = inp.KeyCode
    if k == Enum.KeyCode.RightShift then
        gui.Enabled = not gui.Enabled
    elseif k == Enum.KeyCode.F then
        task.spawn(function()
            if freeze() then
                setState("frozen", "FROZEN - игра не сохраняется", th().warn)
            else
                setState(isFrozen() and "frozen" or "clean", isFrozen() and "FROZEN" or "clean", isFrozen() and th().warn or th().ok)
            end
        end)
    elseif k == Enum.KeyCode.G then
        task.spawn(function()
            if unfreeze() then setState("clean", "SAVED - изменения ушли в облако", th().ok) end
        end)
    elseif k == Enum.KeyCode.R then
        task.spawn(function() rollback() end)
    end
end)

task.spawn(function()
    task.wait(0.4)
    if isFrozen() then
        setState("frozen", "FROZEN - игра не сохраняется", th().warn)
    else
        setState("clean", "clean - автосейв активен", th().ok)
    end
    log("готов. ключ заморозки: " .. CONFIG.key)
    if not profile() then log("профиль пока не виден - подожди загрузки") end
    task.wait(1.0)
    if AUTO.on and inLobby() then
        log("AUTO: жду загрузку клиента...")
        local t0 = os.clock()
        while os.clock() - t0 < 25 do
            if game:IsLoaded() and profile() ~= nil then break end
            task.wait(0.5)
        end
        task.wait(12.0)
        if isFrozen() then
            task.wait(4.0)
        end
        if AUTO.mode == "trait" then
            log("TRAIT: продолжаю после реджойна")
            startTraitAuto()
        else
            log("AUTO: продолжаю после реджойна")
            startAuto()
        end
    end
end)

-- ============ TARGETS WINDOW ============
local RARITY_ORDER = {
    Common = 1, Uncommon = 2, Rare = 3, Epic = 4, Legendary = 5,
    Mythical = 6, Mythic = 6, Exclusive = 7, Secret = 8, Universal = 9,
}
local onlyOwnedUnits = false

local function invCounts()
    local counts, shinies = {}, {}
    local d = profile()
    local inv = d and d.tower and d.tower.inventory
    if type(inv) == "table" then
        for _, u in pairs(inv) do
            local id = tostring(u.id)
            counts[id] = (counts[id] or 0) + 1
            if u.shiny or u.Shiny then shinies[id] = (shinies[id] or 0) + 1 end
        end
    end
    return counts, shinies
end

local function unitList()
    ensureConsts()
    local counts, shinies = invCounts()
    local list, seen = {}, {}
    local function add(id, info)
        id = tostring(id)
        if seen[id] then return end
        seen[id] = true
        local cnt = counts[id] or 0
        if onlyOwnedUnits and cnt <= 0 then return end
        list[#list + 1] = {
            id = id,
            name = info and tostring(info.DisplayName or info.Name or id) or ("Unit " .. id),
            rarity = info and tostring(info.Rarity or info.rarity or "Rare") or "Rare",
            count = cnt,
            shiny = shinies[id] or 0,
        }
    end
    if unitByNum then
        for _, info in pairs(unitByNum) do
            if type(info) == "table" and info.Id ~= nil then
                add(info.Id, info)
            end
        end
    end
    for id in pairs(counts) do
        if not seen[id] then add(id, unitByNum and unitByNum[id]) end
    end
    table.sort(list, function(a, b)
        local ra = RARITY_ORDER[a.rarity] or 50
        local rb = RARITY_ORDER[b.rarity] or 50
        if ra ~= rb then return ra > rb end
        if a.count ~= b.count then return a.count > b.count end
        return a.name < b.name
    end)
    return list
end

local function traitList()
    ensureConsts()
    local list = {}
    if traitsConst and type(traitsConst.METADATA) == "table" then
        for key, info in pairs(traitsConst.METADATA) do
            if type(info) == "table" then
                list[#list + 1] = {
                    key = tostring(key),
                    text = tostring(info.text or key),
                    rarity = tostring(info.rarity or ""),
                    weight = tonumber(info.weight) or 999,
                }
            end
        end
    end
    table.sort(list, function(a, b)
        local ra = RARITY_ORDER[a.rarity] or 50
        local rb = RARITY_ORDER[b.rarity] or 50
        if ra ~= rb then return ra > rb end
        if a.weight ~= b.weight then return a.weight < b.weight end
        return a.text < b.text
    end)
    return list
end

local function mkScroll(par, x, y, w, h)
    local sf = Instance.new("ScrollingFrame")
    sf.Size = UDim2.fromOffset(w, h)
    sf.Position = UDim2.fromOffset(x, y)
    sf.BackgroundColor3 = Color3.fromRGB(12, 13, 17)
    sf.BorderSizePixel = 0
    sf.ScrollBarThickness = 4
    sf.ScrollBarImageColor3 = Color3.fromRGB(90, 95, 120)
    sf.CanvasSize = UDim2.new()
    sf.Parent = par
    return sf
end

local function rowButton(sf, order, text, height, fn)
    local b = Instance.new("TextButton")
    b.Size = UDim2.new(1, -10, 0, height)
    b.Position = UDim2.new(0, 5, 0, 4 + (order - 1) * (height + 2))
    b.BackgroundColor3 = Color3.fromRGB(28, 30, 38)
    b.BorderSizePixel = 0
    b.Text = text
    b.TextColor3 = Color3.fromRGB(220, 225, 235)
    b.Font = Enum.Font.Code
    b.TextSize = 12
    b.TextXAlignment = Enum.TextXAlignment.Left
    b.TextTruncate = Enum.TextTruncate.AtEnd
    b.Parent = sf
    b.MouseButton1Click:Connect(fn)
    return b
end

local tw = Instance.new("Frame")
tw.Name = "MD_Targets"
tw.Size = UDim2.fromOffset(420, 470)
tw.Position = UDim2.new(0.5, 160, 0.5, -235)
tw.BackgroundColor3 = Color3.fromRGB(18, 19, 24)
tw.BorderSizePixel = 0
tw.Active = true
tw.Draggable = true
tw.Visible = false
tw.Parent = gui

local twTitle = Instance.new("TextLabel")
twTitle.Size = UDim2.new(1, -20, 0, 24)
twTitle.Position = UDim2.fromOffset(10, 4)
twTitle.BackgroundTransparency = 1
twTitle.Text = "ЦЕЛИ АВТО-РОЛЛА - выбери из инвентаря"
twTitle.TextColor3 = Color3.fromRGB(235, 235, 240)
twTitle.Font = Enum.Font.GothamBold
twTitle.TextSize = 14
twTitle.TextXAlignment = Enum.TextXAlignment.Left
twTitle.Parent = tw

local selLabel = Instance.new("TextLabel")
selLabel.Size = UDim2.new(1, -20, 0, 36)
selLabel.Position = UDim2.fromOffset(10, 28)
selLabel.BackgroundTransparency = 1
selLabel.Text = "Персонаж: -\nТрейт: -"
selLabel.TextColor3 = Color3.fromRGB(160, 200, 240)
selLabel.Font = Enum.Font.Code
selLabel.TextSize = 12
selLabel.TextXAlignment = Enum.TextXAlignment.Left
selLabel.TextYAlignment = Enum.TextYAlignment.Top
selLabel.Parent = tw

local function colLabel(text, x)
    local l = Instance.new("TextLabel")
    l.Size = UDim2.fromOffset(194, 16)
    l.Position = UDim2.fromOffset(x, 66)
    l.BackgroundTransparency = 1
    l.Text = text
    l.TextColor3 = Color3.fromRGB(150, 155, 170)
    l.Font = Enum.Font.GothamBold
    l.TextSize = 11
    l.TextXAlignment = Enum.TextXAlignment.Left
    l.Parent = tw
    return l
end
colLabel("ПЕРСОНАЖИ (из инвентаря = xN)", 10)
colLabel("ТРЕЙТЫ", 216)

local modeBtn = Instance.new("TextButton")
modeBtn.Size = UDim2.fromOffset(170, 18)
modeBtn.Position = UDim2.fromOffset(240, 5)
modeBtn.BackgroundColor3 = Color3.fromRGB(40, 44, 56)
modeBtn.BorderSizePixel = 0
modeBtn.Text = "СПИСОК: ВСЕ ЮНИТЫ"
modeBtn.TextColor3 = Color3.fromRGB(220, 225, 235)
modeBtn.Font = Enum.Font.Code
modeBtn.TextSize = 11
modeBtn.Parent = tw

local unitsSf = mkScroll(tw, 10, 84, 196, 270)
local traitsSf = mkScroll(tw, 216, 84, 194, 270)
local pairsSf = mkScroll(tw, 10, 404, 400, 60)
ui.targetsWin = tw
ui.unitsSf = unitsSf
ui.traitsSf = traitsSf

local selUnit, selTrait = nil, nil
local HL = Color3.fromRGB(66, 110, 170)
local BASE = Color3.fromRGB(28, 30, 38)
local refreshUnitsList, refreshTraitsList, refreshPairsList

local function updateSelLabel()
    selLabel.Text = "Персонаж: " .. (selUnit and (selUnit.name .. " [" .. selUnit.rarity .. "]") or "-") ..
        "\nТрейт: " .. (selTrait and selTrait.text or "-")
end

local function addSelectedPair()
    if not selUnit then log("выбери персонажа слева") return end
    if not selTrait then log("выбери трейт справа") return end
    for _, p in ipairs(AUTO.pairs) do
        if tostring(p.id) == selUnit.id and p.trait == selTrait.key then
            log("такая цель уже в списке")
            return
        end
    end
    AUTO.pairs[#AUTO.pairs + 1] = {
        id = selUnit.id,
        trait = selTrait.key,
        name = selUnit.name,
        traitText = selTrait.text,
    }
    saveAuto()
    refreshPairsList()
    log("цель добавлена: " .. selUnit.name .. " -> " .. selTrait.text)
end

local pairsLabel = Instance.new("TextLabel")
pairsLabel.Size = UDim2.new(1, -20, 0, 16)
pairsLabel.Position = UDim2.fromOffset(10, 386)
pairsLabel.BackgroundTransparency = 1
pairsLabel.Text = "ВЫБРАННЫЕ ЦЕЛИ (клик = удалить)"
pairsLabel.TextColor3 = Color3.fromRGB(150, 155, 170)
pairsLabel.Font = Enum.Font.GothamBold
pairsLabel.TextSize = 11
pairsLabel.TextXAlignment = Enum.TextXAlignment.Left
pairsLabel.Parent = tw

local addBtn = Instance.new("TextButton")
addBtn.Size = UDim2.new(1, -20, 0, 30)
addBtn.Position = UDim2.fromOffset(10, 354)
addBtn.BackgroundColor3 = Color3.fromRGB(90, 160, 230)
addBtn.BorderSizePixel = 0
addBtn.Text = "ДОБАВИТЬ ЦЕЛЬ"
addBtn.TextColor3 = Color3.fromRGB(15, 15, 18)
addBtn.Font = Enum.Font.GothamBold
addBtn.TextSize = 13
addBtn.Parent = tw
addBtn.MouseButton1Click:Connect(addSelectedPair)

local function clearRows(sf)
    for _, c in ipairs(sf:GetChildren()) do
        if c:IsA("TextButton") then c:Destroy() end
    end
end

refreshPairsList = function()
    clearRows(pairsSf)
    local h = 26
    for i, p in ipairs(AUTO.pairs) do
        local b = rowButton(pairsSf, i, "X  " .. p.name .. "  ->  " .. traitLabel(p.trait), h, function()
            table.remove(AUTO.pairs, i)
            saveAuto()
            refreshPairsList()
            log("цель удалена")
        end)
        b.TextColor3 = Color3.fromRGB(235, 190, 190)
    end
    pairsSf.CanvasSize = UDim2.new(0, 0, 0, 8 + #AUTO.pairs * (h + 2))
end

refreshUnitsList = function()
    clearRows(unitsSf)
    local list = unitList()
    local h = 28
    for i, e in ipairs(list) do
        local b = rowButton(unitsSf, i, e.name .. "  x" .. e.count .. "  " .. e.rarity, h, function()
            selUnit = e
            updateSelLabel()
            refreshUnitsList()
        end)
        if selUnit and selUnit.id == e.id then b.BackgroundColor3 = HL end
    end
    if #list == 0 then
        local l = Instance.new("TextLabel")
        l.Size = UDim2.new(1, -10, 0, 28)
        l.Position = UDim2.fromOffset(5, 4)
        l.BackgroundTransparency = 1
        l.Text = profile() and "инвентарь пуст" or "профиль не загружен"
        l.TextColor3 = Color3.fromRGB(130, 135, 150)
        l.Font = Enum.Font.Code
        l.TextSize = 12
        l.Parent = unitsSf
    end
    unitsSf.CanvasSize = UDim2.new(0, 0, 0, 8 + math.max(#list, 1) * (h + 2))
end

modeBtn.MouseButton1Click:Connect(function()
    onlyOwnedUnits = not onlyOwnedUnits
    modeBtn.Text = onlyOwnedUnits and "СПИСОК: ТОЛЬКО ИНВЕНТАРЬ" or "СПИСОК: ВСЕ ЮНИТЫ"
    refreshUnitsList()
end)

refreshTraitsList = function()
    clearRows(traitsSf)
    local h = 28
    local all = { { key = "", text = "любой трейт" } }
    for _, t in ipairs(traitList()) do all[#all + 1] = t end
    for i, t in ipairs(all) do
        local disp = t.key == "" and "ЛЮБОЙ ТРЕЙТ (без трейта)"
            or (t.text .. (t.rarity ~= "" and ("  " .. t.rarity) or ""))
        local b = rowButton(traitsSf, i, disp, h, function()
            selTrait = { key = t.key, text = t.text }
            updateSelLabel()
            refreshTraitsList()
        end)
        if selTrait and selTrait.key == t.key then b.BackgroundColor3 = HL end
    end
    traitsSf.CanvasSize = UDim2.new(0, 0, 0, 8 + #all * (h + 2))
end

ui.toggleTargets = function()
    tw.Visible = not tw.Visible
    if tw.Visible then
        refreshUnitsList()
        refreshTraitsList()
        refreshPairsList()
        updateSelLabel()
    end
end

refreshPairsList()

-- ============ TRAIT WISHES WINDOW ============
local tww = Instance.new("Frame")
tww.Name = "MD_TraitWishes"
tww.Size = UDim2.fromOffset(420, 480)
tww.Position = UDim2.new(0.5, 160, 0.5, -240)
tww.BackgroundColor3 = Color3.fromRGB(18, 19, 24)
tww.BorderSizePixel = 0
tww.Active = true
tww.Draggable = true
tww.Visible = false
tww.Parent = gui

local twTitle = Instance.new("TextLabel")
twTitle.Size = UDim2.new(1, -20, 0, 24)
twTitle.Position = UDim2.fromOffset(10, 4)
twTitle.BackgroundTransparency = 1
twTitle.Text = "TRAIT WISHES - авто-реролл трейта юнита"
twTitle.TextColor3 = Color3.fromRGB(235, 235, 240)
twTitle.Font = Enum.Font.GothamBold
twTitle.TextSize = 14
twTitle.TextXAlignment = Enum.TextXAlignment.Left
twTitle.Parent = tww

local twSel = Instance.new("TextLabel")
twSel.Size = UDim2.new(1, -20, 0, 30)
twSel.Position = UDim2.fromOffset(10, 28)
twSel.BackgroundTransparency = 1
twSel.Text = "Юнит: -\nТрейт-цель: -"
twSel.TextColor3 = Color3.fromRGB(240, 170, 215)
twSel.Font = Enum.Font.Code
twSel.TextSize = 12
twSel.TextXAlignment = Enum.TextXAlignment.Left
twSel.TextYAlignment = Enum.TextYAlignment.Top
twSel.Parent = tww

local function tCol(text, x, w)
    local l = Instance.new("TextLabel")
    l.Size = UDim2.fromOffset(w or 194, 16)
    l.Position = UDim2.fromOffset(x, 63)
    l.BackgroundTransparency = 1
    l.Text = text
    l.TextColor3 = Color3.fromRGB(150, 155, 170)
    l.Font = Enum.Font.GothamBold
    l.TextSize = 11
    l.TextXAlignment = Enum.TextXAlignment.Left
    l.Parent = tww
    return l
end
tCol("МОИ ЮНИТЫ (имя + трейт)", 10, 200)
tCol("ТРЕЙТ-ЦЕЛЬ", 216, 194)

local tUnitsSf = mkScroll(tww, 10, 80, 200, 196)
local tTraitsSf = mkScroll(tww, 216, 80, 194, 196)

local tAddBtn = Instance.new("TextButton")
tAddBtn.Size = UDim2.fromOffset(262, 30)
tAddBtn.Position = UDim2.fromOffset(10, 282)
tAddBtn.BackgroundColor3 = Color3.fromRGB(230, 120, 190)
tAddBtn.BorderSizePixel = 0
tAddBtn.Text = "ДОБАВИТЬ ТРЕЙТ-ЦЕЛЬ"
tAddBtn.TextColor3 = Color3.fromRGB(15, 15, 18)
tAddBtn.Font = Enum.Font.GothamBold
tAddBtn.TextSize = 13
tAddBtn.Parent = tww

local tStartBtn = Instance.new("TextButton")
tStartBtn.Size = UDim2.fromOffset(126, 30)
tStartBtn.Position = UDim2.fromOffset(284, 282)
tStartBtn.BackgroundColor3 = Color3.fromRGB(120, 220, 140)
tStartBtn.BorderSizePixel = 0
tStartBtn.Text = "СТАРТ"
tStartBtn.TextColor3 = Color3.fromRGB(15, 15, 18)
tStartBtn.Font = Enum.Font.GothamBold
tStartBtn.TextSize = 13
tStartBtn.Parent = tww
ui.traitStartBtn = tStartBtn

local tPairsLabel = Instance.new("TextLabel")
tPairsLabel.Size = UDim2.new(1, -20, 0, 16)
tPairsLabel.Position = UDim2.fromOffset(10, 318)
tPairsLabel.BackgroundTransparency = 1
tPairsLabel.Text = "ЦЕЛИ: юнит -> трейт (клик = удалить)"
tPairsLabel.TextColor3 = Color3.fromRGB(150, 155, 170)
tPairsLabel.Font = Enum.Font.GothamBold
tPairsLabel.TextSize = 11
tPairsLabel.TextXAlignment = Enum.TextXAlignment.Left
tPairsLabel.Parent = tww

local tPairsSf = mkScroll(tww, 10, 338, 400, 134)

local selTU, selTT = nil, nil
local tRefreshUnits, tRefreshTraits, tRefreshPairs

local function tUpdateSel()
    twSel.Text = "Юнит: " .. (selTU and (selTU.name .. " [" .. selTU.rarity .. "] #" .. tostring(selTU.uid):sub(1, 6)) or "-") ..
        "\nТрейт-цель: " .. (selTT and (selTT.text .. (selTT.rarity ~= "" and (" (" .. selTT.rarity .. ")") or "")) or "-")
end

local function ownedUnits()
    local out = {}
    local d = profile()
    local inv = d and d.tower and d.tower.inventory
    if type(inv) == "table" then
        for uid, u in pairs(inv) do
            if type(u) == "table" then
                local name, rarity, traits = unitInfo(u)
                out[#out + 1] = {
                    uid = tostring(uid),
                    name = name,
                    rarity = rarity,
                    traitKey = traits[1] and traits[1].key or "",
                    trait = traits[1] and traits[1].text or "—",
                    shine = (u.shiny or u.Shiny) and " SHINY" or "",
                }
            end
        end
    end
    table.sort(out, function(a, b)
        local ra = RARITY_ORDER[a.rarity] or 50
        local rb = RARITY_ORDER[b.rarity] or 50
        if ra ~= rb then return ra > rb end
        if a.name ~= b.name then return a.name < b.name end
        return a.uid < b.uid
    end)
    return out
end

tRefreshUnits = function()
    clearRows(tUnitsSf)
    local list = ownedUnits()
    local h = 30
    for i, e in ipairs(list) do
        local disp = e.name .. e.shine .. " · " .. e.trait .. " #" .. e.uid:sub(1, 4)
        local b = rowButton(tUnitsSf, i, disp, h, function()
            if not selTU or selTU.uid ~= e.uid then selTT = nil end
            selTU = e
            AUTO.selUid = e.uid
            saveAuto()
            tUpdateSel()
            tRefreshUnits()
        end)
        if selTU and selTU.uid == e.uid then b.BackgroundColor3 = HL end
    end
    if #list == 0 then
        local l = Instance.new("TextLabel")
        l.Size = UDim2.new(1, -10, 0, 30)
        l.Position = UDim2.fromOffset(5, 4)
        l.BackgroundTransparency = 1
        l.Text = profile() and "инвентарь пуст" or "профиль ещё не загружен"
        l.TextColor3 = Color3.fromRGB(130, 135, 150)
        l.Font = Enum.Font.Code
        l.TextSize = 12
        l.Parent = tUnitsSf
    end
    tUnitsSf.CanvasSize = UDim2.new(0, 0, 0, 8 + math.max(#list, 1) * (h + 2))
end

tRefreshTraits = function()
    clearRows(tTraitsSf)
    local list = traitList()
    local h = 28
    for i, t in ipairs(list) do
        local disp = t.text .. (t.rarity ~= "" and ("  " .. t.rarity) or "")
        local b = rowButton(tTraitsSf, i, disp, h, function()
            selTT = { key = t.key, text = t.text, rarity = t.rarity }
            tUpdateSel()
            tRefreshTraits()
        end)
        if selTT and selTT.key == t.key then b.BackgroundColor3 = HL end
    end
    tTraitsSf.CanvasSize = UDim2.new(0, 0, 0, 8 + #list * (h + 2))
end

tRefreshPairs = function()
    clearRows(tPairsSf)
    local h = 26
    for i, p in ipairs(AUTO.traitPairs) do
        local short = p.uid ~= "" and (" #" .. tostring(p.uid):sub(1, 6)) or "  (любой юнит)"
        local b = rowButton(tPairsSf, i, "X  " .. p.name .. short .. "  ->  " .. traitLabel(p.trait), h, function()
            table.remove(AUTO.traitPairs, i)
            saveAuto()
            tRefreshPairs()
            log("трейт-цель удалена")
        end)
        b.TextColor3 = Color3.fromRGB(240, 190, 225)
    end
    tPairsSf.CanvasSize = UDim2.new(0, 0, 0, 8 + math.max(#AUTO.traitPairs, 0) * (h + 2))
end

tStartBtn.MouseButton1Click:Connect(function()
    if traitAutoActive then
        stopTraitAuto("выключено вручную")
    else
        if not selTU and tostring(AUTO.selUid or "") ~= "" then
            for _, e in ipairs(ownedUnits()) do
                if e.uid == tostring(AUTO.selUid) then selTU = e break end
            end
        end
        if not selTU then log("выбери юнита в списке слева") return end
        AUTO.selUid = selTU.uid
        if selTT then
            local found = false
            for _, p in ipairs(AUTO.traitPairs) do
                if tostring(p.uid) == selTU.uid and p.trait == selTT.key then found = true break end
            end
            if not found then
                AUTO.traitPairs[#AUTO.traitPairs + 1] = {
                    uid = selTU.uid, trait = selTT.key, name = selTU.name, traitText = selTT.text,
                }
                if tRefreshPairs then tRefreshPairs() end
            end
        elseif #traitTargetsFor(selTU.uid) == 0 then
            log("выбери трейт-цель справа")
            return
        end
        saveAuto()
        startTraitAuto()
    end
end)

tAddBtn.MouseButton1Click:Connect(function()
    if not selTU then log("выбери юнита слева") return end
    if not selTT then log("выбери трейт справа") return end
    for _, p in ipairs(AUTO.traitPairs) do
        if tostring(p.uid) == selTU.uid and p.trait == selTT.key then
            log("такая трейт-цель уже есть")
            return
        end
    end
    AUTO.traitPairs[#AUTO.traitPairs + 1] = {
        uid = selTU.uid,
        trait = selTT.key,
        name = selTU.name,
        traitText = selTT.text,
    }
    AUTO.selUid = selTU.uid
    saveAuto()
    tRefreshPairs()
    log("трейт-цель: " .. selTU.name .. " #" .. selTU.uid:sub(1, 6) .. " -> " .. selTT.text)
end)

ui.traitWinVisible = function() return tww.Visible end
ui.toggleTraitWin = function(show)
    if show == nil then show = not tww.Visible end
    tww.Visible = show
    if show then
        if not selTU and tostring(AUTO.selUid or "") ~= "" then
            for _, e in ipairs(ownedUnits()) do
                if e.uid == tostring(AUTO.selUid) then selTU = e break end
            end
        end
        tUpdateSel()
        tRefreshUnits()
        tRefreshTraits()
        tRefreshPairs()
    end
end

-- ============ TUTORIAL AUTO-SKIP ============
local tutBusy = false
local tutSeen = setmetatable({}, { __mode = "k" })

local function tFindNet(name)
    local ok, net = pcall(reqAt, "Shared", "Shared", "Network")
    if not ok or type(net) ~= "table" or type(net.lobby) ~= "table" then return nil end
    local e = net.lobby[name]
    if e == nil then return nil end
    if type(e) ~= "table" then return e end
    for _, k in ipairs({ "instance", "Instance", "remote", "event", "RemoteEvent", "value", "obj" }) do
        local v = e[k]
        if v ~= nil and (type(v) == "userdata" or type(v) == "table") then return v end
    end
    if type(e.FireServer) == "function" or type(e.InvokeServer) == "function" or type(e.Call) == "function" then return e end
    return nil
end

local function tCallRemote(remote, ...)
    if remote == nil then return false end
    local args = { ... }
    local ok = pcall(function()
        if type(remote.FireServer) == "function" then remote:FireServer(unpack(args))
        elseif type(remote.InvokeServer) == "function" then remote:InvokeServer(unpack(args))
        elseif type(remote.Call) == "function" then remote:Call(unpack(args)) end
    end)
    return ok
end

local function tClick(btn)
    if type(firesignal) == "function" then
        if pcall(firesignal, btn.MouseButton1Click) then return true end
    end
    if type(getconnections) == "function" then
        if pcall(function()
            for _, c in ipairs(getconnections(btn.MouseButton1Click)) do
                if type(c) == "table" and type(c.Fire) == "function" then c:Fire() end
            end
        end) then return true end
    end
    return false
end

local function tIsTutName(n)
    n = tostring(n):lower()
    return n:find("firstjoin", 1, true) or n:find("tutorial", 1, true) or n:find("pickmeme", 1, true) ~= nil
end

local function tHandle(gui)
    if tutBusy then return end
    tutBusy = true
    task.wait(0.35)
    local skipBtn
    local okDesc, descs = pcall(function() return gui:GetDescendants() end)
    if okDesc and type(descs) == "table" then
        for _, d in ipairs(descs) do
            if d:IsA("TextButton") or d:IsA("ImageButton") then
                local t = string.lower(tostring(d.Text or d.Name))
                if t:find("skip", 1, true) or t:find("пропуст", 1, true) then
                    skipBtn = d
                    break
                end
            end
        end
    end
    if skipBtn then
        log("TUT: жму " .. tostring(skipBtn.Text or skipBtn.Name))
        tClick(skipBtn)
        task.wait(0.7)
    end
    local rem = tFindNet("complete_tutorial")
    if rem ~= nil then
        tCallRemote(rem)
        log("TUT: complete_tutorial отправлен")
    end
    tutBusy = false
end

local function tWatchGui(g)
    pcall(function()
        g.DescendantAdded:Connect(function(d)
            if d:IsA("TextButton") or d:IsA("ImageButton") then
                local t = string.lower(tostring(d.Text or d.Name))
                if t:find("skip", 1, true) or t:find("пропуст", 1, true) then
                    task.defer(function() tHandle(g) end)
                end
            end
        end)
    end)
    tHandle(g)
end

task.spawn(function()
    local ok, pg = pcall(function()
        return game:GetService("Players").LocalPlayer:WaitForChild("PlayerGui", 60)
    end)
    if not ok or not pg then return end
    local function scan()
        for _, c in ipairs(pg:GetChildren()) do
            if not tutSeen[c] then
                tutSeen[c] = true
                if tIsTutName(c.Name) then tWatchGui(c) end
            end
        end
    end
    scan()
    pcall(function()
        pg.ChildAdded:Connect(function(c)
            task.defer(function()
                if not tutSeen[c] then
                    tutSeen[c] = true
                    if tIsTutName(c.Name) then tWatchGui(c) end
                end
            end)
        end)
    end)
end)
