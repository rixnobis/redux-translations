-- Writes the disc's data area as a cooked 2048-byte-per-sector image, LBA 0 first (the first 150 sectors, which VP never reads, are zero).
local iso = PCSX.getCurrentIso()
local out = Support.File.open(assert(os.getenv('VP_IMG')), 'TRUNCATE')
local total = tonumber(os.getenv('VP_SECTORS') or '310565')
out:write(string.rep('\0', 150 * 2048))
local lba, chunk = 150, 512
while lba < total do
    local n = math.min(chunk, total - lba)
    out:write(iso:open(lba, n * 2048, 'M2_FORM1'):read(n * 2048))
    lba = lba + n
end
out:close()
print('IMG DONE', lba)
PCSX.quit(0)
