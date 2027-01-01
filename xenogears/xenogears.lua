-- The room and script formats of Xenogears, on plain strings: nothing here
-- reads a disc or calls Redux.
--
--   local script = X.parseScript(bytes)       -- nil for a room without text
--   local view = X.toView(script)             -- what the editor decodes
--   local again = X.buildScript(X.fromView(view))
--
-- A room file starts with a 0x154-byte header. Nine parts follow, each packed
-- on its own. The header has their unpacked sizes at 0x10c and their offsets
-- at 0x130, one 32-bit word per part; part 7 is the text.
--
-- The unpacked text is
--   uint32_t last;                 number of strings minus one
--   uint16_t offsets[last + 1];    from the start of this block
--   struct { uint8_t width, lines; } boxes[last + 1];
--   uint8_t text[];
-- and a room without text has 0xffff in `last`. A box is as wide as its longest
-- line, counted in units of four pixels.

local reader = require 'reader'

local X = {}

X.PARTS, X.TEXT_PART = 9, 7
X.SIZES, X.OFFSETS, X.HEADER = 0x10c, 0x130, 0x154
X.NO_TEXT = 0xffff
X.MARK = '\4'

-- Offset and unpacked size of part `i` (0..8), from a room's header.
function X.part(header, i)
    return reader.u32(header, X.OFFSETS + i * 4), reader.u32(header, X.SIZES + i * 4)
end

-- Bytes the code at position `i` (1-based) of `s` takes. An item name (0F 04)
-- has no parameter, and 0F 03 has two.
function X.codeLength(s, i)
    local c = s:byte(i)
    if c >= 0xfe then return 2 end
    if c ~= 0x0f then return 1 end
    local kind = s:byte(i + 1)
    if kind == 0x04 or kind == 0x0b then return 2 end
    return kind == 0x03 and 4 or 3
end

-- The width and the lines of the box the game's own text has for a string: its
-- longest line in units of four pixels, at least 3, and the most lines between
-- two <NEW>. A code that prints a name or a number counts as the longest one.
function X.boxSize(s)
    local width, lines, longest, most = 0, 1, 3, 1
    local i = 1
    while i <= #s do
        local c, n = s:byte(i), X.codeLength(s, i)
        if c == 0 then break end
        if c == 0x01 or c == 0x02 then
            width, lines = 0, c == 0x01 and lines + 1 or 1
        elseif c == 0x0f then
            local kind, which = s:byte(i + 1), s:byte(i + 2)
            if kind == 0x04 or kind == 0x05 and which and which < 11 then
                width = width + 18
            elseif kind == 0x05 or kind == 0x0a then
                width = width + 24
            elseif kind == 0x0c then
                width = width + 14
            elseif kind == 0x0f then
                -- The game's text has no button names; five wide letters is the longest.
                width = width + 15
            end
        elseif c >= 0x10 then
            width = width + (c < 0x61 and 2 or 3)
        end
        longest, most = math.max(longest, width), math.max(most, lines)
        i = i + n
    end
    return math.min(longest, 255), math.min(most, 255)
end

-- Gives each string of `edited` that differs from `script` a box that fits,
-- unless its box was edited too or was another size than boxSize's already.
-- Returns the number of boxes it changed.
function X.fitBoxes(edited, script)
    local count = 0
    for i, line in ipairs(edited) do
        local was = script[i]
        local width, lines = X.boxSize(was.bytes)
        if line.bytes ~= was.bytes and line.width == was.width and line.lines == was.lines
            and width == was.width and lines == was.lines then
            line.width, line.lines = X.boxSize(line.bytes)
            if line.width ~= width or line.lines ~= lines then count = count + 1 end
        end
    end
    return count
end

-- The strings of an unpacked text block, in order: { width, lines, bytes }.
-- A string's bytes run up to where the next string starts, so the few left
-- behind a terminator, and the few strings without one, stay as they are. Two
-- strings at the same offset make the first one empty.
function X.parseScript(s)
    local last = reader.u32(s, 0)
    if last == X.NO_TEXT then return nil end
    local count = last + 1
    local script = {}
    local boxes = 4 + count * 2
    for i = 1, count do
        local from = reader.u16(s, 4 + (i - 1) * 2)
        local to = i < count and reader.u16(s, 4 + i * 2) or #s
        if from < boxes + count * 2 or to < from or to > #s then
            return nil, string.format('string %d runs from %d to %d', i - 1, from, to)
        end
        script[i] = {
            width = s:byte(boxes + i * 2 - 1),
            lines = s:byte(boxes + i * 2),
            bytes = s:sub(from + 1, to),
        }
    end
    return script
end

