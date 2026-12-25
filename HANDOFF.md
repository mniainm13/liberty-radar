# Liberty Radar (MDL3.6) — Engineering Handoff

## 1. Project Identity & Current Status

- **Mod Name**: Liberty Radar
- **Current Version**: `2.4.0`
- **Target Runtime**: Helldivers 2 (Dec 2026+ build) with **MDL3 (`3.6.0-dev.1`)** and **HD2 Data Hub (`0.7.5`)**
- **Addon Path**: `mods/libertyradar/radar`
- **Mod Manager GUID**: `efc9df26-c68d-4518-b63c-d811f632b42a` (kept constant across all updates for in-place upgrades in HD2MM / Arsenal)
- **Public Repository**: `https://github.com/mniainm13/liberty-radar`
- **Current Release**: `releases/Liberty-Radar-2.4.0-MDL3.zip`
- **Architecture**: Pure PUC Lua 5.1, zero memory offsets, zero FFI, strictly client-side read-only (no memory writes, no RPCs).
- **Status**: Feature-complete v2.4.0 (adds 0.45s anti-flicker enemy cache + native `kill=false` supplement for Impaler/MK2 variants, real-time dynamic FOV solver via `HD2Data.aim().screen` pinhole inversion, and expanded Illuminate warp ship / structure / MK2 enemy hash tables; offline Lua 5.1 syntax, upvalue, local-count, and patch round-trip verified).

## 2. Repository Layout

```text
hd2-liberty-radar/
├── README.md                          # Player-facing overview, installation & build
├── CHANGELOG.md                       # Release history
├── HANDOFF.md                         # This engineering handoff document
├── LICENSE                            # MIT
├── src/
│   └── liberty_radar.lua              # Single-file MDL3.6 addon source (PUC Lua 5.1)
├── tools/
│   ├── archive.py                     # Stingray .patch_0 binary serializer (Murmur64A + header)
│   ├── build_addon.py                 # Packages the entry + manifest.json into an installable ZIP
│   ├── check_syntax.py                # Optional luaparser syntax check (requires pip package)
│   ├── verify_lua51.py                # Zero-dependency Lua 5.1 lexer/block/vararg/ZIP verifier
│   └── check_upvalues.py              # Zero-dependency Lua 5.1 200-local & 60-upvalue limit auditor
└── releases/
    ├── Liberty-Radar-1.1.0.zip        # Legacy Bingus Shared Loader build
    ├── Liberty-Radar-1.1.1.zip        # Legacy Bingus Shared Loader build
    └── Liberty-Radar-2.4.0-MDL3.zip   # Ready-to-install MDL3 build (current)
```

## 3. Runtime Architecture

1. **Data Sources (Dual-Layer)**:
   - **Enemies, Turrets, Squad, Player Pose, Events**: `_G.HD2Data` (HD2 Data Hub 0.7.5).
     - `D.entities(filter)` uses `ALL_ENTITY_KINDS = {'enemy','enemy_turret','vehicle','sentry','emplacement','drone'}` deliberately to avoid starving co-installed mods (e.g. Integrated HUD) that share HD2Data's single-slot entity filter.
     - Note: HD2Data returns **uppercase** 16-char hex entity type hashes; always `:lower()` before table lookups.
     - Native Stingray fallback (`World.units_by_resource`) remains available if HD2Data misses enemies.
   - **Static World Targets (Structures / Bug Holes / Samples / Supplies / Treasures)**:
     - Scanned via Stingray `World.units_by_resource(main_world, IdString64.from_hex(hex))`.
     - **Time-Sliced Round-Robin Scanner (`step_static_slice`)**: processes `cfg.static_batch` (default `4`) hashes per frame across 67 jobs in `STATIC_JOBS`, storing **world 3D absolute coordinates** `{ u, x, y, z, ... }` and subtracting live `HD2Data.player().position` every frame. Eliminates both 2 Hz visual snapping and single-frame CPU spikes.
     - Fast `Unit.alive` pruning every `0.1s` for pickups within `15m` of the player so collected samples/supplies vanish immediately.
     - Destruction filtering via mesh visibility (`dead_mesh`), animation state (`dead_state`), and `HD2Data` `bughole_destroyed` / `entity_died` events.
