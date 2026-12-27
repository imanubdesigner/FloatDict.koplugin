--[[--
Tests for dictionary CSS length scaling and HTML5 parsing flag:
  1. getCssPxScale scales relative to 16px using Screen:scaleBySize.
  2. scaleCssLengths converts px, pt, pc, in, cm, mm, q, rem and leaves em/%/unknown identifiers alone.
  3. scaleInlineStyleLengths scales double- and single-quoted style attributes only.
  4. getDictionaryPanelCss scales only the dictionary's own CSS when font_size is given.
  5. FloatingDictionaryPopup:makeHtmlWidget passes is_xhtml = false.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local noop = function() end
local captured_shw_opts = nil

package.loaded["device"] = {
    screen = {
        scaleBySize = function(_, n) return n * 2 end,
        getWidth = function() return 1072 end,
        getHeight = function() return 1448 end,
    },
    isTouchDevice = function() return true end,
    hasKeys = function() return false end,
}
package.loaded["ffi/blitbuffer"] = setmetatable({
    COLOR_WHITE = {},
    COLOR_BLACK = {},
    COLOR_GRAY = {},
    COLOR_LIGHT_GRAY = {},
    Color8 = function(v) return { v = v } end,
}, { __index = function() return noop end })
package.loaded["ui/font"] = { getFace = function() return {} end }
package.loaded["ui/widget/scrollhtmlwidget"] = {
    new = function(_, opts)
        captured_shw_opts = opts
        return opts
    end,
}
table.insert(package.loaders, function()
    return function() return setmetatable({}, { __index = function() return noop end }) end
end)

G_reader_settings = {
    readSetting = function() return nil end,
    saveSetting = noop,
    isTrue = function() return false end,
    nilOrTrue = function() return true end,
}

local function load(name)
    local key = "floatingdictionary." .. name
    if package.loaded[key] == nil then
        package.loaded[key] = assert(dofile(T.plugin .. "/" .. name .. ".lua"))
    end
    return package.loaded[key]
end
package.loaded["floatingdictionary._require"] = load

local C = load("modules/constants")
local Styles = load("modules/styles")
local Popup = load("modules/popup_widget")

-- With mock scaleBySize(n) = n * 2:
-- font_size = 16 -> scaleBySize(16) = 32 -> px_scale = 32 / 16 = 2.
T.check(Styles.getCssPxScale(16) == 2, "getCssPxScale(16) == 2 when scaleBySize doubles")
T.check(Styles.getCssPxScale(20) == 2.5, "getCssPxScale(20) == 2.5 when scaleBySize doubles")
T.check(Styles.getCssPxScale(nil) == 1, "getCssPxScale(nil) == 1")

local css_in = table.concat({
    ".pron { font-size: 9pt; margin: 4px 1em; padding: 0; }",
    ".box { width: 1in; border-width: 1pc; left: -2px; }",
    ".metric { height: 2.54cm; top: 25.4mm; gap: 101.6q; }",
    ".root { font-size: 1.5rem; line-height: 1.3; }",
    ".skip { content: 10ptx; width: 50%; }",
}, "\n")
local css_out = Styles.scaleCssLengths(css_in, 2)
T.check(css_out:find("font%-size: 24px", 1) ~= nil, "9pt * 4/3 * 2 = 24px")
T.check(css_out:find("margin: 8px 1em", 1) ~= nil, "4px scaled to 8px, 1em untouched")
T.check(css_out:find("width: 192px", 1) ~= nil, "1in * 96 * 2 = 192px")
T.check(css_out:find("border%-width: 32px", 1) ~= nil, "1pc * 16 * 2 = 32px")
T.check(css_out:find("left: %-4px", 1) ~= nil, "-2px scaled to -4px")
T.check(css_out:find("height: 192px", 1) ~= nil, "2.54cm = 1in = 192px at 2x")
T.check(css_out:find("top: 192px", 1) ~= nil, "25.4mm = 1in = 192px at 2x")
T.check(css_out:find("gap: 192px", 1) ~= nil, "101.6q = 1in = 192px at 2x")
T.check(css_out:find("font%-size: 48px", 1) ~= nil, "1.5rem * 16 * 2 = 48px")
T.check(css_out:find("line%-height: 1.3", 1) ~= nil, "unitless line-height untouched")
T.check(css_out:find("content: 10ptx", 1) ~= nil, "identifier suffix 10ptx untouched")
T.check(css_out:find("width: 50%%", 1) ~= nil, "percentage untouched")

local html_in = '<span style="font-size: 9pt">blorf</span> <em style=\'margin-left: 6px\'>10pt</em>'
local html_out = Styles.scaleInlineStyleLengths(html_in, 2)
T.check(html_out:find('style="font%-size: 24px"', 1) ~= nil, "double-quoted inline style scaled")
T.check(html_out:find("style='margin%-left: 12px'", 1) ~= nil, "single-quoted inline style scaled")
T.check(html_out:find(">10pt</em>", 1) ~= nil, "text body outside style untouched")

local result = {
    css = ".pron { font-size: 9pt; }",
    definition = '<span class="pron">/blorf/</span>',
}
local panel_css = Styles.getDictionaryPanelCss(result, nil, C.POPUP_STYLE_CLASSIC, 16)
T.check(panel_css:find("%.pron { font%-size: 24px; }", 1) ~= nil, "dictionary CSS scaled with font_size")
T.check(panel_css:find("border%-top: 1px solid #ddd", 1) ~= nil, "FloatDict header CSS left untouched")

Popup.makeHtmlWidget({
    html_body = "<p>blorf</p>",
    css = "",
    doc_font_size = 32,
    dialog = {},
}, 400, 300)
T.check(captured_shw_opts ~= nil and captured_shw_opts.is_xhtml == false,
    "makeHtmlWidget passes is_xhtml = false")

-- P3: extractInlineStyles moves <style> blocks out of body and scales once (no double scaling).
local body_with_style = '<STYLE type="text/css">.note { font-size: 9pt; }</STYLE>'
    .. '<p style="margin-top: 6px">hello</p><style/>.x'
    .. '<stylefoo>keep</stylefoo><style>.tag { padding: 4px; }</style>'
local cleaned, extracted = Styles.extractInlineStyles(body_with_style)
T.check(extracted ~= nil and #extracted == 2, "extractInlineStyles captures 2 style blocks")
T.check(cleaned:find("<STYLE", 1, true) == nil, "uppercase style block stripped from body")
T.check(cleaned:find("<style>", 1, true) == nil, "lowercase style block stripped from body")
T.check(cleaned:find("<stylefoo>keep</stylefoo>", 1, true) ~= nil, "non-style tag <stylefoo> preserved")

local cleaned_scaled = Styles.scaleInlineStyleLengths(cleaned, 2)
T.check(cleaned_scaled:find('style="margin%-top: 12px"', 1) ~= nil, "inline style attribute scaled once (6px -> 12px)")

local combined_css = Styles.getDictionaryPanelCss(
    { css = ".pron { font-size: 9pt; }", definition = cleaned },
    nil,
    C.POPUP_STYLE_CLASSIC,
    16,
    extracted
)
T.check(combined_css:find("%.pron { font%-size: 24px; }", 1) ~= nil, "result.css scaled once (9pt -> 24px at 2x)")
T.check(combined_css:find("%.note { font%-size: 24px; }", 1) ~= nil, "extracted <style> scaled once (9pt -> 24px at 2x)")
T.check(combined_css:find("%.tag { padding: 8px; }", 1) ~= nil, "second extracted <style> scaled once (4px -> 8px at 2x)")

-- P4: result.css and each extracted <style> block are isolated in their own <style> element.
local _, sep_count = combined_css:gsub("\n</style><style>\n", "")
T.check(sep_count == 3, "result.css + 2 inline <style> blocks get 3 separate <style> delimiters")
local escaped_css = Styles.getDictionaryPanelCss(
    { css = ".x { content: '</style>'; }", definition = "<p>x</p>" },
    nil,
    C.POPUP_STYLE_CLASSIC,
    16
)
T.check(escaped_css:find("content: '<\\/style>'", 1, true) ~= nil, "literal </ inside dictionary CSS is escaped")

-- Tightened patterns: comments, quoted strings, non-style attributes, text outside tags, and </stylex>.
local css_comments_strings = Styles.scaleCssLengths(
    '/* font-size: 9pt; */ .a::before { content: " 10pt "; } .b::after { content: \' 12px \'; } .c { margin: 4px; }',
    2
)
T.check(css_comments_strings:find("/* font-size: 9pt; */", 1, true) ~= nil, "CSS comment left untouched")
T.check(css_comments_strings:find('content: " 10pt "', 1, true) ~= nil, "double-quoted CSS string left untouched")
T.check(css_comments_strings:find("content: ' 12px '", 1, true) ~= nil, "single-quoted CSS string left untouched")
T.check(css_comments_strings:find("margin: 8px;", 1, true) ~= nil, "CSS declaration outside comment/string scaled")

local html_edge = '<p data-style="width: 10px" title="a > b" style="font-size: 9pt">style="margin: 4px"</p>'
    .. '<!-- <span style="padding: 8px">comment</span> -->'
local html_edge_out = Styles.scaleInlineStyleLengths(html_edge, 2)
T.check(html_edge_out:find('data-style="width: 10px"', 1, true) ~= nil, "data-style attribute left untouched")
T.check(html_edge_out:find('style="font-size: 24px"', 1, true) ~= nil, "real style attribute after '>' in title scaled")
T.check(html_edge_out:find('>style="margin: 4px"</p>', 1, true) ~= nil, "plain text matching style= left untouched")
T.check(html_edge_out:find('<!-- <span style="padding: 8px">comment</span> -->', 1, true) ~= nil,
    "HTML comment left untouched")

local style_close_edge, close_extracted = Styles.extractInlineStyles(
    '<style>.fake { content: "</stylex>"; } .real { font-size: 10px; }</style><p>ok</p>'
)
T.check(close_extracted ~= nil and #close_extracted == 1
    and close_extracted[1]:find("%.real { font%-size: 10px; }", 1) ~= nil,
    "extractInlineStyles ignores </stylex> and finds real </style>")
T.check(style_close_edge == "<p>ok</p>", "body cleaned after real </style>")

T.finish("test_dict_css_scaling")
