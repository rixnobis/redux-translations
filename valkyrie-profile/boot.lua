-- What everything here needs before the first module loads: the names LuaJIT and
-- PUC-Lua don't share, and the lookup of modules next to this script. Run by
-- browser.lua and player.lua.

-- The browser build of Redux runs PUC-Lua 5.4, where these LuaJIT (5.1) names
-- are gone or moved. They are aliased once here, before anything else loads.
loadstring = loadstring or load
unpack = unpack or table.unpack
package.loaders = package.loaders or package.searchers
bit = bit or require('bit')

VP = VP or {}
VP.globals = VP.globals or {}
VP.constants = VP.constants or {}
VP.arguments = VP.arguments or {}
VP.arguments.dump = false
VP.arguments.dumpGlyphs = false
-- This directory: '' when this was loaded from the root of a mounted
-- archive (vp-translate.zip), so the names below are archive member names.
VP.here = debug.getinfo(1, 'S').source:match('^@(.*/)') or ''

-- Modules load with require 'vp.<file>', resolved next to this script.
-- Support._internal.loadfile looks in the mounted archives first, then on disk,
-- so the same names work from a source tree and from the zip.
VP.readFile = function(name)
    local ok, text = pcall(Support._internal.loadfile, VP.here .. name)
    if ok then return text end
end
if not VP.searcher then
    VP.searcher = function(module)
        local file = module:match('^vp%.(.+)$')
        if not file then return end
        local path = VP.here .. file .. '.lua'
        local text = VP.readFile(file .. '.lua')
        if not text then return '\n\tno file ' .. path .. ' in the mounted archives or on disk' end
        return assert(loadstring(text, '@' .. path))
    end
    -- First in line: Redux's own archive searchers resolve a bare name next to
    -- the requiring file, which on PUC-Lua turns vp/tdb.lua's require 'tdb'
    -- into a require of itself.
    table.insert(package.loaders, 1, VP.searcher)
    -- Modules shared by the games (require 'tdb'): common/ in the zip,
    -- ../common in a source tree.
    VP.commonSearcher = function(module)
        if not module:match('^[%w%-_]+$') then return end
        for _, path in ipairs({ 'common/' .. module .. '.lua', '../common/' .. module .. '.lua' }) do
            local text = VP.readFile(path)
            if text then return assert(loadstring(text, '@' .. VP.here .. path)) end
        end
    end
    table.insert(package.loaders, 2, VP.commonSearcher)
end
