-- Fuzzy matcher for the command palette.
-- Scoring and match positions are delegated to the fzy algorithm
-- (vendored pure-Lua port: lib/fzy.lua, from swarn/fzy-lua, MIT).
-- Matching is done against the item text only, not the menu breadcrumb.
-- Entries may carry a frecency boost (_freq_boost, set by palette.lua
-- from usage statistics): it is subtracted from the fzy score, so
-- frequently and recently used items rank higher, zoxide-style.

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

--- Frecency boost from a usage record {c = count, t = last use (os.time)}.
-- Grows logarithmically with use count, decays with inactivity
-- (half the boost is lost after about a week of not using the item).
-- @treturn number
function M.boost(u, now)
    if not u then
        return 0
    end
    local days = ((now or os.time()) - (u.t or 0)) / 86400
    return math.log(1 + (u.c or 1)) * 2 / (1 + days / 7)
end

--- Filter and sort a list of palette entries.
-- entries: array of { text = ..., path = "…" (unused for matching),
-- callback = fn, _freq_boost = number|nil }
-- @treturn array of the same entries, best matches first, capped at limit
function M.filter(query, entries, limit)
    local q = query:lower()
    local results = {}
    for _, e in ipairs(entries) do
        local s, indices = M.score(q, e.text:lower())
        if s then
            -- boost adds to the fzy score (both "bigger is better").
            -- Static priorities count 10x less than usage history so one
            -- actual use always outranks any built-in promotion.
            e._score = s + (e._freq_boost or 0) + (e._static_priority or 0) * 0.1
            e._match_indices = indices
            table.insert(results, e)
        end
    end
    table.sort(results, function(a, b)
        if a._score ~= b._score then
            return a._score > b._score
        end
        return a.text < b.text
    end)
    while #results > (limit or 200) do
        table.remove(results)
    end
    return results
end

return M
