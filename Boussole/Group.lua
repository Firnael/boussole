-- Boussole group: party or raid members on the ribbon, as class-coloured dots with a dark rim.
-- They move all the time, so Ribbon.lua rebuilds the list every frame, from reused tables.
local ADDON, ns = ...
local Plain = ns.Plain

local DOT = "Interface\\CHARACTERFRAME\\TempPortraitAlphaMask" -- a white disc
local RIM = { 0.05, 0.05, 0.05 }
local GREY = { 0.55, 0.55, 0.55 } -- dead, or class unknown
local FAR_INTERVAL = 0.5 -- members on another map: their projection is costlier, and they are far anyway

ns.group = {}

local PARTY, RAID = {}, {}
for i = 1, 4 do PARTY[i] = "party" .. i end
for i = 1, 40 do RAID[i] = "raid" .. i end

local points = {} -- [unit] = point, reused frame after frame
local colors = {} -- [class file] = { r, g, b }

local function ClassColor(unit)
    local _, class = UnitClass(unit)
    class = Plain(class)
    if not class then return GREY end
    if not colors[class] then
        local c = (CUSTOM_CLASS_COLORS or RAID_CLASS_COLORS or {})[class]
        colors[class] = c and { c.r, c.g, c.b } or GREY
    end
    return colors[class]
end

local function Position(unit, p, now)
    local x, y = ns.XY(C_Map.GetPlayerMapPosition(ns.mapID, unit))
    if x then
        p.farAt = nil
        return x, y
    end
    -- On another map: projected onto ours, refreshed now and then only.
    if p.farAt and now - p.farAt < FAR_INTERVAL then return p.farX, p.farY end
    p.farAt = now
    p.farX, p.farY = nil, nil
    local mapID = Plain(C_Map.GetBestMapForUnit(unit))
    if mapID and mapID ~= ns.mapID then
        local mx, my = ns.XY(C_Map.GetPlayerMapPosition(mapID, unit))
        if mx then p.farX, p.farY = ns.ToPlayerMap(mapID, mx, my) end
    end
    return p.farX, p.farY
end

function ns.UpdateGroup()
    local list = ns.group
    wipe(list)
    if not (BoussoleDB.group and ns.MapUsable()) then return end
    local raid = IsInRaid()
    local units = raid and RAID or PARTY
    local now = GetTime()
    for i = 1, raid and GetNumGroupMembers() or GetNumSubgroupMembers() do
        local unit = units[i]
        if unit and UnitExists(unit) and not UnitIsUnit(unit, "player") and UnitIsConnected(unit) then
            local p = points[unit]
            if not p then
                p = {
                    kind = "group", ringFile = DOT, ringColor = RIM, file = DOT,
                    sizeScale = 0.6, innerScale = 0.7,
                }
                points[unit] = p
            end
            local x, y = Position(unit, p, now)
            if x then
                p.x, p.y = x, y
                p.name = Plain(UnitName(unit))
                p.color = UnitIsDeadOrGhost(unit) and GREY or ClassColor(unit)
                list[#list + 1] = p
            end
        end
    end
end
