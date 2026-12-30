-- For the build tests: true when no other file of the index last read
-- (readIndex) is in the sectors of its entry e.
return function(e)
    if not e then return false end
    for _, other in pairs(VP.globals.index.entries) do
        if other ~= e and other.lba < e.lba + e.size and e.lba < other.lba + other.size then return false end
    end
    return true
end
