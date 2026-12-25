-- HD2-Addon: mods/libertyradar/radar
-- Liberty Radar v2.4.0 (MDL3.6 + HD2 Data Hub 0.7.5 + Stingray Native Read-Only)
-- Zero memory offsets / zero FFI; smooth edge fade, anti-flicker enemy cache, real-time dynamic FOV solver, full 3-faction catalogs.

local OWNER = 'mods/libertyradar/radar'
local VERSION = '2.4.0'

local math_abs = math.abs
local math_atan2 = math.atan2
local math_cos = math.cos
local math_floor = math.floor
local math_max = math.max
local math_min = math.min
local math_pi = math.pi
local math_rad = math.rad
local math_sin = math.sin
local math_sqrt = math.sqrt
local math_tan = math.tan
local table_sort = table.sort

local function finite(v)
    return type(v) == 'number' and v == v and math_abs(v) < 1e9
end

local function clamp(v, lo, hi, fallback)
    if not finite(v) then return fallback or lo end
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function call(fn, ...)
    if type(fn) ~= 'function' then return nil end
    local ok, a, b, c, d = pcall(fn, ...)
    if ok then return a, b, c, d end
    return nil
end

local function method(tbl, key)
    if tbl == nil then return nil end
    local ok, fn = pcall(function() return tbl[key] end)
    if ok and type(fn) == 'function' then return fn end
    return nil
end

local log_clock = 0
local log_file_path, cfg_path, legacy_cfg_path = nil, nil, nil
do
    local prog = os.getenv('ProgramData')
    local appdata = os.getenv('APPDATA')
    local local_app = os.getenv('LOCALAPPDATA')
    if prog and prog ~= '' then
        log_file_path = prog .. '\\MDL3\\Logs\\LibertyRadar.log'
        legacy_cfg_path = prog .. '\\MDL\\Helldivers2\\LibertyRadar_v2.cfg'
    elseif local_app and local_app ~= '' then
        log_file_path = local_app .. '\\CowboyBingus\\Helldivers2\\Logs\\LibertyRadar.log'
        legacy_cfg_path = local_app .. '\\CowboyBingus\\Helldivers2\\LibertyRadar_v2.cfg'
    end
    -- Primary config path in %APPDATA%\Arrowhead\Helldivers2 (guaranteed writable by HD2)
    if appdata and appdata ~= '' then
        cfg_path = appdata .. '\\Arrowhead\\Helldivers2\\LibertyRadar_v2.cfg'
    else
        cfg_path = legacy_cfg_path
    end
end

local function log_msg(fmt, ...)
    local ok, msg = pcall(string.format, fmt, ...)
    if not ok then msg = tostring(fmt) end
    local line = string.format('[%.2f] [LibertyRadar %s] %s\n', log_clock, VERSION, msg)
    if log_file_path then
        pcall(function()
            local f = io.open(log_file_path, 'a')
            if f then f:write(line); f:close() end
        end)
    end
end

-- High-freedom default configuration
local DEFAULT_CFG = {
    -- Radar geometry & performance
    range = 100,
    scale = 1.0,
    cx_frac = 0.50,
    cy_frac = 0.22,
    tilt = 0.65,
    persp = 0.00,
    fade_start = 0.50,      -- normalized distance [0..0.90] where edge fade-out begins
    fade_curve = 1.6,       -- power curve exponent [0.4..4.0]: 1=linear, >1=smooth ease-out to 0 at rim
    render_fps = 60,        -- 0 = unlimited, or 30..144
    interval = 100,         -- enemy scan interval (ms)
    static_batch = 4,       -- static resource hashes scanned per frame (time-sliced)
    max_dots = 48,
    show_north = true,
    menu_hide = true,
    preview_radar = false,  -- live radar layout preview (works on ship/in menu; never saved as true)
    -- Layer toggles
    show_enemies = true,
    show_structures = true,
    show_samples = true,
    show_supplies = true,
    show_squad = true,
    show_treasure = false,
    -- Per-type icon sizes (in 1080p reference units)
    size_player = 6,
    size_heavy = 6.5,
    size_small = 4.5,
    size_struct = 7.0,
    size_sample = 5.5,
    size_supply = 5.5,
    size_squad = 5.0,
    size_treasure = 6.0,
    -- Map-open & 3D Screen ESP
    esp_mode = 1,           -- 1=only when map open (hides radar), 2=always on with radar, 3=off
    map_key = 1,            -- 1='tab', 2='m', 3='capslock', 4='f3', 5='f4'
    map_key_mode = 1,       -- 1=toggle on tap, 2=hold key, 3=double-tap toggle
    stim_guard_mode = 1,    -- 1=stim key + stim count drop, 2=stim count drop only, 3=stim key only, 4=off
    stim_key = 1,           -- 1='v', 2='4', 3='c', 4='g', 5='x'
    stim_guard_ms = 1200,   -- ignore map-open tap within X ms after stim (anti V+Tab cancel false trigger)
    sprint_key = 4,         -- 1='left shift', 2='right shift', 3='left alt', 4=disabled (default off)
    map_auto_sync = true,   -- auto-close map ESP if player sprints (if enabled), fires, or enters ADS
    esp_range = 150,        -- max 3D ESP distance (m)
    esp_fov = 0,            -- 0=auto read game vertical_fov + live dynamic solver, else 45..95 deg
    esp_dynamic_fov = true, -- real-time FOV inversion from HD2Data.aim().screen (sprint/FRV/ADS)
    esp_scale = 1.15,       -- icon size multiplier in ESP mode
    esp_enemies = true,
    esp_statics = true,
    esp_squad = true,
}

local cfg = {}
for k, v in pairs(DEFAULT_CFG) do cfg[k] = v end
local cfg_saved_keys = {}
local cfg_loaded, cfg_dirty, cfg_due, cfg_save_failed = false, false, 0, false

local CFG_BOUNDS = {
    range         = { 30, 300, true },
    scale         = { 0.4, 2.5, false },
    cx_frac       = { 0.05, 0.95, false },
    cy_frac       = { 0.05, 0.95, false },
    tilt          = { 0.25, 1.00, false },
    persp         = { 0.00, 0.50, false },
    fade_start    = { 0.00, 0.90, false },
    fade_curve    = { 0.40, 4.00, false },
    render_fps    = { 0, 144, true },
    interval      = { 40, 250, true },
    static_batch  = { 1, 16, true },
    max_dots      = { 12, 96, true },
    size_player   = { 2.0, 16.0, false },
    size_heavy    = { 2.0, 16.0, false },
    size_small    = { 2.0, 14.0, false },
    size_struct   = { 3.0, 18.0, false },
    size_sample   = { 2.0, 14.0, false },
    size_supply   = { 2.0, 14.0, false },
    size_squad    = { 2.0, 14.0, false },
    size_treasure = { 2.0, 16.0, false },
    esp_mode      = { 1, 3, true },
    map_key       = { 1, 5, true },
    map_key_mode  = { 1, 3, true },
    stim_guard_mode = { 1, 4, true },
    stim_key      = { 1, 5, true },
    stim_guard_ms = { 0, 3000, true },
    sprint_key    = { 1, 4, true },
    esp_range     = { 30, 350, true },
    esp_fov       = { 0, 95, true },
    esp_scale     = { 0.5, 2.5, false },
}

local function apply_cfg_value(k, v)
    local b = CFG_BOUNDS[k]
    if b then
        local n = clamp(v, b[1], b[2], DEFAULT_CFG[k])
        if b[3] then n = math_floor(n + 0.5) end
        cfg[k] = n
    elseif type(DEFAULT_CFG[k]) == 'boolean' then
        if type(v) == 'boolean' then cfg[k] = v
        elseif type(v) == 'number' then cfg[k] = v ~= 0
        elseif v == 'true' or v == '1' then cfg[k] = true
        elseif v == 'false' or v == '0' then cfg[k] = false end
    end
end

local function read_cfg_file(path)
    if not path then return nil end
    local f = io.open(path, 'rb')
    if not f then return nil end
    local text = f:read(32769)
    f:close()
    if type(text) ~= 'string' or #text == 0 or #text > 32768 then return nil end
    return text
end

local function write_cfg_file(path, text)
    if not path then return false end
    local f = io.open(path, 'wb')
    if not f then return false end
    local ok, w = pcall(f.write, f, text)
    local cok, cd = pcall(f.close, f)
    return ok and w ~= nil and cok and cd ~= nil
end

local function cfg_load()
    if cfg_loaded then return end
    cfg_loaded = true
    for k, v in pairs(DEFAULT_CFG) do cfg[k] = v end
    cfg_saved_keys = {}
    local candidates = { cfg_path, cfg_path and (cfg_path .. '.bak') or nil, legacy_cfg_path }
    local text, used_path = nil, nil
    for i = 1, #candidates do
        local p = candidates[i]
        if p then
            text = read_cfg_file(p)
            if text then used_path = p; break end
        end
    end
    local count = 0
    if text then
        for line in text:gmatch('[^\r\n]+') do
            local k, raw = line:match('^%s*([%w_]+)%s*=%s*(.-)%s*$')
            if k and k ~= 'preview_radar' and DEFAULT_CFG[k] ~= nil then
                if raw == 'true' then apply_cfg_value(k, true); cfg_saved_keys[k] = true; count = count + 1
                elseif raw == 'false' then apply_cfg_value(k, false); cfg_saved_keys[k] = true; count = count + 1
                else
                    local num = tonumber(raw)
                    if num ~= nil then apply_cfg_value(k, num); cfg_saved_keys[k] = true; count = count + 1 end
                end
            end
        end
    end
    cfg.preview_radar = false
    log_msg('CFG loaded=%d path=%s', count, tostring(used_path or cfg_path or 'none'))
end

