# MuleLogger changelog

Full history up to v1.61.0, moved out of MuleLogger.lua in v2.0.0. Newer notes are at the bottom of the changelog block in MuleLogger.lua.

```text
  v1.0.0 (2026-09-18) - Initial version. Automates a fixed-count
      rotation through characters from the character-select screen:
      for each one, press Down then Enter to log in, wait
      config.login_wait_seconds (default 45s) for the character to
      finish loading into the Mog Garden, trigger FurrowHelper's
      //fh startonce (added in FurrowHelper v1.11.0 specifically for
      this), wait for its "Single pass complete." chat line (capped
      at config.pass_timeout_seconds, default 600s, so one stuck
      mule can't strand the whole run), then /logout and wait
      config.post_logout_wait_seconds before moving to the next
      character. //ml start [count] [seed] [fertilizer] kicks this
      off (count defaults to config.mule_count, 16); //ml stop/abort
      stops after the current step finishes and also sends
      //fh stop as a courtesy in case FurrowHelper is mid-pass.
  v1.1.0 (2026-09-18) - Added a per-character data file (via
      Windower's config library, same auto-per-character-scoping
      FurrowHelper's own saved_status already relies on) logging
      last_login_at/epoch, last_startonce_result (completed/timeout/
      skipped_not_due) with its own timestamp, and next_due_at/epoch
      - purely for troubleshooting/history, not read back by
      MuleLogger itself. Also added a due-check step: right after
      logging in, MuleLogger now asks FurrowHelper's new
      //fh duecheck whether this mule's furrows actually need
      anything done, and only runs //fh startonce if so - skipping
      the pass (but still recording the check, still logging out and
      moving to the next character on schedule) when every furrow is
      confirmed still growing and not yet due. This avoids spending
      any real time on a mule that has nothing to do this round,
      while keeping every character in the rotation on the same
      login/logout schedule regardless.
  v1.2.0 (2026-09-18) - Added a config.start_delay_seconds (default
      5s) countdown at the top of //ml start, logged once per second,
      before the very first keypress goes out. Mark needs to switch
      away from (or close) the console window the command was typed
      into before Down/Enter actually reach the character-select
      screen - without this, the first keypress or two could land on
      the wrong window. Cancellable mid-countdown with //ml stop,
      same as every other phase.
  v1.2.1 (2026-09-18) - Renamed the whole addon from MuleManager to
      MuleLogger (folder, file, and every internal reference) since
      Mark already has another addon (Mount Muzzle) using the short
      command 'mm'. Short command is now 'ml' ('mulelogger'/'ml' in
      _addon.commands); //ml start/stop/status/help all work exactly
      as //mm did before. No behavior changes - naming only.
  v1.2.2 (2026-09-18) - Fixed character login: selecting a character
      is Down, then Enter to open a confirmation window, then a
      SECOND Enter to actually accept it - the single Enter press
      here before was only opening that confirmation and never
      accepting it, so the client would just sit there instead of
      logging in. Added the missing second Enter.
  v1.3.0 (2026-09-18) - Replaced the fixed 5s start countdown with a
      single Insert keypress right at the top of //ml start: Insert
      toggles Windower's own console, so this closes the console the
      command was typed into before the first Down/Enter goes out,
      instead of making Mark switch away by hand during a countdown.
      Removed config.start_delay_seconds (no longer used). Also
      confirmed config.login_wait_seconds is now 55s (raised from the
      original 45s default).
  v1.4.0 (2026-09-18) - Fixed a real correctness bug in the
      duecheck-result parser: the incoming-text handler matched
      'DueCheckResult:%s*(%u+)', but Lua's %u pattern class matches
      uppercase LETTERS only - it does not include underscore. Against
      FurrowHelper's actual line ("DueCheckResult: ACTION_NEEDED" /
      "... NOT_DUE ..."), %u+ stopped at the first underscore and
      captured only "ACTION" or "NOT", never the full token. Since the
      result was only ever compared against the literal string
      'ACTION_NEEDED', that comparison could never be true, so
      trigger_duecheck_and_wait() silently returned action_needed =
      false on every single call regardless of what FurrowHelper
      actually reported - MuleLogger was always skipping the pass and
      logging "Nothing due yet", even when furrows were genuinely
      ready. Fixed by changing the pattern to a bracketed character
      set, '(%s*([%u_]+))', which correctly includes underscore and
      captures the whole token. Also extracted the duecheck/startonce/
      recording logic out of run_one_mule into its own
      run_pass_for_current_character() function, and added a new
      //ml test [seed] [fertilizer] command that calls it directly
      against whatever character is already logged in - no Down/Enter/
      Enter, no login_wait_seconds sleep, and no /logout at the end -
      so the furrow pass logic can be tested without navigating from
      character-select and without disrupting the current session.
  v1.5.0 (2026-09-19) - Added optional Records of Eminence
      integration: after each mule's furrow pass (run/skip either
      way), MuleLogger now fires the 'roe' addon's own //roe set
      <config.roe_profile> command (config.roe_profile defaults to
      'unity'; set it to '' to disable this entirely). This is a
      thin trigger only - MuleLogger never creates or saves a
      profile itself, and 'roe' (Cair's ROE addon) has no way to set
      an objective by name without it already having been accepted
      for real at least once, since that addon keeps no ID-to-name
      mapping. One-time setup per desired objective: accept it
      normally in-game (e.g. Unity Communique A), then run
      //roe save <profile name> once. Confirmed via that addon's own
      data/settings.xml that profiles are stored under a single
      <global> section rather than per-character, so a profile saved
      on any one mule is usable via //roe set on every other mule in
      the rotation too - the one-time save doesn't need to be
      repeated per character. No completion signal to watch for
      (roe.lua doesn't log one when done), so this just waits
      config.roe_set_wait_seconds (default 3s) after sending the
      command.
  v1.6.0 (2026-09-19) - Added an optional Unity chat message right
      after the RoE step: config.unity_chat_message (default '.')
      is sent via /u (windower.chat.input('/u ' .. message)) once
      set_roe_objectives() finishes. Unity Communique's actual
      objective is just talking in Unity chat a set number of times,
      so a trivial one-character message satisfies it - no need for
      anything more elaborate. Used windower.chat.input directly
      (the same mechanism this file already uses for /logout) rather
      than simulating individual keystrokes - simpler and already
      proven reliable in this file. Confirmed /u is a valid alias
      for /unity via FFXI's own client slash-command table before
      relying on it. Set config.unity_chat_message to '' to disable.
  v1.7.0 (2026-09-19) - Added a Mog House check before the furrow
      pass: a mule can log back in standing in its Mog House rather
      than the Mog Garden, depending on where it last logged out, and
      there's nothing to harvest/plant there. Checked Windower's own
      res/zones.lua first rather than guessing - Mog House has no
      zone id of its own at all (it isn't listed there; a Mog House
      keeps its home city/nation's zone id), so a zone-id comparison
      can't distinguish it. The correct signal is
      windower.ffxi.get_info().mog_house, a boolean Windower provides
      specifically for this. run_pass_for_current_character now
      checks that right after login: if true, skips
      duecheck/startonce entirely and records
      last_startonce_result = 'skipped_mog_house' instead; if false
      (Mog Garden - zone 280 - or any other/unrecognized zone), the
      furrow pass runs exactly as before. RoE/Unity chat are
      unaffected either way since neither depends on being at the
      furrows.
  v1.8.0 (2026-09-19) - Added an extra logout-wait safety margin for
      unusual logins: KNOWN_ZONE_IDS now lists every district of the
      6 nations that can host a player's Mog House (Aht Urhgan
      Whitegate; Southern/Northern/Port San d'Oria; Bastok Mines/
      Markets/Port Bastok; Windurst Waters/Walls/Port Windurst/Woods;
      Ru'Lude Gardens/Upper/Lower/Port Jeuno; Western/Eastern
      Adoulin) plus Mog Garden itself, cross-checked by name against
      Windower's own res/zones.lua. Mark confirmed 6 of these
      (Whitegate/Port San d'Oria/Bastok Mines/Windurst Woods/Upper
      Jeuno/Western Adoulin) as his actual mules' Mog House zones -
      the other districts of those same nations are included
      defensively since which specific district a character's Mog
      House sits in can vary by account history. If a mule logs in
      anywhere NOT in this set, run_pass_for_current_character now
      flags state.zone_needs_extra_logout_wait, and run_one_mule adds
      config.unusual_zone_extra_logout_wait_seconds (default 30) to
      config.post_logout_wait_seconds before moving to the next
      character - a genuinely unexpected login isn't assumed to
      behave like a routine one. //ml test is unaffected (it never
      logs out).
  v1.9.0 (2026-09-19) - Fixed the Mog House/zone check running far
      too late to be useful: it was inside run_pass_for_current_
      character, which run_one_mule only called AFTER sleeping the
      full config.login_wait_seconds (55s). So a mule that logged in
      at its Mog House correctly got detected and skipped - checked
      against Goldvf's own log (23:39:14-23:39:22, 2026-09-18) - but
      only after sitting through the entire 55s wait for nothing,
      which looked from the outside like there was no zone check at
      all. Restructured so run_one_mule now waits only the new
      config.zone_check_wait_seconds (10s) before calling
      run_pass_for_current_character, which checks the zone
      immediately. Only the confirmed-Mog-Garden branch spends any
      more time waiting - the remainder of login_wait_seconds past
      zone_check_wait_seconds, preserving the original 55s-from-login
      budget for furrow entities to load - while Mog House and
      unusual-zone logins skip straight to RoE/Unity chat and log
      back out within a few seconds instead of ~55. Also added a
      'skipped_unusual_zone' status distinct from 'skipped_mog_house'
      for the third (neither Mog House nor Mog Garden) case. //ml
      test passes a new skip_garden_load_wait=true argument through
      to run_pass_for_current_character so it (already fully loaded)
      never sits through the Mog Garden branch's extra wait either.
  v1.10.0 (2026-09-19) - Added two new ways to run the rotation.
      //ml startfromhere [count] [seed] [fertilizer]: for when Mark
      is already logged into the first mule (rather than sitting at
      the character-select screen) - runs that character's furrow/
      RoE/Unity pass directly (skip_garden_load_wait=true, same as
      //ml test, since it's presumably been logged in a while
      already), logs out via the new shared logout_current_character()
      helper (pulled out of run_one_mule's own tail), then continues
      the normal character-select rotation starting at mule 2.
      //ml loop [count] [seed] [fertilizer]: like //ml start, but
      never stops after `count` mules - mule_loop now takes an
      optional start_index (used by startfromhere to begin at mule 2)
      and loop_forever flag (used by loop) that wraps back to mule 1
      once the count is reached and keeps going until //ml stop.
      Relies on the character-select list itself wrapping from the
      last character back to the first on a further Down press, same
      as every other mule-to-mule transition here.
  v1.10.1 (2026-09-19) - Fixed a real bad zone reading Mark caught
      live: Fishvfi logged 'Zone: Mog Garden (Mog House)' right
      after login and skipped a furrow pass - Mog Garden and Mog
      House are mutually exclusive (in_mog_garden already required
      NOT mog_house), so get_info()'s zone id (280, Mog Garden) and
      mog_house flag (true) were contradicting each other, meaning
      one of them hadn't caught up yet. Added a retry: when that
      specific impossible combination shows up, re-reads both fields
      together once per second for up to the new
      config.zone_check_retry_seconds (6s) before deciding anything,
      instead of trusting whichever reading came back first. Which
      field was actually stale isn't assumed either way - could be a
      real Mog House with a leftover Mog Garden zone id, or a real
      Mog Garden with a leftover mog_house=true - so this just waits
      for them to agree. If they still disagree after retrying, it
      falls through to the same in_mog_house-first behavior as
      before, but the log line now says so explicitly instead of
      silently trusting an unresolved reading.
  v1.10.2 (2026-09-19) - v1.10.1's retry (wait up to 6 more seconds
      for zone id/mog_house to agree) didn't fix it: Mark's own
      screenshot showed mog_house still reading true a full 8+
      seconds after the client's own "=== Area: Mog Garden ==="
      banner had already appeared (Bonevf) - so it isn't a brief
      race at all, mog_house just cannot be trusted while actually
      standing in Mog Garden. Fixed structurally instead of by
      waiting longer: Mog Garden has its own exclusive zone id (280)
      that nothing else uses, so in_mog_garden is now just
      zone_id == MOG_GARDEN_ZONE_ID, checked first and unconditionally
      - mog_house is only consulted for in_mog_house when the zone
      ISN'T Mog Garden (still needed there, since a home city's
      outdoor zone id is shared with its Mog House). Removed the
      now-unused config.zone_check_retry_seconds and the retry loop
      entirely.
  v1.11.0 (2026-09-19) - Added //ml status's per-mule report: last
      login time, furrow count/state, and seed count for every
      character this addon has ever logged into. Reads two files
      directly rather than tracking a duplicate copy of the data -
      this addon's own settings.xml (for the login/pass history it
      already saved per mule) and FurrowHelper's settings.xml (for
      furrow state/seed count, via the new read_flat_settings_xml
      mini-parser - Windower's own config.load() only ever exposes
      the current character's section, not every character's, so
      reading either file cross-character needed going around it).
      FurrowHelper's own seed-count tracking (record_seed_inventory,
      called from 'duecheck') was added in FurrowHelper v1.20.0
      specifically to support this. FurrowHelper's data path is
      derived from this addon's own windower.addon_path by swapping
      in config.furrowhelper_addon_folder, since the two addons have
      no direct Lua link to each other.
  v1.12.0 (2026-09-19) - //ml status now shows each furrow's rank
      (FurrowHelper v1.22.0's new furrow_N_rank) and is significantly
      more compact per Mark's request: short state/result labels
      (STATE_ABBR/RESULT_ABBR - e.g. "grow" instead of
      "growing_unfertilized", "not due" instead of
      "skipped_not_due"), no per-furrow or per-seed timestamp (just
      the one login time per mule, trimmed to "MM-DD HH:MM" via the
      new compact_datetime()), and a plain "F1 R4 grow" token per
      furrow instead of a full sentence. One line per mule either
      way, just a much shorter one.
  v1.13.0 (2026-09-19) - FurrowHelper renamed its 'startonce'
      command to 'full' (see FurrowHelper's own v1.26.0 changelog
      entry) - updated the command this addon actually sends
      (windower.send_command('fh full'), was 'fh startonce') plus the
      comments/help text describing it. Internal field/function names
      here (last_startonce_result/at/epoch, record_startonce_result)
      were intentionally left as-is - they're this addon's own saved
      data in data/<CharacterName>.xml, and renaming them would just
      be churn with no user-visible effect. IMPORTANT: FurrowHelper
      and MuleLogger must be reloaded together after this change -
      an old FurrowHelper still expecting 'startonce' won't recognize
      'fh full', and a new FurrowHelper no longer has 'startonce' for
      an old MuleLogger to call.
  v1.14.0 (2026-09-20) - Switched MuleLogger from FurrowHelper to
      GardenHelper (Mark: "yes, please make the switch" - GardenHelper
      now covers the whole Mog Garden, not just furrows, and gained
      its own whole-garden //gh duecheck in its v1.8.0). Changes:
        * trigger_duecheck_and_wait now sends 'gh duecheck' (was
          'fh duecheck') - this already accounts for vein/pond/grove/
          flotsam/net being due today, not just furrow timing, so a
          mule is no longer skipped just because its furrows still
          have days left on a long growth timer.
        * run_pass_for_current_character now sends 'gh full' (was
          'fh full') - runs GardenHelper's full documented pass order
          (furrows, sell/Treasury, vein, pond, sell, grove, sell,
          crystals, flotsam, net, sell) instead of furrows alone.
        * The pass-complete watcher now matches EITHER 'Single pass
          complete' or 'Full Mog Garden pass complete' - GardenHelper's
          'full' command ends with the latter, not the former (which
          is still used by its furrow-only 'furrowfull'). Kept both so
          this doesn't silently break again if a future command choice
          changes back.
        * The //ml stop courtesy stop now sends 'gh stop' (was
          'fh stop').
        * config.furrowhelper_addon_folder renamed to
          config.gardenhelper_addon_folder, default changed to
          'GardenHelper' - this is the path show_mule_status_report
          derives the sibling addon's data/settings.xml from, so //ml
          status now reads GardenHelper's live furrow/seed data
          instead of FurrowHelper's (which GardenHelper's own furrow
          logic keeps writing under the same field names - see
          GardenHelper's FurrowHelper-fork origin - so no other
          changes were needed on the reading side).
      Internal field/function names (last_startonce_result,
      record_startonce_result, etc.) were again intentionally left
      as-is - MuleLogger's own saved data, unaffected by which addon
      it's asking. IMPORTANT: GardenHelper and MuleLogger must be
      reloaded together after this change - an old FurrowHelper alone
      (with no GardenHelper loaded) can no longer serve MuleLogger's
      'gh duecheck'/'gh full' commands at all.
  v1.15.0 (2026-09-20) - Rewrote show_mule_status_report (//ml status)
      to a compact pipe-delimited per-mule, per-module line, per
      Mark's own spec: "ClothVF | Furrows: 2, R2, H@ 9/19/26 3:15am |
      Vein, R2, D | Pond, R2, S | ..." (Furrows, then Vein/Pond/Grove/
      Flotsam/Net in that order - crystals left off, same as //gh
      status, since harvest_crystals isn't implemented yet). Reads
      entirely from GardenHelper's saved_status via the existing
      read_flat_settings_xml cross-addon read, now depending on
      fields GardenHelper's new sync_module_status_flags() (added in
      its own v1.18.0/v1.19.0) snapshots there: <prefix>_disabled,
      <prefix>_done_today, <prefix>_last_rank for vein/pond/grove/
      flotsam/net, plus furrow_disabled/furrow_next_ready_at/
      furrow_N_state/furrow_N_rank for the Furrows column. The H@
      timestamp is the NEXT harvest-ready ETA (not a last-done
      timestamp) - Mark's own choice from an AskUserQuestion asked
      this session, over last-done/last-planted/both, since a
      forward-looking ETA is the more actionable thing for a
      mule-rotation script deciding whether a visit is worth it yet;
      shows the literal 'READY' when GardenHelper reports a furrow as
      immediately actionable.
      Added a small per-module status-code scheme, letters per Mark
      (2026-09-20: "U can be used for unknown. D is for Done today."):
      S = disabled via character_module_overrides, U = no data
      recorded yet, D = done today, N = recorded/enabled but not done
      yet today (N is this addon's own choice to fill the one gap
      Mark's message left unstated - easy to rename if he wants a
      different letter). Added rank_display() ('R<rank>'/'R?') and
      module_status_code() as small shared helpers so all six columns
      (Furrows + the five daily modules) go through the same logic.
      Dropped the old report's login time, last-pass result, and seed
      count columns (STATE_ABBR/RESULT_ABBR/compact_datetime removed
      as now-unused) - Mark's new spec doesn't mention them, so this
      follows it literally rather than guessing he still wants them;
      easy to add back (e.g. as a second line per mule) if he does.
      IMPORTANT: GardenHelper and MuleLogger must be reloaded together
      after this change - //ml status now reads saved_status fields
      (furrow_next_ready_at/epoch, *_disabled, *_done_today) that only
      exist once GardenHelper v1.18.0+ has run and called
      sync_module_status_flags() at least once.
  v1.16.0 (2026-09-20) - Tightened //ml status's format again per
      Mark, right after v1.15.0 shipped: "okay, lets try another
      format.. that is soo much info" - dropped rank from every
      column entirely and switched to Mark's preferred compact
      separators ("I think I like the commas more" over a
      space-separated alternative he also offered): no spaces around
      '|' between columns, a bare comma between each label and its
      code/timestamp. New format: "Clothvf|Furrows,H@ 9/19/26
      3:15am|Vein,D|Pond,S|Grove,D|Flotsam,D|Net,D". Removed the now-
      unused rank_display() helper and the furrow-rank/module-rank
      lookups from show_mule_status_report - the D/U/S/N status
      letters and the H@ ETA carry the useful information on their
      own, per Mark's own reaction to the rank-inclusive version.
  v1.17.0 (2026-09-20) - Two more //ml status refinements, per Mark:
      (1) "we need to change the order of the characters to match the
      order that I created them... use the order that's in the
      character_module_overrides, that seems to be the same order.
      Maybe build a separate order config for that." Added
      config.character_order, this addon's own ordered list of
      character names (copied from GardenHelper's
      character_module_overrides table, which happens to already be
      in Mark's creation order) - kept as a separate list here rather
      than reading GardenHelper's table directly, since that table's
      real job is per-character module on/off switches, not row
      order, and won't necessarily list every mule forever.
      show_mule_status_report now sorts by each name's position in
      character_order instead of alphabetically; any mule not yet
      added there still shows, just alphabetically after every listed
      one, so a brand new mule is never silently dropped.
      (2) "we also need to try to space them the same, so Vein Status
      is direct above each other on each row... that way it
      looks/reads like a table... and my eyes can quickly find any
      discrepancies." show_mule_status_report now builds every row's
      fields first, tracks the widest character name and widest
      Furrows code across the whole list, then right-pads both with
      spaces so every row's '|Vein,' (and everything after it) starts
      in the same column - Vein/Pond/Grove/Flotsam/Net didn't need
      their own padding, since their labels and single-letter D/S/U/N
      codes are already the same width on every row once the name and
      Furrows columns line up.
  v1.18.0 (2026-09-20) - //ml status's column padding now estimates
      on-screen text width instead of just counting characters, per
      Mark after seeing v1.17.0's plain char-count padding in game:
      "close. Work on the padding some more." FFXI's chat log uses a
      proportional font (not monospaced), so a wide name like
      Shadowhammer and a narrow one padded with plain spaces to the
      same CHARACTER count don't actually end up the same PIXEL width
      - spaces are narrower than most letters, so short names were
      ending up visually shorter than the padding intended, throwing
      off the Furrows/Vein/Pond/etc. column starts slightly.
      Added estimate_width()/char_weight() (a rough relative-width
      table - narrow for i/l/j/f/t/punctuation/space, wide for
      m/w/M/W, a bit more for other uppercase and digits, 1.0
      baseline otherwise) and pad_to_width(), which pads by
      estimated width instead of raw length. This is still an
      estimate, not FFXI's real glyph metrics (Windower doesn't
      expose those to an addon) - it should land noticeably closer
      than before, but likely still isn't pixel-perfect. The
      guaranteed-exact fix, if this still isn't enough, is switching
      the Windower console to a monospace font (e.g. Consolas) -
      character-count padding is already exact once the font itself
      is fixed-width.
  v1.19.0 (2026-09-20) - Added //ml finish, per Mark: "when we are in
      the middle of //ml loop or //ml start... [have it] finish with
      the current character, logs that character out, then
      stops/kills the process." Softer than the existing //ml stop,
      which can leave the current mule logged in mid-pass if it gets
      interrupted before its own logout step (it aborts wherever
      state.running is next checked inside run_pass_for_current_
      character/run_one_mule, and also sends GardenHelper a
      courtesy 'gh stop'). //ml finish instead sets a new, separate
      state.finish_requested flag that NOTHING inside the current
      mule's pass/logout checks - only mule_loop's own top-of-loop
      condition does, between mules - so the mule already in
      progress always runs to its completely normal finish (pass,
      post_pass_buffer_seconds, logout_current_character), and only
      then does mule_loop stop instead of continuing to the next
      mule. Reset alongside state.running at the start of every
      start/startfromhere/loop/test run, so a stale flag can never
      carry over from a previous run. //ml status now also shows
      "finishing this mule, then stopping" while one is pending, and
      //ml help documents the new command.
  v1.20.0 (2026-09-20) - Added a stuck-loop detector after
      investigating a crash Mark reported ("I am sure it was ML or
      GH that caused it. Looks like last action was on GearVF this
      morning around 8:19am"). The logs showed exactly what
      happened: from ~04:43 to ~07:16, Gearvf was logged into once
      per full 16-character rotation (healthy - 20-40 minutes apart,
      as expected). Starting at 08:07:51, Gearvf was logged into 20
      MORE times in a row, roughly every 25-29 seconds, over the
      next ~12 minutes - the character-select cursor had stopped
      advancing to the next character (Craftvf) and MuleLogger had
      no way to notice, so it just kept re-running the same login/
      RoE/Unity/logout/zone cycle on Gearvf alone at a MUCH faster
      pace than a normal rotation ever would. The log cuts off
      mid-cycle at 08:19:46 (right after the Unity chat line, with
      no further output at all) - consistent with the client
      crashing at that exact point. Reviewed both addons' Lua for
      the classic causes of a slow leak (tables that grow without
      ever being cleared, event handlers or texts/UI objects
      recreated every loop instead of once) and found none - GH's
      state.captured_lines is reassigned to a fresh {} at the start
      of every capture, and every windower.register_event call in
      both addons is top-level (registered once at load), not inside
      any loop. So this wasn't a classic addon-side Lua memory leak;
      it was 20 back-to-back login/zone-load cycles compressed into
      12 minutes instead of being spread across hours, which is
      exactly the kind of stress known to surface FFXI's own
      longer-session client instability faster than normal use would
      - Mark's "ran for hours, must be a leak" instinct and this
      finding point at the same underlying stressor (heavy repeated
      zone/login churn), just compressed into a much shorter window
      than he'd assumed.
      Since the actual game-side reason the cursor stopped advancing
      isn't visible to an addon, this adds a defensive guard instead
      of a root-cause fix: run_pass_for_current_character now tracks
      state.last_mule_name/repeat_login_count, and if the SAME
      character logs in config.max_consecutive_repeat_logins times in
      a row (default 2 - so the 3rd consecutive repeat trips it), it
      logs a loud error naming exactly what happened and sets
      state.running = false instead of continuing to hammer the same
      cycle for another 12+ minutes unnoticed. Reset alongside
      state.running/finish_requested at the start of every start/
      startfromhere/loop/test run. This won't fix whatever made the
      cursor stick, but it turns "20 silent repeats ending in a
      crash" into "a clear error after 3 repeats and a clean stop."
  v1.21.0 (2026-09-20) - Compacted //ml status further, per Mark
      after seeing it in game with real data: "we need to compact
      this //ml status more somehow." Four changes: (1) "Furrows" ->
      "Furrow" and "Flotsam" -> "Flot" labels. (2) format_short_
      datetime drops the year - "drop the year from the date for H@
      furrow, i.e. 'Furrow H@ 9/20 4:26pm'" (was "9/20/26 4:26pm").
      (3) Comma separators replaced with a plain space throughout -
      "try to remove the ',' comma from the //ml status" (matches
      his own example: "Furrow H@ ...", not "Furrow,H@ ..."). (4)
      Stopped padding the Furrow column to a shared width across all
      rows - per Mark, after seeing it live: "fix spacing for those
      that have no furrow or garden yet.. way too much spacing" - a
      bare 'U'/'S' padded out to match a full timestamp like
      "H@ 9/20 4:26pm" left a large, wasted gap on every character
      with no furrow data yet. The name column keeps its own padding
      (names are all comparably short, no similar blowout), and
      Vein/Pond/Grove/Flot/Net still line up with each other on every
      row since their labels/single-letter codes are already
      identical width - only the Furrow column's own width now
      varies row to row instead of being forced to match the widest
      timestamp in the whole list.
  v1.22.0 (2026-09-20) - Release-stability review pass, per Mark:
      "please review the entire ML and GH code for continuous use..
      look for memory leaks, cpu utilization issues, nil values,
      possible errors, or issues in the login... This will be a
      release version so I am going for max stability and polish."
      No classic memory leak was found (state/config are fixed-shape
      tables that never grow, every register_event call is top-level/
      registered once, no texts/primitives usage at all) and no
      busy-wait/unbounded loop either (every polling while loop
      sleeps and has both a timeout and a state.running check) - but
      three real issues around the recent crash/repeat-login guard
      were found and fixed:
      (1) post_logout_wait_seconds (8s) was the one fixed-sleep value
      in the whole file never revisited since v1.0.0, despite gating
      the riskiest transition (server round-trip back to a
      responsive character-select screen) - directly consistent with
      the crash symptom (Gearvf re-logged into 20 times in a row):
      if that wait is ever too short, the following Down press can
      land before character-select is ready and get dropped, so
      Enter/Enter just re-confirms login on the character that just
      logged out. Windower has no API to actually verify character-
      select readiness, so this can only be a tuned constant, not a
      real check - raised to 12s as a safety margin. The v1.20.0
      repeat-login guard remains the actual safety net for whenever
      this still isn't enough.
      (2) The v1.20.0 repeat-login guard (state.last_mule_name/
      repeat_login_count) only tracked repeats INSIDE its `if player
      and player.name` branch - a cycle where get_player() came back
      nil at the checkpoint (login never actually completed, a
      related-but-different symptom of the same stuck-cursor family)
      skipped the tracking entirely, silently defeating the guard for
      that case. Added a second, independent counter,
      state.consecutive_nil_player_count, with its own threshold/stop
      for exactly this case.
      (3) //ml stop only cleared state.running, never
      state.finish_requested - if a //ml finish was already pending
      and //ml stop then landed mid-pass (before that mule's own
      logout step ran), mule_loop's post-loop branch would still
      report "Finished the current mule and logged it out" even
      though the mule was actually aborted mid-pass and could still
      be logged in. //ml stop now also clears finish_requested.
  v1.23.0 (2026-09-21) - //ml status name-column padding reverted
      from weighted-estimated-width back to plain character-count
      padding, per Mark's follow-up screenshot: "all the characters
      under Shadowhammer have too much spacing." The v1.18.0 weighted
      model (char_weight/estimate_width/pad_to_width) guessed at
      per-character pixel widths to improve on plain character-count
      padding, which had only gotten "close" - but Shadowhammer's two
      'm's, one 'w', and leading uppercase 'S' pushed its estimated
      width far higher than its actual character count, so every
      shorter name (Fishvf, Woodvf, etc.) was padded out by well
      over a dozen extra spaces trying to match it - much worse than
      the plain-count version it replaced. Removed char_weight/
      estimate_width/pad_to_width/NARROW_CHARS/WIDE_CHARS/
      SPACE_WEIGHT entirely (they had no other callers) and replaced
      with a simple pad_to_length(s, target_len) using #s directly.
      Still won't be pixel-exact, since the Windower console's font
      isn't monospace, but should be back to the "close" alignment
      Mark saw before the weighting experiment, without the sudden
      12+ space overshoot on shorter names.
  v1.24.0 (2026-09-21) - Added cross-character "reset" commands
      mirroring GardenHelper's own new per-character //gh <module>
      reset (added in GardenHelper v1.24.0 the same day), per Mark:
      "similarly, please create those functions for ml as well, so
      '//ml pond reset' would reset ALL character status on the
      pond. Do that for all garden functions as well."
      - //ml vein/pond/grove/flotsam/net/crystals reset - clears
        that module's *_last_harvested_date/_at (and *_done_today,
        except crystals which has no such field) for EVERY character
        in GardenHelper's own settings.xml in a single pass, instead
        of needing to log into each mule to run //gh <module> reset
        individually. New reset_gardenhelper_module_for_all(prefix).
      - //ml furrow reset [1|2|3|all] - furrows have no once-per-day
        "done today" concept, so (matching //gh furrow reset's own
        differently-shaped behavior) this instead clears the given
        furrow number's (or all furrows') recorded state/checked
        timestamp back to "never checked" for EVERY character, plus
        furrow_next_ready_at/epoch, which is stale the instant any
        furrow resets. New reset_gardenhelper_furrow_for_all(furrow_
        arg).
      - Both write cross-addon into GardenHelper's own settings.xml
        via a new, narrowly-targeted reset_fields_in_settings_xml(path,
        field_assignments) - NOT a general XML writer or a full
        parse-modify-reserialize round trip: it finds each named
        field inside each character's own section (skipping the
        non-character 'global' template section) and replaces ONLY
        that field's value in place, leaving every other field, and
        the file's structure/indentation/ordering, untouched. Reuses
        the same MuleLogger[/\\]?$ addon-path swap show_mule_status_
        report already uses to find GardenHelper's data folder cross-
        addon (new get_gardenhelper_settings_path() factors that
        derivation out for both the existing read and this new
        write).
      - Since MuleLogger has no harvesting logic of its own, //ml
        vein/pond/grove/flotsam/net/crystals/furrow now ONLY accept
        a "reset" sub-command - anything else is an error pointing at
        GardenHelper's own //gh <module> for the real automation.
      - reset_fields_in_settings_xml's "blank this field" case uses
        the Lua boolean `false` as its sentinel, not `nil` - caught
        by testing this function against a real copy of Mark's own
        settings.xml before shipping it: a table constructor entry
        like `{field = nil}` is never actually stored (Lua drops a
        nil-valued key silently, indistinguishable from the key not
        existing at all), so the first version's pairs() loop just
        skipped every "blank" assignment entirely - pond_done_today
        correctly flipped to the STRING 'false', but pond_last_
        harvested_date/_at silently stayed untouched. Verified fixed
        by re-running the same real-data test: all 13 characters'
        targeted fields blanked/reset correctly, byte-identical
        everywhere else (checked field-by-field against the original
        file, including the untouched 'global' section and every
        other furrow number).
      - Documented all of the above in //ml help.
  v1.25.0 (2026-09-21) - Release-stability review pass (2nd), per
      Mark: reviewed the whole file for memory leaks/nil values/crash
      issues/logic issues after the reset-command work above. A
      sub-agent review of the whole file found no memory leaks, no
      unlocalized-global leaks, and no unguarded nil crashes anywhere,
      including in the stuck-login safety guard and the main mule
      rotation loop. It flagged reset_fields_in_settings_xml (the new
      cross-addon settings.xml writer added in v1.24.0) as the single
      highest-risk piece of code in the file, since it edits Mark's
      real, shared, live data file directly - fixed three real issues
      there and one adjacent one:
      - reset_fields_in_settings_xml used to open the live settings.xml
        for writing and overwrite it in place - io.open(path, 'w')
        truncates the file to zero bytes the instant it's called, so a
        disk-full condition, an antivirus lock, or the client/OS
        crashing between that open and the final close (a real
        possibility during an unattended multi-hour run) could have
        left GardenHelper's ENTIRE settings.xml - every character's
        data, not just the ones being reset - truncated and unreadable,
        with no way to recover it. Now writes the new content to a
        temp file first, confirms the write and close both actually
        succeeded, and only then swaps it into place with a pair of
        near-instant rename() calls; the previous file is kept as
        settings.xml.bak (a recovery copy) rather than deleted, and is
        automatically restored if the final swap itself somehow fails,
        so a run never ends with no settings.xml at all. Verified
        against a real copy of Mark's own settings.xml: same targeted
        fields reset correctly, file byte-identical everywhere else,
        and a valid .bak matching the pre-reset original left behind.
      - reset_gardenhelper_furrow_for_all(furrow_arg) had the same gap
        GardenHelper's own reset_furrow_status just got fixed for: any
        numeric argument (0, 4, 99, 2.5) passed as a "valid" furrow
        number, silently blanking every character's furrow_next_ready_
        at/epoch for a reset that otherwise did nothing. Now rejects
        anything outside 1-3 (or non-integer) with an error.
      - The new //ml <module> reset and //ml furrow reset commands
        could run while a mule rotation (//ml start/loop) was active,
        racing against GardenHelper's own concurrent save on the
        currently-logged-in mule - both do an unsynchronized whole-file
        read-modify-write on the same settings.xml with no locking, so
        whichever save landed last could silently overwrite the other.
        Both reset commands now refuse to run while state.running is
        true, pointing at //ml stop/finish first.
      - reset_fields_in_settings_xml built its field-name search
        patterns from the field name directly, unescaped - every
        current caller only ever passes hardcoded, safe names, so this
        never actually misbehaved, but a future field name containing
        a Lua pattern-magic character (. % - + * ? ^ $ ( ) [ ]) could
        have matched something unintended. Added an
        escape_lua_pattern() helper and applied it to the search side
        (the replacement side was already escaped correctly).
      - Documented none of the above in //ml help, since none of it
        changes any command's syntax or behavior from the player's
        perspective - only its safety under failure.
  v1.26.0 (2026-09-21) - Two timing bumps, per Mark: "we need a
      longer wait after the unity roe is done and unity chat '.' is
      sent. lets do 5 sec. Then logout. Then increase the wait until
      the script starts over again also."
      - config.unity_chat_wait_seconds: 1 -> 5. This is the wait
        inside send_unity_chat_message(), right after sending '/u .'
        and before run_pass_for_current_character returns - more
        margin for the message to actually land before the pass moves
        on toward logout (which still follows via the existing
        post_pass_buffer_seconds buffer, unchanged).
      - config.post_logout_wait_seconds: 12 -> 15. This is the wait
        after /logout before the next mule's login begins (Down/
        Enter/Enter at character-select) - Mark asked to raise it
        further but didn't give an exact number, so asked and got 15s
        (a +3s bump, matching the size of the previous 8->12 increase
        from the 2026-09-20 release-stability pass).
  v1.27.0 (2026-09-21) - Added //ml smart, per Mark's own brainstorm
      and follow-up answers this session. Goal: get as many garden
      harvests done per day as possible while minimizing real
      logout/login churn on the client ("we will only logout/login
      when there is some activity needed" - less stress/strain on
      the client) and while letting Mark actually watch chat instead
      of sitting at a blank character-select screen.
      New persisted per-character data (this addon's own
      settings.xml): last_login_day (JST-shifted garden-day string,
      set by record_login every time any command logs into a
      character) and last_zone_id/last_zone_checked_at (set by new
      record_zone(), called from run_pass_for_current_character right
      after it reads the zone live - every command that logs
      anyone in now keeps this fresh, not just //ml smart).
      New character-select navigation: down_presses_between()/
      navigate_and_login() compute exactly how many Down presses move
      the cursor from whoever's currently logged in to any named
      target character and press them, relying on two things Mark
      confirmed: the cursor always stays parked on the last character
      actually logged into, and config.character_order's own listed
      order IS the real on-screen top-to-bottom list order (with
      wraparound at the bottom). Every other command in this file
      only ever presses Down once per mule and lets the list wrap on
      its own - this is the first absolute jump.
      Scheduling: pick_next_smart_target() reads this addon's own
      cross-character data plus GardenHelper's (exactly how //ml
      status already reads both) and picks who to visit next with no
      login required, in three tiers - (1) a character with an
      unknown zone, unknown data for any garden module, or furrows
      already ready now; (2) a character confirmed NOT in the Mog
      Garden that hasn't had its once-per-JST-day login/RoE/Unity
      visit yet today; (3) nothing due - wait for the soonest of a
      Mog Garden character's own furrow ETA or the next JST reset.
      Ties within a tier go to whichever character is first in
      config.character_order. The actual visit itself reuses
      run_pass_for_current_character() unchanged - GardenHelper's own
      reconcile_furrow_data still checks furrow count live every
      time (Mark: "when going to do furrows, it always checks on how
      many are there before proceeding" - already true, no new code
      needed for that part), and RoE/Unity still always run
      regardless of zone, same as every other command.
      smart_loop() stays logged into whoever it's already on while
      waiting (Mark: "I would prefer to have a character logged in
      when in wait mode... so I can at least see chat") instead of
      logging out to character-select, and only logs out/navigates
      when something is actually due right now - including skipping
      navigation entirely and just running the pass directly when
      the due character IS already the one it's sitting on. Announces
      the current wait in chat (log(), same as every other message in
      this file - visible only to Mark's own client, never /say or
      console) every config.smart_status_interval_seconds (new
      config, default 300s/5min per Mark, "make this an updatable
      config"), and announces "Logging out, then into X to <action>"
      right before it actually acts. //ml stop/finish both work on it
      for free - it's driven by the same state.running/
      finish_requested flags and checkpoints every other loop here
      already uses.
      Also, per Mark ("all independent commands... They are all same
      level of priority, and if one is running, the new one should
      cancel the previous running ones"): start/startfromhere/loop/
      test/smart no longer refuse to start while another of them is
      already running - new cancel_current_run_if_any() performs the
      same cooperative stop //ml stop itself does (state.running =
      false, a courtesy 'gh stop', a brief pause for the old run to
      actually unwind) and then the new command proceeds. //ml
      <module> reset and //ml furrow reset are NOT included in this -
      those still refuse outright while a run is in progress, same as
      before (Mark's own wording was specifically about the run/loop
      commands, and auto-cancelling a live run just to do a data
      reset seemed like an unwanted extra side effect of a command
      that's meant to be a quick, targeted edit).
      //ml status: new Login column (U/D/N, same convention as
      module_status_code - Mark: "use the same format and letters
      for the status"), reading this addon's own new last_login_day
      field via new login_status_code(). Also added a NICKNAMES table
      (Shadowhammer -> Shadow) to display_name(), per Mark: "use a
      nickname for the long character shadowhammer... align/compress
      the chat response" - shortens the single widest name, which was
      forcing every other row's own padding wider than it needed.
      Confirmed via luac5.1 -p. The scheduling/navigation logic
      itself can only really be confirmed by Mark watching //ml smart
      run for real - in particular the character-select cursor
      assumptions (always parks on the last-used character;
      config.character_order's order matches the real on-screen
      order exactly) are foundational to it and worth double-checking
      against an actual jump across two or more mules.
      One open gap worth flagging: the once-per-day login/RoE/Unity
      visit is currently scoped to characters NOT in the Mog Garden
      (exactly as Mark specified) - an in-Mog-Garden character with a
      long furrow grow time (character_overrides can run up to ~48h)
      could go more than a day between visits, and so more than a day
      between RoE/Unity credit, since nothing currently forces a
      daily visit for garden characters the way it does for
      non-garden ones. Not implemented since Mark didn't ask for a
      guaranteed daily minimum for garden characters specifically -
      flagging in case that's actually wanted too.
  v1.28.0 (2026-09-21) - Replaced //ml smart's priority scheme with
      Mark's own finalized 3-tier spec, superseding v1.27.0's draft:
      Tier 1 - furrows ready to harvest. Tier 2 - once Tier 1 is
      empty: hasn't had today's login/RoE/Unity visit yet, regardless
      of zone (an unknown-zone or unknown-data character always
      qualifies here too, since it has no recorded login either - no
      separate "unknown data" tier needed anymore, the visit itself
      refreshes it). Tier 3 - once Tiers 1-2 are empty: already has
      today's login, confirmed in the Mog Garden, but still has some
      OTHER daily module (vein/pond/grove/flotsam/net) not done
      today. Ties within any tier go to the first character in
      config.character_order (Mark: "start with the order of the
      list of characters provided, do them in order" - now applies
      uniformly across all three tiers, not just furrows).
      pick_next_smart_target() rewritten as three straight passes
      over config.character_order (return on first match) instead of
      the old single-pass tier/epoch comparison - simpler now that
      tiers 1-3 are always "due right now" (epoch = now) rather than
      needing epoch comparisons except in the final wait case.
      Also fixes a real gap Mark's tier 2/3 spec exposed: GardenHelper's
      //gh duecheck (which run_pass_for_current_character always
      asked before deciding whether to run 'gh full' at all) only
      ever looks at FURROW status - it has no idea whether vein/pond/
      grove/flotsam/net are done today. So a Tier 2 or Tier 3 visit
      (chosen specifically because furrows AREN'T what's due) would
      hit that gate, see furrows aren't due, and skip the whole pass
      - never touching the very module it was sent there for. New
      force_full parameter on run_pass_for_current_character skips
      that gate entirely and always runs 'gh full' when in the Mog
      Garden - used by both of //ml smart's own call sites (already
      logged in, and after navigating), since by the time smart_loop
      gets there pick_next_smart_target has already decided the visit
      is worthwhile for a specific known reason. start/loop/
      startfromhere/test are unaffected - they still use the
      furrow-only duecheck gate exactly as before, since they visit
      every mule on a fixed schedule regardless of why and the gate
      just saves time on one with nothing to do.
      Confirmed the "stay logged in during any wait, however long"
      behavior added in v1.27.0 is exactly what Mark wants (asked
      given the new tiers could produce much longer waits than a
      single furrow cycle) - "Yes please stay logged into a character
      so I can see the 5m updates in the chat" - so no change needed
      there, this just confirms v1.27.0's smart_loop already got it
      right. Confirmed via luac5.1 -p.

  v1.32.0 (2026-09-21) - Two fixes from Mark. (1) "I want the time to
      be accounted for with //ml smart and other ML commands as well,
      because someone could try to run the command 5 seconds after
      logging in, and that would fail if it kicked off GH commands
      right away" - run_pass_for_current_character's
      skip_garden_load_wait path (used by //ml startfromhere/test,
      and //ml smart's "already here, staying logged in" branch) used
      to skip the furrow-entity-loading wait UNCONDITIONALLY, trusting
      the caller that the character had already been logged in a
      while. Added state.last_arrival_epoch (new 'login'/'zone
      change' event handlers, mirroring GardenHelper v1.57.0) so this
      path now checks REAL elapsed time instead - still an instant
      no-op once enough time has genuinely passed, but now actually
      waits out the remainder if //ml smart/startfromhere gets run
      moments after a real login/zone change.
      (2) "just as 'ml smart' is posting its message about next
      character and steps, I want to read that... and its logging out
      so fast I can't read it" - //ml smart's "Logging out, then into
      X to Y" announcement used to fall straight into the actual
      logout with no pause at all. Added a 5s pause (new
      config.smart_announce_wait_seconds) right after that line prints
      and before the logout actually starts.

  v1.31.0 (2026-09-21) - Fixed //ml smart waiting 942 minutes for
      the next JST reset while several characters' own furrows had
      already passed their H@ time (Mark, screenshot: Fishvf showed
      H@ 9/21 1:54pm at a 4:18pm log timestamp, several others
      similarly in the past, yet Tier 1 never fired). Tier 1 only
      matched the literal string 'READY' in furrow_next_ready_at,
      which GardenHelper only writes when its own
      sync_module_status_flags() happens to run WHILE a furrow is
      already ready - for mules nobody is actively re-checking, that
      string is just whatever was stored the last time the character
      was actually visited (a future timestamp back then), and
      nothing re-evaluates it against the current time once that
      timestamp passes. Tier 1 now also matches a stored
      furrow_next_ready_epoch that has already passed, same numeric
      check Tier 4 already used for its own soonest-future-ETA
      fallback.

  v1.30.0 (2026-09-21) - Two data/text fixes from Mark's real //ml
      smart run. (1) last_login_day/last_roe_set_day - hand-populated
      into settings.xml earlier this session for all 16 characters -
      had only ever landed in the <global> fallback section, never in
      any individual character's own block (a mistake in that one-off
      population script, not an addon bug), so every character read
      back an empty last_login_day and //ml status showed "Login U"
      across the board, and //ml smart kept treating Shadowhammer (and
      everyone else) as never having logged in today. Fixed directly
      in settings.xml - both fields now set per-character too.
      (2) Tier 2's "Staying logged in as X to get today's login credit
      (and any other activities due)" message (Mark, screenshot with a
      red box: "remove the lines highlighted in red.. they are assumed
      and not needed here") - the "(and any other activities due)"
      part was baked-in boilerplate regardless of whether anything
      else was actually due; in Mark's screenshot, Vein/Pond/Grove/
      Flotsam/Net had all already skipped as done and furrows weren't
      due, so the phrase was just wrong that run. Tier 2 firing only
      confirms the login credit itself is due - Tier 3 (the next
      block down) is what actually checks other daily modules - so
      removed the assumed parenthetical from Tier 2's action string.

  v1.29.0 (2026-09-21) - RoE set is now once-per-garden-day, not
      every single pass. Mark, after his first real //ml smart run
      on shadowhammer: "I think I noticed that the RoE Set Unity
      steps are processing on every gh full... It only needs to be
      done once a day. We need to track that in data so we don't
      waste time and chat lines re-setting roe unity. We DO however
      want to unity chat... every 'gh full'... so everytime we go in
      to a character... we want to send a unity chat." New
      mule_status field last_roe_set_day (JST-shifted garden-day
      string, same pattern as last_login_day) plus record_roe_set(),
      called from inside set_roe_objectives right after it actually
      fires. set_roe_objectives now returns immediately (no log
      line, to actually cut chat spam rather than trade one line for
      another) if today's date is already recorded.
      send_unity_chat_message is completely untouched - still fires
      on every single pass, exactly as Mark wants, since Unity chat
      can take several logins to land.
      Also see GardenHelper v1.46.0 for the other half of what was
      actually behind "it tried to process like GH FULL over and
      over" - a stale cross-addon status mirror, not this RoE
      re-firing (which was real spam, but not what caused the
      repeated full passes).
      Confirmed via luac5.1 -p; the actual once-a-day behavior can
      only really be confirmed by Mark running //ml smart again
      across more than one visit to the same character on the same
      day.


  v1.33.0 (2026-09-21) - Mark, after a real incident: "'ml smart'
      knows its time to harvest, but then once logged in maybe its
      'gh furrow' or 'gh full' that doesn't think it is time to
      harvest?" - exactly right, and it's what caused this. //ml
      smart correctly saw Shadowhammer's furrow as ready (its
      scheduling already used the accurate per-furrow harvest_epoch)
      and kept re-triggering "Staying logged in... to harvest
      furrows" every ~13 seconds, but GardenHelper's own
      furrow_pass_needed gate was still using a flatter, less
      accurate estimate and kept deciding the furrow wasn't due yet
      - so every one of those retries ended in "Furrows: all
      recorded as still growing (not due yet)", followed by this
      file's own send_unity_chat_message() firing anyway, since it
      runs unconditionally at the end of every pass regardless of
      what the pass actually accomplished. Real-world result:
      dozens of "." messages posted to Unity chat - visible to the
      whole linkshell - in about two minutes. The scheduling
      mismatch itself is fixed on GardenHelper's side (v1.62.0,
      infer_furrow_state now prefers the same accurate harvest_epoch
      everywhere), but Mark also asked for a hard safety net here
      regardless of cause: "Any messages that others can see should
      be done VERY sparingly, like once an hour at the most... put
      some SAFETY BLOCK to the unity chat so it can't fire more than
      once an hour... add to the data so we can see when it was last
      done." Added config.unity_chat_min_interval_seconds (default
      3600 = 1 hour), mule_status.last_unity_chat_at/epoch (recorded
      per-character, like the rest of mule_status), and a new
      most_recent_unity_chat_epoch() that scans this addon's own
      settings.xml across EVERY character's section (not just
      whoever's currently logged in) for the newest recorded send -
      a per-character-only check would still let each of the 16
      mules post its own "once an hour" message and spam Unity chat
      almost continuously across a full rotation. send_unity_chat_
      message() now checks that value first and silently skips
      (logs locally only - nothing sent to Unity) if under the
      interval, then records the new send time after actually
      sending. //ml status now also shows a "Unity chat last sent:
      ..." line (same cross-character most-recent value) so this is
      actually visible without opening settings.xml by hand. This is
      deliberately a backstop, not the only fix -
      a hard cap that holds regardless of what future bug might
      otherwise cause a retry storm like this one again.
      Confirmed via luac5.1 -p.

  v1.34.0 (2026-09-21) - Mark: "instead of the default 55s wait,
      let's start polling for the objects needed by ID, and once
      they start showing up, we can give it another 5 seconds of
      polling to make sure the other entities of that type have
      shown up (if there are any more to show up), and then start
      processing garden objects from there... Since the furrow is
      the most likely object we will be looking for first, let's
      focus on that... The purpose of this change is to save time
      in the script, but also to allow it to be more dynamic based
      on the speed of the computer and the speed of the servers /
      internet." Both places in run_pass_for_current_character that
      used to compute a fixed remaining_wait and coroutine.sleep()
      it away unconditionally (the skip_garden_load_wait "already
      here" path and the normal post-login path) now call new
      poll_for_furrow_entities(max_wait, settle_seconds) instead.
      That function actively checks windower.ffxi.get_mob_by_id()
      against a new local FURROW_IDS table (17924128/129/130 - a
      hand-kept copy of GardenHelper's own FURROWS ids, since
      addons can't call into each other's Lua directly) every
      config.furrow_poll_interval_seconds (1s), returns as soon as
      ANY furrow id resolves, then waits config.furrow_
      poll_settle_seconds (5s) more to catch the other 1-2 before
      moving on. config.login_wait_seconds (and the zone-check-
      adjusted/elapsed-adjusted budgets derived from it, exactly as
      before) is now a SAFETY CAP passed in as max_wait, not a
      guaranteed sleep - if furrow entities genuinely never show up
      (something's actually wrong), this gives up after that many
      seconds and proceeds anyway with a visible error_log rather
      than hanging forever. In the common case this should finish
      well under the old fixed 45-55s, and adapts automatically to
      a faster or slower PC/connection instead of always paying the
      same worst-case wait. Confirmed via luac5.1 -p; the real
      timing improvement can only be confirmed by Mark watching a
      live login.

  v1.35.0 (2026-09-21) - Mark, after trying v1.34.0's polling live:
      "that didn't work.. we need to wait longer before polling..
      let's bump it to 20s before we start polling, and see where
      that gets us." Added config.furrow_poll_initial_delay_seconds
      (20s) - a flat, unconditional sleep inside
      poll_for_furrow_entities BEFORE it starts checking
      get_mob_by_id() at all, not counted against the max_wait
      safety cap (so the total worst-case wait goes up by this
      amount). Polling immediately after the zone check apparently
      started too early - either the furrow ids genuinely aren't
      resolvable that soon after a zone change, or something
      unreliable was resolving briefly right at that moment and
      satisfying the "found" check before the real data was ready.
      No hard evidence yet on which - 20s is a starting point for
      Mark to tune further after watching a live login, not a value
      with a confirmed root cause behind it. Confirmed via
      luac5.1 -p.

  v1.36.0 (2026-09-21) - Mark: "bump up to 30s now" -
      furrow_poll_initial_delay_seconds: 20 -> 30. Still tuning by
      feel after watching live logins - no other change.

  v1.37.0 (2026-09-21) - Mark: "why did the script 'ml smart' login
      to shadowhammer when furrows were not ready to be checked
      yet?" - checked the actual logs (Shadowhammer's and
      Alchemyvf's, whose own log line named the real reason): the
      17:23:27 visit really was Tier 1 (a genuine furrow-ready
      pick, correct), but the 18:05:56/18:06:36/18:07:26 visits were
      all Tier 2 ("get today's login credit") - and Shadowhammer had
      ALREADY gotten today's login credit hours earlier (16:11:11).
      Dug into why: last_login_day (and last_roe_set_day) were found
      reading back completely BLANK for every character in
      settings.xml - not just Shadowhammer - despite record_login()
      correctly computing and saving a real date string every visit.
      They were sitting under <global> instead of any character's
      own section (confirmed by reading the file directly) - this is
      the SAME bug hand-fixed directly in the data file earlier this
      session (2026-09-21 - see that fix's own changelog entry) by
      inserting the field into all 16 character blocks by hand -
      apparently that data fix didn't stick (or the addon reload
      that was supposed to pick it up cleanly never actually
      happened before the next save silently re-consolidated it back
      under <global>). Since blank never equals `today`, Tier 2's
      `last_login_day ~= today` check was ALWAYS true for EVERY
      character, every single time it was asked - meaning Tier 2
      could never actually recognize ANY character as having gotten
      today's credit, and kept re-selecting the first character in
      config.character_order (Shadowhammer) forever, regardless of
      how recently that exact character had just visited for exactly
      that reason. This is a real, structural fix rather than another
      hand data-patch: last_login_day/last_roe_set_day are no longer
      trusted for any decision. get_garden_day_string() now takes an
      optional epoch parameter, and every reader (Tier 2 here,
      login_status_code for //ml status's Login column,
      set_roe_objectives' once-per-day gate) derives the day
      on-the-fly from the corresponding *_epoch field instead
      (last_login_epoch, and new last_roe_set_epoch alongside
      last_roe_set_day in record_roe_set) - those epoch fields have
      been confirmed correct per-character every single time, unlike
      the day-string fields. The _day string fields are still
      written (harmless, and still visible in the data for a human
      glance) but nothing in this file reads them for a decision any
      more. Confirmed via luac5.1 -p; the actual fix can only be
      confirmed by Mark watching //ml smart correctly skip an
      already-visited character on its next full run.

  v1.38.0 (2026-09-21) - Mark: "please check the logs of woodvf. It
      thinks it needs to wait 813 min till tomorrow, but per //ml
      status, there are characters with unknown furrow, and some
      with furrow due in the next coming minutes." Two real bugs
      found and fixed, both exposed by the same root cause:
      (1) pick_next_smart_target's Tier 3 (other daily modules not
      done) and its Tier 4 future-furrow-ETA scan both required
      mule_status.last_zone_id == MOG_GARDEN_ZONE_ID - and
      last_zone_id was found reading back as 0 for literally every
      real Mog Garden character (same family of bug as
      last_login_day/last_roe_set_day, fixed earlier this session -
      it only ever lands under <global> in settings.xml, never any
      character's own section, despite record_zone() setting it
      correctly every pass). That made both tiers permanently unable
      to match anyone, no matter how much real, actionable data
      (Woodvf's own furrow due at 6:38pm, 11 minutes out) was
      sitting right there - so pick_next_smart_target always fell
      through to the last-resort "wait until tomorrow's JST reset"
      branch. Dropped the last_zone_id check entirely in both spots -
      fh (GardenHelper's own per-character data, already proven
      reliable) existing at all is already sufficient evidence this
      is a real garden mule, without needing zone_id.
      (2) Fixing tier 3 then exposed a SECOND, previously-invisible
      bug: module_status_code gated "ever recorded" purely on
      <module>_last_rank > 0, but Flotsam has no rank concept at all
      (GardenHelper's own comment: "only one, no ranks") - its
      harvest text never contains a rank number, so flotsam_last_rank
      can never become anything but 0, meaning EVERY character
      showed "Flot U" in //ml status forever, even ones harvesting
      it successfully every single day. Now also accepts a real
      <module>_last_harvested_at timestamp as "ever recorded" -
      fixes Flotsam without changing vein/pond/grove/net (which
      already had both signals agreeing). Confirmed via luac5.1 -p;
      the real behavior fix (correctly picking Woodvf's near-term
      furrow, or a genuine Tier 3 catch-up, instead of waiting until
      tomorrow) can only be confirmed by Mark watching the next //ml
      smart decision live.
  v1.39.0 (2026-09-21) - Mark: "let's add a new tier to the
      priorities, Tier 0: that is anything that needs action on the
      current logged in character." Previously, //ml smart always
      scanned Tiers 1-3 in config.character_order regardless of who
      was already logged in, so it could log out of a character that
      itself had something due (furrow ready, login not gotten today,
      or another daily module not done) just to visit someone earlier
      in the list - and then often end up coming right back to this
      same character afterward for that exact same reason, wasting a
      needless logout/login round trip. Added a new Tier 0, checked
      before Tier 1: if a character is currently logged in
      (current_name, passed in by smart_loop from the same
      windower.ffxi.get_player() call it already needed for its own
      already-here check - one read, used twice), and it independently
      qualifies for what would have been Tier 1, 2, or 3 anyway, do
      that immediately instead of logging out. To guarantee Tier 0
      can never drift out of sync with Tiers 1-3's own rules, the
      three per-character due-checks were extracted out of the Tier
      1/2/3 loop bodies into three shared helper functions -
      character_furrow_ready, character_login_due, and
      character_needs_catchup - and Tiers 1-3 now call the exact same
      helpers Tier 0 uses, instead of keeping their own separate
      inline copies of the same logic. Confirmed via luac5.1 -p; the
      real-world effect (staying logged in when there's already work
      to do, rather than an avoidable extra logout/login) can only be
      confirmed by Mark watching the next //ml smart run live.

  v1.40.0 (2026-09-21) - Mark: "for the messaging 'logging out, then
      logging into BoneVF for harvesting', lets tack on a '[x]
      characters queued up for processing' (including the one that we
      are about to login to." pick_next_smart_target now also counts
      how many characters in config.character_order currently qualify
      for SOME due tier (0-3) right now - furrow ready, login not
      gotten today, or another daily module needing catchup, the exact
      same three predicates Tiers 0-3 already check - and returns that
      count alongside its usual target (queue_count field on every
      return, including the chosen target itself). smart_loop's
      "Logging out, then into X to Y." announcement now appends " [N]
      characters queued up for processing." using that count, so it's
      visible at a glance whether this login is a quick one-character
      detour or the start of a longer rotation. Confirmed via
      luac5.1 -p.

  v1.41.0 (2026-09-21) - Mark: "lets add a similar row to the end of
      ml status. Something like 'X characters need processing right
      now'." //ml status now ends with a summary line counting how
      many of the characters it just listed currently qualify for
      SOME due tier (furrow ready, login not gotten today, or another
      daily module needing catchup) - the exact same three predicates
      v1.40.0's queue_count already used in pick_next_smart_target.
      Relocated character_furrow_ready/character_login_due/character_
      needs_catchup (previously defined only just above pick_next_
      smart_target, further down the file) to right before show_mule_
      status_report instead, since Lua locals are only visible after
      their own definition and show_mule_status_report runs earlier
      in the file - both call sites keep working unchanged, this only
      moved WHERE the shared functions are declared, not what they
      do. Confirmed via luac5.1 -p.

  v1.42.0 (2026-09-21) - Mark: "let's move forward towards a public
      release. Please look for any errors, logic issues, memory
      issues, possible nil value, crash issues, and also useability
      in the readme, and anything unclear." Multi-agent pre-release
      audit pass across the whole file plus README.md.
      Real bug fixed: Tier 0 picks the currently-logged-in character
      purely from STORED data (furrow ETA, done-today flags) - it
      never confirms that character is actually standing in the Mog
      Garden right now. If a pass on it kept coming back
      'skipped_mog_house'/'skipped_unusual_zone' (e.g. its Mog Garden
      instance expired while logged in elsewhere), nothing that made
      Tier 0 fire ever got cleared - and unlike Tiers 1-3 (which
      naturally move on to a different character after one skip),
      Tier 0 is specifically biased toward staying on THIS character,
      so nothing would ever break the cycle: smart_loop would
      silently re-select the exact same stuck character forever,
      every ~3s, hanging the whole rotation behind it. Added a stall
      guard (state.tier0_stall_name/tier0_stall_count): after
      config.max_consecutive_repeat_logins (2) consecutive Tier 0
      picks of the same character that each came back skipped this
      way, it now stops itself automatically with a clear error
      instead of spinning - matching this file's existing "give up
      and ask Mark to look" pattern for the other stuck-login
      detections just above it, rather than silently hanging.
      Everything else audited this pass came back clean: the
      _day-suffixed-field persistence bug class (already fully fixed
      earlier today) has no remaining instances; every furrow_data/
      mine table lookup is nil-guarded; tonumber() results are
      consistently nil-defaulted before arithmetic; no unbounded
      table growth; //ml help text matches actual command behavior.
      Confirmed via luac5.1 -p; the new stall guard's real-world
      effect can only be confirmed if/when Mark actually hits this
      edge case live.

  v1.43.0 (2026-09-22) - Mark's 11-item batch (MuleLogger side).
      #1/#9 Arrival: waits 30s (config.arrival_wait_seconds) from the
        LATEST of selecting the character, login, or zone-in, then
        polls for the Green Thumb Moogle (mid-garden, always reachable)
        instead of the furrows. GardenHelper then does its own
        target-and-hold check before touching anything.
      #3 //ml status: new Books column - C checked / P purchased /
        B broke / N not checked today / S skipped / U unknown.
      #3b A character that logs in standing in a Port zone is sent
        into the Mog Garden via //gh enter (config.auto_enter_garden_
        from_port), then processed like a normal garden visit.
      #4 //ml start force, //ml loop force (and startfromhere force):
        every character gets //gh full force, no duecheck gate.
        //ml <vein|pond|grove|flotsam|net|crystals|books> done|reset,
        //ml furrow done (each character's own seed time, read from
        GardenHelper's characters.lua), //ml full done|reset - all
        characters at once. reset now means UNKNOWN. Fields a
        character's section doesn't have yet are added (they used to be
        silently skipped), and GardenHelper is told to re-read the file
        (//gh reloadstatus) so it doesn't save over the change.
      #6 Character select: every key press +0.5s (Down 1.5s, each
        Enter 1.5s), and if the login still hasn't started 6s after
        YES, Enter is pressed again (up to 2 times) - covers the "stuck
        on YES" case from the busy-PC 6am run.
      #7/#10 Garden day from UTC (Japanese midnight = 15:00 UTC = 9am
        MDT / 8am MST, automatic). config.jst_reset_local_hour removed
        (it was 9 here but 8 in GardenHelper - they disagreed for an
        hour every morning). //ml status now works out D/N itself from
        each module's harvest date vs. today, instead of GardenHelper's
        *_done_today snapshot - that snapshot only refreshed when
        GardenHelper ran on that character, which is why "done today"
        never reset after Japanese midnight.
      Confirmed via luac5.1 -p, plus a no-stray-globals check.
  v1.44.0 (2026-09-22) - Crys column in //ml status (Mark).
      New Crys column between Net and Books: S (skipped per character
        config), M (Ephemeral Moogle missing - GardenHelper v1.72.0's
        crystals_missing), D (traded today), N (traded before, not
        today), U (never traded / unknown). Not counted toward "need
        processing" - crystals have no once-per-day gate.
  v1.45.0 (2026-09-23) - Inventory: //ml inv, pop, send, rec, org (Mark).
      New inventory.lua next to this file: settings (mail_dry_run,
        skip_characters), owners (OWNER = item type), bag_order (case,
        satchel, safe2, safe, storage), the items table (grouped by
        type, accepted bag values listed in its header), and two
        MuleLogger-managed tables: mail (stacks mailed but not yet
        received, per receiver) and status (per-step D/E + error).
        Re-read before every step, rewritten after; a file with a Lua
        error is never overwritten; previous copy kept as .bak.
      //ml pop (populate): every main-inventory item not listed yet is
        added once - process = true, process_min = 12 (99 for 99-stacks,
        1 for unstackable), bag = "", type guessed from res/items and
        the garden item names ("" when unsure).
      //ml send: sorts main inventory (merges split stacks), then mails
        only FULL stacks, only once process_min is reached, to the owner
        of the item's type. Every mailed stack is recorded in the mail
        table. Clears stacks receivers already took out of the outbox
        first (outbox holds 8).
      //ml rec (receive) [all]: when the mail table has stacks for this
        character, opens the Delivery Box and takes them 8 at a time
        (up to config.mail_receive_max_rounds rounds), waiting
        config.mail_receive_after_send_wait_seconds after a send.
        Removes what arrived from the mail table.
      //ml org (organize): owned items (owner of the item's type = this
        character, process = true) leave main inventory - item's bag
        first, then bag_order; items with a bag set are also pulled out
        of the other bags into it; touched bags are sorted. A bag a
        move doesn't work in is skipped for the rest of the run.
      //ml inv (inventory): pop, send, rec, org in order. Also runs
        automatically after every garden pass (config.inventory_after_
        pass), after sell/Treasury and RoE/Unity, before logout, in the
        Mog Garden or Mog House only. //ml stop stops it too.
      Delivery Box by packets (out 0x04D / in 0x04B), waiting for the
        server's reply to each step. inventory.lua ships with
        mail_dry_run = true (logs only) and config.mail_debug = true
        (prints every box packet) until mail is proven live.
      //ml status: new I column (D ok, E error, U never run, S skipped
        character), error details under the table, and a "Mail on the
        way" line.
      Confirmed via luac5.1 -p, a no-stray-globals check, and an offline
        run of pop/send (dry run)/org and the inventory.lua round trip
        with stubbed Windower calls. Delivery Box packets untested live.
  v1.45.1 (2026-09-23) - inventory.lua item age (Mark).
      New item field age: //ml pop adds items with age = "New"; any
        item without an age is written back as "Old" (so every item
        already in the table became "Old"). The items table now sorts
        by age first (New at the top, then Old, then any other value
        A-Z), then by type group and name as before. Group comments
        read "-- New: Wood" / "-- Old: Wood".
  v1.45.2 (2026-09-23) - Fix: //ml send (and every inventory step
      that waits) failed with "attempt to yield across metamethod/
      C-call boundary" (Mark, Bonevf). The steps were run inside
      pcall, and Windower's Lua 5.1 can't coroutine.sleep from inside
      a pcall. Steps are now called directly. Since a real Lua error
      now ends the step without cleanup, a leftover "already running"
      flag is ignored after 15 minutes, or 10s after //ml stop.
  v1.45.3 (2026-09-23) - process_min is the mail threshold (Mark).
      Once main inventory holds at least process_min of an item, it is
      mailed. process_min at the full stack size (the default 12/99/1)
      still mails full stacks only; process_min BELOW the stack size
      mails every stack of that item, partial ones included (e.g.
      Cotton Thread process_min = 1 mails a single thread).
  v1.45.4 (2026-09-23) - Fix: //ml rec left the mail in the box (Mark,
      Clothvf log). Sending works (Bonevf -> Clothvf Cotton Thread,
      Clothvf -> Woodvf Lacquer Tree Log). On receive, opening the box
      also opens the game's own window, which pulls new mail into the
      empty slots by itself; MuleLogger read the slots before that
      finished (all empty), its own pull then got F0 (slot already
      filled), and it never re-read - so it took nothing. Now: waits
      config.mail_open_settle_seconds (3) after opening the box (send
      and receive), and re-reads the 8 slots after pulling new mail,
      before Accept/Get.
      //ml org now logs each move: "Inventory org: Cotton Thread x1 ->
        case." (and "pulled X out of satchel (its bag is case)" for
        items with a bag set), before the summary line (Mark).
  v1.45.5 (2026-09-23) - Inventory in every cycle (Mark). //ml start,
      loop, startfromhere, smart (and test) already ran //ml inv at the
      end of each character's pass; it was skipped when the character
      wasn't in the Mog Garden or Mog House. It now runs in any zone
      (still after the pass and RoE/Unity, before logout), announced
      with an "Inventory: running pop, send, rec, org for X..." line.
      Controlled by config.inventory_after_pass.
  v1.45.6 (2026-09-23) - Compressed //ml status rows (Mark), so a row
      fits without wrapping: |Furrow H@ 9/23 5:23pm|V d|P d|G d|F d|
      N d|C m|B c|L d|I u. Column labels are one capital letter (Vein,
      Pond, Grove, Flotsam, Net, Crystals, Books, Login, Inventory),
      status codes are lowercase. Furrow column unchanged. README now
      has a full status key (every column and every letter).
  v1.45.7 (2026-09-23) - New items wait for review (Mark). New
      inventory.lua setting default_process (false): the process value
      //ml pop (and //ml inv, and the inventory step after each pass)
      gives items it adds. With false, new items are not mailed by
      send or moved by org until Mark sets process = true on them.
      Missing/non-boolean default_process loads as false. Items already
      in the table are unchanged.
  v1.46.0 (2026-09-23) - Sell junk + reload Treasury before inv (Mark:
      "we must ALWAYS check for items on the JUNK list, and sell and
      reload treasury before doing 'inv'"). Any inventory run that
      includes pop (//ml inv, //ml pop, and the inventory step after
      every pass in start/loop/startfromhere/smart/test) now first:
        1. Reads SellNPC's 'junk' profile (addons/SellNPC/profiles.lua,
           fresh each time) and checks main inventory for junk.
        2. Junk found in the Mog Garden: runs //gh sell (SellNPC +
           Treasury reload) and waits for GardenHelper's new
           "SellResult: DONE" line (needs GardenHelper v1.73.0), then
           re-checks main inventory and logs any junk still left.
        3. No junk (or not in the Mog Garden): reloads Treasury itself.
      This covers furrow-only passes, which skip the moogle trip.
      pop also never adds a junk-list item to inventory.lua (logs
      "left out N junk item(s)") - the backstop for junk that couldn't
      be sold (outside the garden, sell failed/timed out).
      If the junk list can't be read, the whole inventory run is
      skipped with an error (I E in //ml status) rather than risk it.
      New config: pre_inventory_sell_timeout_seconds (600),
      treasury_reload_wait_seconds (3), sellnpc_profiles_path.
  v1.47.0 (2026-09-23) - Login credit fixed (Mark: "Login points can
      only be received when logging in or zoning in AFTER midnight.
      You can't get login points by just 'staying in'... NO need to
      schedule a pass or zone just for those login points").
      - record_login now saves the time of the last REAL arrival
        (login, zone-in, or character select), not "now". A character
        that stays logged in across the JST reset stays L n until it
        next logs in or zones. If MuleLogger was loaded after the
        character was already in, nothing is recorded.
      - Every login/zone-in now records login credit by itself
        (config.login_record_delay_seconds = 10 after the event), even
        with no pass - so a book-check zone or a manual login counts.
      - //ml smart no longer picks anyone just for login credit: the
        Tier 0 "get today's login credit" branch and all of Tier 2 are
        gone, and login credit no longer counts toward "[N] characters
        queued" or "N character(s) need processing right now."
      - //ml status's L column is unchanged (d = credit received today).
  v1.48.0 (2026-09-23) - Tier 5 for characters with no garden (Mark:
      "I do want characters without a garden (Craftvf, Foodvf, Gearvf)
      to be logged in once a day to get login points, and even RoE
      unity, and unity chat, but that would be tier 5").
      - A character is "no garden" when GardenHelper's data has no
        section for it. If it hasn't logged in since the JST reset,
        //ml smart logs it in once (lowest priority - only when Tiers
        0-3 have nothing due right now). The visit does RoE and Unity
        chat as usual, then inventory.
      - Always a real logout/login, even onto the character already
        logged in (staying in doesn't earn login credit).
      - Waits until the Unity chat safety limit (1 per 60 min) is
        clear, so each visit can send its message. While waiting it
        shows as the normal "Waiting N min till ..." line; a furrow
        ETA that comes sooner still goes first.
      - Counts toward "[N] characters queued" and "need processing".
  v1.49.0 (2026-09-23) - Unity chat limit is per character, 10 min
      (Mark: "the unity chat 1 hour limitation/lockout was PER
      CHARACTER... changed from 1 hour to 10 minutes... separate
      timer for each character").
      - config.unity_chat_min_interval_seconds 3600 -> 600.
      - send_unity_chat_message checks only the logged-in character's
        own last_unity_chat_epoch; another character's recent send no
        longer blocks it. Skip message now says "this character".
      - Tier 5 waits only on that character's own timer (so in
        practice it no longer waits at all).
      - //ml status's Unity line now reads "last sent (any character)
        ... 1 per 10 min per character".
      - Removed most_recent_unity_chat_epoch() (no longer used).
  v1.49.1 (2026-09-23) - Removed the early "Green Thumb Moogle detected
      - checking for the furrows..." line from the arrival wait (Mark:
      left over from old logic; GardenHelper already announces the
      moogle a moment later). The wait itself is unchanged.
  v1.50.0 (2026-09-23) - Books in the daily routine (Mark: "add that
      to the daily routine for GH full / ML smart / ML start / ML
      loop"). Needs GardenHelper v1.78.0.
      //ml smart: Books N or U now counts as "catch up on daily garden
        modules" (Tier 0 / Tier 3) and in the queue / need-processing
        counts - only when GardenHelper reports books_auto (its
        books_in_full) is on. S, C, P, B and the new F are not due.
      //ml start/loop: nothing to change here - GardenHelper's
        //gh duecheck now reports books, so //gh full runs.
      //ml status Books column: new F = book trips failed today and
        GardenHelper gave up until the next reset.
      pass_timeout_seconds 600 -> 900 (the book trip to the Port zone
        and back now runs inside //gh full).
  v1.50.1 (2026-09-23) - enter_garden_timeout_seconds 180 -> 300:
      GardenHelper v1.82.0's //gh enter now checks/buys today's books
      at the Port zone's Skipper Moogle first when they're due, so the
      answer (EnterGardenResult) can take longer.
  v1.51.0 (2026-09-23) - //ml status rows (Mark): Furrow label
      shortened to F; rank shown after the column letter for the
      nodes that have one (F = highest recorded furrow rank, V/P/G/N
      = *_last_rank; blank when unknown; Flotsam has none); character
      name moved to the end of the row; H@ hour padded to 2 wide so
      1-digit and 2-digit hours line up:
        F5 H@ 9/23  1:23pm|V2 d|P4 d|G2 d|F d|N4 d|C m|B c|L d|I d|Fishvf
        F5 H@ 9/23 11:23pm|V2 d|P4 d|G2 d|F d|N4 d|C m|B c|L d|I d|Fishvfi
  v1.52.0 (2026-09-23) - //ml smart looped on Shadowhammer (Mark):
      39 back-to-back "Staying logged in as Shadow to catch up on daily
      garden modules" passes, 15:02-15:16, every module already done.
      Cause: Shadowhammer has books = false (characters.lua), so
      GardenHelper saves books_disabled = true - the same as <global>,
      so Windower's config never writes it into Shadowhammer's
      section. MuleLogger read the sections raw (no <global>
      fallback): no books_disabled -> Books N, books_auto true ->
      books "due" forever.
      Fix: read_gardenhelper_settings_xml() fills every character
        section's missing fields from <global> (how Windower's config
        reads it), used by //ml status and pick_next_smart_target.
        Shadowhammer's Books column now shows S.
      Safety net: if a Tier 0 catch-up pass runs and the same
        character is still due, max_consecutive_repeat_logins (2)
        times in a row, its catch-up is skipped until the next reset
        (error line in chat) and //ml smart moves on.
  v1.53.0 (2026-09-23) - //ml rec force (Mark): Woodvf //ml rec said
      "no mail tracked" and never opened the box. 'force' (also 'all'
      / 'f', anywhere after rec/inv) now opens the Delivery Box and
      takes everything in it, tracked or not; if the server gives no
      queue count, the first round pulls into every empty slot.
      "Delivery Box is empty" line when nothing was there.
  v1.54.0 (2026-09-23) - SellNPC 'save_some' profile (Mark: sell loads
      both 'junk' and 'save_some'). Needs GardenHelper v1.87.0 (its
      //gh sell now loads both) and SellNPC 2.0.0.2+.
      - Pre-inventory check also reads profiles['save_some'] and counts
        any item over its keep_num (e.g. Revival Root x36, keep 24) as
        something to sell, so //gh sell runs even with no junk. The
        after-sell check flags any save_some item still over its keep.
      - save_some items are never treated as junk: pop still records
        them in inventory.lua (the kept copies stay), even if the same
        item is also on the junk list.
  v1.55.0 (2026-09-23) - Reads ALL SellNPC profiles (Mark), to match
      GardenHelper v1.88.0's //gh sell (which now loads every profile
      in addons/SellNPC/profiles.lua). The pre-inventory check builds
      its sell-all list and keep amounts from every profile, not just
      'junk' + 'save_some', so a new profile needs no code change.
      New config sellnpc_skip_profiles (empty by default) - keep it
      the same as GardenHelper's sell_npc_skip_profiles. A missing
      'junk' profile is no longer an error; only an empty file is.
  v1.56.0 (2026-09-24) - Tier 6, M column, INV moved to inv.lua (Mark).
      - //ml smart Tier 6 (new bottom tier): a character in
        character_order with tracked mail waiting (inventory.lua mail
        table; not in skip_characters; mail_dry_run off) gets logged
        into once nothing else is due right now. The visit runs the
        normal pass without forcing //gh full (duecheck decides), then
        inventory, whose rec takes the mail. If tracked mail is still
        left afterwards, that character isn't picked for mail again
        until its count changes or the next reset (error line).
        Counted in the "[N] characters queued" and "need processing"
        numbers.
      - //ml status: new |M y/n| column after I - tracked mail waiting.
      - The INV group (pop, send, rec, org, junk check, Delivery Box
        packets, inventory.lua read/write) moved to inv.lua v1.0.0, a
        stand-alone module with no references to MuleLogger, so it can
        move to GardenHelper later. MuleLogger passes in its log
        functions, config, run flag and the //gh sell step (INV.init);
        trigger_sell_and_wait and the SellResult watcher stay here.
        inv.lua missing or broken = error line at load, inventory off,
        everything else still works.
      - New //ml inv help; //ml inv <step> [force] also runs one step.
        The inventory lines in //ml help now point to //ml inv help.
  v1.57.0 (2026-09-24) - inventory.lua split into ItemTable.lua +
      Mail.lua (Mark: save conflicts when editing the item table).
      - Needs inv.lua v1.1.0. ItemTable.lua = settings, owners,
        bag_order, items (yours; only pop rewrites it, when it adds
        items). Mail.lua = mail tracking + step status (rewritten after
        every step). The first inventory step or //ml status after the
        update splits inventory.lua automatically and renames it
        inventory.lua.migrated.
      - INV.init now passes data_dir (this folder) instead of
        data_path. Comments, //ml help and README updated for the two
        files.
  v1.57.1 (2026-09-24) - Backups go in the backup folder (Mark: "backups
      need to always go into the backup folder for all of my addons").
      - The //ml <module> reset / done edits of GardenHelper's
        settings.xml now keep their recovery copy as
        GardenHelper/backup/settings.xml.bak instead of next to
        settings.xml in GardenHelper/data.
      - Needs inv.lua v1.1.1: ItemTable.lua.bak, Mail.lua.bak and
        inventory.lua.migrated go in MuleLogger/backup/.
      - Loose .bak_* copies in the addon folders moved into each
        addon's backup folder, named like the rest of it
        ("MuleLogger v1.56.0 2026-09-24.lua").
  v1.58.0 (2026-09-24) - Tier 6 order by mail waiting (Mark: "build
      the order based total stacks/slots waiting to be received").
      - //ml smart Tier 6 now picks the character with the most
        tracked stacks (Delivery Box slots) waiting, instead of the
        first in character_order; ties still go in list order. The
        "Logging out, then into X" action names the stack count.
      - Needs inv.lua v1.1.2 (send's empty line now "no items to
        mail." instead of "no full stacks to mail.").
  v1.59.0 (2026-09-24) - Fix stall after a slow duecheck (Mark, GoldVF:
      "Timed out waiting for //gh duecheck", then "GardenHelper is
      already running", then the rotation sat there).
      - duecheck_timeout_seconds 30 -> 90. GardenHelper's arrival wait
        (45s since login + Green Thumb Moogle check) runs before
        duecheck answers, so 30s was too short on a slow load.
      - trigger_pass_and_wait now watches for GardenHelper's "already
        running" / "Another operation is running" reply. When it sees
        one it waits busy_retry_wait_seconds (5) and sends the command
        again, up to busy_retry_max (12) times, instead of waiting the
        full 900s pass timeout for a pass that never started.
  v1.60.0 (2026-09-24) - Memory fix (Mark: the game ran out of memory
      and crashed mid-rotation - "not enough memory" on SellNPC and
      Treasury loads). Nothing reloads SellNPC or Treasury per
      character any more:
      - inv.lua 1.1.3: the pre-inventory check sends '//tr drop'
        instead of 'lua r treasury' (loads Treasury once only if it
        doesn't answer). New config treasury_reply_wait_seconds (3).
      - GardenHelper 1.90.0's //gh sell clears SellNPC's queue and runs
        '//tr drop' instead of reloading either addon.
      - Needs SellNPC 2.0.0.3+ and Treasury 1.2.0.5+.
  v1.61.0 (2026-09-24) - Foodvf furrow loop fix + per-character
      switches (Mark: "ML logged into foodvf and got stuck in a loop
      trying to do furrows, but those three mules don't have furrows";
      add Sell, Set_RoE, Unity_Chat, Process_Inv, Send_Mail,
      Recieve_Mail, Org_Inv to characters.lua).
      - Cause: a //gh status on Foodvf (14:22) made GardenHelper save a
        Foodvf section with furrow_next_ready_at = READY (unseen
        furrows count as "needs a look"). MuleLogger then treated
        Foodvf as a garden character with furrows ready, logged in, hit
        the Mog House (no garden), and re-picked it until the Tier 0
        guard stopped //ml smart. MuleLogger never looked at
        characters.lua's furrow = false.
      - read_gardenhelper_settings_xml now applies characters.lua on
        top of GardenHelper's saved data: a module switched off reads
        as disabled (S), furrow = false clears the furrow ETA, and a
        character with every garden module off (Foodvf, Craftvf,
        Gearvf) counts as having no garden -> Tier 5 daily login only.
        character_furrow_ready also ignores furrow_disabled characters.
      - New CHAR_SWITCHES table: reads characters.lua fresh each time
        (no //lua r needed after editing it). Keys are case-insensitive;
        recieve_mail and receive_mail both work.
      - set_roe = false -> no //roe set; unity_chat = false -> no Unity
        chat line; process_inv / send_mail / receive_mail / org_inv =
        false -> pop / send / rec / org left out of the automatic
        after-pass run (typed //ml commands still run); sell = false ->
        the pre-inventory check reports junk but doesn't sell (inv.lua
        v1.2.0 hooks step_enabled / sell_enabled; GardenHelper v1.91.0
        also refuses //gh sell for that character). receive_mail = false
        -> never picked for a Tier 6 mail visit.
      - Needs inv.lua v1.2.0 and GardenHelper v1.91.0.
```

