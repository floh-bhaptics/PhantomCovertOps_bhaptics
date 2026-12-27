-- PhantomCovertOps_bhaptics
-- UE4SS Lua mod for Phantom: Covert Ops (nDreams, Unreal Engine 4.21, PC / Rift version)
-- Triggers haptic feedback on bHaptics devices via bhaptics_wrapper.dll
--
-- NO HOOKS ON PURPOSE. The blueprints of this game are compiled to C++ ("nativized"), and that
-- code calls its functions directly, so UE4SS wouldn't notice most of the calls. Everything
-- here is read from the game's objects instead, in one loop.

-- From the bHaptics developer portal. While they are empty, the mod only logs
-- the effects instead of playing them.
local APP_ID  = "6b316f9785b28b98666ece99"
local API_KEY = "kaBJNaQ8dKp3rfhwXVAK"

local MOD_VERSION = "0.1.0"  -- keep in sync with the release tag (v0.1.0)
local MOD_TAG     = "[PhantomCovertOps_bhaptics] "
local DEBUG       = true     -- true: log effects, state changes and timing. Set to false for a release!

-- ─── Tuning ───────────────────────────────────────────────────────────────────

local PAUSE_MS      = 10     -- pause between two passes
local EXPLOSION_MS  = 30     -- how often the list of explosions is read
local SLOW_MS       = 100    -- cover, pouches, helicopter, collisions, camera shakes
local GUARD_MS      = 150    -- how often all guards are checked
local SEARCH_MS     = 2000   -- how often the local player is searched for at the start
local READY_MS      = 1000   -- the same player has to be there for so long and for
local READY_PASSES  = 40     -- so many passes before any of its functions is called
local SETTLE_MS     = 1000   -- nothing but loops plays right after that, or after a pause

local PADDLE_MS     = 180    -- paddling: the 200 ms pattern starts again after this time
local PADDLE_SLOW   = 40     -- speed of the blade (cm/s) where paddling can be felt
local PADDLE_FAST   = 350    -- and where it has full intensity
local PADDLE_MIN    = 0.25   -- intensity at the slow end

local RETURN_MS     = 250    -- let go for so long: it is back in its holster, not in the other hand
local RETURN_POWER  = 0.7    -- intensity of putting something back
local SUPPORT_POWER = 0.6    -- recoil in the supporting hand

local LOW_HEALTH    = 0.35   -- heartbeat below this share of the maximum health
local HEARTBEAT_MS  = 1000

local HELI_MS       = 980    -- helicopter: the 1 s pattern starts again after this time
local HELI_NEAR     = 1500   -- distance (cm) with full intensity
local HELI_FAR      = 9000   -- nothing beyond this distance
local BLAST_NEAR    = 1500   -- same for explosions, or the range of the explosion if it's more
local BLAST_FAR     = 15000
local GUARD_FAR     = 10000  -- guards further away are ignored if the stealth meter has no limit
local COVER_MS      = 300    -- hidden or visible for so long before it counts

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

-- UE4SS 3.0.1 may run delayed functions in one of Unreal's worker threads or not at all, so
-- game_thread.dll makes sure that they run in the game thread. See native\game_thread.c, also for the odd way to call it.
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

-- Number, enum or boolean property. Also nil if the object doesn't have it.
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
    for i = 1, math.min(count, 200) do func(list[i]) end
end

-- 0 .. 1, depending on where value is between low and high
local function Share(value, low, high)
    return math.max(0, math.min(1, (value - low) / (high - low)))
end

local function Distance(a, b)
    return math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2 + (a.Z - b.Z) ^ 2)
end

-- Class name, e.g. BP_MP5_SMG_C
local function ClassOf(obj)
    if not IsValid(obj) then return "none" end
    local ran, name = pcall(function() return obj:GetFullName() end)
    return ran and type(name) == "string" and name:match("^%S+") or "none"
end

-- Function libraries of the game. They stay until the game is closed, so they can be kept.
local libraries = {}
local function Library(path)
    if libraries[path] == nil then
        local found = StaticFindObject(path)
        libraries[path] = IsValid(found) and found or false
        if not libraries[path] then LogOnce("Not found: " .. path) end
    end
    return libraries[path] or nil
end

local function Valid(obj) return IsValid(obj) and obj or nil end

