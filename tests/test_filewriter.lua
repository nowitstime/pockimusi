-- Saves on a background thread (src/filewriter.lua)
local H = require("helpers")

local function freshWriter()
    package.loaded["src.filewriter"] = nil
    return require("src.filewriter")
end

-- A fake channel: push/pop/demand on a queue
local function channel()
    local q = {}
    return {
        q = q,
        push = function(_, v) q[#q + 1] = v end,
        pop = function() return table.remove(q, 1) end,
        demand = function() return table.remove(q, 1) end,
    }
end

-- Plays the writer thread: does every waiting job against the mock files
local function runWorker(W)
    local job = W.jobs:pop()
    while job do
        if job.remove then H.files[job.name] = nil
        else H.files[job.name] = job.text end
        W.done:push({ id = job.id, name = job.name, ok = true })
        job = W.jobs:pop()
    end
end

return {
    { "filewriter: without threads it writes at once, as before", function()
        H.fresh()
        local W = freshWriter()
        W.async = false
        local called
        local ok = W:write("x.txt", "hello", function(o) called = o end)
        H.eq(ok, true, "written")
        H.eq(H.files["x.txt"], "hello", "on disk now")
        H.eq(called, true, "callback ran")
        H.eq(W:read("x.txt"), "hello", "read back")
        W:remove("x.txt")
        H.eq(W:exists("x.txt"), false, "removed")
    end },

    { "filewriter: with a thread, waiting writes read back and removes win in order", function()
        H.fresh()
        local W = freshWriter()
        W.async, W.jobs, W.done = true, channel(), channel()
        W.thread = { isRunning = function() return true end, getError = function() return nil end }
        local results = {}
        W:write("a.txt", "one", function(ok) results[#results + 1] = ok end)
        H.eq(H.files["a.txt"], nil, "not on disk yet")
        H.eq(W:exists("a.txt"), true, "but it exists for the app")
        H.eq(W:read("a.txt"), "one", "and reads back")
        W:write("a.txt", "two")
        H.eq(W:read("a.txt"), "two", "the newest text wins")
        W:remove("a.txt")
        H.eq(W:exists("a.txt"), false, "a waiting remove hides it")
        H.eq(W:read("a.txt"), nil, "nothing to read")
        runWorker(W)
        W:update()
        H.eq(H.files["a.txt"], nil, "removed after both writes")
        H.eq(W.outstanding, 0, "nothing waiting")
        H.eq(results[1], true, "the callback ran on update")
        W:write("b.txt", "keep")
        runWorker(W)
        H.truthy(W:flush(1.0), "flush waits for it")
        H.eq(H.files["b.txt"], "keep", "on disk after flush")
        H.eq(next(W.pending), nil, "nothing pending")
    end },
}
