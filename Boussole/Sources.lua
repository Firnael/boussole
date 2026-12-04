-- Boussole sources: Blizzard waypoint, super-tracked quest, TomTom waypoints, the player's corpse.
-- Each point: { kind, x, y (current-map coords), name, atlas | file, tracked, range? }
local ADDON, ns = ...
local Plain = ns.Plain

ns.points = {}

-- The 64 px "Modern" dot: the classic GoldGreenDot is 16 px and blurs once scaled up on the ribbon,
-- and GoldGreenDotNew does not show in game (probably its unusual 144-byte TGA ID field).
local TOMTOM_ICON = "Interface\\AddOns\\TomTom\\Images\\Modern\\Waypoints\\WaypointDotGreen"

local AtlasOr = ns.AtlasOr

-- The minimap's tombstone, for a client without the navigation atlas.
local CORPSE_FILE = "Interface\\Minimap\\POIIcons"
local CORPSE_COORDS = { 0.56640625, 0.6328125, 0.001953125, 0.03515625 }

local function AddUserWaypoint(list)
    if not (C_Map.HasUserWaypoint and C_Map.HasUserWaypoint()) then return end
    local wp = C_Map.GetUserWaypoint()
    if not (wp and wp.position) then return end
    -- Forever hands back a plain { x, y } table here, not a Vector2D with GetXY().
    local wx, wy = ns.XY(wp.position)
    local x, y = ns.ToPlayerMap(Plain(wp.uiMapID), wx, wy)
    if not x then return end
    local tracked = C_SuperTrack and C_SuperTrack.IsSuperTrackingUserWaypoint
        and Plain(C_SuperTrack.IsSuperTrackingUserWaypoint()) == true
    list[#list + 1] = {
        kind = "waypoint", x = x, y = y, name = "Repère", tracked = tracked,
        atlas = AtlasOr(tracked and "Waypoint-MapPin-Tracked" or "Waypoint-MapPin-Untracked", "Waypoint-MapPin-Tracked"),
        sizeScale = 2, -- the pin is small inside its atlas, with a wide empty margin
    }
end

local function QuestOnMap(questID, mapID)
    for _, info in ipairs(C_QuestLog.GetQuestsOnMap(mapID) or {}) do
        if Plain(info.questID) == questID then
            local x, y = Plain(info.x), Plain(info.y)
            if x and y then return x, y end
        end
    end
end

local function ContinentMap(mapID)
    local info = C_Map.GetMapInfo(mapID)
    while info and info.mapType and info.mapType > Enum.UIMapType.Continent and info.parentMapID and info.parentMapID > 0 do
        info = C_Map.GetMapInfo(info.parentMapID)
    end
    if info and info.mapType == Enum.UIMapType.Continent then return info.mapID end
end

-- The quest's zone when it is not the player's: found once by scanning the continent's zones.
local questZone = {} -- [questID] = mapID | false

local function FindQuestZone(questID)
    if questZone[questID] ~= nil then return questZone[questID] end
    questZone[questID] = false
    local continent = ns.mapID and ContinentMap(ns.mapID)
    if continent and C_Map.GetMapChildrenInfo then
        for _, child in ipairs(C_Map.GetMapChildrenInfo(continent, Enum.UIMapType.Zone, true) or {}) do
            if QuestOnMap(questID, child.mapID) then
                questZone[questID] = child.mapID
                break
            end
        end
    end
    return questZone[questID]
end

function ns.ForgetQuestZones()
    wipe(questZone)
end

local function QuestPosition(questID)
    if C_QuestLog.GetNextWaypointForMap then
        -- Already routed: when the objective is in another zone, this is the next exit towards it.
        local x, y = C_QuestLog.GetNextWaypointForMap(questID, ns.mapID)
        x, y = Plain(x), Plain(y)
        if x and y then return x, y, "route" end
    end
    if not C_QuestLog.GetQuestsOnMap then return end
    local x, y = QuestOnMap(questID, ns.mapID)
    if x then return x, y, "carte" end
    local zone = FindQuestZone(questID)
    if zone then
        x, y = QuestOnMap(questID, zone)
        if x then
            x, y = ns.ToPlayerMap(zone, x, y)
            if x then return x, y, "zone " .. zone end
        end
        questZone[questID] = nil -- moved or gone: rescan next time
    end
