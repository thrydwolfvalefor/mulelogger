-- =====================================================================
-- Update.lua - //ml update: MuleLogger's newest release from GitHub
-- (thrydwolfvalefor/mulelogger, branch main). GardenHelper's updater,
-- loaded by MuleLogger.lua only when it is needed.
--
--   //ml update            newer version on GitHub? install it and reload
--   //ml update check      only compare the versions
--   //ml update force      install GitHub's copy even if not newer
--   //ml update previous   back to the release before yours
--   //ml update 2.65       that version (newest 2.65.x)
--   //ml update list       the versions you can pick
--
-- manifest.txt: "version=X.Y.Z" + "file=<name> <bytes>" per file. Every
-- release is also a branch vX.Y.Z. Everything is downloaded and checked
-- (size, .lua compiles, version) before anything is written; replaced
-- files go to backup/, and a failed write puts them back. Never touched:
-- data/, backup/, ML_Status.lua. Settings live in MuleLogger.lua, so an
-- update replaces hand-made changes there (the old copy is in backup/).
-- Refused during a run. The download blocks the game for a moment.
-- =====================================================================
return function(ml)
    local M = {version = '1.0.0'}

    local REPO_RAW = 'https://raw.githubusercontent.com/thrydwolfvalefor/mulelogger/'
    -- Release versions: branches and tags named vX.Y.Z.
    local VERSION_LIST_URLS = {
        'https://api.github.com/repos/thrydwolfvalefor/mulelogger/branches?per_page=100',
        'https://api.github.com/repos/thrydwolfvalefor/mulelogger/tags?per_page=100',
    }
    local MIN_VERSION = '2.65.0'   -- the first release with //ml update

    local TIMEOUT_SECONDS = 15
    local NOTIFY_FILE = 'data/update_notify.txt'

    -- Files the updater must never write, even if a manifest lists them.
    local function is_user_file(name)
        return name:lower() == 'ml_status.lua'
    end

    -- Plain file names and tools/<name>.py only, known kinds of file.
    local function is_safe_name(name)
        if name:match('^tools/[%w_%-]+%.py$') then return true end
        if name == '' or name:find('[/\\:]') or name:find('%.%.') or name:sub(1, 1) == '.' then return false end
        local n = name:lower()
        return n:match('%.lua$') or n:match('%.md$') or n:match('%.txt$') or n == 'license'
    end

    local function path(name) return windower.addon_path .. name end

    local function read_file(p)
        local f = io.open(p, 'rb')
        if not f then return nil end
        local s = f:read('*a')
        f:close()
        return s
    end

    local function write_file(p, content)
        local f, err = io.open(p, 'wb')
        if not f then return false, err end
        local ok, werr = f:write(content)
        f:close()
        if not ok then return false, werr end
        return true
    end

    -- "2.31.0" vs "2.32.0" -> -1 / 0 / 1.
    local function ver_cmp(a, b)
        local pa, pb = {}, {}
        for n in tostring(a):gmatch('%d+') do pa[#pa + 1] = tonumber(n) end
        for n in tostring(b):gmatch('%d+') do pb[#pb + 1] = tonumber(n) end
        for i = 1, math.max(#pa, #pb) do
            local x, y = pa[i] or 0, pb[i] or 0
            if x ~= y then return x < y and -1 or 1 end
        end
        return 0
    end

    -- HTTPS GET with Windower's LuaSec. Returns the body, or nil + error.
    local function http_get(url)
        local ok_https, https = pcall(require, 'ssl.https')
        if not ok_https or not https then
            return nil, 'LuaSec (ssl.https) is not available in this Windower install'
        end
        local ltn12 = require('ltn12')
        pcall(function() https.TIMEOUT = TIMEOUT_SECONDS end)
        pcall(function() require('socket.http').TIMEOUT = TIMEOUT_SECONDS end)
        local chunks = {}
        -- os.time() on the end asks GitHub's cache for a fresh copy.
        local full = url .. (url:find('?', 1, true) and '&' or '?') .. 't=' .. os.time()
        local ok, r1, code = pcall(https.request, {
            url = full,
            sink = ltn12.sink.table(chunks),
            protocol = 'any',
            options = 'all',
            verify = 'none',
            headers = {['Cache-Control'] = 'no-cache', ['User-Agent'] = 'MuleLogger-Windower'},
        })
        if not ok then return nil, tostring(r1) end
        if r1 == nil then return nil, tostring(code) end
        if code ~= 200 then return nil, 'HTTP ' .. tostring(code) end
        return table.concat(chunks)
    end

    -- manifest.txt -> {version = 'x.y.z', files = {{name, size}, ...}} or nil + error.
    local function parse_manifest(text)
        local m = {files = {}}
        for line in (text .. '\n'):gmatch('([^\r\n]*)\r?\n') do
            local v = line:match('^%s*version%s*=%s*([%d%.]+)%s*$')
            if v then m.version = v end
            local name, size = line:match('^%s*file%s*=%s*(.-)%s+(%d+)%s*$')
            if name then table.insert(m.files, {name = name, size = tonumber(size)}) end
        end
        if not m.version then return nil, 'manifest.txt has no version line' end
        if #m.files == 0 then return nil, 'manifest.txt lists no files' end
        return m
    end

    local function stamp() return os.date('%Y-%m-%d %H%M') end

    local function backup_name(name, old_ver)
        local stem, ext = name:gsub('/', ' '):match('^(.*)(%.[^%.]+)$')
        if not stem then stem, ext = name, '' end
        return 'backup/' .. stem .. ' v' .. old_ver .. ' pre-update ' .. stamp() .. ext
    end

    local function ensure_dir(rel)
        local full = windower.addon_path .. rel
        local exists = false
        pcall(function() exists = windower.dir_exists(full) end)
        if not exists then pcall(windower.create_dir, full) end
    end

    -- Released versions on GitHub (branches / tags vX.Y.Z), newest first,
    -- only those at or above MIN_VERSION. nil + error if GitHub can't be
    -- read at all.
    local function fetch_versions()
        local list, seen, read_any, last_err = {}, {}, false, nil
        for _, url in ipairs(VERSION_LIST_URLS) do
            local body, err = http_get(url)
            if body then
                read_any = true
                for name in body:gmatch('"name"%s*:%s*"v(%d+%.%d+%.%d+)"') do
                    if not seen[name] and ver_cmp(name, MIN_VERSION) >= 0 then
                        seen[name] = true
                        table.insert(list, name)
                    end
                end
            else
                last_err = err
            end
        end
        if not read_any then return nil, last_err end
        table.sort(list, function(a, b) return ver_cmp(a, b) > 0 end)
        return list
    end

    -- 'previous' or '2.32' / '2.32.0' -> the version to install, or nil + why.
    local function pick_version(want)
        local list, err = fetch_versions()
        if not list then return nil, 'could not read the version list from GitHub (' .. tostring(err) .. ')' end
        if #list == 0 then return nil, 'GitHub has no release versions yet' end
        local current = _addon.version
        if want == 'previous' then
            for _, v in ipairs(list) do
                if ver_cmp(v, current) < 0 then return v end
            end
            return nil, 'no release older than v' .. current .. ' to go back to (oldest you can pick: v' .. list[#list] .. ')'
        end
        local parts = select(2, want:gsub('%.', '')) + 1
        for _, v in ipairs(list) do
            if v == want or (parts < 3 and (v .. '.'):sub(1, #want + 1) == want .. '.') then return v end
        end
        if ver_cmp(want, MIN_VERSION) < 0 then
            return nil, 'v' .. want .. ' is older than v' .. MIN_VERSION .. ', the first version with //ml update - it can\'t be installed this way'
        end
        return nil, 'no release v' .. want .. ' on GitHub. Versions: ' .. table.concat(list, ', ')
    end

    -- ref = a branch name or a tag ('v2.32.0'); pinned = a version the
    -- player picked (installed even if older, no "newer?" check).
    local function do_update(mode, ref, pinned)
        local current = _addon.version
        local base = REPO_RAW .. ref .. '/'
        ml.log('Update: checking GitHub (thrydwolfvalefor/mulelogger' .. (pinned and (', ' .. ref) or '') .. ')...')
        local text, err = http_get(base .. 'manifest.txt')
        if not text then
            ml.error_log('Update: could not read manifest.txt from GitHub (' .. tostring(err) .. ').')
            return
        end
        local man, perr = parse_manifest(text)
        if not man then
            ml.error_log('Update: ' .. perr .. '.')
            return
        end
        local cmp = ver_cmp(man.version, current)
        if pinned then
            if cmp == 0 and mode ~= 'force' then
                ml.log('Update: you already have v' .. current .. '. //ml update force ' .. man.version .. ' reinstalls it.')
                return
            end
            ml.log('Update: installing v' .. man.version .. ' (you have v' .. current .. ').')
        elseif mode == 'check' then
            if cmp > 0 then
                ml.log('Update: v' .. man.version .. ' is on GitHub (you have v' .. current .. '). //ml update installs it.')
            elseif cmp == 0 then
                ml.log('Update: you have the newest version (v' .. current .. ').')
            else
                ml.log('Update: GitHub has v' .. man.version .. ', older than yours (v' .. current .. ').')
            end
            return
        end
        if not pinned and cmp <= 0 and mode ~= 'force' then
            ml.log('Update: already up to date (v' .. current .. (cmp < 0 and (', GitHub has v' .. man.version) or '') .. '). //ml update force installs GitHub\'s copy anyway.')
            return
        end
        -- main/ can be a few minutes old on GitHub's side; the release's own
        -- branch never changes, so the files come from there when it exists.
        if not pinned then
            local vbase = REPO_RAW .. 'v' .. man.version .. '/'
            local vman = http_get(vbase .. 'manifest.txt')
            vman = vman and parse_manifest(vman)
            if vman and vman.version == man.version then base, man = vbase, vman end
        end

        -- Download and check everything before writing anything.
        local downloads, skipped = {}, {}
        for _, f in ipairs(man.files) do
            if is_user_file(f.name) then
                table.insert(skipped, f.name)
            elseif not is_safe_name(f.name) then
                ml.error_log('Update: manifest.txt names an unexpected file "' .. f.name .. '" - update cancelled, nothing changed.')
                return
            else
                local body, derr = http_get(base .. f.name)
                if not body then
                    ml.error_log('Update: could not download ' .. f.name .. ' (' .. tostring(derr) .. ') - nothing changed.')
                    return
                end
                if #body ~= f.size then
                    ml.error_log('Update: ' .. f.name .. ' is ' .. #body .. ' bytes, manifest says ' .. f.size ..
                        ' - GitHub may still be serving an older copy. Nothing changed; try again in a few minutes.')
                    return
                end
                if f.name:lower():match('%.lua$') then
                    local chunk, cerr = loadstring(body, f.name)
                    if not chunk then
                        ml.error_log('Update: ' .. f.name .. ' does not compile (' .. tostring(cerr) .. ') - nothing changed.')
                        return
                    end
                end
                if f.name == 'MuleLogger.lua' and not body:find("_addon.version = '" .. man.version .. "'", 1, true) then
                    ml.error_log('Update: GitHub\'s MuleLogger.lua is not v' .. man.version ..
                        ' yet (cached copy). Nothing changed; try again in a few minutes.')
                    return
                end
                table.insert(downloads, {name = f.name, body = body})
            end
        end
        local has_main = false
        for _, d in ipairs(downloads) do if d.name == 'MuleLogger.lua' then has_main = true end end
        if not has_main then
            ml.error_log('Update: manifest.txt has no MuleLogger.lua - nothing changed.')
            return
        end

        -- Back up, then write. A failed write puts back what was written.
        ensure_dir('backup')
        ensure_dir('data')
        ensure_dir('tools')
        local written, changed = {}, 0
        for _, d in ipairs(downloads) do
            local old = read_file(path(d.name))
            if old ~= d.body then
                if old then
                    local bn = backup_name(d.name, current)
                    local ok, berr = write_file(path(bn), old)
                    if not ok then
                        ml.error_log('Update: could not back up ' .. d.name .. ' to ' .. bn .. ' (' .. tostring(berr) .. ').')
                        for _, w in ipairs(written) do
                            if w.old then write_file(path(w.name), w.old) else os.remove(path(w.name)) end
                        end
                        ml.error_log('Update: cancelled - ' .. #written .. ' file(s) already written were put back.')
                        return
                    end
                end
                local ok, werr = write_file(path(d.name), d.body)
                if not ok then
                    ml.error_log('Update: could not write ' .. d.name .. ' (' .. tostring(werr) .. ').')
                    for _, w in ipairs(written) do
                        if w.old then write_file(path(w.name), w.old) else os.remove(path(w.name)) end
                    end
                    ml.error_log('Update: cancelled - ' .. #written .. ' file(s) already written were put back.')
                    return
                end
                table.insert(written, {name = d.name, old = old})
                changed = changed + 1
            end
        end

        if #skipped > 0 then
            ml.log('Update: left your own file(s) alone: ' .. table.concat(skipped, ', ') .. '.')
        end
        ml.log('Update: downloaded v' .. man.version .. ' (' .. changed .. ' file(s) changed, old copies in backup/) - reloading...')
        write_file(path(NOTIFY_FILE), current)
        coroutine.schedule(function() windower.send_command('lua r mulelogger') end, 0.5)
    end

    -- //ml update [check|force|previous|<version>|list]
    function M.command(args)
        local sub, want = '', nil
        for i = 2, #args do
            local a = tostring(args[i]):lower()
            if a == 'help' then
                ml.log('//ml update - install the newest MuleLogger from GitHub and reload. check = only compare versions; force = install it even if not newer; previous = back to the release before yours; 2.65 = that version (newest 2.65.x); list = versions you can pick. Settings changed by hand in MuleLogger.lua are replaced (old copy in backup/); data/ and ML_Status.lua are never touched.')
                return
            elseif a == 'list' or a == 'versions' then
                local list, err = fetch_versions()
                if not list then
                    ml.error_log('Update: could not read the version list from GitHub (' .. tostring(err) .. ').')
                elseif #list == 0 then
                    ml.log('Update: no release versions on GitHub yet.')
                else
                    ml.log('Update: versions you can pick (newest first): ' .. table.concat(list, ', ') .. '. You have v' .. _addon.version .. '.')
                end
                return
            elseif a == 'check' or a == 'force' then
                sub = a
            elseif a == 'previous' or a == 'prev' or a == 'back' then
                want = 'previous'
            elseif a:match('^v?%d+%.%d+$') or a:match('^v?%d+%.%d+%.%d+$') then
                want = a:gsub('^v', '')
            else
                ml.error_log('Update: unknown option "' .. a .. '" - use //ml update [check|force|previous|<version>|list].')
                return
            end
        end
        if sub ~= 'check' and ml.state.running then
            ml.log('Update: a mule run is going - //ml stop or //ml finish first, then //ml update.')
            return
        end
        local ok, err
        if want and sub ~= 'check' then
            local v, why = pick_version(want)
            if not v then
                ml.error_log('Update: ' .. why .. '.')
                return
            end
            ok, err = pcall(do_update, sub, 'v' .. v, true)
        else
            ok, err = pcall(do_update, sub, 'main')
        end
        if not ok then
            ml.error_log('Update: failed (' .. tostring(err) .. ') - nothing was reloaded.')
        end
    end

    -- After an update's reload: one line saying what changed.
    do
        local old = read_file(path(NOTIFY_FILE))
        if old then
            os.remove(path(NOTIFY_FILE))
            old = old:match('^%s*(.-)%s*$')
            coroutine.schedule(function()
                ml.log('Updated and reloaded - MuleLogger v' .. _addon.version .. (old ~= '' and (' (was v' .. old .. ')') or '') .. '.')
            end, 1)
        end
    end

    return M
end
