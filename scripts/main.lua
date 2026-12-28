-- VaderImmortal_bhaptics
-- UE4SS Lua mod for Vader Immortal, episodes I to III (ILMxLAB, Unreal Engine 4.19)
-- Triggers haptic feedback on bHaptics devices via bhaptics_wrapper.dll
--
-- The same file runs in all three episodes. What an episode doesn't have (the Force in
-- episode I, blasters before episode III, ...) reads as nil and is skipped.
--
-- NO HOOKS ON PURPOSE. With a single blueprint hook, UE4SS looks up the full name of every
-- blueprint function the game calls, which froze another game on Unreal 4.19. Everything
-- here is read from the game's objects instead, in one loop.

-- From the bHaptics developer portal. While they are empty, the mod only logs
-- the effects instead of playing them.
local APP_ID  = "6b2be38a9ef0984122e01e0d"
local API_KEY = "CsluR3DSP09dufzIgmDr"

local MOD_VERSION = "1.0.1"  -- keep in sync with the release tag (v1.0.1)
local MOD_TAG     = "[VaderImmortal_bhaptics] "
local DEBUG       = false    -- true: log effects, state changes and timing. Set to false for a release!
local DEBUG_SCENES = false   -- true: also log cutscenes and levels, with a short stutter every second. Needs DEBUG
local TEST_CHAPTERS = false  -- true: unlock all chapters in the main menu, to test a certain scene. Back up the saves first!

-- ─── Tuning ───────────────────────────────────────────────────────────────────

local PAUSE_MS      = 10     -- pause between two passes
local SLOW_MS       = 100    -- health, holsters, camera shakes
local HIT_MS        = 40     -- how often the game is asked for hits
local HIT_WINDOW    = 0.2    -- a hit is "recent" for so many seconds
local SEARCH_MS     = 2000   -- how often the local player is searched for at the start
local READY_MS      = 2000   -- the same player has to be there for so long and for
local READY_PASSES  = 40     -- so many passes before any of its functions is called
local SETTLE_MS     = 1000   -- nothing but loops plays right after that

local HUM_MS        = 180    -- lightsaber: the 200 ms pattern starts again after this time
local HUM_IDLE      = 0.35   -- intensity while the saber is held still
local HUM_SLOW      = 100    -- blade speed (cm/s) where the intensity begins to rise
local HUM_FAST      = 1200   -- blade speed with full intensity
local HUM_MAX       = 20000  -- anything faster is a jump, e.g. into the other hand
local FORCE_MS      = 980    -- Force: the 1 s pattern starts again after this time
local CHOKE_MS      = 980    -- same for being choked
local CHOKE_SHORT_MS = 2000  -- darkness alone is a choke for so long, then Vader has to be choking the player
local CHOKE_MAX_MS  = 20000  -- a choke that seems to be longer isn't one anymore
local BLAST_NEAR    = 600    -- damage from closer than this (cm) could be a bomb

local LOW_HEALTH    = 0.35   -- heartbeat below this share of the maximum health
local HEARTBEAT_MS  = 1000
local FALL_SOFT     = 100    -- falling so far (cm) is the softest landing
local FALL_HARD     = 800    -- and so far the hardest

-- ─── Logging ──────────────────────────────────────────────────────────────────

local function Log(msg)
    print(MOD_TAG .. tostring(msg) .. "\n")
end

local function Debug(fmt, ...)
    if DEBUG then Log(string.format(fmt, ...)) end
end

local reportedErrors = {}
local function LogOnce(msg)
    if reportedErrors[msg] then return end
    reportedErrors[msg] = true
    Log(msg)
end

-- ─── Load wrapper ─────────────────────────────────────────────────────────────

local ok, bhaptics = pcall(require, "bhaptics_wrapper")
if not ok then
    Log("ERROR: Could not load bhaptics_wrapper.dll")
    Log(tostring(bhaptics))
    return
end

-- UE4SS 3.0.1 doesn't run anything in the game thread of this game by itself, so
-- game_thread.dll does it. See native\game_thread.c, also for the odd way to call it.
local IsGameThread, Prepare, StartPump
local nativeLog
do
    local path = package.searchpath("game_thread", package.cpath)
    local function Load(name)
        return path and package.loadlib(path, name) or nil
    end
    local isGameThread = Load("is_game_thread")
    Prepare, StartPump = Load("prepare"), Load("start_pump")
    if not isGameThread or not Prepare or not StartPump then
        Log("ERROR: Could not load game_thread.dll")
        return
    end
    IsGameThread = function() return isGameThread(true) == true end
    IsGameThread()      -- finds the main thread, which takes a moment
    nativeLog = path:gsub("%.dll$", ".log")
end

local function LogNative()
    local file = io.open(nativeLog, "r")
    if not file then return end
    for line in file:lines() do Log("  " .. line) end
    file:close()
end

local LOG_ONLY = APP_ID == "" or API_KEY == ""

-- ─── bHaptics play helpers ────────────────────────────────────────────────────
-- Event names are CamelCase here for readability; they are converted to lower
-- case, as in the developer portal, before they go to the SDK.

local function Play(eventName, intensity, angleX)
    if LOG_ONLY then return end
    local reqId = bhaptics.play_param(eventName:lower(), 0, intensity, 1.0, angleX, 0.0)
    if type(reqId) == "number" and reqId < 0 then
        LogOnce("Could not play '" .. eventName:lower() .. "' - does the event exist in the developer portal?")
    end
end

local function Effect(eventName, intensity, angleX)
    intensity = intensity or 1.0
    angleX    = (angleX or 0.0) % 360
    Debug("Effect %s (intensity %.2f, angle %.0f)", eventName, intensity, angleX)
    Play(eventName, intensity, angleX)
end

local function NowMs()
    return os.clock() * 1000
end

-- Patterns that are repeated as long as something lasts. Only begin and end are logged.
local loops = {}        -- event name -> time of the last start

local function StopLoop(eventName)
    if not loops[eventName] then return end
    loops[eventName] = nil
    Debug("Loop %s ends", eventName)
    if LOG_ONLY then return end
    local ran, err = pcall(bhaptics.stop_by_event_id, eventName:lower())
    if not ran then LogOnce("Could not stop '" .. eventName:lower() .. "': " .. tostring(err)) end
end

