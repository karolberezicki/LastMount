# LastMount - WoW Addon

## Overview
Tracks the player's last used flying and ground mounts separately and resummons the one matching the current area via `/click LastMountButton` macro. Supports a fallback mount, a mount blacklist, and user-defined no-fly zones.

## Architecture
Single-file Lua addon (`LastMount.lua`) with no external dependencies.

### Key components
- **Mount Detection**: `UNIT_SPELLCAST_SUCCEEDED` (spell-to-mount lookup) + `COMPANION_UPDATE` (active mount scan). Both feed `SaveLastMount()`, which classifies the mount as flying or ground via `GetMountInfoExtraByID` mountTypeID against the `FLYING_MOUNT_TYPES` set.
- **Mount Button**: Plain `CreateFrame("Button")` — NOT SecureActionButtonTemplate. The hardware event from `/click` macro propagates to OnClick, allowing `C_MountJournal.SummonByID()` calls. OnClick picks the flying or ground slot via `CanFlyHere()`; chain: matching slot → fallback → last overall → 0 (random favorite).
- **Flyability Detection**: `CanFlyHere()` is layered, first hit wins: (1) `INSTANCE_FLYABLE_OVERRIDE[instanceID]` explicit true/false, (2) `instanceType == "scenario"` → false (Ritual Sites, delves, Torghast), (3) uiMap parent-chain walk against built-in `NO_FLY_MAPS` + user `db.noFlyZones` → false (covers Korthia: 1961 → 1543 The Maw), (4) `IsFlyableArea()`. Returns `(verdict, reasonString)`; the reason powers the `/lastmount nofly` diagnostic.
- **Options Panel**: Custom canvas frame registered via `Settings.RegisterCanvasLayoutCategory`
- **SavedVariables**: `LastMountDB` table with `lastMountID`, `lastFlyingMountID`, `lastGroundMountID`, `fallbackMountID`, `blacklist`, `noFlyZones` (uiMapID → zone name)

### Event flow
1. `ADDON_LOADED` → `InitDB()`, `CreateMountButton()`, `CreateOptionsPanel()`
2. `PLAYER_LOGIN` → `ValidateStoredMounts()`, `MigrateLegacyLastMount()` (one-time 1.0.x seed), `RegisterSlashCommands()`
3. `UNIT_SPELLCAST_SUCCEEDED` / `COMPANION_UPDATE` → detect and save current mount

## WoW API notes

### Mount IDs vs Spell IDs
- Internal logic uses **mount journal IDs** (for `SummonByID`, `GetMountInfoByID`)
- User-facing displays show **spell IDs** (matches Wowhead URLs)
- `C_MountJournal.GetMountInfoByID` returns: name(1), spellID(2), icon(3), isActive(4), isUsable(5), sourceType(6), isFavorite(7), ..., isCollected(11)
- `C_MountJournal.GetMountInfoExtraByID` returns mountTypeID as 5th value (= `Mount.db2` MountTypeID); flying-capable type IDs live in `FLYING_MOUNT_TYPES` — new flying types Blizzard adds must be appended there
- The wiki's mountTypeID list is stale (misses 426 drakes, 437 discs/clouds, 444, 445...). Re-derive per patch from wago.tools DB2 CSVs (`/db2/<Table>/csv?build=<x.y.z.build>`): `Mount` (MountTypeID per mount) → `MountType` (Capability_0..23) → `MountCapability`. A type is flying when a capability has flag 0x2, `ReqMapID = -1`, and a flight speed (`FlightCapabilityID > 0` for skyriding, or `ReqRidingSkill` 225/300/375 for steady flight). Capabilities with `ReqMapID` 1718 are Nazjatar underwater, not flight

### Flyability detection
- **`IsAdvancedFlyableArea()` reports flight *style* (skyriding terrain), NOT permission** — since the TWW pre-patch it is true even in no-fly zones (Korthia). Never OR it into a permission check. `IsFlyableArea()` is the permission bit and is already false indoors.
- `instanceID` = `select(8, GetInstanceInfo())` = Map.db2 ID. Korthia cannot be instance-keyed (shares world instance 2222 with all flyable Shadowlands zones) — hence the uiMap parent-chain walk.
- `NO_FLY_MAPS` invariant: entries must have no flyable descendant uiMaps (a hit blocks all children via the chain walk).
- If Blizzard ever ships a flyable scenario, add a `true` entry to `INSTANCE_FLYABLE_OVERRIDE` (the user escape hatch is no-fly-only).
- `C_PlayerInfo.GetGlidingInfo().canGlide` is useless pre-summon (requires already being on a skyriding mount).

### Settings API
- `Settings.RegisterCanvasLayoutCategory(frame, name)` → category object
- `Settings.RegisterAddOnCategory(category)` → places in AddOns tab
- `Settings.OpenToCategory(category:GetID())` → opens directly (single call, no workarounds needed)

## Critical Lua pattern
**Declare all shared `local` variables at the top of the file.** Lua closures capture locals in scope at function definition time. A function defined on line 100 cannot see a `local` declared on line 200 — it silently reads a global (nil) instead. This has caused real bugs in this addon.

## Slash commands
- `/lastmount` — open options panel
- `/lastmount help` — show status + usage
- `/lastmount fallback <name|spellID>` / `reset`
- `/lastmount blacklist add|remove|list <name|spellID>`
- `/lastmount nofly` — flyability diagnostic for the current zone (which layer decided)
- `/lastmount nofly add|remove|list` — user no-fly zone management (add/remove default to the current zone)

## Files
- `LastMount.toc` — addon metadata, Interface: 120107 (12.1.7)
- `LastMount.lua` — all logic in one file
- `assets/CHANGELOG.md` — the single changelog for all releases, newest first, dated with the CurseForge upload date. Every version bump gets an entry, written for players. The unreleased version is headed `(unreleased)` until it is uploaded
