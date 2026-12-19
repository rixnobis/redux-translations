-- Image viewers for browser nodes: TIM files, and raw pixel data with
-- user-supplied geometry. The decoding lives in resources/fileviewers.lua,
-- which the GUI loads at startup and the ISO browser uses too; this only
-- adapts it to nodes, whose content is opened on demand.

VP.images = VP.images or {}

-- With no PCSX.FileViewers (headless, no GUI) nothing parses as a TIM.
function VP.images.parseTim(file) return PCSX.FileViewers and PCSX.FileViewers.parseTim(file) end

function VP.images.timViewer(node, tim) return PCSX.FileViewers.timViewer(node.open, tim) end

-- nil without PCSX.FileViewers (the browser build ships no fileviewers.lua), so the node shows no Raw tab.
function VP.images.rawViewer(node) return PCSX.FileViewers and PCSX.FileViewers.rawViewer(node.open) or nil end