local function Loop(eventName, active, ms, intensity)
    if not active then return StopLoop(eventName) end
    local last = loops[eventName]
    if last and NowMs() - last < ms then return end
    if not last then Debug("Loop %s begins", eventName) end
    loops[eventName] = NowMs()
    Play(eventName, intensity or 1.0, 0.0)
end

local function StopLoops()
    for eventName in pairs(loops) do StopLoop(eventName) end    -- clearing the current entry is fine
end

-- ─── General helpers ──────────────────────────────────────────────────────────

-- True if the same key was used less than ms ago
local lastUse = {}
local function Throttled(key, ms)
    local now = NowMs()
    if lastUse[key] and now - lastUse[key] < ms then return true end
    lastUse[key] = now
    return false
end

local function IsValid(obj)
    if obj == nil then return false end
    local ran, valid = pcall(function() return obj:IsValid() end)
    return ran and valid == true
end

-- Object property, nil if it isn't a valid object
-- Property names have to be fixed text: UE4SS 3.0.1 remembers their address in memory.
local function Prop(obj, name)
    if obj == nil then return nil end
    local ran, value = pcall(function() return obj[name] end)
    if ran and IsValid(value) then return value end
    return nil
end

-- Number, enum or boolean property. Also nil if this episode doesn't have it.
local function Value(obj, name)
    if obj == nil then return nil end
    local ran, value = pcall(function() return obj[name] end)
    if ran and (type(value) == "number" or type(value) == "boolean") then return value end
    return nil
end

local function Struct(obj, name)
    if obj == nil then return nil end
    local ran, value = pcall(function() return obj[name] end)
    return ran and value or nil
end

-- False if game_thread.dll didn't recognize the engine function that is needed to call the game's
-- functions. Everything that is only read from properties still works then.
local canCall = false

-- Result of a function of an object, nil if that fails
local function Call(obj, name, ...)
    if obj == nil or not canCall then return nil end
    local args = { ... }
    local ran, value = pcall(function() return obj[name](obj, table.unpack(args)) end)
    if ran then return value end
    LogOnce("Could not call " .. name .. ": " .. tostring(value))
    return nil
end

local function PathOf(obj)
    if not IsValid(obj) then return nil end
    local ran, name = pcall(function() return obj:GetFullName() end)
    if not ran or type(name) ~= "string" then return nil end
    return name:match("^%S+%s+(.+)$") or name
end

local function ShortName(obj)
    local path = PathOf(obj)
    return path and path:match("[^./:]+$") or "none"
end

local function AddressOf(obj)
    if obj == nil then return nil end
    local ran, address = pcall(function() return obj:GetAddress() end)
    return ran and address or nil
end

local function ToVector(v)
    if v == nil then return nil end
    local ran, x, y, z = pcall(function() return v.X, v.Y, v.Z end)
    if ran and type(x) == "number" and type(y) == "number" and type(z) == "number" then
        return { X = x, Y = y, Z = z }
    end
    return nil
end

local function LocationOf(actor)
    if actor == nil or not canCall then return nil end
    local ran, location = pcall(function() return actor:K2_GetActorLocation() end)
    return ran and ToVector(location) or nil
end

-- Calls func(item) for every entry of an array property. Never read outside of 1..#: UE4SS
-- would make the game's array longer then!
local function Each(obj, name, func)
    local list = Struct(obj, name)
    if list == nil then return end
    local counted, count = pcall(function() return list:GetArrayNum() end)
    if not counted or type(count) ~= "number" then return end
    for i = 1, math.min(count, 50) do func(list[i]) end
end

-- 0 .. 1, depending on where value is between low and high
local function Share(value, low, high)
    return math.max(0, math.min(1, (value - low) / (high - low)))
end

-- ─── State ────────────────────────────────────────────────────────────────────
-- No game objects are kept between passes: a stale reference can crash the game. The one
-- exception is the engine's local player, which stays the same until the game is closed.

local localPlayer
local playerAddress, playerPath, playerSince, playerPasses, readyAt = nil, nil, 0, 0, nil
local damageCollection     -- nil: not searched yet, false: not found
local hands, health, dead, lastHit, hitAt, fall, shakes, holsters, haptics, hitSign
local choke, chokeCollection

local function ResetState()
    StopLoops()
    hands    = { L = {}, R = {} }
    health, dead = nil, false
    lastHit, hitAt = nil, -100000
    fall     = nil      -- height where a fall began
    shakes   = nil      -- addresses of the camera shakes that are running
    holsters = {}
    damageCollection = nil
    haptics  = {}       -- controller effects that are running
    choke    = { idle = {}, last = {}, searches = 0 }     -- see ChokeTick
    chokeCollection = nil
end
hitSign = 0             -- which way the hit direction points, see HitTick
ResetState()

local function Settled()
    return readyAt ~= nil and NowMs() - readyAt > SETTLE_MS
end

-- ─── Direction ────────────────────────────────────────────────────────────────

-- bHaptics angle of a world direction that points from the player to the source.
-- 0 = front, counter-clockwise: 90 = left, 180 = back, 270 = right. nil if unknown
local function VestAngle(player, dx, dy)
    if not canCall or math.abs(dx) < 0.001 and math.abs(dy) < 0.001 then return nil end
    local camera = Prop(Prop(player, "Controller"), "PlayerCameraManager")
    local ran, yaw = pcall(function() return camera:GetCameraRotation().Yaw end)
    if not ran or type(yaw) ~= "number" then return nil end
    return (yaw - math.deg(math.atan(dy, dx))) % 360
end

-- ─── Hits and health ──────────────────────────────────────────────────────────

-- The tables for the results are always the same, because UE4SS never lets go of them
local hitLocation, hitDirection = { X = 0, Y = 0, Z = 0 }, { X = 0, Y = 0, Z = 0 }