-- ─── State ────────────────────────────────────────────────────────────────────
-- No game objects are kept between passes: a stale reference can crash the game. The
-- exceptions are the engine's local player and the function libraries, see above.

local localPlayer
local playerAddress, playerPath, playerSince, playerPasses, readyAt = nil, nil, 0, 0, nil
local gameState
local hands, held, released, guns, blades, pouch, health, dead, cover, guards, discovered, heliState, blasts, blastAt, impact, shakes

local function ResetState()
    StopLoops()
    hands      = nil        -- what the hands hold, nil: not looked yet
    held       = {}         -- kinds of things that are held
    released   = {}         -- kind -> time when it was let go
    guns       = {}         -- address -> magazine and number of bullets
    blades     = { {}, {} }
    pouch      = {}
    health, dead = nil, false
    cover      = {}
    guards, discovered, heliState = nil, nil, nil
    blasts, blastAt = nil, -100000
    impact, shakes  = nil, nil
end
ResetState()

local function Settled()
    return readyAt ~= nil and NowMs() - readyAt > SETTLE_MS
end

-- ─── Direction ────────────────────────────────────────────────────────────────

-- Where the player's body is and which way it faces: the origin of the VR view, which is fixed
-- to the kayak. Unlike the camera, it doesn't turn when the player only looks around.
local function Body(player)
    local root = Prop(player, "VRRoot")
    local at = ToVector(Call(root, "K2_GetComponentLocation"))
    local rotation = Call(root, "K2_GetComponentRotation")
    local ran, yaw = pcall(function() return rotation.Yaw end)
    if at == nil or not ran or type(yaw) ~= "number" then return nil end
    return at, yaw
end

-- bHaptics angle of a world direction that points from the player to the source.
-- 0 = front, counter-clockwise: 90 = left, 180 = back, 270 = right. nil if unknown
local function VestAngle(player, dx, dy)
    if math.abs(dx) < 0.001 and math.abs(dy) < 0.001 then return nil end
    local _, yaw = Body(player)
    return yaw and (yaw - math.deg(math.atan(dy, dx))) % 360
end

local function AngleTo(player, place)
    local at = Body(player)
    return at and place and VestAngle(player, place.X - at.X, place.Y - at.Y)
end

-- ─── Hands, holsters and guns ─────────────────────────────────────────────────

-- What it is, by the name of its class. The first match counts.
local KINDS = {
    { "Resupply",    nil },             -- in an ammo box, not in the pouch
    { "KayakPaddle", "Paddle" },
    { "BinoCam",     "Viewfinder" },
    { "Viewfinder",  "Viewfinder" },
    { "Magazine",    "Ammo" },
    { "AmmoPouch",   "Ammo" },
    { "Quiver",      "Ammo" },
    { "Arrow",       "Ammo" },
    { "Sniper",      "Sniper" },
    { "SMG",         "SMG" },
    { "Pistol",      "Pistol" },
    { "Detonator",   "Detonator" },
    { "Noisemaker",  "Throwable" },
    { "Bomb",        "Throwable" },
    { "RemoteMine",  "Throwable" },
    { "Throwable",   "Throwable" },
}
-- Other guns go by the slot that they belong to. EPlayerSlotType: chest, back, side, side of the kayak
local SLOT_KINDS = { [1] = "Pistol", [2] = "SMG", [3] = "Sniper", [6] = "Sniper" }

local HOLSTER_EVENTS = {
    Paddle = "HolsterPaddle", Viewfinder = "HolsterViewfinder", Ammo = "HolsterAmmo", Sniper = "HolsterSniper",
    SMG = "HolsterSMG", Pistol = "HolsterPistol", Detonator = "HolsterThrowable", Throwable = "HolsterThrowable",
}
-- These go back to their place when they are let go. Ammo and throwables don't, see PouchTick.
local RETURNS = { Paddle = true, Viewfinder = true, Sniper = true, SMG = true, Pistol = true, Detonator = true }

local RECOIL_POWER = { Pistol = 0.7, SMG = 0.6, Sniper = 1.0 }

local function SlotOf(player, address)
    local loadout = Prop(player, "PhantomLoadout")
    for slot = 1, 6 do
        local item = Valid(Call(loadout, "GetObjectAtSlot", slot))
        if item and AddressOf(item) == address then return slot end
    end
    return nil
end