-- Whether `s` can be an unpacked text block: its offsets are in order, start
-- right behind the boxes and stay inside.
function X.isScript(s)
    if #s < 9 then return false end
    local count = reader.u32(s, 0) + 1
    if count > 0x1000 or 4 + count * 4 >= #s or reader.u16(s, 4) ~= 4 + count * 4 then return false end
    return X.parseScript(s) ~= nil and reader.u16(s, 2 + count * 2) < #s
end

-- Offset and size of each entry of an archive, a count and one 32-bit offset per
-- entry in front of the data. Returns nil when `s` can't be one.
function X.entries(s)
    if #s < 8 then return nil end
    local count = reader.u32(s, 0)
    if count == 0 or 4 + count * 4 > #s then return nil end
    local entries, from = {}, 4 + count * 4
    for i = 1, count do
        local at = reader.u32(s, i * 4)
        if at < from or at > #s then return nil end
        if i > 1 then entries[i - 1].size = at - entries[i - 1].offset end
        entries[i] = { offset = at, size = #s - at }
        from = at
    end
    return entries
end

-- The unpacked text block for a list of strings, the reverse of parseScript.
function X.buildScript(script)
    local offsets, boxes, text = {}, {}, {}
    local at = 4 + #script * 4
    for i, line in ipairs(script) do
        if at > 0xffff then return nil, string.format('string %d starts past 64 KB', i - 1) end
        offsets[i] = reader.w16(at)
        boxes[i] = string.char(line.width, line.lines)
        text[i] = line.bytes
        at = at + #line.bytes
    end
    return reader.w32(#script - 1) .. table.concat(offsets) .. table.concat(boxes) .. table.concat(text)
end

-- In the enemies' text the box of a string is the one in front of its own. This
-- puts every box with its string; the last box has no string and goes to the
-- first, which has no box. `shiftBoxes(script, -1)` puts them back.
function X.shiftBoxes(script, by)
    local out = {}
    for i, line in ipairs(script) do
        local box = script[(i - 1 - (by or 1)) % #script + 1]
        out[i] = { width = box.width, lines = box.lines, bytes = line.bytes }
    end
    return out
end

-- The strings one after another, each behind a mark, its lines and its width.
-- Code 04 is not one of the game's, so the text table can name the mark.
function X.toView(script)
    local out = {}
    for i, line in ipairs(script) do
        out[i] = X.MARK .. string.char(line.lines, line.width) .. line.bytes
    end
    return table.concat(out)
end

function X.fromView(view)
    local script = {}
    local i, from = 1, 1
    local function finish()
        if #script > 0 then script[#script].bytes = view:sub(from, i - 1) end
    end
    while i <= #view do
        if view:sub(i, i) == X.MARK then
            if i + 2 > #view then return nil, 'a box without its size at the end' end
            finish()
            script[#script + 1] = { lines = view:byte(i + 1), width = view:byte(i + 2) }
            i = i + 3
            from = i
        elseif #script == 0 then
            return nil, 'text in front of the first box'
        else
            i = math.min(i + X.codeLength(view, i), #view + 1)
        end
    end
    finish()
    return script
end

-- The arena's text is plain ASCII between its code: each string starts on a
-- multiple of four and ends in a zero. Returns { at, room, text } for
-- the strings in `s` from `from` up to `stop`, where `room` is the most letters
-- that fit. File names such as "ply_01" and bare formats are not in the list.
function X.plainStrings(s, from, stop)
    local out = {}
    local at = from
    while at < stop do
        local text = s:match('^([ -~]+)%z', at + 1)
        local size = 4
        if text then
            size = math.ceil((#text + 1) / 4) * 4
            if text:find('%u%u') then
                out[#out + 1] = { at = at, room = size - 1, text = text }
            end
        end
        at = at + size
    end
    return out
end

-- One string per line, behind its offset and its room.
function X.plainToView(strings)
    local out = {}
    for i, t in ipairs(strings) do out[i] = string.format('%04x %2d %s\n', t.at, t.room, t.text) end
    return table.concat(out)
end

-- `s` with the strings of an edited view, or nil and a message.
function X.plainFromView(s, strings, view)
    local i = 0
    if view:sub(-1) ~= '\n' then view = view .. '\n' end
    for line in view:gmatch('([^\n]*)\n') do
        i = i + 1
        local t = strings[i]
        local text = t and line:match('^' .. string.format('%04x %2d ', t.at, t.room) .. '(.*)$')
        if not text then return nil, string.format('line %d has another offset or room', i) end
        if #text > t.room then return nil, string.format('%04x: %d letters, %d fit', t.at, #text, t.room) end
        -- What the compiler left behind the old string's zero stays.
        text = text .. string.rep('\0', math.max(#t.text - #text, 0) + 1)
        s = s:sub(1, t.at) .. text .. s:sub(t.at + #text + 1)
    end
    if i ~= #strings then return nil, string.format('%d lines, this text has %d', i, #strings) end
    return s
end

return X
