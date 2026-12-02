local addonName, ns = ...

-- Saved variable (initialized on ADDON_LOADED)
local db

-- Runtime state
local lastMountID
local lastFlyingMountID
local lastGroundMountID
local fallbackMountID
local blacklist
local noFlyZones
local mountButton
local optionsCategory

-- Lazy spell-to-mount lookup
local spellToMount

-- Throttle for COMPANION_UPDATE
local companionUpdatePending = false
local COMPANION_THROTTLE = 0.5

local DB_DEFAULTS = {
    lastMountID = nil,
    lastFlyingMountID = nil,
    lastGroundMountID = nil,
    fallbackMountID = nil,
    blacklist = {},
    noFlyZones = {}, -- user no-fly zones: uiMapID -> zone name
}

-- mountTypeIDs that can fly (5th return of C_MountJournal.GetMountInfoExtraByID).
-- Derived from the MountType + MountCapability DB2 tables (12.1.7.71240): a type
-- is flying when a capability gives it flight speed (steady flight or skyriding)
-- outside a single map. Everything else (230/291 ground, 231/232/254/269/412
-- aquatic, 241/284/408/447/478 special) is treated as ground here.
-- New flying types Blizzard adds must be appended.
local FLYING_MOUNT_TYPES = {
    [242] = true, -- Swift Spectral mounts (hidden, used while dead)
    [247] = true, -- legacy Red Flying Cloud type (the cloud moved to 437)
    [248] = true, -- most steady-flight mounts
    [398] = true, -- Kua'fon's Harness type (no mounts left on it)
    [402] = true, -- skyriding only
    [407] = true, -- flying + aquatic (Otterworldly Ottuk Carrier)
    [409] = true, -- Soar
    [411] = true, -- Whelpling
    [424] = true, -- skyriding + steady flight (majority post-TWW)
    [426] = true, -- Dragon Isles drakes (Renewed Proto-Drake, Highland Drake...)
    [430] = true, -- Whelpling
    [435] = true, -- Soar
    [436] = true, -- flying + aquatic (Wondrous Wavewhisker)
    [437] = true, -- Red Flying Cloud, Golden Discus, Sky Surfer, Waveshredders
    [442] = true, -- Soar
    [444] = true, -- Charming Courier, Scorching Valor
    [445] = true, -- Voyaging Wilderling
    [446] = true, -- Unstable Rocket (skyriding variant)
}

-- Explicit flyability overrides keyed by instanceID (select(8, GetInstanceInfo()),
-- i.e. the Map.db2 ID). Checked first: an entry here beats every other rule.
-- false = IsFlyableArea() wrongly reports true (world-type instances built on
-- flyable terrain); true = IsFlyableArea() wrongly reports false or is flaky.
-- Korthia CANNOT go here: it shares world instance 2222 with all the flyable
-- Shadowlands zones — that is what NO_FLY_MAPS below is for.
local INSTANCE_FLYABLE_OVERRIDE = {
    -- Legion class halls (flyable-terrain copies)
    [1107] = false, -- Dreadscar Rift (Warlock)
    [1469] = false, -- Heart of Azeroth (Shaman)
    [1479] = false, -- Skyhold (Warrior)
    [1514] = false, -- The Wandering Isle (Monk)
    [1519] = false, -- The Fel Hammer (Demon Hunter)
    -- World-type instances where IsFlyableArea() lies true
    [1191] = false, -- Ashran
    [1265] = false, -- Tanaan Jungle intro
    [1463] = false, -- Helheim exterior
    [1669] = false, -- Argus
    [1750] = false, -- Azuremyst Isle (7.3 intro)
    [2275] = false, -- Lesser Vision of the Vale of Eternal Twilight
    [2364] = false, -- The Maw (instanced intro)
    [2456] = false, -- The Maw (instanced questing variant)
    [3047] = false, -- Val (Midnight)
    [3075] = false, -- Naigtal (Midnight)
    -- IsFlyableArea() wrongly false / flaky
    [2512] = true,  -- Grand Time Adventure
    [2662] = true,  -- The Dawnbreaker (flying dungeon; API lies after /reload)
}

