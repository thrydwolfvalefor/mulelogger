# MuleLogger

A Windower 4 addon for Final Fantasy XI that logs into your mule characters
one after another from character select. For each one it asks
**GardenHelper** whether the Mog Garden needs anything, runs the pass when
it does, then does RoE / Unity chat and inventory before logging out and
moving on.

The two addons talk only through commands and chat lines:

- MuleLogger sends `//gh duecheck`, `//gh full`, `//gh enter` and
  `//gh inv auto`.
- It then waits for GardenHelper's reply line: `DueCheckResult`,
  `Full Mog Garden pass complete.`, `EnterGardenResult` or `InvResult`.

**Install:** needs GardenHelper (https://github.com/thrydwolfvalefor/gardenhelper). Put these files in
`Windower/addons/MuleLogger`, set `character_order` in `MuleLogger.lua` to your own characters in
character-select order, then `//lua l mulelogger`.

Full version history: `CHANGELOG.md`. `MuleLogger.lua` ends with a short
block of recent changes.

## ML_Status.lua (v2.4.1)

`ML_Status.lua` in this folder lets you check every character's day
**without the game open** - open it in any text editor (it's a real Lua
file, so editors colour it). It holds:

- `updated`, `garden_day`, `next_reset` (your local time), `run_state`
  and a `summary` (characters, all_done, visit_now);
- `characters`: one entry per character - `left` (still to do today),
  `done`, `notes` (next furrow time, no garden, mail not auto-received),
  `visit_now` (`//ml smart` would go there right now), `all_done`, and
  its `//ml status` row;
- `errors` (inventory errors), then the full `//ml status` output and a
  key to its letters as comments at the bottom.

```lua
        {
            name = "Fishvfi",
            visit_now = true,
            all_done = false,
            left = {"Furrows (READY)", "Receive mail (2 stacks)"},
            done = {"Vein", "Pond", "Grove", "Flotsam", "Net", "Crystals", "Books (bought)", "Login"},
            status = "F6 H@ 9/25  2:03pm|V2 d|P4 d|G2 d|F d|N4 d|C d|B p|L d|I d|M y|Fishvfi",
        },
```

It is only rewritten when something in it changes: a few seconds after
MuleLogger saves a character's history, GardenHelper posts a result line
or you type any `//ml` command, and on a check every 60 seconds (the
daily reset, furrows coming ready, anything GardenHelper saves on its
own). MuleLogger must be loaded for it to update. `//ml status` builds
the same report for the chat and the file, so they always match. Edits
you make to the file are overwritten. (v2.4.0 wrote `ML_Status.txt`;
that file is no longer updated and can be deleted.)

## What's new in v2.0.0

- **Inventory moved to GardenHelper.** `inv.lua`, `ItemTable.lua` and
  `Mail.lua` now live in the GardenHelper folder.
- After each pass, MuleLogger sends `//gh inv auto` and waits for
  `InvResult` (`config.inventory_after_pass`, `inventory_timeout_seconds`).
- A Tier 6 mail visit runs `//gh inv rec auto`.
- `//ml inv` / `pop` / `send` / `rec` / `org` now just point you to the
  `//gh` command.
- `//ml status` still shows the `I` and `M` columns. They are read from
  GardenHelper's `ItemTable.lua` / `Mail.lua`.
- **Node fertilizer counts as due.** A character whose node was harvested
  today but whose node fertilizer hasn't been used yet counts as Tier 3
  (daily catch-up) in `//ml smart`, so it gets visited once.
- Code and comments cleaned up. All other behaviour is unchanged.

## Requirements

- **GardenHelper v2.0.0+**, loaded. MuleLogger has no garden or inventory
  logic of its own. Update and reload both addons together.
- No SetTarget addon needed with **GardenHelper v2.27.0+** (it targets by
  entity ID itself; older GardenHelper versions still need SetTarget).
- **Starting position:**
  - `start` and `loop` start from character select, with the cursor one
    row above the first mule. Each mule is Down then Enter.
  - `startfromhere`, `test` and `smart` need you already logged in.
- RoE objectives and the Unity chat line come from GardenHelper (`//gh roe auto`,
  `roe_objectives` / `unity_chat_message` in GardenHelper's `characters.lua`) - no roe
  addon needed.

## Installation

1. Put the `MuleLogger` folder in Windower's `addons` folder, next to
   `GardenHelper`.
2. `//lua load gardenhelper`, then `//lua load mulelogger`.
3. `//ml help` lists every command.

## Commands

`//ml` or `//mulelogger`. `start`, `startfromhere`, `loop`, `test` and
`smart` take over from whichever of them is running. No `stop` is needed
first.

| Command | What it does |
|---|---|
| `//ml start [count] [seed] [fertilizer] [force]` | Logs into `count` characters (default `mule_count`) from character select. Each one: `//gh duecheck`, `//gh full` if due, RoE, Unity chat, `//gh inv auto`, logout. `force` sends `//gh full force` to every character. |
| `//ml startfromhere [...]` | Same, starting with the character you're logged into. |
| `//ml loop [...]` | Like `start`, but wraps around until stopped. |
| `//ml test [seed] [fertilizer]` | One pass on the current character. No login or logout. |
| `//ml smart` | Adaptive: logs into whoever needs something next and waits when nothing is due. Uses each character's own seeds. |
| `//ml buy shank1 [force]` | From the logged-in character down `character_order` (the logged-in one last), each character runs GardenHelper's `//gh buy shank1`: Savory Shank from the Greeter Moogle of the city it came from (1000 login points), back to the Mog Garden, mailed to Shadowhammer. Skips Shadowhammer, characters done this login campaign (`data/buy_done.lua`) and characters whose known login points are under 1000; `force` = all. Keeps AutoAttack loaded in lean mode (Windurst mules use `aa nav`). Ends back on `return_character` (Shadowhammer). (v2.56.0) |
| `//ml login` | Daily logins. Start logged into any character in `character_order`; from the next one down the list (wrapping, the logged-in one last) it logs into every character **without today's daily login** (`//ml status` L column not `D` - since the Japanese-midnight reset) and runs only `//gh roe auto` there (RoE objectives + the Unity chat line; `set_roe` / `unity_chat` switches and the Unity chat limit apply), then logs out to the next. No garden pass, inventory or mail. The logged-in character, if it is still missing today's login, is logged out and back in at the end. Stays logged in on the last one. (v2.18.0) |
| `//ml rec [force] [count]` (or `//ml mail`) | Mail sweep. Start logged into any character in `character_order`; it goes down the list from there (wrapping) and runs only `//gh rec` on each character with tracked mail - no garden pass, RoE, Unity or other inventory steps. `force` logs into **every** character and runs `//gh rec force` (takes everything in the Delivery Box). Skips `skip_characters` and `receive_mail = false`. `count` limits it to the current character plus the next `count-1` in the list, e.g. `//ml rec force 3` (skipped characters count toward it). Stays logged in on the last one. |
| `//ml cash` | Tops up gil. `cash_from` (Shadowhammer) mails every character in `character_order` under `cash_threshold` (3M) enough gil to reach it in one send (never less than `cash_amount`, 1M - v2.30.0), lowest gil first, **one at a time**: log into Shadowhammer, `//gh gil <name> <amount>`, log into that character, `//gh rec force`, check its gil went up, back to Shadowhammer for the next. Shadowhammer keeps `cash_reserve` (5M). Uses the gil `//ml status` shows; `?` (never read), `skip_characters` and `receive_mail = false` are skipped. Any failed send or receive stops the run. Start logged into any character in `character_order`; Ends back on `return_character` (Shadowhammer). Needs GardenHelper v2.15.0. |
| `//ml rich humus` | (v2.33.0 - no longer starts on Woodvf.) Counts everyone's `humus_item` (Rich Humus) first: findAll's saved inventory plus what is in each Delivery Box (Mail.lua), the logged-in character live; no findAll file = 0 (warned). Shares the total by weight between `humus_from` (Woodvf, always counted) and everyone else: furrows / 3 (1/3 less per missing furrow) x seed speed (`harvest_time` 1h or less = x4, 6h or more = x1, straight line in between). Only characters more than `humus_tolerance` (1) off their share move, back to within it - anyone over gives (not only Woodvf), anyone short takes; everyone already close enough is left alone, and Woodvf is only visited if it gives or takes. Same engine and rounds as `//ml arbor` (each giver `//gh mailitem`s to the takers, each taker `//gh rec force` + `//findall`). Recounted every run, so a restart just plans again. `skip_characters` / `receive_mail = false` / `furrow = false` are left out. Ends back on `return_character` (Shadowhammer). Needs findAll loaded. |
| `//ml rich humus <amount>` | `humus_from` (Woodvf) tops every character up to `amount` `humus_item` (e.g. `//ml rich humus 12` = everyone ends up with 12). Counts first (v2.27.0): every receiver's findAll saved inventory (logged-in character live) plus what is already in its Delivery Box; each is sent only `amount - has - box`, and anyone already at `amount` is left alone. Same characters left out as `//ml rich humus` (`skip_characters` / `receive_mail = false` / `furrow = false`); no weights. Same rounds (fill the outbox, log in to receive, back). A restart just carries on from the counts - nobody is sent twice. No findAll file = counted as 0 (warned). If Woodvf runs short it sends what it can in `character_order` and `//ml rich humus <amount>` again later finishes the rest. (v2.17.0; top-up v2.27.0) |
| `//ml rich humus even` | (v2.29.0) Shares `humus_item` (Rich Humus) EQUALLY - no furrow / seed weights - between `humus_from` (Woodvf, always counted) and every character `//ml rich humus` sends to (`skip_characters` / `receive_mail = false` / `furrow = false` / no findAll file left out). Same engine as `//ml arbor`: anyone over the band gives (not only Woodvf), anyone under is topped up, until highest - lowest is at most `smart_humus_spread` (1 = everyone the same, the remainder one each), moving as little as it can. findAll + Delivery Box counts. Also `//ml smart` Tier 10. Note: it undoes a weighted `//ml rich humus` share-out. Ends back on `return_character` (Shadowhammer). |
| `//ml rich humus reset` | Only removes a leftover pre-v2.27.0 progress file (`data/humus_give.lua`); since v2.27.0 the counts decide, so there is nothing else to reset. |
| `//ml coalition humus [amount]` | `coalition_from` (Shadowhammer) tops every other character in `character_order` up to `amount` (default `coalition_amount` = 1) `coalition_item` (Coalition Humus). Counts first (v2.27.0): findAll + Delivery Box, so a character that already has one is left alone. Only `skip_characters` / `receive_mail = false` are left out (`furrow = false` characters get one too). Same engine as `//ml rich humus <amount>`: fills the outbox (8 slots), logs into each receiver for `//gh rec force` + `//findall`, back to Shadowhammer. If an outbox fill fails with nothing sent (Delivery Box would not open), the sender is logged out and back in once per run and it tries again (v2.25.0; same for `//ml rich humus`). `//ml coalition humus reset` only removes a leftover pre-v2.27.0 `data/coalition_give.lua`. (v2.24.0; renamed from `//ml coalition` in v2.25.0) |
| `//ml arbor` | Evens out `arbor_item` (Arborfruit Seed) between the characters whose characters.lua `seed` is that item - nobody else's is counted or touched. Goal: highest - lowest at most `arbor_spread` (5), moving as little as it can (over the band gives down to its top, under gets up to its bottom; the band is the one that changes the fewest characters). Counts from findAll's saved inventories (logged-in character live) plus Delivery Boxes. Logs into each giver for `//gh mailitem`, then each taker for `//gh rec force` + `//findall`; a full outbox carries on next round. `skip_characters` / `receive_mail = false` / `furrow = false` / no findAll file are left out. Ends back on `return_character` (Shadowhammer). (v2.21.0) |
| `//ml eph` | (v2.41.0) Crystals saved at the Ephemeral Moogle on the mules that don't craft (`eph_donors`: Goldvf, Fishvf, Fishvfi, Cookvf, Genpopvf, Seedsvf, Gearvf, Craftvf, Foodvf) go to the crafters (`eph_crafters`: Shadowhammer, Woodvf, Smithvf, Clothvf, Leathervf, Bonevf, Alchemyvf) in full stacks of clusters only - 144 crystals = 12 clusters at a time. Each stack goes to the crafter with the fewest of that element right now: bags (findAll; crystals + 12 per cluster) + its own moogle stock + its Delivery Box. Logs into each donor with a full stack: `//gh ephstock`, `//gh ephwithdraw <element> <stacks>`, `//gh mailitem <cluster> name:12 ...`. The crafters receive it as tracked mail (Tier 6 / `//ml rec`). Outbox full or a failed send = the clusters not mailed are traded back to the donor's moogle and wait for the next run. Needs GardenHelper v2.29.0+. Ends back on `return_character` (Shadowhammer). |
| `//ml eph status` | (v2.41.0) The running crystal totals per crafter and element, crystals sent so far, and the donors with full stacks - no logins. Also written to `data/eph_crystals.lua`. A character whose moogle stock hasn't been read yet (not logged in since GardenHelper v2.29.0) counts as 0 until its next login. |
| `//ml stop` / `abort` | Stops after the current step. Also sends `//gh stop`. It can leave a mule logged in. |
| `//ml finish` | Lets the current mule finish and log out, then stops. |
| `//ml update [check\|force\|previous\|<version>\|list]` | Installs the newest MuleLogger from GitHub (`thrydwolfvalefor/mulelogger`) and reloads. Old files go to `backup/`. Settings changed by hand in `MuleLogger.lua` are replaced. Not during a run. |
| `//ml status` | Run state, the last Unity chat send, one row per character, and how many need processing now. Also rewrites `ML_Status.lua` (see above). |
| `//ml <vein\|pond\|grove\|flotsam\|net\|crystals\|books> done\|reset` | Sets that module to done today or UNKNOWN for **every** character. This is written into GardenHelper's `data/settings.xml`, then GardenHelper is told to reload it. |
| `//ml furrow done` / `//ml furrow reset [1\|2\|3\|all]` | Same, for furrows. `done` uses each character's seed time. |
| `//ml furrow recheck` | Clears the GardenHelper seed error (no seed in any bag) on every character that has one, then logs into each for a normal pass. Still no seed = error again. Ends back on `return_character` (Shadowhammer). (v2.20.0) |
| `//ml full done\|reset` | Every module, every character. |
| `//ml help` | Commands and the RoE / Unity settings. |

The all-character edits refuse to run during a rotation. The previous file
is kept as `GardenHelper/backup/settings.xml.bak`.

Inventory is now in GardenHelper: `//gh inv`, `//gh pop`, `//gh send`,
`//gh rec [force]`, `//gh org`, `//gh inv help`.

### `//ml smart` tiers

The first match wins; characters are checked in `character_order`.

| Tier | Meaning |
|---|---|
| 0 | The character you're logged into has something due. It is never logged out just to come back. |
| 1 | Someone has a furrow ready now. Lowest furrow rank first (unknown rank last), then `character_order`. |
| 11 | (v2.40.0) Seed back: a character with a GardenHelper seed error (`//ml status` F `E NO SEED`) whose seed has turned up since - in its bags (findAll's saved inventory, live for the logged-in character) or its Delivery Box (tracked mail it can receive). Checked right after Tier 1, the logged-in character first. Seed in the bags: the error is cleared and it gets a pass (`//gh full`), which plants. Only in the Delivery Box: pass, receive the mail, clear the error, second pass to plant. Error still there afterwards = not picked again until its seed count changes or the reset. `smart_seed = false` turns it off (then only `//ml furrow recheck` clears seed errors). |
| 3 | Someone has a daily module left, or node fertilizer due after today's harvest. |
| 5 | A character with no garden hasn't logged in since the Japanese-midnight reset. It gets one visit for login credit, RoE and Unity chat, once its Unity chat limit allows. |
| 6 | Someone has tracked mail waiting (`M y`); most stacks first. Not repeated for a character whose mail is still there, until more is sent or the day resets. |
| 7 | `//ml cash`, the whole round (v2.30.0): when anyone is under `cash_threshold` (3M) and nothing above is due, everyone under it is topped up to it from `cash_from` (Shadowhammer), lowest gil first, one at a time - log into Shadowhammer, `//gh gil`, log into the receiver, `//gh rec force`. No once-a-day limit. Skipped / stopped when Shadowhammer's saved gil can't cover the send + `cash_reserve` (5M); a failure turns Tier 7 off until the reset. `smart_cash = false` turns it off. |
| 8 | `//ml arbor`: only when nothing above is due and the Arborfruit Seed spread between the characters planting it is over `arbor_spread` (5). Runs the whole even-out (log into each giver for `//gh mailitem`, each taker for `//gh rec force`), no garden passes. Checked at most every `smart_arbor_check_seconds` (findAll files are read). A run that fails or ends short turns Tier 8 off until the reset. `smart_arbor = false` turns it off. |
| 9 | Mail waiting to be **sent** (v2.28.0): only when nothing above is due, a character holding items its `//gh send` would mail (ItemTable.lua action `send`, or `save` over `min_save` with a `mail_to`; main inventory only unless `PullFromBags = true`; at least `min_mail`) is logged into for `//gh inv send auto` only, then `//findall`. Read from findAll's saved inventories (live for the logged-in character), which goes first, then the one with the most items. Not repeated for a character left holding the same items, until they change or the day resets. Off with `mail_dry_run`, `skip_characters`, characters.lua `send_mail = false` or `smart_send = false`. Receiving needs no new tier: Tier 6 already covers tracked mail. |
| 10 | `//ml rich humus even` (last tier, v2.29.0): only when nothing above is due and someone is short of an EQUAL share of Rich Humus (highest - lowest over `smart_humus_spread`, 1). Runs the whole even-out (any character over gives via `//gh mailitem`, takers `//gh rec force`), no garden passes. Checked at most every `smart_humus_check_seconds` (findAll files are read). A run that fails or ends short turns Tier 10 off until the reset. `smart_humus = false` turns it off. |
| 12 | (v2.41.0, the very last tier) Ephemeral Moogle crystals: a donor (`eph_donors`) with 144+ of any element saved at its moogle (GardenHelper's saved stock), when nothing above is due. One donor per visit, the logged-in one first: `//ml eph` for that donor (full cluster stacks out, each to the crafter with the fewest of that element). A visit that leaves the stock as it was (outbox full, nobody to send to) = that donor waits until its stock changes or the reset; a withdrawal that fails turns Tier 12 off until the reset. `smart_eph = false` turns it off. |
| 4 | Nothing is due. Waits for the next furrow ETA (a character's ETA is when its LAST furrow is ready, so one login harvests them all), Tier 5 visit or daily reset. |

### `//ml status` row

```
F5 H@ 9/23  5:23pm|V2 d|P4 d|G2 d|F d|N4 d|C m|B c|A1 y|L d1500|I d|M n|Ar 24 |1.3M|Woodvf
```

**Columns:**

- `F`: furrows. The rank, then the next ready time (`H@ READY`,
  `H@ unknown`, `U` = no data, `S` = disabled, `E NO SEED` = seed error - `//ml furrow recheck`).
- `V`, `P`, `G`, `F`, `N`: vein, pond, grove, flotsam, net, with the rank
  where the node has one.
- `C`: crystals. `B`: books.
- `A`: garden assistants - how many are recruited, then `y` contracts checked today, `e` error on
  the last check (e.g. not enough gil - see `//gh status` on that character), `x` a contract
  extension is needed (an assistant under 30 days, the same cutoff as `//ml extend`), `n` not checked today.

`//ml extend [days=30]` logs into every character with an assistant under that many contract days
and only extends them: GardenHelper opens the menus up to the weeks box, you type `9` + Enter for
each assistant, it finishes, then on to the next character.
- `L`: login credit today.
- `I`: inventory. `M`: mail waiting.
- `Ar` (v2.23.0): Arborfruit Seed (`arbor_item`) held - `Ar 24`, `Ar 20+5` when 5 more are waiting in
  its Delivery Box, `?` = no findAll file yet. Live for the logged-in character, findAll files for the rest
  (the same counts `//ml arbor` uses). Shown for every character, planting it or not.
- Gil (no letter), just before the name: `1.3M`, `450K`, or the plain amount under 1,000;
  `?` = not read yet. Saved at login, every 60s and just before logout, so it's the last
  amount seen on that character.

**Letters:**

| Letter | Meaning |
|---|---|
| `d` | Done today. |
| `n` | Done before today, or not checked today. For `M`: no mail waiting. |
| `u` | Unknown or never run. For `M`: files unreadable. |
| `s` | Skipped. The module is off in `characters.lua`; for `I`, the character is in `skip_characters`. |
| `m` | Crystals: the Ephemeral Moogle is missing. |
| `c` | Books: checked, nothing to buy. |
| `p` | Books: purchased. |
| `b` | Books: not enough gil. |
| `e` | Inventory: error. Details print under the table. |
| `y` | Mail: tracked mail waiting. |

Days are garden days (Japanese midnight, worked out from UTC). Characters
missing from `character_order` are listed last.

## Configuration (`MuleLogger.lua`)

| Setting | Default | Meaning |
|---|---|---|
| `mule_count` | 16 | Default count for start / loop. |
| `zone_check_wait_seconds` / `login_wait_seconds` | 10 / 55 | Zone check after login; cap on waiting for the garden to load. |
| `arrival_wait_seconds` | 30 | Wait after login or zone-in before polling for the Green Thumb Moogle. |
| `duecheck_timeout_seconds` | 90 | Max wait for `DueCheckResult`. |
| `busy_retry_wait_seconds` / `busy_retry_max` | 5 / 12 | GardenHelper busy: resend after the wait, up to this many times. |
| `pass_timeout_seconds` | 900 | Max wait for the pass to finish (it includes the book trip). |
| `inventory_after_pass` / `inventory_timeout_seconds` | true / 900 | `//gh inv auto` after each pass, and how long to wait for `InvResult`. |
| `post_logout_wait_seconds` | 30 | Wait after the character has actually logged out before the first character-select key (raised automatically after a cursor miss - below). |
| `logout_confirm_timeout_seconds` | 20 | Max wait for `/logout` to go through. Keys are never sent while still logged in. |
| `logout_escape_presses` / `logout_retries` | 3 / 2 | `/logout` refused (a menu such as the Delivery Box open): press Escape this many times and `/logout` again, up to this many times; still logged in = stop. |
| `logout_not_ready_retry_seconds` / `logout_not_ready_max_seconds` | 5 / 90 | `/logout` refused with "...at this time." (the character is still loading): no Escape, `/logout` again every 5s for up to 90s. Doesn't use up `logout_retries`. |
| `logout_min_seconds_after_login` | 30 | Never `/logout` sooner than this after a login / zone-in. |
| `slowdown_wait_factor` / `slowdown_sample_count` | 2 / 3 | Slowdown guard (below). |
| `max_post_logout_wait_seconds` | 70 | Cap on the whole post-logout wait (base + cursor misses + slowdown). |
| `down_key_delay` / `char_select_enter_delay` | 1.5 / 1.5 | Character-select key timing (`down_key_delay` paces Up/Left/Right presses too). Raise it on slow PCs. |
| `char_select_column_rows` | 8 | Rows per character-select column. `//ml smart` / `//ml rec` take the shortest path using Up/Down (wraps through the whole list) and Right/Left (straight across between the columns, e.g. Shadowhammer <-> Bonevf). `character_order` lists the left column top to bottom, then the right column. 0 = Up/Down only. |
| `login_confirm_*` | 6 / 6 / 2 | Press Enter again if the login didn't start. |
| `return_character` / `smart_return_min_minutes` | 'shadowhammer' / 10 | `//ml login`, `rec`, `extend`, `cash`, `buy`, `rich humus`, `coalition humus`, `arbor`, `eph`, `furrow recheck`, `//ml finish` and an idle `//ml smart` log back into this character when they are done (v2.64.0, v2.66.0). Not after `//ml stop` or a failed login. `''` = stay on the last one. |
| `auto_enter_garden_from_port` / `enter_garden_timeout_seconds` | true / 300 | Logged in at a Port zone: `//gh enter`. |
| `unusual_zone_extra_logout_wait_seconds` | 30 | Added to `logout_confirm_timeout_seconds` after landing in an unexpected zone (30s logout countdown). |
| `roe_timeout_seconds` | 60 | Max wait for GardenHelper's `RoEResult` after `//gh roe auto`. |

| `max_consecutive_repeat_logins` | 2 | Stuck-login guard (below). |
| `cursor_miss_extra_wait_seconds` / `cursor_miss_max_logout_wait_seconds` | 5 / 40 | Each cursor miss adds this to the post-logout wait until reload, up to the cap. |
| `max_consecutive_cursor_misses` | 4 | Cursor misses in a row before stopping. |
| `gardenhelper_addon_folder` | `'GardenHelper'` | Where `settings.xml`, `characters.lua`, `ItemTable.lua` and `Mail.lua` are read from. |
| `character_order` | your mules | Character-select order, top to bottom. |
| `smart_status_interval_seconds` | 300 | How often `smart` repeats its waiting line. |
| `status_file_name` | `'ML_Status.lua'` | Out-of-game status file in this folder (`''` = off). |
| `status_file_refresh_seconds` | 60 | How often to check whether the file needs rewriting (0 = only after events and `//ml status`). |
| `status_file_event_delay_seconds` | 5 | Wait after an event before rewriting (lets GardenHelper finish saving). |

### `//ml cash` settings (v2.12.0)

| Setting | Default | Meaning |
|---|---|---|
| `cash_from` | `'shadowhammer'` | Character that sends the gil (must be in `character_order`). |
| `cash_amount` | 1000000 | Smallest send. Each character gets enough to reach `cash_threshold`, but never less than this (v2.30.0). |
| `cash_threshold` | 3000001 | Characters with less than this are topped up to it. |
| `cash_reserve` | 5000000 | `cash_from` never goes below this - the run stops first. |
| `cash_timeout_seconds` | 120 | Max wait for GardenHelper's `GilResult` line. |
| `smart_cash` | true | `//ml smart` Tier 7 runs the same full round whenever anyone is under `cash_threshold` and nothing above it is due (no once-a-day limit since v2.30.0). |

Gil only goes between characters on the same account (a game rule).

### `//ml rich humus` settings (v2.16.0)

| Setting | Default | Meaning |
|---|---|---|
| `humus_from` | `'woodvf'` | Sender for `//ml rich humus <n>`; always counted in `//ml rich humus` / `even` (must be in `character_order`). |
| `humus_item` | `'Rich Humus'` | Item shared out, as the game spells it. |
| `humus_timeout_seconds` | 300 | Max wait for GardenHelper's `MailItemResult` (one outbox fill). |
| `humus_fast_seed_hours` | 1 | Seed `harvest_time` at or under this many hours gets the full multiplier. |
| `humus_slow_seed_hours` | 6 | At or over this many hours = x1. In between: straight line. |
| `humus_fast_seed_multiplier` | 4 | How much more a fast-seed character gets than a slow-seed one. |
| `humus_tolerance` | 1 | (v2.33.0) `//ml rich humus`: how far each way a character may be off its weighted share before it gives or takes. |

### `//ml coalition humus` settings (v2.24.0)

| Setting | Default | Meaning |
|---|---|---|
| `coalition_from` | `'shadowhammer'` | Character that sends (must be in `character_order`). |
| `coalition_item` | `'Coalition Humus'` | Item sent, as the game spells it. |
| `coalition_amount` | 1 | How many each character should end up with when `//ml coalition humus` has no amount (topped up to this). |
| `coalition_timeout_seconds` | 300 | Max wait for GardenHelper's `MailItemResult` (one outbox fill). |

### `//ml arbor` settings (v2.21.0)

| Setting | Default | Meaning |
|---|---|---|
| `arbor_item` | `'Arborfruit Seed'` | Item evened out, as the game spells it. Only characters whose characters.lua `seed` is this item take part. |
| `arbor_spread` | 5 | Largest allowed gap between the highest and lowest count. |
| `arbor_timeout_seconds` | 300 | Max wait for GardenHelper's `MailItemResult` (one outbox fill). |
| `smart_arbor` | true | `//ml smart` Tier 8 (last) runs `//ml arbor` when nothing else is due. |
| `smart_arbor_check_seconds` | 300 | How often Tier 8 re-reads findAll's files to see whether anything needs moving. |
| `smart_send` | true | `//ml smart` Tier 9 logs into characters holding ItemTable send items for `//gh inv send auto`. |
| `smart_send_check_seconds` | 300 | How often Tier 9 re-reads findAll's files to see who has something to send. |
| `smart_humus` | true | `//ml smart` Tier 10 (last) runs `//ml rich humus even` when anyone is short of an equal share. |
| `smart_humus_spread` | 1 | Largest allowed gap between the most and least Rich Humus (1 = equal; the remainder goes one each). |
| `smart_humus_check_seconds` | 300 | How often Tier 10 re-reads findAll's files to see whether anyone is short. |
| `smart_seed` | true | `//ml smart` Tier 11 (v2.40.0): clear a seed error and plant again once that character's seed is back in its bags or Delivery Box. |
| `eph_donors` | Goldvf, Fishvf, Fishvfi, Cookvf, Genpopvf, Seedsvf, Gearvf, Craftvf, Foodvf | (v2.41.0) Mules that don't craft: crystals saved at their Ephemeral Moogle are sent out by `//ml eph` / Tier 12. |
| `eph_crafters` | Shadowhammer, Woodvf, Smithvf, Clothvf, Leathervf, Bonevf, Alchemyvf | (v2.41.0) Crafters that receive them (each stack to whoever has the fewest of that element). `skip_characters` / `receive_mail = false` left out. |
| `eph_stacks_per_trip` | 8 | Stacks taken out per `//gh ephwithdraw` / one outbox fill (max 8; one free inventory slot each). |
| `eph_timeout_seconds` | 300 | Max wait for GardenHelper's EphWithdrawResult / MailItemResult. |
| `smart_eph` | true | `//ml smart` Tier 12 (last): one donor with a full stack per visit when nothing else is due. |

## Stuck-login guard

If the same character logs in a third time in a row, or no player is found
three logins in a row, the run stops. This catches a character-select
cursor that stopped advancing. `//ml smart` also stops if it keeps picking
the logged-in character but every pass is skipped, which usually means that
character is not in the Mog Garden.

**Cursor misses (v2.13.3).** When `//ml smart`, `rec`, `cash` or `extend`
lands on a different character than the one it navigated to (a dropped
character-select key, usually on a busy server), it logs a "cursor miss",
adds 5s to the post-logout wait for the rest of the session (up to 50s),
and logs straight back out to try again. `//ml smart` only runs a pass on
the wrong character if that character is due right now anyway. Four misses
in a row stop the run. Reload the addon to reset the wait to 30s.

**Slowdown guard (v2.19.0).** The game gets slower at logging out and back
in the longer the client has been running (about 40s per switch after a
fresh start, 50s a few hours later - that is when keys start getting
dropped). Every logout (`/logout` -> logged out) and login (YES -> logged
in) is timed. The fastest of each since the addon was loaded is the
baseline; how far the last 3 are above it, x2, is added to the post-logout
wait (capped at 70s), so the wait grows before a key is dropped. Each
logout logs e.g. `Logged out in 2.5s (fastest 2.0s), last login 12s
(fastest 10s) - waiting 24s before character select (incl. +4s
slowdown).` Reload MuleLogger right after restarting the game, so the
baseline is measured on a fresh client.

## Safety notes

- **Unity chat is public.** Keep `unity_chat_min_interval_seconds` (GardenHelper's `characters.lua`) at 600
  or more, and GardenHelper's `unity_chat_message` to something harmless.
- This addon logs characters in and out and sends chat unattended for
  hours. Watch the first run after any update.

## Troubleshooting

- **"No character appears to be logged in"**: `startfromhere`, `test` and
  `smart` need a logged-in character. Use `start` from character select.
- **A mule is never processed**: check `characters.lua`. On that character,
  run `//gh duecheck` to see the live result.
- **Stopped for repeated logins or no player**: that's the stuck-login
  guard. Check the client, then restart.
- **`//ml inv` says "moved to GardenHelper"**: use `//gh inv` (or `pop`,
  `send`, `rec`, `org`).
- **`I e` in status**: the error prints under the table. Run
  `//gh inv help` on that character.
- **Columns don't line up**: the Windower console font is proportional. A
  monospace font (Consolas) lines them up exactly.
- **A reset didn't take**: run `//ml status` again. The copy from before
  the edit is `GardenHelper/backup/settings.xml.bak`.

---

*This addon automates real game actions, including logging characters in
and out. Watch it the first time after an update and be ready to take
over.*