2. **Rendering (`MDL3.gui`, api >= 1)**:
   - Coordinate space: top-left origin, Y-down, `units = 'reference'` (1080p vertical reference), `{r, g, b, a}` 0–255.
   - Three retained canvases:
     - `render.bg` (`layer = 42`): center green player dot (no directional arrow; frameless, no disc wireframe).
     - `render.dots` (`layer = 44`): 0° North arrow, structures (red ring), samples (`▼` green/orange/purple), supplies (`▲` ammo / `●` grenade / `✚` stim), treasures (`■` SC / `●` medal / `◆` req), squad (green hollow ring), and 60fps-interpolated enemies (all red: small dot / large dot / ring). Also renders `draw_radar_preview()` when `preview_radar` is enabled (including live unapplied `menu_state.pending` slider drags).
     - `render.esp` (`layer = 46`): full-screen 3D perspective ESP overlay projected from `World.debug_camera_pose` 4×4 basis (`Matrix4x4.{forward,right,up,translation}`) + auto-detected `vertical_fov`, with full XYZ (including Z-axis) interpolation and strict 180-deg forward hemisphere (`depth > 0.6`) near-first 3D distance priority (drawn back-to-front so closer icons layer on top).
3. **Mission Lifecycle & Ship-Return Cleanup**:
   - `in_active_mission()` strictly gates on `HD2Data.ready() == true`, `HD2Data.mission().in_mission == true`, and live `Application.main_world()`. Never falls back to `DIVER_HASH` when `HD2Data` is present (divers exist on the Super Destroyer ship).
   - `leave_mission()` and `epoch`/`mission_world` transitions explicitly call `clear()` + `destroy()` on all three canvases (not merely `show(false)`), because MDL3 recreates retained canvases on scene change and resets visibility.
4. **Map-Toggle 3D ESP & Input Anti-Desync**:
   - Empirically confirmed via v2.1.2 live logs (`MAP_KEY` diagnostics): **HD2Data 0.7.5 does NOT expose the tactical map open flag**, and `weapon.slot`, `weapon.category`, `aim.frozen`, and `Window.show_cursor()` do not change when the in-game map opens.
   - Therefore `update_map_key()` uses multi-layer guards in Toggle mode:
     1. **Dual-signal Stim-Cancel Guard (`V` + `Tab`)**: arms `stim_guard_until` (`cfg.stim_guard_ms`, default `1200ms`) on **both** configurable stim key press (`V / 4 / C / G / X`) **and** real `HD2Data.player().stims` decrement (supports mouse side buttons). Suppresses opening ESP during the window; closing an already-open map still works.
     2. **Sprint Auto-Close (`cfg.sprint_key`, default `4 = disabled`)**: optional setting (`Left Shift / Right Shift / Left Alt / Disabled`) that closes ESP when pressing/holding sprint.
     3. **Combat Auto-Sync (`cfg.map_auto_sync`)**: auto-closes ESP on `HD2Data` `player_fired` (local player) or `D.aim().aiming == true` (> `0.25s` grace), plus `ESC`, player death (`alive == false`), and hellpod drop (`z >= 150`).
     4. **Zero-Conflict Modes**: `map_key_mode` also supports Hold and Double-Tap (`0.45s`), and `map_key` supports `Tab / M / CapsLock / F3 / F4`.

## 4. Critical Engine Pitfalls (Do NOT Regress)

1. **PUC Lua 5.1 VM Limits**:
   - No LuaJIT `ffi`, no `bit`, no `//`, no `goto`, no `...` inside nested non-vararg functions.
   - Hard limits: **200 locals per scope**, **60 upvalues per function**. Always run `tools/verify_lua51.py` and `tools/check_upvalues.py` after any edit.
   - Current budget (v2.3.1): ~122/200 top locals, ~87/200 max function locals, ~41/60 worst-case upvalues.
2. **`IdString64.from_hex(hex)` Is Frame-Temporary Userdata**:
   - NEVER cache `IdString64.from_hex(...)` across frames. Caching corrupts `World.units_by_resource` lookups after frame 1 and silently drops all structures, samples, supplies, and treasures. Always construct fresh per call and iterate the returned table with `pairs(list)`.