## v2.5.0 (2026-09-26) - RoE + Unity chat moved into GardenHelper
- Mark: no RoE addon; GardenHelper v2.4.0 Set_RoE.lua does both. After each pass ML sends
  //gh roe auto and waits for "RoEResult: DONE roe=.. chat=.. chat_at=.."
  (roe_timeout_seconds 60). chat_at (GH's last Unity chat for the character, also one sent
  by //gh full) is copied into last_unity_chat_epoch for the Tier 5 timer and //ml status.
- Removed: roe_profile, roe_set_wait_seconds, unity_chat_message, unity_chat_wait_seconds,
  set_roe_objectives, send_unity_chat_message. The objective ids and chat line are now
  roe_objectives / unity_chat_message in GardenHelper's characters.lua.
  unity_chat_min_interval_seconds stays (Tier 5 timing - keep it equal to GH's).
- Backup: backup/MuleLogger v2.4.1 2026-09-26.lua.

## v2.5.1 (2026-09-26) - Unity chat limit read from GardenHelper's characters.lua
- Mark: unity_chat_min_interval_seconds lives in GardenHelper's characters.lua now (defaults,
  or per character in overrides; 600 if missing), next to roe_objectives / unity_chat_message.
  Removed from MuleLogger's config. CHAR_SWITCHES.unity_interval(name) reads it for the
  Tier 5 timer and the //ml status "Unity chat last sent" line.
- Backup: backup/MuleLogger v2.5.0 2026-09-26.lua.

## v2.6.1 (2026-09-26) - Skip //gh inv auto when //gh full already ran inv
- GardenHelper v2.8.0 runs inv inside //gh full (Books -> garden -> inv -> RoE -> memory) and ends
  with "Full Mog Garden pass complete (inventory done).". On that line MuleLogger skips its own
  //gh inv auto for the mule (still runs it when the pass was skipped or GH's
  inventory_after_full is off).
