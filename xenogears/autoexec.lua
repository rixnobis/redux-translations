-- Xenogears text viewer. Mount this archive in PCSX-Redux with a Xenogears
-- (USA) disc loaded, then use the "Xenogears" window.

local X = require 'xenogears'
local XDisc = require 'xenogears-disc'

local function readArchived(name)
    local f = Support.extra.open(name)
    if f:failed() then f:close() return nil end
    local s = tostring(f:read(f:size()))
    f:close()
    return s
end

local tbl = assert(PCSX.TextTable.parse(assert(readArchived('xenogears.tbl'), 'xenogears.tbl missing from the archive')))

-- The arena's strings are ASCII, so they have a table of their own.
local ascii = { '0A=\\n' }
for c = 0x20, 0x7e do ascii[#ascii + 1] = string.format('%02X=%s', c, c == 0x5c and '\\\\' or string.char(c)) end
ascii = assert(PCSX.TextTable.parse(table.concat(ascii, '\n')))

local state = { rooms = {}, viewers = {} }

local function scan()
    state.rooms, state.viewers, state.room, state.info = {}, {}, nil, nil
    state.disc, state.err = XDisc.open(PCSX.getCurrentIso())
    if not state.disc then return end
    local function add(key, name, script)
        local room = { key = key, name = name, view = X.toView(script), info = #script .. ' strings', table = tbl }
        function room.check(view)
            local edited, err = X.fromView(view)
            if not edited then return err end
            if #edited ~= #script then return string.format('%d strings, this text has %d', #edited, #script) end
            local boxes = X.fitBoxes(edited, X.fromView(room.view))
            return nil, X.toView(edited), boxes
        end
        state.rooms[#state.rooms + 1] = room
    end
    for i = 0, XDisc.ROOM_COUNT - 1 do
        if state.disc.rooms[i].present then
            local script, err = X.parseScript(state.disc:readText(i))
            if script then
                add(string.format('%03d', i), 'Room ' .. i, script)
            elseif err then
                state.err = string.format('room %d: %s', i, err)
            end
        end
    end
    for _, t in ipairs(state.disc:otherTexts()) do add(t.where, t.name .. ' ' .. t.where, t.script) end
    local code, strings = state.disc:arena()
    state.rooms[#state.rooms + 1] = {
        key = string.format('%d-%d', XDisc.ARENA.directory, XDisc.ARENA.file), name = XDisc.ARENA.name,
        view = X.plainToView(strings), info = #strings .. ' strings', table = ascii,
        check = function(view) return select(2, X.plainFromView(code, strings, view)) end,
    }
    for _, p in ipairs(state.disc:pictures()) do
        state.rooms[#state.rooms + 1] = { key = p.where, name = p.name .. ' ' .. p.where, view = p.bytes, info = 'picture' }
    end
    state.room = state.rooms[1]
end

-- One file per text, as the viewer shows it, and a TIM per picture.
local function export(dir)
    for _, room in ipairs(state.rooms) do
        local path = dir .. '/' .. room.key .. (room.table and '.txt' or '.tim')
        local f = io.open(path, 'wb')
        if not f then return nil, 'cannot write ' .. path end
        local ok = f:write(room.table and room.table:decode(room.view) or room.view)
        if not f:close() or not ok then return nil, 'cannot write ' .. path end
    end
    return #state.rooms
end

local function viewer(room)
    if not state.viewers[room.key] then
        local function open()
            local f = Support.File.buffer()
            f:write(room.view)
            return f
        end
        if not room.table then
            state.viewers[room.key] = PCSX.FileViewers.timViewer(open, assert(PCSX.FileViewers.parseTim(open())))
            return state.viewers[room.key]
        end
        state.viewers[room.key] = PCSX.FileViewers.textViewer(open, {
            table = room.table,
            -- An edit stays in memory, for "Export text".
            onSave = function(view)
                local err, fitted, boxes = room.check(view)
                if err then
                    state.info = 'not kept: ' .. err
                    return
                end
                room.view, state.info = fitted or view, 'kept'
                if boxes and boxes > 0 then
                    -- The text on screen still has the old boxes: open it again.
                    state.viewers[room.key] = nil
                    state.info = string.format('kept, boxes resized to fit: %d', boxes)
                end
            end,
        })
    end
    return state.viewers[room.key]
end

-- Reachable from the Lua console and from scripts.
Xenogears = { X = X, Disc = XDisc, table = tbl, state = state, scan = scan, export = export }

local exportDir = ''
local previous = DrawImguiFrame
function DrawImguiFrame()
    if previous then previous() end
    imgui.safe.Begin('Xenogears', true, function()
        if imgui.Button('Scan disc') then scan() end
        if state.err then
            imgui.SameLine()
            imgui.TextUnformatted(state.err)
        end
        if not state.room then return end
        imgui.SameLine()
        imgui.TextUnformatted(string.format('CD %d, %d texts and pictures', state.disc.cd, #state.rooms))
        local function label(room) return string.format('%s (%s)', room.name, room.info) end
        if imgui.BeginCombo('text', label(state.room)) then
            for _, room in ipairs(state.rooms) do
                if imgui.Selectable(label(room), room == state.room) then state.room = room end
            end
            imgui.EndCombo()
        end
        local c, n = imgui.extra.InputText('export to', exportDir)
        if c then exportDir = n end
        imgui.SameLine()
        if imgui.Button('Export text') and exportDir ~= '' then
            local count, err = export(exportDir)
            state.info = count and string.format('wrote %d files', count) or err
        end
        if state.info then imgui.TextUnformatted(state.info) end
        viewer(state.room).draw()
    end)
end