end

local function AddSuperTrackedQuest(list)
    if not (C_SuperTrack and C_SuperTrack.GetSuperTrackedQuestID) then return end
    local questID = Plain(C_SuperTrack.GetSuperTrackedQuestID())
    if not questID or questID <= 0 then return end
    local x, y = QuestPosition(questID)
    if not x then return end
    local complete = C_QuestLog.IsComplete and Plain(C_QuestLog.IsComplete(questID))
    -- The game's own quest button: round ring, "..." while in progress, "?" once ready to hand in.
    list[#list + 1] = {
        kind = "quest", x = x, y = y, tracked = true,
        name = C_QuestLog.GetTitleForQuestID and C_QuestLog.GetTitleForQuestID(questID) or "Quête",
        ring = AtlasOr("UI-QuestPoi-QuestNumber-SuperTracked", "UI-QuestPoi-QuestNumber"),
        atlas = complete and AtlasOr("UI-QuestIcon-TurnIn-Normal", "UI-QuestPoi-QuestBangTurnIn")
            or AtlasOr("Quest-In-Progress-Icon-yellow", "QuestNormal"),
        -- Ring kept tight around the icon; the icon itself is 1.4 x 0.77 ≈ 1.08 marker sizes.
        innerScale = 0.77, sizeScale = 1.4,
        innerWhite = not complete, -- the yellow "..." vanishes on the yellow ring
    }
end

local function TomTomArrowTarget()
    local private = TomTom and TomTom.private
    if private and private.GetCrazyArrowTarget then
        local ok, uid = pcall(private.GetCrazyArrowTarget)
        if ok then return uid end
    end
end

local function AddTomTom(list)
    if not (TomTom and type(TomTom.waypoints) == "table") then return end
    local target = TomTomArrowTarget()
    for mapID, byKey in pairs(TomTom.waypoints) do
        for _, uid in pairs(byKey) do
            if type(uid) == "table" and uid[2] and uid[3] then
                local x, y = ns.ToPlayerMap(mapID, uid[2], uid[3])
                if x then
                    list[#list + 1] = {
                        kind = "tomtom", x = x, y = y, file = TOMTOM_ICON,
                        name = uid.title or "TomTom", tracked = uid == target,
                        textGap = 3, -- the dot fills its whole image, the atlas icons have a margin
                    }
                end
            end
        end
    end
end

-- The corpse, while a ghost. The game gives its position only on a map that holds it: the player's
-- map when they died in the same zone, else one of its parents (continent).
local function AddCorpse(list)
    if not (UnitIsGhost("player") and C_DeathInfo and C_DeathInfo.GetCorpseMapPosition) then return end
    local mapID = ns.mapID
    while mapID and mapID > 0 do
        local ok, pos = pcall(C_DeathInfo.GetCorpseMapPosition, mapID)
        local cx, cy = ns.XY(ok and pos)
        if cx then
            local x, y = ns.ToPlayerMap(mapID, cx, cy)
            if not x then return end
            local atlas = AtlasOr("Navigation-Tombstone-Icon")
            list[#list + 1] = {
                kind = "corpse", x = x, y = y, name = "Ton corps", tracked = true,
                atlas = atlas, file = not atlas and CORPSE_FILE or nil, coords = not atlas and CORPSE_COORDS or nil,
            }
            return
        end
        local info = C_Map.GetMapInfo(mapID)
        mapID = info and Plain(info.parentMapID)
    end
end

