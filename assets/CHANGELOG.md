# Changelog

Newest first. The CurseForge file changelogs are one-liners or empty, so these entries are written from the commit history and the released files themselves. Dates are CurseForge upload dates.

## 1.2.1 (unreleased)

- Updated for WoW 12.1.7.
- Fixed several flying mounts being remembered as ground mounts: after riding one, the button summoned it in no-fly zones and summoned an older flying mount where you can fly. Affected mounts include the Dragon Isles drakes (Renewed Proto-Drake, Highland Drake, Windborne Velocidrake, Cliffside Wylderdrake, Winding Slitherdrake, Grotto Netherwing Drake, Flourishing Whimsydrake), Red Flying Cloud, Golden Discus, Mogu Hazeblazer, Sky Surfer, the Goblin Waveshredders, Voidmancer's Starcarver, Charming Courier, Scorching Valor, Voyaging Wilderling and Otterworldly Ottuk Carrier.
  - A flying mount already remembered as your ground mount stays there until you next ride a ground mount.

## 1.2.0 (2026-07-30)

- The button now knows the zones where the game wrongly reports that you can fly, and summons your ground mount there instead of your flying mount: Korthia and The Maw, Oribos, Undermine, Siren Isle, Val and Naigtal, the Legion class halls, Argus, Ashran, Ritual Sites and more.
- Scenarios (delves, Torghast, Horrific Visions, Ritual Sites) always use your ground mount.
- The Dawnbreaker and Grand Time Adventure always use your flying mount, because the game misreports flying there (in The Dawnbreaker, after a `/reload`).
- Added your own no-fly zones: `/lastmount nofly add` marks the current zone, and `/lastmount nofly remove [name|mapID]` and `/lastmount nofly list` manage them. The options panel has a matching **No-fly Zones** section with an **Add Current Zone** button. A marked zone also covers its subzones.
- Added `/lastmount nofly`: shows the current zone, its map IDs and which rule decided between your flying and ground mount.

## 1.1.0 (2026-07-30)

- LastMount now remembers your last flying mount and your last ground mount separately, and the button summons the one that fits: your flying mount where you can fly (steady flight or skyriding), your ground mount everywhere else. If that one isn't set, it falls back to your fallback mount, then your last mount of either kind, then a random favorite.
- Your last mount from 1.0.x is sorted into the flying or ground slot on your first login.
- Blacklisting a mount also removes it from your remembered mounts.
- `/lastmount help` and the options panel show your last flying and last ground mount.
- TOC update for 12.0.7 and 12.1.0.

## 1.0.4 (2026-04-23)

- TOC update for 12.0.5.

## 1.0.3 (2026-03-11)

- Fixed mounts you don't own being remembered as your last mount, such as the spectral mount some zones give you as a ghost. Mount detection now pauses while you are dead or a ghost.

## 1.0.2 (2026-02-24)

- Performance: a burst of mount events now triggers one mount scan instead of one per event, the game only reports your own spell casts to the addon, and the options panel reuses its blacklist rows instead of creating new ones on every refresh.

## 1.0.1 (2026-02-06)

- Fixed the download's folder layout: the files are now inside a `LastMount` folder, so the addon installs correctly. The code is unchanged from 1.0.0.

## 1.0.0 (2026-02-05)

- First release, for Midnight (12.0.0). LastMount remembers the mount you last rode and resummons it with a `/click LastMountButton` macro, or dismounts you if you are mounted.
- A fallback mount is summoned when no last mount is known, otherwise a random favorite.
- A blacklist keeps chosen mounts from ever being remembered.
- Mounts you no longer own are forgotten on login.
- Everything is set in the options panel (ESC > Options > AddOns > LastMount) or with `/lastmount` commands, by mount name or Wowhead spell ID.