- pass_timeout_seconds 900 -> 1500 (inv now runs inside the pass).
- Backup: backup/MuleLogger v2.6.0 2026-09-26.lua, CHANGELOG v2.6.0 2026-09-26.md.

## v2.8.0 (2026-09-27) - Furrow logins by the latest furrow
- Mark: only queue a character for furrows when ALL its unlocked furrows are ready (don't log in for
  furrow 1 while furrow 2 is still growing), so one login harvests every furrow and they get back on
  the same timing.
- read_gardenhelper_settings_xml: each character's `furrow_next_ready_at/_epoch` is rebuilt from
  GardenHelper's per-furrow fields (furrow_latest_eta): the latest `furrow_N_harvest_epoch` of the
  furrows that aren't not_found. Empty / fertilized_empty / unknown = READY. More than that
  character's `harvest_time` (characters.lua) between soonest and latest = the soonest (a slow seed
  doesn't hold the rest back). Characters with no saved ETA are left alone. So ETAs saved by older
  GardenHelper versions (the soonest furrow) are right straight away.
- Affects Tier 1 (ready now), Tier 4 (next furrow ETA) and the //ml status H@ column.
- Pairs with GardenHelper v2.10.0 (same rule for the ETA it saves, plus furrow_sync_hold).
- Backup: backup/MuleLogger v2.7.0 2026-09-27.lua, CHANGELOG v2.7.0 2026-09-27.md,
  README v2.7.0 2026-09-27.md.

