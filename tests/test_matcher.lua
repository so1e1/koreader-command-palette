-- Tests for the matcher module. Run with luajit/lua from the project root:
--   luajit tests/test_matcher.lua

package.path = "?.lua;" .. package.path

local matcher = require("matcher")

local failures = 0
local function assert_true(cond, msg)
    if cond then
        print("ok   - " .. msg)
    else
        failures = failures + 1
        print("FAIL - " .. msg)
    end
end

local entries = {
    { text = "Toggle night mode", path = "Settings" },
    { text = "Frontlight", path = "Settings" },
    { text = "Book information", path = "Tools" },
    { text = "Toggle bookmark", path = "Reading › Navigating" },
}

-- Empty query returns everything.
assert_true(#matcher.filter("", entries, 30) == #entries, "empty query returns all entries")

-- Substring match, best first.
local r = matcher.filter("night", entries, 30)
assert_true(#r > 0 and r[1].text == "Toggle night mode", "substring match ranks direct hit first")

-- Subsequence across words: "tbm" should hit "Toggle bookmark".
r = matcher.filter("tbm", entries, 30)
local found = false
for _, e in ipairs(r) do
    if e.text == "Toggle bookmark" then
        found = true
    end
end
assert_true(found, "subsequence query matches acronym")

-- fzy semantics: a match starting earlier in the text outranks a later one.
r = matcher.filter("book", {
    { text = "X bookend" },
    { text = "Book information" },
}, 30)
assert_true(r[1].text == "Book information" and #r == 2, "earlier match start ranks first")

-- No match returns nothing.
assert_true(#matcher.filter("zzzz", entries, 30) == 0, "garbage query matches nothing")

-- Breadcrumb is NOT searchable: query must match the item text itself.
r = matcher.filter("nav", entries, 30)
assert_true(#r == 0, "breadcrumb-only matches are excluded")

-- Limit is respected.
r = matcher.filter("", entries, 2)
assert_true(#r == 2, "limit caps the result count")

-- Scoring: substring matches rank above subsequence-only ones.
r = matcher.filter("book", {
    { text = "X bookend", path = "a" },
    { text = "Book information", path = "b" },
}, 30)
assert_true(#r == 2, "both substring candidates are found")

-- fzf-like scoring: exact substring beats sparse subsequence.
assert_true(
    matcher.score("font", "Font size") > matcher.score("fnt", "Font size"),
    "exact substring scores above subsequence"
)

-- Word-boundary hit scores above mid-word hit.
assert_true(
    matcher.score("fnt", "Font size") > matcher.score("fnt", "offices ent"),
    "word-boundary subsequence scores above mid-word one"
)

-- Substring match returns consecutive byte indices into action_text.
local s, idx = matcher.score("ont", "Font size")
assert_true(
    s and idx[1] == 2 and idx[2] == 3 and idx[3] == 4,
    "substring returns consecutive indices"
)

-- Subsequence returns ascending indices.
local s2, idx2 = matcher.score("fs", "Font size")
assert_true(s2 and idx2[1] < idx2[2], "subsequence returns ascending indices")

-- filter exposes matched indices on entries.
r = matcher.filter("ont", { { text = "Font size", path = "Settings" } }, 10)
assert_true(r[1]._match_indices and r[1]._match_indices[1] == 2, "filter attaches _match_indices")

-- Frecency boost: a frequently used item outranks a better fzy match.
local boost = 4 -- large enough to flip any fzy score in this set
r = matcher.filter("book", {
    { text = "X bookend", _freq_boost = boost },
    { text = "Book information" },
}, 30)
assert_true(r[1].text == "X bookend", "frecency boost outranks fzy score")

-- Empty query: entries sort by frecency alone (zoxide-like default view).
local now = os.time()
r = matcher.filter("", {
    { text = "Rarely used", _freq_boost = matcher.boost({ c = 1, t = now - 40 * 86400 }, now) },
    { text = "Often used", _freq_boost = matcher.boost({ c = 20, t = now }, now) },
}, 30)
assert_true(r[1].text == "Often used", "empty query sorts by frecency")

-- Recency decay: same count, older last-use → smaller boost.
local fresh = matcher.boost({ c = 5, t = now }, now)
local stale = matcher.boost({ c = 5, t = now - 40 * 86400 }, now)
assert_true(fresh > stale, "recent use boosts more than stale use")

-- No usage record → no boost, nothing breaks.
assert_true(matcher.boost(nil) == 0, "nil usage record yields zero boost")

-- Static priority: default "popular" commands rank above unranked ones
-- with an empty query, at 1/10 weight.
r = matcher.filter("", {
    { text = "Obscure setting", _static_priority = 0 },
    { text = "Table of contents", _static_priority = 10 },
}, 30)
assert_true(r[1].text == "Table of contents", "static priority lifts popular commands")

-- One actual use outranks any static promotion (fresh boost > 10 * 0.1).
r = matcher.filter("", {
    { text = "Table of contents", _static_priority = 10 },
    { text = "My used command", _freq_boost = matcher.boost({ c = 1, t = now }, now) },
}, 30)
assert_true(r[1].text == "My used command", "usage history outranks static priority")

-- Demoted items ("setting: value" = -5, choice trees = -30) sink below
-- unranked ones with an empty query...
r = matcher.filter("", {
    { text = "Regular command" },
    { text = "Some setting: disabled", _static_priority = -5 },
    { text = "Translate to: Abkhaz", _static_priority = -30 },
}, 30)
assert_true(r[1].text == "Regular command", "demoted items sink below unranked")
-- ...but typing a specific query rescues them (fzy score outweighs -3.0).
r = matcher.filter("abkhaz", {
    { text = "Regular command" },
    { text = "Translate to: Abkhaz", _static_priority = -30 },
}, 30)
assert_true(r[1].text == "Translate to: Abkhaz", "typed query rescues demoted items")

if failures == 0 then
    print("all tests passed")
else
    os.exit(1)
end