local function HitTick(player)
    if Throttled("HitTick", HIT_MS) then return end
    local hit = Call(player, "WasRecentlyHit", HIT_WINDOW, hitLocation, hitDirection)
    if hit ~= true then
        lastHit = nil
        return
    end
    local at, way = ToVector(hitLocation), ToVector(hitDirection)
    if at == nil or way == nil then return end
    -- Another hit within the time window has another location
    if lastHit and math.abs(at.X - lastHit.X) + math.abs(at.Y - lastHit.Y) + math.abs(at.Z - lastHit.Z) < 0.1 then return end
    lastHit = at

    -- The direction should be the one of the shot or blade, so the source is the other way.
    -- To be sure, it is compared with the side of the body that was hit, over all hits.
    local center = ToVector(Call(Prop(Prop(player, "Controller"), "PlayerCameraManager"), "GetCameraLocation"))
    local side = 0
    if center ~= nil then
        side = (at.X - center.X) * -way.X + (at.Y - center.Y) * -way.Y
        hitSign = hitSign + (side > 0 and 1 or side < 0 and -1 or 0)
    end
    local sign = hitSign < 0 and 1 or -1
    local angle = VestAngle(player, sign * way.X, sign * way.Y)
    if angle == nil and center ~= nil then angle = VestAngle(player, at.X - center.X, at.Y - center.Y) end
    Debug("Hit: direction %.2f %.2f %.2f, side %.2f, sign %d", way.X, way.Y, way.Z, side, sign)
    if not Settled() then return end
    hitAt = NowMs()
    Effect("Hit", 1.0, angle)
end

local AT_PLAYER = 50         -- cm, closer than this is the player and not an enemy
local SHOT_NEAR = 300        -- cm, a shot that may have hit the player

-- WasRecentlyHit() doesn't notice all hits. But the red halo at the edge of the view shows where
-- a hit came from, and the material gets that place from a parameter collection.
local materialLibrary       -- a class default object, which stays until the game is closed

local function MaterialLibrary()
    if not canCall then return nil end
    if materialLibrary == nil then
        local found = StaticFindObject("/Script/Engine.Default__KismetMaterialLibrary")
        materialLibrary = IsValid(found) and found or false
    end
    return materialLibrary or nil
end

local function DamageCollection(player)
    local collection = Prop(player, "PlayerDamageMPC")
    if collection then return collection, Struct(player, "DamageLocationParameterName") end
    -- Episodes I and II don't tell the names. The material of the player keeps the collection loaded.
    if damageCollection == nil then
        local found = StaticFindObject("/Game/FX/PostPro/Damage/MPC_PlayerDamage.MPC_PlayerDamage")
        damageCollection = IsValid(found) and found or false
    end
    if not damageCollection then return nil end
    local name
    Each(damageCollection, "VectorParameters", function(parameter)
        local text = parameter.ParameterName:ToString():lower()
        if text:find("location", 1, true) and not text:find("assist", 1, true) then name = parameter.ParameterName end
    end)
    return damageCollection, name
end

-- The place is that of the player if the game thinks the player caused the damage, maybe because
-- the shot was touched by the saber before. The shots still know who fired them or, once they
-- are deflected, at whom they fly back.
local function IsAtPlayer(player, at)
    local function Near(other)
        return other ~= nil and math.abs(at.X - other.X) < AT_PLAYER and math.abs(at.Y - other.Y) < AT_PLAYER
    end
    return Near(LocationOf(player)) or Near(ToVector(Call(Prop(Prop(player, "Controller"), "PlayerCameraManager"), "GetCameraLocation")))
end

local function ShooterPlace(player)
    local center = LocationOf(player)
    if center == nil then return nil end
    local best, bestDistance, bestTime

    -- This searches all objects of the game, so it's only done for a hit without a direction
    for _, shot in ipairs(FindAllOf("WKNDEnemyProjectileMovementComponent") or {}) do
        local path = PathOf(shot)
        if path and path:find("PersistentLevel", 1, true) then      -- not the templates
            local at = LocationOf(Call(shot, "GetOwner"))
            local function Other(name)
                local ran, actor = pcall(function() return shot[name]:Get() end)
                local place = ran and IsValid(actor) and LocationOf(actor) or nil
                if place and IsAtPlayer(player, place) then return nil, "player" end
                return place, place and ShortName(actor) or "none"
            end
            local source, sourceName = Other("SourceActor")
            local target, targetName = Other("TargetOpponent")
            local time = Value(shot, "TimeOfActivation") or 0
            local distance = at and math.sqrt((at.X - center.X) ^ 2 + (at.Y - center.Y) ^ 2 + (at.Z - center.Z) ^ 2) or math.huge
            Debug("Shot: %.0f cm away, started %.2f, from %s, to %s", distance, time, sourceName, targetName)

            -- The closest one next to the player, or the latest if the one that hit is already gone
            if distance > SHOT_NEAR then distance = math.huge end
            local place = source or target
            if place and (best == nil or distance < bestDistance or distance == bestDistance and time > bestTime) then
                best, bestDistance, bestTime = place, distance, time
            end
        end
    end
    return best
end

-- Bombs don't shake the camera, so the only sign is that there is one which has just exploded.
-- The search takes a moment, so it's only done if the damage came from nearby.
local noBombs = -100000     -- when a search found that this level has no bombs at all

local function HitByBomb(player, place)
    local center = LocationOf(player)
    if center == nil or NowMs() - noBombs < 3000 then return false end
    local function Distance(a, b)
        return math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2 + (a.Z - b.Z) ^ 2)
    end
    if place and IsAtPlayer(player, place) then place = nil end     -- says nothing about a bomb
    if place and Distance(place, center) > BLAST_NEAR then return false end

    local hit = false
    local bombs = FindAllOf("BP_ThermalDetonator_C") or {}
    for _, bomb in ipairs(bombs) do
        local at = LocationOf(bomb)
        if at and Value(bomb, "HasExploded") == true then
            -- It is used again later, so an old explosion must not count
            local burning = Value(Prop(bomb, "Explosion_FX"), "bIsActive") == true
            local distance = Distance(at, center)
            Debug("Bomb: exploded %.0f cm away, radius %.0f, burning %s, %.0f cm from the damage", distance,
                Value(bomb, "ExplosionRadius") or -1, tostring(burning), place and Distance(at, place) or -1)
            local radius = math.max(BLAST_NEAR, 1.5 * (Value(bomb, "ExplosionRadius") or 0))
            if distance < radius and (burning or place and Distance(at, place) < 150) then hit = true end
        end
    end
    -- The one that Zoe's bomb leaves behind
    local others = FindAllOf("BP_ZoeDetonatorExplosion_C") or {}
    for _, blast in ipairs(others) do
        local at = LocationOf(blast)
        if at then
            Debug("Bomb: Zoe's, %.0f cm away", Distance(at, center))
            if Distance(at, center) < BLAST_NEAR then hit = true end
        end
    end
    if #bombs == 0 and #others == 0 then noBombs = NowMs() end
    return hit
