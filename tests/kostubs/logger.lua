-- stub of KOReader's logger: records into logger.history instead of printing
local logger = { history = {} }

local function record(level, ...)
    local parts = { level }
    for i = 1, select("#", ...) do
        parts[#parts + 1] = tostring(select(i, ...))
    end
    logger.history[#logger.history + 1] = table.concat(parts, " ")
end

function logger.dbg(...) record("DBG", ...) end
function logger.info(...) record("INFO", ...) end
function logger.warn(...) record("WARN", ...) end
function logger.err(...) record("ERR", ...) end

function logger.reset()
    logger.history = {}
end

return logger
