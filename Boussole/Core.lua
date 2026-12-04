-- Boussole core: settings, map geometry, coordinate helpers, slash command.
local ADDON, ns = ...

local DEFAULTS = { point = "TOP", x = 0, y = -24, scale = 1, services = true, group = true, dungeons = true }

function ns.Print(msg)
    print("|cffe8c66aBoussole|r " .. msg)
end

-- The Forever client can hand out secret values (instances, restricted contexts); treat them as missing.
local function Plain(v)
    if v ~= nil and issecretvalue and issecretvalue(v) then return nil end
    return v
end
ns.Plain = Plain

-- Positions come back as a Vector2D or, on some Forever APIs, a plain { x, y } table.
function ns.XY(pos)
    if not pos then return end
    local x, y
    if pos.GetXY then x, y = pos:GetXY() else x, y = pos.x, pos.y end
    x, y = Plain(x), Plain(y)
    if x and y and (x ~= 0 or y ~= 0) then return x, y end
end

function ns.AtlasOr(atlas, fallback)
    if C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(atlas) then return atlas end
    return fallback
end

local PI, TWO_PI = math.pi, 2 * math.pi

function ns.Wrap(angle)
    return (angle + PI) % TWO_PI - PI
end

---------------------------------------------------------------------------
-- Map geometry. Every point is kept in the coordinates of the player's
-- current map (0-1, possibly outside that range), so bearings only need the
-- map's size in yards and no assumption about world axes.
---------------------------------------------------------------------------
ns.mapID = nil
ns.mapW, ns.mapH = nil, nil -- yards
ns.continent = nil
ns.mapCenterWorld = nil -- Vector2D, for world-distance prefilters

local function WorldPos(mapID, x, y)
    local ok, cont, world = pcall(C_Map.GetWorldPosFromMapPos, mapID, CreateVector2D(x, y))
    if ok and cont and world then return cont, world end
end
ns.WorldPos = WorldPos

local function Distance2D(a, b)
    local ax, ay = a:GetXY()
    local bx, by = b:GetXY()
    return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2)
end
ns.Distance2D = Distance2D

-- Returns true when the map changed.
function ns.UpdateMap()
    local mapID = Plain(C_Map.GetBestMapForUnit("player"))
    if mapID == ns.mapID then return false end
    ns.mapID, ns.mapW, ns.mapH, ns.continent, ns.mapCenterWorld = mapID, nil, nil, nil, nil
    if mapID then
        -- Maps are axis-aligned with the world, so the edge vectors give the size whatever the axis order.
        local cont, origin = WorldPos(mapID, 0, 0)
        local _, right = WorldPos(mapID, 1, 0)
        local _, bottom = WorldPos(mapID, 0, 1)
        local _, center = WorldPos(mapID, 0.5, 0.5)
        if cont and right and bottom and center then
            local w, h = Distance2D(origin, right), Distance2D(origin, bottom)
            if w > 0 and h > 0 then
                ns.mapW, ns.mapH, ns.continent, ns.mapCenterWorld = w, h, cont, center
            end
        end
    end
    return true
end

function ns.MapUsable()
    return ns.mapID ~= nil and ns.mapW ~= nil
end

-- Player position on the current map, or nil (instances, loading, secret).
function ns.PlayerPos()
    if not ns.MapUsable() then return end
    local pos = C_Map.GetPlayerMapPosition(ns.mapID, "player")
    if not pos then return end
    local x, y = pos:GetXY()
    x, y = Plain(x), Plain(y)
    if x and y and (x ~= 0 or y ~= 0) then return x, y end
end

-- A point of any map, in current-map coordinates. Nil when on another continent.
function ns.ToPlayerMap(mapID, x, y)
    if not ns.MapUsable() or not mapID or not x or not y then return end
    if mapID == ns.mapID then return x, y end
    local cont, world = WorldPos(mapID, x, y)
    if not cont then return end
    return ns.WorldToPlayerMap(cont, world)
end

function ns.WorldToPlayerMap(cont, world)
    if cont ~= ns.continent then return end
    local ok, _, pos = pcall(C_Map.GetMapPosFromWorldPos, cont, world, ns.mapID)
    if ok and pos then return pos:GetXY() end
end

-- Distance (yards) and bearing (radians, same convention as GetPlayerFacing:
-- 0 = north, counterclockwise) from the player to a current-map point.
function ns.Bearing(px, py, tx, ty)
    local east = (tx - px) * ns.mapW
    local north = (py - ty) * ns.mapH
    return math.sqrt(east * east + north * north), math.atan2(-east, north)
end

---------------------------------------------------------------------------
-- Settings and slash command
---------------------------------------------------------------------------
local function InitSettings()
    BoussoleDB = BoussoleDB or {}
    for k, v in pairs(DEFAULTS) do
        if BoussoleDB[k] == nil then BoussoleDB[k] = v end
    end
end

function ns.ResetSettings()
    wipe(BoussoleDB)
    InitSettings()
end

local HELP = {
    "/boussole deplacer (ou clic droit dessus) : débloque la boussole pour la glisser, puis la reverrouille",
    "/boussole taille <50-200> : taille en pourcentage",
    "/boussole services : affiche ou masque les services suivis sur la minimap",
    "/boussole groupe : affiche ou masque les membres du groupe",
    "/boussole donjons : affiche ou masque les entrées de donjons proches",
    "/boussole reset : position et taille par défaut",
    "/boussole etat : ce que la boussole voit en ce moment",
}

SLASH_BOUSSOLE1 = "/boussole"
SlashCmdList.BOUSSOLE = function(msg)
    local cmd, arg = (msg or ""):lower():match("^%s*(%S*)%s*(.-)%s*$")
    if cmd == "deplacer" or cmd == "déplacer" then
        ns.ToggleMove()
    elseif cmd == "taille" then
        local pct = tonumber(arg)
        if not pct or pct < 50 or pct > 200 then
            ns.Print("Donne une taille entre 50 et 200, par exemple /boussole taille 120.")
            return
        end
        BoussoleDB.scale = pct / 100
        ns.ApplyLayout()
    elseif cmd == "services" then
        BoussoleDB.services = not BoussoleDB.services
        ns.Print(BoussoleDB.services and "Services affichés." or "Services masqués.")
        ns.RefreshServices()
    elseif cmd == "groupe" then
        BoussoleDB.group = not BoussoleDB.group
        ns.Print(BoussoleDB.group and "Membres du groupe affichés." or "Membres du groupe masqués.")
    elseif cmd == "donjons" then
        BoussoleDB.dungeons = not BoussoleDB.dungeons
        ns.Print(BoussoleDB.dungeons and "Entrées de donjons affichées." or "Entrées de donjons masquées.")
        ns.RefreshServices()
    elseif cmd == "reset" then
        ns.ResetSettings()
        ns.ApplyLayout()
        ns.Print("Position et taille remises par défaut.")
    elseif cmd == "etat" or cmd == "état" then
        ns.PrintStatus()
    else
        for _, line in ipairs(HELP) do ns.Print(line) end
    end
end

---------------------------------------------------------------------------
-- Boot
---------------------------------------------------------------------------
local boot = CreateFrame("Frame")
boot:RegisterEvent("ADDON_LOADED")
boot:RegisterEvent("PLAYER_LOGIN")
boot:SetScript("OnEvent", function(self, event, arg1)
    if event == "ADDON_LOADED" and arg1 == ADDON then
        InitSettings()
    elseif event == "PLAYER_LOGIN" then
        ns.CreateRibbon()
        ns.StartServices()
    end
end)
