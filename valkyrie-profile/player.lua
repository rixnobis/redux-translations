-- The window for players: pick the discs, get one image of the whole game in
-- the translation's language. Nothing to edit, and nothing to set.
--
-- tools/make-player-zip.sh puts it in a zip with the translation, and
-- player-autoexec.lua starts it there. The texts are for the players.

Support.extra.dofile((debug.getinfo(1, 'S').source:match('^@(.*/)') or '') .. 'boot.lua')
for _, name in ipairs({ 'base64', 'constants', 'filemap', 'font', 'index', 'text', 'disasm', 'scripts', 'room', 'arcgfx',
    'carc', 'cscript', 'slz', 'utils', 'vfs', 'preview', 'undub', 'build', 'disc-font' }) do
    require('vp.' .. name)
end
generateFileMap()

-- The rest wants the game's font, which comes off the player's disc.
local function loadFont(iso)
    if VP.constants.font then return end
    VP.constants.font = VP.discFont.read(iso, require('vp.glyph-places'))
    for _, name in ipairs({ 'languages', 'fontedit', 'tdb' }) do require('vp.' .. name) end
end

local player = { discs = {}, errors = {} }
VP.player = player

local texts = {
    title = 'Valkyrie Profile en français',
    intro = 'À partir de vos deux disques américains, cet outil fabrique une seule image contenant tout le jeu en '
        .. 'français, sans changement de disque. Vos disques restent sur votre ordinateur.',
    pick = 'Choisir les fichiers des disques...',
    pickHint = 'Les fichiers .cue et .bin des deux disques, ensemble ou en plusieurs fois.',
    name = { 'Disque 1 (USA)', 'Disque 2 (USA)', 'Disque 1 (Japon)', 'Disque 2 (Japon)' },
    missing = 'manquant',
    optional = 'facultatif',
    voicesHint = 'Pour entendre les voix japonaises, choisissez aussi les deux disques japonais.',
    half = "Il manque l'autre disque japonais : l'image aura les voix anglaises.",
    voices = 'Voix japonaises',
    make = "Fabriquer l'image",
    text = 'Mise en place du texte français...',
    write = "Écriture de l'image... La fenêtre ne répond plus pendant une vingtaine de secondes, c'est normal.",
    done = "L'image est prête. Gravez-la sur un CD-R de 80 minutes à partir du fichier .cue, "
        .. 'ou ouvrez ce fichier .cue dans un émulateur.',
    downloads = "Votre navigateur enregistre deux fichiers. S'il en manque un, cliquez sur son nom au-dessus de l'émulateur.",
    play = 'Jouer ici',
    old = "Cet outil demande une version plus récente de PCSX-Redux.",
    unknown = "ce n'est pas un disque de Valkyrie Profile.",
    unreadable = 'ce fichier ne peut pas être lu comme un disque.',
    alone = 'il faut aussi choisir le fichier .bin qui va avec, en même temps.',
    changed = "c'est bien le %s, mais il a été modifié ou mal copié. Il faut une copie du disque d'origine.",
    failed = "L'image n'a pas pu être fabriquée : %s",
    source = "%s est un de vos disques d'origine. Choisissez un autre nom pour l'image.",
    readonly = "%s ne peut pas être écrit. Choisissez un autre nom ou un autre dossier.",
}

-- The discs are numbered 1 and 2 for the USA ones, and 3 and 4 for the Japanese
-- ones, which are only needed for the Japanese voices.

-- The retail discs, by a hash of the executable and the index. The rest of a disc
-- is only looked at when it is used: hashing all of it takes minutes from Lua.
local retail = {
    ['7dc33001c8a889b9'] = 1, ['94fcd055ad4302f9'] = 2,
    ['b26073c020f71d6f'] = 3, ['1f21d2c558ddbbe2'] = 3, ['84db7d2d9848091c'] = 3, -- v1.0, v1.1, v1.2
    ['a43e0337c295b0b5'] = 4, ['3a6e799b71c75fd4'] = 4, ['ac95142eac9e69a3'] = 4,
}

local function plain(iso, lba, sectors) return tostring(iso:open(lba, sectors * 2048, 'M2_FORM1'):read(sectors * 2048)) end

function player.hash(iso) return VP.text.fnv1a64(plain(iso, 24, 64) .. plain(iso, 150, 13)) end