-- Diagnostic for /boussole etat: what every candidate API says about the super-tracked quest.
local function Show(...)
    local out = {}
    for i = 1, select("#", ...) do
        local v = select(i, ...)
        if type(v) == "table" and v.GetXY then
            local x, y = v:GetXY()
            v = ("(%s, %s)"):format(tostring(Plain(x)), tostring(Plain(y)))
        elseif v ~= nil and issecretvalue and issecretvalue(v) then
            v = "<secret>"
        end
        out[#out + 1] = tostring(v)
    end
    return #out > 0 and table.concat(out, " ") or "rien"
end

local function Try(label, fn, ...)
    if type(fn) ~= "function" then
        ns.Print(label .. " : absente")
        return
    end
    local packed = { pcall(fn, ...) }
    if not packed[1] then
        ns.Print(label .. " : erreur " .. tostring(packed[2]))
    else
        ns.Print(label .. " : " .. Show(unpack(packed, 2, table.maxn(packed))))
    end
end

function ns.PrintQuestDiagnostic()
    local st, ql = C_SuperTrack or {}, C_QuestLog or {}
    local questID = st.GetSuperTrackedQuestID and Plain(st.GetSuperTrackedQuestID())
    ns.Print(("quête super-suivie : %s, type de suivi prioritaire : %s"):format(
        tostring(questID), st.GetHighestPrioritySuperTrackingType and Show(st.GetHighestPrioritySuperTrackingType()) or "absente"))
    if not questID or questID <= 0 then return end
    Try("GetNextWaypointForMap", ql.GetNextWaypointForMap, questID, ns.mapID)
    Try("GetNextWaypoint", ql.GetNextWaypoint, questID)
    Try("QuestPOIGetIconInfo", QuestPOIGetIconInfo, questID)
    Try("C_Navigation.GetDistance", C_Navigation and C_Navigation.GetDistance)
    local found = 0
    if ql.GetQuestsOnMap then
        local list = ql.GetQuestsOnMap(ns.mapID) or {}
        for _, info in ipairs(list) do
            if Plain(info.questID) == questID then found = found + 1 end
        end
        ns.Print(("GetQuestsOnMap : %d quête(s) sur la carte, la nôtre %s"):format(#list, found > 0 and "dedans" or "absente"))
    end
    local continent = ns.mapID and ContinentMap(ns.mapID)
    ns.Print(("continent : %s, zone de la quête : %s"):format(tostring(continent), tostring(FindQuestZone(questID))))
    local x, y, how = QuestPosition(questID)
    ns.Print(x and ("position retenue : %.3f, %.3f (%s)"):format(x, y, how) or "position retenue : aucune")
end

-- Diagnostic for /boussole etat: every TomTom waypoint and where it lands on the current map.
function ns.PrintTomTomDiagnostic()
    if not TomTom then
        ns.Print("TomTom : absent")
        return
    end
    if type(TomTom.waypoints) ~= "table" then
        ns.Print("TomTom.waypoints : " .. type(TomTom.waypoints))
        return
    end
    local target, n = TomTomArrowTarget(), 0
    for mapID, byKey in pairs(TomTom.waypoints) do
        for key, uid in pairs(byKey) do
            n = n + 1
            if type(uid) ~= "table" then
                ns.Print(("TomTom %s : %s"):format(tostring(key), type(uid)))
            else
                local x, y = ns.ToPlayerMap(mapID, uid[2], uid[3])
                ns.Print(("TomTom carte %s (uid %s), %s, %s -> %s%s"):format(
                    tostring(mapID), tostring(uid[1]), tostring(uid[2]), tostring(uid[3]),
                    x and ("%.3f, %.3f"):format(x, y) or "hors carte",
                    uid == target and ", cible de la flèche" or ""))
            end
        end
    end
    if n == 0 then ns.Print("TomTom : aucun waypoint dans TomTom.waypoints") end
end

local SOURCES = {
    { "repère", AddUserWaypoint },
    { "quête", AddSuperTrackedQuest },
    { "TomTom", AddTomTom },
    { "cadavre", AddCorpse },
}
ns.sourceErrors = {} -- [source name] = last error, shown by /boussole etat

-- Cheap enough to run twice a second; services are refreshed separately (Services.lua).
-- Each source runs protected: one failing API must not hide the others' points.
function ns.RefreshSources()
    local list = {}
    if ns.MapUsable() then
        for _, s in ipairs(SOURCES) do
            local ok, err = pcall(s[2], list)
            if not ok then ns.sourceErrors[s[1]] = tostring(err) end
        end
    end
    ns.points = list
end

function ns.PrintSourceErrors()
    for name, err in pairs(ns.sourceErrors) do
        ns.Print(("erreur source %s : %s"):format(name, err))
    end
end