end

local function DamageAngle(player)
    local collection, name = DamageCollection(player)
    if not MaterialLibrary() or not collection then return nil end

    local function Read(parameter)
        local color = materialLibrary:GetVectorParameterValue(player, collection, parameter)
        return color.R, color.G, color.B
    end
    if DEBUG then
        Each(collection, "VectorParameters", function(parameter)
            Debug("Damage: %s = %.2f %.2f %.2f", parameter.ParameterName:ToString(), Read(parameter.ParameterName))
        end)
        Each(collection, "ScalarParameters", function(parameter)
            Debug("Damage: %s = %.2f", parameter.ParameterName:ToString(),
                materialLibrary:GetScalarParameterValue(player, collection, parameter.ParameterName))
        end)
    end
    if name == nil then return nil end

    local x, y, z = Read(name)
    local camera = Prop(Prop(player, "Controller"), "PlayerCameraManager")
    local center = ToVector(Call(camera, "GetCameraLocation"))
    if center == nil then return nil end
    local isPlace = x * x + y * y + z * z > 4       -- otherwise it is already a direction
    local angle = isPlace and VestAngle(player, x - center.X, y - center.Y) or VestAngle(player, x, y)
    Debug("Damage: %s %.1f %.1f %.1f, camera at %.1f %.1f %.1f, yaw %.0f, angle %.0f", isPlace and "place" or "direction",
        x, y, z, center.X, center.Y, center.Z, camera:GetCameraRotation().Yaw, angle or -1)
    if isPlace and IsAtPlayer(player, { X = x, Y = y }) then
        local place = ShooterPlace(player)
        angle = place and VestAngle(player, place.X - center.X, place.Y - center.Y)
        Debug("Damage: that is the player, angle of the shooter %.0f", angle or -1)
    end
    return angle, isPlace and { X = x, Y = y, Z = z } or nil
end

local function HealthTick(player)
    local component = Prop(player, "WKNDHealth")
    local value, max = Call(component, "GetCurrentHealth"), Value(component, "InitialHealth")
    if type(value) ~= "number" or type(max) ~= "number" or max <= 0 then return end
    local new, old = value / max, health
    health = new
    if new ~= old then Debug("Health %d of %d", value, max) end

    -- Damage that HitTick didn't notice
    if old and new < old and Settled() and NowMs() - hitAt > 400 then
        hitAt = NowMs()
        local ran, angle, place = pcall(DamageAngle, player)
        if not ran then
            LogOnce("Could not read the direction of a hit: " .. tostring(angle))
            angle, place = nil, nil
        end
        if new > 0 then Effect("Hit", 1.0, angle) end
        local searched, bomb = pcall(HitByBomb, player, place)
        if not searched then LogOnce("Could not search for bombs: " .. tostring(bomb)) end
        if searched and bomb and not Throttled("Explosion", 700) then Effect("Explosion") end
    end
    if new <= 0 and old and old > 0 and not dead and Settled() then Effect("Death") end
    dead = new <= 0
    if not dead and new < LOW_HEALTH and not Throttled("LowHealth", HEARTBEAT_MS) then
        Effect("HeartBeat")
    end
end

-- ─── Camera shakes ────────────────────────────────────────────────────────────

local function World()
    return Prop(Prop(localPlayer, "ViewportClient"), "World")
end

-- True if a level whose name contains the text is loaded
local function InLevel(text)
    local found = false
    Each(World(), "Levels", function(level)
        local path = PathOf(level)
        if path and path:find(text, 1, true) then found = true end
    end)
    return found
end

local function ShakeTick(player)
    local modifier = Prop(Prop(Prop(player, "Controller"), "PlayerCameraManager"), "CachedCameraShakeMod")
    if modifier == nil then return end
    local current, choking = {}, false
    Each(modifier, "ActiveShakes", function(shake)
        local address = IsValid(shake) and AddressOf(shake)
        if not address then return end
        local name = ShortName(shake)
        current[address] = true
        if name:find("Choke", 1, true) then choking = true end
        if shakes == nil or shakes[address] then return end
        local scale = Value(shake, "ShakeScale") or 1
        Debug("Camera shake %s, scale %.2f", name, scale)
        if choking or not Settled() or Throttled("Shake", 300) then return end
        local event = name:find("Explosion", 1, true) and "Explosion" or "Rumble"
        if event == "Explosion" and Throttled("Explosion", 700) then return end
        Effect(event, math.max(0.2, math.min(1, scale)))
        -- In Vader's meditation chamber, this is the Bright Star at the end of episode III
        if name:find("Earthquake", 1, true) and InLevel("Ep3_MED_") and not Throttled("Explosion", 700) then
            Effect("Explosion")
        end
    end)
    shakes = current
    choke.shaking = choking
end

-- ─── Being choked ─────────────────────────────────────────────────────────────
-- Not every choke shakes the camera (Vader's in episode III doesn't), but the view gets darker.
-- Depending on the scene this is a screen effect, a plane in front of the eyes or a parameter of
-- their material. What is normal for them isn't known, so the first values count as normal.

-- The darkness can stay for a minute after the last choke of episode III. Vader's animation lasts
-- as long as he lifts the player, but he has to be searched for.
local function VaderChokes()
    for _, vader in ipairs(FindAllOf("BP_VaderCharacter_Combat_C") or {}) do
        local path = PathOf(vader)
        if path and path:find("PersistentLevel", 1, true) and Call(Prop(vader, "ChokePlayerAnim"), "IsPlaying") == true then
            return true
        end
    end
    return false
end

