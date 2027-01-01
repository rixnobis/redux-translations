# Valkyrie Profile (USA), file by file

A translation editor for Valkyrie Profile running inside PCSX-Redux: a browser
over the disc's files, a Translate tab per room script backed by a sqlite
translation database, the same tool as a web page served by Redux, and a
preview that shows a saved translation in the game's own textbox.

The release zip is built by `tools/make-zip.sh <font-database.lua> <out.zip> [main-menu-dir]`.
`font-database.lua` is the game's font with the character each glyph stands
for; it is game data, so it ships in the zip and never in this repository.
To run from a source tree, put a copy next to `browser.lua`.

The title menu is two files of the original translation, `00001.ips` (patch
for the main overlay, index 1: menu item positions and two code changes) and
`00007.tim` (the replacement menu texture, index 7). They are game data too:
the optional third argument is the directory holding them, they land in the
zip's `main-menu/`, and Build disc applies them when they are there.

## How the game stores its text

Every file sits in one index, two XOR-scrambled tables at sectors 150 and 160
(`index.lua`). Most files are SLZ containers (`slz.lua`). Rooms are `.arm`
archives under `GAME/ROOMS`; a room's tag-4 member holds its script (logic,
a pointer table, then the strings) in chunk 0 and a font with only the glyphs
that room uses in chunk 1. A string is a stream of glyph indices into that
font, mixed with control codes (`text.lua`, documented in `tags.lua`). The
`.carc` scripts (world map, Sacred Phase) have their own set of codes.

## The files

- `boot.lua` sets up what every other file needs to load.
- `browser.lua` loads everything else and draws the disc browser;
  `autoexec.lua` is what the zip runs when mounted.
- `vfs.lua` is the lazy tree of the disc; `arcgfx.lua`, `carc.lua`,
  `cscript.lua`, `filemap.lua` and `index.lua` read the containers.
- `text.lua` decodes strings to tokens and encodes them back; `room.lua`,
  `scripts.lua` and `disasm.lua` read room scripts and their text boxes.
- `font.lua`, `glyphs.lua`, `languages.lua` and `fontedit.lua` handle glyphs
  and the letters each target language adds.
- `tdb.lua` opens the translation database, `../common/tdb.lua`, with this
  game's rules: strings keyed by a hash of the retail script, a reviewed line
  has to fit its textbox, and edited glyphs must be 12 pixels high. The common
  part does the versioned writes, history, soft deletes and stored glyphs.
- `translate-model.lua` is shared by the two views: `translate.lua` (the
  ImGui tab) and `translate-web.lua` (the web page, with `../common/web.lua` and
  `../common/rich-text.js`). The web page also lists the scripts outside the
  rooms (world map, Sacred Phase, menus, battle), under the names in
  `translate-model.lua`; most of their box sizes are not known, and it says so.
  `glyph-editor.lua` and `translate-web-glyphs.lua` are the glyph editors.
- `preview.lua` rebuilds a room script, or the script of a `.sarc` (the title
  and menu text, such as the difficulty screen), from the database and patches
  it into RAM when the game loads it, so a translation shows in game with no
  disc rebuild. `preview-simple-ingame-test.lua` plays the difficulty screen.
- `scene.lua` puts "Play this scene" on the web page of `serve-web.lua`: a click
  plays the line's scene in the translator's own emulator, with the saved
  translation in it. The emulator can be Redux in the browser, with USA disc 1;
  `scene-client.lua` runs there and starts the game, goes to the scene and puts
  the text in. `scenes.txt` says how each room text is reached: 2475 of them,
  worked out from the room scripts. `scene-test.lua` tests the page's side.
- `build.lua` writes a new disc through `PCSX.isoBuilder`: every file stays
  where the retail disc has it, each archive with text (`.arm`, `.sarc`, `.agx`,
  `.carc`, `.script`) the database changes is rebuilt and written in the space the changed files leave, then after
  the end of `VALKYRIE.BIN`, and its index entry is pointed there. `build-test.lua` and `build-simple-test.lua` build one and
  read it back; `preview-ingame-test.lua` with `VP_INGAME_BUILT=1` plays
  `build-test.lua`'s disc to the room 3613 line, and the index 6 disc of
  `build-simple-test.lua` is checked through the preview in
  `preview-simple-ingame-test.lua`. With USA disc 2 it writes one image of
  both discs that never asks to change them (`build-discs-test.lua`); it needs
  an 80-minute disc to burn.
- `player.lua` is the window for players, in French: it takes the two USA discs and
  makes that one image. It refuses a file that isn't one of the game's discs, and a disc whose executable,
  index or length isn't the retail one's, before it writes anything. It needs the
  file dialogs of pcsx-redux/pcsx-redux#3165. `tools/make-player-zip.sh <translation.sqlite>
  <out.zip> [main-menu-dir]` puts it in a zip with the text of the translation,
  without its history or anybody's name. In the browser build of Redux, the discs are
  picked and the image is saved with the browser's own dialogs.
  With both Japanese discs as well, of any version, the image has the Japanese voices
  (`undub.lua` pairs the files, `build-undub-test.lua` checks them).
  The game's font isn't in that zip: `disc-font.lua` reads it off the player's disc,
  from the places `glyph-places-gen.lua` found for each character.
  `player-test.lua` runs all of it without the window.
- `jp.lua` and `jpmatch.lua` show the Japanese script beside the English one
  when a Japanese disc is given.
- `images.lua`, `sounds.lua` and `loadlog.lua` are viewers and a file load
  log for exploring the disc.

The `*-test.lua` files run headless (`pcsx-redux -cli -dofile ...`); the
first lines of each say which disc it needs.