local function KindOf(player, item, class)
    for _, entry in ipairs(KINDS) do
        if class:find(entry[1], 1, true) then return entry[2] end
    end
    if Value(item, "IsPlayerWeapon") == nil and not class:find("Bow", 1, true) then return nil end
    return SLOT_KINDS[SlotOf(player, AddressOf(item)) or 2] or "SMG"
end

-- The thing that a hand holds. An interactive component always belongs to an actor.
local function HeldBy(source)
    local component = Prop(source, "ActiveInteractiveComponent")
    if component == nil then return nil end
    local ran, item = pcall(function() return component:GetOuter() end)
    if not ran or not IsValid(item) then return nil end
    local class = ClassOf(item)
    -- Weapons are taken from a spawner, which hands over the real one
    if class:find("PickupSpawn", 1, true) or class:find("DetonatorSpawner", 1, true) then
        item = Prop(item, "ManagedActor")
        if item == nil then return nil end
        class = ClassOf(item)
    end
    return item, class
end

local function BulletsIn(magazine)
    local count = Call(magazine, "GetCurrentNumBullets")
    return type(count) == "number" and count or nil
end

local function GunTick(gun, address, kind, class, sides, sources)
    local old, magazine = guns[address], Prop(gun, "CurrentMagazine")
    local new = { magazine = magazine and AddressOf(magazine), bullets = magazine and BulletsIn(magazine) }
    if new.bullets == nil then new.bullets = Value(gun, "CurrentAmmo") end

    -- The hand at the trigger, or the one that took the gun first
    local side = sides[1]
    local firing = Prop(gun, "FiringInteractionSystem")
    for _, name in ipairs(sides) do
        if firing and sources[name] == AddressOf(firing) then side = name end
    end

    if old then
        local bullets = new.bullets
        if new.magazine ~= old.magazine then
            bullets = nil
            -- The last shot also throws out the magazine
            local previous = Prop(gun, "PreviousMagazine")
            if previous and AddressOf(previous) == old.magazine then bullets = BulletsIn(previous) end
        end
        if bullets and old.bullets and bullets < old.bullets and Settled() then
            Debug("Shot: %s, bullets %d -> %d", class, old.bullets, bullets)
            local power = class:find("Launcher", 1, true) and 1.0 or RECOIL_POWER[kind] or 0.7
            Effect("Recoil_" .. side, power)
            for _, other in ipairs(sides) do
                if other ~= side then Effect("Recoil_" .. other, power * SUPPORT_POWER) end
            end
        end
        if new.magazine and new.magazine ~= old.magazine and Settled() then Effect("Reload_" .. side) end
    end
    if DEBUG then
        -- To see if this could replace counting the bullets
        new.trigger = Value(gun, "LastTriggeredTimestamp")
        if old and new.trigger ~= old.trigger then Debug("Trigger: %s at %s", class, tostring(new.trigger)) end
    end
    return new
end

local HAND_SIDES = { [0] = "L", [1] = "R" }     -- EControllerHand

