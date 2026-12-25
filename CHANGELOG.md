# Changelog

## 2.4.0

First public MDL3 release. Version 2.x is a ground-up rewrite of the 1.x
Shared Loader addon for MDL3 + HD2 Data Hub (`MDL3.gui`, PUC Lua 5.1, zero
memory offsets, zero FFI). Addon GUID is unchanged for in-place upgrades.

- **ESP enemy flicker fixed**: 0.45 s `enemy_track` poll-miss grace with
  instant death eviction, mobile boss-turret promotion, and a native
  `kill=false` supplement for Impaler and MK2 variants that HD2 Data Hub
  0.7.5 skips.
- **Real-time dynamic FOV solver** via depth-verified pinhole inversion of
  `HD2Data.aim().screen`, handling sprint / FRV / ADS FOV changes without
  memory offsets.
- **Expanded catalogs**: Illuminate landed / invasion warp ships, mothership,
  nexus, turrets, and MK2 heavy / flying variants.

## 2.3.1

- Replaced the fixed alpha floor with a smooth zero-at-rim edge fade
  (`fade_start`, `fade_curve`) across all radar and ESP layers, including a
  live 5-dot fade strip in the radar preview.
- Default perspective is now `0.00`.

## 2.3.0

- Fixed settings persistence: no more `on_enable` clobbering, atomic
  `.tmp` / `.bak` save to `%APPDATA%\Arrowhead\Helldivers2\LibertyRadar_v2.cfg`,
  non-clobbering restore of saved options.
- Added 3D Z-axis interpolation for enemies and squadmates.
- Updated icon taxonomy: green player dot, green ring squadmates, all-red
  enemies, distinct gold Super Credit / Medal / Requisition markers.
- Added live radar position / scale preview with pending slider values.
- ESP now covers the forward 180° hemisphere with near-first 3D distance
  priority.
- Sprint auto-close defaulted to OFF (opt-in).

## 2.2.0

- Added optional sprint auto-close keys (Left Shift / Right Shift / Left Alt)
  so the ESP exits in sync with the game closing the tactical map.

## 2.1.2

- Added dual-signal stim-cancel guard (stim key press + `HD2Data` stim count
  decrement) to stop V+Tab false toggles.
- Added combat auto-sync: `player_fired`, precise aim, ESC, death and hellpod
  drop close the ESP in Toggle mode.
- Added Hold and Double-Tap modes, selectable map keys, and `MAP_KEY`
  diagnostics.

## 2.1.1

- Radar no longer persists on the Super Destroyer: strict `HD2Data` mission
  gate plus `leave_mission()` `clear()` + `destroy()` on every canvas.
- Nearby pickups are pruned every 0.1 s; canvas toggling is immediate.

## 2.1.0

- Static targets moved to world 3D coordinates with a time-sliced per-frame
  scanner (`static_batch`), removing non-enemy stutter.
- Added the full-screen 3D perspective ESP on map open, Chinese icon legend,
  and 30+ options in the MDL3 / Mod Options Menu pages.

## 2.0.1

- Fixed statics vanishing: `IdString64.from_hex()` is now created fresh per
  call instead of being cached across frames.
- Removed the radar wireframe backdrop (kept the 0° north arrow and center
  pip); expanded the structure / bug-hole catalog.

## 2.0.0

- Initial port from the 1.1.2 Shared Loader + FFI code to MDL3.6, HD2 Data
  Hub 0.7.5 and `MDL3.gui`. Enemies worked; statics were missing due to the
  cached `IdString64` bug.

## 1.1.1 (2026-10-14)

- Player marker back to a big green disc; purged SE vehicles / devices
  (eagles, pelicans, mechs, sentries, hellbomb, pods); bot base defenses drawn
  as rings; cyborg mega-walkers classified as heavy.

## 1.1.0 (2026-10-12)

First public release (Bingus Shared Loader).

- Circular bottom-center radar: player-centered, view-rotated, 60 fps
  rendering with 10 Hz sampling + per-frame interpolation.
- Enemy contacts: heavy units as large red dots, small units as yellow
  dots (hash-classified).
- Destructible structures (bug holes, nests, shrieker towers, bot
  factories, Illuminate structures, warp ships) as red hollow rings;
  health-tracked structures clear the moment they die.
- Samples (green triangle), ammo boxes (blue triangle), grenade boxes
  (blue circle), stim packs (blue cross).
- Co-op support: renders correctly as host and as client (replicated
  health table fallback for the client's mirror roster).
- Mod Options Menu integration: 10 live settings, persisted to
  `LibertyRadar.cfg`.
- Performance: ~40–60 µs per frame; static layers refresh at 500 ms,
  frame-scoped color cache.
- Read-only memory access with a game build-stamp assertion.
