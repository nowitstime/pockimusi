-- The file writer's thread (src/filewriter.lua): writes and removes files in
-- the save folder in the order they were asked for, and says how each went.
-- The SD card can take a quarter of a second per file; here that never holds
-- up a frame.
require("love.filesystem")
local safeWrite = require("src.safewrite")
local jobs, done = ...
while true do
    local job = jobs:demand()
    if job == "quit" then break end
    local ok, err
    if job.remove then
        love.filesystem.remove(job.name)
        ok = true      -- a file that was already gone is fine
    else
        ok, err = safeWrite(job.name, job.text)
    end
    done:push({ id = job.id, name = job.name, ok = ok and true or false, err = err and tostring(err) or nil })
end
