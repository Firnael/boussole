-- Boussole services: town services the player tracks on the minimap.
-- The game never tells addons where minimap service blips are, so innkeepers,
-- bankers, auctioneers, stable masters, repairers and mailboxes come from
-- QuestieDB (optional). Flight masters come from the client's taxi API.
-- Dungeon and raid entrances ride along: QuestieDB's table, else the client's encounter journal.
local ADDON, ns = ...
local Plain = ns.Plain

-- Only the nearest service of each kind is drawn (Ribbon.lua), within this many yards.
local SERVICE_RANGE = 500
ns.SERVICE_RANGE = SERVICE_RANGE

-- Entrances are landmarks, not destinations: only shown when this close (yards).
local ENTRANCE_RANGE = 150
-- QuestieDB's dungeon table also lists places that are no instance at all.
local NOT_INSTANCES = {
    [2257] = true, -- Deeprun Tram
    [2917] = true, -- Hall of Legends
    [2918] = true, -- Champions' Hall
}

-- QuestieDB NPC flag -> Enum.MinimapTrackingFilter key.
local NPC_SERVICES = {
    { flag = "INNKEEPER", filter = "Innkeeper" },
    { flag = "BANKER", filter = "Banker" },
    { flag = "AUCTIONEER", filter = "Auctioneer" },
    { flag = "STABLEMASTER", filter = "Stablemaster" },
    { flag = "REPAIR", filter = "Repair" },
}
local MAILBOX_NAME = "Mailbox" -- QuestieDB base (English) object name

ns.services = {}    -- current-map points, rebuilt on map or tracking change
local index = {}    -- [continent] = { { filters = {...}, name, world }, ... }
local entrances = {} -- [continent] = { { name, world }, ... }
local indexed = { npcs = 0, mailboxes = 0, entrances = 0, ready = false, error = nil }

---------------------------------------------------------------------------
-- Minimap tracking: which filters are on, and their icons
---------------------------------------------------------------------------
local tracking = { active = {}, icons = {}, available = false }

local function ReadTracking()
    wipe(tracking.active)
    wipe(tracking.icons)
    tracking.available = false
    local mm = C_Minimap
    if not (mm and mm.GetNumTrackingTypes and mm.GetTrackingInfo and mm.GetTrackingFilter
        and Enum and Enum.MinimapTrackingFilter) then
        return
    end
    for i = 1, Plain(mm.GetNumTrackingTypes()) or 0 do
        local info, filter = mm.GetTrackingInfo(i), mm.GetTrackingFilter(i)
        local id = type(filter) == "table" and Plain(filter.filterID)
        if id and type(info) == "table" then
            tracking.available = true
            tracking.icons[id] = tracking.icons[id] or Plain(info.texture)
            if Plain(info.active) then tracking.active[id] = true end
        end
    end
end

local function FilterID(key)
    return Enum.MinimapTrackingFilter[key]
end

local function Active(key)
    local id = FilterID(key)
    return id ~= nil and tracking.active[id] == true
end

local function Icon(key)
    local id = FilterID(key)
    return id and tracking.icons[id]
end

---------------------------------------------------------------------------
-- QuestieDB index, built once per session in a coroutine
---------------------------------------------------------------------------
local function Decode(value)
    if type(value) == "table" then return value end
    if type(value) ~= "string" then return {} end
    local fn = loadstring(value)
    local ok, result = pcall(fn)
    return ok and type(result) == "table" and result or {}
end

local areaToUiMap, subZoneToParent = {}, {}

local function LoadZones()
    local zoneData = LibQuestieDB.Support.Get("ZoneDB") or {}
    local private = zoneData.private or {}
    areaToUiMap = Decode(private.areaIdToUiMapId)
    for k, v in pairs(Decode(private.areaIdToUiMapIdOverride)) do areaToUiMap[k] = v end
    subZoneToParent = Decode(private.subZoneToParentZone)
    for k, v in pairs(Decode(private.subZoneToParentZoneOverride)) do subZoneToParent[k] = v end
end

local function UiMapForArea(areaId)
    local uiMap = areaToUiMap[areaId]
    if (not uiMap or uiMap == 0) and subZoneToParent[areaId] then
        uiMap = areaToUiMap[subZoneToParent[areaId]]
    end
    if uiMap and uiMap ~= 0 then return uiMap end
end

-- QuestieDB masks can exceed 32 bits, so no bit.band.
local function HasBit(mask, value)
    return value and value > 0 and math.floor(mask / value) % 2 == 1
end