-- No-fly uiMapIDs, matched by walking the C_Map.GetBestMapForUnit("player")
-- parent chain (child -> parentMapID -> ...). An entry therefore also covers
-- every descendant map: 1543 The Maw chain-covers Korthia (1961 -> 1543).
-- INVARIANT: never add a map that has flyable descendant maps.
-- Val/Naigtal appear BOTH here and above deliberately: they exist as
-- standalone instances (instanceIDs 3047/3075) AND as uiMaps parented under
-- flyable Voidstorm (2405).
local NO_FLY_MAPS = {
    [1543] = true, -- The Maw (covers Korthia and Torghast via parent chain)
    [1961] = true, -- Korthia (explicit, belt and braces)
    [1670] = true, -- Oribos: Ring of Fates
    [1671] = true, -- Oribos: Ring of Transference
    [1672] = true, -- Oribos: The Enclave
    [1673] = true, -- Oribos: The Crucible
    [2346] = true, -- Undermine
    [2374] = true, -- Undermine (interior)
    [2369] = true, -- Siren Isle
    [2599] = true, -- Val
    [2622] = true, -- Val
    [2600] = true, -- Naigtal
    [2623] = true, -- Naigtal
    [2646] = true, -- Naigtal
    [2585] = true, -- Ritual Site terrain copy (Broken Throne / Zul'Aman)
    [2594] = true, -- Ritual Site terrain copy (Daggerspine Point / Eversong)
    [2598] = true, -- Ritual Site terrain copy (generic)
}

local function InitDB()
    if not LastMountDB then
        LastMountDB = {}
    end
    for k, v in pairs(DB_DEFAULTS) do
        if LastMountDB[k] == nil then
            LastMountDB[k] = v
        end
    end
    if type(LastMountDB.blacklist) ~= "table" then
        LastMountDB.blacklist = {}
    end
    if type(LastMountDB.noFlyZones) ~= "table" then
        LastMountDB.noFlyZones = {}
    end
    db = LastMountDB
    lastMountID = db.lastMountID
    lastFlyingMountID = db.lastFlyingMountID
    lastGroundMountID = db.lastGroundMountID
    fallbackMountID = db.fallbackMountID
    blacklist = db.blacklist
    noFlyZones = db.noFlyZones
end

---------------------------------------------------------------------------
-- Mount Detection
---------------------------------------------------------------------------

local function FindActiveMount()
    local mountIDs = C_MountJournal.GetMountIDs()
    for _, mountID in ipairs(mountIDs) do
        local name, spellID, _, isActive, _, _, _, _, _, _, isCollected = C_MountJournal.GetMountInfoByID(mountID)
        if isActive and isCollected then
            return mountID
        end
    end
    return nil
end

local function BuildMountSpellLookup()
    if spellToMount then return end
    spellToMount = {}
    local mountIDs = C_MountJournal.GetMountIDs()
    for _, mountID in ipairs(mountIDs) do
        local name, spellID = C_MountJournal.GetMountInfoByID(mountID)
        if spellID then
            spellToMount[spellID] = mountID
        end
    end
end

local function IsFlyingMount(mountID)
    local _, _, _, _, mountTypeID = C_MountJournal.GetMountInfoExtraByID(mountID)
    return mountTypeID ~= nil and FLYING_MOUNT_TYPES[mountTypeID] == true
end

-- Single save path for both detection events: blacklist and isCollected are
-- checked once, then the overall slot plus the flying OR ground slot update.
local function SaveLastMount(mountID)
    if blacklist and blacklist[mountID] then return end
    local _, _, _, _, _, _, _, _, _, _, isCollected = C_MountJournal.GetMountInfoByID(mountID)
    if not isCollected then return end
    lastMountID = mountID
    db.lastMountID = mountID
    if IsFlyingMount(mountID) then
        lastFlyingMountID = mountID
        db.lastFlyingMountID = mountID
    else
        lastGroundMountID = mountID
        db.lastGroundMountID = mountID
    end
end

-- Evict a mount from all tracked slots (used when it gets blacklisted).
-- Deliberately leaves fallbackMountID alone: fallback is an explicit user choice.
local function ClearTrackedMount(mountID)
    if lastMountID == mountID then
        lastMountID = nil
        db.lastMountID = nil
    end
    if lastFlyingMountID == mountID then
        lastFlyingMountID = nil
        db.lastFlyingMountID = nil
    end
    if lastGroundMountID == mountID then
        lastGroundMountID = nil
        db.lastGroundMountID = nil
    end
end

local function OnSpellcastSucceeded(unit, _, spellID)
    -- Unit is always "player" (filtered via RegisterUnitEvent)
    if UnitIsDeadOrGhost("player") then return end
    BuildMountSpellLookup()
    local mountID = spellToMount[spellID]
    if mountID then
        SaveLastMount(mountID)
    end
end

local function OnCompanionUpdate()
    if UnitIsDeadOrGhost("player") then return end
    if not IsMounted() then return end
    -- Throttle: coalesce rapid COMPANION_UPDATE bursts into a single scan
    if companionUpdatePending then return end
    companionUpdatePending = true
    C_Timer.After(COMPANION_THROTTLE, function()
        companionUpdatePending = false
        if UnitIsDeadOrGhost("player") then return end
        if not IsMounted() then return end
        local mountID = FindActiveMount()
        if mountID then
            SaveLastMount(mountID)
        end
    end)
end

---------------------------------------------------------------------------
-- Mount Button
---------------------------------------------------------------------------

-- Decide whether the flying slot should be summoned here. Layered; first
-- match wins:
--   1. INSTANCE_FLYABLE_OVERRIDE — explicit true/false per instanceID.
--   2. Scenario instances are never flyable (Ritual Sites, Torghast, delves,
--      Horrific Visions...). No known scenario allows flying; if one ever
--      does, add a true override to INSTANCE_FLYABLE_OVERRIDE.
--   3. Built-in NO_FLY_MAPS / user db.noFlyZones, matched by walking the
--      uiMap parent chain (covers Korthia: 1961 -> 1543 The Maw).
--   4. IsFlyableArea() — the actual permission bit. Since the TWW pre-patch,
--      IsAdvancedFlyableArea() answers "is skyriding the flight STYLE here"
--      and is true even in no-fly zones like Korthia; it must never be OR'd
--      into a permission check. IsFlyableArea() is already false indoors.
-- No riding-skill check: a flying mount summoned by a non-flyer simply walks.
-- Returns verdict plus the deciding layer (for the /lastmount nofly diagnostic).
local function CanFlyHere()
    local _, instanceType, _, _, _, _, _, instanceID = GetInstanceInfo()

    local override = INSTANCE_FLYABLE_OVERRIDE[instanceID]
    if override ~= nil then
        return override, "instance override (" .. instanceID .. ")"
    end

    if instanceType == "scenario" then
        return false, "scenario instance"
    end

    local mapID = C_Map.GetBestMapForUnit("player")
    local hops = 0
    while mapID and mapID > 0 and hops < 10 do
        if NO_FLY_MAPS[mapID] then
            return false, "built-in no-fly zone (mapID " .. mapID .. ")"
        end
        if noFlyZones and noFlyZones[mapID] then
            return false, "user no-fly zone (mapID " .. mapID .. ")"
        end
        local info = C_Map.GetMapInfo(mapID)
        mapID = info and info.parentMapID
        hops = hops + 1
    end

    return IsFlyableArea(), "IsFlyableArea()"
end

local function CreateMountButton()
    mountButton = CreateFrame("Button", "LastMountButton", UIParent)
    mountButton:RegisterForClicks("AnyUp")
    mountButton:Show()

    mountButton:SetScript("OnClick", function(self, button, down)
        if IsMounted() then
            C_MountJournal.Dismiss()
            return
        end

        local id
        if CanFlyHere() then
            id = lastFlyingMountID or fallbackMountID or lastMountID or 0
        else
            id = lastGroundMountID or fallbackMountID or lastMountID or 0
        end
        C_MountJournal.SummonByID(id)
    end)
end

---------------------------------------------------------------------------
-- Slash Commands
---------------------------------------------------------------------------

local function GetMountName(mountID)
    if not mountID then return nil end
    local name = C_MountJournal.GetMountInfoByID(mountID)
    return name
end

local function GetMountSpellID(mountID)
    if not mountID then return nil end
    local _, spellID = C_MountJournal.GetMountInfoByID(mountID)
    return spellID
end

local function ShowStatus()
    local lastName = GetMountName(lastMountID)
    local flyName = GetMountName(lastFlyingMountID)
    local groundName = GetMountName(lastGroundMountID)
    local fbName = GetMountName(fallbackMountID)

    print("|cff00ccffLastMount|r status:")
    if lastName then
        print("  Last mount: |cff00ff00" .. lastName .. "|r (ID: " .. (GetMountSpellID(lastMountID) or "?") .. ")")
    else
        print("  Last mount: |cff888888none|r")
    end
    if flyName then
        print("  Last flying: |cff00ff00" .. flyName .. "|r (ID: " .. (GetMountSpellID(lastFlyingMountID) or "?") .. ")")
    else
        print("  Last flying: |cff888888none|r")
    end
    if groundName then
        print("  Last ground: |cff00ff00" .. groundName .. "|r (ID: " .. (GetMountSpellID(lastGroundMountID) or "?") .. ")")
    else
        print("  Last ground: |cff888888none|r")
    end
    if fbName then
        print("  Fallback: |cff00ff00" .. fbName .. "|r (ID: " .. (GetMountSpellID(fallbackMountID) or "?") .. ")")
    else
        print("  Fallback: |cff888888none|r")
    end
    local blCount = 0
    if blacklist then
        for _ in pairs(blacklist) do blCount = blCount + 1 end
    end
    print("  Blacklisted: |cffffff00" .. blCount .. "|r mount(s)")
    local nfCount = 0
    if noFlyZones then
        for _ in pairs(noFlyZones) do nfCount = nfCount + 1 end
    end
    print("  No-fly zones: |cffffff00" .. nfCount .. "|r user zone(s)")
    print("  Macro: |cffffff00/click LastMountButton|r")
end

local function FindMountByName(input)
    local search = strtrim(input)
    if search == "" then return nil end

    local searchID = tonumber(search)
    local searchLower = search:lower()
    local mountIDs = C_MountJournal.GetMountIDs()
    local exactMatch, substringMatch

    for _, mountID in ipairs(mountIDs) do
        local name, spellID, _, _, _, _, _, _, _, _, isCollected = C_MountJournal.GetMountInfoByID(mountID)
        if isCollected and name then
            if searchID and spellID == searchID then
                return mountID
            end
            local lower = name:lower()
            if lower == searchLower then
                exactMatch = mountID
                break
            elseif not substringMatch and lower:find(searchLower, 1, true) then
                substringMatch = mountID
            end
        end
    end

    return exactMatch or substringMatch
end

local function SetFallbackByName(input)
    if strtrim(input) == "" then
        print("|cff00ccffLastMount|r: Please provide a mount name or spell ID.")
        return
    end

    local match = FindMountByName(input)
    if match then
        fallbackMountID = match
        db.fallbackMountID = match
        local name = GetMountName(match)
        print("|cff00ccffLastMount|r: Fallback set to |cff00ff00" .. name .. "|r (ID: " .. (GetMountSpellID(match) or "?") .. ")")
    else
        print("|cff00ccffLastMount|r: No collected mount found matching \"" .. input .. "\".")
    end
end

local function ClearFallback()
    fallbackMountID = nil
    db.fallbackMountID = nil
    print("|cff00ccffLastMount|r: Fallback mount cleared.")
end

local function AddToBlacklist(input)
    if strtrim(input) == "" then
        print("|cff00ccffLastMount|r: Please provide a mount name or spell ID.")
        return
    end
    local mountID = FindMountByName(input)
    if not mountID then
        print("|cff00ccffLastMount|r: No collected mount found matching \"" .. input .. "\".")
        return
    end
    if blacklist[mountID] then
        print("|cff00ccffLastMount|r: |cff00ff00" .. GetMountName(mountID) .. "|r is already blacklisted.")
        return
    end
    blacklist[mountID] = true
    ClearTrackedMount(mountID)
    print("|cff00ccffLastMount|r: Added |cff00ff00" .. GetMountName(mountID) .. "|r to blacklist.")
end

local function RemoveFromBlacklist(input)
    local mountID = FindMountByName(input)
    if not mountID or not blacklist[mountID] then
        print("|cff00ccffLastMount|r: Mount not found in blacklist.")
        return
    end
    blacklist[mountID] = nil
    local name = GetMountName(mountID)
    print("|cff00ccffLastMount|r: Removed |cff00ff00" .. name .. "|r from blacklist.")
end

local function ListBlacklist()
    local count = 0
    for mountID in pairs(blacklist) do
        local name = GetMountName(mountID) or "Unknown"
        print("  |cff00ff00" .. name .. "|r (ID: " .. (GetMountSpellID(mountID) or "?") .. ")")
        count = count + 1
    end
    if count == 0 then
        print("|cff00ccffLastMount|r: Blacklist is empty.")
    else
        print("|cff00ccffLastMount|r: " .. count .. " mount(s) blacklisted.")
    end
end

local function AddNoFlyZone()
    local mapID = C_Map.GetBestMapForUnit("player")
    if not mapID or mapID == 0 then
        print("|cff00ccffLastMount|r: Cannot determine the current zone; try again in a moment.")
        return
    end
    if NO_FLY_MAPS[mapID] then
        print("|cff00ccffLastMount|r: This zone is already on LastMount's built-in no-fly list.")
        return
    end
    if noFlyZones[mapID] then
        print("|cff00ccffLastMount|r: |cff00ff00" .. noFlyZones[mapID] .. "|r is already in your no-fly list.")
        return
    end
    local info = C_Map.GetMapInfo(mapID)
    local name = (info and info.name) or ("Map " .. mapID)
    noFlyZones[mapID] = name
    print("|cff00ccffLastMount|r: Added |cff00ff00" .. name .. "|r (mapID " .. mapID .. ") to no-fly zones. The ground mount will be used here.")
end

local function RemoveNoFlyZone(input)
    local mapID
    if input == "" then
        mapID = C_Map.GetBestMapForUnit("player")
        if not mapID or not noFlyZones[mapID] then
            if mapID and NO_FLY_MAPS[mapID] then
                print("|cff00ccffLastMount|r: This zone is on LastMount's built-in no-fly list and cannot be removed.")
            else
                print("|cff00ccffLastMount|r: The current zone is not in your no-fly list.")
            end
            return
        end
    else
        local num = tonumber(input)
        if num and noFlyZones[num] then
            mapID = num
        else
            local search = input:lower()
            local substringMatch
            for id, name in pairs(noFlyZones) do
                local lower = name:lower()
                if lower == search then
                    mapID = id
                    break
                elseif not substringMatch and lower:find(search, 1, true) then
                    substringMatch = id
                end
            end
            mapID = mapID or substringMatch
        end
        if not mapID then
            print("|cff00ccffLastMount|r: No no-fly zone found matching \"" .. input .. "\".")
            return
        end
    end
    local name = noFlyZones[mapID]
    noFlyZones[mapID] = nil
    print("|cff00ccffLastMount|r: Removed |cff00ff00" .. name .. "|r from no-fly zones.")
end

local function ListNoFlyZones()
    local count = 0
    for mapID, name in pairs(noFlyZones) do
        print("  |cff00ff00" .. name .. "|r (mapID " .. mapID .. ")")
        count = count + 1
    end
    if count == 0 then
        print("|cff00ccffLastMount|r: No user no-fly zones. Built-in no-fly zones are handled automatically.")
    else
        print("|cff00ccffLastMount|r: " .. count .. " user no-fly zone(s).")
    end
end

local function ShowNoFlyDiagnostic()
    local instName, instanceType, _, _, _, _, _, instanceID = GetInstanceInfo()
    local mapID = C_Map.GetBestMapForUnit("player")
    local mapInfo = mapID and C_Map.GetMapInfo(mapID)
    local zoneName = (mapInfo and mapInfo.name) or "Unknown"

    -- uiMap parent chain, e.g. "1961 > 1543 > 1550 > 946"
    local chain
    local m, hops = mapID, 0
    while m and m > 0 and hops < 10 do
        chain = chain and (chain .. " > " .. m) or tostring(m)
        local info = C_Map.GetMapInfo(m)
        m = info and info.parentMapID
        hops = hops + 1
    end

    local canFly, reason = CanFlyHere()

    print("|cff00ccffLastMount|r zone diagnostic:")
    print("  Zone: |cff00ff00" .. zoneName .. "|r (mapID " .. tostring(mapID) .. ", chain " .. (chain or "?") .. ")")
    print("  Instance: " .. tostring(instName) .. " (instanceID " .. tostring(instanceID) .. ", type " .. tostring(instanceType) .. ")")
    print("  IsFlyableArea: " .. tostring(IsFlyableArea()) .. "  IsAdvancedFlyableArea: " .. tostring(IsAdvancedFlyableArea()))
    print("  Verdict: " .. (canFly and "|cff00ff00flying|r" or "|cffffff00ground|r") .. " slot — decided by " .. reason)
end

local function PrintUsage()
    print("|cff00ccffLastMount|r usage:")
    print("  |cffffff00/lastmount|r — open options panel")
    print("  |cffffff00/lastmount help|r — show status and commands")
    print("  |cffffff00/lastmount fallback <name|id>|r — set fallback mount")
    print("  |cffffff00/lastmount fallback reset|r — clear fallback mount")
    print("  |cffffff00/lastmount blacklist add <name|id>|r — blacklist a mount")
    print("  |cffffff00/lastmount blacklist remove <name|id>|r — remove from blacklist")
    print("  |cffffff00/lastmount blacklist list|r — show blacklisted mounts")
    print("  |cffffff00/lastmount nofly|r — diagnose flyability of the current zone")
    print("  |cffffff00/lastmount nofly add|r — force ground mount in the current zone")
    print("  |cffffff00/lastmount nofly remove [name|mapID]|r — unmark a zone (default: current)")
    print("  |cffffff00/lastmount nofly list|r — show your no-fly zones")
end

local function RegisterSlashCommands()
    SLASH_LASTMOUNT1 = "/lastmount"
    SlashCmdList["LASTMOUNT"] = function(msg)
        local cmd, rest = msg:match("^(%S+)%s*(.*)")
        if not cmd then
            if msg and strtrim(msg) ~= "" then
                PrintUsage()
            else
                Settings.OpenToCategory(optionsCategory:GetID())
            end
            return
        end

        cmd = cmd:lower()
        if cmd == "help" then
            ShowStatus()
            PrintUsage()
        elseif cmd == "fallback" then
            rest = strtrim(rest or "")
            if rest == "" then
                PrintUsage()
            elseif rest:lower() == "reset" then
                ClearFallback()
            else
                SetFallbackByName(rest)
            end
        elseif cmd == "blacklist" then
            rest = strtrim(rest or "")
            local sub, arg = rest:match("^(%S+)%s*(.*)")
            if not sub then
                PrintUsage()
                return
            end
            sub = sub:lower()
            if sub == "add" then
                AddToBlacklist(strtrim(arg or ""))
            elseif sub == "remove" then
                RemoveFromBlacklist(strtrim(arg or ""))
            elseif sub == "list" then
                ListBlacklist()
            else
                PrintUsage()
            end
        elseif cmd == "nofly" then
            rest = strtrim(rest or "")
            local sub, arg = rest:match("^(%S+)%s*(.*)")
            if not sub then
                ShowNoFlyDiagnostic()
                return
            end
            sub = sub:lower()
            if sub == "add" then
                AddNoFlyZone()
            elseif sub == "remove" then
                RemoveNoFlyZone(strtrim(arg or ""))
            elseif sub == "list" then
                ListNoFlyZones()
            else
                PrintUsage()
            end
        else
            PrintUsage()
        end
    end
end

---------------------------------------------------------------------------
-- Validate stored mount IDs on login
---------------------------------------------------------------------------

local function ValidateStoredMounts()
    local function validate(id)
        if not id then return nil end
        local name, _, _, _, _, _, _, _, _, _, isCollected = C_MountJournal.GetMountInfoByID(id)
        if name and isCollected then return id end
        return nil
    end
    lastMountID = validate(lastMountID)
    db.lastMountID = lastMountID
    lastFlyingMountID = validate(lastFlyingMountID)
    db.lastFlyingMountID = lastFlyingMountID
    lastGroundMountID = validate(lastGroundMountID)
    db.lastGroundMountID = lastGroundMountID
    fallbackMountID = validate(fallbackMountID)
    db.fallbackMountID = fallbackMountID
end

-- One-time seed for users upgrading from 1.0.x: classify the legacy lastMountID
-- into the flying or ground slot. Runs after validation; if the journal has no
-- type data yet (mountTypeID nil) nothing is written and it retries next login.
local function MigrateLegacyLastMount()
    if not lastMountID then return end
    if lastFlyingMountID or lastGroundMountID then return end
    local _, _, _, _, mountTypeID = C_MountJournal.GetMountInfoExtraByID(lastMountID)
    if not mountTypeID then return end
    if FLYING_MOUNT_TYPES[mountTypeID] then
        lastFlyingMountID = lastMountID
        db.lastFlyingMountID = lastMountID
    else
        lastGroundMountID = lastMountID
        db.lastGroundMountID = lastMountID
    end
end

---------------------------------------------------------------------------
-- Options Panel
---------------------------------------------------------------------------

local optionsPanel
local RefreshPanel

local function CreateOptionsPanel()
    local panel = CreateFrame("Frame")
    panel.name = "LastMount"
    panel:Hide()

    local INDENT = 16
    local yOff = -16

    -- Title
    local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", INDENT, yOff)
    title:SetText("LastMount")
    yOff = yOff - 30

    -- Status: last mount
    local statusLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    statusLabel:SetPoint("TOPLEFT", INDENT, yOff)
    statusLabel:SetText("Last mount:")
    local statusValue = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    statusValue:SetPoint("LEFT", statusLabel, "RIGHT", 6, 0)
    yOff = yOff - 24

    -- Status: last flying mount
    local flyLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    flyLabel:SetPoint("TOPLEFT", INDENT, yOff)
    flyLabel:SetText("Last flying:")
    local flyValue = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    flyValue:SetPoint("LEFT", flyLabel, "RIGHT", 6, 0)
    yOff = yOff - 24

    -- Status: last ground mount
    local groundLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    groundLabel:SetPoint("TOPLEFT", INDENT, yOff)
    groundLabel:SetText("Last ground:")
    local groundValue = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    groundValue:SetPoint("LEFT", groundLabel, "RIGHT", 6, 0)
    yOff = yOff - 24

    -----------------------------------------------------------------------
    -- Fallback section
    -----------------------------------------------------------------------
    local fbHeader = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    fbHeader:SetPoint("TOPLEFT", INDENT, yOff)
    fbHeader:SetText("Fallback mount:")
    local fbValue = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    fbValue:SetPoint("LEFT", fbHeader, "RIGHT", 6, 0)
    yOff = yOff - 26

    local fbEditBox = CreateFrame("EditBox", nil, panel, "InputBoxTemplate")
    fbEditBox:SetPoint("TOPLEFT", INDENT, yOff)
    fbEditBox:SetSize(200, 22)
    fbEditBox:SetAutoFocus(false)

    local fbSetBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    fbSetBtn:SetPoint("LEFT", fbEditBox, "RIGHT", 6, 0)
    fbSetBtn:SetSize(60, 22)
    fbSetBtn:SetText("Set")
    fbSetBtn:SetScript("OnClick", function()
        local text = fbEditBox:GetText()
        if strtrim(text) == "" then return end
        local mountID = FindMountByName(text)
        if mountID then
            fallbackMountID = mountID
            db.fallbackMountID = mountID
            fbEditBox:SetText("")
            RefreshPanel()
        else
            print("|cff00ccffLastMount|r: No collected mount found matching \"" .. text .. "\".")
        end
    end)

    local fbClearBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    fbClearBtn:SetPoint("LEFT", fbSetBtn, "RIGHT", 6, 0)
    fbClearBtn:SetSize(60, 22)
    fbClearBtn:SetText("Clear")
    fbClearBtn:SetScript("OnClick", function()
        fallbackMountID = nil
        db.fallbackMountID = nil
        RefreshPanel()
    end)

    yOff = yOff - 34

    -----------------------------------------------------------------------
    -- Blacklist section
    -----------------------------------------------------------------------
    local blHeader = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    blHeader:SetPoint("TOPLEFT", INDENT, yOff)
    blHeader:SetText("Blacklisted Mounts")
    yOff = yOff - 24

    local blEditBox = CreateFrame("EditBox", nil, panel, "InputBoxTemplate")
    blEditBox:SetPoint("TOPLEFT", INDENT, yOff)
    blEditBox:SetSize(200, 22)
    blEditBox:SetAutoFocus(false)

    local blAddBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    blAddBtn:SetPoint("LEFT", blEditBox, "RIGHT", 6, 0)
    blAddBtn:SetSize(60, 22)
    blAddBtn:SetText("Add")
    blAddBtn:SetScript("OnClick", function()
        local text = blEditBox:GetText()
        if strtrim(text) == "" then return end
        local mountID = FindMountByName(text)
        if mountID then
            blacklist[mountID] = true
            ClearTrackedMount(mountID)
            blEditBox:SetText("")
            RefreshPanel()
        else
            print("|cff00ccffLastMount|r: No collected mount found matching \"" .. text .. "\".")
        end
    end)

    yOff = yOff - 30

    -- Container for blacklist rows (rebuilt on refresh)
    local blListAnchor = CreateFrame("Frame", nil, panel)
    blListAnchor:SetPoint("TOPLEFT", INDENT, yOff)
    blListAnchor:SetSize(400, 1)

    -----------------------------------------------------------------------
    -- No-fly zones section (repositioned below the blacklist rows on refresh)
    -----------------------------------------------------------------------
    local nfSection = CreateFrame("Frame", nil, panel)
    nfSection:SetSize(400, 54)
    nfSection:SetPoint("TOPLEFT", blListAnchor, "TOPLEFT", 0, -12) -- placeholder; RefreshPanel repositions

    local nfHeader = nfSection:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    nfHeader:SetPoint("TOPLEFT", 0, 0)
    nfHeader:SetText("No-fly Zones")

    local nfAddBtn = CreateFrame("Button", nil, nfSection, "UIPanelButtonTemplate")
    nfAddBtn:SetPoint("TOPLEFT", 0, -22)
    nfAddBtn:SetSize(140, 22)
    nfAddBtn:SetText("Add Current Zone")
    nfAddBtn:SetScript("OnClick", function()
        AddNoFlyZone()
        RefreshPanel()
    end)

    -- Container for no-fly zone rows (rebuilt on refresh)
    local nfListAnchor = CreateFrame("Frame", nil, nfSection)
    nfListAnchor:SetPoint("TOPLEFT", 0, -52)
    nfListAnchor:SetSize(400, 1)

    -- Store references for refresh
    panel._statusValue = statusValue
    panel._flyValue = flyValue
    panel._groundValue = groundValue
    panel._fbValue = fbValue
    panel._blListAnchor = blListAnchor

    -- Frame pool for blacklist rows
    local blRowPool = {}
    local blRowPoolSize = 0

    local function AcquireRow(parent)
        for i = 1, blRowPoolSize do
            local row = blRowPool[i]
            if not row._inUse then
                row._inUse = true
                row:SetParent(parent)
                row:Show()
                return row
            end
        end
        -- Create new row
        local row = CreateFrame("Frame", nil, parent)
        row:SetSize(400, 20)
        row._nameStr = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
        row._nameStr:SetPoint("LEFT", 0, 0)
        row._removeBtn = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
        row._removeBtn:SetPoint("LEFT", row._nameStr, "RIGHT", 8, 0)
        row._removeBtn:SetSize(70, 20)
        row._removeBtn:SetText("Remove")
        row._inUse = true
        blRowPoolSize = blRowPoolSize + 1
        blRowPool[blRowPoolSize] = row
        return row
    end

    local function ReleaseAllRows()
        for i = 1, blRowPoolSize do
            local row = blRowPool[i]
            row._inUse = false
            row:Hide()
            row:ClearAllPoints()
        end
    end

    function RefreshPanel()
        -- Status
        local lastName = GetMountName(lastMountID)
        statusValue:SetText(lastName and (lastName .. "  (ID: " .. (GetMountSpellID(lastMountID) or "?") .. ")") or "None")

        local flyName = GetMountName(lastFlyingMountID)
        flyValue:SetText(flyName and (flyName .. "  (ID: " .. (GetMountSpellID(lastFlyingMountID) or "?") .. ")") or "None")

        local groundName = GetMountName(lastGroundMountID)
        groundValue:SetText(groundName and (groundName .. "  (ID: " .. (GetMountSpellID(lastGroundMountID) or "?") .. ")") or "None")

        -- Fallback
        local fbName = GetMountName(fallbackMountID)
        fbValue:SetText(fbName and (fbName .. "  (ID: " .. (GetMountSpellID(fallbackMountID) or "?") .. ")") or "None")

        -- Recycle old blacklist rows
        ReleaseAllRows()

        -- Build blacklist rows (reusing pooled frames)
        local rowY = 0
        for mountID in pairs(blacklist) do
            local row = AcquireRow(blListAnchor)
            row:SetPoint("TOPLEFT", 0, rowY)

            local name = GetMountName(mountID) or "Unknown"
            row._nameStr:SetText(name .. "  (ID: " .. (GetMountSpellID(mountID) or "?") .. ")")

            row._removeBtn:SetScript("OnClick", function()
                blacklist[mountID] = nil
                RefreshPanel()
            end)

            rowY = rowY - 22
        end

        -- Reposition the no-fly section below the last blacklist row
        nfSection:ClearAllPoints()
        nfSection:SetPoint("TOPLEFT", blListAnchor, "TOPLEFT", 0, rowY - 12)

        -- Build no-fly zone rows from the same row pool
        local nfY = 0
        for mapID, zoneName in pairs(noFlyZones) do
            local row = AcquireRow(nfListAnchor)
            row:SetPoint("TOPLEFT", 0, nfY)
            row._nameStr:SetText(zoneName .. "  (mapID " .. mapID .. ")")

            row._removeBtn:SetScript("OnClick", function()
                noFlyZones[mapID] = nil
                RefreshPanel()
            end)

            nfY = nfY - 22
        end
    end

    panel:SetScript("OnShow", RefreshPanel)

    -- Register with modern Settings API
    local category = Settings.RegisterCanvasLayoutCategory(panel, panel.name)
    Settings.RegisterAddOnCategory(category)

    optionsPanel = panel
    optionsCategory = category
end

---------------------------------------------------------------------------
-- Event Handling
---------------------------------------------------------------------------

local frame = CreateFrame("Frame")

frame:SetScript("OnEvent", function(self, event, ...)
    if event == "ADDON_LOADED" then
        local loaded = ...
        if loaded == addonName then
            InitDB()
            CreateMountButton()
            CreateOptionsPanel()
            self:UnregisterEvent("ADDON_LOADED")
            self:RegisterEvent("PLAYER_LOGIN")
            self:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
            pcall(self.RegisterEvent, self, "COMPANION_UPDATE")
        end
    elseif event == "PLAYER_LOGIN" then
        ValidateStoredMounts()
        MigrateLegacyLastMount()
        RegisterSlashCommands()
    elseif event == "COMPANION_UPDATE" then
        OnCompanionUpdate()
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        OnSpellcastSucceeded(...)
    end
end)

frame:RegisterEvent("ADDON_LOADED")