local function HandsTick(player)
    local actor = Prop(player, "InteractionActor")
    if actor == nil then return end
    local first, new, items, sources = hands == nil, {}, {}, {}

    for side, source in pairs({ L = Prop(actor, "LeftInteractionSource") or Prop(actor, "InteractionSource_L") or false,
                                R = Prop(actor, "RightInteractionSource") or Prop(actor, "InteractionSource_R") or false }) do
        if source then
            side = HAND_SIDES[Value(source, "hand")] or side
            sources[side] = AddressOf(source)
            local item, class = HeldBy(source)
            if item then
                items[side] = item
                new[side] = { address = AddressOf(item), class = class, kind = KindOf(player, item, class) }
            end
        end
    end

    local now, before = NowMs(), held
    held = {}
    for _, hand in pairs(new) do
        if hand.kind then held[hand.kind] = true end
    end
    for _, side in ipairs({ "L", "R" }) do
        local hand, last = new[side], hands and hands[side]
        if (hand and hand.address) ~= (last and last.address) then
            Debug("Hand %s: %s (%s)", side, hand and hand.class or "empty", hand and hand.kind or "-")
            if hand and DEBUG and Value(items[side], "IsPlayerWeapon") ~= nil then
                Debug("  slot %s", tostring(SlotOf(player, hand.address)))
            end
            if hand and not first and Settled() then
                if hand.kind == nil then
                    if not Throttled("Grab" .. side, 300) then Effect("Grab_" .. side) end
                elseif not before[hand.kind] and not released[hand.kind] then
                    Effect(HOLSTER_EVENTS[hand.kind])
                elseif not (last and last.kind == hand.kind) and not Throttled("Grab" .. side, 300) then
                    Effect("Grab_" .. side, 0.5)        -- second hand, or from hand to hand
                end
            end
        end
    end

    -- Let go: back in the holster, if the other hand doesn't take it
    for kind in pairs(before) do
        if not held[kind] and RETURNS[kind] then released[kind] = now end
    end
    for kind, at in pairs(released) do
        if held[kind] then
            released[kind] = nil
        elseif now - at > RETURN_MS then
            released[kind] = nil
            if Settled() then Effect(HOLSTER_EVENTS[kind], RETURN_POWER) end
        end
    end

    -- Guns, only once if both hands hold the same
    local newGuns = {}
    for _, side in ipairs({ "L", "R" }) do
        local hand = new[side]
        if hand and not newGuns[hand.address] and Value(items[side], "IsPlayerWeapon") ~= nil then
            local sides, other = { side }, side == "L" and "R" or nil
            if other and new[other] and new[other].address == hand.address then
                sides[2] = other
                local last = guns[hand.address]
                if last and last.side == other then sides = { other, side } end
            end
            newGuns[hand.address] = GunTick(items[side], hand.address, hand.kind, hand.class, sides, sources)
            newGuns[hand.address].side = sides[1]
        end
    end
    guns = newGuns
    hands = new
end

-- ─── Pouches ──────────────────────────────────────────────────────────────────
-- Taking something out is noticed in HandsTick. More in it than before: put back or restocked.

local function PouchTick(player)
    local count, ammo = nil, Prop(player, "AmmoPouch")
    for _, slot in ipairs({ Prop(ammo, "ISM_Slot1Mag") or false, Prop(ammo, "ISM_Slot2Mag") or false, Prop(ammo, "ISM_Slot3Mag") or false }) do
        local magazines = slot and Call(slot, "GetInstanceCount")
        if type(magazines) == "number" then count = (count or 0) + magazines end
    end
    local throwables = Value(Prop(player, "ThrowablesSpawner"), "CurrentThrowables")
    if count ~= pouch.ammo or throwables ~= pouch.throwables then
        Debug("Pouches: %s magazines, %s throwables", tostring(count), tostring(throwables))
    end
    if Settled() then
        if count and pouch.ammo and count > pouch.ammo then Effect("HolsterAmmo", RETURN_POWER) end
        if throwables and pouch.throwables and throwables > pouch.throwables then Effect("HolsterThrowable", RETURN_POWER) end
    end
    pouch.ammo, pouch.throwables = count, throwables
end

-- ─── Paddling ─────────────────────────────────────────────────────────────────

local function PaddleTick(player)
    local paddle, power = Prop(player, "Paddle"), {}
    local inHand = hands == nil or held.Paddle == true
    for i, blade in ipairs({ Prop(paddle, "LeftBlade") or false, Prop(paddle, "RightBlade") or false }) do
        local state = blades[i]
        local wet = blade and inHand and Value(blade, "IsInContactWithWaterSurface") == true
        if wet then
            -- The paddle can be held either way round, so its place tells the side
            local at, yaw = Body(player)
            local place = ToVector(Call(blade, "K2_GetComponentLocation"))
            if at and place then
                yaw = math.rad(yaw)
                local right = (place.Y - at.Y) * math.cos(yaw) - (place.X - at.X) * math.sin(yaw)
                state.side = right > 0 and "R" or "L"
            else
                state.side = i == 1 and "L" or "R"
            end
            local v = ToVector(Struct(blade, "CurrentAbsoluteVelocity"))
            local speed = v and math.sqrt(v.X * v.X + v.Y * v.Y + v.Z * v.Z) or (PADDLE_SLOW + PADDLE_FAST) / 2
            state.top = math.max(state.top or 0, speed)
            if speed > PADDLE_SLOW then
                local share = PADDLE_MIN + (1 - PADDLE_MIN) * Share(speed, PADDLE_SLOW, PADDLE_FAST)
                power[state.side] = math.max(power[state.side] or 0, share)
            end
            if state.wet == false and Settled() and not Throttled("Dip" .. state.side, 300) then
                Effect("PaddleDip_" .. state.side, 0.4 + 0.6 * Share(speed, PADDLE_SLOW, PADDLE_FAST))
            end
        elseif state.wet then
            Debug("Paddle: blade %d left the water on side %s, top speed %.0f", i, tostring(state.side), state.top or -1)
            state.top = 0
        end
        state.wet = wet
    end
    Loop("Paddle_L", power.L ~= nil, PADDLE_MS, power.L)
    Loop("Paddle_R", power.R ~= nil, PADDLE_MS, power.R)