## v2.9.0 (2026-09-27) - Assistants column

- `//ml status` rows get `|A1 y|` after books: assistants recruited, then `y` contracts checked
  today, `e` error on the last check (e.g. not enough gil), `n` not checked today. Read from
  GardenHelper's settings.xml (`employ_count`, `employ_checked_date`, `employ_error`).
- Pairs with GardenHelper v2.11.0 (employment.lua; `//gh duecheck` reports employment work).
- Backup: backup/MuleLogger v2.8.1 2026-09-27.lua, CHANGELOG v2.8.1 2026-09-27.md,
  README v2.8.1 2026-09-27.md.

## v2.10.0 (2026-09-27) - //ml extend

- `//ml extend [days=30]`: logs into every character with a garden assistant under that many contract
  days (or never read) and runs only `//gh emp extend <days> auto`: GardenHelper opens the menus up to
  the weeks box, you type 9 + Enter for each assistant, it finishes; then the next character.
  Nothing else (no pass, inventory, RoE). Stays on the last one.
- `//ml status` A column: `x` = an assistant with `extend_flag_days` (7) or fewer days left
  (`e` error still wins).
- New config: `extend_min_days` (30), `extend_flag_days` (7), `extend_timeout_seconds` (1800).
- Backup: backup/MuleLogger v2.9.0 2026-09-27.lua, CHANGELOG / README v2.9.0.
- `A x` now means an assistant under `extend_min_days` (30), the same cutoff as `//ml extend`
  (`extend_flag_days` removed).