local function ChokeTick(player)
    local active = {}
    local function Check(name, value)
        if type(value) ~= "number" then return end
        if choke.idle[name] == nil then choke.idle[name] = value end
        if choke.last[name] == nil or math.abs(value - choke.last[name]) >= 0.1 then
            Debug("Choke sign %s: %.2f, normal %.2f", name, value, choke.idle[name])
            choke.last[name] = value
        end
        if math.abs(value - choke.idle[name]) > 0.05 then active[#active + 1] = name end
    end

    local effect = Prop(Prop(World(), "AuthorityGameMode"), "PostProcessCHOKE")
    if effect then
        Check("screen", Value(effect, "bEnabled") ~= false and Value(effect, "BlendWeight") or 0)
    end
    local plane = Prop(player, "SM_PlayerChokePlane")
    if plane then
        Check("plane", Value(plane, "bVisible") ~= false and Value(plane, "bHiddenInGame") ~= true and 1 or 0)
    end
    local library = MaterialLibrary()
    if library then
        -- It isn't always there right after a level was loaded
        if chokeCollection == nil and choke.searches < 5 and not Throttled("ChokeSearch", 3000) then
            choke.searches = choke.searches + 1
            local found = StaticFindObject("/Game/FX/PostPro/ForceChoke/MPC_ForceChoke.MPC_ForceChoke")
            chokeCollection = IsValid(found) and found or nil
            Debug("Choke parameters %s", chokeCollection and "found" or "not found")
        end
        if chokeCollection then
            local count = 0
            Each(chokeCollection, "ScalarParameters", function(parameter)
                count = count + 1
                local name = parameter.ParameterName:ToString()
                local value = library:GetScalarParameterValue(player, chokeCollection, parameter.ParameterName)
                if type(value) ~= "number" and not choke.unreadable then
                    choke.unreadable = true
                    Debug("Choke parameter %s can't be read: %s", name, tostring(value))
                end
                Check(name, value)
            end)
            if count == 0 then
                Debug("Choke parameters are empty")
                chokeCollection = nil       -- search again
            end
        end
    end

    local dark = #active > 0
    if not dark then
        choke.darkSince, choke.vader = nil, nil
    elseif choke.darkSince == nil then
        choke.darkSince = NowMs()
        Debug("Choke: dark because of %s", table.concat(active, ", "))
    elseif NowMs() - choke.darkSince > CHOKE_SHORT_MS and (choke.vader or NowMs() - choke.darkSince < 3 * CHOKE_SHORT_MS)
        and not Throttled("Vader", 1000) then
        local vader = VaderChokes()
        if vader ~= choke.vader then Debug("Choke: Vader is %s the player", vader and "lifting" or "not lifting") end
        choke.vader = vader
    end
    local choking = choke.shaking == true
        or dark and (NowMs() - choke.darkSince < CHOKE_SHORT_MS or choke.vader == true)
    if not choking then
        choke.since = nil
    elseif choke.since == nil then
        choke.since = NowMs()
    end
    Loop("ForceChoke", choking and NowMs() - choke.since < CHOKE_MAX_MS and Settled(), CHOKE_MS)
end

-- ─── Falling ──────────────────────────────────────────────────────────────────
-- There is no jumping, but letting go while climbing or stepping off an edge is a fall.

local function FallTick(player)
    local falling = false
    for _, name in ipairs({ "L_MotionController", "R_MotionController" }) do
        local climb = Prop(Prop(player, name), "ClimbComponent")
        if climb and Call(climb, "IsFalling") == true then falling = true end
    end
    local at = LocationOf(player)
    if at == nil then return end
    if falling and fall == nil then
        Debug("Falling")
        fall = at.Z
    elseif not falling and fall ~= nil then
        local height = fall - at.Z
        fall = nil
        Debug("Landed after %.0f cm", height)
        if Settled() and height > 20 then Effect("Land", 0.4 + 0.6 * Share(height, FALL_SOFT, FALL_HARD)) end
    end
end

-- ─── Force ────────────────────────────────────────────────────────────────────

-- EForceHandState
local FORCE_GRAB, FORCE_SUMMON, FORCE_THROW, FORCE_THROW_SABER = 2, 3, 4, 5
-- EForceItemState: vibrating, floating (2, 3, 11), on its way to the hand
local LIFTED = { [1] = true, [2] = true, [3] = true, [4] = true, [11] = true }

local FORCE_THROWN = 7      -- EForceItemState as well

local FORCE_NAMES = {
    L = { anim = "ForceHandStateLeft",  hand = "LeftHandedForce",  stream = "LeftHandedStream",  last = "CachedForceItemComponent_Left"  },
    R = { anim = "ForceHandStateRight", hand = "RightHandedForce", stream = "RightHandedStream", last = "CachedForceItemComponent_Right" },
}

local function ForceTick(player, side)
    local hand, names = hands[side], FORCE_NAMES[side]
    local power = Prop(player, "ForcePowerComponent")

    -- What the hand is animated for, and the item that this hand holds with the Force
    local state = Value(Prop(player, "HandsAnimInstance"), names.anim)
    local item  = Prop(Struct(Struct(power, names.hand), "CurrentlyActiveCandidate"), "ForceItem")
    local itemState = item and Value(item, "State")
    if state ~= hand.force or itemState ~= hand.itemState then
        Debug("Force %s: hand %s, item %s", side, tostring(state), tostring(itemState))
    end

    if state ~= hand.force and hand.force ~= nil and Settled() then
        if state == FORCE_THROW and not Throttled("ForceThrow" .. side, 300) then
            Effect("ForceThrow_" .. side)
        elseif state == FORCE_THROW_SABER and not Throttled("ForceThrow" .. side, 300) then
            Effect("SaberThrow_" .. side)
        end
    end
    if DEBUG then
        -- How fast the item was when it was let go, which may tell a throw
        if item == nil and hand.speed then Debug("Force %s: let go at %.0f cm/s", side, hand.speed) end
        local v = item and ToVector(Call(Call(item, "GetOwner"), "GetVelocity"))
        hand.speed = v and math.sqrt(v.X * v.X + v.Y * v.Y + v.Z * v.Z) or nil
    end
    hand.force, hand.itemState = state, itemState

    -- The animation doesn't show every throw, but the last item of the hand remembers it
    local last = Value(Prop(player, names.last), "State")
    if last ~= hand.lastItem then
        Debug("Force %s: last item %s", side, tostring(last))
        if last == FORCE_THROWN and hand.lastItem ~= nil and Settled() and not Throttled("ForceThrow" .. side, 300) then
            Effect("ForceThrow_" .. side)
        end
    end
    hand.lastItem = last

    -- Lightning (episode III): there is a stream with somebody at the other end
    local stream = Prop(power, names.stream)
    local lightning = stream ~= nil and Prop(stream, "CachedForceVictim") ~= nil
    Loop("ForceLightning_" .. side, lightning, FORCE_MS)

    local holding = state == FORCE_GRAB or state == FORCE_SUMMON or (itemState ~= nil and LIFTED[itemState] == true)
    Loop("Force_" .. side, holding and not lightning, FORCE_MS)
end

-- ─── Hands and what they hold ─────────────────────────────────────────────────

-- ELightsaberState
local SABER_POWER_UP, SABER_ON = 4, 5

local CONTROLLERS = { L = "L_MotionController", R = "R_MotionController" }

local OTHER = { L = "R", R = "L" }

-- True if the other hand holds the same saber. That hand doesn't know about the saber by itself.
local function InBothHands(saber)
    if Value(saber, "bIsHeldInBothHands") == true then return true end
    local solver = Prop(Prop(saber, "GrabbableComponent"), "ItemSolver")
    local count = solver and Call(solver, "GetNumGrabbers")
    return type(count) == "number" and count >= 2
end

local function SaberTick(hand, side, saber, first)
    local other = OTHER[side]
    local both = hands[other].held ~= hand.held and InBothHands(saber)
    if both ~= (hand.both or false) then Debug("Saber %s: %s", side, both and "in both hands" or "in one hand") end
    hand.both = both
    local function SaberEffect(event, key, ms)
        for _, s in ipairs(both and { side, other } or { side }) do
            if key == nil or not Throttled(key .. s, ms) then Effect(event .. "_" .. s) end
        end
    end

    local state = Value(saber, "PrivateBladeStateVar")
    local on = state == SABER_POWER_UP or state == SABER_ON
    if on ~= hand.saberOn then
        Debug("Saber %s: state %s", side, tostring(state))
        if not first and Settled() then SaberEffect(on and "SaberOn" or "SaberOff") end
        hand.saberOn = on
    end

    if on then
        local speed = Call(saber, "GetBladeSpeed") or (HUM_SLOW + HUM_FAST) / 2
        if speed > HUM_MAX then speed = 0 end
        hand.topSpeed = math.max(hand.topSpeed or 0, speed)
        if DEBUG and hand.topSpeed > 0 and not Throttled("Speed" .. side, 5000) then
            Debug("Saber %s: top speed %.1f in the last 5 s", side, hand.topSpeed)
            hand.topSpeed = 0
        end
        local hum = HUM_IDLE + (1 - HUM_IDLE) * Share(speed, HUM_SLOW, HUM_FAST)
        Loop("Lightsaber_" .. side, true, HUM_MS, hum)
        if both then Loop("Lightsaber_" .. other, true, HUM_MS, hum) end
    end
    hands[other].assists = on and both

    -- Blade against blade, and cutting through something
    local clash = Value(saber, "bSaberClash") == true or Value(saber, "bSaberParry") == true
    if clash and not hand.clash and not first and Settled() then
        SaberEffect("SaberClash", "Clash", 200)
    end
    hand.clash = clash
    local blade = Prop(saber, "LightsaberBladeComponent")
    local cutting = on and (Call(blade, "IsCutting") == true or Value(blade, "bIsCutting") == true)
    if cutting and not hand.cutting and not first and Settled() then
        SaberEffect("SaberCut", "Cut", 200)
    end
    hand.cutting = cutting
end

local function HandTick(player, side)
    local hand, controller = hands[side], Prop(player, CONTROLLERS[side])
    if controller == nil then
        hands[OTHER[side]].assists = nil
        StopLoop("Lightsaber_" .. side)
        return
    end

    local held = Prop(Prop(controller, "GrabberComponent"), "HeldObject")
    -- Episode I has an older kind of hand as well
    if held == nil and Value(controller, "Grabbed") == true then held = Prop(controller, "AttachedActor") end
    local address = held and AddressOf(held)
    local first = address ~= hand.held or hand.known == nil
    if first then
        Debug("Hand %s holds %s", side, ShortName(held))
        hand.saberOn, hand.clash, hand.cutting, hand.fired = nil, nil, nil, nil
        if address and hand.known and Settled() and not Throttled("Grab" .. side, 150) then Effect("Grab_" .. side) end
    end
    hand.held, hand.known = address, true

    -- Ladders and ledges
    local climbing = Value(Prop(controller, "ClimbComponent"), "Grabbed") == true
    if climbing and hand.climbing == false and Settled() and not Throttled("Grab" .. side, 150) then
        Effect("Grab_" .. side)
    end
    hand.climbing = climbing

    local isSaber = held ~= nil and Value(held, "PrivateBladeStateVar") ~= nil
    if isSaber then
        SaberTick(hand, side, held, first)
    else
        hands[OTHER[side]].assists, hand.both = nil, nil
    end
    if not (isSaber and hand.saberOn) and not hand.assists then StopLoop("Lightsaber_" .. side) end

    -- Blasters and the turret remember when they were fired
    local fired = held and Value(held, "LastFireTime")
    if fired and hand.fired and fired > hand.fired and Settled() then Effect("Recoil_" .. side) end
    hand.fired = fired
end

-- ─── Holsters ─────────────────────────────────────────────────────────────────

local HOLSTERS = { L = "Toolbelt_LeftSlot", R = "Toolbelt_RightSlot" }

local function HolsterTick(player)
    for side, name in pairs(HOLSTERS) do
        local slot = Prop(player, name)
        local item = slot and Call(slot, "GetAttachedActor")
        local full = IsValid(item)
        if holsters[side] ~= nil and full ~= holsters[side] then
            Debug("Holster %s: %s", side, full and ShortName(item) or "empty")
            if Settled() then Effect((full and "Holster_" or "Unholster_") .. side) end
        end
        holsters[side] = full
    end
end

-- ─── Controller haptics ───────────────────────────────────────────────────────
-- The game's own controller effects tell about things that can't be seen elsewhere.

-- The game calls it a parry when a blaster shot is blocked.
local HAPTIC_EVENTS = { HapticCurve_SaberDeflection = "Deflect", HapticCurve_SaberParry = "Deflect",
                        SplitInTwoHapticFeedback = "SaberCut" }
local HAPTIC_KEYS   = { SaberCut = "Cut" }     -- shared with SaberTick
local HAPTIC_SIDES  = { [0] = { "L" }, [1] = { "R" }, [2] = { "L", "R" } }      -- ENTHapticHands

local function HapticsTick(player)
    local manager = Prop(player, "HapticManager") or Prop(Prop(player, "ForcePowerComponent"), "CachedHapticManager")
    if manager == nil then return end
    local current = {}
    Each(manager, "ActiveHapticEvents", function(entry)
        local effect = Prop(entry, "Effect")
        if effect == nil then return end
        local name, sides, time = ShortName(effect), Value(entry, "hands"), Value(entry, "CurrentTime") or 0
        local key = name .. tostring(sides)
        current[key] = time
        if haptics[key] and time >= haptics[key] then return end
        Debug("Controller effect %s, hands %s", name, tostring(sides))
        local event = HAPTIC_EVENTS[name]
        if not event or not Settled() then return end
        for _, side in ipairs(HAPTIC_SIDES[sides] or {}) do
            if not Throttled((HAPTIC_KEYS[event] or event) .. side, 100) then Effect(event .. "_" .. side) end
        end
    end)
    haptics = current
end

-- ─── Cutscenes ────────────────────────────────────────────────────────────────
-- Only for finding out what happens in a scene. One of the searches is done every second.

local scenes, sceneStep = {}, 0

local function SceneTick(player)
    if Throttled("Scenes", 1000) then return end
    local function Changed(key, value, text)
        if scenes[key] == value then return end
        scenes[key] = value
        Debug("Scene: %s", text)
    end

    Each(World(), "Levels", function(level)
        local path = PathOf(level)
        if path then Changed(path, true, "level " .. path) end
    end)
    local camera = Prop(Prop(player, "Controller"), "PlayerCameraManager")
    local fade = Value(camera, "FadeAmount")
    if fade then
        fade = math.floor(fade * 10 + 0.5) / 10
        Changed("fade", fade, "fade " .. fade)
    end

    local at = LocationOf(player)
    if at then
        local height = math.floor(at.Z / 10 + 0.5) * 10
        Changed("height", height, "player at height " .. height)
    end

    sceneStep = (sceneStep + 1) % 2
    if sceneStep == 0 then
        for _, vader in ipairs(FindAllOf("BP_VaderCharacter_Combat_C") or {}) do
            local timeline = Prop(vader, "ChokePlayerAnim")
            if timeline then
                local playing = tostring(Call(timeline, "IsPlaying"))
                Changed(PathOf(vader), playing, ShortName(vader) .. ", choke animation playing: " .. playing)
                local cinematic = tostring(Value(vader, "CineAnimIndex")) .. ", stabbing: " .. tostring(Value(vader, "IsStabbingPlayer"))
                Changed("cinematic", cinematic, ShortName(vader) .. ", cinematic " .. cinematic)
            end
        end
    else
        for _, sequence in ipairs(FindAllOf("LevelSequencePlayer") or {}) do
            local name = ShortName(Prop(sequence, "Sequence"))
            if name ~= "none" and Call(sequence, "IsPlaying") == true then
                Debug("Scene: sequence %s at %.1f of %.1f s", name, Call(sequence, "GetPlaybackPosition") or -1,
                    Value(sequence, "EndTime") or -1)
            end
        end
    end
end

-- ─── Chapters ─────────────────────────────────────────────────────────────────
-- The menu only offers chapters up to the highest checkpoint of the save. This raises it and
-- saves that, also if the story wasn't started yet. The menu shows it when it's loaded again.

local chaptersFor, chapterTries = nil, 0     -- address of the player in the menu where this was done

local function ChapterTick(player)
    if chaptersFor == playerAddress or not playerPath:find("MainMenu", 1, true) or Throttled("Chapters", 1000) then return end
    local items, order = {}, nil
    for _, item in ipairs(FindAllOf("ChapterSelectMenuItem") or {}) do
        local path = PathOf(item)
        if path and path:find("PersistentLevel", 1, true) then      -- not the templates
            items[#items + 1] = item
            order = order or Prop(item, "CheckpointOrderData")
        end
    end
    local instance = Prop(World(), "OwningGameInstance")
    order = order or Prop(instance, "EP1_CheckpointProgressionOrder")
    if order == nil then
        for _, found in ipairs(FindAllOf("WKNDCheckpointProgressionOrder") or {}) do
            if ShortName(found):sub(1, 9) ~= "Default__" then order = found end
        end
    end
    local save = Prop(instance, "SaveGameInstance")
    if order == nil or save == nil then
        chapterTries = chapterTries + 1
        if chapterTries < 10 then return end        -- maybe not there yet
        chaptersFor, chapterTries = playerAddress, 0
        return Log("Chapters: failed, checkpoints " .. ShortName(order) .. ", save " .. ShortName(save))
    end
    chaptersFor, chapterTries = playerAddress, 0

    local last, lastChapter, count = nil, nil, 0
    Each(order, "CheckpointOrder", function(checkpoint)
        if not IsValid(checkpoint) then return end
        last, count = checkpoint, count + 1
        local isChapter = Value(checkpoint, "bChapterCheckpoint") == true
        if isChapter and not ShortName(checkpoint):find("Credits", 1, true) then lastChapter = checkpoint end
        Log("Chapters: " .. count .. " " .. ShortName(checkpoint) .. (isChapter and " (chapter)" or ""))
    end)
    if last == nil then return Log("Chapters: failed, the list of checkpoints is empty") end

    local function State(when)
        Log("Chapters: " .. when .. ": highest checkpoint " .. ShortName(Prop(save, "HighestUnlockedCheckpoint")) ..
            ", story continues at " .. ShortName(Prop(save, "ProgressionCheckpoint")))
    end
    State("before")
    save.HighestUnlockedCheckpoint = last
    -- Without a started story, the menu might not offer any chapters
    if Prop(save, "ProgressionCheckpoint") == nil then save.ProgressionCheckpoint = lastChapter or last end
    for _, item in ipairs(items) do Call(item, "UnlockItem") end
    State("after")
    Log("Chapters: " .. #items .. " in the menu, unlocked: " .. tostring(Call(instance, "IsCheckpointUnlocked", last, order)) ..
        ", saved: " .. tostring(Call(instance, "AttemptSaveGame")))
end

-- ─── Player ───────────────────────────────────────────────────────────────────

local function Paused()
    return Prop(Prop(Prop(World(), "PersistentLevel"), "WorldSettings"), "Pauser") ~= nil
end

-- The player once it is safe to call its functions, otherwise nil. The pawn is taken from
-- the engine's local player at every pass, so one of an old level isn't used anymore.
local function ReadyPlayer()
    if not localPlayer then
        if Throttled("Search", SEARCH_MS) then return nil end
        -- Takes 10 to 50 ms, so it's the only time that the mod searches for an object
        local found = StaticFindObject("/Engine/Transient.GameEngine_0:LocalPlayer_0")
        localPlayer = IsValid(found) and found or nil
        Debug("Local player %s", localPlayer and "found" or "not found yet")
        if not localPlayer then return nil end
    end
    local pawn = Prop(Prop(localPlayer, "PlayerController"), "Pawn")
    if pawn and Value(pawn, "bActorIsBeingDestroyed") == true then pawn = nil end
    local path = PathOf(pawn)

    -- The pause menu has a pawn of its own
    if path and path:find("PausePlayerPawn", 1, true) then
        StopLoops()
        return nil
    end
    if path and not path:find("BP_WKNDPlayerPawn", 1, true) then
        LogOnce("Controlling something else: " .. path)
        pawn, path = nil, nil
    end

    local address = AddressOf(pawn)
    if path ~= playerPath or address ~= playerAddress then
        Debug("Player: %s", path or "none")
        playerPath, playerAddress = path, address
        playerSince, playerPasses, readyAt = NowMs(), 0, nil
        ResetState()
    end
    if pawn == nil then return nil end

    playerPasses = playerPasses + 1
    if readyAt == nil then
        if playerPasses < READY_PASSES or NowMs() - playerSince < READY_MS then return nil end
        readyAt = NowMs()
        Debug("Player is ready.")
    end
    if Paused() then
        StopLoops()
        return nil
    end
    return pawn
end

-- ─── Main loop ────────────────────────────────────────────────────────────────

-- A failing part doesn't stop the others
local function Part(name, func, ...)
    local ran, err = pcall(func, ...)
    if not ran then LogOnce(name .. " failed: " .. tostring(err)) end
end

local connectAt, greetAt = nil, nil     -- when to connect and to play the first heartbeat

local function Connect()
    connectAt = nil
    local initOk, initErr = bhaptics.registry_and_init(API_KEY, APP_ID, "{}")
    if not initOk then
        Log("ERROR: Init failed: " .. tostring(initErr))
        return
    end
    Log("Connected.")
    greetAt = NowMs() + 500
end

local passes, busyMs, statsAt, slowestMs = 0, 0, NowMs(), 0
local wrongThread, rightThread = 0, false

local function Tick()
    local start = NowMs()
    if connectAt ~= nil and start >= connectAt then Connect() end
    if greetAt ~= nil and start >= greetAt then
        greetAt = nil
        Effect("HeartBeat")
    end

    local player = ReadyPlayer()
    if player ~= nil then
        Part("Left hand",   HandTick,  player, "L")
        Part("Right hand",  HandTick,  player, "R")
        Part("Left Force",  ForceTick, player, "L")
        Part("Right Force", ForceTick, player, "R")
        Part("Haptics",     HapticsTick, player)
        Part("Hits",        HitTick,   player)
        if not Throttled("Slow", SLOW_MS) then
            Part("Health",   HealthTick,  player)
            Part("Shakes",   ShakeTick,   player)
            Part("Choke",    ChokeTick,   player)
            Part("Falling",  FallTick,    player)
            Part("Holsters", HolsterTick, player)
            if TEST_CHAPTERS then Part("Chapters", ChapterTick, player) end
            if DEBUG and DEBUG_SCENES then Part("Scenes", SceneTick, player) end
        end
    end

    passes, busyMs = passes + 1, busyMs + NowMs() - start
    slowestMs = math.max(slowestMs, NowMs() - start)
    if DEBUG and start - statsAt > 10000 then
        Debug("Timing: %.1f passes per second, %.2f ms each, slowest %.1f ms, %d in a wrong thread",
            passes * 1000 / (start - statsAt), busyMs / passes, slowestMs, wrongThread)
        passes, busyMs, statsAt, slowestMs, wrongThread = 0, 0, start, 0, 0
    end
end

if LOG_ONLY then
    Log("No APP_ID / API_KEY set: effects are only logged, nothing will be played.")
elseif bhaptics.is_player_installed() and not bhaptics.is_player_running() then
    Log("bHaptics Player not running, launching it...")
    bhaptics.launch_player(true)
    connectAt = NowMs() + 3000
else
    Connect()
end

-- UE4SS runs delayed functions in a thread of its own, but Lua can't run in two threads
-- at once. So there is no LoopAsync: each pass asks for the next one when it is done,
-- and until then nothing of this mod runs in the other thread.
local Next

local started = false
local function Pass()
    -- Next() is still finishing in the other thread if the game was very quick
    local spins = 0
    while not started and spins < 1000000 do spins = spins + 1 end

    -- The hook of UE4SS could also run this in one of Unreal's worker threads, where
    -- using game objects can crash the game. Try again then.
    if not IsGameThread() then
        wrongThread = wrongThread + 1
        ExecuteWithDelay(1, Next)
        return
    end
    if not rightThread then
        rightThread = true
        Debug("First pass in the game thread")
    end
    Part("Main loop", Tick)
    ExecuteWithDelay(PAUSE_MS, Next)
end

Next = function()
    started = false
    ExecuteInGameThread(Pass)
    started = true
end

local object = StaticFindObject("/Script/CoreUObject.Default__Object")
if object:IsValid() then
    local address = object:GetAddress()
    canCall = Prepare(address) == address
end
local pumping = StartPump(true) == true
if DEBUG or not canCall or not pumping then LogNative() end
if not canCall then Log("WARNING: The game's functions can't be called: no hits, health, falling and holsters.") end
if not pumping then Log("ERROR: Could not start the main loop.") end

ExecuteWithDelay(500, Next)

Log("Version " .. MOD_VERSION .. " loaded" .. (DEBUG and " (debug logging on)" or "") ..
    (TEST_CHAPTERS and " (unlocking chapters)" or "") .. ", waiting for the player...")
