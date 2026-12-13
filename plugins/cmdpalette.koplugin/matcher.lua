-- Fuzzy matcher for the command palette.
-- Scoring and match positions are delegated to the fzy algorithm
-- (vendored pure-Lua port: lib/fzy.lua, from swarn/fzy-lua, MIT).
--
-- Query and text are expected already lowercased by the caller;
-- fzy lowercases internally as well (case_sensitive defaults to false).

local fzy = require("lib.fzy")

local M = {}

--- Score a single (breadcrumb, action) pair against the query.
-- @treturn number|nil score (nil = no match)
-- @treturn table|nil indices: byte offsets of matched characters in action_text
function M.score(query, breadcrumb, action_text)
    if query == "" then
        return 1
    end
    local offset = 0
    local haystack = action_text
    if breadcrumb then
        haystack = breadcrumb .. " " .. action_text
        offset = #breadcrumb + 1
    end
    if not fzy.has_match(query, haystack) then
        return nil
    end
    local score = fzy.score(query, haystack)
    local positions = fzy.positions(query, haystack)
    local indices = {}
    for _, pos in ipairs(positions) do
        if pos > offset then
            indices[#indices + 1] = pos - offset
        end
    end
    return score, indices
end

--- Filter and sort a list of palette entries.
-- entries: array of { text = ..., path = "…" (breadcrumb string), callback = fn }
-- @treturn array of the same entries, best matches first, capped at limit
function M.filter(query, entries, limit)
    local q = query:lower()
    local results = {}
    for _, e in ipairs(entries) do
        local s, indices = M.score(q, e.path, e.text:lower())
        if s then
            e._score = s
            e._match_indices = indices
            table.insert(results, e)
        end
    end
    if query ~= "" then
        table.sort(results, function(a, b)
            if a._score ~= b._score then
                return a._score > b._score
            end
            return a.text < b.text
        end)
    end
    while #results > (limit or 200) do
        table.remove(results)
    end
    return results
end

return M
