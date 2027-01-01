# Xenogears (USA), file by file

This folder reads the game's dialogue out of its packed room files and shows it
as text. It doesn't write a disc yet: an edited text packs to another size, and
what has to move then is the next step.

## How the game stores its text

The disc's directory names two files, `SYSTEM.CNF` and the executable
(`SLUS_006.64` on Disc 1, `SLUS_006.69` on Disc 2). All others are in a file
table of the game's own, at sector 24:

- seven bytes per file, a 24-bit sector and a signed 32-bit size in bytes. A
  negative size opens a subdirectory and is minus the number of files in it;
- sector 40 has the first file of each directory, as 16-bit numbers counting
  from one. Directory 4 is the field;
- the executable carries a copy of both, at `0x804` and `0x8804`, behind a word
  that is -1. The game uses this copy. With 0 in that word it would read the ones
  at sectors 24 and 40.

The field has 730 rooms, two files each: the room, then its images. Disc 2 has
205 of them, byte for byte the same as on Disc 1, and a 24-byte placeholder for
each of the others.

A room file is a 0x154-byte header and nine parts, each packed on its own. The
header has the unpacked sizes at `0x10c` and the offsets at `0x130`, one 32-bit
number per part. Part 7 is the text.

A packed part is a 32-bit number, then LZSS: a byte of eight flags, lowest bit
first, and for each flag either a byte to copy or two bytes naming 3 to 18
earlier ones, up to 4095 back. The number is where the game's unpacker stops. It
looks at it once per eight flags and only stops when the two are equal, so the
number is the unpacked size plus the unused flags of the last byte.

Unpacked, the text is the number of strings minus one (32 bits), a 16-bit offset
for each, a width and a height in bytes for each, and the strings. Widths count
units of four pixels: a narrow letter takes two, a wide one three. 643 rooms have
text, 18182 strings in all.

`xenogears.tbl` names the codes:

| Code | In the editor | |
|---|---|---|
| `00` | `<END>` | end of the string |
| `01` | a new line | |
| `02` | `<NEW>` | waits for a button, then clears the box |
| `0F 00 n` | `<PAUSE n>` | waits |
| `0F 01 n` | `<SPEED n>` | letters per step; 0 goes back to the speed before |
| `0F 02 n` | `<CLOSE n>` | waits, then closes the box |
| `0F 04` | `<ITEM>` | the name of an item, without a parameter |
| `0F 05 n` | `<NAME n>` | the name of a character or Gear: 1 Elly, 2 Citan, 11 Weltall, 128 to 130 the party |
| `0F 0A n`, `0F 0C n` | `<VALUE n>`, `<VALUE12 n>` | a number the room's script sets |
| `0F 0D n` | `<CHOICE n>` | closes like `<CLOSE n>`, used behind choices |
| `0F 0E n` | `<SLOW n>` | one letter every n steps |
| `0F 0F n` | `<BUTTON n>` | the name of a button |

Some test rooms still have Japanese text. Its kana are in the font, its kanji are
not and show as `<KANJI>`.
Redux's own font has no kana, so the window shows `?` for them; the exported text
has them.

## Text outside the rooms

The names, the menus, the battles' dialogue and some descriptions are text blocks
of the same format, in archives: a count, a 32-bit offset for each entry, and
the entries, plain or packed. `D.OTHER_TEXTS` in `xenogears-disc.lua` lists the
files, 172 texts with 10195 strings. Some of it is on the disc more than once:
most name tables are in 1-7 and again in 18-4.

Directory 13 has 76 enemy files, every second one of it. A 16-bit number at byte
48 is where the text starts, and it runs to the end: 64 strings, with the enemies'
names in 1 to 8 and what they say behind them. In these files a string's box is
the one in front of its own; the window and the export put them together, and
the last box, which no string uses, goes to the first string.

`Battling`, the fighting game in the arena, has its text in its code: file 1-13,
packed, with 134 strings in ASCII between `0xd8` and `0xb00`. They start on
multiples of four, so the window shows each with its offset and the letters that
fit. Its letters are a picture of their own, with digits, capitals and `! ' : - /`.

The window also shows ten pictures with words in them, such as the menu's
("Status", "Item", "New Game"). They are TIMs, listed in `D.PICTURES`, and
"Export text" writes them as `.tim` files. The rooms have images of their own,
which aren't in the list; the title screen is room 490.

## The files

- `../common/reader.lua` reads little-endian numbers at byte offsets.
- `xenogears.lua` is the format of rooms and text, on plain strings:
  `X.parseScript` splits an unpacked text into its strings, `X.buildScript` puts
  them together again, and `X.toView` and `X.fromView` convert to and from the
  form the editor shows, where a `<BOX>` line in front of each string has its size.
  `X.plainStrings` and its two partners do the same for the arena's ASCII.
- `xenogears-disc.lua` is the disc side: the file table, the list of rooms, and
  unpacking through `PCSX.Compression`.
- `autoexec.lua` runs when Redux mounts the archive and draws the window.
- `disc-test.lua` takes every room of a disc to text and back.
- `tools/make-zip.sh` assembles the archive.

## Trying it

`tools/make-zip.sh xenogears.zip`, then load a Xenogears (USA) disc, mount the
zip, and press "Scan disc". The list has the rooms first, then the other texts by
directory, file and entry, then the pictures. "Apply" keeps an edit until the
disc is scanned again, and "Export text" writes one file per entry of the list.

"Apply" also gives an edited string a box that fits, unless you changed its box
yourself. `X.boxSize` has the rule: the longest line, where a letter counts 2 or
3, an item's name 18, a Gear's name 24. It gives the game's own box for 17287 of
the 17454 strings in the rooms on Disc 1. A box the game made another size stays.

## Credits

Nicolas "Pixel" Noble's translation tools from 2002 to 2004 gave the file table,
the room header and most of the encoding. [Noah](https://github.com/yaz0r/Noah)
(MIT, Noah authors) gave the directories and a first reading of the control
codes. What is written here was then checked on both discs and in the executable.
