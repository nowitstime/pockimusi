-- Precompiled Lua under bc/ (src/bytecode.lua, build.py --bytecode)
local H = require("helpers")

-- A love.filesystem stand-in over a table of path -> contents
local function fakeFs(files)
    return {
        read = function(path) return files[path] end,
        getInfo = function(path) return files[path] and { type = "file" } or nil end,
    }
end

local function fresh()
    package.loaded["src.bytecode"] = nil
    return require("src.bytecode")
end

local function quietly(fn)
    local realPrint, lines = print, {}
    print = function(s) lines[#lines + 1] = s end
    local ok, err = pcall(fn)
    print = realPrint
    if not ok then error(err, 0) end
    return lines
end

return {
    { "bytecode: require finds bc/<module>.lua and bc/<module>/init.lua first", function()
        local B = fresh()
        local mod = string.dump(loadstring("return { from = 'bytecode' }", "@src/x.lua"))
        local pkg = string.dump(loadstring("return { from = 'init' }", "@src/y/init.lua"))
        local fs = fakeFs({ ["bc/VERSION"] = jit.version .. "\n", ["bc/src/x.lua"] = mod, ["bc/src/y/init.lua"] = pkg })
        local loaders = { function() end, function() end }
        local lines = quietly(function()
            H.truthy(B.install(fs, loaders, function() return nil end), "installed")
        end)
        H.eq(#loaders, 3, "one searcher added")
        H.eq(loaders[2], B.search, "ahead of LÖVE's own")
        H.eq(#lines, 0, "same LuaJIT: nothing to say")
        H.eq(B.search("src.x")().from, "bytecode")
        H.eq(B.search("src.y")().from, "init")
        H.eq(B.search("src.missing"), nil, "not there: the next searcher looks")
        H.eq(B.used, 2)
    end },

    { "bytecode: a LuaJIT that can't read it falls back to the sources, once", function()
        local B = fresh()
        local bad = "\27LJ\99garbage"
        local fs = fakeFs({ ["bc/VERSION"] = "LuaJIT 9.9\n", ["bc/src/a.lua"] = bad, ["bc/src/b.lua"] = bad })
        local loaders = {}
        local lines = quietly(function()
            B.install(fs, loaders, function() return nil end)
            H.eq(B.search("src.a"), nil, "no function")
            H.eq(B.search("src.b"), nil, "still none")
        end)
        H.truthy(B.off, "turned off")
        H.truthy(lines[1]:find("built with LuaJIT 9.9", 1, true), "says which LuaJIT built it: " .. tostring(lines[1]))
        H.truthy(lines[2]:find("not used", 1, true), "says it's not used: " .. tostring(lines[2]))
        H.eq(#lines, 2, "says so once")
    end },

    { "bytecode: nothing added without bc/, or with POCKIMUSI_BYTECODE=0", function()
        local B = fresh()
        local loaders = {}
        H.eq(B.install(fakeFs({}), loaders, function() return nil end), false, "no bc/")
        H.eq(B.install(fakeFs({ ["bc/VERSION"] = "x" }), loaders,
            function(k) return k == "POCKIMUSI_BYTECODE" and "0" or nil end), false, "switched off")
        H.eq(#loaders, 0)
    end },
}
