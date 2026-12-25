# Liberty Radar

A player-centered, north-up radar **and** a map-open 3D ESP overlay for Helldivers 2 —
you are the center, 0° north is up, and hostile contacts, structures, samples and
supplies are marked without touching game memory.

> **Version 2.x is a ground-up rewrite for the MDL3 runtime + HD2 Data Hub.**
> It is pure PUC Lua 5.1 with zero memory offsets and zero FFI. The legacy
> Bingus Shared Loader 1.x builds are still available under
> [`releases/`](releases/) and on the Releases page.

## Requirements

| Component | Version |
| --- | --- |
| Helldivers 2 | December 2026 build |
| MDL3 runtime | 3.6.0-dev.1 or newer |
| HD2 Data Hub | 0.7.5 |

The addon keeps the original mod GUID (`efc9df26-c68d-4518-b63c-d811f632b42a`),
so it upgrades in place in HD2MM / Arsenal.

## Features

| Contact | Radar / ESP marker |
| --- | --- |
| You | Solid green dot |
| Squadmate | Green hollow ring |
| Heavy enemy (Charger, Bile Titan, Hulk, Factory Strider, …) | Large red dot |
| Small enemy | Small red dot |
| Flying warp ship | Red ring |
| Structures (bug holes, nests, factories, shrieker towers, landed warp ships, turrets, …) | Red hollow ring |
| Samples | ▼ triangle: green = common, orange = rare, purple = super |
| Supplies | Blue: ▲ ammo, ● grenade, ✚ stim |
| Treasures (opt-in) | Gold: ■ Super Credits, ● Medals, ◆ Requisition |
| North | Blue/white arrow at 0° |

- **North-up circular radar** — bottom-center by default, 100 m range, Y-axis
  flattened for readability (`tilt`), optional distance perspective. Adjust
  position, scale, tilt, perspective and icon sizes live; range is 30–300 m.
- **Smooth edge fade** — contacts stay at full brightness inside `fade_start`
  and ease smoothly to zero alpha at the rim.
- **Map-open 3D ESP** — by default pressing the map key (Tab) hides the radar
  and draws perspective-projected enemy / structure / sample / supply / squad
  markers at their real 3D positions, limited to the forward 180° hemisphere
  with near-first distance priority. Modes: map-open only, always on, or off.
- **Real-time dynamic FOV** — enemy and squad positions are interpolated on all
  three axes, and the FOV is solved live from `HD2Data.aim().screen`
  (handles sprint, FRV and ADS FOV changes without memory offsets).
- **Anti-flicker enemy tracking** — 0.45 s poll-miss grace with instant death
  eviction, mobile boss-turret promotion, and a native `kill=false` supplement
  for Impaler / MK2 variants that HD2 Data Hub 0.7.5 skips.
- **Time-sliced static scan** — structures, samples, supplies and treasures are
  scanned in small per-frame batches (`static_batch`), stored in world
  coordinates and re-projected every frame; nearby pickups are pruned quickly.
- **Many settings, saved** — everything from the icon legend to keybinds,
  sprint/stim guards, ESP range/FOV and per-icon sizes is exposed in the MDL3
  options page (Chinese labels) and through Mod Options Menu. Settings persist
  to `%APPDATA%\Arrowhead\Helldivers2\LibertyRadar_v2.cfg` with atomic
  `.tmp`/`.bak` writes.
- **Read-only and fail-safe** — pure Lua, no memory writes, no FFI, no RPCs;
  frame errors back off and tear down the canvases, and canvases are fully
  destroyed when leaving a mission.

## Installation

1. Install **MDL3 3.6.0-dev.1 or newer** together with **HD2 Data Hub 0.7.5**,
   following MDL3's own install instructions. Enable both.
2. Download `Liberty-Radar-2.4.0-MDL3.zip` from
   [Releases](https://github.com/mniainm13/liberty-radar/releases) (it is also
   kept in [`releases/`](releases/)) and import it into HD2MM / Arsenal.
3. Enable **MDL3**, **HD2 Data Hub** and **Liberty Radar**, then deploy (MDL3
   should stay the highest-priority / last-deployed startup script).
4. Upgrading from 1.x? Replace the old addon with this ZIP (same GUID). You no
   longer enable Bingus Shared Loader for Liberty Radar; MDL3 is the runtime.

Config path: `%APPDATA%\Arrowhead\Helldivers2\LibertyRadar_v2.cfg`
(legacy read fallback: `%ProgramData%\MDL\Helldivers2\LibertyRadar_v2.cfg`).
Log path: `%ProgramData%\MDL3\Logs\LibertyRadar.log` (fallback
`%LOCALAPPDATA%\CowboyBingus\Helldivers2\Logs\LibertyRadar.log`).

## Building from source

Run from the repository root; requires Python 3.8+ with no third-party packages:

```powershell
python tools/build_addon.py `
  --name mods/libertyradar/radar `
  --entry src/liberty_radar.lua `
  --guid efc9df26-c68d-4518-b63c-d811f632b42a `
  --display-name "Liberty Radar 2.4.0 (MDL3)" `
  --description "Requires MDL3 3.6.0-dev.1+ and HD2 Data Hub 0.7.5. Enable MDL3, HD2 Data Hub and Liberty Radar, then deploy." `
  --output releases/Liberty-Radar-2.4.0-MDL3.zip

python tools/verify_lua51.py src/liberty_radar.lua releases/Liberty-Radar-2.4.0-MDL3.zip
python tools/check_upvalues.py src/liberty_radar.lua
```

`verify_lua51.py` is a zero-dependency Lua 5.1 lexer / block / vararg / ZIP
round-trip checker; `check_upvalues.py` audits the PUC Lua 5.1 local and
upvalue budgets. `tools/check_syntax.py` is an optional extra that needs the
`luaparser` pip package. Engineering notes and runtime pitfalls live in
[`HANDOFF.md`](HANDOFF.md); the full version history is in
[`CHANGELOG.md`](CHANGELOG.md).

## Known issues

- **ESP map detection is heuristic** — HD2 Data Hub 0.7.5 does not expose a
  tactical-map-open flag. Toggle mode therefore combines a dual-signal
  stim-cancel guard (stim key + stim-count drop), an optional sprint auto-close
  and combat auto-sync (fire / ADS / ESC / death / hellpod drop). If your
  keybinds differ, adjust the map, stim and sprint keys in the options; Hold
  and Double-Tap modes are available for zero-conflict toggling.
- **Treasures are opt-in** (`show_treasure` is off by default) and only show
  while the relevant pickup entities exist.
- The target is the **December 2026** game build with HD2 Data Hub 0.7.5.
  Older or newer game builds may change the data-hub surface; update MDL3 /
  HD2 Data Hub first when something stops rendering.
- `MDL3 3.6.0-dev.1` is a development line; runtime APIs may change between
  dev builds.

## Credits

- **MDL3** and **HD2 Data Hub** by their authors — runtime, GUI layer and
  entity/aim/mission data used by version 2.x.
- **Bingus Shared Loader** and its addon format — the runtime behind the
  legacy 1.x builds; the MDL3 package still uses the same addon container.
- The HD2 modding community's public write-ups on entity managers, the GUI
  layer and the data hub, which shaped the data path.

## License

[MIT](LICENSE)
