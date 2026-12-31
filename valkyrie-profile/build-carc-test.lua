-- Builds a disc with text of the scripts outside the .arm, .sarc and .agx archives
-- translated, through VP.build.write: the .carc ones (index 4797, the world
-- map; 4807, the Sacred Phase) and the .script one (2294).
--   identity: an empty database rebuilds nothing, and a .carc given its own text
--       back has the original script in it (packed again, so not the same bytes);
--   fr: exactly these three are rebuilt, each new line reads back from the built
--       disc and every other line and archive entry is unchanged.
--
--   VP_OUT=<dir> pcsx-redux -cli -testmode -no-ui -iso <USA disc 1.cue> -dofile valkyrie-profile/build-carc-test.lua
--
-- Red arms, which must FAIL: VP_BUILD_RED=1 encodes the .carc text with the
-- rooms' control codes, VP_BUILD_RED=2 leaves the .carc offsets as they were.

local here = debug.getinfo(1, 'S').source:match('^@(.*/)') or './'
Support.extra.dofile(here .. 'browser.lua')
local placed = Support.extra.dofile(here .. 'placed-test.lua')

local outDir = assert(os.getenv('VP_OUT'), 'set VP_OUT to an output directory')
local red = os.getenv('VP_BUILD_RED')
local results = { pass = 0, fail = 0 }
local function check(cond, what)
    print((cond and 'ok   ' or 'FAIL ') .. what)
    results[cond and 'pass' or 'fail'] = results[cond and 'pass' or 'fail'] + 1
end

local iso = PCSX.getCurrentIso()
assert(VP.vfs.identify(iso), 'load USA disc 1 with -iso')

-- Line -> translation, in the edit form. The codes are those of the original.
local FR = {
    [4797] = {
        [89] = 'Forêt des âmes',
        [114] = 'Freya\n「Entends-tu quelque chose ?{pause}',
        [116] = 'Freya\n「Tu as un pouvoir\nque nul autre ne possède.{pause}{new}\nFerme les yeux et ouvre ton cœur.{pause}\nConcentre-toi et écoute.{pause}\nTu comprendras.{pause}',
        [125] = '{c3 20}{c3 4}Des âmes humaines ?{c3 20}　{c3 4}Les prendre en moi ?{c3 60}',
    },
    [4807] = { [799] = "{c5 1}Llewelyn\n「C'est donc la fin, à présent···{pause}{c6}{c14 1}{c15 1}{c3 60}" },
    [2294] = { [5] = 'Montrer la VRAM, déjà' },
}

local function entriesOf(disc)
    VP.globals.index.entries = {}
    VP.globals.isos = { US = { CD1 = { iso = disc } }, JP = {} }
    readIndex()
    return VP.globals.index.entries
end
local function fileOf(disc, e) return tostring(disc:open(e.lba, e.size * 2048, 'M2_FORM1'):read(e.size * 2048)) end
local original = {}
for i, e in pairs(entriesOf(iso)) do original[i] = { lba = e.lba, size = e.size } end

-- The script of file index as the browser reads it on a disc: extra, lookup.
local function scriptOf(disc, index)
    local found
    local function walk(node)
        local children = VP.vfs.expand(node)
        for _, v in ipairs(node.viewers) do
            if v.name == 'Script' and VP.vfs.ptrs(v) then found = v.extra end
            if v.name == 'Translate' and found then found.hasTranslate = true end
        end
        for _, c in ipairs(children) do walk(c) end
    end
    local function dir(node)
        for _, c in ipairs(VP.vfs.expand(node)) do
            if c.isDir then dir(c) elseif c.index == index then walk(c) end
        end
    end
    dir(VP.vfs.expand(VP.vfs.root(disc))[2])
    return found, found and resolveFont(found.font)
end

local dbPath = os.tmpname()
os.remove(dbPath)
local db = VP.tdb.open(dbPath)
local before = {}
for index, lines in pairs(FR) do
    local extra, lookup = scriptOf(iso, index)
    check(extra and extra.hasTranslate, index .. ' has a script with a Translate tab')
    before[index] = { extra = extra, lookup = lookup }
end

