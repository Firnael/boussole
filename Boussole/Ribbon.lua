-- Boussole ribbon: the compass bar itself, redrawn every frame.
-- Smoothness comes from two things: the displayed heading eases towards the
-- real one (frame-rate independent exponential smoothing), and nothing is
-- snapped to the pixel grid, so ticks and markers glide at sub-pixel steps.
local ADDON, ns = ...
local Plain, Wrap = ns.Plain, ns.Wrap

local abs, exp, min, max, floor, rad = math.abs, math.exp, math.min, math.max, math.floor, math.rad

local WIDTH, HEIGHT = 460, 52
local HALF_W = WIDTH / 2 - 10
local HALF_FOV = rad(240) / 2 -- wider than 180 so the ribbon scrolls slower (kinder to frame generation)
local EDGE_FADE = 0.2       -- last fraction of the half-width where things fade out
local EASE_RATE = 14        -- 1/s; higher follows faster, lower glides more
local SNAP_ANGLE = rad(120) -- a jump this large (login, teleport) is not eased
local LINE_Y = -2
local LABEL_Y = LINE_Y - 13
local MARKER_Y = LINE_Y + 13
local DETAIL_Y = LINE_Y - 30
local MARKER_SIZE = 18
local DETAIL_ANGLE = rad(6)
local SLOW_INTERVAL = 0.5   -- map check and source refresh

local WHITE = { 0.92, 0.92, 0.9 }
local GOLD = { 1, 0.82, 0.3 }
local FONT = STANDARD_TEXT_FONT

local frame, heading, shownAlpha
local ticks, pool = {}, {}
local detail, moveBg
local slowClock = SLOW_INTERVAL
local dirtySources, dirtyServices = true, true

local function NoSnap(tex)
    if tex.SetSnapToPixelGrid then
        tex:SetSnapToPixelGrid(false)
        tex:SetTexelSnappingBias(0)
    end
    return tex
end

local function Project(bearing)
    local delta = Wrap(bearing - heading)
    -- Counterclockwise bearings are to the left.
    return -delta / HALF_FOV * HALF_W, abs(delta) / HALF_FOV, delta
end

local function EdgeAlpha(f)
    return max(0, min(1, (1 - f) / EDGE_FADE))
end

local function FormatDistance(yards)
    -- The French client writes yards as "m" too.
    return ("%d m"):format(floor(yards + 0.5))
end

---------------------------------------------------------------------------
-- Construction
---------------------------------------------------------------------------
local CARDINALS = { [0] = "N", [45] = "NE", [90] = "E", [135] = "SE", [180] = "S", [225] = "SO", [270] = "O", [315] = "NO" }

local function BuildLine()
    local clear = CreateColor(WHITE[1], WHITE[2], WHITE[3], 0)
    local solid = CreateColor(WHITE[1], WHITE[2], WHITE[3], 0.45)
    local fade = HALF_W * 2 * 0.22
    local parts = {
        { -HALF_W, -HALF_W + fade, clear, solid },
        { -HALF_W + fade, HALF_W - fade, solid, solid },
        { HALF_W - fade, HALF_W, solid, clear },
    }
    for _, p in ipairs(parts) do
        local tex = NoSnap(frame:CreateTexture(nil, "BORDER"))
        tex:SetColorTexture(1, 1, 1)
        tex:SetGradient("HORIZONTAL", p[3], p[4])
        tex:SetPoint("LEFT", frame, "CENTER", p[1], LINE_Y)
        tex:SetSize(p[2] - p[1], 1)
    end
    -- Centre notch: where you are looking.
    local notch = NoSnap(frame:CreateTexture(nil, "OVERLAY"))
    notch:SetColorTexture(GOLD[1], GOLD[2], GOLD[3], 0.9)
    notch:SetSize(2, 9)
    notch:SetPoint("CENTER", frame, "CENTER", 0, LINE_Y)
end