end

-- ─── Hits and health ──────────────────────────────────────────────────────────

-- The compiled blueprint of the player keeps the arguments of its last damage event
local function HitAngle(player)
    local hit = Struct(player, "K2Node_ComponentBoundEvent_HitResult")
    local from, to = ToVector(Struct(hit, "TraceStart")), ToVector(Struct(hit, "TraceEnd"))
    if from and to and Distance(from, to) > 1 then
        return VestAngle(player, from.X - to.X, from.Y - to.Y), "bullet"
    end
    local actor = Prop(player, "K2Node_ComponentBoundEvent_DamagingActor")
    if actor and AddressOf(actor) ~= AddressOf(player) then
        return AngleTo(player, LocationOf(actor)), ClassOf(actor)
    end
    local shooter = Prop(Prop(player, "K2Node_ComponentBoundEvent_DamageInstigator1"), "Pawn")
    if shooter and AddressOf(shooter) ~= AddressOf(player) then
        return AngleTo(player, LocationOf(shooter)), ClassOf(shooter)
    end
    return nil, "unknown"
end

local function HealthTick(player)
    local component = Prop(player, "PhantomPlayerDamageable")
    local value, max = Value(component, "CurrentHealth"), Value(component, "MaxHealth")
    if value == nil or max == nil or max <= 0 then return end
    local new, old = value / max, health
    health = new
    if old and new < old - 0.001 and new > 0 and Settled() and not Throttled("Hit", 80) then
        local angle, source = HitAngle(player)
        Debug("Hit: health %.2f -> %.2f, from %s, angle %.0f", old, new, source, angle or -1)
        Effect("Hit", 0.5 + 0.5 * Share(old - new, 0, 0.3), angle)
    end
    if new <= 0 and old and old > 0 and not dead then
        dead = true
        Effect("Death")
    elseif new > 0 then
        dead = false
        if new < LOW_HEALTH and not Throttled("LowHealth", HEARTBEAT_MS) then Effect("HeartBeat") end
    end
end

-- ─── Hiding ───────────────────────────────────────────────────────────────────

local function CoverTick(player)
    local kayak = Value(player, "KayakInCover")
    local spot  = Value(Prop(Prop(player, "NewStealthMeter"), "EnemyManager"), "playerInHidingSpot")
    if DEBUG then
        local cached = Value(Prop(player, "PerceptibleComponent"), "cached_inCover")
        local text = string.format("kayak %s, hiding spot %s, cached %s", tostring(kayak), tostring(spot), tostring(cached))
        if text ~= cover.text then Debug("Cover: %s", text) end
        cover.text = text
    end
    if kayak == nil and spot == nil then return end
    local now = kayak == true or spot == true
    if now ~= cover.last then cover.last, cover.since = now, NowMs() end
    if now == cover.state or NowMs() - cover.since < COVER_MS then return end
    if cover.state ~= nil and Settled() then Effect(now and "Hidden" or "Visible") end
    cover.state = now
end

-- ─── Guards ───────────────────────────────────────────────────────────────────

local OBLIVIOUS, SEEN = 0, 7        -- ENDEnemy_SuspicionState, ENDEnemy_AwarenessState

local function Spotted(angle, by)
    if not Settled() or Throttled("Spotted", 3000) then return end
    Debug("Spotted by %s", by)
    Effect("Spotted", 1.0, angle)
end

