-- Tests for the matcher module. Run with luajit/lua from the project root:
--   luajit tests/test_matcher.lua

package.path = "plugins/cmdpalette.koplugin/?.lua;" .. package.path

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

if failures == 0 then
    print("all tests passed")
else
    os.exit(1)
end
