-- Tests for the matcher module, using the vendored LuaUnit (BSD, zero deps).
-- Run with luajit/lua from the project root:
--   luajit tests/test_matcher.lua

package.path = "?.lua;tests/?.lua;" .. package.path

local luaunit = require("luaunit")
local matcher = require("matcher")

-- LuaUnit discovers tables named Test* in _G, so the suite is global here.
TestMatcher = {}

local entries = {
    { text = "Toggle night mode", path = "Settings" },
    { text = "Frontlight", path = "Settings" },
    { text = "Book information", path = "Tools" },
    { text = "Toggle bookmark", path = "Reading › Navigating" },
}

function TestMatcher:test_empty_query_returns_all()
    luaunit.assertEquals(#matcher.filter("", entries, 30), #entries)
end

function TestMatcher:test_substring_ranks_direct_hit_first()
    local r = matcher.filter("night", entries, 30)
    luaunit.assertTrue(#r > 0)
    luaunit.assertEquals(r[1].text, "Toggle night mode")
end

function TestMatcher:test_subsequence_matches_acronym()
    -- Subsequence across words: "tbm" should hit "Toggle bookmark".
    local r = matcher.filter("tbm", entries, 30)
    local found = false
    for _, e in ipairs(r) do
        if e.text == "Toggle bookmark" then
            found = true
        end
    end
    luaunit.assertTrue(found)
end

function TestMatcher:test_earlier_match_start_ranks_first()
    -- fzy semantics: a match starting earlier in the text outranks a later one.
    local r = matcher.filter("book", {
        { text = "X bookend" },
        { text = "Book information" },
    }, 30)
    luaunit.assertEquals(r[1].text, "Book information")
    luaunit.assertEquals(#r, 2)
end

function TestMatcher:test_garbage_query_matches_nothing()
    luaunit.assertEquals(#matcher.filter("zzzz", entries, 30), 0)
end

function TestMatcher:test_breadcrumb_only_matches_excluded()
    -- Breadcrumb is NOT searchable: query must match the item text itself.
    luaunit.assertEquals(#matcher.filter("nav", entries, 30), 0)
end

function TestMatcher:test_limit_caps_results()
    luaunit.assertEquals(#matcher.filter("", entries, 2), 2)
end

function TestMatcher:test_exact_substring_beats_subsequence()
    luaunit.assertTrue(matcher.score("font", "Font size") > matcher.score("fnt", "Font size"))
end

function TestMatcher:test_word_boundary_beats_mid_word()
    luaunit.assertTrue(matcher.score("fnt", "Font size") > matcher.score("fnt", "offices ent"))
end

function TestMatcher:test_substring_returns_consecutive_indices()
    local s, idx = matcher.score("ont", "Font size")
    luaunit.assertTrue(s ~= nil)
    luaunit.assertEquals(idx[1], 2)
    luaunit.assertEquals(idx[2], 3)
    luaunit.assertEquals(idx[3], 4)
end

function TestMatcher:test_subsequence_returns_ascending_indices()
    local s2, idx2 = matcher.score("fs", "Font size")
    luaunit.assertTrue(s2 ~= nil)
    luaunit.assertTrue(idx2[1] < idx2[2])
end

function TestMatcher:test_filter_attaches_match_indices()
    local r = matcher.filter("ont", { { text = "Font size", path = "Settings" } }, 10)
    luaunit.assertTrue(r[1]._match_indices ~= nil)
    luaunit.assertEquals(r[1]._match_indices[1], 2)
end

function TestMatcher:test_frecency_boost_outranks_fzy_score()
    local boost = 4 -- large enough to flip any fzy score in this set
    local r = matcher.filter("book", {
        { text = "X bookend", _freq_boost = boost },
        { text = "Book information" },
    }, 30)
    luaunit.assertEquals(r[1].text, "X bookend")
end

function TestMatcher:test_empty_query_sorts_by_frecency()
    local now = os.time()
    local r = matcher.filter("", {
        { text = "Rarely used", _freq_boost = matcher.boost({ c = 1, t = now - 40 * 86400 }, now) },
        { text = "Often used", _freq_boost = matcher.boost({ c = 20, t = now }, now) },
    }, 30)
    luaunit.assertEquals(r[1].text, "Often used")
end

function TestMatcher:test_recency_decay()
    local now = os.time()
    local fresh = matcher.boost({ c = 5, t = now }, now)
    local stale = matcher.boost({ c = 5, t = now - 40 * 86400 }, now)
    luaunit.assertTrue(fresh > stale)
end

function TestMatcher:test_nil_usage_yields_zero_boost()
    luaunit.assertEquals(matcher.boost(nil), 0)
end

function TestMatcher:test_static_priority_lifts_popular_commands()
    local r = matcher.filter("", {
        { text = "Obscure setting", _static_priority = 0 },
        { text = "Table of contents", _static_priority = 10 },
    }, 30)
    luaunit.assertEquals(r[1].text, "Table of contents")
end

function TestMatcher:test_usage_outranks_static_priority()
    -- One actual use outranks any static promotion (fresh boost > 10 * 0.1).
    local now = os.time()
    local r = matcher.filter("", {
        { text = "Table of contents", _static_priority = 10 },
        { text = "My used command", _freq_boost = matcher.boost({ c = 1, t = now }, now) },
    }, 30)
    luaunit.assertEquals(r[1].text, "My used command")
end

function TestMatcher:test_demoted_items_sink_below_unranked()
    -- Demoted items ("setting: value" = -5, choice trees = -30) sink below
    -- unranked ones with an empty query...
    local r = matcher.filter("", {
        { text = "Regular command" },
        { text = "Some setting: disabled", _static_priority = -5 },
        { text = "Translate to: Abkhaz", _static_priority = -30 },
    }, 30)
    luaunit.assertEquals(r[1].text, "Regular command")
end

function TestMatcher:test_typed_query_rescues_demoted_items()
    -- ...but typing a specific query rescues them (fzy score outweighs -3.0).
    local r = matcher.filter("abkhaz", {
        { text = "Regular command" },
        { text = "Translate to: Abkhaz", _static_priority = -30 },
    }, 30)
    luaunit.assertEquals(r[1].text, "Translate to: Abkhaz")
end

function TestMatcher:test_sort_all_orders_and_clears_highlights()
    -- sort_all: same order as filter("") without the fuzzy pass.
    local r = matcher.sort_all({
        { text = "Zebra", _freq_boost = 2 },
        { text = "Apple" },
        { text = "Night mode", _static_priority = 8 },
    })
    luaunit.assertEquals(r[1].text, "Zebra")
    luaunit.assertEquals(r[2].text, "Night mode")
    luaunit.assertEquals(r[3].text, "Apple")
    luaunit.assertNil(r[2]._match_indices)
end

function TestMatcher:test_bonus_text_derives_bonuses_from_original_case()
    -- bonus_text: fzy word/capital bonuses are derived from the original-case
    -- text even when the match itself runs against a pre-lowered copy.
    -- camelCase gets a capital bonus that the lowered string cannot express.
    local s_orig = matcher.score("marks", "bookmarks", "bookMarks")
    local s_lower = matcher.score("marks", "bookmarks")
    luaunit.assertTrue(s_orig ~= nil)
    luaunit.assertTrue(s_orig > s_lower)
end

function TestMatcher:test_bonus_text_length_mismatch_falls_back()
    -- Bonus indices must align with the match matrix: a haystack whose
    -- lowercase copy differs in byte length falls back to scoring the lowered
    -- copy (here 4 bytes vs 3) without crashing, indices stay consistent.
    local s = matcher.score("ix", "i\204\135x", "\195\146x") -- "i◌̇x" vs "İx"
    luaunit.assertTrue(s ~= nil)
    local r = matcher.filter("ix", { { text = "\195\146x", _lower = "i\204\135x" } })
    luaunit.assertEquals(#r, 1)
    luaunit.assertEquals(r[1]._match_indices[1], 1)
end

function TestMatcher:test_bare_non_ascii_entry_is_not_matched()
    -- Documented limitation: string.lower is ASCII-only, so a bare entry
    -- without the pre-lowered _lower cache cannot match a non-ASCII query.
    -- The palette always pre-lowers harvested entries with Utf8Proc.
    luaunit.assertNil(matcher.score("ix", "\195\146x"))
    luaunit.assertEquals(
        #matcher.filter("ночной", { { text = "Ночной режим" } }),
        0
    )
end

function TestMatcher:test_cyrillic_matches_lowered_entry()
    -- Non-ASCII queries work against pre-lowered text (palette lowers with
    -- Utf8Proc, string.lower is ASCII-only).
    local r = matcher.filter(
        "ночной",
        { { text = "Ночной режим", _lower = "ночной режим" } }
    )
    luaunit.assertEquals(#r, 1)
    luaunit.assertEquals(r[1].text, "Ночной режим")
    luaunit.assertTrue(r[1]._match_indices ~= nil)
end

function TestMatcher:test_bare_entry_falls_back_to_lower()
    -- Entries without the pre-lowered cache fall back to text:lower() (ASCII).
    local r = matcher.filter("night", { { text = "Night mode" } })
    luaunit.assertEquals(#r, 1)
end

function TestMatcher:test_score_contract()
    -- nil for non-matches, empty query scores 1.
    luaunit.assertNil(matcher.score("book", "Night mode"))
    luaunit.assertEquals(matcher.score("", "anything"), 1)
end

-- Harvest filter: which menu items count as runnable commands.
function TestMatcher:test_should_harvest_drops_radio_choices()
    -- radio choice entries ("./docsettings", "Abkhaz (ab)") are unreadable
    -- outside their parent menu — structural flag, locale-independent.
    luaunit.assertFalse(
        matcher.should_harvest(
            { radio = true, callback = function() end },
            "Document › Book metadata location",
            "./docsettings"
        )
    )
    luaunit.assertTrue(
        matcher.should_harvest({ callback = function() end }, "Document", "Book information")
    )
end

function TestMatcher:test_should_harvest_drops_extension_toggles()
    -- File-extension toggles under "Associate file extensions" read as
    -- garbage out of context; the same text elsewhere stays.
    luaunit.assertFalse(
        matcher.should_harvest(
            { callback = function() end },
            "Device › Associate file extensions",
            "fb2"
        )
    )
    luaunit.assertTrue(
        matcher.should_harvest({ callback = function() end }, "Device", "Associate file extensions")
    )
end

function TestMatcher:test_should_harvest_drops_contextual_about()
    -- In-setting "About <feature>" documentation is skipped; a bare
    -- "About" (Help, per-module) stays.
    luaunit.assertFalse(
        matcher.should_harvest(
            { callback = function() end },
            "Style tweaks (3) › Text › Text direction",
            "About text direction"
        )
    )
    luaunit.assertTrue(matcher.should_harvest({ callback = function() end }, "Help", "About"))
end

os.exit(luaunit.LuaUnit.run())