## v2.11.0 (2026-09-27) - gil in //ml status

- `//ml status` rows (and `ML_Status.lua`) end with the character's gil before the name:
  `...|M n|1.3M|Woodvf`. `1.3M` from a million up (rounded down to 0.1M), `450K` from 1,000,
  the plain amount below that, `?` = not read yet. No total across characters.
- Saved per character in data/settings.xml (`gil`, `gil_at`) at login, on every status-file check
  (`status_file_refresh_seconds`, 60) and just before `/logout`; written only when it changed.
- Backup: backup/MuleLogger v2.10.0 2026-09-27.lua, CHANGELOG / README v2.10.0.

## v2.12.0 (2026-09-27) - //ml cash

- `//ml cash` (Mark): Shadowhammer (`cash_from`) mails 1M (`cash_amount`) gil to every character under
  1M (`cash_threshold`), lowest saved gil first, one at a time: log into Shadowhammer,
  `//gh gil <name> 1000000`, log into that character, `//gh rec force`, check its gil went up by the
  amount, back to Shadowhammer for the next.
- Shadowhammer keeps 5M (`cash_reserve`): checked from saved gil before logging in and live before
  each send; the run stops before going under it.
- Skipped: gil never read (`?` in `//ml status`), `skip_characters`, `receive_mail = false`. One send
  per character per run. A failed send, no `GilResult`, or gil that didn't arrive stops the run.
  Stays on the last receiver.
