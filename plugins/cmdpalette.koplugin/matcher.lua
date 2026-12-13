-- Fuzzy matcher for the command palette.
-- Scoring and match positions are delegated to the fzy algorithm
-- (vendored pure-Lua port: lib/fzy.lua, from swarn/fzy-lua, MIT).
-- Matching is done against the item text only, not the menu breadcrumb.

local fzy = require("lib.fzy")

local M = {}

--- Score a single item text against the query.
-- @treturn number|nil score (nil = no match)
-- @treturn table|nil indices: byte offsets of matched characters in text
function M.score(query, text)
    if query == "" then
        return 1
    end
    if not fzy.has_match(query, text) then
        return nil
    end
    return fzy.score(query, text), fzy.positions(query, text)
end

--- Filter and sort a list of palette entries.
-- entries: array of { text = ..., path = "…" (unused for matching), callback = fn }
-- @treturn array of the same entries, best matches first, capped at limit
function M.filter(query, entries, limit)
    local q = query:lower()
    local results = {}
    for _, e in ipairs(entries) do
        local s, indices = M.score(q, e.text:lower())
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