local function GuardTick(player)
    local meter = Prop(player, "NewStealthMeter")
    local limit = Value(meter, "StealthMeterEnemyMaxDistance")
    if limit == nil or limit <= 0 then limit = GUARD_FAR end
    local at, new, seenBy, alerted = Body(player), {}, nil, nil

    Each(Prop(meter, "EnemyManager"), "allEnemies", function(guard)
        guard = Valid(guard)
        local awareness = Prop(guard, "AwarenessSystem")
        if awareness == nil or Value(guard, "dead") == true then return end
        local address = AddressOf(guard)
        local suspicion, state = Value(awareness, "SuspicionState"), Value(awareness, "AwarenessState")
        new[address] = { suspicion = suspicion, state = state }
        local old = guards and guards[address]
        if not old or suspicion == nil or old.suspicion == nil then return end
        local isSeen = state == SEEN and old.state ~= SEEN
        local isAlerted = suspicion > OBLIVIOUS and old.suspicion == OBLIVIOUS
        if not isSeen and not isAlerted then return end
        local place = LocationOf(Prop(guard, "Pawn"))
        local distance = at and place and Distance(at, place) or 0
        Debug("Guard: suspicion %s -> %s, awareness %s -> %s, %.0f cm away",
            tostring(old.suspicion), tostring(suspicion), tostring(old.state), tostring(state), distance)
        if isSeen then
            seenBy = seenBy or { place = place }
        elseif distance < limit and (alerted == nil or distance < alerted.distance) then
            alerted = { place = place, distance = distance }
        end
    end)
    guards = new

    -- The game's own flag also covers cameras and boats, if one of them discovers the player
    local flag = Value(Prop(player, "PerceptibleComponent"), "Discovered")
    if flag ~= discovered then Debug("Discovered: %s", tostring(flag)) end
    if flag == true and discovered == false and not seenBy then seenBy = {} end
    discovered = flag

    if seenBy then
        Spotted(AngleTo(player, seenBy.place), "a guard")
    elseif alerted and Settled() and not Throttled("Alerted", 1500) then
        Effect("Alerted", 1.0, AngleTo(player, alerted.place))
    end
end

-- ─── Helicopter ───────────────────────────────────────────────────────────────

local function HelicopterTick(player)
    local manager = Valid(Call(Library("/Script/Phantom.Default__PhantomCoreLibrary"), "GetHelicopterManager", player))
    local helicopter = Prop(manager, "Helicopter")
    local at, place = Body(player), LocationOf(helicopter)
    local near = at and place and Value(helicopter, "bHidden") ~= true and Distance(at, place) or math.huge
    Loop("Helicopter", near < HELI_FAR, HELI_MS, 1.0 - 0.8 * Share(math.min(near, HELI_FAR), HELI_NEAR, HELI_FAR))

    -- EHelicopterState: anything but 0 means that it is about to shoot
    local state = Value(helicopter, "HelicopterState")
    if state ~= heliState then Debug("Helicopter: state %s, %.0f cm away", tostring(state), near) end
    if state and state > 0 and heliState == 0 then Spotted(AngleTo(player, place), "the helicopter") end
    heliState = state
end

-- ─── Explosions ───────────────────────────────────────────────────────────────

local function ExplosionTick(player)
    if Throttled("Explosions", EXPLOSION_MS) then return end
    local manager = Valid(Call(Library("/Script/NDWeapon.Default__NDWeaponBlueprintFunctionLibrary"), "GetExplosionManager", player))
    if manager == nil then return end
    local new, at = {}, nil
    Each(manager, "ExplosionList", function(explosion)
        local place = ToVector(Struct(explosion, "MyPos"))
        if place == nil then return end
        -- An explosion stays in the list for a while, but never moves
        local key = string.format("%.0f %.0f %.0f", place.X, place.Y, place.Z)
        new[key] = true
        if blasts == nil or blasts[key] then return end
        at = at or Body(player)
        if at == nil then return end
        local data = Prop(explosion, "Properties")
        local range, distance = Value(data, "range") or 0, Distance(at, place)
        Debug("Explosion: %s, range %.0f, %.0f cm away", ShortName(data), range, distance)
        if distance > BLAST_FAR or not Settled() then return end
        blastAt = NowMs()
        local near = math.min(math.max(BLAST_NEAR, range), BLAST_FAR - 1)
        Effect("Explosion", 1.0 - 0.75 * Share(distance, near, BLAST_FAR), AngleTo(player, place))
    end)
    blasts = new
end

-- ─── Collisions and camera shakes ─────────────────────────────────────────────