- New config: `cash_from`, `cash_amount`, `cash_threshold`, `cash_reserve`, `cash_timeout_seconds` (120).
- Needs GardenHelper v2.15.0 (`//gh gil`, inv.lua v4.5.0).
- Backup: backup/MuleLogger v2.11.0 2026-09-27.lua, CHANGELOG / README v2.11.0.

## v2.13.0 (2026-09-28) - //ml smart Tier 7 (cash)

- Mark: `//ml cash` tested live and working - add it to `//ml smart` as the last tier.
- Tier 7 comes after Tier 6 (mail) and before waiting (Tier 4 / a future Tier 5): only when nothing
  else is due now. The character with the least saved gil under `cash_threshold` gets `cash_amount`:
  log into `cash_from`, `//gh gil`, log into the receiver, `//gh rec force`, check the gil arrived.
  One character per visit; smart then picks again (the next one is Tier 7 again, back through
  Shadowhammer). No garden pass on these logins.
- Not picked when Shadowhammer's saved gil can't cover a send + `cash_reserve`, or was never read.
  Each character at most once per garden day. A failed or reserve-stopped Tier 7 turns Tier 7 off
  until the next reset; smart keeps running.
- New config `smart_cash` (true). `//ml cash` and Tier 7 share `CASH.send_one`; the CASH block moved
  above the smart scheduler.
- Backup: backup/MuleLogger v2.12.0 2026-09-28.lua, CHANGELOG / README v2.12.0.

## v2.13.3 (2026-09-28) - cursor misses

- Mark: `//ml smart` logged into Genpopvf 3x in a row around 5:30am and stopped. Chat logs: one
  character-select key dropped per bad jump (Woodvf -> Fishvf got Fishvfi, Clothvf -> Bonevf got
  Leathervf, Bonevf -> Seedsvf got Genpopvf, Genpopvf -> Seedsvf got Genpopvf twice) - most likely
  the first key sent before the character list took input on a busy server. The repeat-login guard
  stopped it as designed.
- `post_logout_wait_seconds` 15 -> 20 (Mark).
- Each cursor miss adds `cursor_miss_extra_wait_seconds` (5) to the post-logout wait until reload,
  capped at `cursor_miss_max_logout_wait_seconds` (40).
- `//ml smart`: no pass on the wrong character unless it's due right now anyway; otherwise straight
  back out and try the target again. `//ml rec` / `cash` / `extend`: a miss retries instead of
  stopping (shared `login_to_character`).
- `max_consecutive_cursor_misses` (4) in a row = stop.
- Backup: backup/MuleLogger v2.13.2 2026-09-28.lua, CHANGELOG / README v2.13.2.

## v2.14.0 (2026-09-28) - //ml humus

- `//ml humus` (Mark): `humus_from` (Woodvf) shares out its `humus_item` (Rich Humus) evenly. Share = every copy
  it holds (main inventory + safe / storage / locker / satchel / sack / case) / number of characters (the
  sender counts), rounded down - 100 over 16 = 6 each, 350 = 21 each. Woodvf keeps its share + the remainder.
  `skip_characters` / `receive_mail = false` are left out and not counted.
- Rounds: log into Woodvf, `//gh mailitem` fills the outbox (8 slots) one character at a time - all of its
  stacks, then the next; the last can be partial. Then log into only the characters whose **full** share is in
  the box, `//gh rec force`, check the count went up, back to Woodvf. Part-sent characters are finished first
  next round. Until every share is sent and received.
- A rec that leaves some in the box drops that character from the run (reported at the end). A share bigger
  than the whole outbox is received in parts. A failed / BUSY / missing MailItemResult: receives what is
  complete, then stops. Stays on the last receiver.
- New config: `humus_from`, `humus_item`, `humus_timeout_seconds` (300). Needs GardenHelper v2.16.0.
- Backup: backup/MuleLogger v2.13.3 2026-09-28.lua, CHANGELOG / README v2.13.3.

## v2.15.0 (2026-09-28) - //ml humus: restart-safe, findAll, furrow switch

- Mark: a restart after an error re-divided what Woodvf had left and started over. The share is no longer
  Woodvf's count / characters. Every character's Rich Humus is looked up first: Woodvf live, the others from
  findAll's saved inventories (`addons/findAll/data/<Name>.lua`, same bags) plus what is still in their Delivery
  Box (Mail.lua). Target = all of it / characters (the sender counts), rounded down; a character already over
  it is left alone and the target is worked out again without it. Each character is sent only what it is short,
  so a restarted run carries on - received or still-in-the-box humus counts, nobody gets it twice.
- After every receive (and after each Woodvf outbox fill) `//findall` runs so findAll's saved inventory is
  current for the next run. No findAll file for a character = counted as 0, with a warning.
- `furrow = false` in characters.lua = left out and not counted (like `skip_characters` / `receive_mail = false`).
- Rich Humus already in a box is received even when nothing is left to send; a character dropped after a bad
  rec is no longer retried every round.
- Backup: backup/MuleLogger v2.14.0 2026-09-28.lua, CHANGELOG / README v2.14.0.

## v2.16.0 (2026-09-28) - //ml humus: weighted shares

- Mark: targets are weighted instead of equal. Weight = furrows / 3 (each missing furrow = 1/3 less: 3 furrows = 1,
  2 = 2/3, 1 = 1/3) x seed speed from the character's characters.lua `harvest_time` (1h or less = x4, 6h or more
  = x1, straight line in between). Target = everything / sum of weights x own weight, rounded down. The sender
  (Woodvf) is weighted too and keeps the rest. A character already over its target is left alone and the others
  worked out again.
- Furrow count from GardenHelper's data/settings.xml (`furrow_N_state` not `not_found`); none saved = 3 assumed,
  with a warning.
- The run logs every target with its weight, e.g. `Bonevf 14 (3F 1h x4)`.
- New config: `humus_fast_seed_hours` (1), `humus_slow_seed_hours` (6), `humus_fast_seed_multiplier` (4).
- Backup: backup/MuleLogger v2.15.0 2026-09-28.lua, CHANGELOG / README v2.15.0.

## v2.18.0 (2026-09-29) - //ml login

- Mark: new `//ml login`. Start logged into any character; from the next one down `character_order` (wrapping,
  the logged-in one last) it logs into every character without today's daily login (`//ml status` L not `D`),
  runs `//gh roe auto` (RoE objectives + Unity chat line; `set_roe` / `unity_chat` switches and the chat limit
  apply), then logs out to the next. Nothing else is done. The logged-in character, if still missing today's
  login, is logged out and back in at the end. Stays on the last one.
- `login_to_character` takes `relog` (log out and back into the same character).
- Backup: backup/MuleLogger v2.17.0 2026-09-29.lua, CHANGELOG / README v2.17.0.

## v2.19.0 (2026-09-30) - Logout slowdown guard

- Mark: switching characters takes longer and longer. Logs 9/25-9/30: each switch (`/logout` -> next login) creeps
  from ~40s after a fresh client start to ~50s four hours later, then a character-select key is dropped (cursor miss
  9/29 21:01 Genpopvf, 9/30 06:20 Fishvfi). The miss logged straight back out ~10s after login, the game answered
  "You cannot use that command at this time." (still loading), Escape x3 + 2 retries were used up in ~10s and
  `//ml smart` stopped.
- Slowdown guard: every logout and login is timed; (average of the last 3 - fastest since load) x
  `slowdown_wait_factor` (2) is added to the post-logout wait, capped by `max_post_logout_wait_seconds` (60). Logged
  after each logout.
- `/logout` never sooner than `logout_min_seconds_after_login` (30) after a login / zone-in.
- "at this time" refusals: no Escape, `/logout` again every `logout_not_ready_retry_seconds` (5) for up to
  `logout_not_ready_max_seconds` (90), not counted in `logout_retries`. Menu refusals unchanged.
- Backup: backup/MuleLogger v2.18.0 2026-09-30.lua, CHANGELOG / README v2.18.0.

## v2.20.0 (2026-09-30) - furrow recheck

