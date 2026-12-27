-- ============================================================================
-- src/filewriter.lua — Save files without stopping the music or the picture
--
-- On the handheld a small file written to the SD card can take 100–250 ms,
-- and the autosave writes two every 10 seconds: each one was a frozen frame.
-- Here the writes go to a background thread, in order. Until a write is
-- done, FileWriter.read / exists answer from what is waiting to be written,
-- so the rest of the app sees the file as already saved.
--
-- Where there are no threads (the browser, the tests) it writes straight away,
-- exactly as before. FileWriter.flush() waits for everything (on quit).
--
-- A write that fails (the card is full) is kept and tried again every
-- RETRY_EVERY seconds until it works or newer text replaces it, so a pattern
-- you have since left isn't lost.
-- ============================================================================

local FileWriter = {
    async = nil,          -- nil until first use decides
    pending = {},         -- name -> { id, text } or { id, removed = true }
    callbacks = {},       -- id -> function(ok, err)
    outstanding = 0,
    nextId = 0,
    RETRY_EVERY = 10.0,
    retryAt = nil,        -- when to try the failed writes again
}

local function log(msg)
    if print then print("[Pockimusi] " .. msg) end
end

function FileWriter:start()
    if self.async ~= nil then return self.async end
    self.async = false
    local th = love and love.thread
    local sys = love and love.system
    if not (th and th.newThread and th.newChannel and love.filesystem) then return false end
    if sys and sys.getOS and sys.getOS() == "Web" then return false end
    local ok, thread = pcall(th.newThread, "src/filewriter_thread.lua")
    if not ok or not thread then return false end
    self.jobs, self.done = th.newChannel(), th.newChannel()
    local started = pcall(thread.start, thread, self.jobs, self.done)
    if not started then return false end
    self.thread = thread
    self.async = true
    return true
end

-- Answer one finished job
function FileWriter:_finish(msg)
    if type(msg) ~= "table" then return end
    self.outstanding = math.max(0, self.outstanding - 1)
    local p = self.pending[msg.name]
    if p and p.id == msg.id then
        if msg.ok or p.removed then
            self.pending[msg.name] = nil
        else
            p.failed = true
            self.retryAt = self.retryAt or (love.timer.getTime() + self.RETRY_EVERY)
        end
    end
    local entry = self.callbacks[msg.id]
    self.callbacks[msg.id] = nil
    if not msg.ok then log("couldn't write " .. tostring(msg.name) .. ": " .. tostring(msg.err)) end
    local cb = type(entry) == "table" and entry.fn or entry
    if cb then cb(msg.ok, msg.err) end
end

-- The thread died: write what is still waiting here, and stop using it
function FileWriter:_fallBack()
    local err = self.thread and self.thread:getError()
    log("file writer stopped (" .. tostring(err) .. "), writing directly")
    self.async = false
    local fs = love and love.filesystem
    local byId, byName = {}, {}
    for name, p in pairs(self.pending) do
        local ok, werr
        if p.removed then
            local okCall, res, rerr = pcall(fs.remove, name)
            ok = okCall and (res ~= false)
            werr = okCall and rerr or res
        else
            local okCall, written, ferr = pcall(fs.write, name, p.text)
            ok = okCall and written and true or false
            werr = okCall and ferr or written
            if not ok then log("couldn't write " .. tostring(name) .. ": " .. tostring(werr)) end
        end
        local rec = { ok = ok, err = werr }
        byId[p.id] = rec
        byName[name] = rec
    end
    self.pending, self.outstanding, self.retryAt = {}, 0, nil
    local cbs = self.callbacks
    self.callbacks = {}
    for id, entry in pairs(cbs) do
        local cb = type(entry) == "table" and entry.fn or entry
        local name = type(entry) == "table" and entry.name or nil
        local rec = byId[id] or (name and byName[name]) or nil
        if cb then
            if rec then
                cb(rec.ok, rec.err)
            else
                cb(false, err or "file writer thread stopped")
            end
        end
    end
end

-- Write `text` to `name` in the save folder. onDone(ok, err) is called once
-- it is on the card (on the main thread, from FileWriter:update). Returns
-- true when the write was taken (sync: whether it worked, and the error).
function FileWriter:write(name, text, onDone)
    if not self:start() then
        local fs = love and love.filesystem
        local okCall, written, err = pcall(fs.write, name, text)
        local ok = okCall and written and true or false
        if not okCall then err = written end
        if onDone then onDone(ok, err) end
        return ok, err
    end
    self.nextId = self.nextId + 1
    local id = self.nextId
    self.pending[name] = { id = id, text = text }
    if onDone then self.callbacks[id] = { fn = onDone, name = name } end
    self.outstanding = self.outstanding + 1
    self.jobs:push({ id = id, name = name, text = text })
    return true
end

-- Remove `name` (after any write to it that is still waiting)
function FileWriter:remove(name)
    if not self:start() then
        local fs = love and love.filesystem
        if fs and fs.remove then pcall(fs.remove, name) end
        return true
    end
    self.nextId = self.nextId + 1
    local id = self.nextId
    self.pending[name] = { id = id, removed = true }
    self.outstanding = self.outstanding + 1
    self.jobs:push({ id = id, name = name, remove = true })
    return true
end

-- Whether `name` exists, counting writes and removes still waiting
function FileWriter:exists(name)
    local p = self.pending[name]
    if p then return not p.removed end
    local fs = love and love.filesystem
    return (fs and fs.getInfo and fs.getInfo(name)) and true or false
end

-- The text of `name`, counting writes still waiting (nil if there is none)
function FileWriter:read(name)
    local p = self.pending[name]
    if p then
        if p.removed then return nil end
        return p.text
    end
    local fs = love and love.filesystem
    if not (fs and fs.read) then return nil end
    local ok, text = pcall(fs.read, name)
    return ok and text or nil
end

-- Send the failed writes to the thread again
function FileWriter:_retryFailed()
    self.retryAt = nil
    for name, p in pairs(self.pending) do
        if p.failed then
            p.failed = nil
            self.outstanding = self.outstanding + 1
            self.jobs:push({ id = p.id, name = name, text = p.text })
        end
    end
end

-- Once a frame: hand back finished writes
function FileWriter:update()
    if not self.async then return end
    if self.retryAt and love.timer.getTime() >= self.retryAt then self:_retryFailed() end
    if self.outstanding <= 0 then return end
    local msg = self.done:pop()
    while msg do
        self:_finish(msg)
        msg = self.done:pop()
    end
    if self.outstanding > 0 and self.thread and not self.thread:isRunning() then
        self:_fallBack()
    end
end

-- Wait (up to timeout seconds) until everything asked for is on the card
function FileWriter:flush(timeout)
    if not self.async then return true end
    if self.retryAt then self:_retryFailed() end
    local timer = love.timer
    local deadline = timer.getTime() + (timeout or 5.0)
    while self.outstanding > 0 do
        local left = deadline - timer.getTime()
        if left <= 0 then
            log(string.format("file writer: %d writes still waiting at quit", self.outstanding))
            return false
        end
        local msg = self.done:demand(math.min(left, 0.25))
        if msg then
            self:_finish(msg)
        elseif self.thread and not self.thread:isRunning() then
            self:_fallBack()
        end
    end
    return true
end

return FileWriter