-- Identity.
local n, summary = VP.build.write(iso, db, outDir .. '/identity-carc.bin', nil, { menu = false })
check(n and tostring(n):find(' 0 room%(s%) rebuilt') ~= nil, 'an empty database rebuilds nothing (' .. tostring(n or summary) .. ')')
for _, index in ipairs({ 4797, 4807 }) do
    local file, extra = fileOf(iso, original[index]), before[index].extra
    local self = VP.tdb.open(os.tmpname())
    for i = 1, #extra.tokens do
        assert(self:put({ key = extra.key, idx = i, tokens = extra.tokens[i], status = VP.tdb.status.draft, author = 'test' }, 0))
    end
    local real = VP.slz.encode
    local plains = {}
    VP.slz.encode = function(scheme, data)
        plains[#plains + 1] = data
        return real(scheme, data)
    end
    local ok, bytes = pcall(VP.build.carc, file, self)
    VP.slz.encode = real
    self:close()
    check(ok and #plains == 1 and VP.text.fnv1a64(plains[1]) == extra.key,
        index .. ' given its own text back holds the original script (' .. (ok and #bytes or tostring(bytes)) .. ' bytes)')
end
local okH, errH = pcall(VP.build.carc, '\1\0', db)
check(not okH and tostring(errH):find('shorter than its header', 1, true) ~= nil, 'a cut header is refused')
local tail = fileOf(iso, original[4797])
local okL, errL = pcall(function()
    local self = VP.tdb.open(os.tmpname())
    local extra = before[4797].extra
    assert(self:put({ key = extra.key, idx = 1, tokens = extra.tokens[1], status = VP.tdb.status.draft, author = 'test' }, 0))
    local offset = 0x5c4a0 + 12 -- the last entry's offset to a next chunk
    return VP.build.carc(tail:sub(1, offset) .. '\16' .. tail:sub(offset + 2), self)
end)
check(not okL and tostring(errL):find('not one SLZ chunk', 1, true) ~= nil, 'a last entry of more than one chunk is refused (' .. tostring(errL):match('[^:]*$') .. ')')
local okT, errT = pcall(VP.build.carc, '\100\0\0\0' .. string.rep('\0', 16), db)
check(not okT and tostring(errT):find('entry table', 1, true) ~= nil, 'an entry table past the file is refused')

-- French.
for index, lines in pairs(FR) do
    local extra = before[index].extra
    for i, text in pairs(lines) do
        local tokens = assert(VP.text.fromEditable(text, extra.style))
        assert(db:put({ key = extra.key, idx = i, tokens = tokens, status = VP.tdb.status.draft, author = 'test',
                        srcHash = VP.text.fnv1a64(extra.raw[i]) }, 0))
    end
end
if red == '1' then
    local rebuild = VP.preview.rebuildSimple
    VP.preview.rebuildSimple = function(script, rows) return rebuild(script, rows, 'primary') end
elseif red == '2' then
    local carc = VP.build.carc
    VP.build.carc = function(file, d)
        local bytes, problems = carc(file, d)
        return bytes and file:sub(1, 4 + 4 * file:byte(1)) .. bytes:sub(5 + 4 * file:byte(1)), problems
    end
end
local lines = {}
local msg, err = VP.build.write(iso, db, outDir .. '/fr-carc.bin', function(l) lines[#lines + 1] = l print('  ' .. l) end, { menu = false })
check(msg ~= nil, 'the French build succeeded (' .. tostring(msg or err) .. ')')
db:close()
os.remove(dbPath)
check(#lines == 3, 'three files were rebuilt (' .. #lines .. ')')

local fr = PCSX.openIso(outDir .. '/fr-carc.cue')
check(fr and not fr:failed(), 'the built disc opens')
if msg and fr then
    local entries, files = entriesOf(fr), {}
    for index in pairs(FR) do
        check(placed(entries[index]), index .. ' shares its sectors with no other file')
        files[index] = fileOf(fr, entries[index])
    end
    local same, total = 0, 0
    for i, o in pairs(original) do
        if not FR[i] then
            total = total + 1
            local a = entries[i]
            if a and a.lba == o.lba and a.size == o.size then same = same + 1 end
        end
    end
    check(total > 4000 and same == total, string.format('every other index entry is unchanged (%d of %d)', same, total))
    for index, want in pairs(FR) do
        local okS, extra, lookup = pcall(scriptOf, fr, index)
        local was = before[index]
        check(okS and extra ~= nil and #extra.tokens == #was.extra.tokens, index .. ' reads as a script of as many lines')
        if okS and extra then
            local kept, changed = 0, 0
            for i = 1, #was.extra.tokens do
                if want[i] then
                    changed = changed + 1
                    local got = extra.tokens[i] and VP.text.toEditable(extra.tokens[i], lookup, extra.style)
                    check(got == want[i], index .. ' #' .. i .. ' reads back (' .. tostring(got):gsub('\n', ' / ') .. ')')
                elseif extra.raw[i] == was.extra.raw[i] then
                    kept = kept + 1
                end
            end
            check(kept == #was.extra.tokens - changed, index .. ': its other lines are byte for byte the original')
        end
    end
    -- The archive's other entries, compared as their SLZ chunks.
    for _, index in ipairs({ 4797, 4807 }) do
        local function chunksOf(file)
            local function u32(o) local a, b, c, d = file:byte(o + 1, o + 4) return a + 256 * b + 65536 * c + 16777216 * d end
            local out = {}
            for i = 1, u32(0) do
                local packed = u32(4 * i)
                local offset = packed & 0xffffff
                out[i] = { tag = packed >> 24, data = file:sub(offset + 1, offset + 16 + (offset % 4 == 0 and u32(offset + 4) or 0)) }
            end
            return out
        end
        local a, b = chunksOf(fileOf(iso, original[index])), chunksOf(files[index])
        local equal, others = 0, 0
        for i, e in ipairs(a) do
            if e.tag ~= 1 and e.tag ~= 2 then
                others = others + 1
                if b[i] and b[i].tag == e.tag and b[i].data == e.data then equal = equal + 1 end
            end
        end
        check(#a == #b and others > 0 and equal == others, string.format('%d: its %d other entries are unchanged (%d)', index, others, equal))
    end
end

print(string.format('%d passed, %d failed', results.pass, results.fail))
print(results.fail == 0 and 'PASS' or 'FAIL')
PCSX.quit(results.fail == 0 and 0 or 1)