- Needs GardenHelper v2.17.0 (missing seeds are pulled out of other bags; seed in no bag = seed error).
- A character with a seed error never counts as furrow-ready (`//ml smart` won't log in for its furrows);
  `//ml status` F shows `E NO SEED` plus an error line.
- `//ml furrow recheck`: clears the seed error for every character that has one, logs into each (from the
  logged-in one down the list) and runs the normal pass (`//gh full`). Still no seed = error again, listed at the
  end. Stays on the last one.
- Backup: backup/MuleLogger v2.19.0 2026-09-30.lua, CHANGELOG / README v2.19.0.

## v2.21.0 (2026-09-30) - //ml arbor

- Mark: new `//ml arbor`. Counts the Arborfruit Seed (`arbor_item`) of every character whose characters.lua `seed`
  (its override, else `defaults.seed`) is Arborfruit Seed and evens it out so highest - lowest is at most
  `arbor_spread` (5). Characters planting anything else are not counted or touched. `skip_characters`,
  `receive_mail = false`, `furrow = false` and characters with no findAll file are left out.
- Counts: findAll's saved inventories (same bags as `//ml humus`; the logged-in character live) plus what is waiting
  in each Delivery Box (Mail.lua).
- Moves as little as it can: of the bands `arbor_spread` wide that fit the total, the one that changes the fewest
  characters (then moves the fewest seeds) is used. Over the band = gives down to its top, under = gets up to its
  bottom, inside = left alone unless the total needs one more / less somewhere.
- Rounds: log into each giver (the logged-in one first; `//gh rec force` first if it has some in its own box),
  `//gh mailitem` to the takers still short, `//findall`; then each taker, `//gh rec force`, `//findall`. A full
  outbox carries on next round. Recounted every run, so a restart just plans again. Stays on the last one.
- New config: `arbor_item`, `arbor_spread`, `arbor_timeout_seconds`.
- Backup: backup/MuleLogger v2.20.0 2026-09-30.lua, CHANGELOG / README v2.20.0.

## v2.22.0 (2026-09-30) - //ml smart Tier 8 = //ml arbor

- Mark: `//ml arbor` is now the last `//ml smart` tier. When nothing else is due (Tiers 0-7) and the Arborfruit Seed
  spread between the characters planting it is over `arbor_spread`, smart runs the whole `//ml arbor` (givers send,
  takers receive; no garden passes), then carries on as usual.
- The check reads findAll's files, so it runs at most every `smart_arbor_check_seconds` (300), and again right after
  a Tier 8.
- A Tier 8 that fails or ends short (send / rec error, nothing moving, someone still short or something left in a
  box) turns Tier 8 off until the next reset; `//ml arbor` by hand still works.
- New config: `smart_arbor` (true), `smart_arbor_check_seconds` (300).
- Backup: backup/MuleLogger v2.21.0 2026-09-30.lua, CHANGELOG / README v2.21.0.

## v2.23.0 (2026-09-30) - //ml status Ar column

- Mark: new `Ar` column just before gil - Arborfruit Seed (`arbor_item`) held, e.g. `|Ar 24 |`; `+N` when more is
  waiting in its Delivery Box (`|Ar 20+5|`); `?` = no findAll file yet. Logged-in character counted live, the rest
  from findAll's files (same bags as `//ml arbor`). Shown for every character. Also in ML_Status.lua's rows.
- Bag / findAll / Delivery Box counts moved from HUMUS into local helpers ahead of the status report; HUMUS.count /
  findall_count / in_box point at them (no change for `//ml humus` / `//ml arbor`).
- Backup: backup/MuleLogger v2.22.0 2026-09-30.lua, CHANGELOG / README v2.22.0.

## v2.23.1 (2026-09-30) - login arrival wait for cash / rec / etc.

- Mark: `//ml cash` (and `//ml smart` Tier 7) opened the Delivery Box ~15s after logging into the receiver (BOneVF),
  before the garden had loaded. The shared login used by `//ml cash`, `rec`, `extend`, `humus`, `arbor`, `login` and
  `furrow recheck` now does the standard arrival wait: until `arrival_wait_seconds` (30) after selecting the character,
  then in the Mog Garden polls for the Green Thumb Moogle - same as a garden pass. `mail_sweep_settle_seconds` still
  follows.
- Backup: backup/MuleLogger v2.23.0 2026-09-30.lua, CHANGELOG / README v2.23.0.

## v2.24.0 (2026-10-01) - //ml coalition

- Mark: `//ml coalition` - Shadowhammer (`coalition_from`) mails 1 (`coalition_amount`) Coalition Humus
  (`coalition_item`) to every other character. `//ml coalition <n>` sends n each. Only `skip_characters` /
  `receive_mail = false` are left out; `furrow = false` characters get one too.
- Same engine as `//ml humus <n>`: HUMUS.give now takes a spec (sender, item, progress file, command name, furrow
  filter). Outbox fills (8 per round), log in to each receiver for `//gh rec force` + `//findall`, back to the sender.
  Progress in `data/coalition_give.lua`; `//ml coalition reset` drops it. `//ml humus` unchanged.
- New config: `coalition_from`, `coalition_item`, `coalition_amount` (1), `coalition_timeout_seconds` (300).
- Backup: backup/MuleLogger v2.23.1 2026-10-01.lua, CHANGELOG / README v2.23.1.

## v2.25.0 (2026-10-01) - //ml rich humus, //ml coalition humus, Delivery Box relog

- Mark: renamed `//ml humus` to `//ml rich humus` and `//ml coalition` to `//ml coalition humus` (amount / `reset`
  options unchanged). The old names only print the new command. Log prefixes are now "Rich Humus:" / "Coalition
  Humus:". Config keys (`humus_*`, `coalition_*`) and data files (`data/humus_give.lua`, `data/coalition_give.lua`)
  unchanged.
- First `//ml coalition` run (Shadowhammer 10/1 12:51) failed: started 43s after walking into the Mog Garden from Port
  San d'Oria (not a login), the Green Thumb Moogle could not be targeted for 60s and the Delivery Box (send) never
  answered 3 tries. Every working humus run had a fresh login. Now an outbox fill (`HUMUS.fill`) that answers FAILED
  with nothing sent logs the sender out and back in once per run, then tries again (log line shows player status and
  zone).
- Backup: backup/MuleLogger v2.24.0 2026-10-01.lua, CHANGELOG / README v2.24.0.

## v2.26.0 (2026-10-01) - garden-loaded check everywhere

- Mark: "garden is loaded" is GardenHelper's `//gh loaded` (needs GardenHelper v2.18.0): normal arrival wait, settarget
  the Green Thumb Moogle, hold 1s, Escape, settarget again right away, hold 1s. Every MuleLogger login into the Mog
  Garden (passes, smart, rec, cash, extend, humus, arbor, login) asks for it once the moogle shows up, instead of only
  checking that he exists.
- `//ml rich humus` / `//ml coalition humus` check it before every outbox fill, also when started on the sender right
  after walking in. Not loaded = one relog of the sender per run, checked again; still not loaded = stop, nothing sent.
  New config `garden_loaded_timeout_seconds` (420).
- Mailbox: `//gh mailitem` opens the Delivery Box exactly like `//gh send` / `rec` / `gil`. The 13:09-13:19 failures hit
  `//ml rec` on Woodvf and Smithvf too - not humus-specific. GardenHelper inv.lua v4.9.0 now logs whether the box
  answered.
- Backup: backup/MuleLogger v2.25.0 2026-10-01.lua, CHANGELOG / README v2.25.0.

## v2.27.0 (2026-10-01) - Count first, then top up (Mark)

- `//ml coalition humus [n]` and `//ml rich humus <n>` check how many of the item every receiver already has
  BEFORE planning the sends: findAll saved inventory (logged-in character live) + its Delivery Box (Mail.lua).
  n is now what each should END UP with: sent `n - has - box`; anyone already at n is left alone.
- The plan line shows everyone's count; no findAll file = counted as 0 (warned).
- Restarts are safe from the counts alone - `data/humus_give.lua` / `data/coalition_give.lua` are no longer
  used (a leftover one is removed at the start). `... reset` only removes a leftover file.
- `//ml rich humus` without an amount unchanged.
- Backup: backup/MuleLogger v2.26.0 2026-10-01.lua, CHANGELOG / README v2.26.0.

## v2.29.0 (2026-10-03) - //ml smart Tier 10: Rich Humus shared equally (Mark)

- New last tier below Tier 9 (send): when nothing else is due and anyone is short of an EQUAL share of
  `humus_item` (Rich Humus), the whole even-out runs. No furrow / seed weights.
- Who: `humus_from` (Woodvf) always, plus everyone `//ml rich humus` sends to (`skip_characters`,
  `receive_mail = false`, `furrow = false`, no findAll file left out).
- Anyone over gives, not only Woodvf - the `//ml arbor` engine, now driven by a spec (`ARBOR.arbor_spec`,
  `ARBOR.humus_spec`). Goal: highest - lowest at most `smart_humus_spread` (1 = everyone equal, remainder one each).
- By hand: `//ml rich humus even`. Weighted `//ml rich humus` and `//ml rich humus <n>` unchanged (Tier 10 will
  even out a weighted share-out again).
- A failed / short Tier 10 run turns it off until the reset. New config `smart_humus` (true),
  `smart_humus_spread` (1), `smart_humus_check_seconds` (300).
- Backup: backup/MuleLogger v2.28.0 2026-10-03.lua, CHANGELOG / README v2.28.0 2026-10-03.md.

## v2.30.0 (2026-10-03) - //ml smart Tier 7 tops everyone off (Mark)

- Removed the once-per-garden-day limit on Tier 7: it is picked whenever anyone is under `cash_threshold` and nothing
  above it is due. (It sat idle overnight with Bonevf at 1.0M because Bonevf had already had its one send that day.)
- A Tier 7 now runs the whole round (`CASH.top_up_all`, shared with `//ml cash`): everyone under `cash_threshold`,
  lowest first, until nobody is left under it.
- Each send is enough to reach `cash_threshold` in one go, never less than `cash_amount` (`CASH.amount_for`) -
  e.g. 1.0M gets 2.0M, 2.9M still gets 1M. `//ml cash` by hand does the same.
- Unchanged: `cash_reserve` (5M) is kept; a failed / reserve-stopped Tier 7 turns it off until the reset;
  `smart_cash = false` turns it off.
- Backup: backup/MuleLogger v2.29.0 2026-10-03.lua, CHANGELOG / README v2.29.0 2026-10-03.md.

## v2.31.0 (2026-10-03) - Garden must be loaded first, always (Mark)

- Mark: `//ml extend` went ahead before the garden had loaded. Every MuleLogger function must wait for the garden to
  load fully and pass the standard Green Thumb Moogle 2x check first.
- Every login into the Mog Garden (`login_to_character` - extend, cash, rec, rich / coalition humus, arbor, login - and
  the garden pass in the rotation / smart) now waits for `//gh loaded`. No more "proceeding anyway".
- `login_to_character`: the zone is read again after the arrival wait (it could read as "not the garden" while still
  loading, which skipped the check). Not loaded = one more check, then one relog, then the run stops.
- `//ml extend` when already on the character: the 2x check first too (one relog if it fails).
- Garden pass: not loaded = one more check, then that character is skipped (`skipped_not_loaded`; no pass, RoE or
  inventory). Also checked when already logged in with no arrival time left (was "proceeding").
- `poll_for_furrow_entities` no longer counts the moogle merely being there as loaded.
- GardenHelper v2.22.0 refuses garden commands until loaded and prints `GardenLoadedResult: FAILED`; MuleLogger stops
  waiting for that command's answer right away (`NOTLOADED`) instead of sitting out the timeout.
- Backup: backup/MuleLogger v2.30.0 2026-10-03.lua, CHANGELOG v2.30.0 2026-10-03.md.

## v2.31.1 (2026-10-03) - //ml cash mails whole 1M amounts (Mark)

- `//ml cash` / Tier 7 failed on Bonevf twice: GardenHelper's Set was refused (result BB) for 1,990,076 gil. Every gil
  mail that has ever gone through was exactly 1,000,000.
- `CASH.amount_for` rounds the top-up UP to whole `cash_amount`s (at most 8 = one outbox): 1.0M gets 2 x 1M, 2.9M gets 1 x 1M.
- `CASH.send_one`: one `//gh gil <name> <cash_amount>` per mail, all before logging into the receiver. If a later mail
  fails, the receiver still takes what went, then the run stops as failed.
- Reserve check covers the whole total, as before. GardenHelper unchanged.
- Backup: backup/MuleLogger v2.31.0 2026-10-03.lua, CHANGELOG v2.31.0 2026-10-03.md.

## v2.32.0 (2026-10-03) - //ml extend lines every assistant up (Mark)

- Mark: instead of telling you to type 9 for every assistant, `//ml extend` should work out how many weeks each one
  needs so that all assistants expire within 7 days of the longest contract.
- First finds the longest contract on any character (estimated days left today) = the target. Each assistant gets
  `floor((target - days left) / 7)` weeks: ends within 7 days of the target, never past it. 0 = left alone.
- Only characters with an assistant more than 7 days short (or never read) are visited. The plan is logged up front,
  e.g. `Woodvf: Kuyin 12d +6w, Susuroon 55d ok`.
- Sends `//gh emp extend <days> target <target> auto` (needs GardenHelper v2.23.0): GardenHelper reads the exact days,
  tells you the number to type for each assistant, and backs out (nothing paid) if a different number is typed.
- Longest contract under `extend_min_days` (30): it gets 9 weeks and longest + 63 becomes the target.
- No contract read on any character yet: the old way (type 9 yourself).
- `//ml status` A column x unchanged (under 30 days).
- Backup: backup/MuleLogger v2.31.1 2026-10-03.lua, CHANGELOG v2.31.1 2026-10-03.md.

## v2.33.0 (2026-10-04) - //ml rich humus no longer starts on Woodvf (Mark)

- Mark: `//ml rich humus` should not have to start with Woodvf any more - it should use the count of Rich Humus every
  character has, then decide whether any redistribution is needed based on who has how many.
- Counts first: findAll + Delivery Box for everyone (the logged-in character live); no findAll file = 0 (warned).
- Same weights as before (furrows / 3 x seed speed) between `humus_from` (Woodvf, always counted) and everyone it used
  to send to (`skip_characters` / `receive_mail = false` / `furrow = false` left out).
- Only characters more than `humus_tolerance` (new config, 1) off their share move, back to within it. Anyone over
  gives - not only Woodvf - and Woodvf is only logged into if it has to give or take. Nothing out of line = nothing moves.
- Engine: `ARBOR.run` with the new `ARBOR.rich_spec()`; per-character bounds via `ARBOR.fit` / `ARBOR.weighted_plan`.
  The old Woodvf-only `HUMUS.run` was removed.
- Unchanged: `//ml rich humus <n>`, `//ml rich humus even` (Tier 10), `reset`, `//ml coalition humus`.
- Backup: backup/MuleLogger v2.32.0 2026-10-04.lua, CHANGELOG / README v2.32.0 2026-10-04.md.

## v2.35.0 (2026-10-05) - Tier 9 knows mail_cap (Mark)

- Goes with GardenHelper inv v4.13.0's ItemTable `mail_cap`: `SEND.pending` (smart Tier 9) caps each predicted send
  at `mail_cap` minus what `mail_to` already has (findAll / live + Delivery Box), so a character isn't visited just
  to mail items its recipient is already full of (//gh sell sells those during its garden pass).
- `SEND.pending(name, here, item_data, inv_data)` - new 4th argument (Mail.lua via `INV.load()`).
- Untested live.
- Backup: backup/MuleLogger v2.34.0 2026-10-05.lua, CHANGELOG v2.34.0 2026-10-05.md.

## v2.36.0 (2026-10-09) - Shining Stars column (Mark)

- Mark: ML status should show each character's Shining Stars right after the M (mail) column, padded for 3 digits:
  `|M n|S 125|` / `|M n|S  25|`.
- Read from GardenHelper v2.25.0's per-character `shining_stars` (data/settings.xml); `?` = not seen yet (`|S   ?|`).
- Same row in `//ml status` and ML_Status.lua; the status key and `//ml help` letters mention S.
- Backup: backup/MuleLogger v2.35.0 2026-10-09.lua.

## v2.37.0 (2026-10-09) - Storage column (Mark)

- Mark: ML status should also track the Storage bag (max 80 slots, some characters have 0), right after S:
  `|S  25|Str80|` / `|Str 5|` / `|Str 0|`.
- Read from GardenHelper v2.26.0's per-character `storage_slots` (data/settings.xml); `?` = not read yet (`|Str ?|`).
- Same row in `//ml status` and ML_Status.lua; the status key and `//ml help` letters mention Str.
- Backup: backup/MuleLogger v2.36.0 2026-10-09.lua.

## v2.37.1 (2026-10-11) - SetTarget no longer needed (Mark)

- Mark: MuleLogger and GardenHelper should run without the external SetTarget addon.
- MuleLogger never sent `settarget` itself - every target (furrows, nodes, NPCs, the Green Thumb Moogle 2x check in
  `//gh loaded`) is GardenHelper's. GardenHelper v2.27.0 has the targeting built in, so with it SetTarget can be unloaded.
- Comment on `gh_garden_loaded` updated; README Requirements mention GardenHelper v2.27.0+ for SetTarget-free runs.
- No behaviour change. Backup: backup/MuleLogger v2.37.0 2026-10-11.lua (plus CHANGELOG / README v2.37.0 2026-10-11.md).

## v2.38.0 (2026-10-12) - 10s longer wait after logout (Mark)

- Mark: the MuleLogger process needs to wait an additional 10 seconds after logging out before changing characters on
  the character-select screen.
- `post_logout_wait_seconds` 20 -> 30. The caps move up with it so the extra 10s always applies:
  `cursor_miss_max_logout_wait_seconds` 40 -> 50, `max_post_logout_wait_seconds` 60 -> 70.
- Every character switch goes through `logout_current_character()`, so this covers start, smart, rec, cash, extend,
  login, humus, arbor etc. README config table / cursor-miss text updated.
- Backup: backup/MuleLogger v2.37.1 2026-10-12.lua (plus CHANGELOG / README v2.37.1 2026-10-12.md).

## v2.39.0 (2026-10-21) - Kitron Macaron column (Mark)

- Mark: for ML status and GH status, track how many Kitron Macarons each character has, like `|KM14|`.
- New `|KM..|` column right after Str, right-aligned to 2 digits: `|Str80|KM14|`, `|KM 5|`, `|KM 0|`, `|KM ?|`.
- Read from GardenHelper v2.28.0's per-character `kitron_macarons` (data/settings.xml) - the total across inventory,
  safe, safe2, storage, locker, satchel, sack and case. `?` = not counted yet (fills in on that character's next login).
- Status key (ML_Status.lua) and `//ml help` status letters updated.
- Backup: backup/MuleLogger v2.38.0 2026-10-21.lua.

## v2.40.0 (2026-10-23) - //ml smart Tier 11: plant again when the seed is back (Mark)

- Mark: when a character shows NO SEED in the garden status but the seed is available later, add a tier to plant it again.
- New Tier 11, checked right after Tier 1 (furrows ready): a character with a GardenHelper seed error (`//ml status` F
  `E NO SEED`) whose seed has turned up since. The logged-in character first, then `character_order`.
- Seed = the one named in the error (`No <seed> in any bag`), else its characters.lua seed (override, then default).
- Counted in its bags (findAll's file; live bags for the logged-in character) and its Delivery Box (Mail.lua tracked
  mail that Tier 6 could receive - not with `mail_dry_run`, `skip_characters` or `receive_mail = false`).
- Seed in the bags: clear the error (GardenHelper settings.xml + `//gh reloadstatus`), log in, pass (`//gh full`) - it plants.
- Only in the Delivery Box: log in, pass (furrows still skipped), `//gh inv rec auto` if the seed isn't in the bags
  yet, clear the error, second pass to plant.
- Then `//findall`. If the seed error is back, that character isn't picked again until its seed count changes or the
  reset, so smart can't loop on it.
- New config `smart_seed` (true). `//ml status`: the seed error line (and ML_Status.lua note) add
  `but <seed> is back (...), //ml smart Tier 11 replants`. `//ml help` mentions Tier 11.
- Furrows on a seed-error character with no seed anywhere are still skipped until `//ml furrow recheck` (unchanged).
- Backup: backup/MuleLogger v2.39.0 2026-10-23.lua (plus CHANGELOG / README v2.39.0 2026-10-23.md).

## v2.40.1 (2026-10-24) - Tier 11 shows as due (Mark)

- Mark: several characters showed F `E NO SEED` while holding their Arborfruit Seeds - Tier 11 looked like it wasn't working.
- Cause: the `//ml smart` run that day was the v2.39.0 MuleLogger still loaded in game (console.log: v2.40.0 first
  loaded at 16:22, after the run ended). v2.39.0 has no Tier 11, so the arbor run topped them up but nobody replanted.
  Tier 11's pick/visit code is unchanged.
- Status fix: a seed-error character whose seed is back now counts as due - `visit_now = true` and
  `Furrows (seed back - Tier 11 replants)` in ML_Status.lua's left list, in the "need processing" count, and in
  `//ml smart`'s `[N] queued` count.
- Backup: backup/MuleLogger v2.40.0 2026-10-24.lua (plus CHANGELOG / README v2.40.0 2026-10-24.md).

## v2.41.0 (2026-10-26) - //ml eph and //ml smart Tier 12: Ephemeral Moogle crystals to the crafters (Mark)

- Mark: a new lowest tier - the mules that don't craft (Goldvf, Fishvf, Fishvfi, Cookvf, Genpopvf, Seedsvf, Gearvf,
  Craftvf, Foodvf) send crystals saved at their Ephemeral Moogle (144 of a type or more) to the crafting characters,
  full stacks of clusters only (144 at a time); keep a running total of each crafter's crystals per type and send to
  whoever has the least of that type.
- New config: `eph_donors` (those nine), `eph_crafters` (`shadowhammer`, `woodvf`, `smithvf`, `clothvf`,
  `leathervf`, `bonevf`, `alchemyvf` - everyone else in `character_order`), `eph_stacks_per_trip` (8),
  `eph_timeout_seconds` (300), `smart_eph` (true).
- Running total per crafter and element = bags (findAll's saved inventory, live for the logged-in one; crystals + 12 per
  cluster, same bags as rich humus) + its own Ephemeral Moogle stock (GardenHelper v2.29.0's `eph_crystals`) +
  crystals / clusters still in its Delivery Box (Mail.lua). Updated after every send within a run; stored with each
  donor's stock, the crystals sent to each crafter so far and a log (last 200 sends) in `data/eph_crystals.lua`.
- Donor visit (`EPH.visit`): log in (if needed), `//gh ephstock` (fresh stock), then per element while 144+ are
  stored: `//gh ephwithdraw <element> <k>` (k = up to `eph_stacks_per_trip` stacks; GardenHelper takes fewer if
  inventory is short of free slots), each of the stacks that came out assigned to the crafter with the fewest of that
  element (counting the ones already assigned), `//gh mailitem <cluster id> name:12 ...` (HUMUS.fill - garden-loaded
  check, one relog on a failed empty send). Outbox full / failed send: the clusters not mailed go back with
  `//gh crystals`, the rest waits. Then `//findall` and `//gh ephstock` again.
- `//ml eph`: every donor with a full stack (saved stock), the logged-in one first; stops on a failed withdrawal.
  `//ml eph status`: totals per crafter (Fi Ic Wi Ea Li Wa Lt Dk), sent so far, donors with full stacks, unknown
  counts - no logins, file rewritten.
- `//ml smart` Tier 12, after Tier 10 (the very last of the work that is due now): `EPH.smart_pick` - a donor allowed to
  send (not `mail_dry_run` / `skip_characters` / `send_mail = false`) with a full stack saved, and at least one crafter
  that can receive. The logged-in donor first, then `eph_donors` order. After a visit that ended `left` / `none` the
  donor isn't picked again until its stock changes or the reset (`state.eph_suppressed`); `failed` (no clusters came
  out) also turns Tier 12 off until the reset (`state.eph_suppressed_day`).
- The crafters pick the clusters up as tracked mail (Tier 6); their next pass trades them into their own moogle as
  usual, which still counts in their total.
- `//ml help`: eph, eph status, Tier 12. README: commands, Tier 12 row, config rows.
- Needs GardenHelper v2.29.0 (Ephemeral Moogle stock, `//gh ephstock`, `//gh ephwithdraw`). Each character's stock
  is known after its first login with v2.29.0 loaded - until then it counts as 0 (crafter) / is not picked (donor).
- Backup: backup/MuleLogger v2.40.1 2026-10-26.lua (plus CHANGELOG / README v2.40.1 2026-10-26.md).

## v2.41.1 (2026-11-03) - Reads GardenHelper's item table from characters.lua item_table (Mark)

- GardenHelper v2.31.0 moved Mark's populated item table to `ItemTable_Shadowhammer.lua` and ships a clean
  `ItemTable.lua`; GardenHelper's `characters.lua` has a new top-level `item_table` that names the file to use.
- MuleLogger now reads that same setting (`gh_item_table_name()`: `item_table` if it is a plain `.lua` file name in
  the GardenHelper folder, else `ItemTable.lua`) for `INV.load` (`//ml status` I / M columns, Tier 6, the
  `mail_dry_run` / `skip_characters` checks) and `SEND.load_items`.
- Backup: backup/MuleLogger v2.41.0 2026-11-03.lua, backup/CHANGELOG v2.41.0 2026-11-03.md.

## v2.42.0 (2026-12-01) - Faster garden-loaded wait (Mark)

- Mark: the wait after each login before the garden run (~60s) was too long.
- `arrival_wait_seconds` 30 -> 0: after the zone check MuleLogger polls for the Green Thumb Moogle and asks
  `//gh loaded` straight away. GardenHelper v2.36.0 answers as soon as its zone-in packet check passes (client drew
  the zone, inventory loaded, arrival event over, moogle + furrow 1 loaded - ~20s after zoning in the Fishvf capture);
  it still falls back to its 45s wait + moogle target check when it can't tell.
- Backup: backup/MuleLogger v2.41.1 2026-12-01.lua, backup/CHANGELOG v2.41.1 2026-12-01.md.

## v2.43.0 (2026-12-01) - Character-select frame watch (Mark)

- Mark: switching characters takes so long; can ML see which character is selected or when the character-select
  screen is ready for input (packets / server messages)?
- What Windower allows: on the character-select screen there are no game-server packets for addons (the lobby
  traffic isn't passed to Lua) and no API for the cursor position - so the highlighted character can't be read.
  The login afterwards is still checked (cursor-miss guard). What does work there: the `prerender` event fires
  every frame. Loading shows as frame stalls; a drawn screen gives steady frames.
- Every logout now watches the frames and logs "Character select: frames steady at Ns (N stall(s)); waited Ms".
- `charselect_use_frames` (default false - measuring only): when true the first character-select key goes once the
  frames have been steady `charselect_steady_seconds` (4), never before `charselect_min_seconds` (10) and never later
  than the normal wait (post_logout_wait_seconds + slowdown/miss extras). Turn it on after a few switches show the
  "steady at" times sitting well inside the 30s wait.
- Backup: backup/MuleLogger v2.42.0 2026-12-01.lua, backup/CHANGELOG v2.42.0 2026-12-01.md.

## v2.44.0 (2026-12-01) - Character-select probe (Mark)

- The v2.43.0 frame check logged "frames steady at 0.0s (0 stalls)" on every logout: the character-select screen
  loads without a single frame over 0.25s, so frame stalls can't tell when it is ready.
- Each logout now appends to `data/charselect.log`: frames per second and the slowest frame (ms) for every second of
  the post-logout wait, and every Windower `get_info()` field (plus the player) that changed, with the second it
  changed. A couple of logouts show what moves when the list is ready; ML can then wait on that.
- Measuring only (`charselect_probe = true`); the 30s wait is unchanged.
- Backup: backup/MuleLogger v2.43.0 2026-12-01.lua.

## v2.45.0 (2026-12-01) - Screen watcher for character select (Mark)

- New `tools/charselect_watch.py` (Windows, Python 3: `py -m pip install mss numpy pywin32`). Calibrate it once on a
  ready character list (`py charselect_watch.py calibrate`), then leave `py charselect_watch.py watch` running. While
  ML waits after a logout it compares the FFXI window with the calibration (animated parts ignored) and tells ML
  "ready" through `data/charselect_ready.txt` (ML writes `data/charselect_request.txt` while it waits).
- A file instead of typing `//ml ...` into the console: nothing is typed into the game, it works with the window in
  the background, and it can't clash with ML's own Down/Enter keys. `//ml charselect ready` does the same by hand.
- `charselect_screen = 'measure'` (default): only logs "the screen watcher said ready at Ns". `'use'`: the first key
  goes `charselect_screen_settle_seconds` (1) after it, not before `charselect_screen_min_seconds` (3), never later
  than the normal wait (no answer = the normal 30s). `'off'`: ignored.
- Backup: backup/MuleLogger v2.44.0 2026-12-01.lua.
- tools/charselect_watch.py v1.1.0: calibration runs 15s (`--seconds`) while you press Down over several characters;
  every screen cell that changes with the selection (highlight, model, name panel) is left out of the match, so one
  calibration works for every character. Warns when under 20% of the screen stayed steady.

## v2.46.0 (2026-12-01) - Real login times; screen watcher v1.2.0 (Mark: "did it work?")

- It didn't: the v1.1.0 calibration kept 0% of the screen (the fade between characters, the moving clouds and the
  big character model change everything when every frame has to match), so it could never say ready - ML logged
  "no ready from the screen watcher".
- tools/charselect_watch.py v1.2.0: 192x108 grid; a cell is steady when it matched in 85% of the calibration
  frames (the UI - logo, Load/Save, character list, bottom bar - stays in, the highlight moving through the list
  doesn't knock it out). Saves the calibration frames, and with `watch --record` each wait's frames, for tuning.
- Slowdown guard: the login time now ends at the zone-in packet (0x00A). It was ending ~50s later at the book
  trip's zone change ("last login 49-52s (fastest 6s)"), which added +43-58s to the next wait - 70s instead of 30s
  on 3 of the last 5 switches.
- Backup: backup/MuleLogger v2.45.0 2026-12-01.lua, backup/charselect_watch v1.1.0 2026-12-01.py.

## v2.47.0 (2026-12-02) - ML starts the screen watcher itself (Mark)

- At each logout ML checks the watcher's heartbeat (`data/charselect_watch_alive.txt`, written every 2s). Older than
  10s = not running: ML starts `pyw tools\charselect_watch.py watch` (no console window; `charselect_watch_command`,
  extra options in `charselect_watch_args`, e.g. `--window 1`).
- tools/charselect_watch.py v1.3.0: heartbeat file, output to `data/charselect_watch.log` when started without a
  console (trimmed at 1 MB), refuses to run twice, closes itself a minute after the last FFXI window closes
  (`--exit-after`).
- Not calibrated = not started (one log line). Two starts that never answer = one error line, no more tries until
  `//lua r mulelogger`. `charselect_watch_autostart = false` = start it yourself as before.
- Backup: backup/MuleLogger v2.46.0 2026-12-02.lua, backup/charselect_watch v1.2.0 2026-12-02.py.

## v2.48.0 (2026-12-02) - pol.exe memory guard (Mark: crashes during //ml smart)

- The crashes are the 32-bit game (pol.exe) running out of address space: console.log shows "not enough memory"
  errors before earlier crashes, and GardenHelper's memory report measured ~1.72 GB virtual growing ~2 MB per
  character login - 2 GB is the limit (4 GB if Large Address Aware). Last crash: during the mule run ~01:40, about
  4 hours after the game was started.
- At every logout ML reads pol.exe's virtual size (GardenHelper's memcheck_pol.vbs, no window) and logs
  "pol.exe memory: N MB of 2048 MB". From `pol_memory_warn_mb` (1800) it warns; at `pol_memory_stop_mb` (1900) it
  stops the run at character select - nothing half done - and asks for a game restart.
- A reading over 2100 MB = Large Address Aware: both limits move up 2048 MB. `pol_memory_guard = false` = off.
- Backup: backup/MuleLogger v2.47.0 2026-12-02.lua.

## v2.49.0 (2026-12-05) - character select uses the screen watcher

- `charselect_screen` 'measure' -> 'use' (Mark). The first character-select key now goes 1s after
  tools/charselect_watch.py says ready (never before 3s) instead of always waiting the full post-logout time.
- Its log on 2026-12-05: ready at 6.4s and 7.5s while ML waited 70s each time - about 60s saved per character.
- No ready (watcher missed it or isn't running) = the normal wait, as before.
- Backup: backup/MuleLogger v2.48.0 2026-12-05.lua.

## v2.50.0 (2026-12-05) - lean mode

- Mark: overnight runs log in and out slower and slower. charselect.log showed the frozen time after /logout growing
  from ~0s to 23s over ~110 logins in one game session; pol.exe at 1875 of 2048 MB.
- When a run starts, ML reads the loaded addons (//lua memory's list in console.log), unloads every one not in
  `lean_keep` (MuleLogger, GardenHelper, findAll, FastCS, SetTarget, ConsoleBG, Logger, timestamp, Silence) and sets
  draw distance `lean_drawdistance` (1). enemybar, for one, reloaded itself at every logout.
- `lean_end_delay_seconds` (60) after the run ends, the same addons are loaded back and draw distance goes to
  `lean_drawdistance_restore` (10). The list is kept in data/lean_state.lua, so a //lua r mulelogger mid-run still
  restores them.
- `//ml lean [status|off|on]` - off = load them back now (for the rest of this run), on = unload now.
  `lean_mode = false` turns it off.
- Backup: backup/MuleLogger v2.49.0 2026-12-05.lua.

## v2.51.0 (2026-12-05) - faster hand-off to GardenHelper

- Mark: speed up how ML waits for the garden and triggers GardenHelper.
- Waiting for GardenHelper's answer lines (GardenLoadedResult, DueCheckResult, RoEResult, InvResult, ...) and for the
  end of `//gh full` now looks every 0.1s instead of every 1s - about half a second saved per answer, several per
  character.
- Pairs with GardenHelper v2.50.0 (no second ~20s load wait after `//gh loaded`).
- Backup: backup/MuleLogger v2.50.0 2026-12-05.lua.

## v2.52.0 (2026-12-05) - contract extensions without typing

- Mark, with GardenHelper v2.51.0 (extends by packet, from his capture on Fishvf).
- `//ml extend`: GardenHelper does each assistant by packet - nothing to type. The weeks box only opens if the moogle
  doesn't answer.
- New `//ml smart` Tier 13 (the very last, `smart_extend`): any character with an assistant under `extend_min_days`
  (A x) = the whole `//ml extend` round, `nohand` (never waits for typing). A round that doesn't finish switches Tier 13
  off until the next reset.
- `//gh full` extends by itself too (GardenHelper `employment_auto_extend`), so characters visited for other work are
  done on the way.
- Backup: backup/MuleLogger v2.51.0 2026-12-05.lua.

## v2.53.0 (2026-12-13) - Memory guard no longer stops the run (Mark)

- 12/13 01:38 the guard stopped `//ml smart` at character select after Fishvf (pol.exe 2023 MB of 2048 MB). Its
  message was lost among Logger errors, so it looked like a stall.
- Now it never stops: past `pol_memory_stop_mb` it logs "Past the stop line - carrying on" and the run continues
  until the game crashes. `pol_memory_stop_run = true` brings the stop back. The reading after every logout stays.
- Backup: backup/MuleLogger v2.52.0 2026-12-13.lua.

## tools/charselect_watch.py v1.4.0 (2026-12-14) - Watches the character list only (Mark: "is it working?")

- Partly: of 336 waits since 12/2 it answered "ready" in 207 (median 13-18s, lately 26-29s) and missed the rest -
  ML then used its 30s wait. The two recordings (12/2) show why: it compared most of the screen, and the 3D scene
  changes with the selected character and its sky / night background (a ready screen scored 0.17 and 0.95 against
  the 0.12 line), while the character list was drawn ~4s after the logout both times.
- Now only the character list panel (bottom right) is compared, by shape (correlation) instead of brightness:
  ~0 while loading, 0.86-0.97 once drawn - both recordings say ready at ~3.5s. Ready = score (1 - correlation)
  at or under 0.2 for 0.5s. The existing calibration still works; nothing to redo.
- It exits by itself when charselect_watch.py or the calibration changes, and MuleLogger starts the new one at the
  next logout (no more Task Manager after an update). Uses mss.MSS (no deprecation warning).
- With charselect_screen = 'use', ML's first key now goes ~5s after the logout (ready + 1s settle, not before 3s)
  instead of ~27-30s. The cursor-miss guard still adds 5s and stops after 4 misses in a row.
- Backup: backup/charselect_watch v1.3.0 2026-12-14.py.

## v2.54.0 (2026-12-17) - Login points in //ml status (Mark)

- The L column shows the login campaign points after the letter, right-aligned to 4: `|L d1500|`, `|L n 800|`,
  `|L u   ?|` (? = not seen yet).
- Read from the game's login lines ("You currently have a total of N points." after the daily award, else "You have
  carried over N login points.") on every login and saved per character ~11s later, once the character's settings
  are loaded. Characters show ? until their next login.
- Backup: backup/MuleLogger v2.53.0, CHANGELOG v2.53.0, README v2.53.0 (2026-12-17).

## v2.55.0 (2026-12-17) - //ml login force; login points for everyone (Mark)

- `//ml login force`: every character in the list, even if already logged in today, from the logged-in one down
  (it last). Each: log in, RoE objectives set again (`gh roe force auto`), Unity chat line (GardenHelper's 90-minute
  limit per character still applies), next. Stays on the last one.
- Login points: the game prints them only on a character's FIRST login of the day (Windower's chat logs 12/13-17), so
  a second login can't refresh them. They now live in `data/login_points.lua` for every character, saved the moment
  the line arrives, and are also read from Windower's chat logs (`logs/<Name>_YYYY.MM.DD.log`, last 21 days, the last
  "total of N points" line) when ML loads and at the start and end of every `//ml login` - so `//ml status` shows
  them for characters that aren't logged in.
- Backup: backup/MuleLogger v2.54.0 2026-12-17.lua.

## v2.56.0 (2026-12-18) - //ml buy shank1 [force]

Each character in `character_order` (from the logged-in one down, it last) runs GardenHelper v2.54.0's `//gh buy shank1`
(Greeter Moogle of its city -> Savory Shank -> back to the Mog Garden -> mailed to Shadowhammer) and ML waits for its
BuyResult line (`buy_timeout_seconds`, 480). Skips Shadowhammer, characters done this campaign (`data/buy_done.lua`) and
known login points under 1000 (taken off after a buy); `force` = all. AutoAttack stays loaded in lean mode for the run.
Backup: backup/MuleLogger, README, CHANGELOG v2.55.0 2026-12-18.

## v2.57.0 (2026-12-20) - //ml buy fixes (Mark: it logged into Fishvf, which doesn't have the points)

- GardenHelper on this PC is still v2.53.0 (no `//gh buy`), so every character would have waited out the 480s
  BuyResult timeout. `//ml buy` now checks GardenHelper's version first and says "Run //gh update first".
- Fishvf's saved points were 1000 from 12/17. Its hand purchase on 12/18 never showed a new total, because the game
  shows the total only on the day's first login. Now this login's own points line decides: under the price and
  nothing to mail = skipped, without calling GardenHelper.
- A character that already holds the item (findAll) is included whatever its points; GardenHelper then only mails it.
- Backup: backup/MuleLogger v2.56.0 2026-12-20.lua.

## v2.58.0 (2026-12-20) - Hand purchases count (Mark)

- Every Greeter Moogle prize ("<item> costs N points" then "Obtained: <item>.") takes N off that character's login
  points and is counted for that month: live, and from Windower's chat logs (last 21 days, oldest day first) when ML
  loads and at the start of `//ml login` / `//ml buy`. Saved in `data/login_points.lua`
  (`bought = {["December 2026"] = {["savory shank"] = 1}}`).
- `//ml buy` skips a character "(bought this month)" unless it still holds the item (findAll) - then it only mails.
- Backup: backup/MuleLogger v2.57.0 2026-12-20.lua.

## v2.59.0 (2026-12-21) - Loading no longer freezes the game (Mark)

- The login-points backfill (v2.55-v2.58) read 21 days of Windower chat logs for every character in one go when
  ML loaded and when `//ml login` / `//ml buy` started. The logs are 418 MB for December alone (Shadowhammer ~30 MB
  a day), so the game froze while it read them.
- Each log file is now read once. What it holds (points totals, Greeter Moogle prize lines) is kept in
  `data/login_points_scan.lua` by file size, so only a file that grew (today's) is read again, and the game gets a
  frame after each file that is read. The first load after the update still reads everything once, without freezing.
- `//ml buy` loads AutoAttack at the start whatever lean mode did: after a game restart it wasn't loaded, so the
  Port Windurst mules (Craftvf 12/21) had no `aa nav` to reach the Greeter Moogle in Windurst Walls.
- Backup: backup/MuleLogger v2.58.0 2026-12-21.lua.

## v2.60.0 (2026-12-21) - //ml buy starts with the logged-in character (Mark)

- Logged into Foodvf with the points, `//ml buy shank1` logged out to start on the next mule. Now the logged-in
  character comes first: if it qualifies it buys right there (no logout), then the run goes on down the list.
- Backup: backup/MuleLogger v2.59.0 2026-12-21.lua.

## v2.61.0 (2026-12-21)
- `//ml buy` now remembers purchases made with `//gh buy` by hand: GardenHelper's `BuyResult: DONE ... bought=N` line marks the character done for the month, subtracts the points and counts the purchase (the packet buy shows no "costs N points" line).
- The sweep no longer subtracts points itself (no double count).

## v2.62.0 (2026-12-28) - leaner
- Item lookups through GardenHelper's `itemdb.lua` (GardenHelper v2.60.0+) instead of Windower's `res.items` (~25 MB once touched); falls back to `res.items` if it is missing.
- Garbage collection: `setpause 110` / `setstepmul 300`, a full collect 12s after each login / zone change and every 60s while idle, a small step during a run.
- The login-points scan cache is dropped after each backfill instead of staying in memory.

## v2.63.0 (2026-12-29) - lean mode keeps Bridge loaded (Mark)
- Every run unloaded Bridge until 60s after it ended, so remote status and commands stopped. It now stays loaded in every
  MuleLogger run, whatever `lean_keep` says.
- Backup: backup/MuleLogger v2.62.0 2026-12-29.lua, backup/CHANGELOG v2.62.0 2026-12-29.md.

## v2.64.0 (2026-12-30) - home to the garden first, back to Shadowhammer after (Mark)
- `//ml smart` started outside the Mog Garden goes there first (GardenHelper v2.64.0 `//gh enter home`: AutoAttack stopped, `aa nav`).
- `//ml login` makes no trip: AutoAttack is stopped and it logs out where it stands.
- `//ml login` done, `//ml finish` of a smart run, and `//ml smart` with nothing due for `smart_return_min_minutes` (10) log back
  into `return_character` (shadowhammer; `''` = stay on the last one). `//ml stop` still stops right there.
- Backup: backup/MuleLogger v2.63.0, CHANGELOG, README (2026-12-30).

## v2.64.1 (2026-12-30) - logout countdown followed (Mark)
- `//ml login` from the field gave up during the game's 30s logout countdown, and its second `/logout` cancelled the first.
  It now reads the "Executing logout in N seconds" lines and only waits while they run; an interrupted countdown = `/logout`
  again, up to 5 times.
- Backup: backup/MuleLogger v2.64.0 2026-12-30.lua, backup/CHANGELOG v2.64.0 2026-12-30.md.

## v2.64.2 (2026-12-30)
- The logout countdown is also read when the game puts colour codes around the number.

## v2.65.0 (2026-12-30) - //ml update (Mark)
- `//ml update` installs the newest release from https://github.com/thrydwolfvalefor/mulelogger and reloads. `check` only compares,
  `force` installs it anyway, `previous` / `2.65` / `list` pick an older one (v2.65.0 and up).
- Everything is downloaded and checked first; replaced files go to `backup/`; refused during a run; `data/` and `ML_Status.lua`
  are never touched. New `Update.lua`.
- Backup: backup/MuleLogger v2.64.2, CHANGELOG, README (2026-12-30).

## v2.66.0 (2027-01-01) - every sweep ends on Shadowhammer (Mark)
- `//ml rec` / `mail`, `extend`, `cash`, `buy`, `rich humus`, `coalition humus`, `arbor`, `eph` and `furrow recheck` log back into
  `return_character` (shadowhammer) when they are done, as `//ml login` and `//ml smart` already did.
- Not after `//ml stop`, and not after a login or logout that failed.
- Backup: backup/MuleLogger v2.65.0, CHANGELOG, README (2027-01-01).