-- Like the damage event, the last collision of the kayak can still be read afterwards
local function CollisionTick(player)
    local place = ToVector(Struct(player, "K2Node_CustomEvent_ImpactLocation"))
    if place == nil then return end
    local old = impact
    impact = place
    if old == nil or Distance(old, place) < 0.1 then return end
    local speed = Call(player, "GetKayakVelocity")
    speed = type(speed) == "number" and math.abs(speed) or 100
    if not Settled() or Throttled("Collision", 700) then return end
    Debug("Collision at %.0f cm/s", speed)
    Effect("Collision", 0.3 + 0.7 * Share(speed, 50, 500), AngleTo(player, place))
end

local function ShakeTick(player)
    local modifier = Prop(Prop(Prop(player, "Controller"), "PlayerCameraManager"), "CachedCameraShakeMod")
    if modifier == nil then return end
    local current = {}
    Each(modifier, "ActiveShakes", function(shake)
        local address = IsValid(shake) and AddressOf(shake)
        if not address then return end
        current[address] = true
        if shakes == nil or shakes[address] then return end
        local scale = Value(shake, "ShakeScale") or 1
        Debug("Camera shake %s, scale %.2f", ShortName(shake), scale)
        if not Settled() or NowMs() - blastAt < 500 or Throttled("Shake", 300) then return end
        Effect("Rumble", math.max(0.2, math.min(1, scale)))
    end)
    shakes = current
end

-- ─── Player ───────────────────────────────────────────────────────────────────

local PLAYING, DEAD = 40, 50        -- EPhantomGameState

-- The player once it is safe to call its functions, otherwise nil. The pawn is taken from
-- the engine's local player at every pass, so one of an old level isn't used anymore.
local function ReadyPlayer()
    if not localPlayer then
        if Throttled("Search", SEARCH_MS) then return nil end
        -- Takes 10 to 50 ms, so the mod only searches for objects that stay
        local found = StaticFindObject("/Engine/Transient.GameEngine_0:LocalPlayer_0")
        localPlayer = IsValid(found) and found or nil
        Debug("Local player %s", localPlayer and "found" or "not found yet")
        if not localPlayer then return nil end
    end
    local pawn = Prop(Prop(localPlayer, "PlayerController"), "Pawn")
    if pawn and Value(pawn, "bActorIsBeingDestroyed") == true then pawn = nil end
    local path = PathOf(pawn)
    -- The menus have pawns of their own
    if path and not ClassOf(pawn):find("BP_PhantomPawn", 1, true) then
        if DEBUG then LogOnce("Controlling something else: " .. path) end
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

    -- Loading, paused, dead, ...
    local world = Prop(Prop(localPlayer, "ViewportClient"), "World")
    local state = Value(Prop(world, "GameState"), "GameState")
    if state ~= gameState then
        Debug("Game state: %s", tostring(state))
        if state == DEAD and gameState == PLAYING and not dead and readyAt then Effect("Death") end
        gameState = state
        if state ~= nil and state ~= PLAYING then ResetState() end
    end
    if state ~= nil and state ~= PLAYING then
        playerSince, playerPasses, readyAt = NowMs(), 0, nil
        return nil
    end

    playerPasses = playerPasses + 1
    if readyAt == nil then
        if playerPasses < READY_PASSES or NowMs() - playerSince < READY_MS then return nil end
        readyAt = NowMs()
        Debug("Player is ready.")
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
        Part("Hands",      HandsTick,     player)
        Part("Paddle",     PaddleTick,    player)
        Part("Health",     HealthTick,    player)
        Part("Explosions", ExplosionTick, player)
        if not Throttled("Guards", GUARD_MS) then Part("Guards", GuardTick, player) end
        if not Throttled("Slow", SLOW_MS) then
            Part("Pouches",    PouchTick,      player)
            Part("Cover",      CoverTick,      player)
            Part("Helicopter", HelicopterTick, player)
            Part("Collisions", CollisionTick,  player)
            Part("Shakes",     ShakeTick,      player)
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
if not canCall then Log("WARNING: The game's functions can't be called: most effects won't work.") end
if not pumping then Log("ERROR: Could not start the main loop.") end

ExecuteWithDelay(500, Next)

Log("Version " .. MOD_VERSION .. " loaded" .. (DEBUG and " (debug logging on)" or "") .. ", waiting for the player...")