local function AddSpawns(spawns, filters, name)
    local count = 0
    for areaId, coords in pairs(spawns or {}) do
        local uiMap = UiMapForArea(areaId)
        if uiMap then
            for _, p in ipairs(coords) do
                if p[1] and p[2] and p[1] >= 0 and p[2] >= 0 then
                    local cont, world = ns.WorldPos(uiMap, p[1] / 100, p[2] / 100)
                    if cont then
                        index[cont] = index[cont] or {}
                        table.insert(index[cont], { filters = filters, name = name, world = world })
                        count = count + 1
                    end
                end
            end
        end
    end
    return count
end

local function AreaName(areaId, fallback)
    local name = C_Map.GetAreaInfo and Plain(C_Map.GetAreaInfo(areaId))
    return (name and name ~= "") and name or fallback
end

-- One entry per place: the Blackrock Mountain or Caverns of Time instances share theirs.
local function IndexEntrances()
    local zoneData = LibQuestieDB.Support.Get("ZoneDB") or {}
    local dungeons = Decode(zoneData.private and zoneData.private.dungeons)
    local areaIds = {}
    for areaId, d in pairs(dungeons) do
        if type(areaId) == "number" and type(d) == "table" and not NOT_INSTANCES[areaId] then
            areaIds[#areaIds + 1] = areaId
        end
    end
    table.sort(areaIds) -- a stable name order where several share an entrance
    local byPlace = {}
    for _, areaId in ipairs(areaIds) do
        local d = dungeons[areaId]
        local name = AreaName(areaId, d[1])
        for _, loc in ipairs(type(d[4]) == "table" and d[4] or {}) do
            local uiMap = loc[1] and UiMapForArea(loc[1])
            local cont, world
            if uiMap and loc[2] and loc[3] then cont, world = ns.WorldPos(uiMap, loc[2] / 100, loc[3] / 100) end
            if cont and name then
                local wx, wy = world:GetXY()
                local key = ("%d:%d:%d"):format(cont, math.floor(wx / 10), math.floor(wy / 10))
                local e = byPlace[key]
                if not e then
                    e = { name = name, world = world, names = { [name] = true } }
                    byPlace[key] = e
                    entrances[cont] = entrances[cont] or {}
                    table.insert(entrances[cont], e)
                    indexed.entrances = indexed.entrances + 1
                elseif not e.names[name] then
                    e.names[name] = true
                    e.name = e.name .. ", " .. name
                end
            end
        end
    end
end

local function BuildIndex()
    LoadZones()
    IndexEntrances()
    local flags = LibQuestieDB.Enum.npcFlags or {}
    local faction = UnitFactionGroup("player") == "Horde" and "H" or "A"
    local Npc, Object = LibQuestieDB.Npc, LibQuestieDB.Object

    for i, id in ipairs(Npc.GetAllIds()) do
        local mask = Npc.npcFlags(id) or 0
        if mask > 0 then
            local filters
            for _, s in ipairs(NPC_SERVICES) do
                if HasBit(mask, flags[s.flag]) then
                    filters = filters or {}
                    filters[#filters + 1] = s.filter
                end
            end
            local friendly = Npc.friendlyToFaction(id)
            if filters and (type(friendly) ~= "string" or friendly == "" or friendly:find(faction, 1, true)) then
                indexed.npcs = indexed.npcs + AddSpawns(Npc.spawns(id), filters, Npc.name(id))
            end
        end
        if i % 200 == 0 then coroutine.yield() end
    end

    local mailbox = { "Mailbox" }
    for i, id in ipairs(Object.GetAllIds()) do
        if Object.GetRaw(id, "name") == MAILBOX_NAME then
            indexed.mailboxes = indexed.mailboxes + AddSpawns(Object.spawns(id), mailbox, Object.name(id))
        end
        if i % 400 == 0 then coroutine.yield() end
    end
    indexed.ready = true
end

local function StartIndex()
    if not LibQuestieDB then
        indexed.error = "QuestieDB absent"
        return
    end
    local ok, msg = LibQuestieDB.RequireContract(4)
    if not ok then
        indexed.error = msg
        return
    end
    local co = coroutine.create(BuildIndex)
    local ticker
    ticker = C_Timer.NewTicker(0, function()
        local okResume, err = coroutine.resume(co)
        if not okResume then
            ticker:Cancel()
            indexed.error = tostring(err)
            ns.Print("erreur à l'indexation des services : " .. indexed.error)
        elseif coroutine.status(co) == "dead" then
            ticker:Cancel()
            ns.RefreshServices()
        end
    end)
end

---------------------------------------------------------------------------
-- Current-map service points
---------------------------------------------------------------------------
local function FirstActive(filters)
    for _, key in ipairs(filters) do
        if Active(key) then return key end
    end
end

local function AddFlightMasters(list)
    if not (Active("TaxiNode") and C_TaxiMap and C_TaxiMap.GetTaxiNodesForMap) then return end
    local factions, hostile = Enum.FlightPathFaction, nil
    if factions then
        hostile = UnitFactionGroup("player") == "Horde" and factions.Alliance or factions.Horde
    end
    for _, node in ipairs(C_TaxiMap.GetTaxiNodesForMap(ns.mapID) or {}) do
        local pos = node.position
        if pos and (hostile == nil or Plain(node.faction) ~= hostile) then
            local x, y = pos:GetXY()
            list[#list + 1] = {
                kind = "service", key = "TaxiNode", x = x, y = y, name = node.name, file = Icon("TaxiNode"),
                atlas = not Icon("TaxiNode") and "TaxiNode_Neutral" or nil, range = SERVICE_RANGE,
            }
        end
    end
end

local function EntranceIcon()
    return ns.AtlasOr("Dungeon", ns.AtlasOr("Raid"))
end

local function AddEntrance(list, x, y, name)
    local atlas = EntranceIcon()
    list[#list + 1] = {
        kind = "dungeon", x = x, y = y, name = name, range = ENTRANCE_RANGE,
        sizeScale = 24 / 18, -- 6 px over the base marker (asked 2026-12-04); still rounded to whole pixels
        atlas = atlas, file = not atlas and "Interface\\Icons\\INV_Misc_Key_03" or nil,
    }
end

local function AddEntrances(list)
    local known = entrances[ns.continent]
    if indexed.entrances > 0 then
        local reach = math.sqrt(ns.mapW ^ 2 + ns.mapH ^ 2) / 2 + ENTRANCE_RANGE
        for _, e in ipairs(known or {}) do
            if ns.Distance2D(e.world, ns.mapCenterWorld) <= reach then
                local x, y = ns.WorldToPlayerMap(ns.continent, e.world)
                if x then AddEntrance(list, x, y, e.name) end
            end
        end
    elseif C_EncounterJournal and C_EncounterJournal.GetDungeonEntrancesForMap then
        local ok, found = pcall(C_EncounterJournal.GetDungeonEntrancesForMap, ns.mapID)
        for _, e in ipairs(ok and type(found) == "table" and found or {}) do
            local x, y = ns.XY(e.position)
            local name = Plain(e.name)
            if x and name then AddEntrance(list, x, y, name) end
        end
    end
end

function ns.RefreshServices()
    ReadTracking()
    local list = {}
    if BoussoleDB.dungeons and ns.MapUsable() then AddEntrances(list) end
    if BoussoleDB.services and ns.MapUsable() then
        AddFlightMasters(list)
        local spawns = index[ns.continent]
        if spawns then
            -- Prefilter in world space (axis-free distance) before the costlier map projection.
            local reach = math.sqrt(ns.mapW ^ 2 + ns.mapH ^ 2) / 2 + SERVICE_RANGE
            for _, s in ipairs(spawns) do
                local key = FirstActive(s.filters)
                if key and ns.Distance2D(s.world, ns.mapCenterWorld) <= reach then
                    local x, y = ns.WorldToPlayerMap(ns.continent, s.world)
                    if x then
                        list[#list + 1] = {
                            kind = "service", key = key, x = x, y = y, name = s.name, file = Icon(key),
                            range = SERVICE_RANGE,
                        }
                    end
                end
            end
        end
    end
    ns.services = list
end

function ns.StartServices()
    ReadTracking()
    StartIndex()
end

function ns.ServicesStatus()
    if indexed.error then return "index : " .. indexed.error end
    if not indexed.ready then return "index en cours de construction" end
    local active = {}
    for _, key in ipairs({ "Innkeeper", "Banker", "Auctioneer", "Stablemaster", "Repair", "Mailbox", "TaxiNode" }) do
        if Active(key) then active[#active + 1] = key end
    end
    return ("index : %d apparitions de PNJ, %d boîtes aux lettres, %d entrées de donjons ; suivi actif : %s ;"
        .. " %d sur cette carte"):format(
        indexed.npcs, indexed.mailboxes, indexed.entrances,
        tracking.available and (#active > 0 and table.concat(active, ", ") or "aucun") or "API absente",
        #ns.services)
end