-- Which of the discs a file is: its number and the opened disc, or nil and
-- what is wrong with it.
function player.check(path)
    local ok, iso = pcall(PCSX.openIso, path)
    if not ok or iso:failed() then return nil, texts.unreadable end
    local okD, disc = pcall(VP.vfs.identify, iso)
    if not okD or not disc then return nil, texts.unknown end
    if disc.disc ~= 1 and disc.disc ~= 2 then return nil, texts.unknown end
    local which = disc.region == 'JP' and disc.disc + 2 or disc.disc
    local changed = texts.changed:format((texts.name[which]:gsub('^D', 'd')))
    local okH, hash = pcall(player.hash, iso)
    if not okH or retail[hash] ~= which then return nil, changed end
    -- The last sector of the game's data, for a copy that was cut short.
    local file = iso:createReader():open('VALKYRIE.BIN;1')
    local last = file:failed() and 0 or math.ceil(tonumber(file:size()) / 2048) + 149
    local okL, sector = pcall(function() return tostring(iso:open(last, 2352, 'RAW'):read(12)) end)
    if last == 0 or not okL or sector ~= '\0' .. ('\255'):rep(10) .. '\0' then return nil, changed end
    return which, iso
end

local function nameOf(path) return path:match('[^/\\]*$') end

-- Takes the discs among the picked files. A track doesn't need a word when its
-- cue sheet was picked as well.
function player.take(paths)
    player.errors, player.state = {}, nil
    local cues, tracks = false, false
    for _, path in ipairs(paths) do
        if path:lower():match('%.cue$') then cues = true else tracks = true end
    end
    local problems = {}
    for _, path in ipairs(paths) do
        local which, what = player.check(path)
        if which then
            player.discs[which] = { iso = what, name = nameOf(path) }
        elseif not cues or path:lower():match('%.cue$') then
            local alone = cues and not tracks and (what == texts.unknown or what == texts.unreadable)
            problems[#problems + 1] = nameOf(path) .. ' : ' .. (alone and texts.alone or what)
        end
    end
    player.errors = problems
end

-- The translation comes in the archive, and sqlite wants a file of its own.
local function openTranslation()
    local data = VP.readFile('translation.sqlite')
    if not data then error('translation.sqlite') end
    local path = os.tmpname()
    local file = assert(io.open(path, 'wb'))
    file:write(data)
    file:close()
    local db = VP.tdb.open(path, { durable = true })
    return db, function()
        db:close()
        os.remove(path)
    end
end

-- The Japanese discs, when the image gets their voices.
function player.voices()
    if player.discs[3] and player.discs[4] and not player.english then return { player.discs[3].iso, player.discs[4].iso } end
end

local function cueOf(path) return (path:gsub('%.[^./\\]*$', '')) .. '.cue' end

-- Whether the image can't go to path, and why.
local function refusal(path)
    for _, name in ipairs({ path, cueOf(path) }) do
        local there = io.open(name, 'rb')
        if there then
            there:close()
            if player.check(name) then return texts.source:format(nameOf(name)) end
        end
        local file = io.open(name, 'ab')
        if not file then return texts.readonly:format(nameOf(name)) end
        file:close()
        if not there then os.remove(name) end
    end
end

-- Makes the image in steps, one for each time the coroutine is resumed. voices is
-- the two Japanese discs, or false for the English voices.
function player.make(path, voices)
    if voices == nil then voices = player.voices() end
    if not path:lower():match('%.bin$') then path = path .. '.bin' end
    player.state, player.errors = nil, { refusal(path) }
    if #player.errors > 0 then return end
    player.state, player.share, player.path = 'text', 0, path
    player.work = coroutine.create(function()
        -- The font takes a few seconds in a browser, so the window says first what it does.
        coroutine.yield()
        loadFont(player.discs[1].iso)
        local db, close = openTranslation()
        local files = 0
        local function step(share)
            files = files + 1
            -- The rebuilt files leave several times their own size behind.
            if files % 100 == 0 then collectgarbage() end
            player.share = share
            if share == 1 then player.state = 'write' end
            coroutine.yield()
            -- One more, for the window to say so before it stands still.
            if share == 1 then coroutine.yield() end
        end
        local message, err = VP.build.write(player.discs[1].iso, db, path, nil,
            { disc2 = player.discs[2].iso, voices = voices, step = step, limit = 360000 })
        close()
        if not message then
            os.remove(path)
            error(err, 0)
        end
        print(message)
    end)
end

function player.step()
    local ok, err = coroutine.resume(player.work)
    if ok and coroutine.status(player.work) ~= 'dead' then return end
    player.work = nil
    collectgarbage()
    player.state = ok and 'done' or nil
    if not ok then player.errors = { texts.failed:format(tostring(err)) } end
    return ok
end

function player.play()
    PCSX.CDRom.setIso(cueOf(player.path))
    PCSX.hardResetEmulator()
    PCSX.resumeEmulator()
    player.fold = true
end

local pick, bin, cue, wanted
if PCSX.GUI and PCSX.GUI.createFileDialog then
    pick = PCSX.GUI.createFileDialog(texts.pick, 'many')
    bin = PCSX.GUI.createFileDialog(texts.make, 'save')
    -- In a browser the cue sheet is a download of its own.
    cue = PCSX.GUI.createFileDialog(texts.make .. ' (.cue)', 'save')
end

-- Redux's Lua ImGui has no TextWrapped.
local function say(text)
    imgui.PushTextWrapPos(0)
    imgui.TextUnformatted(text)
    imgui.PopTextWrapPos()
end

local function button(label, enabled)
    if not enabled then imgui.BeginDisabled() end
    local pressed = imgui.Button(label)
    if not enabled then imgui.EndDisabled() end
    return pressed
end

function player.draw()
    say(texts.intro)
    imgui.Spacing()
    if not pick then return say(texts.old) end
    local busy = player.work ~= nil
    if button(texts.pick, not busy) then pick:open() end
    say(texts.pickHint)
    say(texts.voicesHint)
    for i = 1, 4 do
        local disc = player.discs[i]
        imgui.Bullet()
        imgui.SameLine()
        imgui.TextUnformatted(texts.name[i] .. ' : ' .. (disc and disc.name or i < 3 and texts.missing or texts.optional))
    end
    if player.discs[3] and player.discs[4] then
        local changed, on = imgui.Checkbox(texts.voices, not player.english)
        if changed and not busy then player.english, player.state = not on, nil end
    elseif player.discs[3] or player.discs[4] then
        say(texts.half)
    end
    imgui.Spacing()
    if button(texts.make, not busy and player.discs[1] and player.discs[2]) then
        -- The name says which voices, so they are settled here.
        wanted = player.voices() or false
        bin:open(wanted and 'Valkyrie Profile (FR, voix JP).bin' or 'Valkyrie Profile (FR).bin')
    end
    if player.state == 'text' or player.state == 'write' then
        imgui.ProgressBar(player.share)
        say(texts[player.state])
    elseif player.state == 'done' then
        say(texts.done)
        if PCSX.GUI.fileDialogsDownload then say(texts.downloads) end
        if imgui.Button(texts.play) then player.play() end
    end
    for _, text in ipairs(player.errors) do
        imgui.PushStyleColor(imgui.constant.Col.Text, 0xff6673ff)
        say(text)
        imgui.PopStyleColor()
    end

    local picked = pick:draw()
    if picked and #picked > 0 then player.take(picked) end
    local target = bin:draw()
    if target and target[1] then player.make(target[1], wanted) end
    if player.work and player.step() and PCSX.GUI.fileDialogsDownload then cue:open(nameOf(cueOf(player.path))) end
    local sheet = cue:draw()
    if sheet and sheet[1] then
        local from = io.open(cueOf(player.path), 'rb')
        local to = io.open(sheet[1], 'wb')
        to:write(from:read('*a'))
        to:close()
        from:close()
    end
end

local previous = DrawImguiFrame
function DrawImguiFrame()
    if previous then previous() end
    imgui.SetNextWindowPos(60, 60, imgui.constant.Cond.FirstUseEver)
    imgui.SetNextWindowSize(620, 440, imgui.constant.Cond.FirstUseEver)
    -- Out of the way of the game.
    if player.fold then imgui.SetNextWindowCollapsed(true, imgui.constant.Cond.Always) end
    player.fold = nil
    if imgui.Begin(texts.title) then
        local ok, err = pcall(player.draw)
        if not ok then
            print(err)
            player.work = nil
            player.state = nil
            player.errors = { texts.failed:format(tostring(err)) }
        end
    end
    imgui.End()
end
