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
-- bonus_text: optional original-case text for fzy's match bonuses (the
-- match itself runs against `text`, which callers may have pre-lowered).
-- @treturn number|nil score (nil = no match)
-- @treturn table|nil indices: byte offsets of matched characters in text
function M.score(query, text, bonus_text)
    if query == "" then
        return 1
    end
    if not fzy.has_match(query, text) then
        return nil
    end
    -- positions() runs the DP once and returns the score with it; calling
    -- fzy.score() separately would run the same DP matrix a second time.
    local indices, s = fzy.positions(query, text, nil, bonus_text)
    return s, indices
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
local function score_cmp(a, b)
    if a._score ~= b._score then
        return a._score > b._score
    end
    return a.text < b.text
end

function M.filter(query, entries, limit)
    local q = query:lower()
    local results = {}
    for _, e in ipairs(entries) do
        -- palette pre-lowers texts (see harvest); fall back for bare entries
        local t = e._lower
        if t == nil then
            t = e.text:lower()
        end
        if fzy.has_match(q, t) then
            -- Score the match: fzy derives word/capital bonuses from the
            -- original-case text, so pass it as the bonus source while the
            -- match itself runs against the pre-lowered copy. For bare
            -- entries without _lower both are the lowered text, as before.
            local s, indices = M.score(q, t, e.text)
            -- boost adds to the fzy score (both "bigger is better").
            -- Static priorities count 10x less than usage history so one
            -- actual use always outranks any built-in promotion.
            e._score = s + (e._freq_boost or 0) + (e._static_priority or 0) * 0.1
            e._match_indices = indices
            table.insert(results, e)
        end
    end
    table.sort(results, score_cmp)
    if limit then
        while #results > limit do
            table.remove(results)
        end
    end
    return results
end

--- Full list in no-query order (frecency + static priority), like filter
-- for an empty query, minus the fuzzy scoring pass. Clears stale highlight
-- ranges left over from a previous text filter. Memoized by the palette:
-- see palette.lua cache.
function M.sort_all(entries)
    for _, e in ipairs(entries) do
        e._score = (e._freq_boost or 0) + (e._static_priority or 0) * 0.1
        e._match_indices = nil
    end
    local results = {}
    for i = 1, #entries do
        results[i] = entries[i]
    end
    table.sort(results, score_cmp)
    return results
end

--- Should the palette harvest this menu item as a runnable command?
-- The palette lists commands, not setting variants:
--  * radio items are choice entries ("./docsettings", "Abkhaz (ab)") —
--    meaningless outside their parent menu; structural flag,
--    locale-independent
--  * file-extension toggles under "Associate file extensions" read as
--    garbage out of context
--  * "About <feature>" items are in-setting documentation, reachable
--    from the setting itself; a bare "About" (Help, per-module) stays.
--    The last two match en-US menu texts: on localized KOReader they
--    simply remain.
function M.should_harvest(item, breadcrumb, text)
    if item.radio then
        return false
    end
    if breadcrumb and breadcrumb:find("Associate file extensions", 1, true) then
        return false
    end
    if text:find("^About ") then
        return false
    end
    return true
end

return M
