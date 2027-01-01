_addon.name = 'MuleLogger'
_addon.author = 'Shadowhammer'
_addon.version = '2.66.0'
_addon.language = 'english'
_addon.commands = {'mulelogger', 'ml'}

-- MuleLogger logs into a row of characters from the character-select
-- screen, one after another, asks GardenHelper whether each needs
-- anything (//gh duecheck), runs its pass (//gh full) when it does,
-- RoE / Unity chat, inventory (//gh inv auto), then logs out. Everything
-- is keypresses (setkey) and commands; there is no Lua call between the
-- addons - MuleLogger watches chat for GardenHelper's result lines
-- (DueCheckResult, EnterGardenResult, InvResult, "pass complete").
--
-- Needs GardenHelper loaded. RoE objectives and the Unity chat line are
-- GardenHelper's (//gh roe auto, Set_RoE.lua) - no RoE addon needed.
--
-- Start from the character-select screen with the cursor one row above
-- the first mule (each mule starts with Down, Enter, Enter).

require('logger')
require('coroutine')
local res = require('resources')
-- Aliased to winconfig because this addon's own table is called config.
-- data/settings.xml holds one section per character (plus <global>).
local winconfig = require('config')

local MOG_GARDEN_ZONE_ID = 280

-- Port zones with a Mog Dinghy (San d'Oria, Bastok, Windurst).
local PORT_ZONE_IDS = {[232] = true, [236] = true, [240] = true}

-- Zones a mule can normally log in to: the Mog Garden and every district
-- that can hold a Mog House (a Mog House shares its city's zone id).
-- Anywhere else adds unusual_zone_extra_logout_wait_seconds to the max wait
-- for the logout to go through.
local KNOWN_ZONE_IDS = {
    [50] = true,                    -- Aht Urhgan Whitegate (confirmed)
    [230] = true,                   -- Southern San d'Oria
    [231] = true,                   -- Northern San d'Oria
    [232] = true,                   -- Port San d'Oria (confirmed)
    [234] = true,                   -- Bastok Mines (confirmed)
    [235] = true,                   -- Bastok Markets
    [236] = true,                   -- Port Bastok
    [238] = true,                   -- Windurst Waters
    [239] = true,                   -- Windurst Walls
    [240] = true,                   -- Port Windurst
    [241] = true,                   -- Windurst Woods (confirmed)
    [243] = true,                   -- Ru'Lude Gardens
    [244] = true,                   -- Upper Jeuno (confirmed)
    [245] = true,                   -- Lower Jeuno
    [246] = true,                   -- Port Jeuno
    [256] = true,                   -- Western Adoulin (confirmed)
    [257] = true,                   -- Eastern Adoulin
    [MOG_GARDEN_ZONE_ID] = true      -- Mog Garden
}

local config = {
    mule_count = 16,               -- default number of characters to cycle through

    -- The zone is checked zone_check_wait_seconds after login; the rest of
    -- login_wait_seconds (a cap on polling for the Green Thumb Moogle) is
    -- only spent when the zone is the Mog Garden.
    zone_check_wait_seconds = 10,
    login_wait_seconds = 55,
    furrow_poll_interval_seconds = 1,
    furrow_poll_settle_seconds = 5,
    duecheck_timeout_seconds = 90, -- max wait for DueCheckResult (GardenHelper does its arrival wait first)
    busy_retry_wait_seconds = 5,   -- GardenHelper answered "already running": wait this long and resend
    busy_retry_max = 12,           -- ...up to this many times
    pass_timeout_seconds = 1500,   -- max wait for "pass complete" (the book trip and inv run inside //gh full)
    post_pass_buffer_seconds = 3,  -- small buffer after the pass completes (or is skipped), before logging out
    -- Wait after the character has actually logged out (not after typing
    -- /logout) before the first character-select key. There is no API for
    -- "character select is ready", so this is a tuned constant; the
    -- repeat-login guard (max_consecutive_repeat_logins) catches the rest.
    post_logout_wait_seconds = 30,  -- 20 -> 30 in v2.38.0 (Mark: 10s more before character select)
    -- /logout must actually log out before any key is pressed (a key sent
    -- while still in game lands in whatever menu is open - e.g. a Delivery
    -- Box that opened late). Max wait for it, then stop.
    logout_confirm_timeout_seconds = 20,
    -- /logout refused ("You cannot use that command...", a menu open):
    -- press Escape this many times, then /logout again (up to logout_retries).
    logout_escape_presses = 3,
    logout_retries = 2,
    -- "You cannot use that command at this time." = the game is not ready
    -- to log out yet (the character is still loading - seen when a cursor
    -- miss logged straight back out ~10s after login, 2026-09-29/30). Not
    -- a menu, so no Escape: wait logout_not_ready_retry_seconds and
    -- /logout again, for up to logout_not_ready_max_seconds in all (these
    -- tries don't use up logout_retries).
    logout_not_ready_retry_seconds = 5,
    logout_not_ready_max_seconds = 90,
    -- Never /logout sooner than this after the latest login / zone-in
    -- (the login messages have to finish first).
    logout_min_seconds_after_login = 30,
    -- Slowdown guard: logging out and back in gets slower the longer the
    -- game client has been running (2026-09-29/30 logs: ~40s per switch
    -- after a fresh start, ~50s four hours later, then a cursor miss).
    -- Every switch measures /logout -> logged out and YES -> logged in;
    -- the fastest of each since the addon was loaded is the baseline. How
    -- far the average of the last slowdown_sample_count is above it,
    -- x slowdown_wait_factor, is added to the post-logout wait - so the
    -- wait grows with the game BEFORE a key gets dropped.
    slowdown_wait_factor = 2,
    slowdown_sample_count = 3,
    -- Hard cap on the whole post-logout wait (base + cursor misses +
    -- slowdown).
    max_post_logout_wait_seconds = 70,
    -- v2.43.0: character-select "ready" from the game's own frames. Windower
    -- shows addons no packets or cursor position on the character-select
    -- screen, but the 'prerender' event still fires every frame: loading
    -- shows up as frame stalls (a frame taking over charselect_stall_seconds),
    -- and once the screen is drawn the frames run steadily. Every logout
    -- now measures when the frames became steady (log line "frames steady
    -- at Ns"). charselect_use_frames = true: the first key goes once the
    -- frames have been steady for charselect_steady_seconds (never before
    -- charselect_min_seconds, never after the normal wait). false = only
    -- measure (compare with the normal wait first).
    charselect_use_frames = false,
    charselect_stall_seconds = 0.25,
    charselect_steady_seconds = 4,
    charselect_min_seconds = 10,
    -- v2.44.0: the v2.43.0 measure said "steady at 0.0s, 0 stalls" every
    -- time - the screen loads without any frame over 0.25s. Each logout now
    -- writes a per-second timeline (frames, slowest frame, Windower's
    -- get_info() fields that changed) to data/charselect.log, to find what
    -- really changes when the screen is ready. Measuring only.
    charselect_probe = true,
    -- v2.45.0 (Mark): tools/charselect_watch.py watches the game window's
    -- pixels and answers "ready" through data/charselect_ready.txt (or type
    -- //ml charselect ready yourself). 'measure' = only log when it said
    -- ready; 'use' = the first key goes charselect_screen_settle_seconds
    -- after it (never before charselect_screen_min_seconds, never after the
    -- normal wait - no answer = the normal wait); 'off' = ignore it.
    -- v2.49.0 (Mark): 'measure' -> 'use' (ready at ~6-8s vs the 70s wait).
    charselect_screen = 'use',
    charselect_screen_settle_seconds = 1,
    charselect_screen_min_seconds = 3,
    -- v2.47.0 (Mark): ML starts tools/charselect_watch.py by itself (no
    -- window) at a logout when it isn't running (its heartbeat file
    -- data/charselect_watch_alive.txt is older than 10s). It closes itself
    -- a minute after the last FFXI window. charselect_watch_command = the
    -- Python launcher that runs it without a console ('pyw', or 'pythonw');
    -- charselect_watch_args = extra options (e.g. '--window 1').
    charselect_watch_autostart = true,
    -- v2.48.0 (Mark: the game crashes during long //ml smart runs). pol.exe
    -- is a 32-bit program: 2 GB of address space (4 GB if Large Address
    -- Aware). It grows a little with every character login (~2 MB each,
    -- GardenHelper memory report), and the crash is it running out
    -- ("not enough memory" in the console). At every logout ML reads
    -- pol.exe's virtual size (GardenHelper's memcheck_pol.vbs, no window)
    -- and logs it; at pol_memory_stop_mb it stops the run AT CHARACTER
    -- SELECT (nothing half done) and asks you to restart the game.
    -- Readings over 2100 MB = Large Address Aware: the limits move up 2048.
    pol_memory_guard = true,
    pol_memory_warn_mb = 1800,
    pol_memory_stop_mb = 1900,
    -- v2.53.0 (Mark: "get rid of the stop, let it keep running till
    -- crash"): false = never stop the run; past pol_memory_stop_mb it only
    -- logs a warning. true = stop at character select as in v2.48.0.
    pol_memory_stop_run = false,
    -- v2.50.0 (Mark: overnight runs log in/out slower and slower). Lean
    -- mode: when a run starts (state.running), ML reads which addons are
    -- loaded (//lua memory's list in console.log) and unloads every one
    -- not in lean_keep - each addon left loaded sees every packet and
    -- draws every frame, and enemybar even reloads itself at every logout.
    -- lean_end_delay_seconds after the run ends they are loaded back (the
    -- same list, read from data/lean_state.lua, so a //lua r mulelogger
    -- in between still restores them). lean_drawdistance = draw distance
    -- during the run (nil = leave it), lean_drawdistance_restore = after.
    -- //ml lean [status|off|on]. lean_mode = false = off.
    lean_mode = true,
    lean_keep = {'MuleLogger', 'GardenHelper', 'findAll', 'FastCS', 'SetTarget', 'ConsoleBG', 'Logger', 'timestamp', 'Silence', 'Bridge'},
    lean_drawdistance = 1,
    lean_drawdistance_restore = 10,
    lean_end_delay_seconds = 60,
    charselect_watch_command = 'pyw',
    charselect_watch_args = '',
    -- Record login credit this long after a login/zone-in event (lets the
    -- config library switch to the new character first).
    login_record_delay_seconds = 10,
    smart_announce_wait_seconds = 5, -- pause after //ml smart's "Logging out, then into X" line, so it can be read
    -- Character-select key timing (slower PCs need the margin).
    down_key_delay = 1.5,          -- pause after each Down/Up/Left/Right press, before the next key, so the character-select cursor visibly moves first
    char_select_enter_delay = 1.5, -- pause after each of the two Enter presses (select, then YES)
    -- Still not logged in this long after YES = the Enter was dropped: press
    -- it again (up to login_confirm_retries times).
    login_confirm_check_seconds = 6,
    login_confirm_retry_seconds = 6,
    login_confirm_retries = 2,
    -- Wait this long from the latest of character select / login / zone-in,
    -- then poll for the Green Thumb Moogle. v2.42.0: 0 (was 30) -
    -- GardenHelper v2.36.0's //gh loaded watches the zone-in packets and
    -- answers as soon as the garden is really loaded (~20s after login).
    arrival_wait_seconds = 0,
    -- Logged in standing in a Port zone: //gh enter takes the Mog Dinghy
    -- into the garden. Max wait for its answer (it may do books first).
    auto_enter_garden_from_port = true,
    -- v2.64.0 (Mark): //ml login and //ml smart end (and //ml smart waits)
    -- on this character; v2.66.0: rec, extend, cash, buy, rich / coalition
    -- humus, arbor, eph and furrow recheck too ('' = stay on the last one).
    return_character = 'shadowhammer',
    smart_return_min_minutes = 10,     -- //ml smart: only when the next job is at least this far off
    go_home_timeout_seconds = 600,     -- //ml smart started outside the garden: //gh enter home (aa nav)
    enter_garden_timeout_seconds = 300,
    green_thumb_moogle_id = 17924125,
    -- Max wait for GardenHelper's //gh loaded answer (v2.26.0): its arrival
    -- wait + moogle check, plus a possible cutscene (up to 300s).
    garden_loaded_timeout_seconds = 420,

    -- Added to logout_confirm_timeout_seconds after a login outside
    -- KNOWN_ZONE_IDS (a 30s /logout countdown outside a Mog House).
    unusual_zone_extra_logout_wait_seconds = 30,

    -- RoE + Unity chat: //gh roe auto after each pass (objectives and the
    -- chat line are in GardenHelper's characters.lua). Max wait for its
    -- RoEResult line.
    roe_timeout_seconds = 60,


    -- GardenHelper's folder name next to this one (its data/settings.xml,
    -- characters.lua, ItemTable.lua and Mail.lua are read from there).
    gardenhelper_addon_folder = 'GardenHelper',

    -- Same character logged in this many times in a row (character-select
    -- cursor not advancing) = stop. The 3rd login of the same one stops it.
    max_consecutive_repeat_logins = 2,

    -- Cursor miss: //ml smart / rec / cash / extend navigated to one
    -- character but landed on another - a character-select key was
    -- dropped (usually the first, sent before a slow character list took
    -- input; seen on a busy server 2026-09-28). Each miss adds
    -- cursor_miss_extra_wait_seconds to post_logout_wait_seconds until the
    -- addon is reloaded (never above cursor_miss_max_logout_wait_seconds),
    -- then ML logs straight back out and tries again - //ml smart only
    -- runs a pass on the wrong character when it is due right now anyway.
    -- This many misses in a row = stop.
    cursor_miss_extra_wait_seconds = 5,
    cursor_miss_max_logout_wait_seconds = 50,
    max_consecutive_cursor_misses = 4,

    -- Character-select order, left column top to bottom, then right
    -- column top to bottom (//ml status order and //ml smart / rec
    -- navigation). Characters not listed still show in //ml status.
    character_order = {
        'shadowhammer',
        'fishvf',
        'fishvfi',
        'woodvf',
        'smithvf',
        'goldvf',
        'clothvf',
        'leathervf',
        'bonevf',
        'alchemyvf',
        'cookvf',
        'genpopvf',
        'seedsvf',
        'gearvf',
        'craftvf',
        'foodvf',
    },
    -- Rows per character-select column. Right moves from row N of the
    -- left column to row N of the right column (list position +8), Left
    -- the other way. 0 = Up/Down only.
    char_select_column_rows = 8,

    -- How often //ml smart re-announces its wait while idle.
    smart_status_interval_seconds = 300,

    -- Run //gh inv auto (pop, send, rec, org - characters.lua switches apply)
    -- after every pass + RoE/Unity, before logout, and how long to wait for
    -- its InvResult line.
    inventory_after_pass = true,
    inventory_timeout_seconds = 900,
    mail_sweep_settle_seconds = 5, -- //ml rec: extra wait after a login before //gh rec
    extend_min_days = 30,          -- under this many contract days = A x in //ml status; //ml extend: longest contract under this = it gets 9 more weeks and everyone lines up to that
    extend_timeout_seconds = 1800, -- //ml extend: max wait for one character (GardenHelper v2.51.0+ extends by packet - seconds; the cap is for the typing fallback)

    -- //ml cash: cash_from mails cash_amount gil to each character under
    -- cash_threshold (lowest first), one at a time, and always keeps
    -- cash_reserve. Gil never read (? in //ml status) = skipped.
    cash_from = 'shadowhammer',
    cash_amount = 1000000,
    cash_threshold = 3000001,
    cash_reserve = 5000000,
    cash_timeout_seconds = 120,    -- max wait for GardenHelper's GilResult
    smart_cash = true,             -- //ml smart Tier 7: the same full top-up round (everyone under cash_threshold), whenever nothing above it is due

    -- //ml rich humus (v2.33.0): humus_item shared by weight between
    -- humus_from and every character it sends to, from everyone's findAll
    -- count + Delivery Box - it no longer logs into humus_from first.
    -- Anyone more than humus_tolerance over its share gives, anyone more
    -- than that short takes (//ml arbor's moves); the rest are left alone.
    -- humus_from is still the only sender for //ml rich humus <n>.
    -- Needs findAll.
    humus_from = 'woodvf',
    humus_item = 'Rich Humus',     -- as the game spells it
    humus_timeout_seconds = 300,   -- max wait for GardenHelper's MailItemResult (one outbox fill)
    -- Share weights: furrows / 3 (1/3 less per missing furrow) x seed speed
    -- from each character's characters.lua harvest_time - up to
    -- humus_fast_seed_hours = x humus_fast_seed_multiplier, from
    -- humus_slow_seed_hours = x1, straight line in between.
    humus_fast_seed_hours = 1,
    humus_slow_seed_hours = 6,
    humus_fast_seed_multiplier = 4,
    humus_tolerance = 1,           -- //ml rich humus: how far (each way) a character may be off its weighted share before anything moves

    -- //ml coalition humus [n] (v2.24.0): coalition_from tops every other
    -- character up to n (default coalition_amount) coalition_item - counts
    -- what each already has first (findAll + Delivery Box, v2.27.0); same
    -- rounds as //ml rich humus <n>.
    coalition_from = 'shadowhammer',
    coalition_item = 'Coalition Humus', -- as the game spells it
    coalition_amount = 1,
    coalition_timeout_seconds = 300,    -- max wait for GardenHelper's MailItemResult (one outbox fill)

    -- //ml arbor: evens out arbor_item between the characters whose
    -- characters.lua seed is arbor_item (nobody else's is counted or
    -- touched) so highest - lowest is at most arbor_spread, moving as
    -- few as it can. Needs findAll.
    arbor_item = 'Arborfruit Seed',  -- as the game spells it
    arbor_spread = 5,
    arbor_timeout_seconds = 300,     -- max wait for GardenHelper's MailItemResult (one outbox fill)
    smart_arbor = true,              -- //ml smart Tier 8 (last): the same run when nothing else is due
    smart_arbor_check_seconds = 300, -- how often Tier 8 re-reads findAll to see if anything needs moving

    -- //ml smart Tier 9 (v2.28.0, last tier): a character holding items its
    -- //gh send would mail (ItemTable.lua action "send" / "save" over
    -- min_save, with a mail_to) is visited for //gh inv send auto only,
    -- when nothing else is due. Read from findAll's saved inventories.
    smart_send = true,
    smart_send_check_seconds = 300,  -- how often Tier 9 re-reads findAll to see who has something to send

    -- //ml rich humus even / //ml smart Tier 10 (v2.29.0, last tier):
    -- humus_item shared EQUALLY (no weights) between humus_from and every
    -- character //ml rich humus sends to. Anyone over gives, anyone short
    -- is topped up, until highest - lowest is at most smart_humus_spread
    -- (1 = everyone the same, the remainder one each). Same moves as
    -- //ml arbor (any character can give). Needs findAll.
    smart_humus = true,
    smart_humus_spread = 1,
    smart_humus_check_seconds = 300, -- how often Tier 10 re-reads findAll to see if anyone is short

    -- //ml smart Tier 11 (v2.40.0): a character whose furrows have a
    -- GardenHelper seed error (//ml status F "E NO SEED") but whose seed
    -- has turned up since - in its bags (findAll's saved inventory, live
    -- for the logged-in one) or in its Delivery Box (tracked mail it can
    -- receive) - gets the error cleared and a pass, so it plants again.
    -- Checked right after Tier 1 (furrows ready). false = only
    -- //ml furrow recheck clears seed errors, as before.
    smart_seed = true,

    -- //ml eph / //ml smart Tier 12 (v2.41.0, the new last tier): crystals
    -- saved at the Ephemeral Moogle on eph_donors (the mules that don't
    -- craft) are sent to eph_crafters in full stacks of clusters only -
    -- 144 crystals = 12 clusters at a time - each stack to the crafter
    -- with the fewest of that element (bags + own moogle + Delivery Box).
    -- Running totals in data/eph_crystals.lua. Needs GardenHelper v2.29.0+.
    eph_donors = {'goldvf', 'fishvf', 'fishvfi', 'cookvf', 'genpopvf', 'seedsvf', 'gearvf', 'craftvf', 'foodvf'},
    eph_crafters = {'shadowhammer', 'woodvf', 'smithvf', 'clothvf', 'leathervf', 'bonevf', 'alchemyvf'},
    eph_stacks_per_trip = 8,       -- stacks taken out per withdrawal / one outbox fill (max 8, one free inventory slot each)
    eph_timeout_seconds = 300,     -- max wait for GardenHelper's EphWithdrawResult / MailItemResult
    smart_eph = true,              -- //ml smart Tier 12: a donor with 144+ of any element at its moogle, when nothing else is due
    -- v2.52.0: //ml smart Tier 13 (the very last): any character with an
    -- assistant under extend_min_days (//ml status A x) = the whole
    -- //ml extend round, by packet (GardenHelper v2.51.0, no typing; no
    -- answer = that one is left and Tier 13 is off until the next reset).
    smart_extend = true,

    -- ML_Status.lua: the //ml status table plus a per-character done / left
    -- list, in this addon's folder, for checking progress out of game.
    -- Rewritten whenever its contents change (not just on //ml status):
    -- shortly after anything MuleLogger saves or GardenHelper reports, and
    -- on a check every status_file_refresh_seconds (catches the daily reset
    -- and changes GardenHelper saves on its own). '' = no file.
    status_file_name = 'ML_Status.lua',  -- a Lua file (return {...}) so editors colour it
    status_file_refresh_seconds = 60,  -- 0 = only on events / //ml status
    status_file_event_delay_seconds = 5, -- wait after an event before rewriting (lets GardenHelper finish saving)
}

local state = {
    running = false,
    current_mule = 0,
    total_mules = 0,
    waiting_for_pass_complete = false,
    pass_complete = false,
    pass_inventory_done = false,  -- GH's pass line said "(inventory done)" (//gh full ran inv itself)
    gh_busy = false,
    zone_needs_extra_logout_wait = false,  -- set by run_pass_for_current_character; read by run_one_mule before logging out
    logout_refused = false,  -- the game refused /logout (logout_current_character)
    logout_not_ready = false,  -- ...with "at this time" (still loading, not a menu)

    -- Slowdown guard (config.slowdown_wait_factor): recent logout / login
    -- times, the fastest of each since load, and the seconds they add to
    -- the post-logout wait. login_timer_epoch = last character-select
    -- Enter, cleared once the login is measured.
    logout_samples = {},
    login_samples = {},
    logout_base = nil,
    login_base = nil,
    slowdown_extra = 0,
    login_timer_epoch = nil,

    -- //ml finish: finish the current mule (pass, logout), then stop.
    finish_requested = false,

    -- Repeat-login guard (config.max_consecutive_repeat_logins).
    last_mule_name = nil,
    repeat_login_count = 0,
    consecutive_nil_player_count = 0,

    -- Cursor-miss guard: seconds added to post_logout_wait_seconds (kept
    -- until reload) and misses in a row.
    logout_wait_bonus = 0,
    cursor_miss_count = 0,

    -- Latest login / zone-change epoch (arrival wait).
    last_arrival_epoch = nil,

    -- Tier 0 stall guard: the logged-in character keeps being picked but its
    -- pass keeps being skipped (not in the Mog Garden).
    tier0_stall_name = nil,
    tier0_stall_count = 0,
    -- Tier 0 catch-up picks of the same character whose pass did run.
    catchup_repeat_name = nil,
    catchup_repeat_count = 0,
    -- {name = garden day} catch-up given up on for that day.
    catchup_suppressed = {},
    -- {name = {day, count}}: Tier 6 visit left count stacks behind; not
    -- picked for mail again until the count changes or the day ends.
    mail_suppressed = {},

    -- //ml smart Tier 7 (cash): {day, names} topped up this garden day,
    -- and the garden day Tier 7 was switched off after a failure.
    cash_suppressed_day = nil,
    -- //ml smart Tier 8 (arbor): the last check {epoch, pick} and the
    -- garden day Tier 8 was switched off after a run that didn't finish.
    arbor_check = nil,
    arbor_suppressed_day = nil,
    -- //ml smart Tier 9 (send): the last check {epoch, here, pick, n} and
    -- {name = {day, sig}} characters whose visit left the same items.
    send_check = nil,
    send_suppressed = {},
    -- //ml smart Tier 10 (even Rich Humus, v2.29.0): the last check
    -- {epoch, pick} and the garden day it was switched off after a run
    -- that didn't finish.
    humus_check = nil,
    humus_suppressed_day = nil,
    -- //ml smart Tier 11 (seed back, v2.40.0): {name = {day, sig}}
    -- characters whose visit left the seed error in place; not picked
    -- again until their seed count changes or the day ends.
    seed_suppressed = {},
    -- //ml smart Tier 12 (Ephemeral Moogle crystals, v2.41.0): {name =
    -- {day, sig}} donors whose visit left the same stock behind, and the
    -- garden day Tier 12 was switched off after a failed withdrawal.
    eph_suppressed = {},
    eph_suppressed_day = nil,
    extend_suppressed_day = nil,   -- v2.52.0: Tier 13 off for this garden day after a failed round

    -- When the last character was selected (arrival wait).
    char_selected_epoch = nil,
    -- A GardenHelper request waiting for its result line (gh_request).
    gh_wait = nil,
    -- //ml start force / loop force: 'gh full force' on every character.
    force_harvest = false,

    -- ML_Status.lua: last contents written (minus the Updated line) and
    -- whether an event-driven rewrite is already scheduled.
    status_file_last_body = nil,
    status_file_refresh_pending = false
}

-- Per-character history (last login, last pass result, next due, zone,
-- RoE day, Unity chat time). //ml smart and //ml status read it.
local mule_status_defaults = {
    last_login_at = '',
    last_login_epoch = 0,
    last_login_day = '',
    last_startonce_result = '',   -- 'completed' / 'timeout' / 'skipped_not_due' / 'skipped_mog_house' / 'skipped_unusual_zone' / 'skipped_not_loaded'
    last_startonce_at = '',
    last_startonce_epoch = 0,
    next_due_at = '',
    next_due_epoch = 0,
    last_zone_id = 0,
    last_zone_checked_at = '',
    last_roe_set_day = '',
    -- last_roe_set_day is unreliable (lands under <global>); use the epoch.
    last_roe_set_epoch = 0,
    last_unity_chat_at = '',
    last_unity_chat_epoch = 0,
    gil = -1,                     -- last gil seen on this character (-1 = never read)
    gil_at = '',
    login_points = -1,            -- v2.54.0: login campaign points from the login lines (-1 = never seen)
    login_points_at = ''
}
local mule_status = winconfig.load(mule_status_defaults)

-- v2.55.0: login points for every character in one file (data/login_points.lua),
-- so they can be filled in for characters that aren't logged in: the game only
-- prints them on the day's FIRST login, and Windower's chat logs
-- (logs/<Name>_YYYY.MM.DD.log) still have the last one.
LP = {FILE = windower.addon_path .. 'data/login_points.lua'}
function LP.load()
    local chunk = loadfile(LP.FILE)
    local ok, t = false, nil
    if chunk then ok, t = pcall(chunk) end
    return (ok and type(t) == 'table') and t or {}
end
function LP.save(t)
    local names = {}
    for k in pairs(t) do table.insert(names, k) end
    table.sort(names)
    local out = {'-- MuleLogger login points (v2.58.0) - points = last known total, at = when;', '-- bought = Greeter Moogle prizes bought per campaign month (from the chat logs and live).', 'return {'}
    for _, k in ipairs(names) do
        local e = t[k]
        local b = ''
        if type(e.bought) == 'table' then
            local parts = {}
            local months = {}
            for m in pairs(e.bought) do table.insert(months, m) end
            table.sort(months)
            for _, m in ipairs(months) do
                local items = {}
                for it, n in pairs(e.bought[m]) do table.insert(items, string.format('[%q] = %d', it, n)) end
                table.sort(items)
                table.insert(parts, string.format('[%q] = {%s}', m, table.concat(items, ', ')))
            end
            if #parts > 0 then b = ', bought = {' .. table.concat(parts, ', ') .. '}' end
        end
        table.insert(out, string.format('    [%q] = {points = %d, at = %q%s},', k, tonumber(e.points) or -1, tostring(e.at or ''), b))
    end
    table.insert(out, '}')
    local f = io.open(LP.FILE, 'w')
    if f then f:write(table.concat(out, '\n') .. '\n') f:close() end
end
-- Keeps the newer reading (at = 'YYYY-MM-DD HH:MM:SS').
function LP.set(name, points, at)
    name = tostring(name):lower()
    local t = LP.load()
    local old = t[name]
    if old and tostring(old.at or '') >= at and old.points == points then return false end
    if old and tostring(old.at or '') > at then return false end
    t[name] = {points = points, at = at, bought = old and old.bought or nil}
    LP.save(t)
    return true
end
function LP.points(name)
    local e = LP.load()[tostring(name):lower()]
    local p = e and tonumber(e.points) or nil
    if p and p < 0 then return nil end
    return p
end
-- v2.58.0: how many of item (name, any case) name bought in campaign month
-- ('December 2026').
function LP.bought(name, month, item)
    local e = LP.load()[tostring(name):lower()]
    local b = e and type(e.bought) == 'table' and e.bought[month]
    return b and tonumber(b[tostring(item):lower()]) or 0
end
-- v2.58.0: a prize bought - points go down by cost, the count goes up.
-- count = absolute count for that month (backfill), nil = +1 (live).
function LP.record_purchase(name, item, cost, at, count)
    name = tostring(name):lower()
    item = tostring(item):lower()
    local month = os.date('%B %Y', os.time({year = tonumber(at:sub(1, 4)), month = tonumber(at:sub(6, 7)), day = tonumber(at:sub(9, 10)), hour = 12}))
    local t = LP.load()
    local e = t[name] or {points = -1, at = ''}
    e.bought = type(e.bought) == 'table' and e.bought or {}
    e.bought[month] = e.bought[month] or {}
    if count then
        if (tonumber(e.bought[month][item]) or 0) >= count then return false end
        e.bought[month][item] = count
    else
        e.bought[month][item] = (tonumber(e.bought[month][item]) or 0) + 1
        if (tonumber(e.points) or -1) >= cost then e.points = e.points - cost end
        e.at = at
    end
    t[name] = e
    LP.save(t)
    return true
end
-- v2.59.0 (Mark: loading MuleLogger froze the game for a while): the chat
-- logs are big (Shadowhammer ~30 MB a day, 418 MB for December), and
-- v2.55-2.58 read all of them, 21 days x every character, in one go at
-- load. Now each log file is read once: what it holds (points / prize
-- lines) is kept in data/login_points_scan.lua by its size, so only a
-- file that grew (today's) is read again - and between files the game
-- gets a frame (no freeze).
LP.SCAN_FILE = windower.addon_path .. 'data/login_points_scan.lua'
function LP.scan_load()
    if LP.scan then return LP.scan end
    local chunk = loadfile(LP.SCAN_FILE)
    local ok, t = false, nil
    if chunk then ok, t = pcall(chunk) end
    LP.scan = (ok and type(t) == 'table') and t or {}
    return LP.scan
end
function LP.scan_save()
    if not LP.scan_dirty then return end
    local keys = {}
    for k in pairs(LP.scan) do table.insert(keys, k) end
    table.sort(keys)
    local out = {'-- MuleLogger: what each chat log holds for login points (v2.59.0). Safe to delete - it is rebuilt.', 'return {'}
    for _, k in ipairs(keys) do
        local e = LP.scan[k]
        local ev = {}
        for _, x in ipairs(e.e or {}) do table.insert(ev, string.format('%q', x)) end
        table.insert(out, string.format('    [%q] = {size = %d, e = {%s}},', k, e.size or 0, table.concat(ev, ', ')))
    end
    table.insert(out, '}')
    local f = io.open(LP.SCAN_FILE, 'w')
    if f then f:write(table.concat(out, '\n') .. '\n') f:close() end
    LP.scan_dirty = false
end
-- Events in one log file: "T|points|hh:mm:ss", "C|cost|item", "G|hh:mm:ss|item".
-- Returns events, read (true = the file was read now, not cached), or nil = no file.
function LP.scan_file(path, key)
    local f = io.open(path, 'r')
    if not f then return nil end
    local size = f:seek('end') or 0
    local cache = LP.scan_load()
    local c = cache[key]
    if c and c.size == size then f:close() return c.e or {}, false end
    f:seek('set', 0)
    local ev = {}
    for line in f:lines() do
        if line:find('points', 1, true) then
            local total = line:match('currently have a total of ([%d,]+) points')
            if total then
                table.insert(ev, 'T|' .. (total:gsub(',', '')) .. '|' .. (line:match('^(%d%d:%d%d:%d%d)') or '00:00:00'))
            end
            local item, cost = line:match('Greeter Moogle : (.-) costs ([%d,]+) points')
            if item then table.insert(ev, 'C|' .. (cost:gsub(',', '')) .. '|' .. item:lower()) end
        elseif line:find('Obtained: ', 1, true) then
            local got = line:match('Obtained: (.-)%.%s*$')
            if got then table.insert(ev, 'G|' .. (line:match('^(%d%d:%d%d:%d%d)') or '00:00:00') .. '|' .. got:lower()) end
        end
    end
    f:close()
    cache[key] = {size = size, e = ev}
    LP.scan_dirty = true
    return ev, true
end
-- Fills login_points.lua from the chat logs of the last `days` days, oldest
-- day first: "total of N points" sets the points, a Greeter Moogle prize
-- ("<item> costs N points" then "Obtained: <item>.") takes N off and counts
-- the purchase for that month (v2.58.0 - Mark's hand purchases).
-- Must run in a coroutine (it gives the game a frame after each file it
-- reads); never wrap it in pcall.
function LP.backfill(names, days)
    local found = 0
    for _, name in ipairs(names) do
        local file_name = name:gsub('^%l', string.upper)
        local pts, at = nil, nil
        local counts = {}   -- [month][item] = n
        for d = (days or 21), 0, -1 do
            local epoch = os.time() - d * 86400
            local date = os.date('%Y.%m.%d', epoch)
            local key = file_name .. '_' .. date
            local ok, ev, read = pcall(LP.scan_file, windower.windower_path .. 'logs/' .. key .. '.log', key)
            if ok and ev then
                local pending
                for _, x in ipairs(ev) do
                    local kind, a, b = x:match('^(%u)|([^|]*)|(.*)$')
                    if kind == 'T' then
                        pts, at = tonumber(a), os.date('%Y-%m-%d', epoch) .. ' ' .. b
                    elseif kind == 'C' then
                        pending = {item = b, cost = tonumber(a) or 0}
                    elseif kind == 'G' and pending and b == pending.item then
                        local month = os.date('%B %Y', epoch)
                        counts[month] = counts[month] or {}
                        counts[month][pending.item] = (counts[month][pending.item] or 0) + 1
                        if pts then pts = math.max(pts - pending.cost, 0) end
                        at = os.date('%Y-%m-%d', epoch) .. ' ' .. a
                        pending = nil
                    end
                end
            end
            if ok and read then coroutine.sleep(0.05) end
        end
        pcall(function()
            if pts and at then
                if LP.set(name, pts, at) then found = found + 1 end
            end
            for month, items in pairs(counts) do
                for item, n in pairs(items) do
                    for d = 0, (days or 21) do
                        local epoch = os.time() - d * 86400
                        if os.date('%B %Y', epoch) == month then
                            LP.record_purchase(name, item, 0, os.date('%Y-%m-%d', epoch), n)
                            break
                        end
                    end
                end
            end
        end)
    end
    -- forget files older than the window
    local cache = LP.scan_load()
    local oldest = os.date('%Y.%m.%d', os.time() - ((days or 21) + 2) * 86400)
    for k in pairs(cache) do
        local dt = k:match('_(%d%d%d%d%.%d%d%.%d%d)$')
        if dt and dt < oldest then cache[k] = nil LP.scan_dirty = true end
    end
    pcall(LP.scan_save)
    -- v2.62.0: the scan cache (one entry per chat log file) is only needed
    -- during a backfill - read again from disk next time.
    LP.scan = nil
    return found
end

-- Garden day label: the garden resets at Japanese midnight = 15:00 UTC,
-- so shift UTC back 15h and take the date. MUST match GardenHelper's
-- get_garden_day_string. Pass an epoch to ask about another moment.
local JST_RESET_UTC_OFFSET_SECONDS = 15 * 3600
local function get_garden_day_string(epoch)
    return os.date('!%Y-%m-%d', (epoch or os.time()) - JST_RESET_UTC_OFFSET_SECONDS)
end


local function log(message, color)
    color = color or 200
    windower.add_to_chat(color, 'MuleLogger: ' .. message)
end

local function error_log(message)
    windower.add_to_chat(167, 'MuleLogger: [ERROR] ' .. message)
end

-- Rewrites ML_Status.lua if its contents changed (defined further down,
-- next to the //ml status report it shares).
local refresh_status_file

-- Something that shows in //ml status may have changed: rewrite
-- ML_Status.lua status_file_event_delay_seconds from now. Calls in the
-- meantime share that one rewrite.
local function request_status_file_refresh()
    if state.status_file_refresh_pending or not config.status_file_name or config.status_file_name == '' then
        return
    end
    state.status_file_refresh_pending = true
    coroutine.schedule(function()
        state.status_file_refresh_pending = false
        if refresh_status_file then
            refresh_status_file()
        end
    end, config.status_file_event_delay_seconds)
end

-- Saves this character's history and flags ML_Status.lua for a rewrite.
local function save_mule_status()
    winconfig.save(mule_status)
    request_status_file_refresh()
end

-- Login credit is only earned by logging in or zoning in after the reset,
-- so it is recorded as the latest real arrival (login, zone-in or
-- character select), never "now". Nothing is recorded if MuleLogger never
-- saw an arrival this session.
local function latest_arrival_epoch()
    local e = math.max(state.char_selected_epoch or 0, state.last_arrival_epoch or 0)
    if e > 0 then
        return e
    end
    return nil
end

local function record_login()
    local arrival = latest_arrival_epoch()
    if not arrival then
        return
    end
    if (tonumber(mule_status.last_login_epoch) or 0) >= arrival then
        return
    end
    mule_status.last_login_at = os.date('%Y-%m-%d %H:%M:%S', arrival)
    mule_status.last_login_epoch = arrival
    mule_status.last_login_day = get_garden_day_string(arrival)
    save_mule_status()
end

-- Saves this character's gil for //ml status when it changed. Called at
-- login, on every status-file check and just before /logout.
local function record_gil()
    local p = windower.ffxi.get_player()
    local items = windower.ffxi.get_items()
    if not p or not p.name or not items or type(items.gil) ~= 'number' then
        return
    end
    if tonumber(mule_status.gil) == items.gil then
        return
    end
    mule_status.gil = items.gil
    mule_status.gil_at = os.date('%Y-%m-%d %H:%M:%S')
    save_mule_status()
end

local function record_startonce_result(result)
    mule_status.last_startonce_result = result
    mule_status.last_startonce_at = os.date('%Y-%m-%d %H:%M:%S')
    mule_status.last_startonce_epoch = os.time()
    save_mule_status()
end

local function record_next_due(next_epoch)
    if next_epoch and next_epoch > 0 then
        mule_status.next_due_at = os.date('%Y-%m-%d %H:%M:%S', next_epoch)
        mule_status.next_due_epoch = next_epoch
    else
        mule_status.next_due_at = ''
        mule_status.next_due_epoch = 0
    end
    save_mule_status()
end

-- Zone this character was just confirmed in (nil -> 0).
local function record_zone(zone_id)
    mule_status.last_zone_id = zone_id or 0
    mule_status.last_zone_checked_at = os.date('%Y-%m-%d %H:%M:%S')
    save_mule_status()
end

local function press_key(key, hold_delay)
    windower.send_command('setkey ' .. key .. ' down')
    coroutine.sleep(0.1)
    windower.send_command('setkey ' .. key .. ' up')
    coroutine.sleep(hold_delay or 0.3)
end

-- The two character-select Enters (select, YES). If the login hasn't
-- started login_confirm_check_seconds later, Enter again (a dropped YES).
local function confirm_character_selection()
    press_key('enter', config.char_select_enter_delay)
    press_key('enter', config.char_select_enter_delay)
    state.char_selected_epoch = os.time()
    state.login_timer_epoch = state.char_selected_epoch

    coroutine.sleep(config.login_confirm_check_seconds)
    for attempt = 1, config.login_confirm_retries do
        if not state.running then return end
        local info = windower.ffxi.get_info()
        if (info and info.logged_in) or windower.ffxi.get_player() then
            return
        end
        log('Still not logging in ' .. config.login_confirm_check_seconds .. 's after YES - the last Enter may have been missed. Pressing Enter again (' .. attempt .. '/' .. config.login_confirm_retries .. ')...')
        press_key('enter', config.char_select_enter_delay)
        state.char_selected_epoch = os.time()
        state.login_timer_epoch = state.char_selected_epoch
        coroutine.sleep(config.login_confirm_retry_seconds)
    end
end

-- GardenHelper's folder (next to this one), with a trailing slash.
local GH_DIR = (windower.addon_path:gsub('MuleLogger[/\\]?$', config.gardenhelper_addon_folder .. '/'))

-- v2.62.0 (Mark: "run leaner"): items through GardenHelper's itemdb.lua
-- (data/items_lite.dat on disk, a small cache) instead of Windower's
-- res.items (~25 MB once touched). Falls back to res.items.
do
    local chunk = loadfile(GH_DIR .. 'itemdb.lua')
    local ok, t = false, nil
    if chunk then ok, t = pcall(chunk) end
    if ok and type(t) == 'table' then
        ITEMS = t
        ITEMS.DAT_FILE = GH_DIR .. 'data/items_lite.dat'
    else
        ITEMS = res.items
    end
end

-- v2.62.0: garbage collection - heap kept within ~10% of what is live
-- (Lua's default lets it reach double), a full collect 12s after each zone
-- change / login and every 60s while no run is on, a small step during one.
collectgarbage('setpause', 110)
collectgarbage('setstepmul', 300)
ML_GC = {pending = false, idle_seconds = 60, runs = 0}
function ML_GC.collect(reason)
    local before = collectgarbage('count')
    collectgarbage('collect')
    ML_GC.runs = ML_GC.runs + 1
    ML_GC.last = {at = os.time(), before = before, after = collectgarbage('count'), reason = reason}
end
function ML_GC.later(seconds, reason)
    if ML_GC.pending then return end
    ML_GC.pending = true
    coroutine.schedule(function()
        ML_GC.pending = false
        ML_GC.collect(reason)
    end, seconds or 5)
end

-- A 'return {...}' file in GardenHelper's folder: table, or nil + error
-- (missing = nil, 'missing').
local function load_gh_file(name)
    local chunk, err = loadfile(GH_DIR .. name)
    if not chunk then
        local f = io.open(GH_DIR .. name, 'r')
        if f then f:close() else return nil, 'missing' end
        return nil, tostring(err)
    end
    local ok, t = pcall(chunk)
    if ok and type(t) == 'table' then return t end
    return nil, tostring(t)
end

-- GardenHelper's item table file name (v2.41.1): characters.lua
-- item_table (e.g. 'ItemTable_Shadowhammer.lua'), else ItemTable.lua -
-- same rule as GardenHelper v2.31.0.
local function gh_item_table_name()
    local c = load_gh_file('characters.lua')
    local f = c and c.item_table
    if type(f) == 'string' then
        f = f:match('^%s*(.-)%s*$')
        if f ~= '' and not f:find('[/\\:]') and f:lower():sub(-4) == '.lua' then return f end
    end
    return 'ItemTable.lua'
end

-- Per-character switches from GardenHelper's characters.lua (modules =
-- {...}), re-read on every check. Only an explicit false turns one off.
-- Garden: furrow, vein, pond, grove, crystals, flotsam, net, books.
-- MuleLogger: set_roe, unity_chat, receive_mail (recieve_mail works too).
local CHAR_SWITCHES = {
    GARDEN = {'furrow', 'vein', 'pond', 'grove', 'crystals', 'flotsam', 'net', 'books'},
    ALIASES = {recieve_mail = 'receive_mail', receive = 'receive_mail', roe = 'set_roe', unity = 'unity_chat'},
}

-- {charname = {key = bool}}, lowercase; {} if the file can't be read.
function CHAR_SWITCHES.load()
    local file = load_gh_file('characters.lua')
    if not file or type(file.modules) ~= 'table' then return {} end
    local out = {}
    for name, sw in pairs(file.modules) do
        if type(sw) == 'table' then
            local t = {}
            for key, value in pairs(sw) do
                local k = tostring(key):lower()
                t[CHAR_SWITCHES.ALIASES[k] or k] = value
            end
            out[tostring(name):lower()] = t
        end
    end
    return out
end

-- True unless characters.lua has key = false for this character.
function CHAR_SWITCHES.is_on(name, key, modules)
    if not name or not key then return true end
    modules = modules or CHAR_SWITCHES.load()
    local sw = modules[tostring(name):lower()]
    return not (sw and sw[key] == false)
end

-- Unity chat limit (seconds) for a character: GardenHelper's characters.lua
-- unity_chat_min_interval_seconds (overrides, then defaults; 600 if not set,
-- never below 60) - the same value GardenHelper's Set_RoE.lua uses.
function CHAR_SWITCHES.unity_interval(name)
    local file = load_gh_file('characters.lua') or {}
    local o = name and type(file.overrides) == 'table' and file.overrides[tostring(name):lower()]
    local v = type(o) == 'table' and o.unity_chat_min_interval_seconds or nil
    if v == nil and type(file.defaults) == 'table' then v = file.defaults.unity_chat_min_interval_seconds end
    return math.max(tonumber(v) or 600, 60)
end

-- Same, for whoever is logged in right now (ON if nobody is).
function CHAR_SWITCHES.current_on(key)
    local player = windower.ffxi.get_player()
    if not player or not player.name then return true end
    return CHAR_SWITCHES.is_on(player.name, key)
end

-- Watches chat for GardenHelper's answers.
windower.register_event('incoming text', function(original, modified, original_mode, modified_mode, blocked)
    local text_line = modified or original or ''

    -- v2.54.0 (Mark): login campaign points for //ml status (|L d1500|).
    -- "...You currently have a total of 750 points." (after the daily
    -- award) wins over "You have carried over 700 login points."
    if text_line:find('points', 1, true) and windower.ffxi.get_player() then
        local pts = text_line:match('currently have a total of ([%d,]+) points')
            or text_line:match('carried over ([%d,]+) login points')
        pts = pts and tonumber((pts:gsub(',', '')))
        local who = windower.ffxi.get_player().name
        -- The lines come right at login, before the per-character settings
        -- have switched to this character - save it a little later, like
        -- the login record (login_record_delay_seconds).
        if pts then
            pcall(LP.set, who, pts, os.date('%Y-%m-%d %H:%M:%S'))   -- v2.55.0
            request_status_file_refresh()
            coroutine.schedule(function()
                local p = windower.ffxi.get_player()
                if not p or p.name ~= who then return end
                if tonumber(mule_status.login_points) ~= pts then
                    mule_status.login_points = pts
                    mule_status.login_points_at = os.date('%Y-%m-%d %H:%M:%S')
                    pcall(save_mule_status)
                    request_status_file_refresh()
                end
            end, (config.login_record_delay_seconds or 10) + 1)
        end
    end

    -- v2.61.0 (Mark: Woodvf bought by //gh buy shank1 by hand, then
    -- //ml buy shank1 tried Woodvf again): GardenHelper buys by packet, so
    -- the "costs N points" line never shows - its BuyResult line is the
    -- record, whoever started it (//gh by hand or //ml buy).
    if text_line:find('BuyResult: DONE', 1, true) and windower.ffxi.get_player() then
        local what = text_line:match('BuyResult: DONE (%S+)')
        local n = tonumber(text_line:match('bought=(%d+)')) or 0
        local b = what and LOGIN and LOGIN.BUYS and LOGIN.BUYS[what]
        local who = windower.ffxi.get_player().name
        if b and who then
            local c = text_line:match('camp=(%S+)')
            c = c and c:gsub('_', ' ') or os.date('%B %Y')
            pcall(function()
                local t = LOGIN.buy_load()
                t[what] = t[what] or {}
                t[what][who:lower()] = c
                LOGIN.buy_save(t)
                for _ = 1, n do
                    LP.record_purchase(who, b.item_name or what, b.points, os.date('%Y-%m-%d %H:%M:%S'))
                end
            end)
            request_status_file_refresh()
        end
    end

    -- v2.58.0: a Greeter Moogle prize bought (by hand or by GardenHelper):
    -- "<item> costs N points." then "Obtained: <item>."
    do
        local item, cost = text_line:match('Greeter Moogle : (.-) costs ([%d,]+) points')
        if item then
            LP.pending = {item = item:lower(), cost = tonumber((cost:gsub(',', ''))), t = os.clock()}
        end
        local got = text_line:match('Obtained: (.-)%.%s*$')
        local pl = windower.ffxi.get_player()
        if got and LP.pending and pl and got:lower() == LP.pending.item and os.clock() - LP.pending.t < 30 then
            local pend = LP.pending
            LP.pending = nil
            pcall(LP.record_purchase, pl.name, pend.item, pend.cost, os.date('%Y-%m-%d %H:%M:%S'))
            request_status_file_refresh()
        end
    end

    -- /logout refused (e.g. "You cannot use that command while checking
    -- your delivery box.").
    -- "...at this time." = still loading (wait and retry, no Escape).
    -- v2.64.1: "Executing logout in 30 seconds." - the countdown outside a
    -- Mog House / the Mog Garden, a line every 5s.
    do
        -- (v2.64.2: colour codes taken out first - the game puts them around numbers)
        local left = text_line:find('Executing logout', 1, true)
            and text_line:gsub('[\30\31].', ''):match('Executing logout in%s*(%d+)')
        if left then state.logout_countdown = {left = tonumber(left), at = os.clock()} end
    end
    if text_line:find('You cannot use that command', 1, true) then
        if text_line:find('at this time', 1, true) then
            state.logout_not_ready = true
        else
            state.logout_refused = true
        end
    end

    if state.waiting_for_pass_complete and
        (text_line:find('Single pass complete', 1, true) or
         text_line:find('Full Mog Garden pass complete', 1, true)) then
        state.pass_complete = true
        if text_line:find('(inventory done)', 1, true) then
            state.pass_inventory_done = true
        end
    end

    -- GardenHelper refused the command (still busy with something else).
    if state.waiting_for_pass_complete and
        (text_line:find('GardenHelper is already running', 1, true) or
         text_line:find('Another operation is running', 1, true)) then
        state.gh_busy = true
    end

    -- GardenHelper finished something that changes its saved data.
    if text_line:find('pass complete', 1, true) or text_line:find('Result', 1, true)
        and (text_line:find('DueCheckResult', 1, true) or text_line:find('EnterGardenResult', 1, true)
            or text_line:find('InvResult', 1, true)) then
        request_status_file_refresh()
    end

    local w = state.gh_wait
    if w and not w.result then
        local result = text_line:match(w.pattern)
        if result then
            w.result, w.line = result, text_line
        elseif text_line:match('GardenLoadedResult:%s*FAILED') then
            -- v2.31.0: GardenHelper would not run the command because the
            -- garden never confirmed loaded - stop waiting for its answer.
            w.result, w.line = 'NOTLOADED', text_line
        end
    end
    if state.waiting_for_pass_complete and text_line:match('GardenLoadedResult:%s*FAILED') then
        state.pass_not_loaded = true
    end
end)

-- Sends cmd to GardenHelper and waits (up to timeout) for a chat line
-- matching pattern (watching starts before the command goes out).
-- Returns the pattern's capture and the whole line, or nil.
local function gh_request(cmd, pattern, timeout)
    local w = {pattern = pattern}
    state.gh_wait = w
    windower.send_command(cmd)
    -- v2.51.0: looks every 0.1s (was 1s - up to a second lost per answer)
    local start = os.clock()
    while not w.result and os.clock() - start < timeout and state.running do
        coroutine.sleep(0.1)
    end
    state.gh_wait = nil
    return w.result, w.line
end

-- //gh duecheck: does this mule need a pass? Returns action_needed,
-- next_due_epoch. A timeout counts as needed (to be safe).
local function trigger_duecheck_and_wait()
    local result, line = gh_request('gh duecheck', 'DueCheckResult:%s*([%u_]+)', config.duecheck_timeout_seconds)
    if not result then
        if state.running then
            error_log('Timed out waiting for //gh duecheck - assuming a pass is needed, to be safe.')
        end
        return true, 0
    end
    return result == 'ACTION_NEEDED', tonumber(line:match('next_epoch=(%d+)')) or 0
end

-- //gh enter: Port zone -> Mog Garden on the Mog Dinghy (GardenHelper
-- does the arrival wait before answering). true = in the garden.
local function trigger_enter_and_wait()
    return gh_request('gh enter', 'EnterGardenResult:%s*(%u+)', config.enter_garden_timeout_seconds) == 'OK'
end

-- //gh inv auto [steps]: GardenHelper's inventory run for this character
-- (characters.lua step switches apply). true = InvResult: DONE.
local function trigger_inventory_and_wait(steps)
    local cmd = 'gh inv ' .. (steps and (steps .. ' ') or '') .. 'auto'
    local result = gh_request(cmd, 'InvResult:%s*(%u+)', config.inventory_timeout_seconds)
    if not result and state.running then
        error_log('No InvResult from GardenHelper within ' .. config.inventory_timeout_seconds .. 's (' .. cmd .. ').')
    end
    return result == 'DONE'
end

-- //gh roe auto: GardenHelper sets this character's RoE objectives (once
-- per garden day) and sends the Unity chat line (its own limits and
-- characters.lua set_roe / unity_chat switches apply). Its chat_at is
-- copied here for the Tier 5 Unity timer.
local function trigger_roe_and_wait(force)
    -- v2.55.0: force = 'gh roe force auto' (objectives set again even if set today)
    local cmd = force and 'gh roe force auto' or 'gh roe auto'
    local result, line = gh_request(cmd, 'RoEResult:%s*(%u+)', config.roe_timeout_seconds)
    if not result then
        if state.running then
            error_log('No RoEResult from GardenHelper within ' .. config.roe_timeout_seconds .. 's (' .. cmd .. ').')
        end
        return false
    end
    local now = os.time()
    if line:match('roe=set') or line:match('roe=already') then
        mule_status.last_roe_set_day = get_garden_day_string(now)
        mule_status.last_roe_set_epoch = now
    end
    -- chat_at = GardenHelper's last Unity chat for this character (also
    -- catches one sent by //gh full's own RoE step).
    local chat_at = tonumber(line:match('chat_at=(%d+)')) or 0
    if chat_at > (tonumber(mule_status.last_unity_chat_epoch) or 0) then
        mule_status.last_unity_chat_at = os.date('%Y-%m-%d %H:%M:%S', chat_at)
        mule_status.last_unity_chat_epoch = chat_at
    end
    save_mule_status()
    return result == 'DONE'
end

-- Sends a pass command and waits for "pass complete" (up to
-- pass_timeout_seconds). "Already running" = refused: wait and resend.
local function trigger_pass_and_wait(cmd)
    state.pass_complete = false
    state.gh_busy = false
    state.pass_not_loaded = false
    state.waiting_for_pass_complete = true

    windower.send_command(cmd)

    local waited = 0
    local busy_retries = 0
    while not state.pass_complete and waited < config.pass_timeout_seconds and state.running do
        coroutine.sleep(0.1)   -- v2.51.0: was 1s
        waited = waited + 0.1
        if state.pass_not_loaded then
            error_log('GardenHelper did not run "' .. cmd .. '" - the Mog Garden never confirmed loaded.')
            break
        end
        if state.gh_busy and not state.pass_complete then
            state.gh_busy = false
            if busy_retries >= config.busy_retry_max then
                error_log('GardenHelper still busy after ' .. busy_retries .. ' retries - giving up on this pass.')
                break
            end
            busy_retries = busy_retries + 1
            log('GardenHelper is busy - retrying "' .. cmd .. '" in ' .. config.busy_retry_wait_seconds .. 's (try ' .. busy_retries .. ' of ' .. config.busy_retry_max .. ')...')
            coroutine.sleep(config.busy_retry_wait_seconds)
            if not state.running then break end
            waited = 0
            windower.send_command(cmd)
        end
    end

    state.waiting_for_pass_complete = false

    if not state.pass_complete and state.running and not state.pass_not_loaded then
        error_log('Timed out after ' .. config.pass_timeout_seconds .. 's waiting for GardenHelper to finish this mule - moving on anyway.')
    end

    return state.pass_complete
end

-- Furrow 1's entity id (same in every garden).
local FURROW_1_ID = 17924128

-- v2.26.0 (Mark): "garden is loaded" = GardenHelper's //gh loaded - the
-- normal arrival wait, then target the Green Thumb Moogle (GH v2.27.0+
-- targets by id itself - no SetTarget addon), hold 1s,
-- Escape, settarget again right away, hold 1s. true = loaded (or not in
-- the Mog Garden, where there is nothing to check).
local function gh_garden_loaded()
    local result = gh_request('gh loaded', 'GardenLoadedResult:%s*(%u+)', config.garden_loaded_timeout_seconds or 420)
    return result == 'OK' or result == 'NOTGARDEN', result
end

-- Arrival wait: until arrival_wait_seconds have passed since the latest
-- of character select / login / zone-in, then poll (up to max_wait) for
-- the Green Thumb Moogle, then briefly for furrow 1. GardenHelper does
-- its own target check after.
local function poll_for_furrow_entities(max_wait, settle_seconds)
    local latest = math.max(state.char_selected_epoch or 0, state.last_arrival_epoch or 0)
    local remaining = latest + config.arrival_wait_seconds - os.time()
    if remaining > 0 then
        coroutine.sleep(remaining)
        if not state.running then
            return false
        end
    end

    local poll_interval = config.furrow_poll_interval_seconds
    local waited = 0
    while waited < max_wait and state.running do
        if windower.ffxi.get_mob_by_id(config.green_thumb_moogle_id) then
            local furrow_wait = 0
            while furrow_wait < settle_seconds and state.running do
                if windower.ffxi.get_mob_by_id(FURROW_1_ID) then
                    break
                end
                coroutine.sleep(poll_interval)
                furrow_wait = furrow_wait + poll_interval
            end
            -- v2.26.0: present is not enough - GardenHelper's target /
            -- hold / Escape / re-target / hold check decides.
            return (gh_garden_loaded())
        end
        coroutine.sleep(poll_interval)
        waited = waited + poll_interval
    end

    if not state.running then
        return false
    end
    -- v2.31.0: present is never enough on its own - the 2x check decides.
    if windower.ffxi.get_mob_by_id(config.green_thumb_moogle_id) then
        return (gh_garden_loaded())
    end
    return false
end

local function run_pass_for_current_character(seed_name, fertilizer_name, skip_garden_load_wait, force_full)
    local player = windower.ffxi.get_player()
    state.pass_inventory_done = false

    -- Repeat-login guard: the character-select cursor not advancing shows up
    -- as the same name (or no player at all) login after login. Not for
    -- skip_garden_load_wait callers (they reuse the logged-in character).
    if not skip_garden_load_wait then
        if player and player.name then
            state.consecutive_nil_player_count = 0
        else
            state.consecutive_nil_player_count = state.consecutive_nil_player_count + 1
            if state.consecutive_nil_player_count >= config.max_consecutive_repeat_logins then
                error_log('No player object ' .. (state.consecutive_nil_player_count + 1) .. ' logins in a row after the usual login wait - a login does not appear to be completing (a different symptom of the same character-select-stuck family as a repeated-name login). Stopping automatically instead of continuing to hammer the same cycle. Check the character-select screen by hand, then //ml startfromhere to resume from here.')
                state.running = false
                return
            end
        end
    end

    if player and player.name then
        log('Logged in as ' .. player.name)

        if not skip_garden_load_wait then
            if state.last_mule_name == player.name then
                state.repeat_login_count = state.repeat_login_count + 1
                if state.repeat_login_count >= config.max_consecutive_repeat_logins then
                    error_log('Logged into ' .. player.name .. ' ' .. (state.repeat_login_count + 1) .. ' times in a row - the character-select cursor does not appear to be advancing to the next character. Stopping automatically instead of continuing to hammer the same login/zone cycle (this is exactly what preceded a client crash on 2026-09-20). Check the character-select screen by hand, then //ml startfromhere to resume from here.')
                    state.running = false
                    return
                end
            else
                state.repeat_login_count = 0
            end
            state.last_mule_name = player.name
        end
    end
    record_login()

    local info = windower.ffxi.get_info()
    local zone_id = info and info.zone
    local zone_entry = zone_id and res.zones[zone_id]
    local zone_name = zone_entry and zone_entry.en or 'unknown'
    record_zone(zone_id)

    -- The Mog Garden (280) is checked first: mog_house can still read true
    -- there for seconds after arriving. mog_house is only needed to tell a
    -- city from its Mog House (same zone id).
    local in_mog_garden = (zone_id == MOG_GARDEN_ZONE_ID)
    local in_mog_house = (not in_mog_garden) and (info and info.mog_house or false)

    -- Logged in standing in a Port zone: //gh enter takes the Dinghy in.
    local entered_from_port = false
    if not in_mog_garden and not in_mog_house and PORT_ZONE_IDS[zone_id] and config.auto_enter_garden_from_port then
        log('Zone: ' .. zone_name .. ' - asking GardenHelper to take the Mog Dinghy into the Mog Garden...')
        if trigger_enter_and_wait() then
            entered_from_port = true
            in_mog_garden = true
            zone_id = MOG_GARDEN_ZONE_ID
            zone_name = 'Mog Garden'
            record_zone(zone_id)
        elseif state.running then
            error_log('Could not get into the Mog Garden from ' .. zone_name .. ' - skipping the garden pass for this character.')
        end
        if not state.running then return end
    end

    state.zone_needs_extra_logout_wait = not (zone_id and KNOWN_ZONE_IDS[zone_id])

    if in_mog_house then
        log('Zone: ' .. zone_name .. ' (Mog House) - no furrow to work with here, skipping the furrow pass for this mule.')
        record_startonce_result('skipped_mog_house')
        record_next_due(0)

    elseif in_mog_garden then
        -- v2.31.0 (Mark): nothing runs until the garden has loaded. Not
        -- confirmed = one more full //gh loaded check; still not = this
        -- character is skipped (no pass, RoE or inventory), never forced.
        local garden_ok = true
        local function garden_second_chance()
            if not state.running then return false end
            error_log('Garden not confirmed loaded yet (Green Thumb Moogle 2x check) - checking once more...')
            local ok = gh_garden_loaded()
            if not ok and state.running then
                error_log('The Mog Garden never confirmed loaded on ' .. tostring(player and player.name) .. ' - skipping this character (nothing run). Check the screen.')
            end
            return ok
        end
        if entered_from_port then
            log('Zone: Mog Garden (entered from the Port zone) - proceeding.')
        elseif skip_garden_load_wait then
            -- Already logged in (test / startfromhere / smart): only wait what's
            -- left of the arrival time since the last login/zone change.
            local elapsed = state.last_arrival_epoch and (os.time() - state.last_arrival_epoch) or config.login_wait_seconds
            local max_wait = math.max(config.login_wait_seconds - elapsed, 0)
            if max_wait > 0 then
                log('Zone: ' .. zone_name .. ' (Mog Garden) - ' .. elapsed .. 's since the last login/zone change - waiting until ' .. config.arrival_wait_seconds .. 's have passed, then polling for the Green Thumb Moogle (up to ' .. max_wait .. 's)...')
                local found = poll_for_furrow_entities(max_wait, config.furrow_poll_settle_seconds)
                if not state.running then return end
                if not found then garden_ok = garden_second_chance() end
            else
                -- v2.31.0: no time left to wait - still the 2x check.
                log('Zone: ' .. zone_name .. ' (Mog Garden) - checking the garden has loaded (Green Thumb Moogle 2x check)...')
                if not gh_garden_loaded() then garden_ok = garden_second_chance() end
            end
        else
            local max_wait = math.max(config.login_wait_seconds - config.zone_check_wait_seconds, 0)
            log('Zone: ' .. zone_name .. ' (Mog Garden) - waiting until ' .. config.arrival_wait_seconds .. 's after selecting the character, then polling for the Green Thumb Moogle (up to ' .. max_wait .. 's)...')
            local found = poll_for_furrow_entities(max_wait, config.furrow_poll_settle_seconds)
            if not state.running then return end
            if not found then garden_ok = garden_second_chance() end
        end
        if not state.running then return end
        if not garden_ok then
            record_startonce_result('skipped_not_loaded')
            record_next_due(0)
            return
        end

        local action_needed, next_due_epoch
        if force_full or state.force_harvest then
            action_needed, next_due_epoch = true, 0
        else
            action_needed, next_due_epoch = trigger_duecheck_and_wait()
        end
        if not state.running then return end

        if action_needed then
            local cmd = state.force_harvest and 'gh full force' or 'gh full'
            if seed_name then
                cmd = cmd .. ' "' .. seed_name .. '"'
                if fertilizer_name then
                    cmd = cmd .. ' "' .. fertilizer_name .. '"'
                end
            end

            local completed = trigger_pass_and_wait(cmd)
            if not state.running then return end
            record_startonce_result(completed and 'completed' or 'timeout')
        else
            log('Nothing due yet - skipping the pass this time.')
            record_startonce_result('skipped_not_due')
        end

        if not force_full then
            record_next_due(next_due_epoch)
        end

    else
        log('Zone: ' .. zone_name .. ' (id ' .. tostring(zone_id) .. ') - not the Mog Garden, skipping the furrow pass for this mule' .. (state.zone_needs_extra_logout_wait and (' (unrecognized zone - will wait up to ' .. config.unusual_zone_extra_logout_wait_seconds .. 's longer for the logout)') or '') .. '.')
        record_startonce_result('skipped_unusual_zone')
        record_next_due(0)
    end

    -- RoE objectives + Unity chat (GardenHelper; set_roe / unity_chat
    -- switches in characters.lua are checked there).
    if not state.running then return end
    trigger_roe_and_wait()

    -- Inventory (pop, send, rec, org) after the pass and RoE/Unity, in
    -- any zone - a step that can't work here logs an error (I e).
    -- Skipped when //gh full already ran inv (its inventory_after_full).
    if state.running and config.inventory_after_pass then
        if state.pass_inventory_done then
            log('Inventory: already done inside //gh full - skipping //gh inv auto.')
        else
            trigger_inventory_and_wait()
        end
    end
end

local function is_logged_in()
    local info = windower.ffxi.get_info()
    return (info and info.logged_in) or windower.ffxi.get_player() ~= nil
end

-- Slowdown guard: kind = 'logout' or 'login', seconds = how long it
-- took. Keeps the last slowdown_sample_count and the fastest since load,
-- then works out state.slowdown_extra (see config.slowdown_wait_factor).
local function add_slowdown_sample(kind, seconds)
    local samples = state[kind .. '_samples']
    samples[#samples + 1] = seconds
    while #samples > config.slowdown_sample_count do
        table.remove(samples, 1)
    end
    if not state[kind .. '_base'] or seconds < state[kind .. '_base'] then
        state[kind .. '_base'] = seconds
    end
    local function over(k)
        local list, base = state[k .. '_samples'], state[k .. '_base']
        if #list == 0 or not base then return 0 end
        local sum = 0
        for _, v in ipairs(list) do sum = sum + v end
        return math.max(0, sum / #list - base)
    end
    state.slowdown_extra = math.floor(math.max(over('logout'), over('login')) * config.slowdown_wait_factor + 0.5)
end

-- login / zone change event: YES -> logged in time (once per selection).
local function measure_login_time()
    if state.running and state.login_timer_epoch then
        add_slowdown_sample('login', os.time() - state.login_timer_epoch)
    end
    state.login_timer_epoch = nil
end

-- v2.46.0: the login time ends at the game's zone-in packet (0x00A) -
-- the first thing after YES. The 'login' event did not end it (12/1:
-- "last login 49-52s (fastest 6s)" = YES to the GardenHelper book trip's
-- zone change ~50s later), so the slowdown guard added 43-58s to the
-- next post-logout wait (70s instead of 30s) on most switches.
windower.register_event('incoming chunk', function(id)
    if id == 0x00A and state.login_timer_epoch then measure_login_time() end
end)

-- v2.43.0: frame watch for the character-select screen (prerender
-- fires on that screen too). A frame gap over charselect_stall_seconds =
-- still loading. (A field table, not more locals.)
-- v2.45.0: screen watcher hand-shake. request.txt = "<id>" while ML waits
-- at character select; the watcher writes "<id> <seconds>" to ready.txt.
FRAMES_FILES = {request = 'charselect_request.txt', ready = 'charselect_ready.txt',
    alive = 'charselect_watch_alive.txt', calib = 'charselect_calibration.json'}
FRAMES = {watch = false, start = 0, last = 0, last_stall = 0, stalls = 0, count = {}, maxgap = {}, info = {}, changes = {}}
windower.register_event('prerender', function()
    if not FRAMES.watch then return end
    local now = os.clock()
    if FRAMES.last > 0 and now - FRAMES.last > (config.charselect_stall_seconds or 0.25) then
        FRAMES.last_stall = now
        FRAMES.stalls = FRAMES.stalls + 1
    end
    -- v2.44.0: per-second frame count and slowest frame (ms)
    local b = math.floor(now - FRAMES.start)
    FRAMES.count[b] = (FRAMES.count[b] or 0) + 1
    if FRAMES.last > 0 then
        local gap = math.floor((now - FRAMES.last) * 1000 + 0.5)
        if gap > (FRAMES.maxgap[b] or 0) then FRAMES.maxgap[b] = gap end
    end
    FRAMES.last = now
end)

-- v2.47.0: start the screen watcher if it isn't running (heartbeat older
-- than 10s). Two starts that never came alive = stop trying until reload.
FRAMES.launches, FRAMES.launch_fails = 0, 0
function FRAMES.ensure_watcher()
    if (config.charselect_screen or 'measure') == 'off' or config.charselect_watch_autostart == false then return end
    if FRAMES.launch_fails >= 2 then return end
    local dir = windower.addon_path .. 'data/'
    local f = io.open(dir .. FRAMES_FILES.alive, 'r')
    local beat = f and tonumber((f:read('*l') or ''):match('^(%d+)')) or nil
    if f then f:close() end
    if beat and os.time() - beat < 10 then
        FRAMES.launched_at = nil
        return
    end
    if FRAMES.launched_at then
        -- started earlier but no heartbeat: did not come up
        FRAMES.launch_fails = FRAMES.launch_fails + 1
        FRAMES.launched_at = nil
        if FRAMES.launch_fails >= 2 then
            error_log('Screen watcher: started twice but never answered - not trying again until //lua r mulelogger. Check that "' ..
                tostring(config.charselect_watch_command) .. ' tools\\charselect_watch.py watch" runs in a command prompt (see data/charselect_watch.log).')
            return
        end
    end
    local cf = io.open(dir .. FRAMES_FILES.calib, 'r')
    if not cf then
        if not FRAMES.no_calib_said then
            log('Screen watcher: not calibrated yet (py tools\\charselect_watch.py calibrate) - not starting it.')
            FRAMES.no_calib_said = true
        end
        return
    end
    cf:close()
    if type(os.execute) ~= 'function' then
        if not FRAMES.no_exec_said then
            error_log('Screen watcher: this Windower Lua cannot start programs (os.execute missing) - start it yourself: ' ..
                tostring(config.charselect_watch_command) .. ' tools\\charselect_watch.py watch')
            FRAMES.no_exec_said = true
        end
        FRAMES.launch_fails = 2
        return
    end
    local script = (windower.addon_path .. 'tools/charselect_watch.py'):gsub('/', '\\')
    local cmd = string.format('start "" /min %s "%s" watch %s', tostring(config.charselect_watch_command or 'pyw'), script, tostring(config.charselect_watch_args or ''))
    local ok, err = pcall(os.execute, cmd)
    FRAMES.launches = FRAMES.launches + 1
    FRAMES.launched_at = os.clock()
    log('Screen watcher: not running - started it (' .. tostring(config.charselect_watch_command) .. ' charselect_watch.py watch' ..
        (ok and '' or (', error: ' .. tostring(err))) .. ').')
end

-- v2.48.0: pol.exe memory guard (see pol_memory_* in config).
POLMEM = {laa = false}
function POLMEM.start()
    POLMEM.result = nil
    if config.pol_memory_guard == false then return end
    local gh_dir = (windower.addon_path:gsub('MuleLogger[/\\]?$', (config.gardenhelper_addon_folder or 'GardenHelper') .. '/'))
    POLMEM.script = gh_dir .. 'memcheck_pol.vbs'
    POLMEM.file = gh_dir .. 'data/pol_memory.txt'
    local f = io.open(POLMEM.script, 'r')
    if not f then
        if not POLMEM.missing_said then
            log('pol.exe memory guard: GardenHelper\'s memcheck_pol.vbs is missing - run //gh memory once to create it.')
            POLMEM.missing_said = true
        end
        POLMEM.file = nil
        return
    end
    f:close()
    os.remove(POLMEM.file)
    if not pcall(windower.open_url, (POLMEM.script:gsub('/', '\\'))) then POLMEM.file = nil end
end
function POLMEM.poll()
    if not POLMEM.file or POLMEM.result then return end
    local f = io.open(POLMEM.file, 'r')
    if not f then return end
    local text = f:read('*a') or ''
    f:close()
    if not text:find('end', 1, true) then return end
    local any, self_v
    local n = 0
    for _, _, _, virt, who in text:gmatch('(%d+) (%d+) (%d+) (%d+) (%a+)') do
        n = n + 1
        local v = tonumber(virt) / 1048576
        if who == 'self' then self_v = v end
        any = v
    end
    POLMEM.result = self_v or (n == 1 and any) or false
end
-- After the post-logout wait: log the reading; true = stop the run here.
function POLMEM.verdict()
    if config.pol_memory_guard == false or not POLMEM.file then return false end
    POLMEM.poll()
    local v = POLMEM.result
    if not v then return false end
    if v > 2100 then POLMEM.laa = true end
    local add = POLMEM.laa and 2048 or 0
    local warn, stop = (config.pol_memory_warn_mb or 1800) + add, (config.pol_memory_stop_mb or 1900) + add
    local line = string.format('pol.exe memory: %.0f MB of %d MB address space (stop at %d MB).', v, POLMEM.laa and 4096 or 2048, stop)
    if v >= stop and config.pol_memory_stop_run == true then
        error_log(line .. ' Stopping the run here at character select before the game runs out and crashes - restart the game, then //ml smart again.')
        pcall(windower.play_sound, windower.addon_path .. 'data/alert.wav')
        return true
    elseif v >= stop then
        error_log(line .. ' Past the stop line - carrying on (pol_memory_stop_run = false); a crash is likely soon.')
    elseif v >= warn then
        error_log(line .. ' Getting close - plan a game restart soon.')
    else
        log(line)
    end
    return false
end

-- v2.50.0: lean mode (see lean_* in config).
LEAN = {FILE = windower.addon_path .. 'data/lean_state.lua'}
-- Addon name as //lua memory shows it (_addon.name, e.g. 'XIV Bar') ->
-- its folder (xivbar), which is what lua load/unload takes.
function LEAN.folder(name)
    local base = windower.windower_path .. 'addons/'
    for _, c in ipairs({name, (name:gsub('%s', ''))}) do
        if windower.dir_exists and windower.dir_exists(base .. c) then return c end
    end
    return (name:gsub('%s', ''))
end
function LEAN.save()
    if not LEAN.active then os.remove(LEAN.FILE) return end
    local f = io.open(LEAN.FILE, 'w')
    if not f then return end
    local parts = {}
    for _, n in ipairs(LEAN.active.addons or {}) do table.insert(parts, string.format('%q', n)) end
    f:write('-- Written by MuleLogger lean mode: addons unloaded for the run, loaded back when it ends.\n' ..
        'return {addons = {' .. table.concat(parts, ', ') .. '}, drawdistance = ' .. tostring(tonumber(LEAN.active.drawdistance) or 'nil') .. '}\n')
    f:close()
end
function LEAN.load_saved()
    local chunk = loadfile(LEAN.FILE)
    if not chunk then return end
    local ok, t = pcall(chunk)
    if ok and type(t) == 'table' and type(t.addons) == 'table' then LEAN.active = t end
end
-- Names of the loaded addons: sends //lua memory and reads its lines from
-- console.log (the console can't be read any other way). nil = no lines.
function LEAN.loaded_addons()
    local path = windower.windower_path .. 'console.log'
    local f = io.open(path, 'rb')
    if not f then return nil end
    local start = f:seek('end')
    f:close()
    windower.send_command('lua memory')
    local names, waited, last_n, quiet = {}, 0, -1, 0
    while waited < 8 do
        coroutine.sleep(0.25)
        waited = waited + 0.25
        local g = io.open(path, 'rb')
        if g then
            g:seek('set', start)
            local text = g:read('*a') or ''
            g:close()
            local after = text:match('Addon memory usage:(.*)$')
            names = {}
            for line in (after or ''):gmatch('[^\r\n]+') do
                local name = line:match('^.->%s+(.-)%s+Memory:') or line:match('^%s*(.-)%s+Memory:')
                if name and name ~= '' then table.insert(names, name) end
            end
        end
        if #names > 0 then
            if #names == last_n then
                quiet = quiet + 0.25
                if quiet >= 1 then break end
            else
                last_n, quiet = #names, 0
            end
        end
    end
    return #names > 0 and names or nil
end
function LEAN.start()
    if LEAN.active or LEAN.busy then return end
    LEAN.busy = true
    local names = LEAN.loaded_addons()
    if not names then
        log('Lean mode: could not read the loaded addons (no //lua memory lines in console.log - console_log 1 in init.txt?) - this run keeps everything loaded.')
        LEAN.failed, LEAN.busy = true, false
        return
    end
    -- v2.63.0 (Mark): Bridge always stays (remote status / commands)
    local keep = {mulelogger = true, bridge = true, [(config.gardenhelper_addon_folder or 'GardenHelper'):lower()] = true}
    for _, n in ipairs(config.lean_keep or {}) do keep[tostring(n):lower()] = true end
    for n in pairs(LEAN.extra_keep or {}) do keep[n] = true end   -- v2.56.0: //ml buy shank1 keeps autoattack
    local off = {}
    for _, name in ipairs(names) do
        local folder = LEAN.folder(name)
        if not keep[name:lower()] and not keep[folder:lower()] then table.insert(off, folder) end
    end
    LEAN.active = {addons = off, drawdistance = tonumber(config.lean_drawdistance) and tonumber(config.lean_drawdistance_restore) or nil}
    LEAN.save()
    for _, folder in ipairs(off) do
        windower.send_command('lua unload ' .. folder)
        coroutine.sleep(0.2)
    end
    if tonumber(config.lean_drawdistance) then windower.send_command('drawdistance set ' .. tonumber(config.lean_drawdistance)) end
    log(string.format('Lean mode: unloaded %d addon(s) for this run%s%s - loaded back %ds after the run ends (//ml lean off = now).',
        #off, #off > 0 and (' (' .. table.concat(off, ', ') .. ')') or '',
        tonumber(config.lean_drawdistance) and (', draw distance ' .. tonumber(config.lean_drawdistance)) or '',
        tonumber(config.lean_end_delay_seconds) or 60))
    LEAN.busy = false
end
function LEAN.restore(why)
    if not LEAN.active or LEAN.busy then return end
    LEAN.busy = true
    local list = LEAN.active.addons or {}
    for _, folder in ipairs(list) do
        windower.send_command('lua load ' .. folder)
        coroutine.sleep(0.3)
    end
    if tonumber(LEAN.active.drawdistance) then windower.send_command('drawdistance set ' .. tonumber(LEAN.active.drawdistance)) end
    log(string.format('Lean mode: %s - loaded %d addon(s) back%s.', why or 'run ended', #list,
        tonumber(LEAN.active.drawdistance) and (', draw distance ' .. tonumber(LEAN.active.drawdistance)) or ''))
    LEAN.active = nil
    LEAN.save()
    LEAN.busy = false
end

-- v2.44.0: Windower's get_info() fields that changed since the last look
-- (clock-like fields left out), noted with the second they changed.
FRAMES.SKIP = {time = true, moon = true, moon_phase = true, day = true, weather = true}
function FRAMES.probe_info()
    local ok, info = pcall(windower.ffxi.get_info)
    if not ok or type(info) ~= 'table' then return end
    local t = os.clock() - FRAMES.start
    for k, v in pairs(info) do
        if not FRAMES.SKIP[k] and type(v) ~= 'table' and type(v) ~= 'function' then
            local sv = tostring(v)
            if FRAMES.info[k] ~= sv then
                table.insert(FRAMES.changes, string.format('%.1fs %s=%s', t, tostring(k), sv))
                FRAMES.info[k] = sv
            end
        end
    end
    -- also whether the game thinks a player exists / the screen size
    local p = windower.ffxi.get_player()
    local ps = p and tostring(p.name) or 'nil'
    if FRAMES.info['(player)'] ~= ps then
        table.insert(FRAMES.changes, string.format('%.1fs player=%s', t, ps))
        FRAMES.info['(player)'] = ps
    end
end

function FRAMES.write_log(used)
    local secs = math.floor(used)
    local fps, gaps = {}, {}
    for i = 0, secs do
        fps[#fps + 1] = tostring(FRAMES.count[i] or 0)
        gaps[#gaps + 1] = tostring(FRAMES.maxgap[i] or 0)
    end
    local dir = windower.addon_path .. 'data/'
    local f = io.open(dir .. 'charselect.log', 'a')
    if not f then return end
    f:write(os.date('%Y-%m-%d %H:%M:%S') .. string.format('  after logout of %s, waited %.1fs\n', tostring(state.last_logout_name or '?'), used))
    f:write('  frames/s:      ' .. table.concat(fps, ' ') .. '\n')
    f:write('  slowest ms:    ' .. table.concat(gaps, ' ') .. '\n')
    f:write('  info changes:  ' .. (#FRAMES.changes > 0 and table.concat(FRAMES.changes, ' | ') or 'none') .. '\n')
    f:close()
end

-- post_logout_wait_seconds, plus whatever cursor misses have added
-- (capped at cursor_miss_max_logout_wait_seconds), plus the slowdown
-- guard's extra - never above max_post_logout_wait_seconds.
local function current_post_logout_wait()
    local base = config.post_logout_wait_seconds
    local miss_cap = math.max(config.cursor_miss_max_logout_wait_seconds, base)
    local wait = math.min(base + state.logout_wait_bonus, miss_cap) + state.slowdown_extra
    return math.min(wait, math.max(config.max_post_logout_wait_seconds, base))
end

-- /logout, wait until the character has ACTUALLY logged out, then
-- current_post_logout_wait() before any character-select key.
-- - Never sooner than logout_min_seconds_after_login after a login.
-- - Refused "at this time" (still loading): wait and /logout again, up
--   to logout_not_ready_max_seconds.
-- - Refused otherwise (a menu such as the Delivery Box still open):
--   Escape presses and another /logout, up to logout_retries.
-- Never logged out = error, state.running = false (no keys are sent into
-- the game). Returns true once logged out.
local function logout_current_character()
    record_gil()

    if state.last_arrival_epoch then
        local since = os.time() - state.last_arrival_epoch
        local wait = config.logout_min_seconds_after_login - since
        if wait > 0 then
            log('Logged in only ' .. since .. 's ago - waiting ' .. wait .. 's for the login to finish before /logout...')
            coroutine.sleep(wait)
            if not state.running then return false end
        end
    end

    log('Logging out...')
    local max_wait = config.logout_confirm_timeout_seconds
    -- v2.64.1: from the zone now - it was only set by a garden pass, so
    -- //ml login from the field gave up during the 30s countdown.
    do
        local info = windower.ffxi.get_info()
        if info and info.zone then
            state.zone_needs_extra_logout_wait = info.zone ~= MOG_GARDEN_ZONE_ID and not info.mog_house
        end
    end
    if state.zone_needs_extra_logout_wait then
        max_wait = max_wait + config.unusual_zone_extra_logout_wait_seconds
    end

    local logged_out, took = false, nil
    local attempt, not_ready_spent = 0, 0
    state.last_logout_name = (windower.ffxi.get_player() or {}).name   -- v2.44.0 (charselect.log)
    local cancelled = 0
    -- The countdown is running: a line in the last 9s, or the last one said
    -- 5s or less (then nothing more comes until the logout itself).
    local function counting()
        local c = state.logout_countdown
        return c ~= nil and os.clock() - c.at < (c.left <= 5 and 20 or 9)
    end
    while true do
        state.logout_refused = false
        state.logout_not_ready = false
        state.logout_countdown = nil
        windower.chat.input('/logout')
        local waited = 0
        -- never a second /logout while it counts down: that cancels it
        while counting() or (waited < max_wait and not state.logout_countdown) do
            coroutine.sleep(0.5)
            waited = waited + 0.5
            if not is_logged_in() then
                logged_out, took = true, waited
                break
            end
            -- Refused: no point waiting out the rest of max_wait.
            if (state.logout_refused or state.logout_not_ready) and waited >= 2 then break end
        end
        if logged_out or not state.running then break end

        if state.logout_countdown and cancelled < 5 then
            cancelled = cancelled + 1
            log('The logout countdown was interrupted with ' .. state.logout_countdown.left .. 's left (attacked / moved?) - /logout again (' .. cancelled .. '/5)...')
            coroutine.sleep(2)
            if not state.running then break end
        elseif state.logout_not_ready and not state.logout_refused and
            not_ready_spent < config.logout_not_ready_max_seconds then
            not_ready_spent = not_ready_spent + waited + config.logout_not_ready_retry_seconds
            log('/logout: the game is not ready yet ("at this time") - trying again in ' .. config.logout_not_ready_retry_seconds .. 's (' .. math.floor(not_ready_spent) .. '/' .. config.logout_not_ready_max_seconds .. 's)...')
            coroutine.sleep(config.logout_not_ready_retry_seconds)
            if not state.running then break end
        else
            attempt = attempt + 1
            if attempt > config.logout_retries then break end
            log('Still logged in - /logout ' .. (state.logout_refused and 'was refused (a menu is open)' or 'did not go through') .. '. Pressing Escape ' .. config.logout_escape_presses .. 'x and trying /logout again (' .. attempt .. '/' .. config.logout_retries .. ')...')
            for _ = 1, config.logout_escape_presses do
                press_key('escape', 0.8)
            end
            if not state.running then return false end
        end
    end

    if not logged_out then
        if state.running then
            error_log('Could not log out (still logged in after ' .. (attempt + 1) .. ' tries' .. (not_ready_spent > 0 and (', ' .. math.floor(not_ready_spent) .. 's of "not ready"') or '') .. ') - stopping so no character-select keys go into the game.')
        end
        state.running = false
        return false
    end

    -- An unusual zone has a 30s countdown - not a slowdown.
    if not state.zone_needs_extra_logout_wait then
        add_slowdown_sample('logout', took)
    end
    local wait = current_post_logout_wait()
    -- v2.43.0: watch the frames from here (see charselect_* in config)
    FRAMES.start, FRAMES.last, FRAMES.last_stall, FRAMES.stalls, FRAMES.watch = os.clock(), 0, os.clock(), 0, true
    FRAMES.count, FRAMES.maxgap, FRAMES.info, FRAMES.changes = {}, {}, {}, {}   -- v2.44.0
    if config.charselect_probe ~= false then FRAMES.probe_info() end
    -- v2.45.0: ask the screen watcher (tools/charselect_watch.py)
    FRAMES.screen_ready, FRAMES.request_id = nil, nil
    pcall(FRAMES.ensure_watcher)   -- v2.47.0: start it if it isn't running
    pcall(POLMEM.start)            -- v2.48.0: pol.exe memory reading (read during the wait)
    if (config.charselect_screen or 'measure') ~= 'off' then
        FRAMES.request_id = string.format('%d-%d', os.time(), math.random(100000, 999999))
        local rf = io.open(windower.addon_path .. 'data/' .. FRAMES_FILES.request, 'w')
        if rf then rf:write(FRAMES.request_id .. '\n') rf:close() end
    end
    local last_login = state.login_samples[#state.login_samples]
    log(string.format('Logged out in %.1fs (fastest %.1fs)', took, state.logout_base or took) ..
        (last_login and string.format(', last login %ds (fastest %ds)', last_login, state.login_base or last_login) or '') ..
        ' - waiting ' .. wait .. 's before character select' ..
        (state.slowdown_extra > 0 and (' (incl. +' .. state.slowdown_extra .. 's slowdown)') or '') ..
        (config.charselect_use_frames and ' (or less once its frames are steady)' or '') .. '.')
    local steady_at
    while os.clock() - FRAMES.start < wait and state.running do
        coroutine.sleep(0.25)
        if config.charselect_probe ~= false then FRAMES.probe_info() end
        local now = os.clock()
        local since_start = now - FRAMES.start
        local steady = FRAMES.last > 0 and now - FRAMES.last_stall >= (config.charselect_steady_seconds or 4)
            and now - FRAMES.last < 0.5
        if steady and not steady_at then steady_at = FRAMES.last_stall - FRAMES.start end
        if not steady then steady_at = nil end
        if config.charselect_use_frames and steady and since_start >= (config.charselect_min_seconds or 10) then
            break
        end
        -- v2.45.0: the screen watcher's answer (or //ml charselect ready)
        if FRAMES.request_id and not FRAMES.screen_ready then
            local f = io.open(windower.addon_path .. 'data/' .. FRAMES_FILES.ready, 'r')
            if f then
                local line = f:read('*l') or ''
                f:close()
                if line:match('^(%S+)') == FRAMES.request_id then FRAMES.screen_ready = since_start end
            end
        end
        pcall(POLMEM.poll)
        if config.charselect_screen == 'use' and FRAMES.screen_ready
            and since_start >= math.max(FRAMES.screen_ready + (config.charselect_screen_settle_seconds or 1), config.charselect_screen_min_seconds or 3) then
            break
        end
    end
    FRAMES.watch = false
    if FRAMES.request_id then
        os.remove(windower.addon_path .. 'data/' .. FRAMES_FILES.request)
        log(FRAMES.screen_ready and string.format('Character select: the screen watcher said ready at %.1fs (%s).', FRAMES.screen_ready,
                config.charselect_screen == 'use' and 'used' or 'measuring only - charselect_screen = \'measure\'')
            or 'Character select: no "ready" from the screen watcher (tools/charselect_watch.py not running?).')
    end
    FRAMES.request_id = nil
    -- v2.48.0: stop at character select before pol.exe runs out of memory
    local okv, stop_now = pcall(POLMEM.verdict)
    if okv and stop_now then state.running = false end
    local used = os.clock() - FRAMES.start
    if config.charselect_probe ~= false then pcall(FRAMES.write_log, used) end
    log(string.format('Character select: frames steady at %s (%d stall(s)); waited %.0fs%s.',
        steady_at and string.format('%.1fs', steady_at) or 'never', FRAMES.stalls, used,
        config.charselect_use_frames and '' or ' (measuring only - charselect_use_frames is off)'))
    return state.running
end

local function run_one_mule(mule_number, seed_name, fertilizer_name)
    state.current_mule = mule_number
    log('--- Mule ' .. mule_number .. ' of ' .. state.total_mules .. ' ---')

    -- Down, Enter, Enter (the second Enter confirms YES).
    press_key('down', config.down_key_delay)
    confirm_character_selection()

    log('Logging in - waiting ' .. config.zone_check_wait_seconds .. 's before checking the zone...')
    coroutine.sleep(config.zone_check_wait_seconds)
    if not state.running then return end

    run_pass_for_current_character(seed_name, fertilizer_name)
    if not state.running then return end

    coroutine.sleep(config.post_pass_buffer_seconds)
    if not state.running then return end

    logout_current_character()
end

-- Mules start_index..total_mules (Down once per mule). loop_forever
-- wraps back to mule 1 (the character list wraps too) until //ml stop.
local function mule_loop(seed_name, fertilizer_name, start_index, loop_forever)
    local i = start_index or 1

    while state.running and not state.finish_requested do
        if i > state.total_mules then
            if not loop_forever then
                break
            end
            log('Completed a full rotation of ' .. state.total_mules .. ' mule(s) - looping back to mule 1 (//ml stop to end).')
            i = 1
        end

        run_one_mule(i, seed_name, fertilizer_name)
        i = i + 1
    end

    if state.finish_requested then
        state.running = false
        state.finish_requested = false
        log('Finished the current mule and logged it out, per //ml finish - stopped instead of continuing to the next mule.')
    elseif state.running then
        state.running = false
        log('All ' .. state.total_mules .. ' mule(s) complete.')
    else
        log('Stopped.')
    end
end

-- Reads a Windower config settings.xml into {section = {field = value
-- string}} (empty <field /> = ''), or nil if missing/unreadable. Only for
-- these flat two-level files.
local function read_flat_settings_xml(path)
    local file = io.open(path, 'r')
    if not file then
        return nil
    end
    local text = file:read('*a')
    file:close()

    local body = text:match('<settings>(.*)</settings>')
    if not body then
        return nil
    end

    local sections = {}
    for name, section_body in body:gmatch('<(%a[%w_]*)>(.-)</%1>') do
        local fields = {}
        for field, value in section_body:gmatch('<(%a[%w_]*)>([^<]*)</%1>') do
            fields[field] = value
        end
        for field in section_body:gmatch('<(%a[%w_]*)%s*/>') do
            if fields[field] == nil then
                fields[field] = ''
            end
        end
        sections[name] = fields
    end

    return sections
end

-- A character's furrow ETA from its per-furrow fields (v2.8.0), the same
-- rule GardenHelper v2.10.0 uses: due when the LAST unlocked furrow is
-- ready, so one login harvests every furrow and they stay on the same
-- timing (was: the soonest furrow - logging in for furrow 1 while furrow 2
-- was still growing split them apart). A furrow that is empty / has no
-- usable data = READY (needs a visit). Furrows more than harvest_time
-- apart (e.g. a slow multi-harvest seed) fall back to the soonest time.
-- Returns 'READY' / epoch, or nil to keep GardenHelper's saved fields.
local function furrow_latest_eta(fields, harvest_time, now)
    local earliest, latest, any = nil, nil, false
    for i = 1, 3 do
        local st = fields['furrow_' .. i .. '_state'] or 'unknown'
        if st ~= 'not_found' then
            any = true
            if st == 'ready' or st == 'growing_unfertilized' or st == 'growing_fertilized' then
                local at = tonumber(fields['furrow_' .. i .. '_harvest_epoch']) or 0
                if at <= 0 then
                    return nil
                end
                if not earliest or at < earliest then earliest = at end
                if not latest or at > latest then latest = at end
            else
                return 'READY'
            end
        end
    end
    if not any or not latest then
        return nil
    end
    local eta = (latest - earliest > harvest_time) and earliest or latest
    return (eta <= now) and 'READY' or eta
end

-- GardenHelper's settings.xml as Windower reads it: each character
-- section falls back to <global> for fields it doesn't list (the config
-- library only writes values that differ from <global>).
local function read_gardenhelper_settings_xml(path)
    local sections = read_flat_settings_xml(path)
    if not sections then
        return nil
    end
    local global = sections.global
    if global then
        for name, fields in pairs(sections) do
            if name ~= 'global' then
                for field, value in pairs(global) do
                    if fields[field] == nil then
                        fields[field] = value
                    end
                end
            end
        end
    end
    -- Furrow ETA = when the LAST furrow is ready (furrow_latest_eta), so
    -- saved snapshots from older GardenHelper versions are right too.
    do
        local chars = load_gh_file('characters.lua') or {}
        local defaults = chars.defaults or {}
        local overrides = chars.overrides or {}
        local now = os.time()
        for name, fields in pairs(sections) do
            -- Only characters GardenHelper has saved a furrow ETA for (a
            -- blank one = never run there / no garden - left alone).
            if name ~= 'global' and (fields.furrow_next_ready_at or '') ~= '' then
                local o = overrides[name] or {}
                local harvest_time = tonumber(o.harvest_time or defaults.harvest_time) or 3600
                local eta = furrow_latest_eta(fields, harvest_time, now)
                if eta == 'READY' then
                    fields.furrow_next_ready_at = 'READY'
                    fields.furrow_next_ready_epoch = '0'
                elseif eta then
                    fields.furrow_next_ready_at = os.date('%Y-%m-%d %H:%M:%S', eta)
                    fields.furrow_next_ready_epoch = tostring(eta)
                end
            end
        end
    end
    -- characters.lua wins: a switched-off module reads as disabled, furrow =
    -- false clears the ETA, and every garden module off = no garden (Tier 5).
    for name, sw in pairs(CHAR_SWITCHES.load()) do
        local fields = sections[name]
        if fields and name ~= 'global' then
            local all_off = true
            for _, key in ipairs(CHAR_SWITCHES.GARDEN) do
                if sw[key] == false then
                    fields[key .. '_disabled'] = 'true'
                else
                    all_off = false
                end
            end
            if sw.furrow == false then
                fields.furrow_next_ready_at = ''
                fields.furrow_next_ready_epoch = '0'
            end
            if all_off then
                sections[name] = nil
            end
        end
    end
    return sections
end

-- Rewrites fields in every character section of a flat settings.xml
-- (never <global>). field_assignments = {field = value} (false = blank)
-- or function(section_name, fields) -> assignments or nil (skip). Missing
-- fields are added. Written to a .tmp first, the old file kept as
-- backup/<name>.bak. Returns true + sections changed, or false + error.
local function escape_lua_pattern(s)
    return (s:gsub('[%(%)%.%%%+%-%*%?%[%]%^%$]', '%%%1'))
end

local function reset_fields_in_settings_xml(path, field_assignments)
    local file = io.open(path, 'r')
    if not file then
        return false, 'file not found: ' .. path
    end
    local text = file:read('*a')
    file:close()

    local head_pos = text:find('<settings>', 1, true)
    local tail_pos = text:find('</settings>', 1, true)
    if not head_pos or not tail_pos then
        return false, 'could not find <settings>...</settings> in ' .. path
    end

    local before = text:sub(1, head_pos + #'<settings>' - 1)
    local body = text:sub(head_pos + #'<settings>', tail_pos - 1)
    local after = text:sub(tail_pos)

    local sections_touched = 0
    local new_body = body:gsub('<(%a[%w_]*)>(.-)</%1>', function(name, section_body)
        if name == 'global' then
            return '<' .. name .. '>' .. section_body .. '</' .. name .. '>'
        end

        local section_modified = false
        local assignments = field_assignments
        if type(field_assignments) == 'function' then
            local fields = {}
            for f, v in section_body:gmatch('<(%a[%w_]*)>([^<]*)</%1>') do fields[f] = v end
            for f in section_body:gmatch('<(%a[%w_]*)%s*/>') do if fields[f] == nil then fields[f] = '' end end
            assignments = field_assignments(name, fields)
            if not assignments then
                return '<' .. name .. '>' .. section_body .. '</' .. name .. '>'
            end
        end
        for field, new_value in pairs(assignments) do
            local escaped_field = escape_lua_pattern(field)
            local replacement
            if new_value == false then
                replacement = '<' .. field .. ' />'
            else
                replacement = '<' .. field .. '>' .. new_value .. '</' .. field .. '>'
            end
            local escaped_replacement = replacement:gsub('%%', '%%%%')

            local updated, n1 = section_body:gsub('<' .. escaped_field .. '>[^<]*</' .. escaped_field .. '>', escaped_replacement)
            if n1 > 0 then
                section_body = updated
                section_modified = true
            end

            local updated2, n2 = section_body:gsub('<' .. escaped_field .. '%s*/>', escaped_replacement)
            if n2 > 0 then
                section_body = updated2
                section_modified = true
            end

            -- Not in this section yet (only values differing from <global> are
            -- written): add it.
            if n1 == 0 and n2 == 0 then
                section_body = section_body:gsub('%s*$', '') .. '\n        ' .. replacement .. '\n    '
                section_modified = true
            end
        end
        if section_modified then
            sections_touched = sections_touched + 1
        end
        return '<' .. name .. '>' .. section_body .. '</' .. name .. '>'
    end)

    -- Write-then-swap so a failed write never leaves a broken settings.xml.
    local tmp_path = path .. '.tmp'
    local out = io.open(tmp_path, 'w')
    if not out then
        return false, 'could not open ' .. tmp_path .. ' for writing'
    end
    local write_ok, write_err = out:write(before .. new_body .. after)
    local close_ok, close_err = out:close()
    if not write_ok then
        os.remove(tmp_path)
        return false, 'failed writing ' .. tmp_path .. ': ' .. tostring(write_err)
    end
    if close_ok == false then
        os.remove(tmp_path)
        return false, 'failed closing ' .. tmp_path .. ': ' .. tostring(close_err)
    end

    local addon_dir = path:match('^(.*[/\\])data[/\\][^/\\]+$') or path:match('^(.*[/\\])') or ''
    local bak_dir = addon_dir .. 'backup/'
    if windower.dir_exists and not windower.dir_exists(bak_dir) and windower.create_dir then
        pcall(windower.create_dir, bak_dir)
    end
    local bak_path = bak_dir .. (path:match('([^/\\]+)$') or 'settings.xml') .. '.bak'
    os.remove(bak_path) -- clear any stale backup from an earlier reset - fine if it doesn't exist

    local backed_up, backup_err = os.rename(path, bak_path)
    if not backed_up then
        os.remove(tmp_path)
        return false, 'could not back up ' .. path .. ' before writing (nothing changed): ' .. tostring(backup_err)
    end

    local swapped_in, swap_err = os.rename(tmp_path, path)
    if not swapped_in then
        os.rename(bak_path, path)
        return false, 'could not move updated data into place (original restored): ' .. tostring(swap_err)
    end

    return true, sections_touched
end

-- //ml status name column: "Bonevf" from "bonevf", nicknames for long names.
local NICKNAMES = {
    shadowhammer = 'Shadow'
}

local function display_name(name)
    if NICKNAMES[name] then
        return NICKNAMES[name]
    end
    return (name:gsub('^%l', string.upper))
end

-- //ml status gil column: 1.3M, 450K, 820 (rounded down so 999,999 isn't
-- 1000K); ? = never read (the character hasn't logged in since v2.11.0).
local function format_gil(value)
    local g = tonumber(value)
    if not g or g < 0 then
        return '?'
    end
    if g >= 1000000 then
        return string.format('%.1fM', math.floor(g / 100000) / 10)
    elseif g >= 1000 then
        return math.floor(g / 1000) .. 'K'
    end
    return tostring(math.floor(g))
end

-- "YYYY-MM-DD HH:MM:SS" -> "M/D HH:MMam" (hour padded to 2 so rows line up).
local function format_short_datetime(s)
    if not s or s == '' then
        return nil
    end
    local month, day, hour, minute = s:match('^%d%d%d%d%-(%d%d)%-(%d%d) (%d%d):(%d%d)')
    if not month then
        return s
    end
    local h = tonumber(hour)
    local ampm = (h < 12) and 'am' or 'pm'
    local h12 = h % 12
    if h12 == 0 then h12 = 12 end
    local h12_text = string.format('%2d', h12)
    return tonumber(month) .. '/' .. tonumber(day) .. ' ' .. h12_text .. ':' .. minute .. ampm
end

-- //ml status module letter: S switched off, U unknown / never recorded,
-- D done today, N not done today. Worked out from the harvest date vs
-- today's garden day (the *_done_today snapshot goes stale at reset).
local function module_status_code(fh, prefix)
    if not fh then
        return 'U'
    end
    if fh[prefix .. '_disabled'] == 'true' then
        return 'S'
    end
    if fh[prefix .. '_unknown'] == 'true' then
        return 'U'
    end
    if (fh[prefix .. '_last_harvested_date'] or '') == get_garden_day_string() then
        return 'D'
    end
    local rank = tonumber(fh[prefix .. '_last_rank']) or 0
    local ever_harvested = fh[prefix .. '_last_harvested_at'] and fh[prefix .. '_last_harvested_at'] ~= ''
    if rank == 0 and not ever_harvested then
        return 'U'
    end
    return 'N'
end

-- Books: C checked, P purchased, B broke (not enough gil), N not checked
-- today, F gave up today, S books = false, U reset / unknown.
local function books_status_code(fh)
    if not fh then
        return 'N'
    end
    if fh.books_disabled == 'true' then
        return 'S'
    end
    local checked_today = (fh.books_last_checked_date or '') == get_garden_day_string()
    if not checked_today and (fh.books_gave_up_date or '') == get_garden_day_string() then
        return 'F'
    end
    if fh.books_unknown == 'true' then
        return 'U'
    end
    if not checked_today then
        return 'N'
    end
    local r = fh.books_last_result or ''
    if r == 'purchased' then return 'P' end
    if r == 'broke' then return 'B' end
    if r == 'checked' then return 'C' end
    return 'N'
end

-- Assistant contracts (GardenHelper employment.lua, employ_... fields).
-- EXTEND.days_left(fh): lowest contract days left among the recruited
-- assistants (the last reading minus the garden days since), nil = none
-- recruited, false = one recruited but never read.
local EXTEND = {}
function EXTEND.day_num(day_string)
    local y, m, d = tostring(day_string or ''):match('^(%d+)%-(%d+)%-(%d+)$')
    if not y then return nil end
    return math.floor(os.time({year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12}) / 86400 + 0.5)
end
EXTEND.LABELS = {kuyin = 'Kuyin', susuroon = 'Susuroon', yeestog = 'Yeestog'}
-- v2.32.0: every recruited assistant: {key, label, days} (days = days
-- left today, false = never read).
function EXTEND.assistants(fh)
    local list = {}
    if not fh then return list end
    local now = EXTEND.day_num(get_garden_day_string())
    for _, k in ipairs({'kuyin', 'susuroon', 'yeestog'}) do
        if fh['employ_' .. k .. '_recruited'] == 'y' then
            local d = tonumber(fh['employ_' .. k .. '_days'] or '')
            local seen = EXTEND.day_num(fh['employ_' .. k .. '_days_date'])
            if not d or d < 0 or not seen or not now then
                d = false
            else
                d = math.max(0, d - math.max(0, now - seen))
            end
            table.insert(list, {key = k, label = EXTEND.LABELS[k], days = d})
        end
    end
    return list
end
function EXTEND.days_left(fh)
    if not fh then return nil end
    local lowest, unknown = nil, false
    for _, a in ipairs(EXTEND.assistants(fh)) do
        if a.days == false then
            unknown = true
        elseif not lowest or a.days < lowest then
            lowest = a.days
        end
    end
    if unknown then return false end
    return lowest
end
-- v2.32.0: weeks that bring days within 7 of target without going past
-- (0 = already within 7 days).
function EXTEND.weeks(days, target)
    return math.max(0, math.floor((target - days) / 7))
end

-- Recruited count + E error on the last check, X contract extension
-- needed (an assistant under extend_min_days, the same as //ml extend), Y checked today, N not today.
local function employment_status_code(fh)
    if not fh then
        return '0', 'N'
    end
    local count = tostring(tonumber(fh.employ_count) or 0)
    if (fh.employ_error or '') ~= '' then
        return count, 'E'
    end
    local low = EXTEND.days_left(fh)
    if low and low < config.extend_min_days then
        return count, 'X'
    end
    if (fh.employ_checked_date or '') == get_garden_day_string() then
        return count, 'Y'
    end
    return count, 'N'
end

-- Crystals: like a module, plus M = Ephemeral Moogle missing.
local function crystals_status_code(fh)
    if not fh then
        return 'U'
    end
    if fh.crystals_disabled == 'true' then
        return 'S'
    end
    if fh.crystals_missing == 'true' then
        return 'M'
    end
    return module_status_code(fh, 'crystals')
end

-- Login: D logged in today, N before today, U never.
local function login_status_code(md)
    local last_login_epoch = md and tonumber(md.last_login_epoch) or 0
    if last_login_epoch <= 0 then
        return 'U'
    end
    if get_garden_day_string(last_login_epoch) == get_garden_day_string() then
        return 'D'
    end
    return 'N'
end

-- Right-pads s with spaces to target_len.
local function pad_to_length(s, target_len)
    local pad_count = target_len - #s
    if pad_count < 0 then
        pad_count = 0
    end
    return s .. string.rep(' ', pad_count)
end

-- Furrow rank for Tier 1 ordering: highest furrow_N_rank recorded
-- (all furrows share one rank), 0 when unknown.
local function character_furrow_rank(furrow_data, name)
    local fh = furrow_data and furrow_data[name]
    local rank = 0
    if fh then
        for i = 1, 3 do
            local r = tonumber(fh['furrow_' .. i .. '_rank']) or 0
            if r > rank then rank = r end
        end
    end
    return rank
end

-- Due-right-now predicates shared by //ml smart's tiers and //ml status.
local function character_furrow_ready(furrow_data, name, now)
    local fh = furrow_data and furrow_data[name]
    if not fh then
        return false
    end
    if fh.furrow_disabled == 'true' then
        return false
    end
    -- Seed error (GardenHelper v2.17.0): not due until //ml furrow recheck.
    if (fh.furrow_seed_error or '') ~= '' then
        return false
    end
    local next_ready_epoch = tonumber(fh.furrow_next_ready_epoch)
    return fh.furrow_next_ready_at == 'READY'
        or (next_ready_epoch and next_ready_epoch > 0 and next_ready_epoch <= now)
end


local function character_needs_catchup(furrow_data, name)
    local fh = furrow_data and furrow_data[name]
    if not fh then
        return false
    end
    if state.catchup_suppressed[name] == get_garden_day_string() then
        return false
    end
    local vein = module_status_code(fh, 'vein')
    local pond = module_status_code(fh, 'pond')
    local grove = module_status_code(fh, 'grove')
    local flotsam = module_status_code(fh, 'flotsam')
    local net = module_status_code(fh, 'net')
    -- Books: due when GardenHelper has books in its routine (books_auto) and
    -- the code is N or U. Node fertilizer: due today (node_fert_due_date).
    local books = books_status_code(fh)
    local books_due = fh.books_auto == 'true' and (books == 'N' or books == 'U')
    return vein == 'N' or vein == 'U' or
        pond == 'N' or pond == 'U' or
        grove == 'N' or grove == 'U' or
        flotsam == 'N' or flotsam == 'U' or
        net == 'N' or net == 'U' or
        books_due or
        fh.node_fert_due_date == get_garden_day_string()
end

-- A character with no GardenHelper data section (no garden) still gets
-- one visit a day (Tier 5). If the file couldn't be read, nobody counts.
local function character_is_non_garden(furrow_data, name)
    return furrow_data ~= nil and furrow_data[name] == nil
end

local function non_garden_visit_due(mine, furrow_data, name, today)
    if not character_is_non_garden(furrow_data, name) then
        return false
    end
    local md = mine[name]
    local last_login_epoch = md and tonumber(md.last_login_epoch) or 0
    return last_login_epoch <= 0 or get_garden_day_string(last_login_epoch) ~= today
end

-- Earliest moment this character's Unity chat limit allows a message.
local function unity_chat_ready_epoch(now, md, name)
    local last_sent = md and tonumber(md.last_unity_chat_epoch) or 0
    if last_sent <= 0 then
        return now
    end
    return math.max(now, last_sent + CHAR_SWITCHES.unity_interval(name))
end

-- Read-only view of GardenHelper's inventory data (//gh inv): the
-- ItemTable.lua settings plus Mail.lua's mail tracking and step status.
-- For //ml status (I, M columns) and //ml smart Tier 6. nil + error when
-- a file exists but won't load (columns show U).
local INV = {}

function INV.load()
    local item_file = gh_item_table_name()
    local items, err = load_gh_file(item_file)
    if not items and err ~= 'missing' then return nil, item_file .. ': ' .. err end
    local mail, merr = load_gh_file('Mail.lua')
    if not mail and merr ~= 'missing' then return nil, 'Mail.lua: ' .. merr end
    local settings = items and type(items.settings) == 'table' and items.settings or {}
    return {
        dry_run = settings.mail_dry_run ~= false,
        skip = settings.skip_characters or {},
        mail = mail and type(mail.mail) == 'table' and mail.mail or {},
        status = mail and type(mail.status) == 'table' and mail.status or {},
    }
end

local function inv_skipped(data, name)
    for _, n in ipairs(data.skip) do
        if tostring(n):lower() == name then return true end
    end
    return false
end

-- Stacks mailed to name and not received yet.
function INV.pending_mail_count(data, name)
    local list = data and data.mail[name]
    return type(list) == 'table' and #list or 0
end

-- I column: D steps OK, E an error, U never run, S skipped character.
function INV.status_code(data, name)
    if not data then return 'U' end
    if inv_skipped(data, name) then return 'S' end
    local s, any = data.status[name], false
    for _, step in ipairs({'pop', 'send', 'rec', 'org'}) do
        if type(s) == 'table' and s[step] == 'E' then return 'E' end
        if type(s) == 'table' and s[step] == 'D' then any = true end
    end
    return any and 'D' or 'U'
end

function INV.error_text(data, name)
    local s, parts = data and data.status[name], {}
    for _, step in ipairs({'pop', 'send', 'rec', 'org'}) do
        if type(s) == 'table' and s[step] == 'E' then
            table.insert(parts, step .. ': ' .. tostring(s[step .. '_error'] or 'error'))
        end
    end
    return #parts > 0 and table.concat(parts, ' | ') or nil
end

-- Tier 6: tracked mail this character can go and receive (not with
-- mail_dry_run on, not in skip_characters, not receive_mail = false). A
-- visit that couldn't take it all suppresses it until the count changes
-- or the garden day ends, so //ml smart can't loop on it.
local function receivable_mail_count(data, name)
    if not data or data.dry_run or inv_skipped(data, name) or not CHAR_SWITCHES.is_on(name, 'receive_mail') then
        return 0
    end
    return INV.pending_mail_count(data, name)
end

local function character_mail_due(data, name)
    local n = receivable_mail_count(data, name)
    local sup = state.mail_suppressed[name]
    return n > 0 and not (sup and sup.day == get_garden_day_string() and sup.count == n)
end

-- Rank after the column letter (F5, V2 ...), '' when unknown.
local function rank_text(value, empty)
    local n = tonumber(value)
    if n and n > 0 then
        return tostring(math.floor(n))
    end
    return empty or ''
end

-- Garden day starting after this one (Japanese midnight = 15:00 UTC).
local function next_garden_reset_epoch(now)
    now = now or os.time()
    return now - ((now - JST_RESET_UTC_OFFSET_SECONDS) % 86400) + 86400
end

-- Done / left lists for one character (ML_Status.lua only). Mirrors what
-- //ml smart acts on: left = something a visit would still do today.
local function character_todo(row, fh, furrow_data, mine, inv_data, now, today)
    local done, left, notes = {}, {}, {}
    local seed_back = false  -- v2.40.1: seed error, seed back (Tier 11 due)
    local name = row.name

    if character_is_non_garden(furrow_data, name) then
        table.insert(notes, 'no garden')
    else
        if row.furrow_code == 'U' then
            table.insert(left, 'Furrows (unknown)')
        elseif row.furrow_code == 'E NO SEED' then
            local back = INV.seed_back_note(furrow_data, inv_data, name)
            if back ~= '' then
                seed_back = true
                table.insert(left, 'Furrows (seed back - Tier 11 replants)')
            end
            table.insert(notes, 'furrows: SEED ERROR - restock, then //ml furrow recheck' .. back)
        elseif row.furrow_code ~= 'S' then
            if character_furrow_ready(furrow_data, name, now) then
                table.insert(left, 'Furrows (READY)')
            else
                table.insert(notes, 'next furrows ' .. (row.furrow_code:gsub('^H@ ', ''):gsub('  ', ' ')))
            end
        end
        for _, m in ipairs({{'vein', 'Vein'}, {'pond', 'Pond'}, {'grove', 'Grove'},
                {'flotsam', 'Flotsam'}, {'net', 'Net'}, {'crystals', 'Crystals'}}) do
            local code = row[m[1]]
            if code == 'D' then
                table.insert(done, m[2])
            elseif code == 'N' then
                table.insert(left, m[2])
            elseif code == 'U' then
                table.insert(left, m[2] .. ' (unknown)')
            elseif code == 'M' then
                table.insert(notes, 'crystals: Ephemeral Moogle missing')
            end
        end
        local b = row.books
        if b == 'C' or b == 'P' then
            table.insert(done, b == 'P' and 'Books (bought)' or 'Books')
        elseif b == 'B' then
            table.insert(done, 'Books (not enough gil)')
        elseif b == 'F' then
            table.insert(notes, 'books gave up today')
        elseif (b == 'N' or b == 'U') and fh and fh.books_auto == 'true' then
            table.insert(left, 'Books')
        end
        if fh and fh.node_fert_due_date == today then
            table.insert(left, 'Node fertilizer')
        end
    end

    if row.login == 'D' then
        table.insert(done, 'Login')
    elseif character_is_non_garden(furrow_data, name) then
        table.insert(left, 'Daily login')
    end

    if row.inv == 'E' then
        table.insert(left, 'Inventory error (see errors)')
    end
    local stacks = inv_data and INV.pending_mail_count(inv_data, name) or 0
    if stacks > 0 then
        if character_mail_due(inv_data, name) then
            table.insert(left, 'Receive mail (' .. stacks .. ' stack' .. (stacks == 1 and '' or 's') .. ')')
        else
            table.insert(notes, stacks .. ' mail stack(s) waiting, not auto-received')
        end
    end

    local due_now = character_furrow_ready(furrow_data, name, now)
        or character_needs_catchup(furrow_data, name)
        or non_garden_visit_due(mine, furrow_data, name, today)
        or character_mail_due(inv_data, name)
        or seed_back
    return {done = done, left = left, notes = notes, due_now = due_now}
end

-- Builds everything //ml status shows from saved data (no live check).
-- Returns {lines = {{text, is_error}}, todo = {...}} for the chat and
-- ML_Status.lua, or nil when there is no per-mule history yet.
-- gh_ok = false when GardenHelper's settings.xml couldn't be read.
-- Item counts shared by //ml status (Ar column) and HUMUS / ARBOR (v2.23.0
-- moved here from HUMUS so the status report, which comes first, can use
-- them). Bags counted (and pulled from by //gh mailitem); wardrobes left out.
local ITEM_BAGS = {'inventory', 'safe', 'safe2', 'storage', 'locker', 'satchel', 'sack', 'case'}

-- findAll's saved inventories (addons/findAll/data/), trailing slash.
local FINDALL_DIR = (windower.addon_path:gsub('MuleLogger[/\\]?$', 'findAll/')) .. 'data/'

-- Copies of item id on whoever is logged in, and "inventory 120, safe
-- 230". nil if the bags can't be read.
local function bag_item_count(id)
    local items = windower.ffxi.get_items()
    if type(items) ~= 'table' then return nil end
    local total, parts = 0, {}
    for _, bag in ipairs(ITEM_BAGS) do
        local b = items[bag]
        if type(b) == 'table' and b.enabled ~= false then
            local n = 0
            for i = 1, (tonumber(b.max) or 80) do
                local it = b[i]
                if type(it) == 'table' and it.id == id then n = n + (tonumber(it.count) or 0) end
            end
            if n > 0 then
                total = total + n
                table.insert(parts, bag .. ' ' .. n)
            end
        end
    end
    return total, table.concat(parts, ', ')
end

-- Copies of item id in a character's findAll file (same bags), or nil
-- when there is no findAll file for it (never logged in with findAll
-- loaded) or it won't load.
local function findall_item_count(name, id)
    local proper = tostring(name):lower():gsub('^%l', string.upper)
    local chunk = loadfile(FINDALL_DIR .. proper .. '.lua')
    if not chunk then return nil end
    local ok, t = pcall(chunk)
    if not ok or type(t) ~= 'table' then return nil end
    local key, total = tostring(id), 0
    for _, bag in ipairs(ITEM_BAGS) do
        local b = t[bag]
        if type(b) == 'table' then total = total + (tonumber(b[key]) or 0) end
    end
    return total
end

-- Copies of item id still waiting in each character's Delivery Box
-- (Mail.lua, any sender): {name = count}.
local function box_item_counts(inv_data, id)
    local out = {}
    for name, list in pairs(inv_data and inv_data.mail or {}) do
        if type(list) == 'table' then
            for _, e in ipairs(list) do
                if type(e) == 'table' and tonumber(e.id) == id then
                    local n = tostring(name):lower()
                    out[n] = (out[n] or 0) + (tonumber(e.count) or 0)
                end
            end
        end
    end
    return out
end

-- Tier 11 (v2.40.0): the seed behind a seed error (ITEMS entry) -
-- from GardenHelper's text "No <seed> in any bag", else the characters.lua
-- seed (override, then default). nil when it isn't an item name.
function INV.seed_error_item(fh, name, chars_file)
    local seed = tostring(fh and fh.furrow_seed_error or ''):match('^No (.+) in any bag$')
    if not seed or seed == '' then
        local cf = type(chars_file) == 'table' and chars_file or {}
        local d = type(cf.defaults) == 'table' and cf.defaults or {}
        local o = type(cf.overrides) == 'table' and type(cf.overrides[name]) == 'table' and cf.overrides[name] or {}
        seed = o.seed or d.seed
    end
    if not seed or seed == '' then return nil end
    return ITEMS:with('en', tostring(seed))
end

-- Copies of seed r a character has now: bags (live for current_name,
-- else findAll's file; nil file = 0) and box (its Delivery Box, only
-- when Tier 6 could receive it - not mail_dry_run / skip_characters /
-- receive_mail = false). Plus a signature for the suppression check.
function INV.seed_counts(name, r, inv_data, current_name)
    local bags
    if name == current_name then
        bags = bag_item_count(r.id)
    else
        bags = findall_item_count(name, r.id)
    end
    bags = tonumber(bags) or 0
    local box = 0
    if receivable_mail_count(inv_data, name) > 0 then
        box = box_item_counts(inv_data, r.id)[name] or 0
    end
    return bags, box, bags .. '+' .. box
end

-- Tier 11: every character with a seed error whose seed is back, in
-- character_order (the logged-in one first): {name, r, bags, box, sig}.
-- Furrow switched off (settings / characters.lua) or smart_seed = false =
-- nobody. A character whose last Tier 11 visit left the error is left
-- out until its seed count changes or the reset.
function INV.seed_back_list(furrow_data, inv_data, current_name)
    local out = {}
    if not config.smart_seed or not furrow_data then return out end
    local chars_file, today
    for _, name in ipairs(config.character_order) do
        local fh = furrow_data[name]
        if fh and fh.furrow_disabled ~= 'true' and (fh.furrow_seed_error or '') ~= ''
                and CHAR_SWITCHES.is_on(name, 'furrow') then
            if chars_file == nil then chars_file = load_gh_file('characters.lua') or false end
            local r = INV.seed_error_item(fh, name, chars_file)
            if r then
                local bags, box, sig = INV.seed_counts(name, r, inv_data, current_name)
                today = today or get_garden_day_string()
                local sup = state.seed_suppressed[name]
                if bags + box > 0 and not (sup and sup.day == today and sup.sig == sig) then
                    local e = {name = name, r = r, bags = bags, box = box, sig = sig}
                    if name == current_name then
                        table.insert(out, 1, e)
                    else
                        table.insert(out, e)
                    end
                end
            end
        end
    end
    return out
end

-- "12 in its bags" / "5 in its Delivery Box" for log and status lines.
function INV.seed_where(e)
    local parts = {}
    if e.bags > 0 then table.insert(parts, e.bags .. ' in its bags') end
    if e.box > 0 then table.insert(parts, e.box .. ' in its Delivery Box') end
    return table.concat(parts, ', ')
end

-- //ml status (v2.40.0): " - but <seed> is back (...), //ml smart Tier 11
-- replants" for a seed-error row whose seed has turned up, else ''.
function INV.seed_back_note(furrow_data, inv_data, name)
    if not config.smart_seed then return '' end
    for _, e in ipairs(INV.seed_back_list(furrow_data, inv_data, nil)) do
        if e.name == name then
            return ' - but ' .. e.r.en .. ' is back (' .. INV.seed_where(e) .. '), //ml smart Tier 11 replants'
        end
    end
    return ''
end

-- //ml status Ar column (v2.23.0): arbor_item (Arborfruit Seed) held -
-- live bags for whoever is logged in, findAll's file for the rest, plus
-- "+N" still in its Delivery Box. "?" = no findAll file (or arbor_item
-- isn't an item name).
local function arbor_status_code(name, here, item_id, box)
    if not item_id then return '?' end
    local n
    if name == here then
        n = bag_item_count(item_id)
    else
        n = findall_item_count(name, item_id)
    end
    local b = box and box[name] or 0
    if n == nil then
        return b > 0 and ('?+' .. b) or '?'
    end
    return tostring(n) .. (b > 0 and ('+' .. b) or '')
end

local function build_mule_status_report()
    local report = {lines = {}, todo = {}, gh_ok = true}
    local function add(text, is_error)
        table.insert(report.lines, {text = text, is_error = is_error and true or false})
    end

    if state.running then
        if state.finish_requested then
            add('Status: RUNNING (mule ' .. state.current_mule .. ' of ' .. state.total_mules .. ') - finishing this mule, then stopping (//ml finish)')
        else
            add('Status: RUNNING (mule ' .. state.current_mule .. ' of ' .. state.total_mules .. ')')
        end
    else
        add('Status: STOPPED')
    end
    report.run_line = report.lines[1].text

    local my_path = windower.addon_path .. 'data/settings.xml'
    local mine = read_flat_settings_xml(my_path)
    if not mine then
        add('No per-mule history saved yet (this addon\'s data/settings.xml doesn\'t exist or is unreadable) - run at least one mule first.')
        report.empty = true
        return report
    end

    local names = {}
    for name in pairs(mine) do
        if name ~= 'global' then
            table.insert(names, name)
        end
    end

    if #names == 0 then
        add('No per-mule history saved yet - run at least one mule first.')
        report.empty = true
        return report
    end

    -- character_order first, then anything else A-Z.
    local order_index = {}
    for i, char_name in ipairs(config.character_order) do
        order_index[char_name] = i
    end
    table.sort(names, function(a, b)
        local ia, ib = order_index[a], order_index[b]
        if ia and ib then
            return ia < ib
        elseif ia then
            return true
        elseif ib then
            return false
        else
            return a < b
        end
    end)

    local most_recent_unity_chat = 0
    for _, name in ipairs(names) do
        local epoch = tonumber(mine[name].last_unity_chat_epoch)
        if epoch and epoch > most_recent_unity_chat then
            most_recent_unity_chat = epoch
        end
    end
    if most_recent_unity_chat > 0 then
        add('Unity chat last sent (any character): ' .. os.date('%Y-%m-%d %H:%M:%S', most_recent_unity_chat) ..
            ' (safety limit: 1 per ' .. math.floor(CHAR_SWITCHES.unity_interval() / 60) .. ' min per character, characters.lua)')
    else
        add('Unity chat: never sent yet (safety limit: 1 per ' .. math.floor(CHAR_SWITCHES.unity_interval() / 60) .. ' min per character, characters.lua)')
    end

    local furrow_data = read_gardenhelper_settings_xml(GH_DIR .. 'data/settings.xml')
    if not furrow_data then
        report.gh_ok = false
        add('Could not read ' .. GH_DIR .. 'data/settings.xml - status columns below will show U. Is GardenHelper loaded (config.gardenhelper_addon_folder) and has it run at least once?', true)
    end

    local rows = {}
    local inv_data = INV.load()
    local today = get_garden_day_string()
    local now = os.time()

    -- Ar column: arbor_item's id, who's logged in, what's in the boxes.
    local arbor_res = ITEMS:with('en', tostring(config.arbor_item or ''))
    local arbor_id = arbor_res and arbor_res.id
    local me = windower.ffxi.get_player()
    local here = me and me.name and me.name:lower()
    local arbor_box = arbor_id and box_item_counts(inv_data, arbor_id) or {}

    for _, name in ipairs(names) do
        local fh = furrow_data and furrow_data[name]
        local disp = display_name(name)

        local furrow_disabled = fh and fh.furrow_disabled == 'true'
        local furrow_count = 0
        local furrow_rank = 0
        if fh then
            for i = 1, 3 do
                local state_val = fh['furrow_' .. i .. '_state']
                if state_val and state_val ~= 'not_found' then
                    furrow_count = furrow_count + 1
                    -- All furrows share one rank; take the highest recorded.
                    local r = tonumber(fh['furrow_' .. i .. '_rank']) or 0
                    if r > furrow_rank then furrow_rank = r end
                end
            end
        end

        local furrow_code
        if not fh then
            furrow_code = 'U'
        elseif furrow_disabled then
            furrow_code = 'S'
        elseif (fh.furrow_seed_error or '') ~= '' then
            furrow_code = 'E NO SEED'
        elseif furrow_count == 0 then
            furrow_code = 'U'
        else
            local eta_raw = fh.furrow_next_ready_at
            if eta_raw == 'READY' then
                furrow_code = 'H@ READY'
            elseif eta_raw and eta_raw ~= '' then
                -- Pad the month/day part to 5 so 9/5, 9/28 and 10/28 line up.
                local t = format_short_datetime(eta_raw)
                local md, rest = t:match('^(%d+/%d+)(.*)$')
                if md then t = string.format('%-5s', md) .. rest end
                furrow_code = 'H@ ' .. t
            else
                furrow_code = 'H@ unknown'
            end
        end

        local emp_count, emp_code = employment_status_code(fh)
        local row = {
            disp = disp,
            emp_count = emp_count,
            emp = emp_code,
            furrow_code = furrow_code,
            furrow_rank = rank_text(furrow_rank),
            vein_rank = rank_text(fh and fh.vein_last_rank, '0'),
            pond_rank = rank_text(fh and fh.pond_last_rank, '0'),
            grove_rank = rank_text(fh and fh.grove_last_rank, '0'),
            net_rank = rank_text(fh and fh.net_last_rank, '0'),
            vein = module_status_code(fh, 'vein'),
            pond = module_status_code(fh, 'pond'),
            grove = module_status_code(fh, 'grove'),
            flotsam = module_status_code(fh, 'flotsam'),
            net = module_status_code(fh, 'net'),
            crystals = crystals_status_code(fh),
            books = books_status_code(fh),
            login = login_status_code(mine[name]),
            -- v2.54.0: login points (-1 / none = '?')
            lp = (function()
                local v = LP.points(name) or tonumber(mine[name].login_points) or -1
                return v >= 0 and tostring(math.floor(v)) or '?'
            end)(),
            inv = INV.status_code(inv_data, name),
            mail = inv_data and (INV.pending_mail_count(inv_data, name) > 0 and 'Y' or 'N') or 'U',
            -- Shining Stars (GardenHelper v2.25.0 shining_stars; -1 / none = '?').
            stars = ((fh and tonumber(fh.shining_stars) or -1) >= 0) and tostring(math.floor(tonumber(fh.shining_stars))) or '?',
            -- Storage slots (GardenHelper v2.26.0 storage_slots, 0-80; -1 / none = '?').
            storage = ((fh and tonumber(fh.storage_slots) or -1) >= 0) and tostring(math.floor(tonumber(fh.storage_slots))) or '?',
            -- Kitron Macarons, all bags (GardenHelper v2.28.0 kitron_macarons; -1 / none = '?').
            macarons = ((fh and tonumber(fh.kitron_macarons) or -1) >= 0) and tostring(math.floor(tonumber(fh.kitron_macarons))) or '?',
            arbor = arbor_status_code(name, here, arbor_id, arbor_box),
            gil = format_gil(mine[name].gil),
            name = name
        }
        table.insert(rows, row)

        local todo = character_todo(row, fh, furrow_data, mine, inv_data, now, today)
        todo.disp = disp
        table.insert(report.todo, todo)
    end

    add('--- Mule Status (' .. #rows .. ') ---')

    for i, row in ipairs(rows) do
        -- F5 H@ 9/23  1:23pm|V2 d|P4 d|G2 d|F d|N4 d|C m|B c|A1 y|L d1500|I d|M n|S  25|Str80|KM14|Ar 24 |1.3M|Fishvf
        -- (v2.54.0: L = login today + login points, right-aligned to 4: |L d1500| / |L n 800| / |L u   ?|)
        -- (S = Shining Stars, right-aligned to 3 digits; Str = Storage
        -- slots 0-80, right-aligned to 2: |Str80| / |Str 5| / |Str 0|;
        -- KM = Kitron Macarons, right-aligned to 2: |KM14| / |KM 5|.)
        -- Furrow column padded to a fixed width so READY / U / S rows
        -- line up with the dated ones (widest: 'F7 H@ 12/28 12:59pm').
        local line = string.format('%-19s', 'F' .. row.furrow_rank .. ' ' .. row.furrow_code)
            .. '|V' .. row.vein_rank .. ' ' .. row.vein:lower()
            .. '|P' .. row.pond_rank .. ' ' .. row.pond:lower()
            .. '|G' .. row.grove_rank .. ' ' .. row.grove:lower()
            .. '|F ' .. row.flotsam:lower()
            .. '|N' .. row.net_rank .. ' ' .. row.net:lower()
            .. '|C ' .. row.crystals:lower()
            .. '|B ' .. row.books:lower()
            .. '|A' .. row.emp_count .. ' ' .. row.emp:lower()
            .. '|L ' .. row.login:lower() .. string.format('%4s', row.lp)
            .. '|I ' .. row.inv:lower()
            .. '|M ' .. row.mail:lower()
            .. '|S ' .. string.format('%3s', row.stars)
            .. '|Str' .. string.format('%2s', row.storage)
            .. '|KM' .. string.format('%2s', row.macarons)
            .. '|Ar ' .. string.format('%-3s', row.arbor)
            .. '|' .. row.gil
            .. '|' .. row.disp

        add('  ' .. line)
        report.todo[i].row = line
    end

    local need_processing = 0
    for _, t in ipairs(report.todo) do
        if t.due_now then
            need_processing = need_processing + 1
        end
    end
    add(need_processing .. ' character(s) need processing right now.')

    -- Seed errors (GardenHelper v2.17.0: no seed in any bag).
    for _, row in ipairs(rows) do
        if row.furrow_code == 'E NO SEED' then
            local fh = furrow_data and furrow_data[row.name] or {}
            add('Furrows ' .. row.disp .. ' - ' .. tostring(fh.furrow_seed_error) .. ' (since ' .. tostring(fh.furrow_seed_error_at or '?') .. ') - skipped until //ml furrow recheck' .. INV.seed_back_note(furrow_data, inv_data, row.name), true)
        end
    end

    -- Inventory errors (the I e rows) and mail on the way.
    if inv_data then
        for _, row in ipairs(rows) do
            if row.inv == 'E' then
                add('Inventory ' .. row.disp .. ' - ' .. tostring(INV.error_text(inv_data, row.name) or 'error'), true)
            end
        end
        local waiting = {}
        for receiver, list in pairs(inv_data.mail) do
            if type(list) == 'table' and #list > 0 then
                table.insert(waiting, display_name(receiver) .. ' ' .. #list)
            end
        end
        table.sort(waiting)
        if #waiting > 0 then
            add('Mail on the way (stacks): ' .. table.concat(waiting, ', '))
        end
    end

    return report
end

-- "M/D h:mmam" for an epoch (ML_Status.lua header).
local function short_time(epoch)
    return (format_short_datetime(os.date('%Y-%m-%d %H:%M:%S', epoch)):gsub('  ', ' '))
end

-- Lua string literal (quotes escaped) for ML_Status.lua.
local function lua_str(v)
    return string.format('%q', tostring(v))
end

-- {'a', 'b'} on one line, or {} when empty.
local function lua_str_list(list)
    local parts = {}
    for _, v in ipairs(list) do
        table.insert(parts, lua_str(v))
    end
    return '{' .. table.concat(parts, ', ') .. '}'
end

-- ML_Status.lua from a report, minus the updated line (so an unchanged
-- status isn't rewritten just because the clock moved). A valid Lua file
-- (return {...}) so text editors colour it; //ml status's own lines and
-- the letter key follow as comments.
local function status_file_body(report)
    local out = {}
    local function add(line) table.insert(out, line) end
    local now = os.time()

    add('    garden_day = ' .. lua_str(get_garden_day_string(now)) .. ',')
    add('    next_reset = ' .. lua_str(short_time(next_garden_reset_epoch(now))) .. ',  -- local time')
    add('    run_state = ' .. lua_str((report.run_line:gsub('^Status: ', ''))) .. ',')

    if not report.empty then
        local finished, due_now = 0, 0
        for _, t in ipairs(report.todo) do
            if #t.left == 0 then finished = finished + 1 end
            if t.due_now then due_now = due_now + 1 end
        end
        add('    summary = {characters = ' .. #report.todo .. ', all_done = ' .. finished .. ', visit_now = ' .. due_now .. '},')
        add('')
        add('    -- Today, per character. visit_now = //ml smart would go there now.')
        add('    characters = {')
        for _, t in ipairs(report.todo) do
            add('        {')
            add('            name = ' .. lua_str(t.disp) .. ',')
            add('            visit_now = ' .. tostring(t.due_now and true or false) .. ',')
            add('            all_done = ' .. tostring(#t.left == 0) .. ',')
            add('            left = ' .. lua_str_list(t.left) .. ',')
            add('            done = ' .. lua_str_list(t.done) .. ',')
            if #t.notes > 0 then
                add('            notes = ' .. lua_str_list(t.notes) .. ',')
            end
            if t.row then
                add('            status = ' .. lua_str(t.row) .. ',')
            end
            add('        },')
        end
        add('    },')
    end

    local errors = {}
    for _, entry in ipairs(report.lines) do
        if entry.is_error then
            table.insert(errors, entry.text)
        end
    end
    if #errors > 0 then
        add('')
        add('    errors = {')
        for _, e in ipairs(errors) do
            add('        ' .. lua_str(e) .. ',')
        end
        add('    },')
    end
    add('}')

    add('')
    add('-- //ml status:')
    for _, entry in ipairs(report.lines) do
        add('-- ' .. (entry.is_error and '[ERROR] ' or '') .. entry.text)
    end
    if not report.empty then
        add('--')
        add('-- Key (status rows): F furrows (rank, H@ next harvest time, E NO SEED seed error - //ml furrow recheck), V vein, P pond, G grove,')
        add('--   F flotsam, N net, C crystals, B books, A assistants (number recruited; y contracts checked today,')
        add('--   x contract extension needed (under ' .. config.extend_min_days .. ' days - //ml extend), e contract error e.g. not enough gil,')
        add('--   n not checked today), L login, I inventory, M tracked mail, S Shining Stars (? not seen yet), Str Storage slots 0-80 (? not read yet), KM Kitron Macarons in all bags (? not counted yet), then gil (1.3M / 450K; ? never read).')
        add('--   d done today, n not done today, u unknown, s switched off;')
        add('--   books c checked, p purchased, b broke, f gave up today; crystals m moogle missing;')
        add('--   I d steps OK, e error, u never run; M y mail waiting, n none.')
    end
    return table.concat(out, '\n') .. '\n'
end

-- Writes ML_Status.lua when its contents changed (always when force).
-- A report that couldn't read GardenHelper's data doesn't overwrite a
-- good file unless forced (//ml status) - it's usually a save in progress.
local function write_status_file(report, force)
    if not config.status_file_name or config.status_file_name == '' or not report then
        return
    end
    if not report.gh_ok and not force and state.status_file_last_body then
        return
    end
    local body = status_file_body(report)
    if body == state.status_file_last_body and not force then
        return
    end
    local path = windower.addon_path .. config.status_file_name
    local f, err = io.open(path, 'w')
    if not f then
        error_log('Could not write ' .. path .. ': ' .. tostring(err))
        return
    end
    local stamp = os.date('%Y-%m-%d %H:%M:%S')
    f:write('-- MuleLogger v' .. _addon.version .. ' status - rewritten whenever //ml status would change.\n')
    f:write('-- Read-only snapshot for checking progress out of game; edits here are overwritten.\n')
    f:write('return {\n')
    f:write('    updated = ' .. lua_str(stamp) .. ',\n')
    f:write(body)
    f:close()
    state.status_file_last_body = body
end

refresh_status_file = function(force)
    local ok, report = pcall(build_mule_status_report)
    if not ok then
        if force then
            error_log('Could not build the status for ' .. tostring(config.status_file_name) .. ': ' .. tostring(report))
        end
        return nil
    end
    write_status_file(report, force)
    return report
end

-- //ml status: the same report in chat, and ML_Status.lua rewritten.
local function show_mule_status_report()
    local report = refresh_status_file(true)
    if not report then
        report = build_mule_status_report() -- let the error show normally
    end
    for _, entry in ipairs(report.lines) do
        if entry.is_error then
            error_log(entry.text)
        else
            log(entry.text)
        end
    end
end

-- After editing GardenHelper's settings.xml, //gh reloadstatus so the
-- logged-in character doesn't save its old copy over it.
local function tell_gardenhelper_to_reload()
    if windower.ffxi.get_info().logged_in then
        windower.send_command('gh reloadstatus')
    end
end

local DAILY_MODULES = {vein = true, pond = true, grove = true, flotsam = true, net = true}

-- //ml <module> done | reset: mark it done today / UNKNOWN for every character.
local function set_gardenhelper_module_for_all(prefix, done)
    local now = os.time()
    local field_assignments = {
        [prefix .. '_last_harvested_date'] = done and get_garden_day_string(now) or false,
        [prefix .. '_last_harvested_at'] = done and os.date('%Y-%m-%d %H:%M:%S', now) or false,
        [prefix .. '_last_harvested_epoch'] = done and tostring(now) or '0',
        [prefix .. '_unknown'] = tostring(not done),
    }
    if DAILY_MODULES[prefix] then
        field_assignments[prefix .. '_done_today'] = tostring(done)
    end
    local ok, result = reset_fields_in_settings_xml(GH_DIR .. 'data/settings.xml', field_assignments)
    if not ok then
        error_log('Could not update ' .. prefix .. ' for all characters: ' .. result)
        return
    end
    tell_gardenhelper_to_reload()
    log(display_name(prefix) .. ': ' .. (done and 'marked done for today' or 'set to UNKNOWN') .. ' for ' .. result .. ' character(s).')
end

-- //ml books done / reset - every character.
local function set_books_for_all(done)
    local path = GH_DIR .. 'data/settings.xml'
    local now = os.time()
    local field_assignments
    if done then
        field_assignments = {
            books_last_checked_date = get_garden_day_string(now),
            books_last_checked_at = os.date('%Y-%m-%d %H:%M:%S', now),
            books_last_checked_epoch = tostring(now),
            books_last_result = 'checked',
            books_unknown = 'false'
        }
    else
        field_assignments = {
            books_last_checked_date = false,
            books_last_result = false,
            books_unknown = 'true'
        }
    end
    local ok, result = reset_fields_in_settings_xml(path, field_assignments)
    if not ok then
        error_log('Could not update books for all characters: ' .. result)
        return
    end
    tell_gardenhelper_to_reload()
    log('Books: ' .. (done and 'marked checked for today' or 'set to UNKNOWN') .. ' for ' .. result .. ' character(s).')
end

-- //ml furrow done: every character's existing furrows recorded as
-- planted now with that character's seed (harvest = now + its growth time).
local function mark_gardenhelper_furrows_done_for_all()
    local path = GH_DIR .. 'data/settings.xml'
    local chars = load_gh_file('characters.lua')
    if not chars then
        error_log('Could not read GardenHelper\'s characters.lua - needed for each character\'s seed growth time.')
        return
    end
    local defaults = chars.defaults or {}
    local overrides = chars.overrides or {}
    local modules = chars.modules or {}
    local now = os.time()

    local ok, result = reset_fields_in_settings_xml(path, function(name, fields)
        if modules[name] and modules[name].furrow == false then
            return nil
        end
        local o = overrides[name] or {}
        local function pick(k) if o[k] ~= nil then return o[k] end return defaults[k] end
        local seed = pick('seed') or 'Revival Root'
        local use_fert = pick('use_fertilizer') and true or false
        local wait = use_fert and (pick('fertilize_wait_time') or 1800) or (pick('harvest_time') or 3600)
        local harvest_epoch = now + wait
        local a = {
            furrow_next_ready_at = os.date('%Y-%m-%d %H:%M:%S', harvest_epoch),
            furrow_next_ready_epoch = tostring(harvest_epoch)
        }
        local any = false
        for i = 1, 3 do
            if (fields['furrow_' .. i .. '_state'] or 'unknown') ~= 'not_found' then
                any = true
                a['furrow_' .. i .. '_state'] = use_fert and 'growing_fertilized' or 'growing_unfertilized'
                a['furrow_' .. i .. '_checked_at'] = os.date('%Y-%m-%d %H:%M:%S', now)
                a['furrow_' .. i .. '_checked_epoch'] = tostring(now)
                a['furrow_' .. i .. '_seed'] = seed
                a['furrow_' .. i .. '_fertilizer'] = use_fert and (pick('fertilizer') or '') or false
                a['furrow_' .. i .. '_harvest_at'] = os.date('%Y-%m-%d %H:%M:%S', harvest_epoch)
                a['furrow_' .. i .. '_harvest_epoch'] = tostring(harvest_epoch)
            end
        end
        return any and a or nil
    end)
    if not ok then
        error_log('Could not mark furrows done for all characters: ' .. result)
        return
    end
    tell_gardenhelper_to_reload()
    log('Furrows: marked planted now (harvest time from each character\'s own seed) for ' .. result .. ' character(s).')
end

-- //ml furrow reset [1|2|3|all]: clear the recorded furrow state for
-- every character (checked live next time).
local function reset_gardenhelper_furrow_for_all(furrow_arg)
    local only_number = (furrow_arg ~= 'all') and tonumber(furrow_arg) or nil
    if furrow_arg ~= 'all' and not only_number then
        error_log('//ml furrow reset needs "all" or a furrow number (1, 2, or 3). Example: //ml furrow reset 2')
        return
    end
    if only_number and (only_number < 1 or only_number > 3 or only_number % 1 ~= 0) then
        error_log('//ml furrow reset: ' .. tostring(furrow_arg) .. ' is not a valid furrow number - use "all", 1, 2, or 3.')
        return
    end

    local path = GH_DIR .. 'data/settings.xml'

    local field_assignments = {
        furrow_next_ready_at = false,
        furrow_next_ready_epoch = '0'
    }
    for i = 1, 3 do
        if not only_number or only_number == i then
            field_assignments['furrow_' .. i .. '_state'] = 'unknown'
            field_assignments['furrow_' .. i .. '_checked_at'] = false
            field_assignments['furrow_' .. i .. '_checked_epoch'] = '0'
        end
    end

    local ok, result = reset_fields_in_settings_xml(path, field_assignments)
    if not ok then
        error_log('Could not reset furrow status for all characters: ' .. result)
        return
    end

    tell_gardenhelper_to_reload()
    local which = only_number and ('Furrow ' .. only_number) or 'All furrows'
    log(which .. ': recorded status cleared for ' .. result .. ' character(s) in GardenHelper\'s data - the next command on each will check live before acting.')
end

-- Shortest cursor path from current_name to target_name in
-- character_order. Up/Down step through the whole list and wrap both
-- ways (Up from Shadowhammer = Foodvf, Down from Foodvf = Shadowhammer,
-- Down from the bottom of the left column = top of the right column).
-- Right/Left jump straight across between the two columns
-- (char_select_column_rows apart, e.g. Shadowhammer <-> Bonevf,
-- Smithvf <-> Seedsvf); no Left from the left column or Right from the
-- right column. Returns a list of keys ('down', 'up', 'right', 'left'),
-- fewest presses; nil if either name isn't listed.
local function cursor_path_between(current_name, target_name)
    local order_index = {}
    for i, char_name in ipairs(config.character_order) do
        order_index[char_name] = i
    end
    local from_i = current_name and order_index[current_name:lower()]
    local to_i = target_name and order_index[target_name:lower()]
    if not from_i or not to_i then
        return nil
    end
    local total = #config.character_order
    local rows = tonumber(config.char_select_column_rows) or 0

    local function moves_from(i)
        local list = {
            {'down', i % total + 1},
            {'up', (i - 2) % total + 1},
        }
        if rows > 0 then
            local col = math.floor((i - 1) / rows)
            if col == 0 and i + rows <= total then
                list[#list + 1] = {'right', i + rows}
            elseif col == 1 then
                list[#list + 1] = {'left', i - rows}
            end
        end
        return list
    end

    -- Breadth-first search: first time a position is reached is by the
    -- fewest presses.
    local came_from = {[from_i] = false}
    local queue, head = {from_i}, 1
    while head <= #queue and came_from[to_i] == nil do
        local i = queue[head]
        head = head + 1
        for _, move in ipairs(moves_from(i)) do
            local key, next_i = move[1], move[2]
            if came_from[next_i] == nil then
                came_from[next_i] = {i, key}
                queue[#queue + 1] = next_i
            end
        end
    end

    local path = {}
    local i = to_i
    while came_from[i] do
        table.insert(path, 1, came_from[i][2])
        i = came_from[i][1]
    end
    return path
end

-- 'Right, 3x Down' from {'right', 'down', 'down', 'down'}.
local function describe_key_path(path)
    local parts, i = {}, 1
    while i <= #path do
        local key, n = path[i], 0
        while path[i] == key do
            n = n + 1
            i = i + 1
        end
        local label = key:sub(1, 1):upper() .. key:sub(2)
        parts[#parts + 1] = (n > 1 and (n .. 'x ') or '') .. label
    end
    return table.concat(parts, ', ')
end

-- //ml smart / //ml rec jump: log out, shortest Up/Down/Left/Right path
-- to target_name, log in. false = stopped
-- or target not in character_order.
local function navigate_and_login(target_name)
    local player = windower.ffxi.get_player()
    local current_name = player and player.name
    if not current_name then
        error_log('//ml smart: no character currently logged in - cannot compute character-select navigation from an unknown cursor position.')
        return false
    end

    local path = cursor_path_between(current_name, target_name)
    if not path then
        error_log('//ml smart: "' .. target_name .. '" is not in config.character_order - cannot navigate to it.')
        return false
    end

    logout_current_character()
    if not state.running then return false end

    if #path > 0 then
        log('Character select: ' .. describe_key_path(path) .. ' to ' .. display_name(target_name) .. '.')
    end
    for _, key in ipairs(path) do
        press_key(key, config.down_key_delay)
        if not state.running then return false end
    end

    confirm_character_selection()
    return true
end

-- After a navigate_and_login to target_name, landed = who is actually
-- logged in (lowercase). true = right character (miss count reset).
-- false = cursor miss: post-logout wait goes up by
-- cursor_miss_extra_wait_seconds (until reload, capped), and
-- max_consecutive_cursor_misses in a row turns state.running off.
local function check_cursor_landing(target_name, landed, label)
    if landed == target_name:lower() then
        state.cursor_miss_count = 0
        return true
    end
    state.cursor_miss_count = state.cursor_miss_count + 1
    local before = current_post_logout_wait()
    state.logout_wait_bonus = state.logout_wait_bonus + config.cursor_miss_extra_wait_seconds
    local after = current_post_logout_wait()
    log(label .. ': cursor miss ' .. state.cursor_miss_count .. '/' .. config.max_consecutive_cursor_misses .. ' - expected ' .. display_name(target_name) .. ', landed on ' .. display_name(landed) .. ' (a character-select key was dropped). Post-logout wait ' .. before .. 's -> ' .. after .. 's until the addon is reloaded.')
    if state.cursor_miss_count >= config.max_consecutive_cursor_misses then
        error_log(label .. ': ' .. state.cursor_miss_count .. ' cursor misses in a row (post-logout wait already ' .. after .. 's) - stopping. Check the character-select screen by hand, then start again.')
        state.running = false
    end
    return false
end

-- //ml rec / cash / extend: log into name (from wherever the cursor is)
-- and make sure it really is that character. A cursor miss logs straight
-- back out and tries again (check_cursor_landing). true = logged in as
-- name; false = stopped (state.running off). relog = true logs out and
-- back into name even when it is already the one logged in (//ml login).
local function login_to_character(name, label, relog)
    name = name:lower()
    local garden_relogged = false
    while state.running do
        local current = windower.ffxi.get_player()
        if current and current.name and current.name:lower() == name and not relog then
            return true
        end
        relog = false
        if not navigate_and_login(name) then
            if state.running then error_log(label .. ': navigation failed - stopping.') end
            state.running = false
            return false
        end
        if not state.running then return false end
        coroutine.sleep(config.zone_check_wait_seconds)
        -- Wait for the character to finish loading.
        local waited = 0
        current = windower.ffxi.get_player()
        while state.running and not (current and current.name) and waited < 60 do
            coroutine.sleep(2)
            waited = waited + 2
            current = windower.ffxi.get_player()
        end
        if not state.running then return false end
        if not (current and current.name) then
            error_log(label .. ': expected ' .. display_name(name) .. ' but nobody finished logging in - stopping.')
            state.running = false
            return false
        end
        local landed = check_cursor_landing(name, current.name:lower(), label)
        local garden_ok = true
        if landed then
            -- Standard arrival wait (v2.23.1), same as a garden pass: until
            -- arrival_wait_seconds after selecting the character, then (in
            -- the Mog Garden) the Green Thumb Moogle 2x check (//gh loaded)
            -- before anything opens the Delivery Box / talks to an NPC.
            -- v2.31.0: the zone is read again after the arrival wait (it
            -- can still read as "not the garden" while loading), and a
            -- garden that never confirms loaded is NOT worked in: one relog,
            -- checked again, still not = stop.
            local zinfo = windower.ffxi.get_info()
            if not (zinfo and zinfo.zone == MOG_GARDEN_ZONE_ID) then
                local latest = math.max(state.char_selected_epoch or 0, state.last_arrival_epoch or 0)
                local remaining = latest + config.arrival_wait_seconds - os.time()
                if remaining > 0 then
                    log(label .. ': ' .. display_name(name) .. ' logged in - waiting ' .. remaining .. 's more (arrival_wait_seconds ' .. config.arrival_wait_seconds .. ') for the zone to load...')
                    coroutine.sleep(remaining)
                end
                if not state.running then return false end
                zinfo = windower.ffxi.get_info()
            end
            if zinfo and zinfo.zone == MOG_GARDEN_ZONE_ID then
                local max_wait = math.max(config.login_wait_seconds - config.zone_check_wait_seconds, 0)
                log(label .. ': ' .. display_name(name) .. ' in the Mog Garden - waiting until ' .. config.arrival_wait_seconds .. 's after selecting the character, then the Green Thumb Moogle 2x check (polling up to ' .. max_wait .. 's)...')
                garden_ok = poll_for_furrow_entities(max_wait, config.furrow_poll_settle_seconds)
                if not garden_ok and state.running then
                    error_log(label .. ': ' .. display_name(name) .. ' - the Mog Garden is not confirmed loaded (Green Thumb Moogle 2x check). Checking once more...')
                    garden_ok = gh_garden_loaded()
                end
            end
            if not state.running then return false end
            if garden_ok then
                coroutine.sleep(config.mail_sweep_settle_seconds)
                return state.running
            end
            if garden_relogged then
                error_log(label .. ': the Mog Garden never confirmed loaded on ' .. display_name(name) .. ', even after a relog - stopping. Check the screen.')
                state.running = false
                return false
            end
            garden_relogged = true
            relog = true
            log(label .. ': logging ' .. display_name(name) .. ' out and back in once - the garden did not load.')
        else
            if not state.running then return false end
            log(label .. ': logging straight back out to try ' .. display_name(name) .. ' again.')
        end
    end
    return false
end

-- //ml cash: cash_from (Shadowhammer) mails gil to every character in
-- character_order under cash_threshold, lowest gil first, ONE AT A TIME:
-- log into cash_from, //gh gil <name> <amount>, log into that character,
-- //gh rec force, back to cash_from for the next. v2.30.0: each one is
-- sent enough to reach cash_threshold (never less than cash_amount), so
-- one send per character tops everyone off. cash_from always keeps
-- cash_reserve (5M). Gil comes from what //ml status shows (saved at
-- login / logout); never read (?) = skipped, as are skip_characters and
-- receive_mail = false. Stays on the last receiver.
-- //ml smart runs the same full round as Tier 7 whenever anyone is under
-- cash_threshold and nothing above Tier 7 is due (no once-a-day limit
-- since v2.30.0) - CASH.smart_pick / CASH.top_up_all.
local CASH = {}

-- Logs into name (from wherever the cursor is) and checks it's really
-- that character; a cursor miss retries (login_to_character). false =
-- stopped (state.running off).
function CASH.login(name, label)
    local current = windower.ffxi.get_player()
    if current and current.name and current.name:lower() == name then
        return true
    end
    log(label .. ': logging into ' .. display_name(name) .. '...')
    return login_to_character(name, '//ml cash')
end

-- Live gil of whoever is logged in (nil if it can't be read).
function CASH.gil_now()
    local items = windower.ffxi.get_items()
    return items and tonumber(items.gil) or nil
end

function CASH.from() return tostring(config.cash_from or ''):lower() end
function CASH.amount() return math.floor(tonumber(config.cash_amount) or 0) end
function CASH.reserve() return math.floor(tonumber(config.cash_reserve) or 0) end

-- What target ({name, gil}) is sent (v2.30.0): enough to reach
-- cash_threshold in one go, never less than cash_amount.
-- v2.31.1: always whole cash_amount (1M) mails - the game refused
-- 1,990,076 gil in one mail (Set result BB, 10/03); only exact 1M
-- mails have ever gone through. So the need is rounded UP to whole
-- cash_amounts (1.0M gets 2 x 1M), at most 8 (one full outbox).
-- Returns total, number of mails.
function CASH.amount_for(target)
    local unit = CASH.amount()
    if unit <= 0 then return 0, 0 end
    local need = math.floor((tonumber(config.cash_threshold) or 0) - (tonumber(target and target.gil) or 0))
    local n = math.min(math.max(math.ceil(need / unit), 1), 8)
    return n * unit, n
end

-- Characters to send to, lowest saved gil first (ties: character_order),
-- plus the names left out because their gil is unknown / they are
-- switched off. handled = names already done (this run / today).
function CASH.candidates(from, handled)
    local saved = read_flat_settings_xml(windower.addon_path .. 'data/settings.xml') or {}
    local inv_data = INV.load()
    local list, unknown, off = {}, {}, {}
    for pos, name in ipairs(config.character_order) do
        if name ~= from and not handled[name] then
            local g = tonumber(saved[name] and saved[name].gil)
            if (inv_data and inv_skipped(inv_data, name)) or not CHAR_SWITCHES.is_on(name, 'receive_mail') then
                table.insert(off, (display_name(name)))
            elseif not g or g < 0 then
                table.insert(unknown, (display_name(name)))
            elseif g < config.cash_threshold then
                table.insert(list, {name = name, gil = g, pos = pos})
            end
        end
    end
    table.sort(list, function(a, b)
        if a.gil ~= b.gil then return a.gil < b.gil end
        return a.pos < b.pos
    end)
    return list, unknown, off, saved
end

-- Short reason when cash_from's SAVED gil can't cover a send of amount
-- (default cash_amount) + the reserve (unknown gil = can't tell, so no).
function CASH.sender_short(saved, amount)
    local from = CASH.from()
    amount = amount or CASH.amount()
    local g = tonumber(saved[from] and saved[from].gil)
    if not g or g < 0 then
        return display_name(from) .. '\'s gil has not been read yet'
    end
    if g - amount < CASH.reserve() then
        return display_name(from) .. ' has ' .. format_gil(g) .. ' - sending ' .. format_gil(amount) .. ' would leave less than the ' .. format_gil(CASH.reserve()) .. ' reserve'
    end
    return nil
end

-- "Name 1.0M (+2.0M), ..." for a candidates list.
function CASH.describe(list)
    local names = {}
    for _, t in ipairs(list) do
        table.insert(names, display_name(t.name) .. ' ' .. format_gil(t.gil) .. ' (+' .. format_gil(CASH.amount_for(t)) .. ')')
    end
    return table.concat(names, ', ')
end

-- One send: log into cash_from, //gh gil, log into target.name, //gh rec
-- force, check its gil went up. Returns:
--   'sent', "Name 1.4M"  |  'reserve', why  |  'failed', why  |  'stopped'
function CASH.send_one(target, label)
    local from, reserve = CASH.from(), CASH.reserve()
    local amount, mails = CASH.amount_for(target)
    local unit = CASH.amount()
    log(label .. ': ' .. display_name(target.name) .. ' has ' .. format_gil(target.gil) .. ' - sending ' .. format_gil(amount) .. ' from ' .. display_name(from) .. (mails > 1 and (' (' .. mails .. ' mails of ' .. format_gil(unit) .. ')') or '') .. '.')

    -- 1. Sender.
    if not CASH.login(from, label) then return 'stopped' end
    local have = CASH.gil_now()
    record_gil()
    if not have then
        return 'failed', 'could not read ' .. display_name(from) .. '\'s gil'
    end
    if have - amount < reserve then
        return 'reserve', display_name(from) .. ' has ' .. format_gil(have) .. ' - sending ' .. format_gil(amount) .. ' would leave less than the ' .. format_gil(reserve) .. ' reserve'
    end
    -- v2.31.1: one //gh gil of cash_amount per mail. A later mail that
    -- fails still lets the receiver take what did go, then reports it.
    local sent_amount, fail_why = 0, nil
    for i = 1, mails do
        local result = gh_request('gh gil ' .. target.name .. ' ' .. unit, 'GilResult:%s*(%u+)', config.cash_timeout_seconds)
        record_gil()
        if not state.running then return 'stopped' end
        if result ~= 'SENT' then
            fail_why = 'the send' .. (mails > 1 and (' (' .. i .. '/' .. mails .. ')') or '') .. ' to ' .. display_name(target.name) .. ' ' .. (result and ('answered ' .. result) or ('got no GilResult within ' .. config.cash_timeout_seconds .. 's')) .. ' (GardenHelper\'s error line above says why)'
            break
        end
        sent_amount = sent_amount + unit
        if i < mails then
            coroutine.sleep(config.post_pass_buffer_seconds)
            if not state.running then return 'stopped' end
        end
    end
    if sent_amount == 0 then return 'failed', fail_why end
    amount = sent_amount
    coroutine.sleep(config.post_pass_buffer_seconds)
    if not state.running then return 'stopped' end

    -- 2. Receiver.
    if not CASH.login(target.name, label) then return 'stopped' end
    local before = CASH.gil_now() or 0
    local rec_ok = trigger_inventory_and_wait('rec force')
    if not state.running then return 'stopped' end
    local after, waited = CASH.gil_now() or 0, 0
    while after < before + amount and waited < 5 do
        coroutine.sleep(1)
        waited = waited + 1
        after = CASH.gil_now() or 0
    end
    record_gil()
    if after >= before + amount then
        log(label .. ': ' .. display_name(target.name) .. ' received it - ' .. format_gil(before) .. ' -> ' .. format_gil(after) .. '.')
        if fail_why then return 'failed', fail_why .. ' - ' .. format_gil(amount) .. ' did go and was received' end
        return 'sent', display_name(target.name) .. ' ' .. format_gil(after)
    end
    return 'failed', display_name(target.name) .. '\'s gil went ' .. before .. ' -> ' .. after .. ' (rec ' .. (rec_ok and 'DONE' or 'FAILED') .. ') - the ' .. format_gil(amount) .. ' may still be in its Delivery Box: //gh rec force on it'
end

-- //ml smart Tier 7: the lowest character under cash_threshold (the
-- round starts there) and how many are under it, or nil. Off with
-- smart_cash = false and after a failed / reserve-stopped Tier 7 until
-- the next reset. v2.30.0: no once-per-day limit - anyone under
-- cash_threshold counts every time.
function CASH.smart_pick()
    if not config.smart_cash or CASH.amount() <= 0 then return nil end
    if state.cash_suppressed_day == get_garden_day_string() then return nil end
    local list, _unknown, _off, saved = CASH.candidates(CASH.from(), {})
    if #list == 0 or CASH.sender_short(saved, CASH.amount_for(list[1])) then return nil end
    return list[1], #list
end

-- Tops up everyone under cash_threshold, lowest gil first, one at a time,
-- until nobody is left under it (v2.30.0; //ml cash and //ml smart Tier 7
-- both use it). A send that lands lifts its character to cash_threshold,
-- so each character is sent to at most once per round. Returns
-- sent, failed, stop_reason, outcome ('done' | 'stopped' | 'reserve' | 'failed').
function CASH.top_up_all(label, total)
    local from, reserve = CASH.from(), CASH.reserve()
    local handled, sent, failed = {}, {}, {}
    state.total_mules = total or 0
    state.current_mule = 0
    for _ = 1, #config.character_order do
        if not state.running or state.finish_requested then
            return sent, failed, nil, 'stopped'
        end
        local now_list, _unknown, _off, saved = CASH.candidates(from, handled)
        local target = now_list[1]
        if not target then break end
        local amount = (CASH.amount_for(target))
        local step = #sent + #failed + 1
        if step > state.total_mules then state.total_mules = step end
        state.current_mule = step

        -- Not enough on the sender (saved value) - don't even log in.
        -- (Unknown sender gil: log in and read it.)
        local from_saved = tonumber(saved[from] and saved[from].gil)
        if from_saved and from_saved >= 0 and from_saved - amount < reserve then
            return sent, failed, CASH.sender_short(saved, amount), 'reserve'
        end

        handled[target.name] = true
        local outcome, info = CASH.send_one(target, label .. ' ' .. step .. '/' .. state.total_mules)
        if outcome == 'sent' then
            table.insert(sent, info)
        elseif outcome == 'stopped' then
            return sent, failed, nil, 'stopped'
        else
            if outcome == 'failed' then table.insert(failed, (display_name(target.name))) end
            return sent, failed, info, outcome
        end
        coroutine.sleep(config.post_pass_buffer_seconds)
    end
    return sent, failed, nil, 'done'
end

function CASH.run()
    local from, amount, reserve = CASH.from(), CASH.amount(), CASH.reserve()
    local in_order = false
    for _, name in ipairs(config.character_order) do
        if name == from then in_order = true end
    end
    local player = windower.ffxi.get_player()
    local here = player and player.name and player.name:lower()
    local here_listed = false
    for _, name in ipairs(config.character_order) do
        if name == here then here_listed = true end
    end
    if not in_order or amount <= 0 then
        error_log('//ml cash: config.cash_from ("' .. from .. '") must be in character_order and cash_amount above 0.')
        state.running = false
        return
    end
    if not here_listed then
        error_log('//ml cash only works while logged into a character in character_order (it navigates character select from there). Log into one first.')
        state.running = false
        return
    end
    record_gil()

    local list, unknown, off = CASH.candidates(from, {})
    if #unknown > 0 then
        log('Cash: gil never read (? in //ml status) - skipped: ' .. table.concat(unknown, ', ') .. '. Log into them once to read it.')
    end
    if #off > 0 then
        log('Cash: skip_characters / receive_mail off - skipped: ' .. table.concat(off, ', ') .. '.')
    end
    if #list == 0 then
        log('Cash: no character is under ' .. format_gil(config.cash_threshold) .. ' gil - nothing to send.')
        state.running = false
        return
    end
    log('Cash: ' .. #list .. ' character(s) under ' .. format_gil(config.cash_threshold) .. ', lowest first: ' .. CASH.describe(list)
        .. '. ' .. display_name(from) .. ' sends each enough to reach ' .. format_gil(config.cash_threshold) .. ' (at least ' .. format_gil(amount) .. '), one at a time, and keeps ' .. format_gil(reserve) .. '.')

    local sent, failed, stop_reason = CASH.top_up_all('Cash', #list)

    local stopped = not state.running
    state.running = false
    state.finish_requested = false
    if stop_reason then
        error_log('Cash: stopped - ' .. stop_reason .. '.')
    end
    log('Cash ' .. ((stopped or stop_reason) and 'stopped' or 'done') .. ' - sent to: ' .. (#sent > 0 and table.concat(sent, ', ') or 'none')
        .. (#failed > 0 and ('; FAILED: ' .. table.concat(failed, ', ')) or '') .. '.')
end

-- HUMUS: shared helpers for the humus commands - counts, share weights
-- (HUMUS.weight: furrows / 3 x seed speed, 1h seed = x4, 6h+ = x1), the
-- sender login and the outbox fill used by //ml rich humus <n> and
-- //ml coalition humus (HUMUS.give).
-- v2.33.0 (Mark): plain //ml rich humus no longer starts on humus_from
-- (Woodvf). It is now ARBOR.run with ARBOR.rich_spec(): everyone's count
-- (findAll + Delivery Box, the logged-in character live) is shared by
-- weight, and only characters more than humus_tolerance off their share
-- give or take - anyone over gives, not only Woodvf. The old Woodvf-only
-- HUMUS.run was removed.
local HUMUS = {}

-- Bags, findAll folder and the counts live with the //ml status helpers
-- (ITEM_BAGS, bag_item_count, ... above build_mule_status_report, v2.23.0).
HUMUS.BAGS = ITEM_BAGS
HUMUS.FINDALL_DIR = FINDALL_DIR

function HUMUS.from() return tostring(config.humus_from or ''):lower() end

HUMUS.count = bag_item_count
HUMUS.findall_count = findall_item_count
HUMUS.in_box = box_item_counts

-- Refresh findAll's saved inventory for whoever is logged in.
function HUMUS.findall_refresh()
    windower.send_command('findall')
    coroutine.sleep(3)
end

-- Share weight for a character: furrows / 3 (each missing furrow = 1/3
-- less) x seed speed (its characters.lua harvest_time: up to
-- humus_fast_seed_hours = humus_fast_seed_multiplier, humus_slow_seed_hours
-- or more = 1, straight line in between). Returns weight, "3F 1h x4",
-- and true when the furrow count was not saved (3 assumed).
function HUMUS.weight(name, furrow_data, chars_file)
    local fh = furrow_data[name]
    local furrows, guess = 0, false
    if fh then
        for i = 1, 3 do
            local s = fh['furrow_' .. i .. '_state']
            if s and s ~= '' and s ~= 'not_found' then furrows = furrows + 1 end
        end
    end
    if furrows == 0 then furrows, guess = 3, true end
    local defaults = type(chars_file.defaults) == 'table' and chars_file.defaults or {}
    local o = type(chars_file.overrides) == 'table' and chars_file.overrides[name] or {}
    if type(o) ~= 'table' then o = {} end
    local hours = (tonumber(o.harvest_time or defaults.harvest_time) or 3600) / 3600
    local fast_h = tonumber(config.humus_fast_seed_hours) or 1
    local slow_h = math.max(tonumber(config.humus_slow_seed_hours) or 6, fast_h)
    local fast_x = tonumber(config.humus_fast_seed_multiplier) or 4
    local speed
    if hours <= fast_h then
        speed = fast_x
    elseif hours >= slow_h then
        speed = 1
    else
        speed = fast_x + (1 - fast_x) * (hours - fast_h) / (slow_h - fast_h)
    end
    local w = furrows / 3 * speed
    local hours_text = (hours == math.floor(hours)) and tostring(math.floor(hours)) or string.format('%.1f', hours)
    return w, furrows .. 'F ' .. hours_text .. 'h x' .. string.format('%.3g', w), guess
end

function HUMUS.login(name, label, cmd)
    local current = windower.ffxi.get_player()
    if current and current.name and current.name:lower() == name then
        return true
    end
    log(label .. ': logging into ' .. display_name(name) .. '...')
    return login_to_character(name, cmd or '//ml rich humus')
end

-- One outbox fill as from (//gh mailitem). A FAILED that sent nothing
-- (v2.25.0 - Shadowhammer 10/1 12:51: //ml coalition started right after
-- walking into the Mog Garden from Port San d'Oria; the Green Thumb Moogle
-- was not targetable and the Delivery Box never answered) gets ONE relog
-- of the sender per run - log out and back into the same character, the
-- fresh login every working run had - then one more try.
-- v2.26.0 (Mark): before every fill the garden must be loaded (//gh
-- loaded - also when the run was started right after walking in). Not
-- loaded = the same one relog per run, checked again; still not loaded =
-- FAILED, nothing sent.
function HUMUS.fill(from, label, cmd, item_en, tokens, timeout)
    local request = 'gh mailitem ' .. item_en .. ' ' .. table.concat(tokens, ' ')
    log(label .. ': making sure the Mog Garden has loaded (Green Thumb Moogle check) before opening the Delivery Box...')
    local loaded, why = gh_garden_loaded()
    if not state.running then return nil, nil end
    if not loaded and not HUMUS.relogged then
        HUMUS.relogged = true
        log(label .. ': garden not confirmed loaded (' .. tostring(why or 'no answer') .. ') - logging ' .. display_name(from) .. ' out and back in once...')
        if not login_to_character(from, cmd, true) then return nil, nil end
        loaded, why = gh_garden_loaded()
        if not state.running then return nil, nil end
    end
    if not loaded then
        error_log(label .. ': the Mog Garden never confirmed loaded on ' .. display_name(from) .. ' (//gh loaded: ' .. tostring(why or 'no answer') .. ') - not sending.')
        return 'FAILED', 'MailItemResult: FAILED sent=none'
    end
    local result, line = gh_request(request, 'MailItemResult:%s*(%u+)', timeout)
    if result == 'FAILED' and state.running and not HUMUS.relogged and (line or ''):match('sent=none') then
        HUMUS.relogged = true
        local p = windower.ffxi.get_player()
        local zinfo = windower.ffxi.get_info()
        log(label .. ': the send failed with nothing sent (player status ' .. tostring(p and p.status) .. ', zone ' .. tostring(zinfo and zinfo.zone)
            .. ') - logging ' .. display_name(from) .. ' out and back in once, then trying again...')
        if not login_to_character(from, cmd, true) then return nil, nil end
        result, line = gh_request(request, 'MailItemResult:%s*(%u+)', timeout)
    end
    return result, line
end

-- //ml rich humus <n> (v2.17.0) / //ml coalition humus [n] (v2.24.0):
-- the sender tops every character left in up to n of the item.
-- v2.27.0 (Mark): before anything is planned, every receiver's count is
-- looked up - findAll's saved inventory (the logged-in character live)
-- plus what is already waiting in its Delivery Box (Mail.lua) - and each
-- is sent only what it is short of n (n - has - in box). A character that
-- already has n is left alone. Because it works from the counts, a
-- restarted run (after an error or //ml stop) just carries on - nobody is
-- sent twice - so the old progress files (data/humus_give.lua,
-- data/coalition_give.lua) are no longer used; a leftover one is removed.
-- No findAll file for a character = counted as 0 (warned). If the sender
-- has less than everyone needs, it sends what it can in character_order
-- and the rest are listed. Rounds and receiving are unchanged: fill the
-- outbox one character at a time, log into the characters whose whole
-- amount is in the box (//gh rec force + //findall), back to the sender.
HUMUS.GIVE_FILE = windower.addon_path .. 'data/humus_give.lua'

-- Who sends what, the old progress file, the command name in messages,
-- and whether furrow = false characters are left out.
function HUMUS.spec()
    return {
        from = HUMUS.from(), item = config.humus_item,
        from_key = 'humus_from', item_key = 'humus_item',
        file = HUMUS.GIVE_FILE, file_short = 'data/humus_give.lua',
        cmd = '//ml rich humus', label = 'Rich Humus',
        timeout = config.humus_timeout_seconds,
        skip_no_furrow = true,
    }
end

-- //ml coalition humus [n]: coalition_from (Shadowhammer) tops every other
-- character up to n (default coalition_amount = 1) coalition_item
-- (Coalition Humus). Only skip_characters / receive_mail = false are left
-- out (furrow = false characters get one too).
HUMUS.COALITION_FILE = windower.addon_path .. 'data/coalition_give.lua'

function HUMUS.coalition_spec()
    return {
        from = tostring(config.coalition_from or ''):lower(), item = config.coalition_item,
        from_key = 'coalition_from', item_key = 'coalition_item',
        file = HUMUS.COALITION_FILE, file_short = 'data/coalition_give.lua',
        cmd = '//ml coalition humus', label = 'Coalition Humus',
        timeout = config.coalition_timeout_seconds or config.humus_timeout_seconds,
        skip_no_furrow = false,
    }
end

-- Old (before v2.27.0) progress file: removed. Returns true if one was there.
function HUMUS.give_drop_file(spec)
    local f = io.open(spec.file, 'r')
    if not f then return false end
    f:close()
    os.remove(spec.file)
    return true
end

function HUMUS.give_reset(spec)
    spec = spec or HUMUS.spec()
    if HUMUS.give_drop_file(spec) then
        log(spec.label .. ': removed the old progress file ' .. spec.file_short .. ' (not needed since v2.27.0 - ' .. spec.cmd .. ' <amount> now counts what everyone has).')
    else
        log(spec.label .. ': nothing to reset - ' .. spec.cmd .. ' <amount> counts what everyone has (findAll + Delivery Box) every run, so a restart just carries on.')
    end
end

function HUMUS.give(amount, spec)
    HUMUS.relogged = false
    spec = spec or HUMUS.spec()
    local from = spec.from
    local item_name = tostring(spec.item or '')
    local r = ITEMS:with('en', item_name)
    local in_order, here_listed = false, false
    local player = windower.ffxi.get_player()
    local here = player and player.name and player.name:lower()
    for _, name in ipairs(config.character_order) do
        if name == from then in_order = true end
        if name == here then here_listed = true end
    end
    if not in_order or not r then
        error_log(spec.cmd .. ': config.' .. spec.from_key .. ' ("' .. from .. '") must be in character_order and ' .. spec.item_key .. ' ("' .. item_name .. '") an item name as the game spells it.')
        state.running = false
        return
    end
    if not here_listed then
        error_log(spec.cmd .. ' only works while logged into a character in character_order (it navigates character select from there). Log into one first.')
        state.running = false
        return
    end
    if HUMUS.give_drop_file(spec) then
        log(spec.label .. ': removed the old progress file ' .. spec.file_short .. ' - what everyone already has is counted instead.')
    end
    local inv_data = INV.load()
    if inv_data and inv_data.dry_run then
        error_log(spec.cmd .. ': mail_dry_run is on in GardenHelper\'s ItemTable.lua - nothing would be sent.')
        state.running = false
        return
    end
    local modules = CHAR_SWITCHES.load()
    local recipients, off, no_furrow = {}, {}, {}
    for _, name in ipairs(config.character_order) do
        if name ~= from then
            if (inv_data and inv_skipped(inv_data, name)) or not CHAR_SWITCHES.is_on(name, 'receive_mail', modules) then
                table.insert(off, (display_name(name)))
            elseif spec.skip_no_furrow and not CHAR_SWITCHES.is_on(name, 'furrow', modules) then
                table.insert(no_furrow, (display_name(name)))
            else
                table.insert(recipients, name)
            end
        end
    end
    if #off > 0 then
        log(spec.label .. ': skip_characters / receive_mail off - left out: ' .. table.concat(off, ', ') .. '.')
    end
    if #no_furrow > 0 then
        log(spec.label .. ': furrow = false in characters.lua - left out: ' .. table.concat(no_furrow, ', ') .. '.')
    end
    if #recipients == 0 then
        log(spec.label .. ': no character to send to.')
        state.running = false
        return
    end

    -- 1. What every receiver already has (v2.27.0): findAll's saved
    --    inventory (live for whoever is logged in) + its Delivery Box.
    local have, in_box, unknown = {}, HUMUS.in_box(inv_data, r.id), {}
    for _, name in ipairs(recipients) do
        local n
        if name == here then
            n = HUMUS.count(r.id)
        else
            n = HUMUS.findall_count(name, r.id)
        end
        if n == nil then
            table.insert(unknown, (display_name(name)))
            n = 0
        end
        have[name] = n
        in_box[name] = in_box[name] or 0
    end
    if #unknown > 0 then
        error_log(spec.label .. ': no findAll data for ' .. table.concat(unknown, ', ') .. ' - counted as 0 (log in with findAll loaded, or //findall on them).')
    end
    if not HUMUS.login(from, spec.label, spec.cmd) then state.running = false return end
    local total, where = HUMUS.count(r.id)
    if not total then
        error_log(spec.label .. ': could not read ' .. display_name(from) .. '\'s bags.')
        state.running = false
        return
    end

    -- 2. What each character still gets: amount minus what it has and
    --    what is in its box, in character_order until the sender runs out.
    local left, alloc, owed_total, counts, parts, none, full = total, {}, 0, {}, {}, {}, {}
    for _, name in ipairs(recipients) do
        local want = math.max(amount - have[name] - in_box[name], 0)
        local give = math.min(want, left)
        alloc[name] = give
        left = left - give
        owed_total = owed_total + give
        table.insert(counts, display_name(name) .. ' ' .. have[name] .. (in_box[name] > 0 and ('+' .. in_box[name] .. ' box') or ''))
        if want == 0 then
            table.insert(full, (display_name(name)))
        else
            if give < want then
                table.insert(none, display_name(name) .. ' ' .. (want - give))
            end
            if give > 0 then table.insert(parts, display_name(name) .. ' ' .. give) end
        end
    end
    local function owed(name) return alloc[name] end
    log(spec.label .. ': ' .. spec.cmd .. ' ' .. amount .. ' - everyone topped up to ' .. amount .. '. Already have (findAll + Delivery Box): ' .. table.concat(counts, ', ') .. '.')
    log(spec.label .. ': ' .. display_name(from) .. ' has ' .. total .. ' ' .. r.en .. (where ~= '' and (' (' .. where .. ')') or '')
        .. '. To send: ' .. (#parts > 0 and table.concat(parts, ', ') or 'nothing') .. ' (' .. owed_total .. ' in all)'
        .. (#full > 0 and ('; already have ' .. amount .. ', left alone: ' .. table.concat(full, ', ')) or '') .. '.')
    if #none > 0 then
        error_log(spec.label .. ': ' .. display_name(from) .. ' runs out - not enough for: ' .. table.concat(none, ', ') .. '. Sending what it can; ' .. spec.cmd .. ' ' .. amount .. ' again once it has more finishes them.')
    end
    state.total_mules = #recipients
    state.current_mule = 0
    for _, name in ipairs(recipients) do
        if have[name] >= amount then state.current_mule = state.current_mule + 1 end
    end

    local received, failed = {}, {}
    local stop_reason
    local round = 0
    while state.running and not state.finish_requested do
        local list = {}
        for _, name in ipairs(recipients) do
            if not failed[name] and owed(name) > 0 and in_box[name] > 0 then table.insert(list, name) end
        end
        for _, name in ipairs(recipients) do
            if not failed[name] and owed(name) > 0 and in_box[name] == 0 then table.insert(list, name) end
        end
        local waiting = false
        for _, name in ipairs(recipients) do
            if not failed[name] and in_box[name] > 0 then waiting = true end
        end
        if #list == 0 and not waiting then break end
        round = round + 1
        if round > 200 then
            stop_reason = 'more than 200 rounds - something is not moving'
            break
        end

        local got_any = false
        if #list > 0 then
            if not HUMUS.login(from, spec.label .. ' round ' .. round, spec.cmd) then break end
            local tokens = {}
            for _, name in ipairs(list) do
                table.insert(tokens, name .. ':' .. owed(name))
            end
            log(spec.label .. ' round ' .. round .. ': ' .. display_name(from) .. ' fills its outbox - ' .. #list .. ' character(s) still to send to.')
            local result, line = HUMUS.fill(from, spec.label .. ' round ' .. round, spec.cmd, r.en, tokens, spec.timeout)
            local sent_text = line and line:match('sent=(%S+)') or ''
            for n, c in sent_text:gmatch('(%a+):(%d+)') do
                n, c = n:lower(), tonumber(c)
                if alloc[n] then
                    in_box[n] = in_box[n] + c
                    alloc[n] = math.max(alloc[n] - c, 0)
                    got_any = true
                end
            end
            if not state.running then break end
            if result ~= 'DONE' and result ~= 'FULL' then
                stop_reason = 'the send ' .. (result and ('answered ' .. result) or ('got no MailItemResult within ' .. spec.timeout .. 's')) .. ' (GardenHelper\'s error line above says why)'
            end
            HUMUS.findall_refresh()
        end

        -- Receive: characters with nothing more to come this run.
        local rec_list = {}
        for _, name in ipairs(recipients) do
            if not failed[name] and in_box[name] > 0 and owed(name) == 0 then table.insert(rec_list, name) end
        end
        if #rec_list == 0 then
            for _, name in ipairs(recipients) do
                if not failed[name] and in_box[name] > 0 then table.insert(rec_list, name) end
            end
            if #rec_list > 0 and not stop_reason then
                log(spec.label .. ': no character has its whole amount in the box (more than the whole outbox) - receiving the partial amounts.')
            end
        end
        if #rec_list == 0 and not got_any and not stop_reason then
            stop_reason = 'nothing went into ' .. display_name(from) .. '\'s outbox (full of stacks nobody has received?) - check its Delivery Box'
        end
        for i, name in ipairs(rec_list) do
            if not state.running then break end
            local label = spec.label .. ' round ' .. round .. ' rec ' .. i .. '/' .. #rec_list
            if not HUMUS.login(name, label, spec.cmd) then break end
            local before = HUMUS.count(r.id) or 0
            local rec_ok = trigger_inventory_and_wait('rec force')
            if not state.running then break end
            local after, waited = HUMUS.count(r.id) or 0, 0
            while after - before < in_box[name] and waited < 5 do
                coroutine.sleep(1)
                waited = waited + 1
                after = HUMUS.count(r.id) or 0
            end
            local got = math.max(after - before, 0)
            local had_enough = have[name] >= amount
            in_box[name] = math.max(in_box[name] - got, 0)
            have[name] = after
            received[name] = (received[name] or 0) + got
            HUMUS.findall_refresh()
            if in_box[name] > 0 then
                error_log(label .. ': ' .. display_name(name) .. ' took ' .. got .. ', ' .. in_box[name] .. ' ' .. r.en .. ' still in its Delivery Box (rec ' .. (rec_ok and 'DONE' or 'FAILED') .. ' - inventory full?). Left out of the rest of this run; //gh rec force on it.')
                failed[name] = true
            else
                log(label .. ': ' .. display_name(name) .. ' received ' .. got .. ' - now has ' .. after .. '/' .. amount .. '.')
            end
            if have[name] >= amount and not had_enough then state.current_mule = state.current_mule + 1 end
            coroutine.sleep(config.post_pass_buffer_seconds)
        end
        if stop_reason then break end
    end

    local stopped = not state.running
    state.running = false
    state.finish_requested = false
    if stop_reason then
        error_log(spec.label .. ': stopped - ' .. stop_reason .. '.')
    end
    local done_list, short_list, fail_list, waiting = {}, {}, {}, {}
    local finished = true
    for _, name in ipairs(recipients) do
        if failed[name] then
            table.insert(fail_list, (display_name(name)))
        elseif (received[name] or 0) > 0 and have[name] >= amount then
            table.insert(done_list, display_name(name) .. ' +' .. received[name])
        end
        if have[name] + in_box[name] < amount then
            table.insert(short_list, display_name(name) .. ' ' .. (have[name] + in_box[name]) .. '/' .. amount)
            finished = false
        end
        if in_box[name] > 0 then
            table.insert(waiting, display_name(name) .. ' ' .. in_box[name])
            finished = false
        end
    end
    log(spec.label .. ' ' .. amount .. ' ' .. ((stopped or stop_reason) and 'stopped' or (finished and 'done' or 'done for now')) .. ' - received this run: ' .. (#done_list > 0 and table.concat(done_list, ', ') or 'none')
        .. (#short_list > 0 and ('; still short: ' .. table.concat(short_list, ', ')) or '')
        .. (#fail_list > 0 and ('; FAILED rec: ' .. table.concat(fail_list, ', ')) or '')
        .. (#waiting > 0 and ('; still in the box: ' .. table.concat(waiting, ', ')) or '') .. '.')
    if not finished then
        log(spec.label .. ': ' .. spec.cmd .. ' ' .. amount .. ' again carries on - it counts what everyone has, so nobody is sent twice.')
    end
end

-- //ml arbor (v2.21.0): evens out arbor_item (Arborfruit Seed) between the
-- characters that plant it - characters.lua seed (their override, else
-- defaults.seed) = arbor_item. Anyone planting something else is not
-- counted and not touched. Also left out: skip_characters, receive_mail =
-- false, furrow = false, and anyone without a findAll file (count unknown).
-- Counts: findAll's saved inventories (same bags as //ml humus; the
-- logged-in character live) + what is waiting in each Delivery Box
-- (Mail.lua). Goal: highest - lowest at most arbor_spread (5). Moves as
-- little as it can: of the bands arbor_spread wide that fit the total, the
-- one that changes the fewest characters (then moves the fewest seeds) is
-- used; anyone over it gives down to its top, anyone under gets up to its
-- bottom, everyone inside is left alone unless the total needs one more
-- or one less somewhere. Rounds: log into each giver (//gh rec force first
-- if it has some in its own box), //gh mailitem to the takers, //findall;
-- then log into each taker, //gh rec force, //findall. A full outbox
-- carries on next round. Recounted every run, so a restart just plans
-- again from where things are now. Stays on the last one.
local ARBOR = {}

-- v2.29.0: the same even-out also runs //ml rich humus even (//ml smart
-- Tier 10). A spec says which item, which characters, the band width and
-- the names used in log lines. ARBOR.S = the spec of the run in progress.
function ARBOR.arbor_spec()
    return {key = 'arbor', label = 'Arbor', cmd = '//ml arbor',
        item = config.arbor_item, item_key = 'arbor_item',
        spread = config.arbor_spread, spread_key = 'arbor_spread', default_spread = 5,
        timeout = tonumber(config['arbor_timeout_seconds']) or 300, planters_only = true}
end

-- //ml rich humus even (v2.29.0, Mark): humus_item (Rich Humus) shared
-- EQUALLY - no furrow / seed weights - between every character: humus_from
-- (Woodvf) always counts (even with furrow = false); everyone else as
-- //ml rich humus (skip_characters, receive_mail = false, furrow = false
-- left out). smart_humus_spread 1 = everyone ends on the same count, or
-- one more where it doesn't divide. Anyone over gives, not only Woodvf.
function ARBOR.humus_spec()
    return {key = 'humus', label = 'Even Humus', cmd = '//ml rich humus even',
        item = config.humus_item, item_key = 'humus_item',
        spread = config.smart_humus_spread, spread_key = 'smart_humus_spread', default_spread = 1,
        timeout = tonumber(config.humus_timeout_seconds) or 300, planters_only = false,
        always = tostring(config.humus_from or ''):lower()}
end

-- //ml rich humus (v2.33.0, Mark): no longer starts on humus_from. Every
-- character's Rich Humus is counted (findAll + Delivery Box, the logged-in
-- one live; no findAll file = 0, as before) and shared by weight
-- (HUMUS.weight) between humus_from (always counted) and everyone else
-- //ml rich humus covers (skip_characters, receive_mail = false,
-- furrow = false left out). A character more than humus_tolerance off its
-- share is moved back to within humus_tolerance - anyone over gives, not
-- only Woodvf; everyone already close enough is left alone.
function ARBOR.rich_spec()
    return {key = 'rich', label = 'Rich Humus', cmd = '//ml rich humus',
        item = config.humus_item, item_key = 'humus_item',
        spread = config.humus_tolerance, spread_key = 'humus_tolerance', default_spread = 1,
        timeout = tonumber(config.humus_timeout_seconds) or 300, planters_only = false,
        always = tostring(config.humus_from or ''):lower(),
        weighted = true, unknown_zero = true}
end
ARBOR.S = nil

function ARBOR.login(name, label)
    local current = windower.ffxi.get_player()
    if current and current.name and current.name:lower() == name then
        return true
    end
    log(label .. ': logging into ' .. display_name(name) .. '...')
    return login_to_character(name, (ARBOR.S and ARBOR.S.cmd) or '//ml arbor')
end

-- v2.33.0: final count per character with its own lo_t / hi_t bounds,
-- same total: everyone is clamped into their bounds, then the total is
-- put right one at a time (a character already moving that way first,
-- then one already changing, then an untouched one; within that the one
-- furthest from the middle of its bounds). Returns final, changed - or
-- nil when it can't be done.
function ARBOR.fit(names, held, lo_t, hi_t, total)
    local final, sum = {}, 0
    for _, name in ipairs(names) do
        final[name] = math.min(math.max(held[name], lo_t[name]), hi_t[name])
        sum = sum + final[name]
    end
    local function rank(name, up)
        local d = final[name] - held[name]
        if (up and d < 0) or (not up and d > 0) then return 1 end
        if d ~= 0 then return 2 end
        return 3
    end
    local function off(name) return final[name] - (lo_t[name] + hi_t[name]) / 2 end
    local diff = total - sum
    while diff ~= 0 do
        local up = diff > 0
        local pick
        for _, name in ipairs(names) do
            if (up and final[name] < hi_t[name]) or (not up and final[name] > lo_t[name]) then
                if not pick then
                    pick = name
                else
                    local a, b = rank(name, up), rank(pick, up)
                    if a < b or (a == b and ((up and off(name) < off(pick)) or (not up and off(name) > off(pick)))) then
                        pick = name
                    end
                end
            end
        end
        if not pick then return nil end
        final[pick] = final[pick] + (up and 1 or -1)
        diff = diff + (up and -1 or 1)
    end
    local changed = 0
    for _, name in ipairs(names) do
        if final[name] ~= held[name] then changed = changed + 1 end
    end
    return final, changed
end

-- v2.33.0 //ml rich humus: share = everything / sum of weights x own
-- weight (HUMUS.weight). Bounds: share rounded down - tol to share rounded
-- up + tol. Returns final, total, changed, target (share rounded), wnote.
function ARBOR.weighted_plan(names, held, chars_file, tol, quiet)
    local furrow_data = read_gardenhelper_settings_xml(GH_DIR .. 'data/settings.xml') or {}
    local total, wsum, weight, wnote, guessed = 0, 0, {}, {}, {}
    for _, name in ipairs(names) do
        local w, note, guess = HUMUS.weight(name, furrow_data, chars_file)
        weight[name], wnote[name] = w, note
        if guess then table.insert(guessed, (display_name(name))) end
        total = total + held[name]
        wsum = wsum + w
    end
    if not quiet and #guessed > 0 then
        error_log('Rich Humus: no furrow count saved for ' .. table.concat(guessed, ', ') .. ' - counted as 3 furrows (//gh furrow there once records it).')
    end
    if wsum <= 0 then return nil, total end
    local target, lo_t, hi_t = {}, {}, {}
    for _, name in ipairs(names) do
        local share = total * weight[name] / wsum
        target[name] = math.floor(share + 0.5)
        lo_t[name] = math.max(math.floor(share) - tol, 0)
        hi_t[name] = math.ceil(share) + tol
    end
    local final, changed = ARBOR.fit(names, held, lo_t, hi_t, total)
    return final, total, changed, target, wnote
end

-- Final count per character: all between lo and lo + spread, same total.
-- Returns final, lo, total, changed (nil final if it can't fit).
function ARBOR.plan(names, held, spread)
    local total, n = 0, #names
    for _, name in ipairs(names) do total = total + held[name] end
    local best, best_lo, best_changed, best_moved
    local avg = math.floor(total / n)
    for lo = math.max(avg - spread, 0), avg do
        local hi = lo + spread
        if n * lo <= total and total <= n * hi then
            local final, sum = {}, 0
            for _, name in ipairs(names) do
                final[name] = math.min(math.max(held[name], lo), hi)
                sum = sum + final[name]
            end
            -- Clamping left the total off: one at a time, preferring a
            -- character already moving the other way (1), then one already
            -- changing (2), then an untouched one (3); lowest / highest
            -- count first within that.
            local function rank(name, up)
                local d = final[name] - held[name]
                if (up and d < 0) or (not up and d > 0) then return 1 end
                if d ~= 0 then return 2 end
                return 3
            end
            local diff = total - sum
            while diff ~= 0 do
                local up = diff > 0
                local pick
                for _, name in ipairs(names) do
                    if (up and final[name] < hi) or (not up and final[name] > lo) then
                        if not pick then
                            pick = name
                        else
                            local a, b = rank(name, up), rank(pick, up)
                            if a < b or (a == b and ((up and final[name] < final[pick]) or (not up and final[name] > final[pick]))) then
                                pick = name
                            end
                        end
                    end
                end
                if not pick then break end
                final[pick] = final[pick] + (up and 1 or -1)
                diff = diff + (up and -1 or 1)
            end
            if diff == 0 then
                local changed, moved = 0, 0
                for _, name in ipairs(names) do
                    if final[name] ~= held[name] then changed = changed + 1 end
                    if final[name] > held[name] then moved = moved + final[name] - held[name] end
                end
                if not best or changed < best_changed or (changed == best_changed and moved < best_moved) then
                    best, best_lo, best_changed, best_moved = final, lo, changed, moved
                end
            end
        end
    end
    return best, best_lo, total, best_changed
end

-- Who plants arbor_item, what each has, and the plan. quiet = no log
-- lines and no //findall first (//ml smart's Tier 8 check). Returns a
-- table (r, spread, here, names, have, in_box, held, final, lo, total,
-- changed, lowest, highest), or nil + message + true when it's an error.
function ARBOR.prepare(quiet, spec)
    local S = spec or ARBOR.arbor_spec()
    ARBOR.S = S
    local item_name = tostring(S.item or '')
    local r = ITEMS:with('en', item_name)
    local spread = math.max(math.floor(tonumber(S.spread) or S.default_spread), 0)
    local player = windower.ffxi.get_player()
    local here = player and player.name and player.name:lower()
    local here_listed = false
    for _, name in ipairs(config.character_order) do
        if name == here then here_listed = true end
    end
    if not r then
        return nil, S.cmd .. ': ' .. S.item_key .. ' ("' .. item_name .. '") must be an item name as the game spells it.', true
    end
    if not here_listed then
        return nil, S.cmd .. ' only works while logged into a character in character_order (it navigates character select from there). Log into one first.', true
    end
    local inv_data = INV.load()
    if inv_data and inv_data.dry_run then
        return nil, S.cmd .. ': mail_dry_run is on in GardenHelper\'s ItemTable.lua - nothing would be sent.', true
    end
    local chars_file = load_gh_file('characters.lua')
    if S.planters_only and type(chars_file) ~= 'table' then
        return nil, S.cmd .. ': could not read GardenHelper\'s characters.lua (who plants ' .. r.en .. ').', true
    end
    if type(chars_file) ~= 'table' then chars_file = {} end
    local defaults = type(chars_file.defaults) == 'table' and chars_file.defaults or {}
    local overrides = type(chars_file.overrides) == 'table' and chars_file.overrides or {}
    local want = r.en:lower()
    local modules = CHAR_SWITCHES.load()

    -- Who plants it, and what each has (findAll + Delivery Box; the
    -- logged-in one live).
    if not quiet then HUMUS.findall_refresh() end
    local names, have, off, no_furrow, unknown = {}, {}, {}, {}, {}
    for _, name in ipairs(config.character_order) do
        local o = type(overrides[name]) == 'table' and overrides[name] or {}
        if not S.planters_only or tostring(o.seed or defaults.seed or ''):lower() == want or name == S.always then
            if (inv_data and inv_skipped(inv_data, name)) or not CHAR_SWITCHES.is_on(name, 'receive_mail', modules) then
                table.insert(off, (display_name(name)))
            elseif name ~= S.always and not CHAR_SWITCHES.is_on(name, 'furrow', modules) then
                table.insert(no_furrow, (display_name(name)))
            else
                local n
                if name == here then
                    n = HUMUS.count(r.id)
                else
                    n = HUMUS.findall_count(name, r.id)
                end
                if n == nil and S.unknown_zero then
                    table.insert(unknown, (display_name(name)))
                    n = 0
                end
                if n == nil then
                    table.insert(unknown, (display_name(name)))
                else
                    have[name] = n
                    table.insert(names, name)
                end
            end
        end
    end
    if not quiet then
        if #off > 0 then
            log(S.label .. ': skip_characters / receive_mail off - left out: ' .. table.concat(off, ', ') .. '.')
        end
        if #no_furrow > 0 then
            log(S.label .. ': furrow = false in characters.lua - left out: ' .. table.concat(no_furrow, ', ') .. '.')
        end
        if #unknown > 0 then
            error_log(S.label .. ': no findAll data for ' .. table.concat(unknown, ', ') .. (S.unknown_zero and ' - counted as 0' or ' - left out (count unknown') .. (S.unknown_zero and ' (' or '; ') .. 'log in with findAll loaded, or //findall on them).')
        end
    end
    if #names < 2 then
        return nil, S.label .. ': ' .. #names .. ' character(s) ' .. (S.planters_only and 'planting ' or 'sharing ') .. r.en .. ' - nothing to even out.', false
    end
    local box_all = HUMUS.in_box(inv_data, r.id)
    local in_box, held, parts = {}, {}, {}
    for _, name in ipairs(names) do
        in_box[name] = box_all[name] or 0
        held[name] = have[name] + in_box[name]
        table.insert(parts, display_name(name) .. ' ' .. have[name] .. (in_box[name] > 0 and ('+' .. in_box[name] .. ' box') or ''))
    end
    if not quiet then
        log(S.label .. ': ' .. #names .. ' characters ' .. (S.planters_only and 'plant ' or 'share ') .. r.en .. ' - ' .. table.concat(parts, ', ') .. '.')
    end

    local final, lo, total, changed, target, wnote
    if S.weighted then
        final, total, changed, target, wnote = ARBOR.weighted_plan(names, held, chars_file, spread, quiet)
    else
        final, lo, total, changed = ARBOR.plan(names, held, spread)
    end
    if not final then
        return nil, S.label .. ': ' .. total .. ' ' .. r.en .. ' can\'t be split over ' .. #names .. ' characters with ' .. S.spread_key .. ' ' .. spread .. ' (0 needs an exact split).', true
    end
    local lowest, highest = math.huge, 0
    for _, name in ipairs(names) do
        lowest = math.min(lowest, held[name])
        highest = math.max(highest, held[name])
    end
    return {S = S, r = r, spread = spread, here = here, names = names, have = have, in_box = in_box, held = held,
        final = final, lo = lo, total = total, changed = changed, lowest = lowest, highest = highest,
        target = target, wnote = wnote}
end

-- //ml smart Tier 8: the plan when something needs moving, else nil.
-- Checked at most every smart_arbor_check_seconds (findAll files are read
-- each time); off with smart_arbor = false and, after a Tier 8 run that
-- failed or stopped short, until the next reset.
-- v2.29.0: spec = ARBOR.humus_spec() for Tier 10 (smart_humus,
-- smart_humus_check_seconds, state.humus_check / humus_suppressed_day).
function ARBOR.smart_pick(spec)
    local S = spec or ARBOR.arbor_spec()
    if not config['smart_' .. S.key] then return nil end
    if state[S.key .. '_suppressed_day'] == get_garden_day_string() then return nil end
    local now = os.time()
    local chk = state[S.key .. '_check']
    if chk and now - chk.epoch < (tonumber(config['smart_' .. S.key .. '_check_seconds']) or 300) then
        return chk.pick
    end
    local ok, c = pcall(ARBOR.prepare, true, S)
    local pick = (ok and type(c) == 'table' and c.changed > 0) and c or nil
    state[S.key .. '_check'] = {epoch = now, pick = pick}
    return pick
end

-- smart = called from //ml smart (Tier 8): leaves state.running alone
-- when it ends. Returns 'done', 'none' (nothing to move), 'stopped'
-- (//ml stop / finish) or 'failed'.
-- spec (v2.29.0): ARBOR.humus_spec() for //ml rich humus even; nil = arbor.
function ARBOR.run(smart, spec)
    local function finish()
        if not smart then
            state.running = false
            state.finish_requested = false
        end
    end
    local c, msg, is_error = ARBOR.prepare(false, spec)
    local S = ARBOR.S
    if not c then
        if is_error then error_log(msg) else log(msg) end
        finish()
        return is_error and 'failed' or 'none'
    end
    local r, spread, here, names, have, in_box, held = c.r, c.spread, c.here, c.names, c.have, c.in_box, c.held
    local final, lo, total, changed, lowest, highest = c.final, c.lo, c.total, c.changed, c.lowest, c.highest
    if c.target then
        local sp = {}
        for _, name in ipairs(names) do
            table.insert(sp, display_name(name) .. ' ' .. c.target[name] .. ' (' .. c.wnote[name] .. ')')
        end
        log(S.label .. ': ' .. total .. ' total, weighted shares (3 furrows / ' .. tostring(config.humus_fast_seed_hours) .. 'h seed = x' .. tostring(config.humus_fast_seed_multiplier)
            .. ', ' .. tostring(config.humus_slow_seed_hours) .. 'h+ = x1, 1/3 off per missing furrow): ' .. table.concat(sp, ', ') .. '.')
    end
    if changed == 0 then
        if c.target then
            log(S.label .. ': everyone is within ' .. spread .. ' of their share (' .. S.spread_key .. '). Nothing to move.')
        else
            log(S.label .. ': ' .. total .. ' total, ' .. lowest .. ' to ' .. highest .. ' - already within ' .. spread .. '. Nothing to move.')
        end
        finish()
        return 'none'
    end
    local give, givers, takers, gparts, tparts = {}, {}, {}, {}, {}
    -- The logged-in character first when it gives (saves a login).
    if held[here] and final[here] < held[here] then table.insert(givers, here) end
    for _, name in ipairs(names) do
        if final[name] < held[name] then
            give[name] = held[name] - final[name]
            if name ~= here then table.insert(givers, name) end
            table.insert(gparts, display_name(name) .. ' ' .. held[name] .. '->' .. final[name])
        elseif final[name] > held[name] then
            table.insert(takers, name)
            table.insert(tparts, display_name(name) .. ' ' .. held[name] .. '->' .. final[name])
        end
    end
    local function owed(name)
        return math.max(final[name] - have[name] - in_box[name], 0)
    end
    log(S.label .. ': ' .. total .. ' total, now ' .. lowest .. ' to ' .. highest .. ' - '
        .. (c.target and ('moving anyone more than ' .. spread .. ' off their share back to within ' .. spread) or ('evening out to ' .. lo .. '-' .. (lo + spread)))
        .. ' (' .. S.spread_key .. ' ' .. spread .. '). Giving: '
        .. table.concat(gparts, ', ') .. '. Taking: ' .. table.concat(tparts, ', ') .. '. Everyone else is left alone.')
    if not smart then
        state.total_mules = #takers
        state.current_mule = 0
    end

    local received, failed = {}, {}
    local stop_reason
    local round = 0
    while state.running and not state.finish_requested do
        local short, waiting = false, false
        for _, name in ipairs(takers) do
            if not failed[name] and owed(name) > 0 then short = true end
            if not failed[name] and in_box[name] > 0 then waiting = true end
        end
        if not short and not waiting then break end
        round = round + 1
        if round > 50 then
            stop_reason = 'more than 50 rounds - something is not moving'
            break
        end
        local moved = false

        -- 3. Each giver fills its outbox for the takers still short.
        for _, g in ipairs(givers) do
            if not state.running or stop_reason then break end
            local still = {}
            for _, name in ipairs(takers) do
                if not failed[name] and owed(name) > 0 then table.insert(still, name) end
            end
            if #still == 0 then break end
            if give[g] > 0 then
                local label = S.label .. ' round ' .. round .. ' ' .. display_name(g)
                if not ARBOR.login(g, label) then stop_reason = 'could not log into ' .. display_name(g) break end
                if in_box[g] > 0 then
                    log(label .. ': ' .. in_box[g] .. ' ' .. r.en .. ' in its own Delivery Box - receiving it first.')
                    trigger_inventory_and_wait('rec force')
                    in_box[g] = 0
                end
                local live = HUMUS.count(r.id) or 0
                have[g] = live
                give[g] = math.max(math.min(give[g], live - final[g]), 0)
                if give[g] == 0 then
                    log(label .. ': has ' .. live .. ' - nothing spare after all.')
                else
                    local budget, tokens = give[g], {}
                    for _, name in ipairs(still) do
                        if budget <= 0 then break end
                        local c = math.min(owed(name), budget)
                        table.insert(tokens, name .. ':' .. c)
                        budget = budget - c
                    end
                    log(label .. ': has ' .. live .. ', sends ' .. give[g] .. ' (' .. table.concat(tokens, ' ') .. ').')
                    local result, line = gh_request('gh mailitem ' .. r.en .. ' ' .. table.concat(tokens, ' '), 'MailItemResult:%s*(%u+)', S.timeout)
                    if not state.running then break end
                    local sent_text = line and line:match('sent=(%S+)') or ''
                    for n, c in sent_text:gmatch('(%a+):(%d+)') do
                        n, c = n:lower(), tonumber(c)
                        if in_box[n] and c > 0 then
                            in_box[n] = in_box[n] + c
                            give[g] = math.max(give[g] - c, 0)
                            moved = true
                        end
                    end
                    have[g] = HUMUS.count(r.id) or have[g]
                    if result ~= 'DONE' and result ~= 'FULL' then
                        stop_reason = 'the send from ' .. display_name(g) .. ' ' .. (result and ('answered ' .. result) or ('got no MailItemResult within ' .. S.timeout .. 's')) .. ' (GardenHelper\'s error line above says why)'
                    end
                    HUMUS.findall_refresh()
                end
            end
        end
        if not state.running then break end

        -- 4. Each taker with some in its box receives it.
        for _, name in ipairs(takers) do
            if not state.running then break end
            if not failed[name] and in_box[name] > 0 then
                local label = S.label .. ' round ' .. round .. ' rec ' .. display_name(name)
                if not ARBOR.login(name, label) then stop_reason = stop_reason or ('could not log into ' .. display_name(name)) break end
                local before = HUMUS.count(r.id) or 0
                local rec_ok = trigger_inventory_and_wait('rec force')
                if not state.running then break end
                local after, waited = HUMUS.count(r.id) or 0, 0
                while after - before < in_box[name] and waited < 5 do
                    coroutine.sleep(1)
                    waited = waited + 1
                    after = HUMUS.count(r.id) or 0
                end
                local got = math.max(after - before, 0)
                in_box[name] = math.max(in_box[name] - got, 0)
                have[name] = after
                received[name] = (received[name] or 0) + got
                if got > 0 then moved = true end
                HUMUS.findall_refresh()
                if in_box[name] > 0 then
                    error_log(label .. ': took ' .. got .. ', ' .. in_box[name] .. ' ' .. r.en .. ' still in its Delivery Box (rec ' .. (rec_ok and 'DONE' or 'FAILED') .. ' - inventory full?). Left out of the rest of this run; //gh rec force on it.')
                    failed[name] = true
                else
                    log(label .. ': received ' .. got .. ' - now has ' .. after .. '/' .. final[name] .. '.')
                    if after >= final[name] and after - got < final[name] then state.current_mule = state.current_mule + 1 end
                end
                coroutine.sleep(config.post_pass_buffer_seconds)
            end
        end
        if stop_reason then break end
        if not moved then
            stop_reason = 'nothing was sent or received this round (givers have less than findAll said, or an outbox is full of stacks nobody has received) - check their Delivery Boxes'
            break
        end
    end

    local stopped = not state.running
    local finishing = state.finish_requested
    finish()
    if stop_reason then
        error_log(S.label .. ': stopped - ' .. stop_reason .. '.')
    end
    local now_parts, short_list, fail_list, waiting = {}, {}, {}, {}
    lowest, highest = math.huge, 0
    for _, name in ipairs(names) do
        local cur = have[name] + in_box[name]
        lowest = math.min(lowest, cur)
        highest = math.max(highest, cur)
        table.insert(now_parts, display_name(name) .. ' ' .. have[name])
        if failed[name] then
            table.insert(fail_list, (display_name(name)))
        elseif final[name] > held[name] and have[name] < final[name] then
            table.insert(short_list, display_name(name) .. ' ' .. have[name] .. '/' .. final[name])
        end
        if in_box[name] > 0 then table.insert(waiting, display_name(name) .. ' ' .. in_box[name]) end
    end
    log(S.label .. ' ' .. ((stopped or stop_reason) and 'stopped' or 'done') .. ' - now: ' .. table.concat(now_parts, ', ') .. ' (' .. lowest .. ' to ' .. highest .. ', box included)'
        .. (#short_list > 0 and ('; still short: ' .. table.concat(short_list, ', ')) or '')
        .. (#fail_list > 0 and ('; FAILED rec: ' .. table.concat(fail_list, ', ')) or '')
        .. (#waiting > 0 and ('; still in the box (' .. S.cmd .. ' again, or //ml rec): ' .. table.concat(waiting, ', ')) or '') .. '.')
    if stop_reason or #fail_list > 0 then return 'failed' end
    if stopped or finishing then return 'stopped' end
    if #short_list > 0 or #waiting > 0 then return 'failed' end
    return 'done'
end

-- //ml smart Tier 9 (v2.28.0, last tier): a character holding items its
-- //gh send would mail out (ItemTable.lua action "send", or "save" with a
-- min_save and a mail_to) gets a visit that runs ONLY //gh inv send auto,
-- then //findall. Read from findAll's saved inventories (live bags for the
-- logged-in character), using the same rules as GardenHelper's
-- send_allowance: main inventory only, unless the item has
-- PullFromBags = true (then every bag counts); min_save kept back; at
-- least min_mail (min_mail at stack size or more = a full stack's worth).
-- Off with mail_dry_run, skip_characters, characters.lua send_mail = false
-- or smart_send = false. A visit that leaves the same items behind isn't
-- repeated for that character until its items change or the day ends.
local SEND = {}

local function send_trim_lower(v)
    return (tostring(v or ''):gsub('%s+', ''):lower())
end

local function send_num(v, default)
    v = tonumber(v)
    if v == nil then return default end
    return math.max(math.floor(v), 0)
end

-- {id = {main = n, all = n}} for name, or nil when unknown (no findAll
-- file / bags unreadable).
function SEND.holdings(name, here)
    local out = {}
    local function add(bag, id, n)
        id = tonumber(id)
        n = tonumber(n) or 0
        if not id or id == 0 or n <= 0 then return end
        out[id] = out[id] or {main = 0, all = 0}
        out[id].all = out[id].all + n
        if bag == 'inventory' then out[id].main = out[id].main + n end
    end
    if name == here then
        local items = windower.ffxi.get_items()
        if type(items) ~= 'table' then return nil end
        for _, bag in ipairs(ITEM_BAGS) do
            local b = items[bag]
            if type(b) == 'table' and b.enabled ~= false then
                for i = 1, (tonumber(b.max) or 80) do
                    local it = b[i]
                    -- status 0 only (not equipped / in bazaar), like //gh send.
                    if type(it) == 'table' and it.id and (bag ~= 'inventory' or (it.status or 0) == 0) then
                        add(bag, it.id, it.count)
                    end
                end
            end
        end
        return out
    end
    local proper = tostring(name):lower():gsub('^%l', string.upper)
    local chunk = loadfile(FINDALL_DIR .. proper .. '.lua')
    if not chunk then return nil end
    local ok, t = pcall(chunk)
    if not ok or type(t) ~= 'table' then return nil end
    for _, bag in ipairs(ITEM_BAGS) do
        local b = t[bag]
        if type(b) == 'table' then
            for id, n in pairs(b) do add(bag, id, n) end
        end
    end
    return out
end

-- ItemTable.lua's items + settings, or nil.
function SEND.load_items()
    local t = load_gh_file(gh_item_table_name())
    if not t or type(t.items) ~= 'table' then return nil end
    return t
end

-- name's view of ItemTable.lua items (v2.34.0): GardenHelper's
-- per-character override lines ["id:Character"] = {...} replace the [id]
-- line for that character (fields they leave out come from the [id]
-- line); every other override line is left out. Same rules as inv.lua
-- v4.12.0's apply_overrides.
function SEND.items_for(items, name)
    local out, over = {}, {}
    for k, e in pairs(items) do
        if type(e) == 'table' then
            if type(k) == 'number' then
                out[k] = e
            elseif type(k) == 'string' then
                local id, who = k:match('^%s*(%d+)%s*:%s*(.-)%s*$')
                if id and who ~= '' and who:lower() == name then over[tonumber(id)] = e end
            end
        end
    end
    for id, e in pairs(over) do
        local m = {}
        if out[id] then
            for f, v in pairs(out[id]) do m[f] = v end
        end
        for f, v in pairs(e) do m[f] = v end
        out[id] = m
    end
    return out
end

-- What name's //gh send would mail: list of {id, name, count, to} and a
-- signature string (for the repeat guard). nil when its inventory is
-- unknown. Empty list = nothing to send.
function SEND.pending(name, here, item_data, inv_data)
    local held = SEND.holdings(name, here)
    if not held then return nil end
    local list, sig = {}, {}
    local to_held = {}  -- recipients' holdings for mail_cap (false = unknown)
    for id, e in pairs(SEND.items_for(item_data.items, name)) do
        local h = type(id) == 'number' and type(e) == 'table' and held[id]
        if h then
            local action = send_trim_lower(e.action)
            local to = send_trim_lower(e.mail_to)
            local min_save = send_num(e.min_save, 0)
            local pull = e.PullFromBags == true or send_trim_lower(e.PullFromBags) == 'true'
            local amount
            if to ~= '' and to ~= name then
                if action == 'send' then
                    amount = math.max((pull and h.all or h.main) - min_save, 0)
                elseif action == 'save' and min_save > 0 then
                    local extra = h.all - min_save
                    if not pull then extra = math.min(h.main, extra) end
                    amount = math.max(extra, 0)
                end
            end
            -- mail_cap (v2.35.0, GardenHelper inv v4.13.0): never more than
            -- mail_to still has room for (its findAll bags + Delivery Box).
            -- The rest is sold by //gh sell, so it isn't a reason to visit.
            local cap = send_num(e.mail_cap, 0)
            if amount and amount > 0 and cap > 0 then
                if to_held[to] == nil then to_held[to] = SEND.holdings(to, here) or false end
                local th = to_held[to]
                if th then
                    local have = (th[id] and th[id].all or 0) + (box_item_counts(inv_data, id)[to] or 0)
                    amount = math.min(amount, math.max(cap - have, 0))
                end
            end
            if amount and amount > 0 then
                local r = ITEMS[id]
                local stack = r and tonumber(r.stack) or 1
                local min_mail = send_num(e.min_mail, stack)
                if stack > 1 and min_mail >= stack then
                    amount = math.floor(amount / stack) * stack
                end
                if amount > 0 and amount >= math.max(min_mail, 1) then
                    table.insert(list, {id = id, name = e.name or (r and r.en) or tostring(id), count = amount, to = to})
                    table.insert(sig, id .. ':' .. amount)
                end
            end
        end
    end
    table.sort(list, function(a, b) return a.id < b.id end)
    table.sort(sig)
    return list, table.concat(sig, ',')
end

-- Is Tier 9 allowed to visit name at all?
local function send_allowed(inv_data, name, modules)
    return inv_data and not inv_data.dry_run and not inv_skipped(inv_data, name)
        and CHAR_SWITCHES.is_on(name, 'send_mail', modules)
end

-- //ml smart Tier 9: {name, list, sig}, count of characters with
-- something to send - or nil. The logged-in character first, then the
-- one with the most items, then character_order. Re-read at most every
-- smart_send_check_seconds (findAll files are read each time).
function SEND.smart_pick(current_name)
    if not config.smart_send then return nil end
    local now, today = os.time(), get_garden_day_string()
    local chk = state.send_check
    if chk and now - chk.epoch < (tonumber(config.smart_send_check_seconds) or 300) and chk.here == current_name then
        return chk.pick, chk.n
    end
    local item_data, inv_data = SEND.load_items(), INV.load()
    local pick, n = nil, 0
    if item_data and inv_data and not inv_data.dry_run then
        local modules = CHAR_SWITCHES.load()
        for _, name in ipairs(config.character_order) do
            if send_allowed(inv_data, name, modules) then
                local ok, list, sig = pcall(SEND.pending, name, current_name, item_data, inv_data)
                local sup = state.send_suppressed[name]
                if ok and list and #list > 0 and not (sup and sup.day == today and sup.sig == sig) then
                    n = n + 1
                    local cand = {name = name, list = list, sig = sig}
                    if not pick
                        or (name == current_name and pick.name ~= current_name)
                        or (pick.name ~= current_name and #list > #pick.list) then
                        pick = cand
                    end
                end
            end
        end
    end
    state.send_check = {epoch = now, here = current_name, pick = pick, n = n}
    return pick, n
end

-- "3 Moat Carp > Vayne, 12 Kitron > Mythrandiir" (first few).
function SEND.describe(list, max)
    local parts = {}
    for i, it in ipairs(list) do
        if i > (max or 4) then
            table.insert(parts, '+' .. (#list - i + 1) .. ' more')
            break
        end
        table.insert(parts, it.count .. ' ' .. it.name .. ' > ' .. display_name(it.to))
    end
    return table.concat(parts, ', ')
end

-- One Tier 9 visit: log in (if needed), //gh inv send auto, //findall.
-- Returns 'done', 'left' (something still waiting - not repeated until
-- its items change or the reset), or 'stopped'.
function SEND.visit(pick)
    local name = pick.name
    local current = windower.ffxi.get_player()
    if not (current and current.name and current.name:lower() == name) then
        if not login_to_character(name, 'Tier 9') then return 'stopped' end
    end
    if not state.running then return 'stopped' end
    local ok = trigger_inventory_and_wait('send')
    if not state.running then return 'stopped' end
    HUMUS.findall_refresh()
    state.send_check = nil
    local item_data = SEND.load_items()
    local list, sig = nil, nil
    if item_data then list, sig = SEND.pending(name, name, item_data, INV.load()) end
    if not ok or (list and #list > 0) then
        error_log('Tier 9: ' .. display_name(name) .. (ok and '' or ' (InvResult not DONE)')
            .. (list and #list > 0 and (' still holds ' .. SEND.describe(list)) or '')
            .. ' - not logging in to send again until its items change or the next reset. //ml status I column / //gh send on it.')
        state.send_suppressed[name] = {day = get_garden_day_string(), sig = sig or pick.sig}
        return 'left'
    end
    state.send_suppressed[name] = nil
    return 'done'
end

-- One Tier 11 visit (v2.40.0): a seed error whose seed is back.
-- Seed in its bags: clear the error, log in, pass (//gh full) - it plants.
-- Seed only in its Delivery Box: log in, pass (furrows still skipped),
-- receive the mail (//gh inv rec auto if it's not in the bags yet), then
-- clear the error and a second pass to plant. Then //findall. Error still
-- there = not picked again until the seed count changes or the reset.
-- Returns 'done', 'left' or 'stopped'.
function INV.seed_visit(pick)
    local name, r = pick.name, pick.r
    local path = GH_DIR .. 'data/settings.xml'
    local function clear()
        local ok, err = reset_fields_in_settings_xml(path, function(n)
            if n == name then return {furrow_seed_error = false, furrow_seed_error_at = false} end
            return nil
        end)
        if not ok then
            error_log('Tier 11: could not clear the seed error on ' .. display_name(name) .. ': ' .. tostring(err))
            return false
        end
        tell_gardenhelper_to_reload()
        coroutine.sleep(1)
        return true
    end
    local function suppress()
        local _, _, sig = INV.seed_counts(name, r, INV.load(), name)
        state.seed_suppressed[name] = {day = get_garden_day_string(), sig = sig}
    end

    local in_bags = pick.bags > 0
    if in_bags then
        log('Tier 11: ' .. display_name(name) .. ' - ' .. r.en .. ' is back (' .. INV.seed_where(pick) .. ') - clearing its seed error.')
        if not clear() then
            state.seed_suppressed[name] = {day = get_garden_day_string(), sig = pick.sig}
            return 'left'
        end
    end

    local current = windower.ffxi.get_player()
    local already = current and current.name and current.name:lower() == name
    if not already then
        if not login_to_character(name, 'Tier 11') then return 'stopped' end
    end
    if not state.running then return 'stopped' end
    run_pass_for_current_character(nil, nil, already, true)
    if not state.running then return 'stopped' end

    if not in_bags then
        local n = bag_item_count(r.id) or 0
        if n == 0 then
            log('Tier 11: receiving ' .. r.en .. ' from the Delivery Box...')
            trigger_inventory_and_wait('rec')
            if not state.running then return 'stopped' end
            n = bag_item_count(r.id) or 0
        end
        if n == 0 then
            error_log('Tier 11: ' .. display_name(name) .. ' - no ' .. r.en .. ' in its bags after receiving its mail - not trying again until its ' .. r.en .. ' count changes or the next reset. //gh rec force on it, then //ml furrow recheck.')
            suppress()
            return 'left'
        end
        log('Tier 11: ' .. n .. ' ' .. r.en .. ' in the bags now - clearing the seed error and planting...')
        if not clear() then
            suppress()
            return 'left'
        end
        coroutine.sleep(config.post_pass_buffer_seconds)
        run_pass_for_current_character(nil, nil, true, true)
        if not state.running then return 'stopped' end
    end

    HUMUS.findall_refresh()
    local after = read_gardenhelper_settings_xml(path) or {}
    local fh = after[name]
    if fh and (fh.furrow_seed_error or '') ~= '' then
        error_log('Tier 11: ' .. display_name(name) .. ' still has a seed error (' .. tostring(fh.furrow_seed_error) .. ') - not picked again until its ' .. r.en .. ' count changes or the next reset. //ml status F column / //gh status on it.')
        suppress()
        return 'left'
    end
    state.seed_suppressed[name] = nil
    log('Tier 11: ' .. display_name(name) .. ' - seed error cleared, furrows worked again.')
    return 'done'
end

local function next_jst_reset_epoch()
    local now = os.time()
    local day_start = now - ((now - JST_RESET_UTC_OFFSET_SECONDS) % 86400)
    return day_start + 86400
end

-- //ml eph / //ml smart Tier 12 (v2.41.0, Mark): crystals saved at the
-- Ephemeral Moogle on the mules that don't craft (eph_donors) go to the
-- characters that do (eph_crafters), only in full stacks of clusters -
-- 144 crystals = 12 clusters at a time. Each stack goes to the crafter
-- holding the FEWEST crystals of that element right now (running total).
-- Running total per crafter and element = its bags (findAll's saved
-- inventory, live for the logged-in one; crystals + 12 per cluster) + its
-- own Ephemeral Moogle stock (GardenHelper's eph_crystals) + crystals /
-- clusters still in its Delivery Box (Mail.lua). Totals, each donor's
-- stock, the crystals //ml eph has sent each crafter so far and a log of
-- every send are kept in data/eph_crystals.lua (//ml eph status).
-- A donor visit: log in, //gh ephstock, then per element while 144+ are
-- stored: //gh ephwithdraw <element> <stacks> (up to eph_stacks_per_trip,
-- one free inventory slot each), //gh mailitem <cluster> to the lowest
-- crafters, totals updated. Outbox full / a failed send: what is left in
-- inventory is traded back (//gh crystals) and the rest waits for the
-- next visit. The crafters pick their mail up as Tier 6.
local EPH = {
    NAMES = {'Fire', 'Ice', 'Wind', 'Earth', 'Lightning', 'Water', 'Light', 'Dark'},
    CRYSTAL_ID = 4096,   -- + element - 1
    CLUSTER_ID = 4104,   -- + element - 1
    STACK = 144,
    FILE = windower.addon_path .. 'data/eph_crystals.lua',
}

local function eph_list(key)
    local out = {}
    for _, n in ipairs(type(config[key]) == 'table' and config[key] or {}) do
        table.insert(out, tostring(n):lower())
    end
    return out
end
function EPH.donors_cfg() return eph_list('eph_donors') end
function EPH.crafters_cfg() return eph_list('eph_crafters') end

-- "1,2,...,8" -> {8 numbers}, or nil.
function EPH.parse(text)
    local out = {}
    for v in tostring(text or ''):gmatch('[^,%s]+') do table.insert(out, tonumber(v) or 0) end
    return (#out == 8) and out or nil
end

-- A character's saved moogle stock (GardenHelper settings.xml), or nil.
function EPH.saved_stock(furrow_data, name)
    local fh = furrow_data and furrow_data[name]
    return fh and EPH.parse(fh.eph_crystals) or nil
end

function EPH.text(stock, only_nonzero)
    if not stock then return 'unknown' end
    local parts = {}
    for i, n in ipairs(EPH.NAMES) do
        if not only_nonzero or (stock[i] or 0) > 0 then table.insert(parts, n .. ' ' .. (stock[i] or 0)) end
    end
    return #parts > 0 and table.concat(parts, ', ') or 'none'
end

-- Full stacks a stock holds: total, {per element}.
function EPH.stacks(stock)
    local per, total = {}, 0
    for i = 1, 8 do
        per[i] = math.floor(((stock and stock[i]) or 0) / EPH.STACK)
        total = total + per[i]
    end
    return total, per
end

-- Crafters that can be sent to (not skip_characters, receive_mail on).
function EPH.recipients(inv_data, modules)
    local out, off = {}, {}
    for _, name in ipairs(EPH.crafters_cfg()) do
        if (inv_data and inv_skipped(inv_data, name)) or not CHAR_SWITCHES.is_on(name, 'receive_mail', modules) then
            table.insert(off, (display_name(name)))
        else
            table.insert(out, name)
        end
    end
    return out, off
end

-- Donors allowed to send (mail_dry_run off, not skipped, send_mail on).
function EPH.donor_ok(inv_data, name, modules)
    return inv_data and not inv_data.dry_run and not inv_skipped(inv_data, name)
        and CHAR_SWITCHES.is_on(name, 'send_mail', modules)
end

-- Every donor with at least one full stack stored: {name, stock, stacks,
-- sig}, the logged-in one first, then eph_donors order. Suppressed ones
-- (a visit left the same stock behind today) left out unless all.
function EPH.donor_list(furrow_data, inv_data, current_name, all)
    local modules, list, today = CHAR_SWITCHES.load(), {}, get_garden_day_string()
    for _, name in ipairs(EPH.donors_cfg()) do
        local stock = EPH.saved_stock(furrow_data, name)
        local n = EPH.stacks(stock)
        if n > 0 and EPH.donor_ok(inv_data, name, modules) then
            local sig = table.concat(stock, ',')
            local sup = state.eph_suppressed[name]
            if all or not (sup and sup.day == today and sup.sig == sig) then
                local e = {name = name, stock = stock, stacks = n, sig = sig}
                if name == current_name then table.insert(list, 1, e) else table.insert(list, e) end
            end
        end
    end
    return list
end

-- A findAll file as a table (nil = none).
function EPH.findall_file(name)
    local proper = tostring(name):lower():gsub('^%l', string.upper)
    local chunk = loadfile(FINDALL_DIR .. proper .. '.lua')
    if not chunk then return nil end
    local ok, t = pcall(chunk)
    return (ok and type(t) == 'table') and t or nil
end

-- Running totals: {name = {total = {8}, bags = {8}, moogle = {8}, box = {8},
-- no_bags = bool, no_moogle = bool}} for the given crafters.
function EPH.totals(names, furrow_data, inv_data, current_name)
    local out, boxes = {}, {}
    for i = 1, 8 do
        boxes[i] = {box_item_counts(inv_data, EPH.CRYSTAL_ID + i - 1), box_item_counts(inv_data, EPH.CLUSTER_ID + i - 1)}
    end
    for _, name in ipairs(names) do
        local live = (name == current_name)
        local t = (not live) and EPH.findall_file(name) or nil
        local moogle = EPH.saved_stock(furrow_data, name)
        local e = {total = {}, bags = {}, moogle = {}, box = {}, no_bags = (not live and not t), no_moogle = not moogle}
        for i = 1, 8 do
            local cid, kid = EPH.CRYSTAL_ID + i - 1, EPH.CLUSTER_ID + i - 1
            local c, k = 0, 0
            if live then
                c, k = bag_item_count(cid) or 0, bag_item_count(kid) or 0
            elseif t then
                for _, bag in ipairs(ITEM_BAGS) do
                    local b = t[bag]
                    if type(b) == 'table' then
                        c = c + (tonumber(b[tostring(cid)]) or 0)
                        k = k + (tonumber(b[tostring(kid)]) or 0)
                    end
                end
            end
            e.bags[i] = c + 12 * k
            e.moogle[i] = moogle and moogle[i] or 0
            e.box[i] = (boxes[i][1][name] or 0) + 12 * (boxes[i][2][name] or 0)
            e.total[i] = e.bags[i] + e.moogle[i] + e.box[i]
        end
        out[name] = e
    end
    return out
end

-- The crafter (of names) with the fewest of element i; ties = list order.
function EPH.lowest(names, totals, i)
    local best
    for _, name in ipairs(names) do
        if not best or totals[name].total[i] < totals[best].total[i] then best = name end
    end
    return best
end

-- ---- data/eph_crystals.lua (the running totals, kept between runs) ----
function EPH.load_file()
    local chunk = loadfile(EPH.FILE)
    local ok, t = false, nil
    if chunk then ok, t = pcall(chunk) end
    t = (ok and type(t) == 'table') and t or {}
    t.sent = type(t.sent) == 'table' and t.sent or {}
    t.log = type(t.log) == 'table' and t.log or {}
    return t
end

function EPH.save_file(totals, furrow_data, data)
    data = data or EPH.load_file()
    local out = {'-- MuleLogger //ml eph running totals (v' .. _addon.version .. ') - rewritten by //ml eph, //ml eph status and Tier 12.',
        '-- crafters: total = bags (findAll; crystals + 12 per cluster) + own Ephemeral Moogle stock + Delivery Box.',
        '-- sent = crystals //ml eph has mailed each crafter so far (kept between runs). Element order:',
        '-- ' .. table.concat(EPH.NAMES, ', ') .. '.',
        'return {', '    updated = ' .. lua_str(os.date('%Y-%m-%d %H:%M:%S')) .. ',', '    crafters = {'}
    local function nums(t)
        local p = {}
        for i = 1, 8 do p[i] = tostring(t and t[i] or 0) end
        return '{' .. table.concat(p, ', ') .. '}'
    end
    for _, name in ipairs(EPH.crafters_cfg()) do
        local e = totals and totals[name]
        if e then
            table.insert(out, '        [' .. lua_str(name) .. '] = {total = ' .. nums(e.total) .. ', bags = ' .. nums(e.bags)
                .. ', moogle = ' .. nums(e.moogle) .. ', box = ' .. nums(e.box)
                .. (e.no_bags and ', no_findall = true' or '') .. (e.no_moogle and ', moogle_unknown = true' or '') .. '},')
        end
    end
    table.insert(out, '    },')
    table.insert(out, '    donors = {')
    for _, name in ipairs(EPH.donors_cfg()) do
        local s = EPH.saved_stock(furrow_data, name)
        table.insert(out, '        [' .. lua_str(name) .. '] = ' .. (s and nums(s) or 'nil') .. ',')
    end
    table.insert(out, '    },')
    table.insert(out, '    sent = {')
    for _, name in ipairs(EPH.crafters_cfg()) do
        if type(data.sent[name]) == 'table' then
            table.insert(out, '        [' .. lua_str(name) .. '] = ' .. nums(data.sent[name]) .. ',')
        end
    end
    table.insert(out, '    },')
    table.insert(out, '    log = {')
    local first = math.max(#data.log - 199, 1)
    for i = first, #data.log do table.insert(out, '        ' .. lua_str(data.log[i]) .. ',') end
    table.insert(out, '    },')
    table.insert(out, '}')
    local f = io.open(EPH.FILE, 'w')
    if f then
        f:write(table.concat(out, '\n') .. '\n')
        f:close()
    else
        error_log('//ml eph: could not write ' .. EPH.FILE .. '.')
    end
end

-- //ml eph status: the running totals in chat (no logins), file rewritten.
function EPH.show_status()
    local furrow_data = read_gardenhelper_settings_xml(GH_DIR .. 'data/settings.xml') or {}
    local inv_data = INV.load()
    local p = windower.ffxi.get_player()
    local here = p and p.name and p.name:lower()
    local crafters = EPH.crafters_cfg()
    local totals = EPH.totals(crafters, furrow_data, inv_data, here)
    local data = EPH.load_file()
    log('//ml eph - crystals per crafter (bags + own moogle + Delivery Box; Fi Ic Wi Ea Li Wa Lt Dk):')
    local unknown = {}
    for _, name in ipairs(crafters) do
        local e = totals[name]
        local cells = {}
        for i = 1, 8 do cells[i] = string.format('%5d', e.total[i]) end
        local sent = data.sent[name]
        local st = 0
        if type(sent) == 'table' then for i = 1, 8 do st = st + (tonumber(sent[i]) or 0) end end
        log(string.format('  %-12s', display_name(name)) .. table.concat(cells, ' ') .. (st > 0 and ('   (sent so far: ' .. st .. ')') or ''))
        if e.no_bags then table.insert(unknown, display_name(name) .. ' (no findAll file)') end
        if e.no_moogle then table.insert(unknown, display_name(name) .. ' (moogle stock not read yet)') end
    end
    if #unknown > 0 then
        log('  Counted as 0: ' .. table.concat(unknown, ', ') .. ' - fills in on its next login with GardenHelper v2.29.0+ / findAll loaded.')
    end
    local donors, waiting = {}, {}
    for _, name in ipairs(EPH.donors_cfg()) do
        local s = EPH.saved_stock(furrow_data, name)
        local n = EPH.stacks(s)
        if not s then
            table.insert(waiting, (display_name(name)))
        elseif n > 0 then
            table.insert(donors, display_name(name) .. ' ' .. n .. ' stack(s) [' .. EPH.text(s, true) .. ']')
        end
    end
    log('  Donors with full stacks (' .. EPH.STACK .. '+ stored): ' .. (#donors > 0 and table.concat(donors, '; ') or 'none') .. '.')
    if #waiting > 0 then log('  Donor moogle stock not read yet: ' .. table.concat(waiting, ', ') .. '.') end
    EPH.save_file(totals, furrow_data, data)
end

-- Clusters/crystals left in the logged-in character's main inventory go
-- back into its own moogle (//gh crystals).
function EPH.trade_back(label)
    log(label .. ': trading the clusters that were not mailed back to the Ephemeral Moogle (//gh crystals)...')
    gh_request('gh crystals', '(crystal trading complete)', 120)
end

-- One donor visit. Returns 'done', 'none' (nothing to send after all),
-- 'left' (outbox full / send problem - the rest waits), 'failed' (the
-- withdrawal itself failed) or 'stopped'.
function EPH.visit(name, label)
    local timeout = tonumber(config.eph_timeout_seconds) or 300
    if not HUMUS.login(name, label, '//ml eph') then return 'stopped' end
    if not state.running then return 'stopped' end
    local res, line = gh_request('gh ephstock', 'EphStockResult:%s*(%u+)', 60)
    if not state.running then return 'stopped' end
    local stock = (res == 'OK') and EPH.parse((line or ''):match('OK%s+(%S+)')) or nil
    if not stock then
        local fd = read_gardenhelper_settings_xml(GH_DIR .. 'data/settings.xml') or {}
        stock = EPH.saved_stock(fd, name)
        error_log(label .. ': no fresh Ephemeral Moogle stock from GardenHelper (' .. tostring(res or 'no answer') .. ') - using the saved one (' .. EPH.text(stock, true) .. ').')
    end
    local n_stacks = EPH.stacks(stock)
    if n_stacks == 0 then
        log(label .. ': ' .. display_name(name) .. ' has no full stack (' .. EPH.STACK .. '+) of any element stored (' .. EPH.text(stock, true) .. ') - nothing to send.')
        return 'none'
    end
    local inv_data = INV.load()
    local recips, off = EPH.recipients(inv_data)
    if #recips == 0 then
        error_log(label .. ': no crafter can receive mail (eph_crafters; skip_characters / receive_mail off: ' .. table.concat(off, ', ') .. ').')
        return 'left'
    end
    local furrow_data = read_gardenhelper_settings_xml(GH_DIR .. 'data/settings.xml') or {}
    local totals = EPH.totals(recips, furrow_data, inv_data, name)
    local data = EPH.load_file()
    log(label .. ': ' .. display_name(name) .. ' has ' .. n_stacks .. ' full stack(s) stored (' .. EPH.text(stock, true) .. ').')
    HUMUS.relogged = false
    local per_trip = math.max(math.min(math.floor(tonumber(config.eph_stacks_per_trip) or 8), 8), 1)
    local outcome, sent_any = 'done', false
    for i = 1, 8 do
        if outcome ~= 'done' or not state.running then break end
        while state.running and outcome == 'done' and (stock[i] or 0) >= EPH.STACK do
            local k = math.min(math.floor(stock[i] / EPH.STACK), per_trip)
            local cname = EPH.NAMES[i] .. ' Cluster'
            local wres, wline = gh_request('gh ephwithdraw ' .. i .. ' ' .. k, 'EphWithdrawResult:%s*(%u+)', timeout)
            if not state.running then outcome = 'stopped' break end
            local got = tonumber((wline or ''):match('got=(%d+)')) or 0
            local stacks_got = math.floor(got / 12)
            if stacks_got == 0 then
                error_log(label .. ': //gh ephwithdraw ' .. EPH.NAMES[i] .. ' ' .. k .. ' ' .. (wres and ('answered ' .. wres) or ('got no EphWithdrawResult within ' .. timeout .. 's'))
                    .. ' - no ' .. cname .. ' came out (GardenHelper\'s error line above says why).')
                if got > 0 then EPH.trade_back(label) end
                -- Garden not loaded / GardenHelper busy = try again later;
                -- anything else = the withdrawal itself didn't work.
                outcome = (wres == 'NOTLOADED' or wres == 'BUSY') and 'left' or 'failed'
                break
            end
            stock[i] = math.max(stock[i] - stacks_got * EPH.STACK, 0)
            -- Each stack to whoever has the fewest of this element so far.
            local plan, order, view = {}, {}, {}
            for _, r in ipairs(recips) do view[r] = {total = {}} for j = 1, 8 do view[r].total[j] = totals[r].total[j] end end
            for _ = 1, stacks_got do
                local r = EPH.lowest(recips, view, i)
                if not plan[r] then plan[r] = 0 table.insert(order, r) end
                plan[r] = plan[r] + 12
                view[r].total[i] = view[r].total[i] + EPH.STACK
            end
            local tokens, pparts = {}, {}
            for _, r in ipairs(order) do
                table.insert(tokens, r .. ':' .. plan[r])
                table.insert(pparts, display_name(r) .. ' ' .. plan[r] .. ' (had ' .. totals[r].total[i] .. ')')
            end
            log(label .. ': ' .. stacks_got * 12 .. ' ' .. cname .. ' out - mailing: ' .. table.concat(pparts, ', ') .. '.')
            local mres, mline = HUMUS.fill(name, label, '//ml eph', tostring(EPH.CLUSTER_ID + i - 1), tokens, timeout)
            if not state.running then outcome = 'stopped' break end
            local sent_n = 0
            for n, c in ((mline or ''):match('sent=(%S+)') or ''):gmatch('(%a+):(%d+)') do
                n, c = n:lower(), tonumber(c)
                if totals[n] and c > 0 then
                    totals[n].total[i] = totals[n].total[i] + c * 12
                    totals[n].box[i] = totals[n].box[i] + c * 12
                    data.sent[n] = type(data.sent[n]) == 'table' and data.sent[n] or {0, 0, 0, 0, 0, 0, 0, 0}
                    data.sent[n][i] = (tonumber(data.sent[n][i]) or 0) + c * 12
                    table.insert(data.log, os.date('%Y-%m-%d %H:%M:%S') .. ' ' .. display_name(name) .. ' -> ' .. display_name(n) .. ' ' .. c .. ' ' .. cname
                        .. ' (' .. c * 12 .. ' crystals; ' .. display_name(n) .. ' now ' .. totals[n].total[i] .. ' ' .. EPH.NAMES[i] .. ')')
                    sent_n = sent_n + c
                    sent_any = true
                end
            end
            EPH.save_file(totals, read_gardenhelper_settings_xml(GH_DIR .. 'data/settings.xml') or furrow_data, data)
            if mres ~= 'DONE' then
                error_log(label .. ': the ' .. cname .. ' send ' .. (mres and ('answered ' .. mres) or 'got no MailItemResult')
                    .. ' (' .. sent_n .. ' of ' .. stacks_got * 12 .. ' sent' .. (mres == 'FULL' and ' - outbox full until the crafters take their mail' or '') .. ').')
                if sent_n < stacks_got * 12 then EPH.trade_back(label) end
                outcome = 'left'
            end
        end
    end
    if sent_any then HUMUS.findall_refresh() end
    gh_request('gh ephstock', 'EphStockResult:%s*(%u+)', 30)
    local fd = read_gardenhelper_settings_xml(GH_DIR .. 'data/settings.xml') or furrow_data
    EPH.save_file(EPH.totals(EPH.crafters_cfg(), fd, INV.load(), name), fd, data)
    if outcome == 'done' then
        log(label .. ': ' .. display_name(name) .. ' done - every full stack sent. Crafters now: ' .. EPH.summary(totals, recips) .. '.')
    end
    return outcome
end

-- "Woodvf F1234 I56 ..." compact (non-zero only).
function EPH.summary(totals, names)
    local short = {'Fi', 'Ic', 'Wi', 'Ea', 'Li', 'Wa', 'Lt', 'Dk'}
    local parts = {}
    for _, name in ipairs(names) do
        local p = {}
        for i = 1, 8 do if totals[name].total[i] > 0 then table.insert(p, short[i] .. totals[name].total[i]) end end
        table.insert(parts, display_name(name) .. ' ' .. (#p > 0 and table.concat(p, ' ') or '0'))
    end
    return table.concat(parts, '; ')
end

-- After a visit: anything but done/none = that donor isn't picked again
-- until its stock changes or the reset; a failed withdrawal = Tier 12 off
-- for the day (//ml eph by hand still works).
function EPH.after_visit(name, outcome)
    local today = get_garden_day_string()
    if outcome == 'left' or outcome == 'failed' or outcome == 'none' then
        local fd = read_gardenhelper_settings_xml(GH_DIR .. 'data/settings.xml') or {}
        local s = EPH.saved_stock(fd, name)
        state.eph_suppressed[name] = {day = today, sig = s and table.concat(s, ',') or ''}
    else
        state.eph_suppressed[name] = nil
    end
    if outcome == 'failed' then state.eph_suppressed_day = today end
end

-- //ml smart Tier 12: the donor to visit (logged-in one first) and how
-- many donors have full stacks - or nil.
function EPH.smart_pick(furrow_data, inv_data, current_name)
    if not config.smart_eph then return nil end
    if state.eph_suppressed_day == get_garden_day_string() then return nil end
    if not inv_data or inv_data.dry_run then return nil end
    if #EPH.recipients(inv_data) == 0 then return nil end
    local list = EPH.donor_list(furrow_data, inv_data, current_name)
    if not list[1] then return nil end
    return list[1], #list
end

-- //ml eph: every donor with a full stack, the logged-in one first. Stays
-- on the last one.
function EPH.run()
    local furrow_data = read_gardenhelper_settings_xml(GH_DIR .. 'data/settings.xml') or {}
    local inv_data = INV.load()
    local p = windower.ffxi.get_player()
    local here = p and p.name and p.name:lower()
    local listed = false
    for _, n in ipairs(config.character_order) do if n == here then listed = true end end
    if not listed then
        error_log('//ml eph only works while logged into a character in character_order (it navigates character select from there).')
    elseif not inv_data or inv_data.dry_run then
        error_log('//ml eph: ' .. (inv_data and 'mail_dry_run is on in GardenHelper\'s ItemTable.lua - nothing would be sent.' or 'could not read GardenHelper\'s ItemTable.lua / Mail.lua.'))
    else
        local list = EPH.donor_list(furrow_data, inv_data, here, true)
        if #list == 0 then
            log('//ml eph: no donor (' .. table.concat(EPH.donors_cfg(), ', ') .. ') has ' .. EPH.STACK .. '+ of any element saved at its Ephemeral Moogle (saved stock - a donor not logged in since GardenHelper v2.29.0 shows as unknown in //ml eph status).')
        else
            state.total_mules = #list
            local parts = {}
            for _, e in ipairs(list) do table.insert(parts, display_name(e.name) .. ' ' .. e.stacks) end
            log('//ml eph: ' .. #list .. ' donor(s) with full stacks: ' .. table.concat(parts, ', ') .. '.')
            for idx, e in ipairs(list) do
                if not state.running or state.finish_requested then break end
                state.current_mule = idx
                local outcome = EPH.visit(e.name, '//ml eph ' .. idx .. '/' .. #list)
                EPH.after_visit(e.name, outcome)
                if outcome == 'stopped' then break end
                if outcome == 'failed' then
                    error_log('//ml eph: stopping - the withdrawal did not work on ' .. display_name(e.name) .. '. If no clusters ever come out, //gh ephcapture on, take some crystals out by hand, //gh ephcapture off and check GardenHelper\'s data/ephemeral_packets.log.')
                    break
                end
            end
            log('//ml eph finished. The crafters receive their clusters on their next mail visit (//ml smart Tier 6 or //ml rec). //ml eph status for the totals.')
        end
    end
    state.running = false
    state.finish_requested = false
end

-- //ml smart's scheduler (read-only, from saved data): who to visit
-- next, why and when. current_name = who's logged in now. Tiers, first
-- match wins, list order within a tier:
--   0 - the logged-in character has something of its own due
--   1 - furrows ready (READY, or a harvest time already passed);
--       lowest furrow rank first, unknown rank last
--  11 - (v2.40.0) seed error (E NO SEED) but the seed is back - in its
--       bags (findAll) or Delivery Box: clear the error, pass, plant
--       (smart_seed). The logged-in character first.
--   3 - a daily garden module (or books / node fertilizer) not done today
--   5 - no-garden character not logged in since the reset (a real relog,
--       timed for its Unity chat limit)
--   6 - tracked mail waiting (most stacks first)
--   7 - //ml cash: anyone under cash_threshold - the whole round, everyone
--       topped up to cash_threshold by cash_from, lowest gil first
--       (smart_cash; no once-a-day limit since v2.30.0)
--   8 - //ml arbor: arbor_item out of balance (highest - lowest over
--       arbor_spread) between the characters planting it - the whole
--       run (smart_arbor)
--   9 - items waiting to be SENT: someone holds ItemTable send items
--       (findAll) - log in, //gh inv send auto only (smart_send). The
--       logged-in character first, then most items.
--  10 - //ml rich humus even (v2.29.0): humus_item short of an equal
--       share somewhere (highest - lowest over smart_humus_spread) - the
--       whole run (smart_humus)
--  13 - (v2.52.0, the very last) an assistant under extend_min_days on
--       any character: the whole //ml extend round, by packet (smart_extend)
--  12 - (v2.41.0) a donor (eph_donors) with 144+ of any
--       element at its Ephemeral Moogle: log in, full cluster stacks out,
--       mailed to the crafter with the fewest of that element (smart_eph)
--   4 - nothing due: wait for the soonest furrow ETA, Tier 5 visit or
--       the next reset
-- (Tier 2 - login credit alone - was removed.) nil if character_order is empty.
local function pick_next_smart_target(current_name)
    local my_path = windower.addon_path .. 'data/settings.xml'
    local mine = read_flat_settings_xml(my_path) or {}

    local furrow_data = read_gardenhelper_settings_xml(GH_DIR .. 'data/settings.xml')

    local today = get_garden_day_string()
    local now = os.time()
    local inv_data = INV.load()

    -- How many characters are due right now (for the "[N] queued" line).
    local queue_count = 0
    for _, name in ipairs(config.character_order) do
        if character_furrow_ready(furrow_data, name, now)
            or character_needs_catchup(furrow_data, name)
            or non_garden_visit_due(mine, furrow_data, name, today)
            or character_mail_due(inv_data, name) then
            queue_count = queue_count + 1
        end
    end

    -- v2.40.1: Tier 11 characters (seed back) count as queued too.
    for _, e in ipairs(INV.seed_back_list(furrow_data, inv_data, current_name)) do
        if not (character_furrow_ready(furrow_data, e.name, now) or character_needs_catchup(furrow_data, e.name)
                or non_garden_visit_due(mine, furrow_data, e.name, today) or character_mail_due(inv_data, e.name)) then
            queue_count = queue_count + 1
        end
    end

    if current_name then
        if character_furrow_ready(furrow_data, current_name, now) then
            return {name = current_name, tier = 0, epoch = now, action = 'harvest furrows', queue_count = queue_count}
        end
        if character_needs_catchup(furrow_data, current_name) then
            return {name = current_name, tier = 0, epoch = now, action = 'catch up on daily garden modules', queue_count = queue_count}
        end
    end

    -- Tier 1: lowest furrow rank first (unknown rank last), then
    -- character_order, so e.g. rank 3 mules are harvested before rank 5.
    local tier1_pick, tier1_rank = nil, nil
    for _, name in ipairs(config.character_order) do
        if character_furrow_ready(furrow_data, name, now) then
            local r = character_furrow_rank(furrow_data, name)
            if r == 0 then r = math.huge end
            if not tier1_pick or r < tier1_rank then
                tier1_pick, tier1_rank = name, r
            end
        end
    end
    if tier1_pick then
        local rank_note = tier1_rank ~= math.huge and (' (rank ' .. tier1_rank .. ')') or ''
        return {name = tier1_pick, tier = 1, epoch = now, action = 'harvest furrows' .. rank_note, queue_count = queue_count}
    end

    -- Tier 11 (v2.40.0): seed error, but the seed has turned up since -
    -- plant again. Right after Tier 1: furrows are standing empty.
    local seed_list = INV.seed_back_list(furrow_data, inv_data, current_name)
    if seed_list[1] then
        local p = seed_list[1]
        return {name = p.name, tier = 11, epoch = now, seed = p, queue_count = #seed_list,
            action = 'plant furrows again - ' .. p.r.en .. ' is back (' .. INV.seed_where(p) .. ')'}
    end


    for _, name in ipairs(config.character_order) do
        if character_needs_catchup(furrow_data, name) then
            return {name = name, tier = 3, epoch = now, action = 'catch up on daily garden modules', queue_count = queue_count}
        end
    end

    local tier5 = nil
    for _, name in ipairs(config.character_order) do
        if non_garden_visit_due(mine, furrow_data, name, today) then
            tier5 = {name = name, tier = 5, epoch = unity_chat_ready_epoch(now, mine[name], name), relog = true, action = 'get today\'s login credit, RoE and Unity chat (no garden)', queue_count = queue_count}
            break
        end
    end
    if tier5 and tier5.epoch <= now then
        return tier5
    end

    local mail_pick, mail_pick_n = nil, 0
    for _, name in ipairs(config.character_order) do
        if character_mail_due(inv_data, name) then
            local n = receivable_mail_count(inv_data, name)
            if n > mail_pick_n then
                mail_pick, mail_pick_n = name, n
            end
        end
    end
    if mail_pick then
        return {name = mail_pick, tier = 6, epoch = now, action = 'receive the ' .. mail_pick_n .. ' stack(s) waiting in its Delivery Box', queue_count = queue_count}
    end

    -- Tier 7: last of the work that is due now.
    local cash_pick, cash_n = CASH.smart_pick()
    if cash_pick then
        return {name = cash_pick.name, tier = 7, epoch = now, cash = cash_pick, queue_count = cash_n,
            action = 'top up ' .. cash_n .. ' character(s) to ' .. format_gil(config.cash_threshold) .. ' gil from ' .. display_name(CASH.from()) .. ', starting with ' .. display_name(cash_pick.name) .. ' (has ' .. format_gil(cash_pick.gil) .. ')'}
    end

    -- Tier 8: //ml arbor - the very last of the work that is due now.
    local arbor_pick = ARBOR.smart_pick()
    if arbor_pick then
        return {name = arbor_pick.here or current_name, tier = 8, epoch = now, queue_count = arbor_pick.changed,
            action = 'even out ' .. arbor_pick.r.en .. ' (now ' .. arbor_pick.lowest .. ' to ' .. arbor_pick.highest .. ', arbor_spread ' .. arbor_pick.spread .. ')'}
    end

    -- Tier 9 (v2.28.0): mail waiting to be sent - the very last.
    local send_pick, send_n = SEND.smart_pick(current_name)
    if send_pick then
        return {name = send_pick.name, tier = 9, epoch = now, send = send_pick, queue_count = send_n,
            action = 'send ' .. SEND.describe(send_pick.list, 3)}
    end

    -- Tier 10 (v2.29.0): Rich Humus shared equally - the very last.
    local humus_pick = ARBOR.smart_pick(ARBOR.humus_spec())
    if humus_pick then
        return {name = humus_pick.here or current_name, tier = 10, epoch = now, queue_count = humus_pick.changed,
            action = 'share ' .. humus_pick.r.en .. ' equally (now ' .. humus_pick.lowest .. ' to ' .. humus_pick.highest .. ', smart_humus_spread ' .. humus_pick.spread .. ')'}
    end

    -- Tier 12 (v2.41.0): Ephemeral Moogle crystals from a donor to the
    -- crafters - the very last.
    local eph_pick, eph_n = EPH.smart_pick(furrow_data, inv_data, current_name)
    if eph_pick then
        return {name = eph_pick.name, tier = 12, epoch = now, queue_count = eph_n,
            action = 'send ' .. eph_pick.stacks .. ' full stack(s) of clusters from its Ephemeral Moogle (' .. EPH.text(eph_pick.stock, true) .. ') to the crafters'}
    end

    -- Tier 13 (v2.52.0): assistant contracts, by packet - the very last.
    local extend_n = EXTEND.smart_count(furrow_data)
    if extend_n > 0 then
        return {name = current_name, tier = 13, epoch = now, queue_count = extend_n,
            action = 'extend assistant contracts (' .. extend_n .. ' character(s) with one under ' .. config.extend_min_days .. ' days, //ml status A x)'}
    end

    local best_future = nil
    for _, name in ipairs(config.character_order) do
        local fh = furrow_data and furrow_data[name]

        if fh then
            local furrow_epoch = tonumber(fh.furrow_next_ready_epoch)
            if furrow_epoch and furrow_epoch > now and (not best_future or furrow_epoch < best_future.epoch) then
                best_future = {name = name, epoch = furrow_epoch}
            end
        end
    end

    local reset_epoch = next_jst_reset_epoch()

    if tier5 and tier5.epoch <= reset_epoch and (not best_future or tier5.epoch < best_future.epoch) then
        return tier5
    end

    if best_future and best_future.epoch <= reset_epoch then
        return {name = best_future.name, tier = 4, epoch = best_future.epoch, action = 'harvest furrows', queue_count = queue_count}
    end

    if #config.character_order == 0 then
        return nil
    end

    return {name = config.character_order[1], tier = 4, epoch = reset_epoch, action = 'start tomorrow\'s rotation (daily garden activities)', queue_count = queue_count}
end

-- After a Tier 6 (mail) visit: receive the mail (//gh inv rec auto) if
-- the after-pass inventory run is off; if tracked mail is still waiting
-- (inventory full, box error), stop picking this character for mail
-- until the count changes or the next reset.
local function finish_mail_visit(name)
    if not config.inventory_after_pass and state.running then
        trigger_inventory_and_wait('rec')
    end
    local left = receivable_mail_count(INV.load(), name)
    if left > 0 then
        error_log('Tier 6: ' .. display_name(name) .. ' still has ' .. left .. ' tracked stack(s) after this visit - not logging in for its mail again until more is sent to it or the next reset. //ml status (M, I columns) and //gh rec force on it.')
        state.mail_suppressed[name] = {day = get_garden_day_string(), count = left}
    else
        state.mail_suppressed[name] = nil
    end
end

-- v2.64.0 (Mark, 12/30): getting home and back to the main character.
HOME = {}

-- Before //ml smart: the logged-in character travels to the Mog Garden
-- (GardenHelper //gh enter home: AutoAttack stopped, aa nav). Lean mode
-- waits until it is there - it would unload AutoAttack. Not getting there
-- stops the run, except in a town / Mog House (fine to log out there).
function HOME.go(label)
    local info = windower.ffxi.get_info()
    if not info or info.zone == MOG_GARDEN_ZONE_ID then return true end
    LEAN.hold = true
    if LEAN.active and LEAN.active.addons then
        for i = #LEAN.active.addons, 1, -1 do
            if LEAN.active.addons[i]:lower() == 'autoattack' then
                table.remove(LEAN.active.addons, i)
                LEAN.save()
                windower.send_command('lua load autoattack')
                coroutine.sleep(8)
            end
        end
    end
    log(label .. ': not in the Mog Garden - going there first...')
    local ok = gh_request('gh enter home', 'EnterGardenResult:%s*(%u+)', config.go_home_timeout_seconds) == 'OK'
    LEAN.hold = nil
    if ok then
        state.last_arrival_epoch = state.last_arrival_epoch or os.time()
        return true
    end
    if not state.running then return false end   -- //ml stop
    info = windower.ffxi.get_info()
    if info and (info.mog_house or KNOWN_ZONE_IDS[info.zone]) then
        error_log(label .. ': could not get to the Mog Garden - carrying on from here.')
        return true
    end
    error_log(label .. ': could not get to the Mog Garden - not starting. Go there by hand, then try again.')
    state.running = false
    return false
end

-- After a run: log into return_character. false = could not (or stopped).
function HOME.back(label)
    local name = tostring(config.return_character or ''):lower()
    if name == '' or not state.running then return state.running end
    local p = windower.ffxi.get_player()
    if p and p.name and p.name:lower() == name then return true end
    log(label .. ': back to ' .. display_name(name) .. '...')
    if not login_to_character(name, label) then return false end
    record_login()
    return true
end

-- v2.66.0 (Mark): runs one of the sweeps (//ml rec, extend, cash, ...), then
-- logs back into return_character. Not after //ml stop, and not after a
-- login / logout that failed (the screen is unknown - no keys into the game).
do
    local login = login_to_character
    login_to_character = function(...)
        local ok = login(...)
        if not ok then state.login_failed = true end
        return ok
    end
end
function HOME.run(label, sweep)
    state.stop_requested, state.login_failed = nil, nil
    sweep()
    if state.running or state.stop_requested or state.login_failed or not is_logged_in() then return end
    state.running, state.finish_requested = true, false
    HOME.back(label)
    state.running = false
end

-- //ml smart: visit whoever pick_next_smart_target says, or stay logged
-- in and wait (announcing every smart_status_interval_seconds) - it only
-- logs out/in when there's real work.
local function smart_loop()
    while state.running and not state.finish_requested do
        local current_player = windower.ffxi.get_player()
        local current_name = current_player and current_player.name and current_player.name:lower() or nil

        local target = pick_next_smart_target(current_name)
        if not target then
            error_log('//ml smart: config.character_order is empty - nothing to do.')
            state.running = false
            break
        end

        local now = os.time()

        if target.tier == 7 and target.epoch <= now then
            -- Tier 7 (cash, v2.30.0): the whole //ml cash round - everyone
            -- under cash_threshold topped up to it, one at a time through
            -- Shadowhammer. No garden pass on any of them (nothing else was due).
            local list = CASH.candidates(CASH.from(), {})
            log('Tier 7: ' .. target.action .. '. Lowest first: ' .. CASH.describe(list) .. '.')
            coroutine.sleep(config.smart_announce_wait_seconds)
            if not state.running or state.finish_requested then break end
            local sent, failed, info, outcome = CASH.top_up_all('Tier 7', #list)
            if outcome == 'failed' or outcome == 'reserve' then
                error_log('Tier 7 cash: ' .. tostring(info) .. ' - //ml smart stops sending gil until the next reset (//ml cash to try again by hand).')
                state.cash_suppressed_day = get_garden_day_string()
            end
            log('Tier 7 ' .. (outcome == 'done' and 'done' or 'stopped') .. ' - sent to: ' .. (#sent > 0 and table.concat(sent, ', ') or 'none')
                .. (#failed > 0 and ('; FAILED: ' .. table.concat(failed, ', ')) or '') .. '.')
            if not state.running then break end
            coroutine.sleep(config.post_pass_buffer_seconds)

        elseif target.tier == 8 and target.epoch <= now then
            -- Tier 8 (arbor): the whole //ml arbor run - givers send, takers
            -- receive. No garden pass on any of them (nothing else was due).
            log('Tier 8: ' .. target.action .. ' - ' .. (target.queue_count or 0) .. ' character(s) to change.')
            coroutine.sleep(config.smart_announce_wait_seconds)
            if not state.running or state.finish_requested then break end
            local outcome = ARBOR.run(true)
            state.arbor_check = nil
            if outcome == 'failed' then
                error_log('Tier 8 arbor did not finish - //ml smart stops evening out ' .. tostring(config.arbor_item) .. ' until the next reset (//ml arbor to try again by hand).')
                state.arbor_suppressed_day = get_garden_day_string()
            end
            if not state.running then break end
            coroutine.sleep(config.post_pass_buffer_seconds)

        elseif target.tier == 11 and target.epoch <= now then
            -- Tier 11 (v2.40.0): seed error, seed back - clear it, pass, plant.
            if current_name == target.name then
                log('Tier 11: staying on ' .. display_name(target.name) .. ' to ' .. target.action .. '.')
            else
                log('Tier 11: logging out, then into ' .. display_name(target.name) .. ' to ' .. target.action .. '. [' .. (target.queue_count or 1) .. '] character(s) with their seed back.')
            end
            coroutine.sleep(config.smart_announce_wait_seconds)
            if not state.running or state.finish_requested then break end
            INV.seed_visit(target.seed)
            if not state.running then break end
            coroutine.sleep(config.post_pass_buffer_seconds)

        elseif target.tier == 9 and target.epoch <= now then
            -- Tier 9 (send): log in if needed, //gh inv send auto, //findall.
            -- No garden pass (nothing else was due).
            if current_name == target.name then
                log('Tier 9: staying on ' .. display_name(target.name) .. ' to ' .. target.action .. '.')
            else
                log('Tier 9: logging out, then into ' .. display_name(target.name) .. ' to ' .. target.action .. '. [' .. (target.queue_count or 1) .. '] character(s) with mail to send.')
            end
            coroutine.sleep(config.smart_announce_wait_seconds)
            if not state.running or state.finish_requested then break end
            SEND.visit(target.send)
            if not state.running then break end
            coroutine.sleep(config.post_pass_buffer_seconds)

        elseif target.tier == 10 and target.epoch <= now then
            -- Tier 10 (v2.29.0): the whole //ml rich humus even run - givers
            -- send, takers receive. No garden pass on any of them.
            log('Tier 10: ' .. target.action .. ' - ' .. (target.queue_count or 0) .. ' character(s) to change.')
            coroutine.sleep(config.smart_announce_wait_seconds)
            if not state.running or state.finish_requested then break end
            local outcome = ARBOR.run(true, ARBOR.humus_spec())
            state.humus_check = nil
            if outcome == 'failed' then
                error_log('Tier 10 did not finish - //ml smart stops sharing out ' .. tostring(config.humus_item) .. ' until the next reset (//ml rich humus even to try again by hand).')
                state.humus_suppressed_day = get_garden_day_string()
            end
            if not state.running then break end
            coroutine.sleep(config.post_pass_buffer_seconds)

        elseif target.tier == 13 and target.epoch <= now then
            -- Tier 13 (v2.52.0): the whole //ml extend round, by packet.
            log('Tier 13: ' .. target.action .. ' - lining every assistant up to the longest contract, by packet.')
            coroutine.sleep(config.smart_announce_wait_seconds)
            if not state.running or state.finish_requested then break end
            local outcome = EXTEND.sweep(config.extend_min_days, true)
            if outcome ~= 'done' then
                state.extend_suppressed_day = get_garden_day_string()
                if outcome == 'failed' then
                    error_log('Tier 13: not every contract was extended - //ml smart leaves contracts alone until the next reset (//ml extend to try again; //gh status on the character for the reason, e.g. gil).')
                end
            end
            if not state.running then break end
            coroutine.sleep(config.post_pass_buffer_seconds)

        elseif target.tier == 12 and target.epoch <= now then
            -- Tier 12 (v2.41.0): Ephemeral Moogle crystals, donor -> crafters.
            if current_name == target.name then
                log('Tier 12: staying on ' .. display_name(target.name) .. ' to ' .. target.action .. '.')
            else
                log('Tier 12: logging out, then into ' .. display_name(target.name) .. ' to ' .. target.action .. '. [' .. (target.queue_count or 1) .. '] donor(s) with full stacks.')
            end
            coroutine.sleep(config.smart_announce_wait_seconds)
            if not state.running or state.finish_requested then break end
            local outcome = EPH.visit(target.name, 'Tier 12')
            EPH.after_visit(target.name, outcome)
            if outcome == 'failed' then
                error_log('Tier 12: the Ephemeral Moogle withdrawal failed on ' .. display_name(target.name) .. ' - //ml smart stops sending crystals until the next reset (//ml eph to try again by hand).')
            elseif outcome == 'left' or outcome == 'none' then
                log('Tier 12: ' .. display_name(target.name) .. ' is not picked again until its moogle stock changes or the next reset.')
            end
            if not state.running then break end
            coroutine.sleep(config.post_pass_buffer_seconds)

        elseif target.epoch <= now then
            -- Tier 5 always relogs (login credit needs a real login).
            local already_here = current_name and current_name == target.name and not target.relog

            if already_here then
                log('Staying logged in as ' .. display_name(target.name) .. ' to ' .. target.action .. '.')
                -- Tier 6 (mail) doesn't force //gh full - duecheck decides.
                run_pass_for_current_character(nil, nil, true, target.tier ~= 6)

                if state.running then
                    local skipped_here = mule_status.last_startonce_result == 'skipped_mog_house'
                        or mule_status.last_startonce_result == 'skipped_unusual_zone'
                        or mule_status.last_startonce_result == 'skipped_not_loaded'
                    if skipped_here and state.tier0_stall_name == target.name then
                        state.tier0_stall_count = state.tier0_stall_count + 1
                    elseif skipped_here then
                        state.tier0_stall_name = target.name
                        state.tier0_stall_count = 1
                    else
                        state.tier0_stall_name = nil
                        state.tier0_stall_count = 0
                    end

                    if state.tier0_stall_count >= config.max_consecutive_repeat_logins then
                        error_log('Tier 0 kept re-selecting ' .. display_name(target.name) .. ' ' .. state.tier0_stall_count .. ' times in a row, but its pass keeps being skipped (' .. tostring(mule_status.last_startonce_result) .. ' - not actually in the Mog Garden right now). Stopping automatically instead of spinning on this character forever. Check it by hand (it may need to re-enter the Mog Garden), then //ml startfromhere to resume from here.')
                        state.running = false
                    end

                    -- Catch-up guard: the pass ran but the same character is still due.
                    if state.running and not skipped_here and target.action == 'catch up on daily garden modules' then
                        if state.catchup_repeat_name == target.name then
                            state.catchup_repeat_count = state.catchup_repeat_count + 1
                        else
                            state.catchup_repeat_name = target.name
                            state.catchup_repeat_count = 1
                        end
                        if state.catchup_repeat_count >= config.max_consecutive_repeat_logins then
                            error_log('Catch-up on ' .. display_name(target.name) .. ' ran ' .. state.catchup_repeat_count .. ' passes in a row but it still shows a daily module as due - skipping its catch-up until the next reset. Check //ml status / //gh status on it.')
                            state.catchup_suppressed[target.name] = get_garden_day_string()
                            state.catchup_repeat_name = nil
                            state.catchup_repeat_count = 0
                        end
                    else
                        state.catchup_repeat_name = nil
                        state.catchup_repeat_count = 0
                    end
                end
            else
                log('Logging out, then into ' .. display_name(target.name) .. ' to ' .. target.action .. '. [' .. (target.queue_count or 1) .. '] characters queued up for processing.')
                state.catchup_repeat_name = nil
                state.catchup_repeat_count = 0

                coroutine.sleep(config.smart_announce_wait_seconds)
                if not state.running or state.finish_requested then break end

                if not navigate_and_login(target.name) then
                    if state.running then
                        error_log('//ml smart: navigation failed - stopping.')
                        state.running = false
                    end
                    break
                end
                if not state.running then break end

                log('Logging in - waiting ' .. config.zone_check_wait_seconds .. 's before checking the zone...')
                coroutine.sleep(config.zone_check_wait_seconds)
                if not state.running then break end

                -- Cursor miss: only do a pass on the wrong character if
                -- smart would pick it right now anyway; otherwise straight
                -- back out (the loop re-picks, with a longer post-logout wait).
                local landed_player = windower.ffxi.get_player()
                local landed = landed_player and landed_player.name and landed_player.name:lower() or nil
                if landed and not check_cursor_landing(target.name, landed, '//ml smart') then
                    if not state.running then break end
                    local here = pick_next_smart_target(landed)
                    if here and here.name == landed and here.tier < 7 and here.epoch <= os.time() then
                        log('Cursor miss: ' .. display_name(landed) .. ' is due too (' .. here.action .. ') - doing it here first.')
                        target = here
                        run_pass_for_current_character(nil, nil, false, target.tier ~= 6)
                    else
                        log('Cursor miss: nothing due on ' .. display_name(landed) .. ' - logging straight back out for ' .. display_name(target.name) .. '.')
                        target = nil
                    end
                else
                    run_pass_for_current_character(nil, nil, false, target.tier ~= 6)
                end
            end

            if state.running and target and target.tier == 6 then
                finish_mail_visit(target.name)
            end

            if not state.running then break end
            coroutine.sleep(config.post_pass_buffer_seconds)

        else
            -- v2.64.0: nothing due for a while = wait on return_character
            local main = tostring(config.return_character or ''):lower()
            if main ~= '' and current_name ~= main and target.epoch - now >= (tonumber(config.smart_return_min_minutes) or 10) * 60 then
                log('Nothing due until ' .. os.date('%H:%M', target.epoch) .. '.')
                if not HOME.back('//ml smart') then break end
                now = os.time()
            end
            local wait_seconds = target.epoch - now
            local function announce(remaining)
                log('Waiting ' .. math.ceil(remaining / 60) .. ' min till ' ..
                    os.date('%Y-%m-%d %H:%M:%S', target.epoch) .. ' to login to ' ..
                    display_name(target.name) .. ' to ' .. target.action .. '.')
            end
            announce(wait_seconds)

            local elapsed = 0
            while state.running and not state.finish_requested and elapsed < wait_seconds do
                local step = math.min(config.smart_status_interval_seconds, wait_seconds - elapsed)
                coroutine.sleep(step)
                elapsed = elapsed + step
                if state.running and not state.finish_requested and elapsed < wait_seconds then
                    announce(wait_seconds - elapsed)
                end
            end
        end
    end

    if state.finish_requested then
        if state.running then HOME.back('//ml smart') end
        state.running = false
        state.finish_requested = false
        log('//ml smart: stopped per //ml finish.')
    elseif not state.running then
        log('//ml smart: stopped.')
    end
end

-- //ml rec [force]: mail sweep. Starting with the logged-in character,
-- goes down character_order (wrapping) and on each one runs only
-- //gh inv rec auto - no garden pass, RoE, Unity chat or other inventory
-- steps. Plain: only characters with tracked mail are logged into.
-- force: every character, //gh rec force (opens the Delivery Box and
-- takes everything, tracked or not). Characters in skip_characters or
-- with receive_mail = false are skipped. Stays on the last one.
-- limit (//ml rec [force] N): only the logged-in character and the next
-- N-1 in the list (skipped ones still count as one of the N).
local function mail_sweep(force, limit)
    local player = windower.ffxi.get_player()
    local start_name = player and player.name and player.name:lower()
    if not start_name then
        error_log('//ml rec only works while logged into a character (it moves down the character list from there). Log into any character first.')
        state.running = false
        return
    end
    local order, start_i = config.character_order, nil
    for i, name in ipairs(order) do
        if name == start_name then start_i = i end
    end
    if not start_i then
        error_log('//ml rec: ' .. display_name(start_name) .. ' is not in config.character_order - log into a listed character first.')
        state.running = false
        return
    end

    local received, failed, skipped = {}, {}, {}
    local count = (limit and limit > 0 and limit < #order) and limit or #order
    state.total_mules = count
    for step = 0, count - 1 do
        if not state.running or state.finish_requested then break end
        local name = order[(start_i - 1 + step) % #order + 1]
        state.current_mule = step + 1
        local data = INV.load()
        local why_skip
        if data and inv_skipped(data, name) then
            why_skip = 'in skip_characters'
        elseif not CHAR_SWITCHES.is_on(name, 'receive_mail') then
            why_skip = 'receive_mail switched off in characters.lua'
        elseif not force and receivable_mail_count(data, name) == 0 then
            why_skip = 'no mail tracked'
        end
        if why_skip then
            log('Mail sweep ' .. (step + 1) .. '/' .. count .. ': ' .. display_name(name) .. ' - ' .. why_skip .. ', skipped.')
            table.insert(skipped, (display_name(name)))
        else
            local current = windower.ffxi.get_player()
            local here = current and current.name and current.name:lower() == name
            if not here then
                log('Mail sweep ' .. (step + 1) .. '/' .. count .. ': logging into ' .. display_name(name) .. '...')
                if not login_to_character(name, '//ml rec') then break end
            else
                log('Mail sweep ' .. (step + 1) .. '/' .. count .. ': already on ' .. display_name(name) .. '.')
            end
            if trigger_inventory_and_wait(force and 'rec force' or 'rec') then
                table.insert(received, (display_name(name)))
            else
                table.insert(failed, (display_name(name)))
            end
            if not state.running then break end
            coroutine.sleep(config.post_pass_buffer_seconds)
        end
    end

    local stopped = not state.running
    state.running = false
    state.finish_requested = false
    log('Mail sweep ' .. (stopped and 'stopped' or 'done') .. ' - checked: ' .. (#received > 0 and table.concat(received, ', ') or 'none')
        .. (#failed > 0 and ('; FAILED: ' .. table.concat(failed, ', ')) or '')
        .. (#skipped > 0 and ('; skipped: ' .. #skipped) or '') .. '.')
end

-- //ml extend [days]: from the logged-in character down character_order
-- (wrapping). v2.32.0 (Mark): first finds the LONGEST contract on any
-- character (the target; under extend_min_days = it gets 9 more weeks and
-- that is the target), then logs into every character with an assistant
-- more than 7 days short of it (or never read) and runs ONLY
-- //gh emp extend <days> target <target> auto there: GardenHelper
-- extends each assistant by the weeks that line it up (v2.52.0: by
-- packet, GardenHelper v2.51.0 - no typing; the menus + typing only if
-- the moogle doesn't answer), so they all expire within 7 days of each
-- other. No garden pass, inventory, RoE or anything else. Stays on the
-- last one. smart (Tier 13) = nohand, leaves state.running alone and
-- returns 'done' / 'failed' / 'none'.
function EXTEND.sweep(min_days, smart)
    local player = windower.ffxi.get_player()
    local start_name = player and player.name and player.name:lower()
    if not start_name then
        error_log('//ml extend only works while logged into a character (it moves down the character list from there). Log into any character first.')
        if not smart then state.running = false end
        return 'failed'
    end
    local order, start_i = config.character_order, nil
    for i, name in ipairs(order) do
        if name == start_name then start_i = i end
    end
    if not start_i then
        error_log('//ml extend: ' .. display_name(start_name) .. ' is not in config.character_order - log into a listed character first.')
        if not smart then state.running = false end
        return 'failed'
    end
    local gh_data = read_gardenhelper_settings_xml(GH_DIR .. 'data/settings.xml') or {}
    -- The longest contract anywhere = the target.
    local longest, longest_who = nil, nil
    for _, name in ipairs(order) do
        for _, a in ipairs(EXTEND.assistants(gh_data[name])) do
            if a.days and (not longest or a.days > longest) then
                longest, longest_who = a.days, a.label .. ' on ' .. display_name(name)
            end
        end
    end
    local target = longest
    if longest and longest < min_days then
        target = longest + 63
        log('Extend: the longest contract is only ' .. longest .. ' days (' .. longest_who .. ', under ' .. min_days .. ') - it gets 9 weeks, target ' .. target .. ' days.')
    elseif longest then
        log('Extend: the longest contract is ' .. longest .. ' days (' .. longest_who .. ') - lining everyone up to end within 7 days of it.')
    else
        log('Extend: no contract days read on any character yet - you type the weeks yourself (9) on each.')
    end
    local todo = {}
    for step = 0, #order - 1 do
        local name = order[(start_i - 1 + step) % #order + 1]
        local parts, needed = {}, false
        for _, a in ipairs(EXTEND.assistants(gh_data[name])) do
            if a.days == false then
                needed = true
                table.insert(parts, a.label .. ' ?')
            elseif target then
                local w = EXTEND.weeks(a.days, target)
                if w > 0 then needed = true end
                table.insert(parts, a.label .. ' ' .. a.days .. 'd' .. (w > 0 and (' +' .. w .. 'w') or ' ok'))
            elseif a.days < min_days then
                needed = true
                table.insert(parts, a.label .. ' ' .. a.days .. 'd')
            end
        end
        if needed then
            table.insert(todo, {name = name, plan = table.concat(parts, ', ')})
        end
    end
    if #todo == 0 then
        log('Extend: every recruited assistant already ends within 7 days of ' .. tostring(target or '?') .. ' days - nothing to do.')
        if not smart then state.running = false end
        return 'none'
    end
    log('Extend: ' .. #todo .. ' character(s) to do:')
    for _, t in ipairs(todo) do
        log('    ' .. display_name(t.name) .. ': ' .. t.plan)
    end
    if not smart then state.total_mules = #todo end
    local done, failed = {}, {}
    for i, t in ipairs(todo) do
        if not state.running or state.finish_requested then break end
        state.current_mule = i
        local name = t.name
        local current = windower.ffxi.get_player()
        if not (current and current.name and current.name:lower() == name) then
            log('Extend ' .. i .. '/' .. #todo .. ': logging into ' .. display_name(name) .. '...')
            if not login_to_character(name, '//ml extend') then break end
        else
            -- v2.31.0 (Mark): already on - the garden must still pass the
            -- Green Thumb Moogle 2x check first (one relog if it doesn't).
            log('Extend ' .. i .. '/' .. #todo .. ': already on ' .. display_name(name) .. ' - checking the garden has loaded (Green Thumb Moogle 2x check)...')
            if not gh_garden_loaded() and state.running then
                log('Extend ' .. i .. '/' .. #todo .. ': garden not confirmed loaded - logging ' .. display_name(name) .. ' out and back in...')
                if not login_to_character(name, '//ml extend', true) then break end
            end
        end
        if not state.running then break end
        local command = 'gh emp extend ' .. min_days .. (target and (' target ' .. target) or '') .. ' auto' .. (smart and ' nohand' or '')
        log('Extend ' .. i .. '/' .. #todo .. ': ' .. display_name(name) .. ' - GardenHelper extends by packet (no typing)' ..
            (smart and '.' or '; only if the moogle doesn\'t answer does the weeks box open - then type the number it shows + Enter.'))
        local result = gh_request(command, 'ExtendResult:%s*(%u+)', config.extend_timeout_seconds)
        if result == 'DONE' or result == 'NONE' then
            table.insert(done, (display_name(name)))
        else
            if not result and state.running then
                error_log('No ExtendResult from GardenHelper within ' .. config.extend_timeout_seconds .. 's on ' .. display_name(name) .. '.')
            end
            table.insert(failed, (display_name(name)))
        end
        if not state.running then break end
        coroutine.sleep(config.post_pass_buffer_seconds)
    end
    local stopped = not state.running
    if not smart then
        state.running = false
        state.finish_requested = false
    end
    log('Extend ' .. (stopped and 'stopped' or 'done') .. ' - ' .. (#done > 0 and table.concat(done, ', ') or 'none')
        .. (#failed > 0 and ('; FAILED / not finished: ' .. table.concat(failed, ', ')) or '') .. '.' .. (target and (' Target was ' .. target .. ' days (all within 7 of it).') or '') .. ' //ml status A column: x = still under ' .. config.extend_min_days .. ' days.')
    if #failed > 0 or (stopped and #done < #todo) then return 'failed' end
    return 'done'
end

-- v2.52.0: //ml smart Tier 13 - how many characters have an assistant
-- under extend_min_days (known days only; unknown = left to their pass).
function EXTEND.smart_count(furrow_data)
    if config.smart_extend == false or not furrow_data then return 0 end
    if state.extend_suppressed_day == get_garden_day_string() then return 0 end
    local n = 0
    for _, name in ipairs(config.character_order) do
        local low = EXTEND.days_left(furrow_data[name])
        if low and low < config.extend_min_days then n = n + 1 end
    end
    return n
end

-- //ml login: from the logged-in character down character_order
-- (wrapping, the logged-in one last), logs into every character that has
-- NOT had its daily login since the Japanese-midnight reset (//ml status
-- L column not D), runs //gh roe auto there (RoE objectives + Unity chat
-- line - GardenHelper's set_roe / unity_chat switches and chat limit
-- apply) and moves on. No garden pass, inventory or anything else. Stays
-- logged in on the last one.
LOGIN = {}   -- v2.61.0: global, so the chat watcher above can record BuyResult lines

-- Names (lowercase, character_order) still missing today's login, in
-- sweep order: the one after the logged-in character first, the
-- logged-in character last.
function LOGIN.todo(start_i, force)
    local mine = read_flat_settings_xml(windower.addon_path .. 'data/settings.xml') or {}
    local order, todo = config.character_order, {}
    for step = 1, #order do
        local name = order[(start_i - 1 + step) % #order + 1]
        if force or login_status_code(mine[name]) ~= 'D' then
            table.insert(todo, name)
        end
    end
    return todo
end

function LOGIN.sweep(force)
    local player = windower.ffxi.get_player()
    local start_name = player and player.name and player.name:lower()
    if not start_name then
        error_log('//ml login only works while logged into a character (it moves down the character list from there). Log into any character first.')
        state.running = false
        return
    end
    local order, start_i = config.character_order, nil
    for i, name in ipairs(order) do
        if name == start_name then start_i = i end
    end
    if not start_i then
        error_log('//ml login: ' .. display_name(start_name) .. ' is not in config.character_order - log into a listed character first.')
        state.running = false
        return
    end
    local todo = LOGIN.todo(start_i, force)
    -- v2.55.0: login points from the chat logs first (the game only shows
    -- them on a character's first login of the day).
    LP.backfill(order, 21)
    if #todo == 0 then
        log('Login: every character has had its daily login today - nothing to do.')
        HOME.back('//ml login')
        state.running = false
        return
    end
    -- v2.64.0: no trip to the garden for this (Mark) - only stop AutoAttack,
    -- a farm / fight would keep refusing the /logout.
    local here = windower.ffxi.get_info()
    if here and here.zone ~= MOG_GARDEN_ZONE_ID then
        windower.send_command('aa stop')
        coroutine.sleep(3)
    end
    local names = {}
    for _, name in ipairs(todo) do table.insert(names, (display_name(name))) end
    log('Login: ' .. #todo .. (force and ' character(s) (force - every character): ' or ' character(s) without today\'s login: ') .. table.concat(names, ', ') .. '.')
    state.total_mules = #todo
    local done, failed = {}, {}
    for i, name in ipairs(todo) do
        if not state.running or state.finish_requested then break end
        state.current_mule = i
        -- Only the logged-in character can be here (it is last): it has
        -- been on since before the reset, so it logs out and back in.
        local current = windower.ffxi.get_player()
        local relog = current and current.name and current.name:lower() == name
        log('Login ' .. i .. '/' .. #todo .. ': ' .. (relog and 'logging out and back into ' or 'logging into ') .. display_name(name) .. '...')
        if not login_to_character(name, '//ml login', relog) then break end
        record_login()
        local today = get_garden_day_string()
        local credited = mule_status.last_login_day == today
            or get_garden_day_string(tonumber(mule_status.last_login_epoch) or 0) == today
        if not credited and not force then
            error_log('Login ' .. i .. '/' .. #todo .. ': ' .. display_name(name) .. ' - login not recorded for today (no login seen) - check //ml status L.')
        end
        local roe_ok = trigger_roe_and_wait(force)
        if not state.running then break end
        -- v2.55.0: wait for the login-points lines to be saved (they come
        -- with the login; LP.set runs as they arrive)
        if roe_ok and (credited or force) then
            table.insert(done, (display_name(name)))
        else
            table.insert(failed, (display_name(name)))
        end
        coroutine.sleep(config.post_pass_buffer_seconds)
    end
    local stopped = not state.running
    if not stopped then HOME.back('//ml login') end
    state.running = false
    state.finish_requested = false
    LP.backfill(config.character_order, 21)
    request_status_file_refresh()
    log('Login ' .. (stopped and 'stopped' or 'done') .. ' - ' .. (#done > 0 and table.concat(done, ', ') or 'none')
        .. (#failed > 0 and ('; FAILED / not finished: ' .. table.concat(failed, ', ')) or '') .. '.')
end

-- v2.56.0 (Mark, 2026-12-18): //ml buy shank1 [force] - from the
-- logged-in character down character_order (wrapping, the logged-in one
-- last), every character runs //gh buy shank1 (GardenHelper greeter.lua:
-- Greeter Moogle of the city it came from -> Savory Shank for 1000 login
-- points -> back to the Mog Garden -> mailed to Shadowhammer) and waits
-- for its BuyResult line. Left out: the character it mails to, anyone
-- done this login campaign (data/buy_done.lua) and anyone whose known
-- login points are under buy_points_needed - force = try them all.
-- AutoAttack stays loaded in lean mode (Windurst mules: aa nav to Windurst
-- Walls). Stays on the last one.
LOGIN.BUYS = {shank1 = {mail_to = 'shadowhammer', points = 1000, item = 3342, item_name = 'Savory Shank'}}
LOGIN.BUY_FILE = windower.addon_path .. 'data/buy_done.lua'
function LOGIN.buy_load()
    local chunk = loadfile(LOGIN.BUY_FILE)
    local ok, t = false, nil
    if chunk then ok, t = pcall(chunk) end
    return (ok and type(t) == 'table') and t or {}
end
function LOGIN.buy_save(t)
    local out = {'-- MuleLogger //ml buy: [what][character] = login campaign it was done in (v2.56.0).', 'return {'}
    local keys = {}
    for k in pairs(t) do table.insert(keys, k) end
    table.sort(keys)
    for _, k in ipairs(keys) do
        table.insert(out, string.format('    [%q] = {', k))
        local names = {}
        for n in pairs(t[k]) do table.insert(names, n) end
        table.sort(names)
        for _, n in ipairs(names) do table.insert(out, string.format('        [%q] = %q,', n, tostring(t[k][n]))) end
        table.insert(out, '    },')
    end
    table.insert(out, '}')
    local f = io.open(LOGIN.BUY_FILE, 'w')
    if f then f:write(table.concat(out, '\n') .. '\n') f:close() end
end
function LOGIN.buy_sweep(what, force)
    local b = LOGIN.BUYS[what]
    local player = windower.ffxi.get_player()
    local start_name = player and player.name and player.name:lower()
    local start_i = nil
    for i, name in ipairs(config.character_order) do
        if name == start_name then start_i = i end
    end
    if not start_i then
        error_log('//ml buy ' .. what .. ' only works while logged into a character in config.character_order (it moves down the list from there).')
        state.running = false
        return
    end
    -- v2.57.0 (Mark: it logged into Fishvf with ~100 points): GardenHelper
    -- here must have //gh buy (v2.54.0+), or every character waits out the
    -- 480s BuyResult timeout.
    local ghf = io.open(GH_DIR .. 'GardenHelper.lua', 'r')
    local ghv = ghf and (ghf:read(400) or ''):match("_addon%.version%s*=%s*'([%d%.]+)'")
    if ghf then ghf:close() end
    local function vnum(v)
        local a, b2, c = tostring(v or ''):match('^(%d+)%.(%d+)%.?(%d*)')
        return a and (tonumber(a) * 10000 + tonumber(b2) * 100 + (tonumber(c) or 0)) or 0
    end
    if vnum(ghv) < vnum('2.54.0') then
        error_log('//ml buy ' .. what .. ': GardenHelper here is v' .. tostring(ghv or '?') .. ' - //gh buy needs v2.54.0 or newer. Run //gh update first.')
        state.running = false
        return
    end
    LP.backfill(config.character_order, 21)
    local camp = os.date('%B %Y')
    local done_t = LOGIN.buy_load()
    done_t[what] = done_t[what] or {}
    local order, todo, skipped = config.character_order, {}, {}
    -- v2.60.0 (Mark: "if I'm already on a mule that has the points, it
    -- should buy as that one"): the logged-in character first (no logout),
    -- then on down the list.
    for step = 0, #order - 1 do
        local name = order[(start_i - 1 + step) % #order + 1]
        local pts = LP.points(name)
        -- v2.57.0: one already in its bags (findAll) only needs mailing -
        -- points don't matter then.
        local held = b.item and findall_item_count(name, b.item) or nil
        -- v2.58.0: bought this month already (chat logs / live), nothing left to mail
        local bought_now = b.item_name and LP.bought(name, camp, b.item_name) or 0
        if name == b.mail_to then
            -- the one it is mailed to
        elseif not force and done_t[what][name] == camp then
            table.insert(skipped, display_name(name) .. ' (done)')
        elseif not force and bought_now > 0 and not (held and held > 0) then
            table.insert(skipped, display_name(name) .. ' (bought this month)')
        elseif not force and pts and pts < b.points and not (held and held > 0) then
            table.insert(skipped, display_name(name) .. ' (' .. pts .. ' points)')
        else
            table.insert(todo, name)
        end
    end
    if #skipped > 0 then log('Buy ' .. what .. ': skipping ' .. table.concat(skipped, ', ') .. (force and '' or ' - //ml buy ' .. what .. ' force tries them anyway') .. '.') end
    if #todo == 0 then
        log('Buy ' .. what .. ': nobody left to do.')
        state.running = false
        return
    end
    local names = {}
    for _, name in ipairs(todo) do table.insert(names, (display_name(name))) end
    log('Buy ' .. what .. ': ' .. #todo .. ' character(s): ' .. table.concat(names, ', ') .. '.')
    -- AutoAttack is needed (aa nav for the Windurst mules): kept loaded in lean mode
    LEAN.extra_keep = {autoattack = true}
    if LEAN.active and LEAN.active.addons then
        for i = #LEAN.active.addons, 1, -1 do
            if LEAN.active.addons[i]:lower() == 'autoattack' then
                table.remove(LEAN.active.addons, i)
                LEAN.save()
                windower.send_command('lua load autoattack')
                coroutine.sleep(3)
            end
        end
    end
    -- v2.59.0 (Craftvf 12/21: AutoAttack wasn't loaded after a game restart,
    -- so the Port Windurst walk had no aa nav): load it whatever lean did -
    -- "already loaded" is harmless.
    windower.send_command('lua load autoattack')
    coroutine.sleep(3)
    state.total_mules = #todo
    local ok_list, failed = {}, {}
    for i, name in ipairs(todo) do
        if not state.running or state.finish_requested then break end
        state.current_mule = i
        log('Buy ' .. what .. ' ' .. i .. '/' .. #todo .. ': ' .. display_name(name) .. '...')
        if not login_to_character(name, '//ml buy ' .. what, false) then break end
        record_login()
        -- v2.57.0: the saved points can be old (the game shows them only on
        -- the day's first login, and a purchase by hand isn't seen) - this
        -- login's own line decides. Under the price and none in the bags =
        -- nothing to do here.
        coroutine.sleep(2)
        local pts_now = LP.points(name)
        local e_lp = LP.load()[name]
        local fresh = e_lp and tostring(e_lp.at or ''):sub(1, 10) == os.date('%Y-%m-%d')
        local held_now = b.item and findall_item_count(name, b.item) or 0
        local result, line
        if not force and fresh and pts_now and pts_now < b.points and (held_now or 0) == 0 then
            log('Buy ' .. what .. ': ' .. display_name(name) .. ' has only ' .. pts_now .. ' login points (needs ' .. b.points .. ') and no ' .. tostring(b.item_name) .. ' - skipped.')
            result = 'SKIPPED'
        else
            result, line = gh_request('gh buy ' .. what, 'BuyResult:%s*(%u+)', tonumber(config.buy_timeout_seconds) or 480)
        end
        if not state.running then break end
        if result == 'SKIPPED' then
            -- nothing bought, nothing to mail
        elseif result == 'DONE' then
            local c = line and line:match('camp=(%S+)')
            -- v2.61.0: the BuyResult line itself is recorded by the
            -- incoming text watcher (buy_done + points + bought count).
            table.insert(ok_list, (display_name(name)))
        else
            table.insert(failed, display_name(name) .. ' (' .. tostring(result or 'no answer') .. ')')
            if not result then error_log('No BuyResult from GardenHelper for ' .. display_name(name) .. ' - moving on.') end
        end
        coroutine.sleep(config.post_pass_buffer_seconds)
    end
    LEAN.extra_keep = nil
    local stopped = not state.running
    state.running = false
    state.finish_requested = false
    request_status_file_refresh()
    log('Buy ' .. what .. ' ' .. (stopped and 'stopped' or 'done') .. ' - ' .. (#ok_list > 0 and table.concat(ok_list, ', ') or 'none')
        .. (#failed > 0 and ('; FAILED: ' .. table.concat(failed, ', ')) or '') .. '.')
end

-- //ml furrow recheck (v2.20.0): every character in character_order
-- with a GardenHelper seed error (furrow_seed_error - no seed in any
-- bag) gets it cleared, then is logged into (from the logged-in one down
-- the list) for a normal pass (//gh full). Still no seed = the error
-- comes back. Stays on the last one.
function LOGIN.furrow_recheck()
    local player = windower.ffxi.get_player()
    local start_name = player and player.name and player.name:lower()
    if not start_name then
        error_log('//ml furrow recheck only works while logged into a character. Log into any character first.')
        state.running = false
        return
    end
    local order, start_i = config.character_order, 1
    for i, name in ipairs(order) do
        if name == start_name then start_i = i end
    end
    local path = GH_DIR .. 'data/settings.xml'
    local gh_data = read_gardenhelper_settings_xml(path) or {}
    local todo, names = {}, {}
    for step = 0, #order - 1 do
        local name = order[(start_i - 1 + step) % #order + 1]
        local fh = gh_data[name]
        if fh and (fh.furrow_seed_error or '') ~= '' then
            table.insert(todo, name)
            table.insert(names, display_name(name) .. ' (' .. fh.furrow_seed_error .. ')')
        end
    end
    if #todo == 0 then
        log('Furrow recheck: no character has a seed error - nothing to do.')
        state.running = false
        return
    end
    log('Furrow recheck: ' .. #todo .. ' character(s) with a seed error: ' .. table.concat(names, ', ') .. '.')
    local wanted = {}
    for _, name in ipairs(todo) do wanted[name] = true end
    local ok, result = reset_fields_in_settings_xml(path, function(name)
        if wanted[name] then return {furrow_seed_error = false, furrow_seed_error_at = false} end
        return nil
    end)
    if not ok then
        error_log('Furrow recheck: could not clear the seed errors: ' .. tostring(result))
        state.running = false
        return
    end
    tell_gardenhelper_to_reload()
    coroutine.sleep(1)
    state.total_mules = #todo
    local passed = {}
    for i, name in ipairs(todo) do
        if not state.running or state.finish_requested then break end
        state.current_mule = i
        local current = windower.ffxi.get_player()
        local already = current and current.name and current.name:lower() == name
        if already then
            log('Furrow recheck ' .. i .. '/' .. #todo .. ': already on ' .. display_name(name) .. '.')
        else
            log('Furrow recheck ' .. i .. '/' .. #todo .. ': logging into ' .. display_name(name) .. '...')
            if not login_to_character(name, '//ml furrow recheck') then break end
        end
        run_pass_for_current_character(nil, nil, already, true)
        if not state.running then break end
        table.insert(passed, name)
        coroutine.sleep(config.post_pass_buffer_seconds)
    end
    local stopped = not state.running
    state.running = false
    state.finish_requested = false
    local after = read_gardenhelper_settings_xml(path) or {}
    local fixed, still = {}, {}
    for _, name in ipairs(passed) do
        if after[name] and (after[name].furrow_seed_error or '') ~= '' then
            table.insert(still, (display_name(name)))
        else
            table.insert(fixed, (display_name(name)))
        end
    end
    log('Furrow recheck ' .. (stopped and 'stopped' or 'done') .. ' - OK: ' .. (#fixed > 0 and table.concat(fixed, ', ') or 'none') ..
        (#still > 0 and ('; STILL NO SEED: ' .. table.concat(still, ', ')) or '') .. '.')
    if #still > 0 then
        error_log('Furrow recheck: still no seed in any bag on ' .. table.concat(still, ', ') .. ' - restock, then //ml furrow recheck again.')
    end
end

-- A new run command cancels the running one (cooperative stop + 'gh
-- stop'), then gives it a moment to unwind.
local function cancel_current_run_if_any(new_label)
    if state.running then
        log('Cancelling the current run to start ' .. new_label .. ' instead...')
        state.stop_requested = true
        state.running = false
        state.finish_requested = false
        windower.send_command('gh stop')
        coroutine.sleep(1)
    end
end

-- v2.65.0: Update.lua, loaded only for //ml update (and once after it).
state.updater = function()
    local chunk, err = loadfile(windower.addon_path .. 'Update.lua')
    if not chunk then
        error_log('Update.lua did not load (' .. tostring(err) .. ').')
        return nil
    end
    return chunk()({log = log, error_log = error_log, state = state})
end
do
    local f = io.open(windower.addon_path .. 'data/update_notify.txt', 'r')
    if f then f:close() state.updater() end
end

local function mulelogger_command(...)
    local args = {...}
    local command = args[1] and args[1]:lower() or ''

    -- 'force' anywhere in start/loop/startfromhere's arguments.
    local force_flag = false
    if command == 'start' or command == 'loop' or command == 'startfromhere' then
        local kept = {args[1]}
        for i = 2, #args do
            if args[i] and args[i]:lower() == 'force' then
                force_flag = true
            else
                table.insert(kept, args[i])
            end
        end
        args = kept
    end

    if command == 'start' then
        cancel_current_run_if_any('//ml start')
        state.force_harvest = force_flag

        state.total_mules = tonumber(args[2]) or config.mule_count
        local seed_name = args[3]
        local fertilizer_name = args[4]

        state.running = true
        state.current_mule = 0
        state.finish_requested = false
        state.last_mule_name = nil
        state.repeat_login_count = 0
        state.consecutive_nil_player_count = 0

        log('Starting mule run: ' .. state.total_mules .. ' character(s)' .. (force_flag and ' - FORCE: every character gets //gh full force' or '') .. '. Run this with the character list cursor one row above the first mule.')

        -- Insert closes the Windower console the command was typed in, so the
        -- first Down reaches character select.
        press_key('insert', 0.5)

        mule_loop(seed_name, fertilizer_name)

    elseif command == 'lean' then
        local sub = (args[2] or 'status'):lower()
        if sub == 'off' then
            LEAN.paused = true
            if LEAN.active then
                coroutine.schedule(function() LEAN.restore('//ml lean off') end, 0)
            else
                log('Lean mode: nothing unloaded right now; off for the rest of this run.')
            end
        elseif sub == 'on' then
            LEAN.paused, LEAN.failed = nil, nil
            if LEAN.active then
                log('Lean mode is already on.')
            else
                coroutine.schedule(LEAN.start, 0)
            end
        else
            if LEAN.active then
                log('Lean mode ON - unloaded for this run: ' .. (#(LEAN.active.addons or {}) > 0 and table.concat(LEAN.active.addons, ', ') or 'none') ..
                    ' - loaded back ' .. (tonumber(config.lean_end_delay_seconds) or 60) .. 's after the run ends (//ml lean off = now).')
            else
                log('Lean mode ' .. (config.lean_mode == false and 'disabled (lean_mode = false)' or (LEAN.paused and 'off for this run' or 'ready')) ..
                    ' - nothing unloaded. It unloads every addon but lean_keep (' .. table.concat(config.lean_keep or {}, ', ') .. ') when a run starts.')
            end
        end
    elseif command == 'charselect' then
        -- v2.45.0: //ml charselect ready - the character list is ready
        -- (tools/charselect_watch.py writes a file instead; typing it works too)
        if (args[2] or ''):lower() == 'ready' then
            if FRAMES.request_id and not FRAMES.screen_ready then
                FRAMES.screen_ready = os.clock() - FRAMES.start
                log(string.format('Character select: marked ready at %.1fs.', FRAMES.screen_ready))
            else
                log('Character select: ML is not waiting at character select right now.')
            end
        else
            log('//ml charselect ready - tell ML the character list is ready (tools/charselect_watch.py does this by itself).')
        end

    elseif command == 'startfromhere' then
        cancel_current_run_if_any('//ml startfromhere')
        state.force_harvest = force_flag

        local player = windower.ffxi.get_player()
        if not (player and player.name) then
            error_log('No character appears to be logged in - //ml startfromhere only works when you are already logged into the first mule you want to process. Use //ml start instead from the character-select screen.')
            return
        end

        state.total_mules = tonumber(args[2]) or config.mule_count
        local seed_name = args[3]
        local fertilizer_name = args[4]

        state.running = true
        state.current_mule = 1
        state.finish_requested = false
        state.last_mule_name = player.name
        state.repeat_login_count = 0
        state.consecutive_nil_player_count = 0

        log('Starting mule run with the currently logged-in character (' .. player.name .. ') as mule 1 of ' .. state.total_mules .. '. Running its furrow/RoE/Unity pass and logging out, then continuing the rest from the character-select screen.')

        press_key('insert', 0.5)

        run_pass_for_current_character(seed_name, fertilizer_name, true)
        if not state.running then
            log('Stopped.')
            return
        end

        coroutine.sleep(config.post_pass_buffer_seconds)
        if not state.running then
            log('Stopped.')
            return
        end

        logout_current_character()
        if not state.running then
            log('Stopped.')
            return
        end

        if state.total_mules > 1 then
            log('Now continuing at the character-select screen with mule 2 of ' .. state.total_mules .. '.')
        end
        mule_loop(seed_name, fertilizer_name, 2)

    elseif command == 'loop' then
        cancel_current_run_if_any('//ml loop')
        state.force_harvest = force_flag

        state.total_mules = tonumber(args[2]) or config.mule_count
        local seed_name = args[3]
        local fertilizer_name = args[4]

        state.running = true
        state.current_mule = 0
        state.finish_requested = false
        state.last_mule_name = nil
        state.repeat_login_count = 0
        state.consecutive_nil_player_count = 0

        log('Starting an unlimited mule loop: ' .. state.total_mules .. ' character(s) per rotation' .. (force_flag and ' (FORCE: //gh full force on every character, every rotation)' or '') .. ', wrapping back to mule 1 and repeating until //ml stop. Run this with the character list cursor one row above the first mule you want to process.')

        press_key('insert', 0.5)

        mule_loop(seed_name, fertilizer_name, 1, true)

    elseif command == 'test' then
        cancel_current_run_if_any('//ml test')
        state.force_harvest = false

        local player = windower.ffxi.get_player()
        if not (player and player.name) then
            error_log('No character appears to be logged in - //ml test only works while already logged into the character you want to test.')
            return
        end

        local seed_name = args[2]
        local fertilizer_name = args[3]

        state.running = true
        state.current_mule = 1
        state.total_mules = 1
        state.finish_requested = false
        state.last_mule_name = nil
        state.repeat_login_count = 0
        state.consecutive_nil_player_count = 0

        log('Testing the furrow pass against the currently logged-in character (' .. player.name .. ') - skips character-select navigation and the login wait, and will NOT log out afterward.')

        run_pass_for_current_character(seed_name, fertilizer_name, true)

        if state.running then
            state.running = false
            log('Test pass complete.')
        else
            log('Test stopped.')
        end

    elseif command == 'smart' then
        cancel_current_run_if_any('//ml smart')
        state.force_harvest = false

        local player = windower.ffxi.get_player()
        if not (player and player.name) then
            error_log('//ml smart only works when you are already logged into ANY character - it tracks the character-select cursor from there onward (see navigate_and_login\'s own comment), and there is no way to read that cursor\'s position from character-select itself. Log into any one mule by hand first, then run //ml smart.')
            return
        end

        state.running = true
        state.current_mule = 0
        state.total_mules = 0
        state.finish_requested = false
        state.last_mule_name = player.name
        state.repeat_login_count = 0
        state.consecutive_nil_player_count = 0

        log('Starting //ml smart - will only log a character out/in when something actually needs doing (furrow harvest, daily garden activities, or one daily login for characters with no garden), staying logged in and waiting otherwise. //ml stop or //ml finish to end.')

        if HOME.go('//ml smart') then smart_loop() end

    elseif command == 'stop' or command == 'abort' then
        if state.running then
            log('Stopping after the current step finishes (login wait / due-check / pass / logout)...')
            state.stop_requested = true
            state.running = false
            state.finish_requested = false
            windower.send_command('gh stop')
        else
            log('No mule run in progress.')
        end

    elseif command == 'finish' then
        -- //ml finish: let the current mule finish normally (pass, logout), then stop.
        if not state.running then
            log('No mule run in progress.')
        elseif state.finish_requested then
            log('Already finishing after the current mule (' .. state.current_mule .. ' of ' .. state.total_mules .. ') - will stop once it logs out.')
        else
            state.finish_requested = true
            log('Finishing the current mule (' .. state.current_mule .. ' of ' .. state.total_mules .. ') normally - will log it out, then stop instead of continuing to the next mule.')
        end

    elseif command == 'status' then
        show_mule_status_report()

    elseif command == 'vein' or command == 'pond' or command == 'grove'
        or command == 'flotsam' or command == 'net' or command == 'crystals'
        or command == 'books' or command == 'furrow' or command == 'full' then
        -- Cross-character data commands: //ml <module> done | reset for every
        -- character at once (the harvesting itself is GardenHelper's).
        local sub = args[2] and args[2]:lower() or nil
        if command == 'furrow' and sub == 'recheck' then
            -- //ml furrow recheck: clear seed errors, log into each (LOGIN.furrow_recheck).
            cancel_current_run_if_any('//ml furrow recheck')
            state.running = true
            state.finish_requested = false
            state.current_mule = 0
            state.total_mules = 0
            HOME.run('//ml furrow recheck', LOGIN.furrow_recheck)
            return
        end
        if sub ~= 'done' and sub ~= 'reset' then
            error_log('MuleLogger supports "//ml ' .. command .. ' done" and "//ml ' .. command .. ' reset" (every character at once). For the real harvest, use //gh ' .. command .. ' on that character.')
            return
        end
        if state.running then
            error_log('Cannot change status while a mule run is in progress - //ml stop or //ml finish first.')
            return
        end

        if command == 'furrow' then
            if sub == 'done' then
                mark_gardenhelper_furrows_done_for_all()
            else
                reset_gardenhelper_furrow_for_all(args[3] and args[3]:lower() or 'all')
            end
        elseif command == 'books' then
            set_books_for_all(sub == 'done')
        elseif command == 'full' then
            for _, prefix in ipairs({'vein', 'pond', 'grove', 'flotsam', 'net', 'crystals'}) do
                set_gardenhelper_module_for_all(prefix, sub == 'done')
            end
            set_books_for_all(sub == 'done')
            if sub == 'done' then
                mark_gardenhelper_furrows_done_for_all()
            else
                reset_gardenhelper_furrow_for_all('all')
            end
        else
            set_gardenhelper_module_for_all(command, sub == 'done')
        end

    elseif command == 'extend' then
        -- //ml extend [days]: assistant contract extensions only (EXTEND.sweep).
        local min_days = tonumber(args[2] or '') or config.extend_min_days
        cancel_current_run_if_any('//ml extend')
        state.running = true
        state.finish_requested = false
        state.current_mule = 0
        state.total_mules = 0
        log('Starting assistant contract extensions (lining every assistant up to the longest contract) - nothing else is done. //ml stop to end.')
        HOME.run('//ml extend', function() EXTEND.sweep(min_days) end)

    elseif command == 'login' then
        -- //ml login [force]: daily login + RoE / Unity chat only (LOGIN.sweep).
        -- v2.55.0: force = every character, even if logged in today; RoE set again.
        local lforce = (args[2] or ''):lower() == 'force'
        if args[2] and not lforce then
            error_log('//ml login takes only "force" (every character, even if already logged in today).')
            return
        end
        cancel_current_run_if_any('//ml login')
        state.running = true
        state.finish_requested = false
        state.current_mule = 0
        state.total_mules = 0
        log('Starting //ml login' .. (lforce and ' force - every character' or '') .. ' - daily login, RoE and Unity chat only' ..
            (lforce and '' or ', for characters not logged in today') .. '. //ml stop to end.')
        LOGIN.sweep(lforce)

    elseif command == 'buy' then
        -- //ml buy shank1 [force] (v2.56.0, LOGIN.buy_sweep)
        local what = (args[2] or ''):lower()
        local bforce = (args[3] or ''):lower() == 'force'
        if not LOGIN.BUYS[what] then
            error_log('//ml buy shank1 [force] - every character buys a Savory Shank from its city\'s Greeter Moogle and mails it to Shadowhammer (GardenHelper //gh buy shank1).')
            return
        end
        cancel_current_run_if_any('//ml buy ' .. what)
        state.running = true
        state.finish_requested = false
        state.current_mule = 0
        state.total_mules = 0
        log('Starting //ml buy ' .. what .. (bforce and ' force' or '') .. ' - Greeter Moogle prize, mailed to ' .. display_name(LOGIN.BUYS[what].mail_to) .. '. //ml stop to end.')
        HOME.run('//ml buy ' .. what, function() LOGIN.buy_sweep(what, bforce) end)

    elseif command == 'rec' or command == 'mail' then
        local force, limit = false, nil
        for i = 2, #args do
            local a = args[i] and args[i]:lower()
            if a == 'force' or a == 'all' or a == 'f' then
                force = true
            elseif a and a:match('^%d+$') and tonumber(a) > 0 then
                limit = tonumber(a)
            else
                error_log('Unknown //ml rec option "' .. tostring(args[i]) .. '" - use //ml rec [force] [count], e.g. //ml rec force 3.')
                return
            end
        end
        cancel_current_run_if_any('//ml rec')
        state.running = true
        state.finish_requested = false
        state.current_mule = 0
        state.total_mules = 0
        log('Starting mail sweep' .. (force and ' (FORCE: every character, takes everything in each Delivery Box)' or ' (characters with tracked mail only)')
            .. (limit and (' - this character + the next ' .. (limit - 1) .. ' in the list') or '') .. ' - //gh rec on each, nothing else. //ml stop to end.')
        HOME.run('//ml rec', function() mail_sweep(force, limit) end)

    elseif command == 'cash' then
        -- //ml cash: top up characters under cash_threshold (CASH.run).
        if args[2] then
            error_log('//ml cash takes no options - amounts are cash_amount / cash_threshold / cash_reserve in config.')
            return
        end
        cancel_current_run_if_any('//ml cash')
        state.running = true
        state.finish_requested = false
        state.current_mule = 0
        state.total_mules = 0
        log('Starting //ml cash - nothing else is done. //ml stop to end.')
        HOME.run('//ml cash', CASH.run)

    elseif command == 'humus' or (command == 'coalition' and (args[2] or ''):lower() ~= 'humus') then
        -- Renamed in v2.25.0 (Mark): //ml humus -> //ml rich humus,
        -- //ml coalition -> //ml coalition humus.
        local new = (command == 'humus') and 'rich humus' or 'coalition humus'
        local rest = {}
        for i = 2, #args do table.insert(rest, args[i]) end
        error_log('//ml ' .. command .. ' was renamed (v2.25.0) - use //ml ' .. new .. (#rest > 0 and (' ' .. table.concat(rest, ' ')) or '') .. '.')

    elseif command == 'rich' and (args[2] or ''):lower() == 'humus' then
        -- //ml rich humus: share humus_item by weight over everyone, anyone
        -- over gives (v2.33.0: ARBOR.run with ARBOR.rich_spec - no Woodvf start).
        -- //ml rich humus <n>: top every character up to n (HUMUS.give).
        -- //ml rich humus reset: remove the old (pre-v2.27.0) progress file.
        -- //ml rich humus even (v2.29.0): equal shares, anyone over gives
        -- (ARBOR.run with ARBOR.humus_spec - also //ml smart Tier 10).
        if args[3] and args[3]:lower() == 'even' and not args[4] then
            cancel_current_run_if_any('//ml rich humus even')
            state.running = true
            state.finish_requested = false
            state.current_mule = 0
            state.total_mules = 0
            log('Starting //ml rich humus even - nothing else is done. //ml stop to end.')
            HOME.run('//ml rich humus even', function() ARBOR.run(false, ARBOR.humus_spec()) end)
            return
        end
        local amount
        if args[3] and args[3]:lower() == 'reset' and not args[4] then
            HUMUS.give_reset()
            return
        elseif args[3] then
            amount = tonumber(args[3])
            if args[4] or not amount or amount < 1 or amount ~= math.floor(amount) then
                error_log('//ml rich humus [amount] - amount is a whole number (e.g. //ml rich humus 12), //ml rich humus even, or //ml rich humus reset. The sender and item are humus_from / humus_item in config.')
                return
            end
        end
        cancel_current_run_if_any('//ml rich humus')
        state.running = true
        state.finish_requested = false
        state.current_mule = 0
        state.total_mules = 0
        if amount then
            log('Starting //ml rich humus ' .. amount .. ' - nothing else is done. //ml stop to end.')
            HOME.run('//ml rich humus', function() HUMUS.give(amount) end)
        else
            log('Starting //ml rich humus - nothing else is done. //ml stop to end.')
            HOME.run('//ml rich humus', function() ARBOR.run(false, ARBOR.rich_spec()) end)
        end

    elseif command == 'coalition' then
        -- //ml coalition humus [n]: coalition_from tops every other
        -- character up to n (default coalition_amount) coalition_item
        -- (HUMUS.give, coalition spec). //ml coalition humus reset: remove
        -- the old (pre-v2.27.0) progress file. (Plain //ml coalition is
        -- caught above.)
        local amount = tonumber(config.coalition_amount) or 1
        if args[3] and args[3]:lower() == 'reset' and not args[4] then
            HUMUS.give_reset(HUMUS.coalition_spec())
            return
        elseif args[3] then
            amount = tonumber(args[3])
            if args[4] or not amount or amount < 1 or amount ~= math.floor(amount) then
                error_log('//ml coalition humus [amount] - amount is a whole number (default ' .. tostring(config.coalition_amount) .. '), or //ml coalition humus reset. The sender and item are coalition_from / coalition_item in config.')
                return
            end
        end
        cancel_current_run_if_any('//ml coalition humus')
        state.running = true
        state.finish_requested = false
        state.current_mule = 0
        state.total_mules = 0
        log('Starting //ml coalition humus ' .. amount .. ' - nothing else is done. //ml stop to end.')
        HOME.run('//ml coalition humus', function() HUMUS.give(amount, HUMUS.coalition_spec()) end)

    elseif command == 'eph' then
        -- //ml eph [status] (v2.41.0): Ephemeral Moogle crystals from the
        -- donors to the crafters (EPH.run); status = the running totals only.
        local sub = (args[2] or ''):lower()
        if sub == 'status' or sub == 'totals' then
            EPH.show_status()
            return
        elseif sub ~= '' then
            error_log('//ml eph takes no options except status - donors / crafters are eph_donors / eph_crafters in config.')
            return
        end
        cancel_current_run_if_any('//ml eph')
        state.running = true
        state.finish_requested = false
        state.current_mule = 0
        state.total_mules = 0
        log('Starting //ml eph - nothing else is done. //ml stop to end.')
        HOME.run('//ml eph', EPH.run)

    elseif command == 'arbor' then
        -- //ml arbor: even out arbor_item between the characters planting it (ARBOR.run).
        if args[2] then
            error_log('//ml arbor takes no options - the item and spread are arbor_item / arbor_spread in config.')
            return
        end
        cancel_current_run_if_any('//ml arbor')
        state.running = true
        state.finish_requested = false
        state.current_mule = 0
        state.total_mules = 0
        log('Starting //ml arbor - nothing else is done. //ml stop to end.')
        HOME.run('//ml arbor', ARBOR.run)

    elseif ({inv = true, inventory = true, pop = true, send = true, org = true})[command] then
        error_log('The inventory commands moved to GardenHelper: //gh ' .. table.concat(args, ' ') .. ' (//gh inv help).')

    elseif command == 'update' then
        -- //ml update [check|force|previous|<version>|list] (Update.lua)
        local up = state.updater()
        if up then up.command(args) end

    elseif command == 'help' or command == '' then
        for _, line in ipairs({
            'Commands (//ml or //mulelogger) - start from character select with the cursor one row above the first mule:',
            '  start [count] [seed] [fertilizer] [force] - log into count characters (default ' .. config.mule_count .. ') in turn: //gh duecheck, //gh full when due (force = always //gh full force), RoE, Unity chat, //gh inv auto, logout',
            '  startfromhere [count] ... - the same, starting with the character you are logged into',
            '  loop [count] ... - like start, wrapping back to mule 1 until //ml stop',
            '  test [seed] [fertilizer] - the pass on the logged-in character only (no navigation, no logout)',
            '  smart - only logs out/in when something is due (furrows ready, daily modules / books / node fertilizer, a daily login for no-garden characters, tracked mail); otherwise waits, announcing every ' .. config.smart_status_interval_seconds .. 's. Start it logged into any character',
            '  update [check|force|previous|<version>|list] - install the newest MuleLogger from GitHub (thrydwolfvalefor/mulelogger) and reload; old files go to backup/',
            '  lean [status|off|on] - lean mode: every run unloads all addons but lean_keep in config (and sets draw distance ' .. tostring(config.lean_drawdistance) .. '), loaded back ' .. tostring(config.lean_end_delay_seconds) .. 's after it ends; off = load them back now (rest of this run), on = unload now',
            '  extend [days=' .. config.extend_min_days .. '] - find the longest assistant contract on any character, then log into every character with an assistant more than 7 days short of it and ONLY extend those, by packet - no typing (so all expire within 7 days of each other; the weeks box + typing only if the moogle does not answer). Longest under days = it gets 9 more weeks first. //ml smart does the same as Tier 13 (smart_extend). Ends back on ' .. display_name(config.return_character) .. '',
            '  buy shank1 [force] - from the logged-in character down the list, each character runs //gh buy shank1 (Savory Shank from its city\'s Greeter Moogle, back to the garden, mailed to Shadowhammer); skips Shadowhammer, characters done this campaign and those with known login points under 1000 (force = all). Ends back on ' .. display_name(config.return_character) .. '',
            '  login [force] - from the logged-in character down the list, log into every character without today\'s daily login (status L not D) and ONLY set RoE + send the Unity chat line (//gh roe auto), then on to the next. force = every character, even if already logged in today, RoE set again (Unity chat: GardenHelper\'s 90-min limit per character still applies). Login points for //ml status are also read from Windower\'s chat logs. Ends back on ' .. display_name(config.return_character) .. '',
            '  rec [force] [count] - mail sweep: from the logged-in character down the list, log into each one with tracked mail and run //gh rec only (force = every character, //gh rec force). count = only this character + the next count-1 (e.g. rec force 3). Ends back on ' .. display_name(config.return_character) .. '',
            '  cash - ' .. display_name(config.cash_from) .. ' mails every character under ' .. format_gil(config.cash_threshold) .. ' enough gil to reach it (at least ' .. format_gil(config.cash_amount) .. '), lowest first, one at a time (log in to ' .. display_name(config.cash_from) .. ', //gh gil, log in to the receiver, //gh rec force, back). Keeps ' .. format_gil(config.cash_reserve) .. '; ? gil = skipped. Ends back on ' .. display_name(config.return_character) .. '',
            '  rich humus - ' .. tostring(config.humus_item) .. ' shared by weight (furrows / 3 x seed speed, ' .. tostring(config.humus_fast_seed_hours) .. 'h seed = x' .. tostring(config.humus_fast_seed_multiplier) .. ', ' .. tostring(config.humus_slow_seed_hours) .. 'h+ = x1) between ' .. display_name(config.humus_from) .. ' and everyone else, from everyone\'s findAll count + Delivery Box - does not start on ' .. display_name(config.humus_from) .. '. Anyone more than humus_tolerance (' .. tostring(config.humus_tolerance) .. ') off their share gives / takes; the rest are left alone. skip_characters / receive_mail off / furrow off left out. Same rounds as arbor. Ends back on ' .. display_name(config.return_character) .. '',
            '  rich humus <amount> - ' .. display_name(config.humus_from) .. ' tops every character up to amount ' .. tostring(config.humus_item) .. ' (same ones left out; no weights). Counts what each already has first (findAll + Delivery Box) and sends only the difference - anyone at amount is left alone, and a restart never sends twice. If it runs short it sends what it can and //ml rich humus <amount> again finishes the rest',
            '  rich humus even - ' .. tostring(config.humus_item) .. ' shared EQUALLY (no weights) between ' .. display_name(config.humus_from) .. ' and everyone rich humus sends to: anyone over gives, anyone short is topped up, until highest - lowest is at most smart_humus_spread (' .. tostring(config.smart_humus_spread) .. '). findAll + Delivery Box counts; same rounds as arbor. Ends back on ' .. display_name(config.return_character) .. '',
            '  coalition humus [amount] - ' .. display_name(config.coalition_from) .. ' tops every other character up to amount (default ' .. tostring(config.coalition_amount) .. ') ' .. tostring(config.coalition_item) .. ', counting what each already has first (findAll + Delivery Box) - anyone who has it is left alone (skip_characters / receive_mail off left out; furrow off still gets it). Same rounds as rich humus <amount>',
            '  arbor - evens out ' .. tostring(config.arbor_item) .. ' between the characters whose characters.lua seed is ' .. tostring(config.arbor_item) .. ' (nobody else\'s is counted or touched): highest - lowest at most ' .. tostring(config.arbor_spread) .. ', moving as few as it can (over the band gives down to its top, under gets up to its bottom). findAll + Delivery Box counts; skip_characters / receive_mail off / furrow off left out. Logs into each giver (//gh mailitem), then each taker (//gh rec force + //findall). Ends back on ' .. display_name(config.return_character) .. '',
            '  eph - crystals saved at the Ephemeral Moogle on the mules that don\'t craft (eph_donors) go to the crafters (eph_crafters) in full stacks of clusters only (' .. EPH.STACK .. ' crystals = 12 clusters at a time): each stack to the crafter with the fewest of that element (bags + own moogle + Delivery Box). Logs into each donor with a full stack, //gh ephwithdraw, //gh mailitem. The crafters pick it up as tracked mail. Ends back on ' .. display_name(config.return_character) .. '',
            '  eph status - the running crystal totals per crafter and element, and which donors have full stacks (no logins; also data/eph_crystals.lua)',
            '  (smart Tier 12, the very last tier: //ml eph for one donor at a time when nothing else is due; smart_eph = false turns it off)',
            '  (smart runs //ml arbor as Tier 8 - only when nothing else is due and the spread is over arbor_spread; smart_arbor = false turns it off)',
            '  (smart Tier 11, right after Tier 1: a character with a seed error (F E NO SEED) whose seed is back - findAll bags or Delivery Box - gets the error cleared and a pass so it plants again; smart_seed = false turns it off)',
            '  (smart Tier 9: a character holding ItemTable send items (findAll) logs in for //gh inv send auto only; smart_send = false turns it off)',
            '  (smart Tier 10: rich humus even when anyone is short of an equal share; smart_humus = false turns it off)',
            '  (smart runs the same full cash round as Tier 7 whenever anyone is under ' .. format_gil(config.cash_threshold) .. ' and nothing above it is due - no once-a-day limit; smart_cash = false turns it off)',
            '  stop - stops after the current step (can leave the mule logged in);  finish - finish this mule and log out, then stop',
            '  (start / startfromhere / loop / test / smart take over from whichever is running)',
            '  status - progress plus one row per character from saved data (no live check); also rewrites ' .. tostring(config.status_file_name) .. ' in this addon\'s folder (kept current automatically for out-of-game checks)',
            '  vein|pond|grove|flotsam|net|crystals|books|full done|reset - mark done today / UNKNOWN for EVERY character;  furrow done | reset [1|2|3|all]',
            '  furrow recheck - clear every GardenHelper seed error (no seed in any bag - //ml status F E NO SEED; those furrows are skipped until then) and log into each of those characters for a pass. Ends back on ' .. display_name(config.return_character) .. '',
            'Status letters: D done today, N not done today, U unknown, S switched off; Books C checked, P purchased, B broke, F gave up today; C (crystals) M moogle missing; L login today + login points (? not seen yet); I inventory d/e/u/s; M tracked mail y/n; S Shining Stars (? not seen yet); Str Storage slots 0-80 (? not read yet); KM Kitron Macarons, all bags (? not counted yet); then gil (1.3M, 450K; ? not read yet)',
            'Inventory is GardenHelper\'s (//gh inv help). RoE objectives + Unity chat are GardenHelper\'s (//gh roe help).',
        }) do
            log(line)
        end
    else
        error_log('Unknown command: ' .. command .. '. Use //ml help for available commands.')
    end
end

-- Any command can change what //ml status shows (run state, done / reset
-- marks), so ML_Status.lua is flagged for a rewrite first - the command
-- itself may run for hours (start / loop / smart).
windower.register_event('addon command', function(...)
    request_status_file_refresh()
    mulelogger_command(...)
end)

-- Every login/zone-in records the arrival time and, a moment later, that
-- character's login credit.
local function schedule_login_record()
    coroutine.schedule(function()
        local p = windower.ffxi.get_player()
        if p and p.name then
            record_login()
            record_gil()
        end
    end, config.login_record_delay_seconds)
end

windower.register_event('login', function(name)
    state.last_arrival_epoch = os.time()
    measure_login_time()
    schedule_login_record()
    ML_GC.later(12, 'login')   -- v2.62.0
end)

windower.register_event('zone change', function(new_zone_id, old_zone_id)
    state.last_arrival_epoch = os.time()
    measure_login_time()
    schedule_login_record()
    ML_GC.later(12, 'zone')    -- v2.62.0
end)

-- v2.62.0: idle garbage collection (see ML_GC).
coroutine.schedule(function()
    while true do
        coroutine.sleep(ML_GC.idle_seconds)
        if state.running then
            collectgarbage('step', 64)
        else
            ML_GC.collect('idle')
        end
    end
end, 30)

windower.register_event('unload', function()
    if type(ITEMS) == 'table' and type(rawget(ITEMS, 'close')) == 'function' then pcall(ITEMS.close) end
    if state.running then
        log('Addon unloading - stopping mule run')
        state.running = false
    end
end)

-- v2.50.0: lean mode watcher - a run starting unloads the extra addons,
-- lean_end_delay_seconds of no run loads them back.
coroutine.schedule(function()
    LEAN.load_saved()
    while true do
        coroutine.sleep(2)
        if state.running then
            LEAN.idle_since = nil
            if config.lean_mode ~= false and not LEAN.active and not LEAN.failed and not LEAN.paused and not LEAN.hold then LEAN.start() end
        else
            LEAN.failed, LEAN.paused = nil, nil
            if LEAN.active then
                LEAN.idle_since = LEAN.idle_since or os.time()
                if os.time() - LEAN.idle_since >= (tonumber(config.lean_end_delay_seconds) or 60) then LEAN.restore('run ended') end
            end
        end
    end
end, 3)

-- ML_Status.lua: written once at load, then checked every
-- status_file_refresh_seconds (the daily reset, furrows coming ready and
-- anything GardenHelper saves by itself) - rewritten only on a change.
if config.status_file_name and config.status_file_name ~= '' then
    coroutine.schedule(function()
        while true do
            record_gil()
            refresh_status_file()
            local wait = tonumber(config.status_file_refresh_seconds) or 0
            if wait <= 0 then
                break
            end
            coroutine.sleep(wait)
        end
    end, 3)
end

log('MuleLogger v' .. _addon.version .. ' loaded. Use //ml help for commands.')
-- v2.55.0: login points from the chat logs, so //ml status has them for everyone
coroutine.schedule(function() LP.backfill(config.character_order, 21) end, 3)

--[[ Recent changes (full history: CHANGELOG.md)
  v1.61.0 (2026-09-24) - Foodvf furrow loop fix + per-character switches.
  v2.0.0 (2026-09-24) - Inventory moved to GardenHelper: after each pass
    MuleLogger sends //gh inv auto and waits for InvResult (Tier 6 mail
    visits: //gh inv rec auto). //ml inv/pop/send/rec/org removed; //ml
    status reads ItemTable.lua / Mail.lua from GardenHelper. Node
    fertilizer due after today's harvest counts for //ml smart Tier 3.
    One gh_request() replaces the separate GardenHelper waits. Comments
    and help trimmed.
  v2.1.0 (2026-09-24) - //ml rec [force] (alias //ml mail): mail sweep.
    From the logged-in character down character_order, logs into each
    one with tracked mail (force: every character) and runs only
    //gh inv rec [force] auto. Skips skip_characters / receive_mail =
    false. No logout at the end.
  v2.1.1 (2026-09-24) - //ml rec stopped after the first character: display_name
    returned gsub's 2 values into table.insert (Lua error). Fixed.
  v2.2.0 (2026-09-24) - //ml rec [force] [count]: count limits the sweep
    to the logged-in character + the next count-1 in character_order
    (e.g. //ml rec force 3). Skipped characters count as one of them.
  v2.3.0 (2026-09-25) - Character-select navigation (//ml smart, //ml rec)
    takes the shorter way round: the list wraps both ways, so e.g.
    Fishvf -> Craftvf is 3x Up instead of 13x Down. Ties go Down.
    down_key_delay now paces Up presses too.
  v2.4.0 (2026-09-25) - ML_Status.txt (Mark: "a way OUT OF GAME to see
    the daily status of all my characters, and which ones have what
    action completed and remaining to do").
    - New file in this addon's folder: garden day + next reset, run
      state, a per-character "LEFT: ... | DONE: ..." list for today
      (* = //ml smart would visit it now), then the exact //ml status
      output and a key to its letters.
    - Rewritten only when its contents change: 5s after MuleLogger
      saves a character's history, GardenHelper posts a result line
      (pass complete, DueCheckResult, EnterGardenResult, InvResult) or
      any //ml command, plus a check every 60s for the daily reset and
      changes GardenHelper saves on its own. Written once at load.
    - //ml status now builds the report once and uses it for both the
      chat and the file, so the two always match (the chat output is
      unchanged). It builds fresh rather than reading the file back,
      because the file can't know the day has reset until it's rebuilt.
    - Config: status_file_name ('' = off), status_file_refresh_seconds
      (0 = events and //ml status only), status_file_event_delay_seconds.
    - A check that can't read GardenHelper's settings.xml (mid-save)
      keeps the last good file; //ml status always writes.
  v2.4.1 (2026-09-25) - The status file is now ML_Status.lua (Mark:
    "Changing ML_Status to a LUA file will make it easier to read in my
    text programs"). A valid Lua file: return { updated, garden_day,
    next_reset, run_state, summary, characters = {{name, visit_now,
    all_done, left, done, notes, status}, ...}, errors }, then the
    //ml status lines and the letter key as comments. Same triggers as
    v2.4.0. The old ML_Status.txt is no longer written.
  v2.5.0 (2026-09-26) - RoE and Unity chat moved into GardenHelper
    (Mark: no RoE addon; GH v2.4.0 Set_RoE.lua). After each pass ML sends
    //gh roe auto and waits for "RoEResult: DONE roe=.. chat=.."
    (roe_timeout_seconds 60); its chat_at updates last_unity_chat_epoch
    for the Tier 5 timer. Removed: roe_profile, roe_set_wait_seconds,
    unity_chat_message, unity_chat_wait_seconds, set_roe_objectives,
    send_unity_chat_message (objective ids and the chat line are now
    roe_objectives / unity_chat_message in GardenHelper's
    characters.lua). unity_chat_min_interval_seconds stays (Tier 5 timing).
  v2.5.1 (2026-09-26) - unity_chat_min_interval_seconds moved out of
    MuleLogger's config into GardenHelper's characters.lua (Mark), next to
    roe_objectives / unity_chat_message. CHAR_SWITCHES.unity_interval(name)
    reads it (overrides, then defaults; 600 if not set) for the Tier 5
    timer and the //ml status line - the same value GH's Set_RoE.lua uses.
  v2.6.0 (2026-09-26) - //ml smart Tier 1 (furrows ready) now picks the
    lowest furrow rank first (Mark: 5 queued at rank 5 + 3 at rank 3 ->
    the rank 3 ones go first), then character_order to keep
    character-select navigation short. Unknown rank (0) goes last.
    The Tier 1 action line shows the rank, e.g. "harvest furrows (rank 3)".
    Tier 0 (the logged-in character) still comes first.
  v2.6.1 (2026-09-26) - GardenHelper v2.8.0 runs inv inside //gh full
    (Books -> garden -> inv -> RoE -> memory). When its last line says
    "Full Mog Garden pass complete (inventory done).", MuleLogger skips
    its own //gh inv auto for that mule (still runs it when the pass was
    skipped or GH's inventory_after_full is off). pass_timeout_seconds
    900 -> 1500 to cover the inv run inside the pass.
  v2.7.0 (2026-09-26) - Character-select navigation (//ml smart, //ml rec)
    uses Left/Right too (Mark: "pressing right from Shadowhammer goes to
    BoneVF, or pressing left from SeedsVF goes to SmithVF"). The list is
    two columns of 8; Right/Left jump straight across, Up/Down still wrap
    through the whole list. Shortest path by breadth-first search, e.g.
    Shadowhammer -> Cookvf is now 2x Down, Right (was 6x Up), Seedsvf ->
    Smithvf is Left (was 8x Up/Down); Up/Down alone is kept when shorter
    (Fishvf -> Craftvf 3x Up). Longest jump is now 4 presses (was 8).
    New config char_select_column_rows = 8 (0 = Up/Down only).
    down_key_delay paces Left/Right presses too. The log line now reads
    e.g. "Character select: 2x Down, Right to Cookvf."
  v2.8.0 (2026-09-27) - Furrow logins by the LATEST furrow (Mark: don't
    log in to harvest furrow 1 while furrow 2 is still growing). A
    character's furrow ETA (Tier 1 / Tier 4, //ml status H@) is now when
    its last unlocked furrow is ready, worked out from GardenHelper's
    per-furrow harvest times on every read - so older saved ETAs (the
    soonest furrow) are corrected at once. Empty / unknown furrow =
    READY; furrows more than that character's harvest_time apart fall
    back to the soonest. Pairs with GardenHelper v2.10.0.
  v2.8.1 (2026-09-27) - Wrong character selected (Mark). Two causes in
    the chat logs, neither the Left/Right navigation itself (every other
    jump since v2.7.0 landed right):
    - //ml rec (Woodvf 9/26 18:25, 9/27 15:38): GardenHelper's rec gave
      up on the Delivery Box, the box opened late, the game refused
      /logout ("You cannot use that command while checking your delivery
      box.") and the Down/Enter/Enter went into the box (took an item)
      instead of character select. logout_current_character now waits
      until the character has actually logged out
      (logout_confirm_timeout_seconds 20, + the unusual-zone extra). A
      refused /logout gets Escape x logout_escape_presses (3) and
      /logout again (logout_retries 2); never logged out = error + stop,
      no keys sent.
    - //ml smart Goldvf -> Clothvf logged into Goldvf again (9/27 06:22,
      09:47): the single Down (and the first Enter) was sent before
      character select took input, and the Enter retry then confirmed
      the character still under the cursor. post_logout_wait_seconds
      (15) now counts from the actual logout, not from typing /logout.
    Pairs with GardenHelper v2.10.1 (inv.lua v4.4.2: a late-opening
    Delivery Box is closed).
  v2.9.0 (2026-09-27) - //ml status has an assistants column after
    books: |A1 y| = 1 assistant recruited, contracts checked today (e =
    error on the last check, e.g. not enough gil; n = not checked today).
    Read from GardenHelper's settings.xml (employ_count,
    employ_checked_date, employ_error). //gh duecheck now also reports
    employment work, so a character with a contract to extend or an
    unlock item to trade gets a //gh full. Pairs with GardenHelper
    v2.11.0 (employment.lua).
  v2.10.0 (2026-09-27) - //ml extend [days=30]: logs into every
    character with a garden assistant under that many contract days (or
    never read) and runs ONLY //gh emp extend there (GardenHelper v2.13.0):
    the menus open up to the weeks box, you type 9 + Enter for each
    assistant, it finishes; then the next character. //ml status A column
    gets x = an assistant under extend_min_days (30) - the same cutoff as
    //ml extend. New: extend_min_days (30), extend_timeout_seconds
    (1800).
  v2.11.0 (2026-09-27) - //ml status rows end with the character's gil
    before the name: |1.3M|Woodvf (450K under a million, ? = not read
    yet). Saved per character at login, every status-file check (60s)
    and just before /logout; shown from the last save. No total.
  v2.12.0 (2026-09-27) - //ml cash (Mark): Shadowhammer (cash_from) mails
    1M (cash_amount) gil to every character under 1M (cash_threshold),
    lowest saved gil first, one at a time: log into Shadowhammer,
    //gh gil <name> 1000000, log into that character, //gh rec force,
    check its gil went up, back to Shadowhammer for the next.
    Shadowhammer keeps 5M (cash_reserve) - the run stops before going
    under it. Gil never read (?), skip_characters and receive_mail =
    false are skipped. One send per character per run; any failed send
    or receive stops the run. Stays on the last receiver. New config:
    cash_from, cash_amount, cash_threshold, cash_reserve,
    cash_timeout_seconds (120). Needs GardenHelper v2.15.0 (//gh gil).
  v2.13.0 (2026-09-28) - //ml smart Tier 7 = //ml cash (Mark: tested
    live, add it to smart as the last tier). Only when nothing else is
    due now (after Tier 6 mail, before waiting): the character with the
    least gil under cash_threshold gets cash_amount - log into
    cash_from, //gh gil, log into the receiver, //gh rec force, check
    the gil arrived. One character per visit, then smart picks again
    (next one = Tier 7 again, back through Shadowhammer). No garden
    pass on either login. Not picked when cash_from's saved gil can't
    cover a send + cash_reserve (or was never read). Each character at
    most once per garden day; a failed or reserve-stopped Tier 7 turns
    Tier 7 off until the next reset (smart keeps running). New config
    smart_cash (true). //ml cash and Tier 7 share CASH.send_one.
  v2.13.1 (2026-09-28) - //ml status rows line up again (Mark: READY
    rows were shorter than the dated ones, so every column after the
    furrow field shifted). The furrow field is padded to a fixed width
    (19) whether it shows a harvest time, READY, unknown, U or S, and
    the month/day part of the time is padded to 5 so 9/5, 9/28 and
    10/28 all take the same room. Display only - saved data unchanged.
  v2.13.2 (2026-09-28) - //ml status: characters with no garden rank
    for vein, pond, grove or net now show rank 0 (|V0 u|P0 u|G0 u|N0 u)
    instead of a blank, so their columns line up with ranked rows.
    Furrow field unchanged (F U). Display only - saved data unchanged.
  v2.13.3 (2026-09-28) - Cursor misses (Mark: //ml smart logged into
    Genpopvf 3x in a row ~5:30am and stopped). The chat logs showed one
    character-select key dropped on each bad jump (Woodvf -> Fishvf got
    Fishvfi, Clothvf -> Bonevf got Leathervf, Bonevf -> Seedsvf got
    Genpopvf, then Genpopvf -> Seedsvf (1x Down) got Genpopvf twice) -
    most likely the first key sent before the character list took input
    on a busy server (JP prime time; Green Thumb Moogle target errors and
    "Unity chat full" at the same time). The repeat-login guard stopped
    it as designed.
    - post_logout_wait_seconds 15 -> 20 (Mark).
    - Each cursor miss (landed on a different character than the one
      navigated to) adds cursor_miss_extra_wait_seconds (5) to the
      post-logout wait until the addon is reloaded, capped at
      cursor_miss_max_logout_wait_seconds (40). Logged as "cursor miss
      N/4 - expected X, landed on Y ... Post-logout wait 20s -> 25s".
    - //ml smart: a miss no longer runs a pass on the wrong character
      unless smart would pick that character right now anyway; otherwise
      it logs straight back out and tries the target again.
    - //ml rec / cash / extend: a miss retries instead of stopping
      (shared login_to_character, replacing three copies of the login
      check).
    - max_consecutive_cursor_misses (4) in a row = stop. The repeat-login
      guard is unchanged.
    Backup: backup/MuleLogger v2.13.2 2026-09-28.lua, CHANGELOG / README
    v2.13.2 2026-09-28.md.
  v2.14.0 (2026-09-28) - //ml humus (Mark): Woodvf (humus_from) shares
    out its Rich Humus (humus_item) evenly. Every copy it holds (main
    inventory + safe / storage / locker / satchel / sack / case) divided
    by the number of characters - the sender counts - rounded down: 100
    over 16 = 6 each, 350 = 21 each; Woodvf keeps its own share plus the
    remainder. skip_characters / receive_mail = false are left out.
    Rounds: log into Woodvf, //gh mailitem fills the outbox (8 slots)
    one character at a time - all of its stacks, then the next; the last
    one can be partial. Then log into only the characters whose FULL
    share is in the box, //gh rec force, check it arrived, back to Woodvf
    - part-sent characters are finished first. Until every share is sent
    and received. A character whose rec leaves some behind is dropped
    from the run (reported). A share bigger than the whole outbox is
    received in parts. Stays on the last receiver. New config:
    humus_from, humus_item, humus_timeout_seconds (300). Needs
    GardenHelper v2.16.0 (//gh mailitem).
    Backup: backup/MuleLogger v2.13.3 2026-09-28.lua, CHANGELOG / README
    v2.13.3 2026-09-28.md.
  v2.15.0 (2026-09-28) - //ml humus restart-safe + furrow switch (Mark):
    - The share is no longer Woodvf's count / characters (a restart after
      an error re-divided what was left and started over). Now every
      character's count is looked up first: Woodvf live, the others from
      findAll's saved inventories (addons/findAll/data/<Name>.lua) plus
      Rich Humus still in their Delivery Box (Mail.lua). Target = all of
      it / characters, rounded down; anyone already over it is left
      alone and the target is worked out again without them. Each
      character is sent only what it is short, so a restart carries on
      where it stopped - what was received or is still in the box counts.
    - After every receive (and after each Woodvf outbox fill) it runs
      //findall so findAll's saved inventory is current for the next run.
      No findAll file for a character = counted as 0 (warned).
    - furrow = false in characters.lua = left out (and not counted), like
      skip_characters / receive_mail = false.
    - Rich Humus already in a box is received even when nothing is left
      to send; a character dropped after a bad rec is no longer retried
      every round.
    Backup: backup/MuleLogger v2.14.0 2026-09-28.lua, CHANGELOG / README
    v2.14.0 2026-09-28.md.
  v2.16.0 (2026-09-28) - //ml humus weighted shares (Mark):
    - Targets are no longer equal. Weight = furrows / 3 (each missing
      furrow = 1/3 less: 3 = 1, 2 = 2/3, 1 = 1/3) x seed speed from the
      character's characters.lua harvest_time (1h or less = x4, 6h or
      more = x1, straight line in between). Target = everything /
      sum of weights x own weight, rounded down; the sender is weighted
      too and keeps the rest. A character already over its target is
      left alone and the rest worked out again.
    - Furrow count from GardenHelper's data/settings.xml (furrow_N_state
      not not_found); none saved = 3 assumed, with a warning.
    - The run logs every target with its weight (e.g. "Fishvf 20 (3F 1h
      x4)").
    - New config: humus_fast_seed_hours (1), humus_slow_seed_hours (6),
      humus_fast_seed_multiplier (4).
    Backup: backup/MuleLogger v2.15.0 2026-09-28.lua, CHANGELOG / README
    v2.15.0 2026-09-28.md.
  v2.17.0 (2026-09-29) - //ml humus <amount> (Mark):
    - //ml humus 12: Woodvf (humus_from) sends exactly 12 Rich Humus
      MORE to every character (on top of what they have). Same
      characters left out as //ml humus (skip_characters, receive_mail =
      false, furrow = false); Woodvf is the source, not a receiver. No
      weights. Same rounds: fill the outbox one character at a time, log
      into the characters whose whole amount is in the box for //gh rec
      force + //findall, back to Woodvf.
    - Restart-safe: what went into the outbox per character is saved to
      data/humus_give.lua after every fill, so //ml humus 12 again after
      an error or //ml stop only sends what is missing (and receives
      what is still in a box). Deleted when everyone has had all 12 sent
      and received; the next //ml humus 12 is then a new gift.
    - Not enough for everyone: sends what it can in character_order and
      lists who is short; the file is kept, so //ml humus 12 later (once
      Woodvf has more) finishes them. //ml humus reset drops an
      unfinished one; a different amount is refused while one is saved.
    - //ml humus with no amount is unchanged (weighted even-out).
    Backup: backup/MuleLogger v2.16.0 2026-09-29.lua, CHANGELOG / README
    v2.16.0 2026-09-29.md.
  v2.18.0 (2026-09-29) - //ml login (Mark):
    - //ml login: start logged into any character. From the next one
      down character_order (wrapping, the logged-in one last) it logs
      into every character WITHOUT today's daily login (//ml status L
      column not D - since the Japanese-midnight reset), runs //gh roe
      auto there (RoE objectives + Unity chat line; GardenHelper's
      set_roe / unity_chat switches and chat limit apply), then logs out
      to the next. No garden pass, inventory, mail or anything else.
      The logged-in character, if it is still missing today's login
      (on since before the reset), is logged out and back in at the end.
      Stays logged in on the last one.
    - login_to_character takes relog (log out and back into the same
      character).
    Backup: backup/MuleLogger v2.17.0 2026-09-29.lua, CHANGELOG / README
    v2.17.0 2026-09-29.md.
  v2.19.0 (2026-09-30) - Logout slowdown (Mark: "taking longer and longer
    to logout of characters"):
    - Logs 9/25-9/30: each switch (/logout -> next login) creeps from
      ~40s after a fresh client start to ~50s four hours later; then a
      character-select key is dropped (cursor miss, 9/29 21:01 Genpopvf,
      9/30 06:20 Fishvfi). The miss logged straight back out ~10s after
      login, the game answered "You cannot use that command at this
      time." (still loading), Escape x3 + 2 retries were used up in ~10s
      and //ml smart stopped.
    - Slowdown guard: every logout (/logout -> logged out) and login
      (YES -> logged in) is timed; the fastest of each since load is the
      baseline, and (average of the last 3 - baseline) x
      slowdown_wait_factor (2) is added to the post-logout wait, capped
      by max_post_logout_wait_seconds (60). Logged after each logout:
      "Logged out in 2.5s (fastest 2.0s), last login 12s (fastest 10s) -
      waiting 24s before character select (incl. +4s slowdown)."
    - /logout never sooner than logout_min_seconds_after_login (30) after
      a login / zone-in.
    - "at this time" refusals: no Escape; /logout again every
      logout_not_ready_retry_seconds (5) for up to
      logout_not_ready_max_seconds (90), not counted in logout_retries.
      Menu refusals (Delivery Box etc.) unchanged.
    Backup: backup/MuleLogger v2.18.0 2026-09-30.lua, CHANGELOG / README
    v2.18.0 2026-09-30.md.
  v2.20.0 (2026-09-30) - Seed errors (Mark; needs GardenHelper v2.17.0):
    GardenHelper now takes a missing seed out of the other bags; seed in
    no bag = furrow_seed_error saved for that character. Such a
    character's furrows never count as due (//ml smart won't log in for
    them), //ml status F shows "E NO SEED" plus an error line.
    //ml furrow recheck: clears the error for every character that has
    one, logs into each (from the logged-in one down the list) and runs
    the normal pass (//gh full); still no seed = error again (listed at
    the end). Stays on the last one.
    Backup: backup/MuleLogger v2.19.0 2026-09-30.lua, CHANGELOG / README
    v2.19.0 2026-09-30.md.
  v2.21.0 (2026-09-30) - //ml arbor (Mark):
    - //ml arbor: counts the Arborfruit Seed (arbor_item) of every
      character whose characters.lua seed is Arborfruit Seed (its
      override, else defaults.seed) and evens it out so highest - lowest
      is at most arbor_spread (5). Characters planting anything else are
      not counted or touched. skip_characters, receive_mail = false,
      furrow = false and characters with no findAll file are left out.
    - Counts: findAll's saved inventories (same bags as //ml humus; the
      logged-in character live) + what is waiting in each Delivery Box.
    - Moves as little as it can: of the bands arbor_spread wide that fit
      the total, the one that changes the fewest characters (then moves
      the fewest seeds) is used. Over the band = gives down to its top,
      under = gets up to its bottom, inside = left alone unless the total
      needs one more / less somewhere.
    - Rounds: log into each giver (logged-in one first; //gh rec force
      first if it has some in its own box), //gh mailitem to the takers
      still short, //findall; then each taker, //gh rec force, //findall.
      A full outbox carries on next round. Recounted every run, so a
      restart just plans again. Stays on the last one.
    - New config: arbor_item, arbor_spread, arbor_timeout_seconds.
    Backup: backup/MuleLogger v2.20.0 2026-09-30.lua, CHANGELOG / README
    v2.20.0 2026-09-30.md.
  v2.22.0 (2026-09-30) - //ml smart Tier 8 = //ml arbor (Mark):
    - New last tier: when nothing else is due (Tiers 0-7) and the
      Arborfruit Seed spread between the characters planting it is over
      arbor_spread, //ml smart runs the whole //ml arbor (givers send,
      takers receive; no garden passes), then carries on as usual.
    - The check reads findAll's files, so it runs at most every
      smart_arbor_check_seconds (300), and again right after a Tier 8.
    - A Tier 8 that fails or ends short (a send / rec error, nothing
      moving, someone still short or something left in a box) turns
      Tier 8 off until the next reset (//ml arbor by hand still works).
    - ARBOR.prepare (counts + plan, quiet for the check), ARBOR.smart_pick;
      ARBOR.run(smart) leaves //ml smart running and returns done / none
      / stopped / failed.
    - New config: smart_arbor (true), smart_arbor_check_seconds (300).
    Backup: backup/MuleLogger v2.21.0 2026-09-30.lua, CHANGELOG / README
    v2.21.0 2026-09-30.md.
  v2.23.0 (2026-09-30) - //ml status Ar column (Mark):
    - New column before gil: Arborfruit Seed (arbor_item) held, e.g.
      |Ar 24 |, "+N" when more is waiting in its Delivery Box (|Ar 20+5|),
      ? = no findAll file yet. Logged-in character counted live, others
      from findAll's files (same bags as //ml arbor). Shown for every
      character, planting it or not. Also in ML_Status.lua's rows.
    - The bag / findAll / Delivery Box counts moved out of HUMUS into
      local helpers ahead of the status report (bag_item_count,
      findall_item_count, box_item_counts); HUMUS.count / findall_count
      / in_box now point at them - no change for //ml humus or arbor.
    Backup: backup/MuleLogger v2.22.0 2026-09-30.lua, CHANGELOG / README
    v2.22.0 2026-09-30.md.
  v2.23.1 (2026-09-30) - login arrival wait for cash / rec / etc. (Mark):
    - //ml cash (and //ml smart Tier 7) opened the Delivery Box ~15s after
      logging into the receiver (BOneVF), before the garden had loaded.
      login_to_character - shared by //ml cash, rec, extend, humus, arbor,
      login and furrow recheck - now does the standard arrival wait first:
      until arrival_wait_seconds (30) after selecting the character, then
      in the Mog Garden polls for the Green Thumb Moogle (up to
      login_wait_seconds - zone_check_wait_seconds), exactly like a garden
      pass. mail_sweep_settle_seconds (5) still follows.
    Backup: backup/MuleLogger v2.23.0 2026-09-30.lua, CHANGELOG / README
    v2.23.0 2026-09-30.md.
  v2.24.0 (2026-10-01) - //ml coalition (Mark):
    - //ml coalition: Shadowhammer (coalition_from) mails 1
      (coalition_amount) Coalition Humus (coalition_item) to every other
      character in character_order. //ml coalition <n> sends n each.
      Left out: skip_characters / receive_mail = false only - furrow =
      false characters get one too.
    - Same engine as //ml humus <n>: HUMUS.give now takes a spec (sender,
      item, progress file, command name, furrow filter); HUMUS.spec() is
      the Rich Humus one, HUMUS.coalition_spec() the new one. Fills the
      outbox (8 slots, so 8 characters per round), logs into each
      receiver for //gh rec force + //findall, back to Shadowhammer.
      Progress saved to data/coalition_give.lua after every fill, so a
      restart never sends twice; deleted when everyone has received.
      //ml coalition reset drops an unfinished one. //ml humus unchanged.
    - New config: coalition_from, coalition_item, coalition_amount (1),
      coalition_timeout_seconds (300).
    Backup: backup/MuleLogger v2.23.1 2026-10-01.lua, CHANGELOG / README
    v2.23.1 2026-10-01.md.
  v2.25.0 (2026-10-01) - renames + Delivery Box relog (Mark):
    - //ml humus is now //ml rich humus (also <amount> / reset), and
      //ml coalition is now //ml coalition humus (also <amount> / reset).
      The old names only print the new one. Log prefixes follow: "Rich
      Humus:" / "Coalition Humus:". Config keys and data files unchanged
      (humus_* / coalition_*, data/humus_give.lua, data/coalition_give.lua).
    - First //ml coalition run (Shadowhammer 12:51) failed: it was started
      43s after walking into the Mog Garden from Port San d'Oria (not a
      login); the Green Thumb Moogle could not be targeted for 60s and the
      Delivery Box (send) never answered 3 tries. Every working humus run
      had a fresh login. Now an outbox fill (HUMUS.fill) that answers
      FAILED with nothing sent logs the sender out and back in once per
      run, then tries again - the log line shows the player status and
      zone when it happens.
    Backup: backup/MuleLogger v2.24.0 2026-10-01.lua, CHANGELOG / README
    v2.24.0 2026-10-01.md.
  v2.26.0 (2026-10-01) - Garden-loaded check everywhere (Mark):
    - "Garden is loaded" is now GardenHelper's //gh loaded (needs
      GardenHelper v2.18.0): the normal arrival wait, then settarget the
      Green Thumb Moogle, hold 1s, Escape, settarget again right away,
      hold 1s. Every MuleLogger login into the Mog Garden (garden passes,
      smart, rec, cash, extend, humus, arbor, login) asks for it after
      the moogle shows up, instead of only checking he exists.
    - //ml rich humus and //ml coalition humus check it before EVERY
      outbox fill, also when started on the sender right after walking
      in. Not loaded = one relog of the sender per run, checked again;
      still not loaded = stop, nothing sent. New config
      garden_loaded_timeout_seconds (420).
    - Mailbox: //gh mailitem (humus) opens the Delivery Box exactly like
      //gh send, //gh rec and //gh gil (same Open packet, retries and
      Close). The 13:09-13:19 failures hit //ml rec on Woodvf and Smithvf
      too, so they were not humus-specific; GardenHelper's inv.lua v4.9.0
      now logs whether the box answered or stayed silent.
    Backup: backup/MuleLogger v2.25.0 2026-10-01.lua, CHANGELOG / README
    v2.25.0 2026-10-01.md.
  v2.27.0 (2026-10-01) - Count first, then top up (Mark):
    - //ml coalition humus [n] and //ml rich humus <n> now check how many
      of the item every receiver already has BEFORE planning the sends:
      findAll's saved inventory (live for the logged-in character) + what
      is already waiting in its Delivery Box (Mail.lua). n is now the
      amount each should END UP with: a character is sent n - has - box,
      and one that already has n is left alone (listed as such). The plan
      line shows everyone's count ("Cookvf 3", "Bonevf 0+1 box").
    - No findAll file for a character = counted as 0 (warned), like
      //ml rich humus.
    - Restarts are safe from the counts alone, so the progress files
      data/humus_give.lua / data/coalition_give.lua are no longer used; a
      leftover one is removed at the start of the run. "... reset" only
      removes a leftover file now. The "different amount while one is
      unfinished" refusal is gone.
    - The end line lists who is still short (has + box under n).
    - //ml rich humus without an amount (weighted share-out) unchanged.
    Backup: backup/MuleLogger v2.26.0 2026-10-01.lua, CHANGELOG / README
    v2.26.0 2026-10-01.md.
  v2.28.0 (2026-10-01) - //ml smart Tier 9: send waiting mail (Mark):
    - New last tier, below Tier 8 (arbor): when nothing else is due, a
      character holding items its //gh send would mail out (ItemTable.lua
      action "send", or "save" over min_save with a mail_to; main
      inventory only unless PullFromBags = true; at least min_mail, full
      stacks when min_mail is the stack size) is logged into for
      //gh inv send auto ONLY (no garden pass), then //findall. Read from
      findAll's saved inventories (live bags for the logged-in one), so
      no login just to look. The logged-in character first, then the one
      with the most items to send.
    - The receivers then show up as Tier 6 (tracked mail) as usual.
    - Skipped with mail_dry_run, skip_characters or characters.lua
      send_mail = false. A visit that leaves the same items behind is not
      repeated for that character until its items change or the reset.
    - New config smart_send (true) and smart_send_check_seconds (300).
    - Receiving: no new tier - Tier 6 already logs in for tracked mail
      (what plain //ml rec does). Untracked mail (//ml rec force) can't be
      seen without logging in, so it stays manual.
    - Cursor miss: a Tier 7/8/9 pick on the wrong character no longer
      runs a garden pass there; it logs back out and re-picks.
    Backup: backup/MuleLogger v2.27.0 2026-10-01.lua, CHANGELOG / README
    v2.27.0 2026-10-01.md.
  v2.29.0 (2026-10-03) - //ml smart Tier 10: Rich Humus shared equally
    (Mark):
    - New last tier, below Tier 9 (send): when nothing else is due and
      anyone is short of an equal share of humus_item (Rich Humus), the
      whole even-out runs. EQUAL shares - no furrow / seed weights.
    - Who: humus_from (Woodvf) always, plus everyone //ml rich humus
      sends to (skip_characters, receive_mail = false, furrow = false
      and no findAll file left out).
    - Anyone over gives, not only Woodvf: the //ml arbor machinery
      (ARBOR.prepare / plan / run now take a spec - ARBOR.arbor_spec,
      ARBOR.humus_spec). Goal highest - lowest at most smart_humus_spread
      (1 = everyone the same, the remainder one each), moving as little
      as it can. findAll + Delivery Box counts.
    - By hand: //ml rich humus even. //ml rich humus (weighted) and
      //ml rich humus <n> are unchanged - but Tier 10 will even out a
      weighted share-out again the next time smart runs.
    - A Tier 10 run that fails or ends short turns Tier 10 off until the
      reset. New config smart_humus (true), smart_humus_spread (1),
      smart_humus_check_seconds (300).
    Backup: backup/MuleLogger v2.28.0 2026-10-03.lua, CHANGELOG / README
    v2.28.0 2026-10-03.md.
  v2.30.0 (2026-10-03) - //ml smart Tier 7 tops everyone off (Mark):
    - Removed the once-per-garden-day limit: Tier 7 is picked whenever
      anyone is under cash_threshold and nothing above it is due (it
      sat idle overnight with Bonevf at 1.0M because Bonevf had already
      had its one send that day).
    - A Tier 7 runs the whole round (CASH.top_up_all, shared with
      //ml cash): everyone under cash_threshold, lowest first, until
      nobody is left under it.
    - Each send is now enough to reach cash_threshold in one go, never
      less than cash_amount (CASH.amount_for) - e.g. 1.0M gets 2.0M,
      2.9M still gets 1M. //ml cash by hand does the same.
    - Unchanged: cash_reserve (5M) is kept; a failed / reserve-stopped
      Tier 7 turns it off until the reset; smart_cash = false turns it off.
    Backup: backup/MuleLogger v2.29.0 2026-10-03.lua, CHANGELOG / README
    v2.29.0 2026-10-03.md.
  v2.31.0 (2026-10-03) - Garden must be loaded first, always (Mark):
    //ml extend went ahead before the garden had loaded.
    - Every login into the Mog Garden (extend, cash, rec, rich /
      coalition humus, arbor, login, smart, the mule rotation) waits for
      the Green Thumb Moogle 2x check (//gh loaded). Never "proceeding
      anyway" any more.
    - login_to_character: zone read again after the arrival wait; not
      loaded = one more check, then one relog, then stop.
    - //ml extend already on the character: the 2x check first too
      (one relog if it fails).
    - Garden pass: not loaded = one more check, then that character is
      skipped (skipped_not_loaded - nothing run, no RoE / inventory).
      Also when already logged in with no wait time left.
    - GardenHelper refusing a command (GardenLoadedResult: FAILED, needs
      GardenHelper v2.22.0) ends the wait for its answer straight away.
    Backup: backup/MuleLogger v2.30.0 2026-10-03.lua, CHANGELOG v2.30.0
    2026-10-03.md.
  v2.31.1 (2026-10-03) - //ml cash mails whole 1M amounts (Mark):
    //ml cash / Tier 7 failed on Bonevf twice: GardenHelper's Set was
    refused (result BB) for 1,990,076 gil. Every gil mail that ever went
    through was exactly 1,000,000.
    - CASH.amount_for rounds the top-up UP to whole cash_amounts (at
      most 8 = one outbox): 1.0M gets 2 x 1M, 2.9M gets 1 x 1M.
    - CASH.send_one: one //gh gil <name> <cash_amount> per mail, all
      before logging into the receiver. If a later mail fails, the
      receiver still takes what went, then the run stops as failed.
    - Reserve check covers the whole total, as before.
    Backup: backup/MuleLogger v2.31.0 2026-10-03.lua, CHANGELOG v2.31.0
    2026-10-03.md.
  v2.32.0 (2026-10-03) - //ml extend lines every assistant up (Mark):
    instead of always asking for 9 weeks, it first finds the longest
    contract on any character (the target), then works out the weeks
    each assistant needs to end within 7 days of it (never past it).
    - Only characters with an assistant more than 7 days short (or
      never read) are visited; the plan is logged up front, e.g.
      "Woodvf: Kuyin 12d +6w, Susuroon 55d ok".
    - Sends //gh emp extend <days> target <target> auto (needs
      GardenHelper v2.23.0): you are told the number to type for each
      assistant; a wrong number is backed out before paying.
    - Longest contract under extend_min_days (30): it gets 9 weeks and
      longest + 63 becomes the target.
    - No contract read anywhere yet: the old way (type 9).
    Backup: backup/MuleLogger v2.31.1 2026-10-03.lua, CHANGELOG v2.31.1
    2026-10-03.md.
  v2.33.0 (2026-10-04) - //ml rich humus no longer starts on Woodvf (Mark):
    it counts everyone's Rich Humus first and only moves what is needed.
    - Counts: findAll + Delivery Box for everyone (the logged-in
      character live); no findAll file = 0 (warned), as before.
    - Shared by the same weights (furrows / 3 x seed speed) between
      humus_from (Woodvf, always counted) and everyone it sent to
      (skip_characters / receive_mail off / furrow off left out).
    - Only characters more than humus_tolerance (new, 1) off their
      share move, back to within it. Anyone over gives - not only
      Woodvf - and Woodvf is only visited if it has to give or take.
    - Same engine as //ml arbor / rich humus even (ARBOR.run with the
      new ARBOR.rich_spec; per-character bounds via ARBOR.fit /
      ARBOR.weighted_plan). Old Woodvf-only HUMUS.run removed.
    - //ml rich humus <n>, even, reset and coalition humus unchanged.
    Backup: backup/MuleLogger v2.32.0 2026-10-04.lua, CHANGELOG / README
    v2.32.0 2026-10-04.md.
  v2.34.0 (2026-10-05) - //ml smart Tier 9 (send) reads GardenHelper's
    per-character ItemTable.lua override lines (GH inv.lua v4.12.0):
    ["4304:FishVFi"] = {...} replaces the [4304] line for FishVFi only
    (fields it leaves out come from the [4304] line), so Tier 9 predicts
    exactly what //gh send will mail on each character.
    Backup: backup/MuleLogger v2.33.0 2026-10-05.lua.
  v2.35.0 (2026-10-05) - smart Tier 9 knows ItemTable mail_cap (notes in
    CHANGELOG.md).
  v2.36.0 (2026-10-09) - Shining Stars column (Mark): //ml status rows
    (and ML_Status.lua) show each character's Shining Stars right after
    the M column, right-aligned to 3 digits: |M n|S 125| / |M n|S  25|.
    Read from GardenHelper v2.25.0's shining_stars (saved when the GPS
    crystal line shows on the first login / garden visit of the day);
    ? = not seen yet. Key and help text updated.
    Backup: backup/MuleLogger v2.35.0 2026-10-09.lua.
  v2.37.0 (2026-10-09) - Storage column (Mark): //ml status rows (and
    ML_Status.lua) show each character's Storage bag size right after
    the S column, right-aligned to 2 digits: |Str80| / |Str 5| /
    |Str 0|. Read from GardenHelper v2.26.0's storage_slots (read on
    login / zone change / //gh status); ? = not read yet. Key and help
    text updated. Backup: backup/MuleLogger v2.36.0 2026-10-09.lua.
  v2.37.1 (2026-10-11) - No SetTarget needed (Mark): MuleLogger never
    targeted anything itself - all targeting is GardenHelper's, which
    has it built in from v2.27.0. Load SetTarget no longer required
    for //ml runs; README Requirements say so. Comments only, no
    behaviour change. Backup: backup/MuleLogger v2.37.0 2026-10-11.lua.
  v2.38.0 (2026-10-12) - 10s longer wait after logout (Mark): wait an
    extra 10s after logging out before the first character-select key.
    post_logout_wait_seconds 20 -> 30; cursor_miss_max_logout_wait_seconds
    40 -> 50 and max_post_logout_wait_seconds 60 -> 70, so the caps keep
    the same headroom and the extra 10s is never swallowed by them.
    Applies to every switch (start, smart, rec, cash, extend, login,
    humus...) - they all go through logout_current_character().
    Backup: backup/MuleLogger v2.37.1 2026-10-12.lua.
  v2.39.0 (2026-10-21) - Kitron Macaron column (Mark): //ml status rows
    (and ML_Status.lua) show each character's Kitron Macarons (all item
    bags added up) right after the Str column, right-aligned to 2
    digits: |Str80|KM14| / |KM 5| / |KM 0|. Read from GardenHelper
    v2.28.0's kitron_macarons; ? = not counted yet (character needs a
    login with GH v2.28.0 loaded). Key and help text updated.
    Backup: backup/MuleLogger v2.38.0 2026-10-21.lua.
  v2.40.0 (2026-10-23) - //ml smart Tier 11: plant again when the seed
    is back (Mark): a character with a GardenHelper seed error
    (//ml status F "E NO SEED") whose seed has turned up since gets
    the error cleared and a pass, so its furrows are planted again -
    no //ml furrow recheck needed.
    - Seed = the one named in the error ("No <seed> in any bag"), else
      its characters.lua seed. Counted in its bags (findAll's file,
      live for the logged-in character) and its Delivery Box (tracked
      mail Tier 6 could receive).
    - Checked right after Tier 1 (furrows ready); the logged-in
      character first, then character_order.
    - In the bags: clear the error, log in, pass (//gh full).
    - Only in the Delivery Box: log in, pass, receive the mail
      (//gh inv rec auto if it isn't in the bags yet), clear the error,
      second pass to plant.
    - Then //findall. Error still there = not picked again until its
      seed count changes or the reset (no loop).
    - New config smart_seed (true). //ml status: the seed error line
      and ML_Status.lua note add "but <seed> is back (...), //ml smart
      Tier 11 replants". //ml help mentions Tier 11.
    Backup: backup/MuleLogger v2.39.0 2026-10-23.lua (plus CHANGELOG /
    README v2.39.0 2026-10-23.md).
  v2.40.1 (2026-10-24) - Tier 11 shows as due (Mark: E NO SEED rows with
    the seed in their bags looked stuck). Cause of the report: the
    //ml smart run that day was still the v2.39.0 MuleLogger loaded in
    game (v2.40.0 was only loaded at 16:22, after the run) - Tier 11
    itself is unchanged. Fixed on the status side: a seed-error
    character whose seed is back now counts as "need processing" /
    visit_now (ML_Status.lua) with "Furrows (seed back - Tier 11
    replants)" in its left list, and in //ml smart's [N] queued count.
    Backup: backup/MuleLogger v2.40.0 2026-10-24.lua.
  v2.41.0 (2026-10-26) - //ml eph and //ml smart Tier 12: Ephemeral
    Moogle crystals to the crafters (Mark). The mules that don't craft
    (new config eph_donors: Goldvf, Fishvf, Fishvfi, Cookvf, Genpopvf,
    Seedsvf, Gearvf, Craftvf, Foodvf) send the crystals saved at their
    Ephemeral Moogle to the crafters (eph_crafters: Shadowhammer,
    Woodvf, Smithvf, Clothvf, Leathervf, Bonevf, Alchemyvf) in full
    stacks of clusters only - 144 crystals = 12 clusters at a time.
    Each stack goes to the crafter with the fewest of that element:
    running total = bags (findAll; crystals + 12 per cluster) + its own
    moogle stock + Delivery Box, kept in data/eph_crystals.lua with
    what has been sent so far and a log. A donor visit: log in,
    //gh ephstock, //gh ephwithdraw <element> <stacks> (up to
    eph_stacks_per_trip), //gh mailitem <cluster> name:12 ...;
    outbox full / a failed send = the rest is traded back and waits.
    New //ml eph (every donor) and //ml eph status (totals, no
    logins). //ml smart Tier 12 (very last, smart_eph): one donor per
    visit, the logged-in one first; a donor whose visit left its stock
    unchanged waits for a change or the reset; a failed withdrawal
    turns Tier 12 off until the reset. Needs GardenHelper v2.29.0
    (Ephemeral Moogle stock + //gh ephwithdraw). Backup:
    backup/MuleLogger v2.40.1 2026-10-26.lua (plus CHANGELOG / README
    v2.40.1 2026-10-26.md).
  v2.41.1 (2026-11-03) - GardenHelper's item table file now comes from
    its characters.lua item_table (GardenHelper v2.31.0; Mark's is
    ItemTable_Shadowhammer.lua, the shipped ItemTable.lua is clean);
    //ml status (I / M columns), Tier 6 and the send checks read that
    file instead of always ItemTable.lua. Backup:
    backup/MuleLogger v2.41.0 2026-11-03.lua.
  v2.42.0 (2026-12-01) - Faster garden-loaded wait (Mark: ~60s after each
    login was too long): arrival_wait_seconds 30 -> 0. MuleLogger now
    polls for the Green Thumb Moogle right after the zone check and asks
    //gh loaded at once; GardenHelper v2.36.0 answers when its zone-in
    packet check passes (falls back to its old 45s wait + moogle check
    when it can't tell). Backup: backup/MuleLogger v2.41.1 2026-12-01.lua.
  v2.43.0 (2026-12-01) - Character select (Mark: switching takes so
    long - can ML see when the screen is ready / where the cursor is?).
    Windower gives addons no packets and no cursor position on that
    screen, but the 'prerender' event fires every frame there: loading =
    frame stalls, drawn = steady frames. Every logout now logs when the
    frames became steady ("Character select: frames steady at Ns").
    charselect_use_frames (off for now) lets the first key go once they
    have been steady charselect_steady_seconds (4s, not before 10s, never
    later than the normal wait) - turn it on once the measured times
    look right. Backup: backup/MuleLogger v2.42.0 2026-12-01.lua.
  v2.44.0 (2026-12-01) - Character-select probe (Mark: any better way to
    tell the screen is ready?). The v2.43.0 frame check never saw a stall
    (every logout: "steady at 0.0s, 0 stalls"), so frame stalls are not
    the signal. Each logout now appends to data/charselect.log: frames per
    second and the slowest frame (ms) for every second of the wait, plus
    every Windower get_info() field (and player) that changed and when.
    One or two logouts of that file show which value moves when the
    character list is ready; then ML can wait on it. Measuring only
    (charselect_probe = true; the 30s wait is unchanged). Backup:
    backup/MuleLogger v2.43.0 2026-12-01.lua.
  v2.45.0 (2026-12-01) - Screen watcher for character select (Mark: a
    Python program that watches the pixels and tells ML the screen is
    ready). tools/charselect_watch.py: calibrate once on a ready character
    list, then it runs beside the game; while ML waits after a logout
    (data/charselect_request.txt) it compares the game window with the
    calibration and writes data/charselect_ready.txt when it matches.
    A file instead of typed keys: nothing is typed into the game, works
    with the window in the background, no clash with ML's own keys.
    //ml charselect ready does the same by hand. charselect_screen =
    'measure' (default: only logs "the screen watcher said ready at Ns"),
    'use' (first key charselect_screen_settle_seconds (1) after it, not
    before charselect_screen_min_seconds (3), never after the normal
    wait), 'off'. Backup: backup/MuleLogger v2.44.0 2026-12-01.lua.
  v2.46.0 (2026-12-01) - Login time for the slowdown guard ends at the
    zone-in packet (0x00A), the first thing after YES. 12/1 log: "last
    login 49-52s (fastest 6s)" - the real login is ~9s; the sample ran on
    to GardenHelper's book-trip zone change, so the guard added +43-58s
    and 3 of 5 switches waited 70s instead of 30s. tools/charselect_watch.py
    v1.2.0: finer grid (192x108); a cell counts as steady when it matched
    in 85% of the calibration frames (v1.1.0 needed all of them - the fade
    between characters, the moving clouds and the model left 0% of the
    screen, so it could never say ready); calibration frames and (watch
    --record) each wait's frames are saved for tuning. Backup:
    backup/MuleLogger v2.45.0 2026-12-01.lua, backup/charselect_watch v1.1.0.
  v2.47.0 (2026-12-02) - ML starts the screen watcher itself (Mark: no
    CMD window to keep open). At each logout, if tools/charselect_watch.py
    v1.3.0 isn't running (its heartbeat data/charselect_watch_alive.txt
    older than 10s), ML starts it with "pyw" (no console window,
    charselect_watch_command / charselect_watch_args). The watcher writes
    the heartbeat every 2s, logs to data/charselect_watch.log, refuses to
    run twice, and closes itself a minute after the last FFXI window
    closes. Not calibrated = not started (one log line); two starts that
    never answered = one error line and no more tries until reload.
    charselect_watch_autostart = false turns it off. Backup:
    backup/MuleLogger v2.46.0 2026-12-02.lua, backup/charselect_watch v1.2.0.
  v2.48.0 (2026-12-02) - pol.exe memory guard (Mark: the game crashes
    sometimes during //ml smart). The crashes are the 32-bit game running
    out of address space ("not enough memory" in console.log; GardenHelper's
    memory report: ~1.72 GB virtual and ~+2 MB per character login, 2 GB
    is the limit). At every logout ML now reads pol.exe's virtual size
    (GardenHelper's memcheck_pol.vbs) and logs "pol.exe memory: N MB";
    from pol_memory_warn_mb (1800) a warning; at pol_memory_stop_mb
    (1900) the run stops at character select - nothing half done - and
    asks for a game restart. Over 2100 MB seen = Large Address Aware, the
    limits move up 2048. pol_memory_guard = false turns it off. Backup:
    backup/MuleLogger v2.47.0 2026-12-02.lua.
  v2.49.0 (2026-12-05) - Character select now uses the screen watcher
    (Mark). charselect_screen 'measure' -> 'use': the first character-
    select key goes 1s after tools/charselect_watch.py says ready (never
    before 3s), instead of always waiting the full post-logout time. Its
    log tonight: ready at 6.4s and 7.5s while ML waited 70s each time, so
    ~60s saved per character. No ready (watcher missed it or isn't
    running) = the normal wait, as before. Backup:
    backup/MuleLogger v2.48.0 2026-12-05.lua.
  v2.50.0 (2026-12-05) - Lean mode (Mark: overnight runs log in and out
    slower and slower). charselect.log: the frozen time after /logout grew
    from ~0s to 23s over ~110 logins in one game session; pol.exe at 1875
    of 2048 MB. When a run starts ML now reads the loaded addons (//lua
    memory's list in console.log), unloads every one not in lean_keep and
    sets draw distance lean_drawdistance (1); lean_end_delay_seconds (60)
    after the run ends it loads the same addons back and sets
    lean_drawdistance_restore (10). The list is kept in
    data/lean_state.lua, so a //lua r mulelogger mid-run still restores
    them. //ml lean [status|off|on]; lean_mode = false = off. Backup:
    backup/MuleLogger v2.49.0 2026-12-05.lua.
  v2.51.0 (2026-12-05) - Faster hand-off to GardenHelper (Mark). Waiting
    for GardenHelper's answer lines (GardenLoadedResult, DueCheckResult,
    RoEResult, InvResult, ...) and for the end of //gh full now looks
    every 0.1s instead of every 1s - about half a second saved per answer,
    several answers per character. Pairs with GardenHelper v2.50.0 (no
    second ~20s load wait after //gh loaded). Backup:
    backup/MuleLogger v2.50.0 2026-12-05.lua.
  v2.52.0 (2026-12-05) - Contract extensions without typing (Mark), with
    GardenHelper v2.51.0 (extends by packet, from his Fishvf capture).
    //ml extend: GardenHelper does each assistant by packet - nothing to
    type; the weeks box only opens if the moogle doesn't answer. New
    //ml smart Tier 13 (the very last, smart_extend): any character with
    an assistant under extend_min_days (A x) = the whole //ml extend
    round (nohand - never waits for typing); a round that doesn't finish
    switches Tier 13 off until the next reset. //gh full now extends by
    itself too (GardenHelper employment_auto_extend), so characters
    visited for other work are done on the way. Backup:
    backup/MuleLogger v2.51.0 2026-12-05.lua.
  v2.53.0 (2026-12-13) - The memory guard no longer stops the run (Mark:
    "get rid of the stop, and let the LUA keep running till crash").
    12/13 01:38 it stopped //ml smart at character select after Fishvf
    (pol.exe 2023 MB of 2048 MB); the message was lost in Logger errors,
    so it looked like a stall. Now past pol_memory_stop_mb it only logs
    "Past the stop line - carrying on"; pol_memory_stop_run = true brings
    the stop back. Backup: backup/MuleLogger v2.52.0 2026-12-13.lua.
  v2.54.0 (2026-12-17) - Login points in //ml status (Mark): the L column
    shows them after the letter, right-aligned to 4 - |L d1500|, |L n 800|,
    ? = not seen yet. Read from the game's login lines ("You currently have
    a total of N points." / "You have carried over N login points.") on
    every login, per character. Backup: backup/MuleLogger v2.53.0 2026-12-17.lua.
  v2.55.0 (2026-12-17) - //ml login force (Mark): every character in the
    list, even if already logged in today; RoE objectives set again (gh roe
    force auto); Unity chat as usual (GardenHelper's 90-min limit per
    character). Login points: the game shows them only on a character's
    FIRST login of the day (Windower logs 12/13-17), so they now live in
    data/login_points.lua for every character and are also read from
    Windower's chat logs (logs/<Name>_YYYY.MM.DD.log, last 21 days, the
    last "total of N points" line) at load and at the start and end of
    //ml login - //ml status has them even for characters not logged in.
    Backup: backup/MuleLogger v2.54.0 2026-12-17.lua.
  v2.56.0 (2026-12-18) - //ml buy shank1 [force] (Mark: "create that in
    MuleLogger like '//ml buy shank1' where it will do that for each of
    the mules"). From the logged-in character down character_order, each
    character runs GardenHelper v2.54.0's //gh buy shank1 (Greeter Moogle
    of the city it came from, Savory Shank for 1000 login points, back to
    the Mog Garden, mailed to Shadowhammer) and waits for its BuyResult
    line (buy_timeout_seconds, 480). Skips Shadowhammer, characters done
    this login campaign (data/buy_done.lua) and those whose known login
    points are under 1000 (taken off after a buy); force = all of them.
    AutoAttack stays loaded in lean mode for the run (aa nav, Windurst).
    Backup: backup/MuleLogger, README, CHANGELOG v2.55.0 2026-12-18.
  v2.57.0 (2026-12-20) - //ml buy fixes (Mark: it logged into Fishvf,
    which doesn't have the points). Three things: (1) GardenHelper on this
    PC is v2.53.0 - no //gh buy yet - so every character would have waited
    out the 480s BuyResult timeout; //ml buy now refuses to start and says
    "Run //gh update first". (2) Fishvf's saved points were 1000 from 12/17:
    its hand purchase on 12/18 never showed a new total (the game shows the
    total only on the day's first login). Now this login's own line decides:
    under the price and nothing to mail = skipped without asking
    GardenHelper. (3) A character that already holds the item (findAll) is
    included whatever its points - it only mails. Backup:
    backup/MuleLogger v2.56.0 2026-12-20.lua.
  v2.58.0 (2026-12-20) - Hand purchases count (Mark: "I have already
    bought them on other mules over the last few days"). Every Greeter
    Moogle prize ("<item> costs N points" then "Obtained: <item>.") now
    takes N off that character's login points and is counted for that
    month - live, and from Windower's chat logs (last 21 days, oldest day
    first) when ML loads and at the start of //ml login / //ml buy. In
    data/login_points.lua (bought = {["December 2026"] = {["savory shank"]
    = 1}}). //ml buy skips "(bought this month)" unless it still holds one
    (then it only mails). Backup: backup/MuleLogger v2.57.0 2026-12-20.lua.
  v2.59.0 (2026-12-21) - Loading no longer freezes the game (Mark). The
    login-points backfill (v2.55-2.58) read 21 days of chat logs for every
    character in one go at load - Windower's logs are 418 MB for December
    alone (Shadowhammer ~30 MB a day). Each log file is now read once; what
    it holds is kept in data/login_points_scan.lua by file size, so only a
    file that grew is read again, and the game gets a frame after each file
    read. //ml buy also loads AutoAttack at the start (it was not loaded
    after a game restart, so the Port Windurst mules had no aa nav).
    Backup: backup/MuleLogger v2.58.0 2026-12-21.lua.
  v2.60.0 (2026-12-21) - //ml buy starts with the logged-in character
    (Mark: on Foodvf with the points, it logged out to buy on another mule):
    if it qualifies it buys right there, no logout, then on down the list.
    Backup: backup/MuleLogger v2.59.0 2026-12-21.lua.
v2.61.0 (2026-12-21) - //ml buy remembers a //gh buy done by hand
    - Woodvf bought a Savory Shank with //gh buy shank1, then //ml buy
      shank1 started with Woodvf again: GardenHelper buys by packet, so the
      "costs 1000 points" chat line ML watched for never appears.
    - Any "BuyResult: DONE <what> bought=N" line from GardenHelper now marks
      that character done for the campaign month, takes the points off and
      counts the purchase - whether //ml buy or you started it.
    - The sweep no longer subtracts the points itself (no double count).
v2.62.0 (2026-12-28) - leaner: items from disk, tighter garbage collection
    - Mark: "GH and ML need to run leaner ... really good garbage collection".
    - res.items (~25 MB as soon as any item lookup touches it - seed
      errors, arbor, //ml humus, buy checks) replaced by GardenHelper's
      itemdb.lua (GardenHelper v2.60.0+): data/items_lite.dat on disk, one
      read per item, a small cache. Falls back to res.items if missing.
    - Garbage collection: setpause 110 / setstepmul 300, a full collect 12s
      after each login / zone change and every 60s while idle, a small step
      every 60s during a run.
    - The login-points scan cache (LP.scan, one entry per chat log file) is
      dropped after each backfill instead of staying in memory.
v2.63.0 (2026-12-29) - lean mode keeps Bridge loaded (Mark)
    - Every run unloaded Bridge until 60s after it ended (12/29 22:54,
      23:06, 23:17), so the Discord bot / remote commands went dead. Bridge
      is in lean_keep now, and always kept whatever the list says.
v2.64.0 (2026-12-30) - home to the garden first, back to Shadowhammer after
    - Mark: "when sending //ml login, or //gh full, or //ml smart, we need to
      navigate shadow back to the mog garden first" / "//ml login ... won't
      require being at the garden" / "after any of those are done, need to
      login as shadowhammer".
    - //ml smart started outside the Mog Garden: //gh enter home first
      (GardenHelper v2.64.0: AutoAttack stopped, aa nav); lean mode waits so
      AutoAttack is still loaded for the trip.
    - //ml login: AutoAttack is stopped, then it logs out where it stands.
    - //ml login, //ml finish of a smart run, and //ml smart with nothing due
      for smart_return_min_minutes (10) log back into return_character
      (shadowhammer). //ml stop still stops right there.
v2.64.1 (2026-12-30) - logout countdown followed (Mark: "it gave up just
      before the 30 sec logout was complete")
    - 10:03 //ml login in Abyssea: 20s wait, then Escape and a second
      /logout, which cancelled the countdown; the third try was given up
      with ~8s left. The longer wait for such zones was only set by a
      garden pass.
    - The game's "Executing logout in N seconds" lines are read: while it
      counts down MuleLogger only waits. Interrupted (no more lines) =
      /logout again, up to 5 times. The zone is looked at on every logout.
v2.64.2 (2026-12-30) - countdown lines read with colour codes in them too.
v2.65.0 (2026-12-30) - //ml update (Mark): installs the newest release from
      github.com/thrydwolfvalefor/mulelogger and reloads. check, force,
      previous, <version>, list. New Update.lua, loaded only when used.
v2.66.0 (2027-01-01) - every sweep ends on Shadowhammer (Mark: "ML smart,
      ML login, ML mail, and similar commands, have it log back into
      shadowhammer")
    - 1/1 00:04 //ml rec ended and stayed on Goldvf. rec / mail, extend,
      cash, buy, rich humus, coalition humus, arbor, eph and furrow recheck
      now log back into return_character when they are done (HOME.run), as
      login and smart do since v2.64.0. //ml stop and a failed login /
      logout still stay where they are.
]]
