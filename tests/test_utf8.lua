--[[--
Regression tests for UTF-8-safe truncation used when building popup HTML,
Word Review definitions and saved lookup context. Lua strings are byte arrays,
so a naive string.sub(text, 1, N) can cut a CJK character in half.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local U = dofile(T.plugin .. "/modules/utils.lua")
local function is_valid_utf8(s)
    return s == U.truncateUtf8(s, #s)
end

T.case("truncateUtf8 never splits a multi-byte sequence", function()
    local samples = { "中国人", "你好世界", "a中b", "中文a", "çon", "日本語" }
    for _, s in ipairs(samples) do
        for n = 1, #s + 2 do
            local t = U.truncateUtf8(s, n)
            assert(#t <= n, "truncated length exceeds limit")
            assert(is_valid_utf8(t), "invalid UTF-8 at limit " .. n .. ": " .. string.format("%q", t))
            -- the result must be a byte prefix of the original
            assert(s:sub(1, #t) == t, "not a prefix")
        end
    end
end)

T.case("truncateUtf8 cuts a 3-byte Chinese character cleanly", function()
    local t = U.truncateUtf8("中国人", 4)
    T.eq(t, "中", "4 bytes must stop before the second 3-byte character")
    T.eq(U.truncateUtf8("中国人", 3), "中")
    T.eq(U.truncateUtf8("中国人", 2), "")
    T.eq(U.truncateUtf8("中国人", 6), "中国")
    T.eq(U.truncateUtf8("abc", 2), "ab")
    T.eq(U.truncateUtf8("abc", 99), "abc")
end)

T.case("htmlToPlainText truncation keeps valid UTF-8", function()
    local html = "<p>" .. string.rep("中文定义", 80) .. "</p>"
    for _, n in ipairs { 1, 2, 5, 6, 7, 100, 101, 300 } do
        local plain = U.htmlToPlainText(html, n)
        assert(#plain <= n, "max_chars exceeded")
        assert(is_valid_utf8(plain), "htmlToPlainText cut a UTF-8 sequence")
    end
end)

T.finish("test_utf8")
