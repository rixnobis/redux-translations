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

local state = { rooms = {}, viewers = {} }

local function scan()
    state.rooms, state.viewers, state.room, state.info = {}, {}, nil, nil
    state.disc, state.err = XDisc.open(PCSX.getCurrentIso())
    if not state.disc then return end
    local function add(key, name, script)
        state.rooms[#state.rooms + 1] = { key = key, name = name, view = X.toView(script), strings = #script }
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
    state.room = state.rooms[1]
end

-- One file per text, as the viewer shows it.
local function export(dir)
    for _, room in ipairs(state.rooms) do
        local path = dir .. '/' .. room.key .. '.txt'
        local f = io.open(path, 'wb')
        if not f then return nil, 'cannot write ' .. path end
        local ok = f:write(tbl:decode(room.view))
        if not f:close() or not ok then return nil, 'cannot write ' .. path end
    end
    return #state.rooms
end

local function viewer(room)
    if not state.viewers[room.key] then
        state.viewers[room.key] = PCSX.FileViewers.textViewer(function()
            local f = Support.File.buffer()
            f:write(room.view)
            return f
        end, {
            table = tbl,
            -- An edit stays in memory, for "Export text".
            onSave = function(view)
                local script, err = X.fromView(view)
                if not script then
                    state.info = err
                elseif #script ~= room.strings then
                    state.info = string.format('not kept: %d strings, this text has %d', #script, room.strings)
                else
                    room.view, state.info = view, 'kept'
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
        imgui.TextUnformatted(string.format('CD %d, %d texts', state.disc.cd, #state.rooms))
        local function label(room) return string.format('%s (%d strings)', room.name, room.strings) end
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