3. **NEVER Call `Unit.camera` / `Unit.has_camera` / `Unit.num_cameras`**:
   - Hard engine crash on hellpod/transition units. Always use `World.debug_camera_pose(main_world)` + `Matrix4x4` (with `HD2Data.aim()` fallback).
4. **Canvas Cleanup on Scene Transition**:
   - MDL3 recreates retained `MDL3.gui` canvases when transitioning between mission and Super Destroyer ship, resetting visibility flags. Leaving a mission MUST call `clear()` + `destroy()` (`leave_mission()`), never just `show(false)`.
5. **Unit Node Index Fallback**:
   - Use `Unit.num_scene_graph_items(u)`: node `0` when `n == 1`, else `1` (with `0` fallback).
6. **Shared `HD2Data.entities` Filter Slot**:
   - Always pass all 6 entity kinds (`ALL_ENTITY_KINDS`) when calling `D.entities(...)` so co-installed mods using HD2Data are not starved.

7. **Settings Persistence Discipline (Learned from v2.2.0 Bug)**:
   - NEVER call `cfg_save(true)` inside `on_enable()` before `cfg_load()` runs (which overwrites saved files with `DEFAULT_CFG`).
   - Store primary config in `%APPDATA%\Arrowhead\Helldivers2\LibertyRadar_v2.cfg` (guaranteed user-writable by HD2; atomic `.tmp` + `.bak` write; legacy read fallback from `%ProgramData%\MDL\Helldivers2\`).
   - NEVER blindly call `ModOptionsMenu.set(id, cfg[k])` for unsaved defaults—only push explicitly saved keys (`cfg_saved_keys[k]`), otherwise read `ModOptionsMenu.get(id)`.
   - Never persist `preview_radar = true` across restarts.

## 5. Build, Verify & Release Commands

Run from the project root (`hd2-liberty-radar/`):

```powershell
# 1. Build installable MDL3 addon ZIP (keep GUID constant for upgrades)
python tools/build_addon.py `
  --name mods/libertyradar/radar `
  --entry src/liberty_radar.lua `
  --guid efc9df26-c68d-4518-b63c-d811f632b42a `
  --display-name "Liberty Radar 2.4.0 (MDL3)" `
  --description "Requires MDL3 3.6.0-dev.1+ and HD2 Data Hub 0.7.5. Enable MDL3, HD2 Data Hub and Liberty Radar, then deploy." `
  --output releases/Liberty-Radar-2.4.0-MDL3.zip

# 2. Run zero-dependency Lua 5.1 syntax, hash, and ZIP round-trip verification
python tools/verify_lua51.py src/liberty_radar.lua releases/Liberty-Radar-2.4.0-MDL3.zip

# 3. Audit Lua 5.1 200-local and 60-upvalue limits
python tools/check_upvalues.py src/liberty_radar.lua
```

Both verification scripts default to `src/liberty_radar.lua` when no path is given.

## 6. Runtime Logs & Config Persistence

- **Log Path**: `%ProgramData%\MDL3\Logs\LibertyRadar.log` (fallback `%LOCALAPPDATA%\CowboyBingus\Helldivers2\Logs\LibertyRadar.log`)
- **Config Path**: `%APPDATA%\Arrowhead\Helldivers2\LibertyRadar_v2.cfg` (atomic `.tmp` + `.bak`; auto-migrates read from `%ProgramData%\MDL\Helldivers2\LibertyRadar_v2.cfg`; logs `CFG loaded=...` / `CFG save FAILED`)
- **Key Log Lines to Check When Debugging**:
  - `ENABLED v<ver> (HD2Data ready=...)`
  - `MISSION_STARTED epoch=<n>` / `MISSION_ENTER epoch=<n>` / `MISSION_LEAVE (<reason>) -> canvases destroyed`
  - `STATIC(sliced) batch=<n> ubr_ok=67 structs=<n> samples=<n> supplies=<n> treasures=<n> hostiles=<n>`
  - `MAP_KEY <event> open=<bool> stims=<n> wslot=<str> wcat=<n> aim=<bool> frz=<bool> cur=<bool> guard=<sec>(<src>)` (capped at 25 lines/mission)
  - `FRAME ERROR streak=<n>: <err>` (triggers exponential backoff and canvas teardown at streak >= 3)

## 7. Version History & Verified Milestones

- **v2.0.0**: Initial port from v1.1.2 (Shared Loader + FFI) to MDL3.6 + HD2 Data Hub 0.7.5 + `MDL3.gui`. Enemies worked; statics missing due to cached `IdString64`.
- **v2.0.1**: Fixed `IdString64` per-call creation, removed radar wireframe backdrop (kept 0° North arrow + center pip), expanded structure/bug-hole hash catalog (`ubr_ok=67`). Verified in-game.
- **v2.1.0**: Eliminated non-enemy stutter via world 3D coords + time-sliced static scanner (`static_batch=4`), added full-screen 3D perspective ESP on map open, Chinese icon legend, and 30+ `ModOptionsMenu` controls. Verified in-game.
- **v2.1.1**: Fixed radar persisting on return to Super Destroyer via strict `HD2Data` gate + `leave_mission()` `clear()+destroy()`, fast `0.1s` nearby pickup pruning, and zero-delay canvas toggle.
- **v2.1.2**: Added dual-signal stim-cancel guard (`V` key + `HD2Data.player().stims` decrement), combat auto-sync (`player_fired` + `aim.aiming`), double-tap/hold/independent map keys, and `MAP_KEY` diagnostics. Verified in-game (`suppressed_stim` and `MISSION_LEAVE` confirmed in logs).
- **v2.2.0**: Added sprint auto-close (`Left Shift` / `Right Shift` / `Left Alt` / disabled) so sprinting immediately exits ESP in sync with Helldivers 2 closing the tactical map.
- **v2.3.0**: Fixed settings persistence (`on_enable` clobber bug, `%APPDATA%\Arrowhead\Helldivers2` atomic `.tmp`/`.bak` save, non-clobbering `ModOptionsMenu` restore), added 3D Z-axis interpolation for enemies and squadmates, updated icon taxonomy (green dot player without arrow, green ring squad, all-red enemies, distinct gold `■`/`●`/`◆` currencies), defaulted sprint-auto-close to OFF, added live radar position preview (`preview_radar` with `menu_state.pending` live slider audition), and upgraded ESP to 180-deg forward hemisphere near-first 3D distance priority.
- **v2.3.1**: Replaced fixed `80..255` alpha floor with smooth zero-at-rim edge fade curve (`alpha_of`: full brightness inside `fade_start`, power ease-out `(1 - t) ^ fade_curve` to `0` at radar/ESP boundary, applied across all layers including squadmates and interpolated enemy distances, with live 5-dot radial fade strip in `draw_radar_preview`); changed default `persp` to `0.00`.
- **v2.4.0**: Fixed ESP enemy flickering (0.45s `state.enemy_track` poll-miss grace with instant death eviction, `MOBILE_BOSS_TURRETS` promotion, and native `SUPPLEMENT_ENEMY_UNITS` for `kill=false` Impaler & MK2 variants); expanded Illuminate landed/invasion warp ships, mothership, nexus, turrets, and MK2 heavy/flying catalogs; added real-time dynamic FOV solver (`solve_live_fov` via depth-verified pinhole inversion of `HD2Data.aim().screen`, handling sprint/FRV/ADS FOV changes without memory offsets).

## 8. Potential Future Enhancements

- If a future **HD2 Data Hub (>= 0.8+)** exposes a native `map_open` / HUD view state field, wire it directly into `update_map_key()` as the authoritative source of truth and retire key-edge tracking.
- Keep `STATIC_JOBS`, `HEAVY_SET`, and `NATIVE_ENEMY_UNITS` updated when future Helldivers 2 content patches add new enemy factions, spawner types, or collectible resource hashes.
- Optional: add configurable dive (`Alt`) or stratagem (`Ctrl`) auto-close if players report additional keybinds closing the tactical map in-game.