local function cfg_save(force)
    if not cfg_loaded or not cfg_path or not cfg_dirty then return end
    if not force and log_clock < cfg_due then return end
    local keys = {}
    for k in pairs(DEFAULT_CFG) do
        if k ~= 'preview_radar' then keys[#keys + 1] = k end
    end
    table_sort(keys)
    local lines = { '-- Liberty Radar v' .. VERSION .. ' config' }
    for i = 1, #keys do
        local k = keys[i]
        local v = cfg[k]
        lines[#lines + 1] = k .. '=' .. (type(v) == 'boolean' and (v and 'true' or 'false') or string.format('%.10g', v))
    end
    local text = table.concat(lines, '\n') .. '\n'
    local ok, saved = pcall(function()
        local old = read_cfg_file(cfg_path)
        if type(os.rename) == 'function' and type(os.remove) == 'function' then
            local tmp = cfg_path .. '.tmp'
            local bak = cfg_path .. '.bak'
            if not write_cfg_file(tmp, text) then return false end
            if old then
                os.remove(bak)
                if not os.rename(cfg_path, bak) then os.remove(tmp); return false end
            end
            if os.rename(tmp, cfg_path) then return true end
            if old then os.rename(bak, cfg_path) end
            return false
        end
        return write_cfg_file(cfg_path, text)
    end)
    if ok and saved then
        cfg_dirty = false
        if cfg_save_failed then log_msg('CFG save recovered path=%s', cfg_path) end
        cfg_save_failed = false
    else
        if not cfg_save_failed then log_msg('CFG save FAILED path=%s', tostring(cfg_path)) end
        cfg_save_failed = true
        cfg_due = log_clock + 5.0
    end
end

-- Heavy enemy hashes (Liberty Radar 1.1.2 + Treasure Radar 0.7.3 Tier 3)
local HEAVY_SET = {}
for _, h in ipairs({
    '0ab7b92b131c228c', '137988cea16458f7', '16023e554fee830e', '17c5d12d8d5dee2c',
    '1897bdd32105d2dc', '1a7fcdff98c664b0', '1c6981ca2fb69508', '1e66ee1f6f7fd00e',
    '30f2dee2333f227a', '31bae74d2f064d8d', '32cdeada234fb8df', '36390775d61159eb',
    '390e6b3d2f26bd70', '3aafba89b53b0f63', '3aff5fd7d5450b99', '3e0537d606438fea',
    '48c91e42b9f16512', '49674794a165eda8', '4e342031a9d5c4f9', '51c6132ec1d10e7e',
    '53d8919d7b8abd67', '5b596a4d21bc91a3', '5d142c3a73ebc634', '63df3d07b7424588',
    '6a7a54d5fb3a6d17', '6b202392f4ab605e', '6dab2eadf5d8b692', '7acb4bd753b71de0',
    '8372619b2702d743', '843d18d4b5512b63', '8a4de24951a1726d', '8fb47dd28b398cf7',
    '8fc2784308e9ba99', '965eae5a51acdd4a', '960b48a421a3faaa', '96ba14c9ebb49ce1',
    '972baac825d4d165', '9ab036439f74c115', '9e2e17f2ccccafdd', 'a05bd1ec67b3ac4c',
    'b0c9faf4af8903f9', 'b846cdcf41967725', 'b8580cac32214fc0', 'b940c889d77f8219',
    'b971b1141e1cbfac', 'bb37f12d0f46690f', 'c2b9eb21b06f8378', 'c6449ffd9ea3779c',
    'c8378469e1936877', 'c89ed7ac3e425b25', 'c9af550acbec004c', 'd37e8d120d2836e3',
    'dcf8e74212fbee3b', 'e44ec9f9b3fe1d2a', 'ef04cb84d097a497', 'ef570293245a17c2',
    'f196069e7e14c497', 'f22d027b37bef107', 'f2b4a99d1b0e40c8', '9076eeed17fcee35',
    '9926876b2375a1bb', 'db90077e76faa025', '672f7da17f3ba34a', '846bc06c6b213a06',
    'b16493b009eec762', '00bcf8247a544cdc', 'bc242702fb46b7e7', 'd465d9c7f77a07cb',
    '453fe22c634eb30f', '67dc32dca4f02d33',
    -- MK2 / Dec 2026 heavy & boss variants (HD2Data + MW Kill Feedback)
    'd63fcbff0851b7af', 'bc242702fb46bd78', '137988cea16458e2', 'fd5247653c897724',
    'f22d027b37beebaa', '98152772a72f7838', 'db90077e76fa48ac', '282eb766c1ffa600',
    '19e18b46ec55d988',
}) do HEAVY_SET[h] = true end

local RING_SET = {
    ['74e2285c01da4f71'] = true, ['f735a51a991e4bda'] = true, ['74e2285c01da58ac'] = true,
}

-- HD2Data tags these mobile boss units as 'enemy_turret'; treat them as heavy enemies
local MOBILE_BOSS_TURRETS = {
    ['ef570293245a17c2'] = true, -- War Strider
    ['bc242702fb46b7e7'] = true, -- Vox Engine
    ['5d142c3a73ebc634'] = true, -- Barrager Tank
}

-- Fast native supplement for kill=false / newer variant enemies skipped by HD2Data.entities()
local SUPPLEMENT_ENEMY_UNITS = {
    'dcf8e74212fbee3b', -- Impaler (kill=false in HD2Data 0.7.5)
    'ef570293245a17c2', -- War Strider
    'bc242702fb46b7e7', -- Vox Engine
    'bc242702fb46bd78', -- Vox Engine MK2
    '74e2285c01da58ac', -- Warp Ship MK2
    'f22d027b37beebaa', -- Leviathan MK2
    '19e18b46ec55d988', -- Stingray MK2
    'fd5247653c897724', -- Charger Behemoth variant
}

-- Native fallback enemy unit hashes
local NATIVE_ENEMY_UNITS = {
    '1a7fcdff98c664b0', '3aff5fd7d5450b99', '6b202392f4ab605e', '0ab7b92b131c228c',
    'dcf8e74212fbee3b', '9e2e17f2ccccafdd', 'ef04cb84d097a497', '960b48a421a3faaa',
    'd465d9c7f77a07cb', '846bc06c6b213a06', 'b16493b009eec762', '00bcf8247a544cdc',
    'd37e8d120d2836e3', 'ef570293245a17c2', 'bc242702fb46b7e7', '965eae5a51acdd4a',
    '453fe22c634eb30f', 'f22d027b37bef107', '67dc32dca4f02d33', '36aa99cce5e60146',
    'ccae5264acd591b7', 'cc7022fdd172089b', 'a381a11c07d3eb94', 'd522fd4748d443a5',
    'f79cd8bb654397df', 'a1f37bf2a40fbde4', 'f540ca9d9d4a422e', 'a35207c6f2150806',
    '662a7907531b45e5', 'ae63e525853d7044', 'c626d2bb495a202d', 'db7139323c40ae6f',
    '3d9c95bd03c0c7cf', 'a6a68d8af177f3a1', '54e107dacf6929cb', 'f8131632aa867107',
    '282eb766c1ffa6a1', 'db90077e76faa025', '9926876b2375a1bb', 'da40bb347c7447f2',
    '604a794ec45bb820', 'e8f19a0aa958e46d', '905809a4c28d8a45', 'cc188f0c80505c6c',
    '20b9c7734daead65', 'ac60e78435098c9d', '19e18b46ec55d94a', '74e2285c01da4f71',
    'f735a51a991e4bda', '09872e66d1276e1f', 'be39e313a1e46bb9', '10081acef6163ef6',
    '1baeef36a88ae579', 'a478d36a62a861f4', 'd7e2c78b1ef4a8e1', 'c28b3482e73d1ea9',
    'aab438596f5e8fd9', 'c14e0e887e7d2106', '5b968cd78f8bc7a0', 'db964631be1cf501',
    '72a83e49ced6db3d', '64090088502435dd', '8ab62629db3d6ac8', 'b2b3056bdf28e57b',
    '9821303bd499cd62', '9f57782f00e6ed20', '64ba5f030b114ec1', 'a71aafd82c6ebc92',
    '746a7f3beda32699', '1338b552afe68f0a', '9f44121c554dae89', '67381f685e9b69a8',
    '78e1497571012c47', '0adc9f9173ad8e1d', '44458a2c52b002fb', '34dfd23365472e9e',
    'd63fcbff0851b7af', '08e6ffc2474287bd', 'f0b26fa925812d00', 'fd5247653c897724',
    '282eb766c1ffa600', '137988cea16458e2', 'f22d027b37beebaa', '19e18b46ec55d988',
    '74e2285c01da58ac', 'db90077e76fa48ac', 'bc242702fb46bd78', '98152772a72f7838',
    '9076eeed17fcee35', 'fb9937035d652c43',
}

local DEATH_STATES = {
    ['846bc06c6b213a06'] = { [12] = true }, ['b2b3056bdf28e57b'] = { [60] = true },
    ['a71aafd82c6ebc92'] = { [60] = true }, ['09872e66d1276e1f'] = { [26] = true },
    ['a1f37bf2a40fbde4'] = { [26] = true }, ['d522fd4748d443a5'] = { [24] = true },
    ['c14e0e887e7d2106'] = { [18] = true }, ['8ab62629db3d6ac8'] = { [18] = true },
    ['78e1497571012c47'] = { [31] = true }, ['0adc9f9173ad8e1d'] = { [31] = true },
    ['44458a2c52b002fb'] = { [31] = true }, ['da40bb347c7447f2'] = { [300000] = true },
    ['e8f19a0aa958e46d'] = { [200009] = true },
    ['604a794ec45bb820'] = { [200005] = true, [300002] = true },
}

-- Unified time-sliced static scan jobs (cat: 'struct' | 'sample' | 'supply' | 'treasure')
local STATIC_JOBS = {
    -- Structures & spawners with verified destruction checks
    { cat = 'struct', hash = 'a57ae2a703c02899', dead_mesh = 1, dead_state = 3 },
    { cat = 'struct', hash = 'a2a86454f67fbc47', dead_mesh = 1 },
    { cat = 'struct', hash = 'f5f3207ca1b3a5d6', dead_mesh = 4 },
    { cat = 'struct', hash = '2e454bd4d24eb04a', dead_mesh = 4 },
    { cat = 'struct', hash = 'a83587cbff25c79e', dead_mesh = 4 },
    { cat = 'struct', hash = 'd6a27adb179ad4ff', dead_mesh = 4 },
    { cat = 'struct', hash = '3b3327050e8c2c23', dead_mesh = 4 },
    -- Additional structures & bug holes (Liberty Radar + DataHub 0.7.5)
    { cat = 'struct', hash = '095686275a113614' }, { cat = 'struct', hash = 'aa28caf964d05500' },
    { cat = 'struct', hash = 'e02e6bd34b606a85' }, { cat = 'struct', hash = '06d3c4720e642fc1' },
    { cat = 'struct', hash = '480445a33039ce5e' }, { cat = 'struct', hash = 'dc901b71a3a73b9a' },
    { cat = 'struct', hash = '8901f188db366b4b' }, { cat = 'struct', hash = '9b58c95349d051f9' },
    { cat = 'struct', hash = '8c31b749759cbd61' }, { cat = 'struct', hash = '36cc8ead2bb18d78' },
    { cat = 'struct', hash = 'bc2af8548c6d5e06' }, { cat = 'struct', hash = 'f78bf0ff5c62140d' },
    { cat = 'struct', hash = '97dd3178e9f0ab70' }, { cat = 'struct', hash = '4776a1cf3f19a13b' },
    { cat = 'struct', hash = '3a2cef12ed32a088' }, { cat = 'struct', hash = '0df874e208040d2f' },
    { cat = 'struct', hash = '7e4c6b45bcc45c3f' }, { cat = 'struct', hash = 'b6a181adcf547aeb' },
    { cat = 'struct', hash = 'd666aa61d804d311' }, { cat = 'struct', hash = 'e8e7d998fcbd32f8' },
    { cat = 'struct', hash = '0d382ae7ffea9d45' }, { cat = 'struct', hash = '0883366204e1ccc5' },
    { cat = 'struct', hash = '1448d494665d01a0' }, { cat = 'struct', hash = '1449eb0752e0476e' },
    { cat = 'struct', hash = '22cc0ed4ceb9cb68' }, { cat = 'struct', hash = 'a1a7b76b29088843' },
    { cat = 'struct', hash = '4fb8eb356ac8553e' }, { cat = 'struct', hash = '5158e582fbeb26bd' },
    { cat = 'struct', hash = 'f0b98fb953b13960' }, { cat = 'struct', hash = '4232ee48e2cfd24e' },
    { cat = 'struct', hash = 'a8ae6952b375ef6c' }, { cat = 'struct', hash = 'd84ffc32a6e640a8' },
    { cat = 'struct', hash = '84ea7cfc98b30ff8' }, { cat = 'struct', hash = '6e499c5c95b019fc' },
    { cat = 'struct', hash = '61d99052540f61a3' },
    -- Illuminate landed/invasion warp ships, portals, mothership, nexus & extra turrets (MW + DataHub)
    { cat = 'struct', hash = 'b3c9cdb79dc17937' }, { cat = 'struct', hash = '2ad2e055dad21f6e' },
    { cat = 'struct', hash = 'baf9dbd86b22270a' }, { cat = 'struct', hash = 'bb2984b9b83ebfd1' },
    { cat = 'struct', hash = '68053eae33ffa084' }, { cat = 'struct', hash = '15031543894c3f3c' },
    { cat = 'struct', hash = '298c464f7f4261e3' }, { cat = 'struct', hash = '485c04e03ccc969e' },
    { cat = 'struct', hash = '2c1a7790c435fd67' }, { cat = 'struct', hash = 'a98f8b559c7993d8' },
    { cat = 'struct', hash = '2cf3488c4845f8bd' }, { cat = 'struct', hash = 'abdb2e2a0479d8ca' },
    { cat = 'struct', hash = 'aeaef7a1851e6c9d' }, { cat = 'struct', hash = 'cd28a27a79be53d5' },
    { cat = 'struct', hash = 'ff5cc825b9571052' },
    -- Samples (13 common / 4 rare / 2 super)
    { cat = 'sample', hash = '307e09e7698881ba', tier = 1 }, { cat = 'sample', hash = '294eda665270ac42', tier = 1 },
    { cat = 'sample', hash = 'cf1ad44dedd1f257', tier = 1 }, { cat = 'sample', hash = '5016ee397fdcfb6c', tier = 1 },
    { cat = 'sample', hash = '64b49b9d8a445266', tier = 1 }, { cat = 'sample', hash = '700e9500e95541bf', tier = 1 },
    { cat = 'sample', hash = '86f3cb87d97942b4', tier = 1 }, { cat = 'sample', hash = '4efcb7e844be9e93', tier = 1 },
    { cat = 'sample', hash = 'a2414ed6e129c19f', tier = 1 }, { cat = 'sample', hash = 'b39fcf5c73d5c383', tier = 1 },
    { cat = 'sample', hash = 'beb2a0f09e36bf72', tier = 1 }, { cat = 'sample', hash = 'd463836441cd0ba7', tier = 1 },
    { cat = 'sample', hash = 'e4eeb96023df6a99', tier = 1 },
    { cat = 'sample', hash = '8208ea6cb095be54', tier = 2 }, { cat = 'sample', hash = 'ad972a2e815a49aa', tier = 2 },
    { cat = 'sample', hash = 'bd30758426ed2566', tier = 2 }, { cat = 'sample', hash = 'defe062c2567c23d', tier = 2 },
    { cat = 'sample', hash = '9d4935fa69b6b41a', tier = 3 }, { cat = 'sample', hash = 'b4d6f2f83bde45a9', tier = 3 },
    -- Supplies (ammo / grenade / stim)
    { cat = 'supply', hash = '79ccffd281e3f3a9', kind = 'ammo' },
    { cat = 'supply', hash = '97af34fbf093409c', kind = 'grenade' },
    { cat = 'supply', hash = 'b4ca4c5b922f7965', kind = 'stim' },
    -- Treasures (Super Credits / Medals / Requisition Slips)
    { cat = 'treasure', hash = 'bd6f4de16b9aedcd', kind = 'sc' },
    { cat = 'treasure', hash = '773c4184e4bad0df', kind = 'medal' },
    { cat = 'treasure', hash = 'da3c547d0e0e442f', kind = 'req' },
}

local DIVER_HASH = '4d1c334d294dfa97'

-- ---------------------------------------------------------------------------
-- Safe Stingray read-only helpers, 3D camera, FOV & map-key tracker
-- ---------------------------------------------------------------------------
local function get_sr()
    local sr = rawget(_G, 'stingray')
    return type(sr) == 'table' and sr or nil
end

local function world_alive(sr, w)
    if not sr or w == nil then return false end
    local worlds = call(method(sr.Application, 'worlds'))
    if type(worlds) ~= 'table' then return false end
    for i = 1, #worlds do
        if worlds[i] == w then return true end
    end
    return false
end

local function get_main_world(sr)
    if not sr then return nil end
    local w = call(method(sr.Application, 'main_world'))
    if w ~= nil and world_alive(sr, w) then return w end
    return nil
end

-- Frame-temporary userdata; never cache across frames!
local function id64_of(sr, hex)
    local fn = sr and method(sr.IdString64, 'from_hex')
    return fn and call(fn, hex) or nil
end

local function vec3_xyz(sr, v)
    if v == nil then return nil end
    local V3 = sr and sr.Vector3
    if not V3 then return nil end
    local x, y, z = call(method(V3, 'to_elements'), v)
    if not finite(x) then
        x = call(method(V3, 'x'), v)
        y = call(method(V3, 'y'), v)
        z = call(method(V3, 'z'), v)
    end
    if finite(x) and finite(y) and finite(z) then return x, y, z end
    return nil
end

local function unit_pos(sr, u)
    local U = sr and sr.Unit
    if not U or call(method(U, 'alive'), u) ~= true then return nil end
    local n = call(method(U, 'num_scene_graph_items'), u)
    if not finite(n) or n < 1 then return nil end
    local node = (n == 1) and 0 or 1
    local x, y, z = vec3_xyz(sr, call(method(U, 'world_position'), u, node))
    if x then return x, y, z end
    if node ~= 0 then
        return vec3_xyz(sr, call(method(U, 'world_position'), u, 0))
    end
    return nil
end

local function units_by_hash(sr, w, hex)
    if not sr or not w then return nil end
    local id = id64_of(sr, hex)
    if id == nil then return nil end
    local fn = method(sr.World, 'units_by_resource')
    if not fn then return nil end
    local list = call(fn, w, id)
    return type(list) == 'table' and list or nil
end

local function structure_is_destroyed(sr, u, spec)
    local U, M = sr.Unit, sr.Mesh
    if not U or call(method(U, 'alive'), u) ~= true then return true end
    if spec.dead_mesh and M then
        local nm = call(method(U, 'num_meshes'), u)
        if not finite(nm) or nm >= spec.dead_mesh then
            local mesh = call(method(U, 'mesh'), u, spec.dead_mesh)
            if mesh ~= nil then
                local vis = call(method(M, 'visibility'), mesh)
                if vis == false then return true end
            end
        end
    end
    if spec.dead_state and call(method(U, 'has_animation_state_machine'), u) == true then
        local s1 = call(method(U, 'animation_get_state'), u)
        if finite(s1) and s1 >= spec.dead_state then return true end
    end
    return false
end

local foe_seen_asm = {}
local function native_enemy_is_dead(sr, u, hex)
    local U = sr.Unit
    if not U or call(method(U, 'alive'), u) ~= true then return true end
    local has_asm = call(method(U, 'has_animation_state_machine'), u)
    if has_asm == true then foe_seen_asm[hex] = true
    elseif has_asm == false and foe_seen_asm[hex] then return true end
    if has_asm == true then
        local ds = DEATH_STATES[hex]
        if ds then
            local s1, s2, s3, s4 = call(method(U, 'animation_get_state'), u)
            if (s1 and ds[s1]) or (s2 and ds[200000 + s2])
                or (s3 and ds[300000 + s3]) or (s4 and ds[400000 + s4]) then
                return true
            end
        end
        if hex ~= '67dc32dca4f02d33' then
            local _, len = call(method(U, 'animation_layer_info'), u, 1)
            if finite(len) and len >= 1e30 then return true end
        end
    end
    return false
end

local cam = {
    world = nil, perp = nil, last_yaw = nil, last_t = 0,
    auto_fov = 55, fov_checked = false,
    live_fov = nil, live_fov_t = 0, fov_log_n = 0, fov_last_logged = 0,
}

local function detect_game_fov(sr)
    if cam.fov_checked then return cam.auto_fov end
    cam.fov_checked = true
    local us = sr and method(sr.Application, 'user_setting')
    if us then
        local v = call(us, 'vertical_fov') or call(us, 'camera_settings', 'vertical_fov')
        if finite(v) and v >= 35 and v <= 110 then
            cam.auto_fov = v
            return v
        end
    end
    pcall(function()
        local appdata = os.getenv('APPDATA')
        if not appdata or appdata == '' then return end
        local peer = sr and call(method(sr.Network, 'peer_id'))
        local paths = {
            peer and (appdata .. '\\Arrowhead\\Helldivers2\\saves\\' .. tostring(peer) .. '_user_settings.config') or nil,
            appdata .. '\\Arrowhead\\Helldivers2\\user_settings.config',
        }
        for i = 1, #paths do
            local p = paths[i]
            if p then
                local f = io.open(p, 'r')
                if f then
                    local text = f:read('*a') or ''
                    f:close()
                    local v = tonumber(text:match('vertical_fov%s*=%s*([%d%.]+)'))
                        or tonumber(text:match('field_of_view%s*=%s*([%d%.]+)'))
                        or tonumber(text:match('camera_fov%s*=%s*([%d%.]+)'))
                    if finite(v) and v >= 35 and v <= 110 then
                        cam.auto_fov = v
                        log_msg('AUTO FOV detected: %.1f deg (%s)', v, p)
                        return
                    end
                end
            end
        end
    end)
    return cam.auto_fov
end

-- Real-time dynamic FOV solver via exact pinhole inversion of HD2Data.aim().screen
local function solve_live_fov(sr, cb, aim)
    local base = detect_game_fov(sr)
    if not cfg.esp_dynamic_fov or type(aim) ~= 'table' or not cb or not cb.f3 then return base end
    local sc = aim.screen
    local cpos = aim.camera or cb.pos
    if type(sc) == 'table' and type(cpos) == 'table'
        and finite(sc.x) and finite(sc.y) and finite(sc.depth) and sc.depth >= 2.0
        and finite(cpos.x) and finite(cpos.y) and finite(cpos.z) then
        local bb_fn = sr and method(sr.Application, 'back_buffer_size')
        local bw, bh
        if bb_fn then bw, bh = call(bb_fn) end
        if finite(bw) and finite(bh) and bw > 100 and bh > 100 then
            local dsx, dsy = sc.x - bw * 0.5, sc.y - bh * 0.5
            local px_off = math_sqrt(dsx * dsx + dsy * dsy)
            if px_off >= 10.0 then
                local f3, r3, u3 = cb.f3, cb.r3, cb.u3
                local cands = {
                    { p = aim.impact, tag = 'impact' },
                    { p = aim.target, tag = 'target' },
                    { p = aim.camera_point, tag = 'cam_pt' },
                }
                for i = 1, #cands do
                    local pt = cands[i].p
                    if type(pt) == 'table' and finite(pt.x) and finite(pt.y) and finite(pt.z) then
                        local vx, vy, vz = pt.x - cpos.x, pt.y - cpos.y, pt.z - cpos.z
                        local dz = vx * f3.x + vy * f3.y + vz * f3.z
                        if dz >= 2.0 and math_abs(dz - sc.depth) <= sc.depth * 0.04 then
                            local lx = vx * r3.x + vy * r3.y + vz * r3.z
                            local ly = vx * u3.x + vy * u3.y + vz * u3.z
                            local sign_ok = (dsx * lx + dsy * ly) > 0
                            if sign_ok and math_abs(dsx) > 8 and dsx * lx < 0 then sign_ok = false end
                            if sign_ok and math_abs(dsy) > 8 and dsy * ly < 0 then sign_ok = false end
                            local tan_off = math_sqrt((lx / dz) ^ 2 + (ly / dz) ^ 2)
                            if sign_ok and tan_off >= 0.008 then
                                local f_px = px_off / tan_off
                                local vfov = 2.0 * math_atan2(bh * 0.5, f_px) * (180.0 / math_pi)
                                if finite(vfov) and vfov >= 15.0 and vfov <= 115.0 then
                                    if not cam.live_fov or math_abs(vfov - cam.live_fov) > 5.0 then
                                        cam.live_fov = vfov
                                    else
                                        cam.live_fov = cam.live_fov * 0.65 + vfov * 0.35
                                    end
                                    cam.live_fov_t = log_clock
                                    if cam.fov_log_n < 12 and math_abs(cam.live_fov - cam.fov_last_logged) >= 2.5 then
                                        cam.fov_log_n = cam.fov_log_n + 1
                                        cam.fov_last_logged = cam.live_fov
                                        log_msg('FOV_LIVE vfov=%.1f base=%.1f src=%s px=%.1f', cam.live_fov, base, cands[i].tag, px_off)
                                    end
                                    return cam.live_fov
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    if cam.live_fov then
        local age = log_clock - cam.live_fov_t
        if age <= 2.0 then return cam.live_fov end
        cam.live_fov = cam.live_fov + (base - cam.live_fov) * 0.12
        if math_abs(cam.live_fov - base) < 0.3 then cam.live_fov = nil; return base end
        return cam.live_fov
    end
    return base
end

-- Returns full 3D camera + flat 2D radar basis in one pass
local function read_camera(sr, aim_data)
    local fx0, fy0, fz0, rx0, ry0, rz0, ux0, uy0, uz0, px0, py0, pz0
    if sr then
        local W, M4 = sr.World, sr.Matrix4x4
        local pose_fn = method(W, 'debug_camera_pose')
        if pose_fn and M4 then
            local mat
            if cam.world and world_alive(sr, cam.world) then mat = call(pose_fn, cam.world) end
            if not mat then
                local mw = get_main_world(sr)
                if mw then mat = call(pose_fn, mw); if mat then cam.world = mw end end
            end
            if not mat then
                local worlds = call(method(sr.Application, 'worlds'))
                if type(worlds) == 'table' then
                    for i = 1, #worlds do
                        local m = call(pose_fn, worlds[i])
                        if m then mat = m; cam.world = worlds[i]; break end
                    end
                end
            end
            if mat then
                local fx, fy, fz = vec3_xyz(sr, call(method(M4, 'forward'), mat))
                local rx, ry, rz = vec3_xyz(sr, call(method(M4, 'right'), mat))
                local ux, uy, uz = vec3_xyz(sr, call(method(M4, 'up'), mat))
                local tx, ty, tz = vec3_xyz(sr, call(method(M4, 'translation'), mat))
                if fx and fy and fz then
                    local len = math_sqrt(fx * fx + fy * fy + fz * fz)
                    if len > 0.5 and len < 2.0 then
                        fx0, fy0, fz0 = fx / len, fy / len, fz / len
                        if rx then rx0, ry0, rz0 = rx, ry, rz end
                        if ux then ux0, uy0, uz0 = ux, uy, uz end
                        if tx then px0, py0, pz0 = tx, ty, tz end
                    end
                end
            end
        end
    end
    if not fx0 and type(aim_data) == 'table' and type(aim_data.forward) == 'table' then
        local f = aim_data.forward
        if finite(f.x) and finite(f.y) and finite(f.z) then
            local len = math_sqrt(f.x * f.x + f.y * f.y + f.z * f.z)
            if len > 0.1 then fx0, fy0, fz0 = f.x / len, f.y / len, f.z / len end
        end
    end
    if not px0 and type(aim_data) == 'table' and type(aim_data.camera) == 'table' then
        local cp = aim_data.camera
        if finite(cp.x) and finite(cp.y) and finite(cp.z) then px0, py0, pz0 = cp.x, cp.y, cp.z end
    end
    if not fx0 then return nil end

    -- Flat 2D radar basis
    local flat = math_sqrt(fx0 * fx0 + fy0 * fy0)
    local rflat = (rx0 and ry0) and math_sqrt(rx0 * rx0 + ry0 * ry0) or 0
    if rflat >= 0.05 and flat >= 0.25 then
        cam.perp = ((-ry0) * fx0 + rx0 * fy0 > 0) and 1 or 2
    end
    local fx, fy
    if flat >= 0.12 then fx, fy = fx0 / flat, fy0 / flat
    elseif rflat >= 0.05 and cam.perp then
        if cam.perp == 1 then fx, fy = -ry0 / rflat, rx0 / rflat
        else fx, fy = ry0 / rflat, -rx0 / rflat end
    elseif cam.last_yaw and (log_clock - cam.last_t) < 2.0 then
        fx, fy = math_cos(cam.last_yaw), math_sin(cam.last_yaw)
    else return nil end
    cam.last_yaw, cam.last_t = math_atan2(fy, fx), log_clock
    local rx, ry = (rflat >= 0.05) and (rx0 / rflat) or fy, (rflat >= 0.05) and (ry0 / rflat) or (-fx)

    -- 3D orthonormal right/up fallback if matrix lacked them
    if not rx0 then rx0, ry0, rz0 = fy, -fx, 0 end
    if not ux0 then
        ux0 = ry0 * fz0 - rz0 * fy0
        uy0 = rz0 * fx0 - rx0 * fz0
        uz0 = rx0 * fy0 - ry0 * fx0
    end
    return {
        fx = fx, fy = fy, rx = rx, ry = ry,
        pos = px0 and { x = px0, y = py0, z = pz0 } or nil,
        f3 = { x = fx0, y = fy0, z = fz0 or 0 },
        r3 = { x = rx0, y = ry0, z = rz0 or 0 },
        u3 = { x = ux0, y = uy0, z = uz0 or 1 },
    }
end

-- Map-key tracker with stim-cancel guard (V + Tab) & sprint/combat auto-sync
local input = {
    map_open = false, prev_map = false, prev_esc = false, prev_stim = false, prev_sprint = false,
    last_tap_t = -10, map_opened_at = 0,
    last_stims = nil, stim_guard_until = 0, stim_guard_src = '',
    diag_count = 0,
}
local MAP_KEY_NAMES = {
    [1] = { 'tab' },
    [2] = { 'm' },
    [3] = { 'caps lock', 'capslock', 'caps_lock' },
    [4] = { 'f3' },
    [5] = { 'f4' },
}
local STIM_KEY_NAMES = {
    [1] = { 'v' },
    [2] = { '4' },
    [3] = { 'c' },
    [4] = { 'g' },
    [5] = { 'x' },
}
local SPRINT_KEY_NAMES = {
    [1] = { 'left shift', 'lshift', 'shift' },
    [2] = { 'right shift', 'rshift' },
    [3] = { 'left alt', 'lalt', 'alt' },
}

local function key_is_down(sr, key_name)
    local KB = sr and sr.Keyboard
    if not KB then return false end
    local idx_fn = method(KB, 'button_index') or method(KB, 'button_id')
    local btn_fn = method(KB, 'button')
    if not idx_fn or not btn_fn then return false end
    local id = call(idx_fn, key_name)
    if id == nil then return false end
    local v = call(btn_fn, id)
    return v == 1 or v == true or (type(v) == 'number' and v > 0.5)
end

local function any_key_down(sr, names)
    if type(names) == 'string' then return key_is_down(sr, names) end
    if type(names) ~= 'table' then return false end
    for i = 1, #names do
        if key_is_down(sr, names[i]) then return true end
    end
    return false
end

local function log_map_diag(tag, sr, pl, aim)
    if input.diag_count >= 25 then return end
    input.diag_count = input.diag_count + 1
    local cur = sr and method(sr.Window, 'show_cursor') and call(sr.Window.show_cursor) or false
    log_msg('MAP_KEY %s open=%s stims=%s wslot=%s wcat=%s aim=%s frz=%s cur=%s guard=%.2f(%s)',
        tag, tostring(input.map_open), tostring(pl and pl.stims),
        tostring(pl and pl.wslot), tostring(pl and pl.wcat),
        tostring(aim and aim.aiming), tostring(aim and aim.frozen),
        tostring(cur), math_max(0, input.stim_guard_until - log_clock), input.stim_guard_src)
end

local function update_stim_guard(sr, pl)
    local mode = cfg.stim_guard_mode
    local win = (cfg.stim_guard_ms or 0) / 1000.0
    -- Signal A: Keyboard stim key edge (covers immediate V -> Tab cancel before stims decrements)
    local sdown = (mode == 1 or mode == 3) and any_key_down(sr, STIM_KEY_NAMES[cfg.stim_key] or STIM_KEY_NAMES[1]) or false
    if sdown and not input.prev_stim and win > 0 then
        local until_t = log_clock + win
        if until_t > input.stim_guard_until then
            input.stim_guard_until = until_t
            input.stim_guard_src = 'key'
        end
    end
    input.prev_stim = sdown
    -- Signal B: HD2Data real stim count decrement (works even with mouse side button / custom keybind)
    local cur_stims = pl and pl.stims or nil
    if type(cur_stims) == 'number' then
        if (mode == 1 or mode == 2) and input.last_stims ~= nil and cur_stims < input.last_stims and win > 0 then
            local until_t = log_clock + win
            if until_t > input.stim_guard_until then
                input.stim_guard_until = until_t
                input.stim_guard_src = 'stims_drop'
            end
        end
        input.last_stims = cur_stims
    end
end

local function update_map_key(sr, pl, aim)
    if cfg.esp_mode ~= 1 then
        input.map_open, input.prev_map, input.prev_stim, input.prev_sprint = false, false, false, false
        return false
    end
    update_stim_guard(sr, pl)

    local esc = key_is_down(sr, 'esc') or key_is_down(sr, 'escape')
    if esc and not input.prev_esc and input.map_open then
        input.map_open = false
        log_map_diag('close_esc', sr, pl, aim)
    end
    input.prev_esc = esc

    -- Self-heal desync: sprint (hold Shift) closes tactical map in HD2
    local sprint_names = (cfg.sprint_key ~= 4) and SPRINT_KEY_NAMES[cfg.sprint_key] or nil
    local sprint_down = (cfg.map_auto_sync and sprint_names) and any_key_down(sr, sprint_names) or false
    if cfg.map_auto_sync and input.map_open and sprint_down then
        if (not input.prev_sprint) or (log_clock - input.map_opened_at) > 0.15 then
            input.map_open = false
            log_map_diag('auto_close_sprint', sr, pl, aim)
        end
    end
    input.prev_sprint = sprint_down

    -- Self-heal desync: ADS is disabled while HD2 tactical map is open (right-click pans map instead)
    if cfg.map_auto_sync and input.map_open and aim and aim.aiming == true and (log_clock - input.map_opened_at) > 0.25 then
        input.map_open = false
        log_map_diag('auto_close_ads', sr, pl, aim)
    end

    local down = any_key_down(sr, MAP_KEY_NAMES[cfg.map_key] or MAP_KEY_NAMES[1])
    if cfg.map_key_mode == 2 then
        input.map_open = down
    elseif cfg.map_key_mode == 3 then
        if down and not input.prev_map then
            if (log_clock - input.last_tap_t) <= 0.45 then
                input.map_open = not input.map_open
                input.last_tap_t = -10
                if input.map_open then input.map_opened_at = log_clock end
                log_map_diag(input.map_open and 'open_dtap' or 'close_dtap', sr, pl, aim)
            else
                input.last_tap_t = log_clock
            end
        end
    else
        if down and not input.prev_map then
            if input.map_open then
                input.map_open = false
                log_map_diag('close_tap', sr, pl, aim)
            elseif cfg.stim_guard_mode ~= 4 and log_clock < input.stim_guard_until then
                log_map_diag('suppressed_stim', sr, pl, aim)
            else
                input.map_open = true
                input.map_opened_at = log_clock
                log_map_diag('open_tap', sr, pl, aim)
            end
        end
    end
    input.prev_map = down
    return input.map_open
end

-- ---------------------------------------------------------------------------
-- HD2Data 0.7.5 state, event subscriptions & dual-source scanners
-- ---------------------------------------------------------------------------
local ALL_ENTITY_KINDS = { 'enemy', 'enemy_turret', 'vehicle', 'sentry', 'emplacement', 'drone' }

local state = {
    hub_ref = nil,
    subs = {},
    epoch = nil,
    mission_world = nil,
    in_mission_active = false,
    warm_at = nil,
    hub_structs = {},
    destroyed_holes = {},
    hub_turrets = {},
    -- 60fps interpolated enemies & squad (world 3D + anti-flicker cache)
    hostiles = {},
    enemy_track = {},      -- id -> { e, seen_t } (0.45s grace against transient poll misses)
    prev_by_id = {},
    cur_by_id = {},
    prev_squad = {},
    cur_squad = {},
    pl_cur = nil,
    pl_prev = nil,
    last_static_pl = nil,
    scan_t = 0,
    scan_dt = 0.1,
    next_scan = 0,
    -- Time-sliced static scanner (world 3D coords -> zero 2Hz stutter!)
    slice_cursor = 1,
    slice_cache = {},      -- job_index -> list of { u, x, y, z, ... }
    slice_dirty = false,
    next_rebuild = 0,
    next_prune = 0,
    next_static_log = 0,
    ubr_ok_round = 0,
    -- Aggregated world-space lists
    structures = {},
    samples = {},
    supplies = {},
    treasures = {},
    squad = {},
    hub_enemy_miss = 0,
}

local destroy_canvases -- forward declaration for event/mission cleanup

local function hub_api()
    local D = rawget(_G, 'HD2Data')
    if type(D) == 'table' and type(D.ready) == 'function' then
        local ok, rdy = pcall(D.ready)
        if ok and rdy == true then return D end
    end
    return nil
end

local function clear_subs()
    for _, s in ipairs(state.subs) do
        call(method(s, 'unsubscribe'), s)
    end
    state.subs = {}
    state.hub_ref = nil
end

local function reset_mission_data(new_epoch, new_world)
    state.epoch = new_epoch
    state.mission_world = new_world
    state.warm_at = log_clock
    state.hub_structs = {}
    state.destroyed_holes = {}
    state.hub_turrets = {}
    state.hostiles = {}
    state.enemy_track = {}
    state.prev_by_id = {}
    state.cur_by_id = {}
    state.prev_squad = {}
    state.cur_squad = {}
    state.pl_cur = nil
    state.pl_prev = nil
    state.last_static_pl = nil
    state.slice_cursor = 1
    state.slice_cache = {}
    state.slice_dirty = false
    state.next_rebuild = 0
    state.next_prune = 0
    state.next_static_log = 0
    state.ubr_ok_round = 0
    state.structures = {}
    state.samples = {}
    state.supplies = {}
    state.treasures = {}
    state.squad = {}
    state.hub_enemy_miss = 0
    state.next_scan = 0
    input.map_open = false
    input.prev_map = false
    input.prev_stim = false
    input.prev_sprint = false
    input.last_tap_t = -10
    input.map_opened_at = 0
    input.last_stims = nil
    input.stim_guard_until = 0
    input.stim_guard_src = ''
    input.diag_count = 0
    cam.world = nil
    cam.live_fov = nil
    cam.live_fov_t = 0
    cam.fov_log_n = 0
    cam.fov_last_logged = 0
    foe_seen_asm = {}
end

local function leave_mission(reason)
    local had = state.in_mission_active
    state.in_mission_active = false
    if destroy_canvases then destroy_canvases() end
    reset_mission_data(nil, nil)
    if had then
        log_msg('MISSION_LEAVE (%s) -> canvases destroyed', tostring(reason or 'ended'))
    end
end

local function ensure_hub_subs(D)
    if state.hub_ref == D then return end
    clear_subs()
    state.hub_ref = D
    if type(D.set_rate) == 'function' then
        local hz = math_floor(clamp(1000 / cfg.interval, 5, 25, 10) + 0.5)
        call(D.set_rate, 'entities', hz, OWNER)
    end
    if type(D.on) ~= 'function' then return end
    local function add_sub(ev, id, cb)
        local s = call(D.on, ev, cb, { owner = OWNER, id = id })
        if s then state.subs[#state.subs + 1] = s end
    end
    add_sub('mission_started', 'm_start', function(e)
        if destroy_canvases then destroy_canvases() end
        reset_mission_data(e and e.mission or nil, nil)
        log_msg('MISSION_STARTED epoch=%s', tostring(e and e.mission))
    end)
    add_sub('mission_ended', 'm_end', function() leave_mission('event') end)
    add_sub('entity_spawned', 'e_spawn', function(e)
        if type(e) ~= 'table' or e.kind ~= 'structure' or not e.entity_id then return end
        local ent = e.entity
        local pos = ent and call(method(ent, 'position'), ent)
        if pos and finite(pos.x) and finite(pos.y) then
            state.hub_structs[e.entity_id] = { x = pos.x, y = pos.y, z = pos.z or 0 }
        end
    end)
    add_sub('entity_died', 'e_died', function(e)
        if type(e) == 'table' and e.entity_id then
            state.hub_structs[e.entity_id] = nil
            state.enemy_track[e.entity_id] = nil
        end
    end)
    add_sub('entity_killed', 'e_killed', function(e)
        if type(e) == 'table' and e.entity_id then
            state.enemy_track[e.entity_id] = nil
        end
    end)
    add_sub('bughole_destroyed', 'bh_dead', function(e)
        if type(e) ~= 'table' then return end
        if e.entity_id then state.hub_structs[e.entity_id] = nil end
        local pos = e.position
        if type(pos) == 'table' and finite(pos.x) and finite(pos.y) then
            state.destroyed_holes[#state.destroyed_holes + 1] = { x = pos.x, y = pos.y }
            state.slice_dirty = true
        end
    end)
    add_sub('player_fired', 'p_fired', function(e)
        if cfg.map_auto_sync and input.map_open and type(e) == 'table' and e.local_player then
            input.map_open = false
            log_map_diag('auto_close_fired', nil, nil, nil)
        end
    end)
end

local function dist_cmp(a, b) return a.d < b.d end

local function near_destroyed_hole(x, y)
    local list = state.destroyed_holes
    for i = 1, #list do
        local h = list[i]
        local dx, dy = x - h.x, y - h.y
        if dx * dx + dy * dy <= 16.0 then return true end
    end
    return false
end

local function resolve_player_pos(D, sr, mw)
    if D then
        local me = call(D.player)
        if type(me) == 'table' and type(me.position) == 'table' then
            local p = me.position
            if finite(p.x) and finite(p.y) and finite(p.z) then
                local w = type(me.weapon) == 'table' and me.weapon or nil
                return {
                    x = p.x, y = p.y, z = p.z,
                    alive = me.alive ~= false,
                    stims = me.stims,
                    wslot = w and w.slot or nil,
                    wcat = w and w.category or nil,
                }
            end
        end
        -- When HD2Data is active, never guess a diver from World (prevents ship/cutscene false positives)
        return nil
    end
    if sr and mw then
        local cam_mat = call(method(sr.World, 'debug_camera_pose'), mw)
        local tv = cam_mat and call(method(sr.Matrix4x4, 'translation'), cam_mat)
        local cx, cy, cz = vec3_xyz(sr, tv)
        if cx then
            local divers = units_by_hash(sr, mw, DIVER_HASH)
            local best, best_d2 = nil, 49.0
            if divers then
                for _, u in pairs(divers) do
                    local ux, uy, uz = unit_pos(sr, u)
                    if ux then
                        local d2 = (ux - cx) ^ 2 + (uy - cy) ^ 2 + (uz - cz) ^ 2
                        if d2 < best_d2 then best_d2 = d2; best = { x = ux, y = uy, z = uz, alive = true } end
                    end
                end
            end
            return best
        end
    end
    return nil
end

local function max_query_range()
    if cfg.esp_mode ~= 3 then return math_max(cfg.range, cfg.esp_range) end
    return cfg.range
end

local function scan_enemies(D, sr, mw, pl, qrange)
    local turrets = {}
    local px, py, pz = pl.x, pl.y, pl.z
    local r2 = qrange * qrange
    local used_hub, hub_ok = false, false
    local track = state.enemy_track
    local fresh_pts = {}

    local function near_fresh(x, y, z)
        for i = 1, #fresh_pts do
            local p = fresh_pts[i]
            local dx, dy, dz = x - p.x, y - p.y, z - p.z
            if dx * dx + dy * dy + dz * dz <= 4.0 then return true end
        end
        return false
    end

    if D then
        local ents = call(D.entities, {
            kinds = ALL_ENTITY_KINDS,
            near = { x = px, y = py, z = pz },
            radius = qrange + 20,
            max = 256,
        })
        if type(ents) == 'table' then
            hub_ok = true
            local saw_enemy, saw_other = false, false
            for i = 1, #ents do
                local e = ents[i]
                local kind = e and e.kind
                if kind == 'enemy' or kind == 'enemy_turret' then
                    saw_enemy = true
                    local id = e.entity or e.unit or i
                    local alive = e.life ~= 'dead' and (e.health == nil or e.health > 0)
                    if not alive then
                        track[id] = nil
                    else
                        local pos = e.position
                        if type(pos) == 'table' and finite(pos.x) and finite(pos.y) then
                            local dx, dy = pos.x - px, pos.y - py
                            local d2 = dx * dx + dy * dy
                            if d2 <= r2 then
                                local tp = type(e.type) == 'string' and e.type:lower() or ''
                                local ez = finite(pos.z) and pos.z or pz
                                if kind == 'enemy_turret' and not MOBILE_BOSS_TURRETS[tp] then
                                    turrets[#turrets + 1] = { x = pos.x, y = pos.y, z = ez }
                                else
                                    local is_ring = RING_SET[tp] == true
                                    local is_hv = HEAVY_SET[tp] == true
                                        or MOBILE_BOSS_TURRETS[tp] == true
                                        or (type(e.health_max) == 'number' and e.health_max >= 1500)
                                    local rec = {
                                        id = id, x = pos.x, y = pos.y, z = ez,
                                        dx = dx, dy = dy, d = math_sqrt(d2),
                                        hv = is_hv, ring = is_ring,
                                    }
                                    track[id] = { e = rec, seen_t = log_clock, native = false }
                                    fresh_pts[#fresh_pts + 1] = rec
                                end
                            end
                        end
                    end
                elseif kind then
                    saw_other = true
                end
            end
            if saw_enemy then used_hub = true; state.hub_enemy_miss = 0
            elseif saw_other then state.hub_enemy_miss = state.hub_enemy_miss + 1
            else used_hub = true; state.hub_enemy_miss = 0 end
        end
    end

    -- Native scan: full fallback if Hub missed enemies, else lightweight supplement (Impaler / MK2 variants)
    local native_list = (not used_hub or state.hub_enemy_miss >= 2) and NATIVE_ENEMY_UNITS or SUPPLEMENT_ENEMY_UNITS
    local is_supplement = (native_list == SUPPLEMENT_ENEMY_UNITS)
    if sr and mw and (hub_ok or not is_supplement) then
        local seen_u = {}
        for i = 1, #native_list do
            local hex = native_list[i]
            local list = units_by_hash(sr, mw, hex)
            if list then
                local is_ring = RING_SET[hex] == true
                local is_hv = HEAVY_SET[hex] == true
                for _, u in pairs(list) do
                    if u and not seen_u[u] then
                        seen_u[u] = true
                        local uid = 'u:' .. tostring(u)
                        if native_enemy_is_dead(sr, u, hex) then
                            track[uid] = nil
                        else
                            local ux, uy, uz = unit_pos(sr, u)
                            if ux then
                                local dx, dy = ux - px, uy - py
                                local d2 = dx * dx + dy * dy
                                local ez = uz or pz
                                if d2 <= r2 and (not is_supplement or not near_fresh(ux, uy, ez)) then
                                    local rec = {
                                        id = uid, x = ux, y = uy, z = ez,
                                        dx = dx, dy = dy, d = math_sqrt(d2),
                                        hv = is_hv, ring = is_ring,
                                    }
                                    track[uid] = { e = rec, seen_t = log_clock, native = true }
                                    fresh_pts[#fresh_pts + 1] = rec
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    -- Emit active enemies with 0.45s anti-flicker grace (dead units already evicted above / on event)
    local out = {}
    for id, tr in pairs(track) do
        local age = log_clock - tr.seen_t
        if age > 0.45 then
            track[id] = nil
        else
            local rec = tr.e
            if age > 0.001 then
                local dx, dy = rec.x - px, rec.y - py
                local d2 = dx * dx + dy * dy
                if d2 <= r2 then
                    out[#out + 1] = {
                        id = rec.id, x = rec.x, y = rec.y, z = rec.z,
                        dx = dx, dy = dy, d = math_sqrt(d2),
                        hv = rec.hv, ring = rec.ring,
                    }
                else
                    track[id] = nil
                end
            else
                out[#out + 1] = rec
            end
        end
    end

    table_sort(out, dist_cmp)
    return out, turrets
end

local function scan_squad(D, pl, qrange)
    local squad, cur_sq = {}, {}
    if (cfg.show_squad or cfg.esp_squad) and D then
        local r2 = qrange * qrange
        local players = call(D.players)
        if type(players) == 'table' then
            for i = 1, #players do
                local p = players[i]
                if p and not p.is_local and p.alive ~= false and type(p.position) == 'table' then
                    local pos = p.position
                    if finite(pos.x) and finite(pos.y) then
                        local dx, dy = pos.x - pl.x, pos.y - pl.y
                        local d2 = dx * dx + dy * dy
                        if d2 <= r2 then
                            local id = p.peer or p.entity or i
                            local mz = finite(pos.z) and pos.z or pl.z
                            squad[#squad + 1] = { id = id, x = pos.x, y = pos.y, z = mz, d = math_sqrt(d2) }
                            cur_sq[id] = { x = pos.x, y = pos.y, z = mz }
                        end
                    end
                end
            end
        end
    end
    table_sort(squad, dist_cmp)
    state.prev_squad = state.cur_squad
    state.cur_squad = cur_sq
    state.squad = squad
end

-- ---------------------------------------------------------------------------
-- Zero-stutter time-sliced static scanner (world 3D coordinates)
-- ---------------------------------------------------------------------------
local function job_enabled(cat)
    if cat == 'struct' then return cfg.show_structures
    elseif cat == 'sample' then return cfg.show_samples
    elseif cat == 'supply' then return cfg.show_supplies
    elseif cat == 'treasure' then return cfg.show_treasure end
    return false
end

local function add_dedup_struct(out, x, y, z, px, py, r2)
    local dx, dy = x - px, y - py
    local d2 = dx * dx + dy * dy
    if d2 > r2 then return end
    for i = 1, #out do
        local ex = out[i]
        local sx, sy = x - ex.x, y - ex.y
        if sx * sx + sy * sy <= 6.25 then return end
    end
    out[#out + 1] = { x = x, y = y, z = z, d = math_sqrt(d2) }
end

local function rebuild_static_lists(pl, qrange)
    local px, py, pz = pl.x, pl.y, pl.z
    local r2 = qrange * qrange
    local structs, samples, supplies, treasures = {}, {}, {}, {}

    for i = 1, #STATIC_JOBS do
        local job = STATIC_JOBS[i]
        local bucket = state.slice_cache[i]
        if bucket and job_enabled(job.cat) then
            local cat = job.cat
            for j = 1, #bucket do
                local it = bucket[j]
                if cat == 'struct' then
                    if not near_destroyed_hole(it.x, it.y) then
                        add_dedup_struct(structs, it.x, it.y, it.z, px, py, r2)
                    end
                else
                    local dx, dy = it.x - px, it.y - py
                    local d2 = dx * dx + dy * dy
                    if d2 <= r2 then
                        local rec = { x = it.x, y = it.y, z = it.z, d = math_sqrt(d2), tier = it.tier, kind = it.kind }
                        if cat == 'sample' then samples[#samples + 1] = rec
                        elseif cat == 'supply' then supplies[#supplies + 1] = rec
                        else treasures[#treasures + 1] = rec end
                    end
                end
            end
        end
    end

    if cfg.show_structures then
        for _, hs in pairs(state.hub_structs) do
            if not near_destroyed_hole(hs.x, hs.y) then
                add_dedup_struct(structs, hs.x, hs.y, hs.z or pz, px, py, r2)
            end
        end
        for i = 1, #state.hub_turrets do
            local ht = state.hub_turrets[i]
            add_dedup_struct(structs, ht.x, ht.y, ht.z or pz, px, py, r2)
        end
    end

    table_sort(structs, dist_cmp)
    table_sort(samples, dist_cmp)
    table_sort(supplies, dist_cmp)
    table_sort(treasures, dist_cmp)
    state.structures = structs
    state.samples = samples
    state.supplies = supplies
    state.treasures = treasures
    state.slice_dirty = false
end

-- Runs at most `cfg.static_batch` World.units_by_resource queries per frame
local function step_static_slice(sr, mw, pl, qrange)
    if not sr or not mw then return end
    local total = #STATIC_JOBS
    local budget = cfg.static_batch
    local done = 0
    local checked = 0
    local cursor = state.slice_cursor

    while done < budget and checked < total do
        checked = checked + 1
        local idx = cursor
        cursor = (cursor % total) + 1
        local job = STATIC_JOBS[idx]
        if job_enabled(job.cat) then
            done = done + 1
            local list = units_by_hash(sr, mw, job.hash)
            local items = {}
            if list then
                state.ubr_ok_round = state.ubr_ok_round + 1
                for _, u in pairs(list) do
                    if u then
                        local skip = (job.cat == 'struct') and structure_is_destroyed(sr, u, job)
                        if not skip then
                            local ux, uy, uz = unit_pos(sr, u)
                            if ux then
                                items[#items + 1] = {
                                    u = u, x = ux, y = uy, z = uz or pl.z,
                                    tier = job.tier, kind = job.kind,
                                }
                            end
                        end
                    end
                end
            end
            state.slice_cache[idx] = (#items > 0) and items or nil
            state.slice_dirty = true
        else
            if state.slice_cache[idx] ~= nil then
                state.slice_cache[idx] = nil
                state.slice_dirty = true
            end
        end
        if cursor == 1 then
            if log_clock >= state.next_static_log then
                state.next_static_log = log_clock + 30.0
                log_msg('STATIC(sliced) batch=%d ubr_ok=%d structs=%d samples=%d supplies=%d treasures=%d hostiles=%d',
                    cfg.static_batch, state.ubr_ok_round, #state.structures, #state.samples,
                    #state.supplies, #state.treasures, #state.hostiles)
            end
            state.ubr_ok_round = 0
        end
    end
    state.slice_cursor = cursor

    -- Fast prune: immediately remove nearby (<15m) picked-up samples/supplies/treasures
    if log_clock >= state.next_prune and sr and sr.Unit then
        state.next_prune = log_clock + 0.10
        local alive_fn = method(sr.Unit, 'alive')
        if alive_fn then
            local px, py = pl.x, pl.y
            for i = 1, #STATIC_JOBS do
                local cat = STATIC_JOBS[i].cat
                local bucket = (cat ~= 'struct') and state.slice_cache[i] or nil
                if bucket then
                    local w = 0
                    local changed = false
                    for j = 1, #bucket do
                        local it = bucket[j]
                        local dx, dy = it.x - px, it.y - py
                        if dx * dx + dy * dy <= 225.0 and it.u and call(alive_fn, it.u) ~= true then
                            changed = true
                        else
                            w = w + 1; bucket[w] = it
                        end
                    end
                    if changed then
                        for j = #bucket, w + 1, -1 do bucket[j] = nil end
                        if w == 0 then state.slice_cache[i] = nil end
                        state.slice_dirty = true
                    end
                end
            end
        end
    end

    -- Re-sort static targets by distance when player moved > 8m so radar/ESP stay near-first
    local lp = state.last_static_pl
    if not lp or ((pl.x - lp.x) ^ 2 + (pl.y - lp.y) ^ 2) >= 64.0 then
        state.slice_dirty = true
    end
    if state.slice_dirty and log_clock >= state.next_rebuild then
        state.next_rebuild = log_clock + 0.20
        state.last_static_pl = { x = pl.x, y = pl.y }
        rebuild_static_lists(pl, qrange)
    end
end

-- ---------------------------------------------------------------------------
-- MDL3.gui tri-canvas renderer (bg=42 player, dots=44 radar, esp=46 3D ESP)
-- ---------------------------------------------------------------------------
local render = {
    bg = nil, dots = nil, esp = nil,
    radar_vis = false, esp_vis = false,
    bg_key = nil, next_draw = 0,
}

local function gui_api()
    local m = rawget(_G, 'MDL3')
    if type(m) == 'table' and type(m.gui) == 'table' and (m.gui.api or 0) >= 1 then return m.gui end
    local mdl = rawget(_G, 'MDL')
    if type(mdl) == 'table' and type(mdl.gui) == 'table' and (mdl.gui.api or 0) >= 1 then return mdl.gui end
    return nil
end

destroy_canvases = function()
    if render.bg then call(method(render.bg, 'clear'), render.bg); call(method(render.bg, 'destroy'), render.bg); render.bg = nil end
    if render.dots then call(method(render.dots, 'clear'), render.dots); call(method(render.dots, 'destroy'), render.dots); render.dots = nil end
    if render.esp then call(method(render.esp, 'clear'), render.esp); call(method(render.esp, 'destroy'), render.esp); render.esp = nil end
    render.radar_vis, render.esp_vis, render.bg_key, render.next_draw = false, false, nil, 0
end

local function ensure_canvases()
    if render.bg and render.dots and render.esp then return true end
    local g = gui_api()
    if not g then return false end
    render.bg = call(g.canvas, { layer = 42, units = 'reference' })
    render.dots = call(g.canvas, { layer = 44, units = 'reference' })
    render.esp = call(g.canvas, { layer = 46, units = 'reference' })
    if not render.bg or not render.dots or not render.esp then
        destroy_canvases()
        return false
    end
    render.radar_vis, render.esp_vis, render.bg_key = true, true, nil
    return true
end

local function set_visibility(show_radar, show_esp)
    if not render.bg then return end
    if render.radar_vis ~= show_radar then
        render.radar_vis = show_radar
        if not show_radar then call(method(render.dots, 'clear'), render.dots) end
        call(method(render.bg, 'show'), render.bg, show_radar)
        call(method(render.dots, 'show'), render.dots, show_radar)
        render.next_draw = 0
    end
    if render.esp_vis ~= show_esp then
        render.esp_vis = show_esp
        if not show_esp then call(method(render.esp, 'clear'), render.esp) end
        call(method(render.esp, 'show'), render.esp, show_esp)
        render.next_draw = 0
    end
end

local function alpha_of(d, range, c_src)
    if not range or range <= 0 or d >= range then return 0 end
    if d <= 0 then return 255 end
    local c = c_src or cfg
    local fs = c.fade_start or 0.50
    local u = d / range
    if u <= fs then return 255 end
    local span = 1.0 - fs
    if span <= 0.001 then return 0 end
    local rem = 1.0 - ((u - fs) / span)
    if rem <= 0 then return 0 end
    local p = c.fade_curve or 1.6
    local a = math_floor(255 * (rem ^ p) + 0.5)
    if a < 0 then return 0 elseif a > 255 then return 255 end
    return a
end

-- Shared icon primitives (radar & 3D ESP share identical color/shape legend)
local function draw_sample_icon(c, x, y, sz, tier, a)
    local col = (tier == 3) and { 205, 95, 255, a }
        or (tier == 2) and { 255, 175, 55, a }
        or { 80, 255, 125, a }
    c:triangle(x, y + sz, x - sz * 0.9, y - sz * 0.65, x + sz * 0.9, y - sz * 0.65, col)
end

local function draw_supply_icon(c, x, y, sz, kind, a)
    local col = { 100, 185, 255, a }
    if kind == 'ammo' then
        c:triangle(x, y - sz, x - sz * 0.9, y + sz * 0.7, x + sz * 0.9, y + sz * 0.7, col)
    elseif kind == 'grenade' then
        c:circle(x, y, sz * 0.85, col, { segments = 12 })
    else
        local bar = math_max(2.0, sz * 0.44)
        c:rect(x - sz, y - bar * 0.5, sz * 2, bar, col)
        c:rect(x - bar * 0.5, y - sz, bar, sz * 2, col)
    end
end

local function draw_treasure_icon(c, x, y, sz, kind, a)
    local col = { 255, 215, 45, a }
    if kind == 'sc' then
        local h = sz * 0.80
        c:rect(x - h, y - h, h * 2, h * 2, col)
    elseif kind == 'medal' then
        c:circle(x, y, sz * 0.85, col, { segments = 14 })
    else
        c:triangle(x, y - sz, x - sz * 0.8, y, x + sz * 0.8, y, col)
        c:triangle(x, y + sz, x - sz * 0.8, y, x + sz * 0.8, y, col)
    end
end

local function rebuild_bg(scr, cx, cy, pr)
    pr = pr or cfg.size_player
    local key = string.format('%.1f|%.1f|%.1f|%.1f|%.1f', scr.w, scr.h, cx, cy, pr)
    if render.bg_key == key then return end
    render.bg_key = key
    local c = render.bg
    c:begin()
    c:circle(cx, cy, pr, { 60, 255, 85, 245 }, { segments = 16 })
    c:finish()
end

-- Live radar position & scale preview (works on ship / in menu with live pending slider values)
local function draw_radar_preview(scr, c_eff)
    local cx, cy = scr.w * c_eff.cx_frac, scr.h * (1 - c_eff.cy_frac)
    local R = 132 * c_eff.scale
    local range = c_eff.range
    local scale_px = R / range
    local function proj(dx, dy)
        local yk = c_eff.tilt * (1 - c_eff.persp * (dy / range))
        return cx + dx * scale_px, cy - dy * scale_px * yk
    end
    rebuild_bg(scr, cx, cy, c_eff.size_player)
    local c = render.dots
    c:begin()
    -- Faint preview boundary ring (24-segment projected ring showing radar bounds)
    local prev_x, prev_y
    for i = 0, 24 do
        local ang = (i / 24) * math_pi * 2
        local px_r, py_r = proj(math_sin(ang) * range, math_cos(ang) * range)
        if prev_x then c:line(prev_x, prev_y, px_r, py_r, 1.8, { 120, 225, 255, 110 }) end
        prev_x, prev_y = px_r, py_r
    end
    if c_eff.show_north then
        local nx, ny = proj(0, range)
        c:triangle(nx, ny - 6.5, nx - 4.0, ny + 3.5, nx + 4.0, ny + 3.5, { 170, 230, 255, 235 })
    end
    -- Representative preview icons matching current toggles, sizes & live fade curve
    if c_eff.show_enemies then
        local x1, y1 = proj(-range * 0.35, range * 0.45)
        local x3, y3 = proj(range * 0.42, -range * 0.25)
        local rw = math_max(1.6, c_eff.size_heavy * 0.28)
        c:circle(x1, y1, c_eff.size_heavy, { 255, 45, 45, alpha_of(range * 0.57, range, c_eff) }, { segments = 14 })
        c:circle(x3, y3, c_eff.size_heavy + 1.0, { 255, 45, 45, alpha_of(range * 0.49, range, c_eff) }, { segments = 16, ring = rw })
        -- Radial fade-curve preview strip (30% -> 94% radius) so user sees edge fade live
        local fracs = { 0.30, 0.55, 0.72, 0.85, 0.94 }
        for i = 1, #fracs do
            local fr = fracs[i]
            local fx, fy = proj(range * fr * 0.72, range * fr * 0.69)
            local fa = alpha_of(range * fr, range, c_eff)
            if fa > 2 then c:circle(fx, fy, c_eff.size_small, { 255, 65, 65, fa }, { segments = 12 }) end
        end
    end
    if c_eff.show_squad then
        local sx, sy = proj(-range * 0.42, -range * 0.18)
        local rw = math_max(1.6, c_eff.size_squad * 0.30)
        c:circle(sx, sy, c_eff.size_squad, { 60, 255, 110, 240 }, { segments = 14, ring = rw })
    end
    if c_eff.show_samples then
        local x1, y1 = proj(-range * 0.22, -range * 0.45)
        local x2, y2 = proj(0, -range * 0.52)
        local x3, y3 = proj(range * 0.22, -range * 0.45)
        draw_sample_icon(c, x1, y1, c_eff.size_sample, 1, 235)
        draw_sample_icon(c, x2, y2, c_eff.size_sample, 2, 235)
        draw_sample_icon(c, x3, y3, c_eff.size_sample, 3, 235)
    end
    if c_eff.show_supplies then
        local x1, y1 = proj(-range * 0.52, range * 0.10)
        local x2, y2 = proj(-range * 0.38, range * 0.08)
        local x3, y3 = proj(-range * 0.24, range * 0.10)
        draw_supply_icon(c, x1, y1, c_eff.size_supply, 'ammo', 235)
        draw_supply_icon(c, x2, y2, c_eff.size_supply, 'grenade', 235)
        draw_supply_icon(c, x3, y3, c_eff.size_supply, 'stim', 235)
    end
    if c_eff.show_treasure then
        local x1, y1 = proj(range * 0.26, range * 0.04)
        local x2, y2 = proj(range * 0.40, range * 0.04)
        local x3, y3 = proj(range * 0.54, range * 0.04)
        draw_treasure_icon(c, x1, y1, c_eff.size_treasure, 'sc', 235)
        draw_treasure_icon(c, x2, y2, c_eff.size_treasure, 'medal', 235)
        draw_treasure_icon(c, x3, y3, c_eff.size_treasure, 'req', 235)
    end
    c:finish()
end

local function draw_radar(cb, pl, cx, cy, R, range)
    local c = render.dots
    local scale_px = R / range
    local px, py = pl.x, pl.y

    local kpos = 0
    if state.scan_dt > 0 then
        kpos = clamp((log_clock - state.scan_t) / state.scan_dt, 0, 1, 0)
    end
    local fdx, fdy, pdx, pdy = 0, 0, 0, 0
    if state.pl_cur and state.pl_prev then
        fdx, fdy = state.pl_cur.x - state.pl_prev.x, state.pl_cur.y - state.pl_prev.y
        pdx, pdy = fdx * kpos, fdy * kpos
    end

    local function proj(dx, dy)
        local fc = dx * cb.fx + dy * cb.fy
        local rc = dx * cb.rx + dy * cb.ry
        local yk = cfg.tilt * (1 - cfg.persp * (fc / range))
        return cx + rc * scale_px, cy - fc * scale_px * yk
    end

    c:begin()
    -- 0-degree (North / +Y) direction indicator
    if cfg.show_north then
        local nx, ny = proj(0, range)
        local dxn, dyn = nx - cx, ny - cy
        local dn = math_sqrt(dxn * dxn + dyn * dyn)
        if dn > 1 then
            local ux, uy = dxn / dn, dyn / dn
            local px_n, py_n = -uy, ux
            c:triangle(nx + ux * 6.5, ny + uy * 6.5,
                nx - ux * 3.5 + px_n * 4.0, ny - uy * 3.5 + py_n * 4.0,
                nx - ux * 3.5 - px_n * 4.0, ny - uy * 3.5 - py_n * 4.0,
                { 170, 230, 255, 230 })
        end
    end

    -- Static world-space layers: subtracted from live player pos every frame -> silky smooth!
    local r2 = range * range
    if cfg.show_structures then
        local list, sz = state.structures, cfg.size_struct
        local rw = math_max(1.6, sz * 0.28)
        local drawn = 0
        for i = 1, #list do
            local s = list[i]
            local dx, dy = s.x - px, s.y - py
            local d2 = dx * dx + dy * dy
            if d2 < r2 then
                local a = alpha_of(math_sqrt(d2), range)
                if a > 2 then
                    local x, y = proj(dx, dy)
                    c:circle(x, y, sz, { 255, 50, 50, a }, { segments = 16, ring = rw })
                    drawn = drawn + 1; if drawn >= 32 then break end
                end
            end
        end
    end
    if cfg.show_samples then
        local list, sz, drawn = state.samples, cfg.size_sample, 0
        for i = 1, #list do
            local s = list[i]
            local dx, dy = s.x - px, s.y - py
            local d2 = dx * dx + dy * dy
            if d2 < r2 then
                local a = alpha_of(math_sqrt(d2), range)
                if a > 2 then
                    local x, y = proj(dx, dy)
                    draw_sample_icon(c, x, y, sz, s.tier, a)
                    drawn = drawn + 1; if drawn >= 28 then break end
                end
            end
        end
    end
    if cfg.show_supplies then
        local list, sz, drawn = state.supplies, cfg.size_supply, 0
        for i = 1, #list do
            local s = list[i]
            local dx, dy = s.x - px, s.y - py
            local d2 = dx * dx + dy * dy
            if d2 < r2 then
                local a = alpha_of(math_sqrt(d2), range)
                if a > 2 then
                    local x, y = proj(dx, dy)
                    draw_supply_icon(c, x, y, sz, s.kind, a)
                    drawn = drawn + 1; if drawn >= 24 then break end
                end
            end
        end
    end
    if cfg.show_treasure then
        local list, sz, drawn = state.treasures, cfg.size_treasure, 0
        for i = 1, #list do
            local t = list[i]
            local dx, dy = t.x - px, t.y - py
            local d2 = dx * dx + dy * dy
            if d2 < r2 then
                local a = alpha_of(math_sqrt(d2), range)
                if a > 2 then
                    local x, y = proj(dx, dy)
                    draw_treasure_icon(c, x, y, sz, t.kind, a)
                    drawn = drawn + 1; if drawn >= 16 then break end
                end
            end
        end
    end
    if cfg.show_squad then
        local list, prev_sq, sz = state.squad, state.prev_squad, cfg.size_squad
        local rw = math_max(1.6, sz * 0.30)
        for i = 1, #list do
            local m = list[i]
            local mx, my = m.x, m.y
            local pm = prev_sq and prev_sq[m.id]
            if pm then
                local jx, jy = mx - pm.x, my - pm.y
                if (jx * jx + jy * jy) <= 225.0 then
                    mx, my = pm.x + jx * kpos, pm.y + jy * kpos
                end
            end
            local dx, dy = mx - px, my - py
            local d2 = dx * dx + dy * dy
            if d2 < r2 then
                local a = alpha_of(math_sqrt(d2), range)
                if a > 2 then
                    local x, y = proj(dx, dy)
                    c:circle(x, y, sz, { 60, 255, 110, a }, { segments = 14, ring = rw })
                end
            end
        end
    end
    if cfg.show_enemies then
        local list, prev = state.hostiles, state.prev_by_id
        local n = math_min(#list, cfg.max_dots)
        local sz_hv, sz_sm = cfg.size_heavy, cfg.size_small
        local rw = math_max(1.6, sz_hv * 0.28)
        for i = 1, n do
            local e = list[i]
            local dx, dy = e.dx, e.dy
            local pv = prev and prev[e.id]
            if pv then
                local jx, jy = e.dx - pv.dx, e.dy - pv.dy
                if (jx * jx + jy * jy) <= 225.0 then
                    dx, dy = pv.dx + jx * kpos - fdx, pv.dy + jy * kpos - fdy
                else dx, dy = e.dx - pdx, e.dy - pdy end
            else dx, dy = e.dx - pdx, e.dy - pdy end
            local rd2 = dx * dx + dy * dy
            if rd2 < r2 then
                local a = alpha_of(math_sqrt(rd2), range)
                if a > 2 then
                    local x, y = proj(dx, dy)
                    if e.ring then c:circle(x, y, sz_hv + 1.0, { 255, 45, 45, a }, { segments = 16, ring = rw })
                    elseif e.hv then c:circle(x, y, sz_hv, { 255, 45, 45, a }, { segments = 14 })
                    else c:circle(x, y, sz_sm, { 255, 65, 65, a }, { segments = 12 }) end
                end
            end
        end
    end
    c:finish()
end

local function esp_d2_cmp(a, b) return a.d2 < b.d2 end

-- Full-screen 3D perspective ESP overlay (180-deg forward hemisphere, near-first priority, XYZ interpolated)
local function draw_esp(sr, cb, pl, scr, aim)
    local c = render.esp
    local cpos = cb.pos
    if not cpos then
        c:begin(); c:finish()
        return
    end
    local fov_deg = (cfg.esp_fov >= 35) and cfg.esp_fov or solve_live_fov(sr, cb, aim)
    local f_len = (scr.h * 0.5) / math_tan(math_rad(clamp(fov_deg, 15, 115, 55) * 0.5))
    local hw, hh = scr.w * 0.5, scr.h * 0.5
    local f3, r3, u3 = cb.f3, cb.r3, cb.u3
    local cx3, cy3, cz3 = cpos.x, cpos.y, cpos.z
    local px, py, pz = pl.x, pl.y, pl.z
    local erange = cfg.esp_range
    local er2 = erange * erange
    local mul = cfg.esp_scale
    local kpos = (state.scan_dt > 0) and clamp((log_clock - state.scan_t) / state.scan_dt, 0, 1, 0) or 0

    -- Strict 180-degree forward hemisphere (depth > 0.6) + screen viewport check
    local function proj3(wx, wy, wz)
        local vx, vy, vz = wx - cx3, wy - cy3, wz - cz3
        local depth = vx * f3.x + vy * f3.y + vz * f3.z
        if depth <= 0.6 then return nil end
        local lx = vx * r3.x + vy * r3.y + vz * r3.z
        local ly = vx * u3.x + vy * u3.y + vz * u3.z
        local sx = hw + (lx / depth) * f_len
        local sy = hh - (ly / depth) * f_len
        if sx < -24 or sx > scr.w + 24 or sy < -24 or sy > scr.h + 24 then return nil end
        return sx, sy, vx * vx + vy * vy + vz * vz
    end

    local function collect_statics(list, zoff, cap)
        local vis = {}
        for i = 1, #list do
            local it = list[i]
            local dx, dy = it.x - px, it.y - py
            if dx * dx + dy * dy <= er2 then
                local sx, sy, d2 = proj3(it.x, it.y, (it.z or pz) + zoff)
                if sx then vis[#vis + 1] = { sx = sx, sy = sy, d2 = d2, it = it } end
            end
        end
        if #vis > 1 then table_sort(vis, esp_d2_cmp) end
        return vis, math_min(#vis, cap)
    end

    c:begin()
    if cfg.esp_statics then
        if cfg.show_structures then
            local vis, n = collect_statics(state.structures, 1.5, 32)
            local sz = cfg.size_struct * mul
            local rw = math_max(2.0, sz * 0.30)
            for i = n, 1, -1 do
                local v = vis[i]
                local a = alpha_of(math_sqrt(v.d2), erange)
                if a > 2 then
                    c:circle(v.sx, v.sy, sz + 1.2, { 10, 10, 14, math_floor(a * 0.65) }, { segments = 16, ring = rw + 1.6 })
                    c:circle(v.sx, v.sy, sz + 1.2, { 255, 55, 55, a }, { segments = 16, ring = rw })
                end
            end
        end
        if cfg.show_samples then
            local vis, n = collect_statics(state.samples, 0.5, 32)
            local sz = cfg.size_sample * mul
            for i = n, 1, -1 do
                local v = vis[i]
                local a = alpha_of(math_sqrt(v.d2), erange)
                if a > 2 then draw_sample_icon(c, v.sx, v.sy, sz, v.it.tier, a) end
            end
        end
        if cfg.show_supplies then
            local vis, n = collect_statics(state.supplies, 0.5, 28)
            local sz = cfg.size_supply * mul
            for i = n, 1, -1 do
                local v = vis[i]
                local a = alpha_of(math_sqrt(v.d2), erange)
                if a > 2 then draw_supply_icon(c, v.sx, v.sy, sz, v.it.kind, a) end
            end
        end
        if cfg.show_treasure then
            local vis, n = collect_statics(state.treasures, 0.5, 20)
            local sz = cfg.size_treasure * mul
            for i = n, 1, -1 do
                local v = vis[i]
                local a = alpha_of(math_sqrt(v.d2), erange)
                if a > 2 then draw_treasure_icon(c, v.sx, v.sy, sz, v.it.kind, a) end
            end
        end
    end

    if cfg.esp_squad and cfg.show_squad then
        local list, prev_sq = state.squad, state.prev_squad
        local sz = cfg.size_squad * mul
        local rw = math_max(1.8, sz * 0.30)
        for i = 1, #list do
            local m = list[i]
            local wx, wy, wz = m.x, m.y, m.z or pz
            local pm = prev_sq and prev_sq[m.id]
            if pm then
                local jx, jy, jz = wx - pm.x, wy - pm.y, wz - pm.z
                if (jx * jx + jy * jy + jz * jz) <= 225.0 then
                    wx, wy, wz = pm.x + jx * kpos, pm.y + jy * kpos, pm.z + jz * kpos
                end
            end
            local dx, dy = wx - px, wy - py
            local d2 = dx * dx + dy * dy
            if d2 < er2 then
                local sx, sy, sd2 = proj3(wx, wy, wz + 1.8)
                if sx then
                    local a = alpha_of(math_sqrt(sd2), erange)
                    if a > 2 then c:circle(sx, sy, sz, { 60, 255, 110, a }, { segments = 14, ring = rw }) end
                end
            end
        end
    end

    if cfg.esp_enemies and cfg.show_enemies then
        local list, prev = state.hostiles, state.prev_by_id
        local vis = {}
        for i = 1, #list do
            local e = list[i]
            local wx, wy, wz = e.x, e.y, e.z or pz
            local pv = prev and prev[e.id]
            if pv and pv.x and pv.y and pv.z then
                local jx, jy, jz = wx - pv.x, wy - pv.y, wz - pv.z
                if (jx * jx + jy * jy + jz * jz) <= 225.0 then
                    wx, wy, wz = pv.x + jx * kpos, pv.y + jy * kpos, pv.z + jz * kpos
                end
            end
            local dx, dy = wx - px, wy - py
            if dx * dx + dy * dy < er2 then
                local sx, sy, d2 = proj3(wx, wy, wz + (e.hv and 2.6 or 1.5))
                if sx then vis[#vis + 1] = { sx = sx, sy = sy, d2 = d2, e = e } end
            end
        end
        if #vis > 1 then table_sort(vis, esp_d2_cmp) end
        local sz_hv, sz_sm = cfg.size_heavy * mul, cfg.size_small * mul
        local rw = math_max(1.8, sz_hv * 0.28)
        for i = math_min(#vis, cfg.max_dots), 1, -1 do
            local v = vis[i]
            local e = v.e
            local a = alpha_of(math_sqrt(v.d2), erange)
            if a > 2 then
                if e.ring then c:circle(v.sx, v.sy, sz_hv + 1.0, { 255, 45, 45, a }, { segments = 16, ring = rw })
                elseif e.hv then c:circle(v.sx, v.sy, sz_hv, { 255, 45, 45, a }, { segments = 14 })
                else c:circle(v.sx, v.sy, sz_sm, { 255, 65, 65, a }, { segments = 12 }) end
            end
        end
    end
    c:finish()
end

-- ---------------------------------------------------------------------------
-- High-freedom ModOptionsMenu + MDL3 settings & main frame loop
-- ---------------------------------------------------------------------------
local MENU_SPEC = {
    -- ESP & Map-open integration
    { key = 'esp_mode',      type = 'choice', label = '屏幕透视 ESP 模式',
      choices = { '仅开地图时显示(并关雷达)', '始终开启(与雷达同显)', '关闭 ESP' }, default = 1,
      desc = '模式1：按地图键时隐藏雷达，直接在屏幕3D位置标出敌方/物资/样本/虫洞。' },
    { key = 'map_key',       type = 'choice', label = '打开地图/ESP 快捷键',
      choices = { 'Tab', 'M', 'CapsLock', 'F3', 'F4' }, default = 1,
      desc = '与游戏内地图键一致，或改用独立键避免任何按键冲突。' },
    { key = 'map_key_mode',  type = 'choice', label = '地图键触发方式',
      choices = { '点按切换 (Toggle)', '长按开启 (Hold)', '双击切换 (防单按误触)' }, default = 1,
      desc = '点按模式内置扎针防误触与战斗自动纠偏；长按/双击可彻底避免与单按Tab冲突。' },
    { key = 'stim_guard_mode', type = 'choice', label = '扎针后摇防误触 (V+Tab)',
      choices = { '按键 + 针数减少双检测(推荐)', '仅检测针数减少(支持鼠标侧键)', '仅检测扎针按键', '关闭防误触' }, default = 1,
      desc = '扎针后在保护窗口内按 Tab 取消后摇时，不会误切换为 ESP。' },
    { key = 'stim_key',      type = 'choice', label = '扎针快捷键 (按键检测用)',
      choices = { 'V', '4', 'C', 'G', 'X' }, default = 1,
      desc = '若你用鼠标侧键扎针，双检测/针数检测模式会自动通过 HD2Data 针剂减少识别。' },
    { key = 'stim_guard_ms', type = 'slider', label = '扎针防误触窗口 (毫秒)', min = 0, max = 3000, step = 100, default = 1200,
      desc = '扎针后多少毫秒内忽略开图 Tab 切换（默认1200ms，刚好覆盖扎针取消后摇窗口）。' },
    { key = 'sprint_key',    type = 'choice', label = '奔跑自动关图按键',
      choices = { 'Left Shift', 'Right Shift', 'Left Alt', '禁用奔跑关图 (默认)' }, default = 4,
      desc = '默认关闭；若需要按住奔跑键同步关闭 ESP，可按习惯选择对应按键。' },
    { key = 'map_auto_sync', type = 'toggle', label = '开火/举镜自动退出 ESP 纠偏', default = true,
      desc = '检测到真实开火、举镜瞄准（或开启奔跑关图后按奔跑）时自动切回雷达，防止不同步。' },
    { key = 'esp_range',     type = 'slider', label = 'ESP 最大距离 (米)',   min = 30,   max = 350, step = 10,   default = 150,
      desc = '屏幕 3D 透视标记的最远显示距离（优先显示前方 180° 视角内更近的目标）。' },
    { key = 'esp_fov',       type = 'slider', label = 'ESP 垂直 FOV (0=自动)', min = 0,  max = 95,  step = 1,    default = 0,
      desc = '0 自动读取游戏设置并启用动态 FOV 跟踪；手动填 35-95 则锁定固定 FOV。' },
    { key = 'esp_dynamic_fov', type = 'toggle', label = '实时动态 FOV 跟踪 (跑步/载具/举镜)', default = true,
      desc = '在 ESP FOV=0 时，通过引擎实时准星投影反解当前动态 FOV，自动适配奔跑、开车和瞄准缩放。' },
    { key = 'esp_scale',     type = 'slider', label = 'ESP 图标整体倍率',    min = 0.5,  max = 2.5, step = 0.05, default = 1.15,
      desc = '统一放大或缩小屏幕 ESP 图标尺寸。' },
    { key = 'esp_enemies',   type = 'toggle', label = 'ESP 显示敌人',        default = true,
      desc = '全红显示：大红点=大型敌人 / 小红点=普通敌人 / 红圈=飞行战舰。' },
    { key = 'esp_statics',   type = 'toggle', label = 'ESP 显示物资/样本/虫洞', default = true,
      desc = '红环=虫洞建筑 / 绿橙紫▼=普稀超样本 / 蓝▲●✚=弹药投掷物药品 / 金■●◆=超币勋章申领点。' },
    { key = 'esp_squad',     type = 'toggle', label = 'ESP 显示队友',        default = true,
      desc = '绿色空心圈=队友位置。' },
    -- Performance & refresh controls
    { key = 'render_fps',    type = 'slider', label = '渲染刷新帧率 (0=不限)', min = 0,  max = 144, step = 15,   default = 60,
      desc = '控制雷达与 ESP 画面重绘帧率；60 FPS 兼顾丝滑与低开销，0 为跟随游戏满帧。' },
    { key = 'interval',      type = 'slider', label = '敌人扫描间隔 (毫秒)',  min = 40,  max = 250, step = 10,   default = 100,
      desc = '敌人数据拉取周期（默认100ms=10Hz，中间自动60帧插值）。' },
    { key = 'static_batch',  type = 'slider', label = '非敌分帧扫描数/帧',    min = 1,   max = 16,  step = 1,    default = 4,
      desc = '每帧仅扫描少量物资/虫洞哈希，值越小单帧越不掉帧（推荐 3-6）。' },
    { key = 'max_dots',      type = 'slider', label = '最大敌人数上限',       min = 12,  max = 96,  step = 4,    default = 48 },
    -- Radar geometry & live position preview
    { key = 'preview_radar', type = 'toggle', label = '雷达位置实时预览 (调位置时开启)', default = false,
      desc = '开启后在飞船/菜单界面直接显示雷达与示例图标，拖动下方位置/缩放/大小滑块可实时预览，重启自动关闭。' },
    { key = 'range',         type = 'slider', label = '雷达探测半径 (米)',    min = 30,  max = 300, step = 10,   default = 100 },
    { key = 'scale',         type = 'slider', label = '雷达圆盘缩放',         min = 0.4, max = 2.5, step = 0.05, default = 1.0 },
    { key = 'cx_frac',       type = 'slider', label = '雷达水平位置 (左-右)', min = 0.05, max = 0.95, step = 0.01, default = 0.50 },
    { key = 'cy_frac',       type = 'slider', label = '雷达垂直位置 (距底部)', min = 0.05, max = 0.95, step = 0.01, default = 0.22 },
    { key = 'tilt',          type = 'slider', label = '雷达倾角 (扁平度)',    min = 0.25, max = 1.00, step = 0.05, default = 0.65 },
    { key = 'persp',         type = 'slider', label = '雷达远近透视强度',     min = 0.00, max = 0.50, step = 0.05, default = 0.00 },
    { key = 'fade_start',    type = 'slider', label = '边缘淡出起始距离比例', min = 0.00, max = 0.90, step = 0.05, default = 0.50,
      desc = '0.50 表示超过半径 50% 后开始渐隐，到达边缘 100% 时透明度正好平滑归零（不突兀消失）。' },
    { key = 'fade_curve',    type = 'slider', label = '边缘透明度衰减曲线指数', min = 0.40, max = 4.00, step = 0.10, default = 1.60,
      desc = '1.0=线性平滑归零；>1(推荐1.5~2.5)=越靠近边缘越柔和缓出；<1=外圈偏亮、贴边加速淡出（可开预览实时观察）。' },
    { key = 'show_north',    type = 'toggle', label = '显示 0° 正北方向标',   default = true,
      desc = '外缘蓝白箭头指示世界 0° 正北方向。' },
    { key = 'menu_hide',     type = 'toggle', label = '打开系统菜单自动隐藏', default = true },
    -- Layer toggles with explicit legend
    { key = 'show_enemies',    type = 'toggle', label = '显示敌人 [大红点/小红点/红圈]', default = true,
      desc = '图例：全红显示，大红点=大型敌人｜小红点=普通敌人｜红圈=飞行战舰。' },
    { key = 'show_structures', type = 'toggle', label = '显示建筑与虫洞 [红空心环]', default = true,
      desc = '图例：静止红空心环=虫洞/机器人工厂/着陆光能战舰/敌方炮塔/孢子菇/飞龙巢（摧毁后消失）。' },
    { key = 'show_samples',    type = 'toggle', label = '显示样品 [绿普通/橙稀有/紫超级]', default = true,
      desc = '图例：倒三角▼ 绿色=普通样品｜橙色=稀有样品｜紫色=超级样品。' },
    { key = 'show_supplies',   type = 'toggle', label = '显示物资 [▲弹药/●投掷物/✚药品]', default = true,
      desc = '图例：蓝色正三角▲=弹药｜蓝色实心圆●=投掷物｜蓝色十字✚=药品。' },
    { key = 'show_squad',      type = 'toggle', label = '显示队友 [绿色空心圈]', default = true,
      desc = '图例：绿色空心圈=友方队友位置。' },
    { key = 'show_treasure',   type = 'toggle', label = '显示货币 [■超币/●勋章/◆申领点]', default = false,
      desc = '图例：金色方块■=超级货币｜金色圆形●=勋章｜金色菱形◆=申领点。' },
    -- Per-type icon size sliders
    { key = 'size_player',   type = 'slider', label = '图标大小：玩家中心绿点', min = 2, max = 16, step = 0.5, default = 6 },
    { key = 'size_heavy',    type = 'slider', label = '图标大小：大型敌人(大红点)', min = 2, max = 16, step = 0.5, default = 6.5 },
    { key = 'size_small',    type = 'slider', label = '图标大小：普通敌人(小红点)', min = 2, max = 14, step = 0.5, default = 4.5 },
    { key = 'size_struct',   type = 'slider', label = '图标大小：虫洞建筑(红环)', min = 3, max = 18, step = 0.5, default = 7.0 },
    { key = 'size_sample',   type = 'slider', label = '图标大小：样品(绿橙紫▼)', min = 2, max = 14, step = 0.5, default = 5.5 },
    { key = 'size_supply',   type = 'slider', label = '图标大小：物资(蓝▲●✚)', min = 2, max = 14, step = 0.5, default = 5.5 },
    { key = 'size_squad',    type = 'slider', label = '图标大小：队友(绿圈)', min = 2, max = 14, step = 0.5, default = 5.0 },
    { key = 'size_treasure', type = 'slider', label = '图标大小：货币(金■●◆)', min = 2, max = 16, step = 0.5, default = 6.0 },
}

local menu_owner, menu_state, menu_reg, menu_restore_blocked, next_menu_poll = nil, nil, {}, {}, 0
local active_ctx_settings = nil
local preview_was_on = false
local MENU_SPEC_BY_ID = {}
for i = 1, #MENU_SPEC do MENU_SPEC_BY_ID['liberty_radar_v2.' .. MENU_SPEC[i].key] = MENU_SPEC[i] end

local function find_menu_state(api)
    if type(debug) ~= 'table' or type(debug.getupvalue) ~= 'function' then return nil end
    local fns = { api.get, api.set, api.register_option }
    for fi = 1, #fns do
        local fn = fns[fi]
        if type(fn) == 'function' then
            for i = 1, 24 do
                local name, val = debug.getupvalue(fn, i)
                if name == nil then break end
                if name == 'state' and type(val) == 'table' and type(val.pending) == 'table' then
                    return val
                end
            end
        end
    end
    return nil
end

local function effective_preview_cfg()
    local pending = menu_state and menu_state.pending
    if type(pending) ~= 'table' or next(pending) == nil then return cfg end
    local out = nil
    for id, raw in pairs(pending) do
        local row = MENU_SPEC_BY_ID[id]
        if row then
            local k = row.key
            local b = CFG_BOUNDS[k]
            local val = nil
            if b then
                if type(raw) == 'number' and finite(raw) then
                    val = clamp(raw, b[1], b[2], cfg[k])
                    if b[3] then val = math_floor(val + 0.5) end
                end
            elseif type(DEFAULT_CFG[k]) == 'boolean' and type(raw) == 'boolean' then
                val = raw
            end
            if val ~= nil and val ~= cfg[k] then
                if not out then
                    out = {}
                    for ck, cv in pairs(cfg) do out[ck] = cv end
                end
                out[k] = val
            end
        end
    end
    return out or cfg
end

local function on_cfg_changed(k, v)
    local prev_int = cfg.interval
    apply_cfg_value(k, v)
    if k ~= 'preview_radar' then
        cfg_saved_keys[k] = true
        cfg_dirty = true
        cfg_due = log_clock + 0.5
        if active_ctx_settings and type(cfg[k]) == 'boolean' then
            active_ctx_settings[k] = cfg[k]
        end
    end
    state.next_scan = 0
    state.slice_dirty = true
    state.next_rebuild = 0
    render.next_draw = 0
    if k == 'interval' and cfg.interval ~= prev_int and state.hub_ref and type(state.hub_ref.set_rate) == 'function' then
        local hz = math_floor(clamp(1000 / cfg.interval, 5, 25, 10) + 0.5)
        call(state.hub_ref.set_rate, 'entities', hz, OWNER)
    end
end

local function menu_step()
    local MM = rawget(_G, 'ModOptionsMenu')
    if type(MM) ~= 'table' or type(MM.register_option) ~= 'function' or type(MM.get) ~= 'function' then return end
    if menu_owner ~= MM then
        menu_owner, menu_state, menu_reg, menu_restore_blocked, next_menu_poll = MM, find_menu_state(MM), {}, {}, 0
    end
    if log_clock < next_menu_poll then return end
    next_menu_poll = log_clock + 0.5
    for i = 1, #MENU_SPEC do
        local row = MENU_SPEC[i]
        local id = 'liberty_radar_v2.' .. row.key
        if not menu_reg[id] then
            local ok, res = pcall(MM.register_option, id, {
                mod = 'Liberty Radar',
                mod_id = 'liberty_radar_v2',
                type = row.type,
                label = row.label,
                description = row.desc or '',
                default = row.default,
                min = row.min,
                max = row.max,
                step = row.step,
                choices = row.choices,
            })
            menu_reg[id] = ok and res == true
            if menu_reg[id] then
                if row.key == 'preview_radar' then
                    if type(MM.set) == 'function' then pcall(MM.set, id, false) end
                    cfg.preview_radar = false
                elseif cfg_saved_keys[row.key] then
                    if type(MM.set) == 'function' then
                        local sok, acc = pcall(MM.set, id, cfg[row.key])
                        if not sok or acc == false then menu_restore_blocked[id] = true end
                    end
                else
                    local gok, gval = pcall(MM.get, id)
                    if gok and gval ~= nil and gval ~= cfg[row.key] then
                        apply_cfg_value(row.key, gval)
                        cfg_saved_keys[row.key] = true
                        cfg_dirty = true
                        cfg_due = log_clock + 1.0
                    end
                end
                if type(MM.on_change) == 'function' then
                    local k, oid = row.key, id
                    pcall(MM.on_change, id, function(val)
                        menu_restore_blocked[oid] = nil
                        next_menu_poll = 0
                        on_cfg_changed(k, val)
                    end)
                end
            end
        end
        if menu_reg[id] and not menu_restore_blocked[id] then
            local ok, val = pcall(MM.get, id)
            if ok and val ~= nil and val ~= cfg[row.key] then on_cfg_changed(row.key, val) end
        end
    end
end

local function cursor_open(sr)
    if not cfg.menu_hide or not sr then return false end
    local fn = method(sr.Window, 'show_cursor')
    return fn and call(fn) == true or false
end

local function in_active_mission(D, sr, mw)
    if not mw then
        leave_mission('no_world')
        return false
    end
    local raw_hub = rawget(_G, 'HD2Data')
    if type(raw_hub) == 'table' then
        -- Strict permission gate when HD2Data is installed (prevents ship false-positives)
        if not D then
            leave_mission('hub_not_ready')
            return false
        end
        local m = call(D.mission)
        if type(m) ~= 'table' or m.in_mission ~= true then
            leave_mission('ship_or_menu')
            return false
        end
        if not state.in_mission_active or state.epoch ~= m.epoch or state.mission_world ~= mw then
            if destroy_canvases then destroy_canvases() end
            reset_mission_data(m.epoch, mw)
            state.in_mission_active = true
            log_msg('MISSION_ENTER epoch=%s', tostring(m.epoch))
        end
        return true
    end
    -- No HD2Data installed at all: require non-ship world check (presence of enemies or structures)
    leave_mission('no_hub')
    return false
end

local function need_enemy_scan()
    return cfg.show_enemies or (cfg.esp_mode ~= 3 and cfg.esp_enemies)
end

local function tick_frame(dt)
    log_clock = log_clock + clamp(dt, 0.001, 0.25, 1 / 60)
    menu_step()
    cfg_save(false)

    -- Live radar position preview (works on ship, in ESC/MDL3 menu, or in mission)
    local c_eff = effective_preview_cfg()
    if c_eff.preview_radar == true then
        preview_was_on = true
        if ensure_canvases() then
            set_visibility(true, false)
            local scr = call(method(render.bg, 'screen'), render.bg)
            if type(scr) == 'table' and finite(scr.w) and finite(scr.h) then
                draw_radar_preview(scr, c_eff)
            end
        end
        return
    elseif preview_was_on then
        preview_was_on = false
        if not state.in_mission_active then destroy_canvases() else render.bg_key = nil; render.next_draw = 0 end
    end

    local sr = get_sr()
    local mw = get_main_world(sr)
    local D = hub_api()
    if D then ensure_hub_subs(D) elseif state.hub_ref then clear_subs() end

    if not in_active_mission(D, sr, mw) then return end
    if state.warm_at and (log_clock - state.warm_at) < 3.0 then set_visibility(false, false); return end

    local pl = resolve_player_pos(D, sr, mw)
    if not pl or pl.z >= 150 then
        input.map_open = false
        input.last_stims = nil
        set_visibility(false, false)
        return
    end
    if pl.alive == false then
        input.map_open = false
        input.last_stims = nil
    end

    local aim = D and call(D.aim) or nil
    local map_open = update_map_key(sr, pl, aim)
    local want_radar, want_esp
    if cfg.esp_mode == 1 then
        want_radar = not map_open
        want_esp = map_open
    elseif cfg.esp_mode == 2 then
        want_radar, want_esp = true, true
    else
        want_radar, want_esp = true, false
    end

    -- Hide when ESC/system menu is open (but do NOT hide when player intentionally opened map for ESP)
    if not map_open and cursor_open(sr) then set_visibility(false, false); return end

    local qrange = max_query_range()

    -- Smooth time-sliced static scan every frame (small fixed budget, zero spikes)
    step_static_slice(sr, mw, pl, qrange)

    -- Periodic enemy & squad scan (default 10Hz; skipped entirely if enemy layers are disabled)
    if log_clock >= state.next_scan then
        local prev_t = state.scan_t
        state.scan_dt = clamp((prev_t > 0) and (log_clock - prev_t) or (cfg.interval / 1000), 0.03, 0.5, 0.1)
        state.scan_t = log_clock
        state.next_scan = log_clock + (cfg.interval / 1000)
        state.pl_prev = state.pl_cur
        state.pl_cur = pl
        state.prev_by_id = state.cur_by_id

        if need_enemy_scan() or cfg.show_structures then
            local hostiles, turrets = scan_enemies(D, sr, mw, pl, qrange)
            state.hostiles = hostiles
            state.hub_turrets = turrets
            local cur_map = {}
            for i = 1, #hostiles do
                local e = hostiles[i]
                cur_map[e.id] = { x = e.x, y = e.y, z = e.z, dx = e.dx, dy = e.dy, d = e.d }
            end
            state.cur_by_id = cur_map
        else
            state.hostiles, state.hub_turrets, state.cur_by_id = {}, {}, {}
        end
        scan_squad(D, pl, qrange)
    end

    if not ensure_canvases() then return end
    set_visibility(want_radar, want_esp)

    -- Render cadence throttle (configurable FPS; 0 = unlimited; bypassed immediately on mode toggle)
    if cfg.render_fps > 0 and log_clock < render.next_draw then return end
    if cfg.render_fps > 0 then render.next_draw = log_clock + (1.0 / cfg.render_fps) end

    local cb = read_camera(sr, aim)
    if not cb then set_visibility(false, false); return end
    if cfg.esp_mode ~= 3 and cfg.esp_fov < 35 and cfg.esp_dynamic_fov then
        solve_live_fov(sr, cb, aim)
    end

    local scr = call(method(render.bg, 'screen'), render.bg)
    if type(scr) ~= 'table' or not finite(scr.w) or not finite(scr.h) then return end

    if want_radar then
        local cx, cy = scr.w * cfg.cx_frac, scr.h * (1 - cfg.cy_frac)
        local R = 132 * cfg.scale
        rebuild_bg(scr, cx, cy)
        draw_radar(cb, pl, cx, cy, R, cfg.range)
    end
    if want_esp then
        draw_esp(sr, cb, pl, scr, aim)
    end
end

-- ---------------------------------------------------------------------------
-- MDL3.6 addon lifecycle & export table (with complete icon legend)
-- ---------------------------------------------------------------------------
local active, err_streak, retry_at, next_err_log = false, 0, 0, 0

local CORE_KEYS = {
    'preview_radar',
    'show_enemies', 'show_structures', 'show_samples', 'show_supplies',
    'show_squad', 'show_treasure', 'show_north', 'menu_hide', 'map_auto_sync',
    'esp_enemies', 'esp_statics', 'esp_squad', 'esp_dynamic_fov',
}

local function sync_mdl_settings(ctx)
    local s = type(ctx) == 'table' and ctx.settings or nil
    active_ctx_settings = (type(s) == 'table') and s or nil
    if not active_ctx_settings then return end
    for i = 1, #CORE_KEYS do
        local k = CORE_KEYS[i]
        if k == 'preview_radar' then
            active_ctx_settings[k] = false
            cfg.preview_radar = false
        elseif cfg_saved_keys[k] then
            -- Restore our persisted setting into MDL3 ctx.settings (never clobber saved values)
            active_ctx_settings[k] = cfg[k]
        elseif type(active_ctx_settings[k]) == 'boolean' then
            cfg[k] = active_ctx_settings[k]
        end
    end
end

local function stop_mod(do_save)
    active = false
    preview_was_on = false
    if do_save then cfg_save(true) end
    if state.hub_ref and type(state.hub_ref.set_rate) == 'function' then
        call(state.hub_ref.set_rate, 'entities', nil, OWNER)
    end
    clear_subs()
    destroy_canvases()
    reset_mission_data(nil)
    cam.world = nil
    active_ctx_settings = nil
    menu_owner, menu_state, menu_reg, menu_restore_blocked = nil, nil, {}, {}
end

return {
    name = 'Liberty Radar',
    version = VERSION,
    author = 'Liberty Radar (MDL3.6)',
    description = '无框悬浮俯视雷达 + 开地图自动切换全屏 3D ESP（零内存偏移，Z轴插值，前方180°近距优先，支持位置实时预览与设置持久化）。',
    options = {
        { key = 'legend_1',        type = 'text',   label = '【玩家/队友】绿色圆点=自己 ｜ 绿色空心圈=队友 ｜ 蓝白箭头=0°正北', default = '' },
        { key = 'legend_2',        type = 'text',   label = '【敌人(全红)】大红点=大型敌人 ｜ 小红点=普通敌人 ｜ 红圈=飞行战舰', default = '' },
        { key = 'legend_3',        type = 'text',   label = '【建筑】静止红空心环=虫洞/工厂/着陆战舰/炮塔（摧毁自动消失）', default = '' },
        { key = 'legend_4',        type = 'text',   label = '【样品▼】绿色=普通样品 ｜ 橙色=稀有样品 ｜ 紫色=超级样品', default = '' },
        { key = 'legend_5',        type = 'text',   label = '【物资/货币】蓝▲弹药/●投掷物/✚药品 ｜ 金■超币/●勋章/◆申领点', default = '' },
        { key = 'preview_radar',   type = 'toggle', label = '雷达位置实时预览 (飞船/菜单可见)', default = false },
        { key = 'show_enemies',    type = 'toggle', label = '显示敌人 [大红点/小红点/红圈]', default = true },
        { key = 'show_structures', type = 'toggle', label = '显示建筑与虫洞 [红空心环]', default = true },
        { key = 'show_samples',    type = 'toggle', label = '显示样品 [绿普通/橙稀有/紫超级]', default = true },
        { key = 'show_supplies',   type = 'toggle', label = '显示物资 [▲弹药/●投掷物/✚药品]', default = true },
        { key = 'show_squad',      type = 'toggle', label = '显示队友 [绿色空心圈]', default = true },
        { key = 'show_treasure',   type = 'toggle', label = '显示货币 [■超币/●勋章/◆申领点]', default = false },
        { key = 'show_north',      type = 'toggle', label = '显示 0° 正北方向标 [蓝白箭头]', default = true },
        { key = 'esp_enemies',     type = 'toggle', label = '屏幕 ESP：显示敌人', default = true },
        { key = 'esp_statics',     type = 'toggle', label = '屏幕 ESP：显示物资/样品/虫洞', default = true },
        { key = 'esp_squad',       type = 'toggle', label = '屏幕 ESP：显示队友', default = true },
        { key = 'map_auto_sync',   type = 'toggle', label = '开火/举镜自动退出 ESP 纠偏', default = true },
        { key = 'menu_hide',       type = 'toggle', label = '打开系统菜单时自动隐藏', default = true },
        { key = 'tip_more',        type = 'text',   label = '更多项（位置/缩放/奔跑关图/扎针窗口/ESP/帧率/各图标大小）见 Mod Options Menu', default = '' },
    },
    on_enable = function(ctx)
        stop_mod(false)
        cfg_loaded = false
        cfg_load()
        sync_mdl_settings(ctx)
        err_streak, retry_at, next_err_log = 0, 0, 0
        active = true
        log_msg('ENABLED v%s (HD2Data ready=%s)', VERSION, tostring(hub_api() ~= nil))
    end,
    on_setting = function(ctx, key, value)
        if DEFAULT_CFG[key] ~= nil then
            if type(ctx) == 'table' and type(ctx.settings) == 'table' and type(value) == 'boolean' then
                ctx.settings[key] = value
                active_ctx_settings = ctx.settings
            end
            on_cfg_changed(key, value)
            if menu_owner and type(menu_owner.set) == 'function' then
                pcall(menu_owner.set, 'liberty_radar_v2.' .. key, cfg[key])
            end
        end
    end,
    on_update = function(ctx, dt)
        if not active then return end
        if log_clock < retry_at then
            log_clock = log_clock + clamp(dt, 0.001, 0.25, 1 / 60)
            return
        end
        local ok, err = pcall(tick_frame, dt)
        if ok then
            err_streak = 0
        else
            err_streak = err_streak + 1
            set_visibility(false, false)
            if err_streak >= 3 then destroy_canvases() end
            retry_at = log_clock + math_min(8.0, 0.5 * (2 ^ math_min(err_streak - 1, 4)))
            if log_clock >= next_err_log then
                next_err_log = log_clock + 5.0
                log_msg('FRAME ERROR streak=%d: %s', err_streak, tostring(err))
            end
        end
    end,
    on_disable = function()
        stop_mod(true)
        log_msg('DISABLED')
    end,
}
