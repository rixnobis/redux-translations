-- Translate once, fill the other lines with the same original
-- (tmodel M.save propagation, M.occurrences). Runs headless:
--   TRANSLATIONS_COMMON=common pcsx-redux -cli -testmode -no-ui -dofile common/tmodel-propagate-test.lua
-- Exits 0 when every check passes.

local common = assert(os.getenv('TRANSLATIONS_COMMON'), 'TRANSLATIONS_COMMON must name the common/ directory')
package.path = common .. '/?.lua;' .. package.path
local tdb = require 'tdb'
local tmodel = require 'tmodel'

local pass, fail = 0, 0
local function eq(name, got, want)
    if got == want then
        pass = pass + 1
        print('PASS ' .. name)
    else
        fail = fail + 1
        print(string.format('FAIL %s: got %s want %s', name, tostring(got), tostring(want)))
    end
end

-- Three scripts; string 1 of each says "Battle", string 2 differs.
local scripts = { { key = 'a' }, { key = 'b' }, { key = 'c' } }
local sources = { a = { 'Battle', 'Hello' }, b = { 'Battle', 'Bye' }, c = { 'Battle', 'Hello' } }
local function chars(text)
    local t = {}
    for c in text:gmatch('.') do t[#t + 1] = { ch = c } end
    return t
end
local game = {
    open = function(target)
        -- Stands in for a fit check: c's box refuses anything reviewed.
        return tdb.open(target, { beforeSave = { function(row)
            if row.key == 'c' and row.status == tdb.status.reviewed then return 'does not fit' end
        end } })
    end,
    key = function(s) return s.key end,
    first = function() return 1 end,
    source = function(s, i) return chars(sources[s.key][i]) end,
    hash = function(s, i) return s.key .. i end,
    editable = function(toks)
        local t = {}
        for _, k in ipairs(toks) do t[#t + 1] = k.ch end
        return table.concat(t)
    end,
    parse = function(_, text) return chars(text) end,
    originalBox = function() return {} end,
    saveContext = function() return {} end,
    defaultCharset = function() return {} end,
    glyph = {},
    occurrences = function(s, i)
        local out = {}
        for _, o in ipairs(scripts) do
            for j, text in ipairs(sources[o.key]) do
                if text == sources[s.key][i] then out[#out + 1] = { script = o, i = j } end
            end
        end
        return out
    end,
}
local A, B, C = scripts[1], scripts[2], scripts[3]

local path = os.tmpname()
local M = tmodel.install({}, game)
M.author = 'ana'
M.open(path)
local function text(s, i)
    local row = M.db:get(s.key, i)
    return row and game.editable(row.tokens) or nil
end
local function save(s, i, t, status, propagate)
    local e = M.loadEdit(s, i)
    e.text, e.propagate = t, propagate
    if status then e.status = status end
    local r = M.save(s, i, e, M.parse(s, e), e.base)
    return r, e
end

local occ = M.occurrences(A, 1)
eq('two other lines share "Battle"', occ.total, 2)
eq('both untranslated', #occ.untranslated, 2)

local r, e = save(A, 1, 'Combat')
eq('saved', r, 'saved')
eq('filled two', e.propagated.written, 2)
eq('b got it', text(B, 1), 'Combat')
eq('c got it', text(C, 1), 'Combat')
eq('as draft', M.db:get('b', 1).status, tdb.status.draft)
eq('srcHash is the target line own', M.db:get('c', 1).srcHash, 'c1')
eq('a different original untouched', M.db:get('b', 2), nil)

-- c gets its own translation; a later change on a must not overwrite it.
eq('c diverges', (save(C, 1, 'Bataille', nil, false)), 'saved')
eq('opt-out left b alone', text(B, 1), 'Combat')
occ = M.occurrences(A, 1)
eq('from a: one same', #occ.same, 1)
eq('from a: one differs', #occ.differ, 1)
r, e = save(A, 1, 'Combat !')
eq('b followed a', text(B, 1), 'Combat !')
eq('c kept its own', text(C, 1), 'Bataille')
eq('one written', e.propagated.written, 1)

-- Reviewed on a: b follows as reviewed, c (which refuses reviewed) is
-- not a target since it diverged; reset c to the same text to test the
-- draft fallback.
eq('c back in line', (save(C, 1, 'Combat !', nil, false)), 'saved')
r, e = save(A, 1, 'Combat !!', tdb.status.reviewed)
eq('b reviewed', M.db:get('b', 1).status, tdb.status.reviewed)
eq('c fell back to draft', M.db:get('c', 1).status, tdb.status.draft)
eq('c text followed', text(C, 1), 'Combat !!')
eq('nothing refused', e.propagated.refused, 0)

-- A status-only save does not rewrite lines that already hold the text.
local vB = M.db:get('b', 1).version
r, e = save(A, 1, 'Combat !!', tdb.status.draft)
eq('b not rewritten', M.db:get('b', 1).version, vB)
eq('b keeps its own status', M.db:get('b', 1).status, tdb.status.reviewed)
eq('counted as already there', e.propagated.already, 2)

-- Reviewing a line reviews the drafts that hold the same text, in one save.
eq('b back to draft', (save(B, 1, 'Combat !!', tdb.status.draft, false)), 'saved')
local vC = M.db:get('c', 1).version
r, e = save(A, 1, 'Combat !!', tdb.status.reviewed)
eq('b reviewed with a', M.db:get('b', 1).status, tdb.status.reviewed)
eq('b text unchanged', text(B, 1), 'Combat !!')
eq('c refused reviewed and was not rewritten', M.db:get('c', 1).version, vC)
eq('review: one written', e.propagated.written, 1)
eq('review: one already there', e.propagated.already, 1)
eq('review: none refused', e.propagated.refused, 0)

-- A line that moved on between the occurrence read and the write is skipped.
-- The second read of b:1 in the save is propagate's (the first is M.occurrences').
local realGet, reads = M.db.get, 0
M.db.get = function(self, key, idx)
    local row = realGet(self, key, idx)
    if key == 'b' and idx == 1 then reads = reads + 1 end
    if reads == 2 and key == 'b' and idx == 1 then
        reads = 3
        self:put({ key = 'b', idx = 1, tokens = chars('Autre'), status = 1, author = 'bob' }, row.version)
        row = realGet(self, key, idx)
    end
    return row
end
r, e = save(A, 1, 'Combat final')
M.db.get = realGet
eq('race: b kept bob text', text(B, 1), 'Autre')
eq('race: counted as changed', e.propagated.changed, 1)

-- Saving untranslated fills nothing.
r, e = save(A, 2, 'Salut', tdb.status.untranslated)
eq('untranslated save propagates nothing', e.propagated, nil)
eq('c line 2 still empty', M.db:get('c', 2), nil)

-- Next string by status, wrapping. Script b: 1 draft, 2 untranslated.
eq('next draft from 2 wraps to 1', M.nextWithStatus(B, 2, 2, tdb.status.draft), 1)
eq('next draft from the only draft is itself', M.nextWithStatus(B, 2, 1, tdb.status.draft), 1)
eq('next untranslated from 1', M.nextWithStatus(B, 2, 1, tdb.status.untranslated), 2)
eq('no reviewed string', M.nextWithStatus(B, 2, 1, tdb.status.reviewed), nil)
eq('no row counts as untranslated', M.nextWithStatus(C, 2, 1, tdb.status.untranslated), 2)

M.db:close()
os.remove(path)
print(string.format('summary: %d passed, %d failed', pass, fail))
PCSX.quit(fail == 0 and 0 or 1)
