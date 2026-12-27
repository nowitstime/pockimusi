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

    { "filewriter: a write that fails is kept, read back and tried again", function()
        H.fresh()
        local W = freshWriter()
        W.async, W.jobs, W.done = true, channel(), channel()
        W.thread = { isRunning = function() return true end, getError = function() return nil end }
        local function failAll()
            local job = W.jobs:pop()
            while job do
                W.done:push({ id = job.id, name = job.name, ok = false, err = "disk full" })
                job = W.jobs:pop()
            end
        end
        H.files["pattern_a.txt"] = "old"
        local told
        W:write("pattern_a.txt", "new", function(ok) told = ok end)
        failAll(); W:update()
        H.eq(told, false, "the caller hears about it")
        H.eq(W:read("pattern_a.txt"), "new", "the app still has the new text")
        H.time = H.time + 5; W:update()
        H.eq(#W.jobs.q, 0, "not straight away")
        H.time = H.time + 6; W:update()
        H.eq(#W.jobs.q, 1, "tried again after 10 s")
        failAll(); W:update()
        W:write("pattern_a.txt", "newer")               -- newer text takes over
        runWorker(W); W:update()
        H.time = H.time + 11; W:update()
        H.eq(#W.jobs.q, 0, "the old text is not written over it")
        H.eq(H.files["pattern_a.txt"], "newer", "the newest is on the card")

        -- on quit: one more try
        W:write("b.txt", "keep"); failAll(); W:update()
        W.done.demand = function() runWorker(W); return W.done:pop() end
        H.truthy(W:flush(1.0), "flush")
        H.eq(H.files["b.txt"], "keep", "written on the way out")
    end },

    { "safewrite: a write that doesn't fit leaves the old save as it was", function()
        H.fresh()
        package.loaded["src.safewrite"] = nil
        local realRename = os.rename
        local fs, room = love.filesystem, 10
        -- a card with `room` bytes: like LÖVE's write, it empties the file first
        fs.write = function(name, text)
            H.files[name] = ""
            local used = 0
            for _, t in pairs(H.files) do used = used + #t end
            H.files[name] = text:sub(1, room - used)
            if #text > room - used then return false, "disk full" end
            return true
        end
        os.rename = function(a, b)
            a, b = a:gsub("^/fake/save/", ""), b:gsub("^/fake/save/", "")
            H.files[b], H.files[a] = H.files[a], nil
            return true
        end
        local ok, err = pcall(function()
            local safeWrite = require("src.safewrite")
            H.truthy(safeWrite("s.txt", "12345"), "first save")
            H.truthy(safeWrite("s.txt", "abcde"), "replaced")
            H.eq(H.files["s.txt"], "abcde")
            H.eq(H.files["s.txt.tmp"], nil, "nothing left over")
            H.truthy(safeWrite("s.txt", "1234567"), "fits once the old one makes way")
            H.eq(H.files["s.txt"], "1234567")
            local wrote, why = safeWrite("s.txt", "too long for the card")
            H.eq(wrote, false, "doesn't fit")
            H.eq(why, "disk full")
            H.eq(H.files["s.txt"], "1234567", "the old save is intact")
            H.eq(safeWrite("new.txt", "too long for the card"), false)
            H.eq(H.files["new.txt"], nil, "no half-written new file")
        end)
        os.rename = realRename
        package.loaded["src.safewrite"] = nil
        if not ok then error(err, 0) end
    end },
}