local function BuildTicks()
    for deg = 0, 345, 15 do
        local tick = { bearing = -rad(deg) } -- compass degrees run clockwise, bearings counterclockwise
        local name = CARDINALS[deg]
        if name and deg % 90 == 0 then
            tick.label = frame:CreateFontString(nil, "OVERLAY")
            tick.label:SetFont(FONT, 13, "OUTLINE")
            local c = deg == 0 and GOLD or WHITE
            tick.label:SetTextColor(c[1], c[2], c[3])
            tick.label:SetText(name)
            tick.y, tick.maxAlpha = LABEL_Y, 1
        elseif name then
            tick.label = frame:CreateFontString(nil, "OVERLAY")
            tick.label:SetFont(FONT, 9, "OUTLINE")
            tick.label:SetTextColor(WHITE[1], WHITE[2], WHITE[3])
            tick.label:SetText(name)
            tick.y, tick.maxAlpha = LABEL_Y + 1, 0.6
        else
            tick.tex = NoSnap(frame:CreateTexture(nil, "ARTWORK"))
            tick.tex:SetColorTexture(WHITE[1], WHITE[2], WHITE[3])
            tick.tex:SetSize(1, 4)
            tick.y, tick.maxAlpha = LINE_Y - 3, 0.4
        end
        ticks[#ticks + 1] = tick
    end
end

local function Marker(i)
    local m = pool[i]
    if m then return m end
    m = {}
    m.tex = NoSnap(frame:CreateTexture(nil, "ARTWORK"))
    m.inner = NoSnap(frame:CreateTexture(nil, "ARTWORK"))
    m.inner:SetPoint("CENTER", m.tex, "CENTER")
    m.text = frame:CreateFontString(nil, "OVERLAY")
    m.text:SetFont(FONT, 10, "OUTLINE")
    m.text:SetTextColor(GOLD[1], GOLD[2], GOLD[3])
    pool[i] = m
    return m
end

---------------------------------------------------------------------------
-- Per-frame rendering
---------------------------------------------------------------------------
local function DrawTicks()
    for _, t in ipairs(ticks) do
        local x, f = Project(t.bearing)
        local region = t.label or t.tex
        if f > 1 then
            region:Hide()
        else
            region:SetPoint("CENTER", frame, "CENTER", x, t.y)
            region:SetAlpha(EdgeAlpha(f) * t.maxAlpha)
            region:Show()
        end
    end
end

local FULL = { 0, 1, 0, 1 }
local NO_TINT = { 1, 1, 1 }

-- An atlas, or a file with optional texture coordinates; tinted by `color` (pooled textures reset).
local function Paint(tex, atlas, file, coords, color)
    if atlas then
        tex:SetAtlas(atlas)
    else
        tex:SetTexture(file)
        local c = coords or FULL
        tex:SetTexCoord(c[1], c[2], c[3], c[4])
    end
    color = color or NO_TINT
    tex:SetVertexColor(color[1], color[2], color[3])
end

local function HasRing(p)
    return p.ring ~= nil or p.ringFile ~= nil
end

-- A point is one icon, or a ring with an icon inside (quests, group members).
local function SetIcon(m, p)
    local key = table.concat({ tostring(p.ring or p.ringFile), tostring(p.ringColor), tostring(p.atlas or p.file),
        tostring(p.coords), tostring(p.color), tostring(p.innerWhite) }, "|")
    if m.iconKey == key then return end
    m.iconKey = key
    if HasRing(p) then
        Paint(m.tex, p.ring, p.ringFile, nil, p.ringColor)
        Paint(m.inner, p.atlas, p.file, p.coords, p.color)
        -- Desaturated yellow art turns near white, like the world map's in-progress dots.
        m.inner:SetDesaturated(p.innerWhite == true)
    else
        Paint(m.tex, p.atlas, p.file, p.coords, p.color)
    end
end

-- Icon sizes land on whole screen pixels so the art stays sharp; positions stay sub-pixel for smoothness.
-- With `parity` (a pixel count), the result has the same parity, so a centred inner icon sits on
-- whole pixels inside its ring rather than half a pixel off.
local function PixelSize(size, parity)
    local px = 768 / select(2, GetPhysicalScreenSize()) / frame:GetEffectiveScale()
    local count = max(1, floor(size / px + 0.5))
    if parity and count % 2 ~= parity % 2 then count = count - 1 end
    return max(1, count) * px, count
end

local used, best, bestDelta

local function DrawPoint(p, px, py)
    local dist, bearing = ns.Bearing(px, py, p.x, p.y)
    if p.range and dist > p.range then return end
    local x, f, delta = Project(bearing)
    local alpha
    if f > 1 then
        if not p.tracked then return end
        -- A tracked target behind you waits at the edge on the side to turn to.
        x, alpha = delta > 0 and -HALF_W or HALF_W, 0.75
    else
        alpha = p.tracked and max(0.75, EdgeAlpha(f)) or EdgeAlpha(f)
        if abs(delta) < DETAIL_ANGLE and (not bestDelta or abs(delta) < bestDelta) then
            best, bestDelta = p, abs(delta)
            p.dist = dist
        end
    end
    used = used + 1
    local m = Marker(used)
    SetIcon(m, p)
    local size, pixels = PixelSize(MARKER_SIZE * (p.tracked and 1.15 or 1) * (p.sizeScale or 1))
    m.tex:SetSize(size, size)
    m.tex:SetPoint("CENTER", frame, "CENTER", x, MARKER_Y)
    m.tex:SetDrawLayer("ARTWORK", p.tracked and 6 or 1)
    m.tex:SetAlpha(alpha)
    m.tex:Show()
    if HasRing(p) then
        local inner = PixelSize(size * (p.innerScale or 0.6), pixels)
        m.inner:SetSize(inner, inner)
        m.inner:SetDrawLayer("ARTWORK", p.tracked and 7 or 2)
        m.inner:SetAlpha(alpha)
        m.inner:Show()
    else
        m.inner:Hide()
    end
    if p.tracked then
        local text = FormatDistance(dist)
        if m.textValue ~= text then
            m.text:SetText(text)
            m.textValue = text
        end
        m.text:SetPoint("BOTTOM", m.tex, "TOP", 0, p.textGap or 1)
        m.text:SetAlpha(alpha)
        m.text:Show()
    else
        m.text:Hide()
    end
end

local detailValue
local nearest = {} -- [service key] = point, rebuilt every frame

local function DrawMarkers()
    used, best, bestDelta = 0, nil, nil
    local px, py = ns.PlayerPos()
    if px then
        -- One marker per kind of service, the nearest: a city holds dozens of mailboxes and repairers.
        wipe(nearest)
        for _, p in ipairs(ns.services) do
            local dist = ns.Bearing(px, py, p.x, p.y)
            if dist <= (p.range or math.huge) then
                local key = p.key or p
                local cur = nearest[key]
                if not cur or dist < cur.near then
                    p.near = dist
                    nearest[key] = p
                end
            end
        end
        -- Walk the list again rather than pairs(): a stable order keeps each marker on its pool slot.
        for _, p in ipairs(ns.services) do
            if nearest[p.key or p] == p then DrawPoint(p, px, py) end
        end
        ns.UpdateGroup()
        for _, p in ipairs(ns.group) do DrawPoint(p, px, py) end
        for _, p in ipairs(ns.points) do DrawPoint(p, px, py) end
    end
    for i = used + 1, #pool do
        pool[i].tex:Hide()
        pool[i].inner:Hide()
        pool[i].text:Hide()
    end
    if best and best.name then
        local text = best.name .. "  ·  " .. FormatDistance(best.dist)
        if detailValue ~= text then
            detail:SetText(text)
            detailValue = text
        end
        detail:Show()
    else
        detail:Hide()
    end
end

local function OnUpdate(self, elapsed)
    slowClock = slowClock + elapsed
    if slowClock >= SLOW_INTERVAL then
        slowClock = 0
        if ns.UpdateMap() then dirtyServices = true end
        dirtySources = true
    end
    if dirtyServices then
        dirtyServices = false
        ns.RefreshServices()
    end
    if dirtySources then
        dirtySources = false
        ns.RefreshSources()
    end

    local facing = Plain(GetPlayerFacing())
    local k = 1 - exp(-EASE_RATE * elapsed)
    -- Fade the whole ribbon out where the game hides the facing (most instances).
    local wantAlpha = facing and 1 or 0
    shownAlpha = shownAlpha + (wantAlpha - shownAlpha) * k
    frame:SetAlpha(shownAlpha)
    if not facing then return end

    if not heading then
        heading = facing
    else
        local d = Wrap(facing - heading)
        heading = abs(d) > SNAP_ANGLE and facing or Wrap(heading + d * k)
    end
    DrawTicks()
    DrawMarkers()
end

---------------------------------------------------------------------------
-- Layout, move mode
---------------------------------------------------------------------------
function ns.ApplyLayout()
    if not frame then return end
    local db = BoussoleDB
    frame:ClearAllPoints()
    frame:SetPoint(db.point, UIParent, db.relPoint or db.point, db.x, db.y)
    frame:SetScale(db.scale)
end

local moving = false

-- Locked, the ribbon takes right-clicks only (to unlock it): left-clicks go through to the world.
-- Without SetPassThroughButtons it stays click-through and only /boussole deplacer moves it.
local function ApplyMouse()
    local passThrough = frame.SetPassThroughButtons ~= nil
    frame:EnableMouse(moving or passThrough)
    if passThrough then
        if moving then frame:SetPassThroughButtons() else frame:SetPassThroughButtons("LeftButton") end
    end
end

function ns.ToggleMove()
    -- SetPassThroughButtons is blocked in combat.
    if InCombatLockdown() and frame.SetPassThroughButtons then
        ns.Print("Pas pendant un combat.")
        return
    end
    moving = not moving
    ApplyMouse()
    frame:SetMovable(moving)
    moveBg:SetShown(moving)
    if moving then
        frame:RegisterForDrag("LeftButton")
        ns.Print("Glisse la boussole à la souris, puis clic droit dessus pour la verrouiller.")
    else
        frame:RegisterForDrag()
        ns.Print("Boussole verrouillée.")
    end
end

local function OnMouseUp(_, button)
    if button == "RightButton" then ns.ToggleMove() end
end

local function OnDragStop(self)
    self:StopMovingOrSizing()
    local point, _, relPoint, x, y = self:GetPoint(1)
    BoussoleDB.point, BoussoleDB.relPoint, BoussoleDB.x, BoussoleDB.y = point, relPoint, x, y
end

---------------------------------------------------------------------------
-- Events: refresh sources as soon as something they read changes
---------------------------------------------------------------------------
local EVENTS = {
    SUPER_TRACKING_CHANGED = "sources",
    USER_WAYPOINT_UPDATED = "sources",
    QUEST_LOG_UPDATE = "sources",
    QUEST_POI_UPDATE = "sources",
    PLAYER_DEAD = "sources",
    PLAYER_ALIVE = "sources",
    PLAYER_UNGHOST = "sources",
    MINIMAP_UPDATE_TRACKING = "services",
    ZONE_CHANGED_NEW_AREA = "map",
    ZONE_CHANGED = "map",
    ZONE_CHANGED_INDOORS = "map",
    PLAYER_ENTERING_WORLD = "map",
}

local function OnEvent(self, event)
    local what = EVENTS[event]
    if what == "map" or event == "SUPER_TRACKING_CHANGED" then
        ns.ForgetQuestZones()
    end
    if what == "map" then
        if ns.UpdateMap() then dirtyServices = true end
        dirtySources = true
    elseif what == "services" then
        dirtyServices = true
    else
        dirtySources = true
    end
end

function ns.CreateRibbon()
    frame = CreateFrame("Frame", "BoussoleFrame", UIParent)
    frame:SetSize(WIDTH, HEIGHT)
    frame:SetFrameStrata("MEDIUM")
    pcall(ApplyMouse) -- right-clicks only; a /reload in combat leaves it click-through
    frame:SetClampedToScreen(true)
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", OnDragStop)
    frame:SetScript("OnMouseUp", OnMouseUp)

    moveBg = frame:CreateTexture(nil, "BACKGROUND")
    moveBg:SetAllPoints()
    moveBg:SetColorTexture(0.2, 0.5, 1, 0.25)
    moveBg:Hide()

    BuildLine()
    BuildTicks()
    detail = frame:CreateFontString(nil, "OVERLAY")
    detail:SetFont(FONT, 11, "OUTLINE")
    detail:SetTextColor(WHITE[1], WHITE[2], WHITE[3])
    detail:SetPoint("CENTER", frame, "CENTER", 0, DETAIL_Y)
    detail:Hide()

    shownAlpha = 0
    frame:SetAlpha(0)
    ns.ApplyLayout()

    for event in pairs(EVENTS) do
        pcall(frame.RegisterEvent, frame, event) -- some events may not exist on this client
    end
    frame:SetScript("OnEvent", OnEvent)
    frame:SetScript("OnUpdate", OnUpdate)
end

function ns.PrintStatus()
    local facing = Plain(GetPlayerFacing())
    local px, py = ns.PlayerPos()
    ns.Print(("carte %s (%s), orientation %s, position %s"):format(
        tostring(ns.mapID),
        ns.MapUsable() and ("%d x %d m"):format(ns.mapW, ns.mapH) or "taille inconnue",
        facing and ("%d°"):format(floor((360 - math.deg(facing)) % 360 + 0.5)) or "masquée",
        px and ("%.3f, %.3f"):format(px, py) or "inconnue"))
    ns.Print(("%d repère(s) suivi(s) : waypoint, quête, TomTom, cadavre"):format(#ns.points))
    ns.Print("services : " .. ns.ServicesStatus())
    ns.Print(("groupe : %s, %d membre(s) placé(s)"):format(BoussoleDB.group and "affiché" or "masqué", #ns.group))
    ns.PrintQuestDiagnostic()
    ns.PrintTomTomDiagnostic()
    ns.PrintSourceErrors()
end
