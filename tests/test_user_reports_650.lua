--[[--
Regression tests for the 4 pre-v6.5.0 user reports on dev:
  1. Master toggle ('Enable Floating Dictionary') gates Small Menu in
     reader_patches.lua (both sync and inside the 0.05s scheduled callback),
     showFloatingActionMenuForSelection(), and setPreviewEnabled(false) cleanup.
  2. Small Menu auto-suppresses on tall cards (85% / 100%) and whenever no
     position avoids overlapping both the dictionary card and selected word.
  3. Memory cleanup: FloatingDictionaryPopup:free() / onCloseWidget() release
     thumbnail, ScrollHtmlWidget/HtmlBoxWidget, and child widgets across
     repeated lookups; makeHeaderWithButtons frees replaced wrap buttons;
     keepActionMenuOnTop deduplicates UIManager._window_stack; resolveIconFile
     caches repeated SVG lookups; DictZip:close() clears its chunk cache.
  4. anki.koplugin compatibility: fake_popup exposes window_list for both single
     and cascaded lookups (fixing AnkiNote:set_word_trim nil crash), restores
     selection_snapshot for context capture, and surfaces callback errors.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local scheduled = {}
local win_stack = {}
local shown_widgets = {}
local closed_widgets = {}
local notified = {}

local UIManager = {
    _window_stack = win_stack,
    show = function(_, w)
        table.insert(shown_widgets, w)
        table.insert(win_stack, { widget = w, x = 0, y = 0 })
    end,
    close = function(_, w)
        table.insert(closed_widgets, w)
        for i = #win_stack, 1, -1 do
            if win_stack[i].widget == w then
                table.remove(win_stack, i)
            end
        end
    end,
    scheduleIn = function(_, delay, fn)
        table.insert(scheduled, { delay = delay, fn = fn })
    end,
    setDirty = function() end,
}
package.loaded["ui/uimanager"] = UIManager

local SCREEN_W, SCREEN_H = 800, 1000
package.loaded["device"] = {
    screen = {
        scaleBySize = function(_, n) return n end,
        getWidth = function() return SCREEN_W end,
        getHeight = function() return SCREEN_H end,
        getSize = function() return { w = SCREEN_W, h = SCREEN_H } end,
    },
    isTouchDevice = function() return true end,
    hasKeys = function() return false end,
}

local function widgetSize(w)
    if type(w) == "table" and type(w.getSize) == "function" then
        return w:getSize()
    end
    if type(w) == "table" and w.dimen then
        return w.dimen
    end
    return { w = 0, h = 0 }
end

local InputContainer = {}
function InputContainer:extend(o)
    o = o or {}
    setmetatable(o, self)
    self.__index = self
    return o
end
function InputContainer:new(o)
    o = o or {}
    setmetatable(o, self)
    self.__index = self
    if o.init then
        o:init()
    end
    return o
end
function InputContainer:getSize()
    return self.dimen or { w = 0, h = 0 }
end
function InputContainer:free(full)
    for _, child in ipairs(self) do
        if type(child) == "table" and type(child.free) == "function" then
            child:free(full)
        end
    end
end
package.loaded["ui/widget/container/inputcontainer"] = InputContainer
package.loaded["ui/gesturerange"] = { new = function(_, o) return o or {} end }
package.loaded["ui/geometry"] = { new = function(_, o) return o or {} end }
package.loaded["ui/size"] = {
    padding = { button = 4, default = 6, small = 4, large = 10 },
    border = { thin = 1, window = 2, default = 1 },
    line = { thin = 1 },
    margin = { default = 10 },
}
package.loaded["ffi/blitbuffer"] = {
    COLOR_WHITE = 0,
    COLOR_BLACK = 1,
    COLOR_GRAY = 2,
    COLOR_LIGHT_GRAY = 3,
    Color8 = function(v) return v end,
}
package.loaded["ui/font"] = { getFace = function(_, _, sz) return { size = sz or 20 } end }
package.loaded["ui/widget/notification"] = {
    new = function(_, o) return o or {} end,
}
package.loaded["ui/event"] = {
    new = function(_, name, ...)
        return { name = name, args = { ... } }
    end,
}
package.loaded["logger"] = { warn = function() end, dbg = function() end, info = function() end }

local text_free_count = 0
local mock_text_width = 40
package.loaded["ui/widget/textwidget"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function() return { w = mock_text_width, h = 20 } end
        o.free = function() text_free_count = text_free_count + 1 end
        return o
    end,
}

local icon_free_count = 0
package.loaded["ui/widget/iconwidget"] = {
    new = function(_, o)
        o = o or {}
        o.getSize = function() return { w = o.width or 24, h = o.height or 24 } end
        o.free = function() icon_free_count = icon_free_count + 1 end
        return o
    end,
}

local function makeContainer(kind)
    return {
        new = function(_, o)
            o = o or {}
            o._kind = kind
            if kind == "frame" then
                local csz = widgetSize(o[1])
                local b = o.bordersize or 0
                local pl = o.padding_left or o.padding or 0
                local pr = o.padding_right or o.padding or 0
                local pt = o.padding_top or o.padding or 0
                local pb = o.padding_bottom or o.padding or 0
                o.dimen = { x = 0, y = 0, w = csz.w + 2 * b + pl + pr, h = csz.h + 2 * b + pt + pb }
                o.getSize = function() return o.dimen end
            elseif kind == "center" then
                o.getSize = function() return o.dimen or { w = 0, h = 0 } end
            elseif kind == "hgroup" then
                o.getSize = function()
                    local sw, mh = 0, 0
                    for _, c in ipairs(o) do
                        local sz = widgetSize(c)
                        sw = sw + (sz.w or 0)
                        if (sz.h or 0) > mh then mh = sz.h or 0 end
                    end
                    return { w = sw, h = mh }
                end
            elseif kind == "vgroup" then
                o.getSize = function()
                    local mw, sh = 0, 0
                    for _, c in ipairs(o) do
                        local sz = widgetSize(c)
                        if (sz.w or 0) > mw then mw = sz.w or 0 end
                        sh = sh + (sz.h or 0)
                    end
                    return { w = mw, h = sh }
                end
            elseif kind == "hspan" then
                o.getSize = function() return { w = o.width or 0, h = 0 } end
            elseif kind == "vspan" then
                o.getSize = function() return { w = 0, h = o.width or 0 } end
            elseif kind == "line" then
                o.getSize = function() return { w = (o.dimen and o.dimen.w) or 0, h = (o.dimen and o.dimen.h) or 0 } end
            end
            o.free = function(self_w, full)
                for _, c in ipairs(self_w) do
                    if type(c) == "table" and type(c.free) == "function" then
                        c:free(full)
                    end
                end
            end
            return o
        end,
    }
end
package.loaded["ui/widget/container/centercontainer"] = makeContainer("center")
package.loaded["ui/widget/container/framecontainer"] = makeContainer("frame")
package.loaded["ui/widget/horizontalgroup"] = makeContainer("hgroup")
package.loaded["ui/widget/verticalgroup"] = makeContainer("vgroup")
package.loaded["ui/widget/horizontalspan"] = makeContainer("hspan")
package.loaded["ui/widget/verticalspan"] = makeContainer("vspan")
package.loaded["ui/widget/linewidget"] = makeContainer("line")

local open_docs = 0
local open_bbs = 0
local shw_free_count = 0
package.loaded["ui/widget/scrollhtmlwidget"] = {
    new = function(_, o)
        o = o or {}
        open_docs = open_docs + 1
        open_bbs = open_bbs + 1
        local doc = {
            close = function(self_d)
                if not self_d._closed then
                    self_d._closed = true
                    open_docs = open_docs - 1
                end
            end,
        }
        local bb = {
            free = function(self_b)
                if not self_b._freed then
                    self_b._freed = true
                    open_bbs = open_bbs - 1
                end
            end,
        }
        local box = {
            document = doc,
            bb = bb,
            free = function(self_box)
                if self_box.bb then
                    self_box.bb:free()
                    self_box.bb = nil
                end
                if self_box.document then
                    self_box.document:close()
                    self_box.document = nil
                end
            end,
        }
        o.htmlbox_widget = box
        o.getSize = function() return { w = o.width or 0, h = o.height or 0 } end
        o.getSinglePageHeight = function() return nil end
        o.free = function()
            shw_free_count = shw_free_count + 1
            box:free()
        end
        return o
    end,
}

local noop = function() end
local proxy_mt = { __index = function() return noop end }
table.insert(package.loaders, function()
    return function() return setmetatable({}, proxy_mt) end
end)

local settings = {}
G_reader_settings = {
    readSetting = function(_, k) return settings[k] end,
    saveSetting = function(_, k, v) settings[k] = v end,
    isTrue = function(_, k) return settings[k] == true end,
    nilOrTrue = function(_, k) return settings[k] ~= false end,
}

local PLUGIN_DIR = T.plugin .. "/"
local function requireLocal(name)
    local key = "floatingdictionary." .. name
    if package.loaded[key] == nil then
        package.loaded[key] = assert(dofile(PLUGIN_DIR .. name .. ".lua"))
    end
    return package.loaded[key]
end
package.loaded["floatingdictionary._require"] = requireLocal

local C = requireLocal("modules/constants")
local Styles = requireLocal("modules/styles")
Styles.getDocFontFamily = function() return "serif" end
Styles.getDocFontFace = function() return { size = 20 }, false end
local ButtonWidgets = requireLocal("modules/button_widgets")
local OverlayWidgets = requireLocal("modules/overlay_widgets")
local Popup = requireLocal("modules/popup_widget")
local ExternalPlugins = requireLocal("modules/external_plugins")
local Actions = requireLocal("modules/actions")
local Appearance = requireLocal("modules/appearance_settings")
local Preview = requireLocal("modules/preview")
local ReaderPatches = requireLocal("modules/reader_patches")

local function makePlugin()
    local P = {}
    P.__index = P
    ExternalPlugins.attach(P)
    Appearance.attach(P)
    Actions.attach(P)
    Preview.attach(P)
    ReaderPatches.attach(P)
    return setmetatable({
        ui = {
            dictionary = { showDict = noop },
            handleEvent = noop,
        },
        popup_stack = {},
        cascade_history = {},
        notify = function(_, msg) table.insert(notified, msg) end,
        getActionById = function(_, id)
            return C.ACTION_BY_ID[id] or C.SMALL_MENU_ACTION_BY_ID[id]
        end,
        getSmallMenuButtonIds = function()
            return { C.ACTION_HIGHLIGHT, C.SMALL_MENU_ACTION_ADD_NOTE, C.ACTION_VOCABULARY }
        end,
        getSmallMenuCustomLabel = function() return nil end,
        getDictionaryRankMap = function() return nil end,
        maybeAutoSaveLookup = noop,
        showPreview = noop,
    }, P)
end

-- ============================================================================
-- 1. Master toggle gates Small Menu
-- ============================================================================
do
    settings = {}
    scheduled = {}
    local plugin = makePlugin()
    local menu_calls = 0
    local orig_show_menu = plugin.showFloatingActionMenuForSelection
    plugin.showFloatingActionMenuForSelection = function(self_p, ...)
        menu_calls = menu_calls + 1
        return orig_show_menu(self_p, ...)
    end
    plugin:patchDictionary()

    -- Master toggle OFF at showDict time: never schedules small menu.
    plugin:setPreviewEnabled(false)
    plugin:setSmallMenuEnabled(true)
    plugin.ui.dictionary:showDict("word", { { word = "word", dict = "D", definition = "def" } })
    for _, t in ipairs(scheduled) do t.fn() end
    T.check(menu_calls == 0 and #scheduled == 0,
        "master toggle OFF prevents scheduling small menu in showDict")

    -- Direct call to showFloatingActionMenuForSelection also respects master toggle.
    T.check(plugin:showFloatingActionMenuForSelection(plugin.ui.dictionary, "word", nil, nil, nil) == false,
        "showFloatingActionMenuForSelection returns false when master toggle is OFF")
    T.check(plugin.action_menu_popup == nil,
        "action_menu_popup remains nil when master toggle is OFF")

    -- Toggling master OFF during the 0.05s delay cancels the scheduled small menu.
    scheduled = {}
    menu_calls = 0
    plugin:setPreviewEnabled(true)
    plugin:setCardHeightRatio(0.38)
    plugin.ui.dictionary:showDict("word", { { word = "word", dict = "D", definition = "def" } })
    T.check(#scheduled == 1, "master toggle ON schedules small menu")
    plugin:setPreviewEnabled(false)
    for _, t in ipairs(scheduled) do t.fn() end
    T.check(menu_calls == 0, "turning master toggle OFF before timer fires cancels small menu")

    -- setPreviewEnabled(false) closes any already-open action menu and cards.
    local closed_menu, closed_cards = 0, 0
    plugin.closeActionMenu = function() closed_menu = closed_menu + 1 end
    plugin.closeAllCards = function() closed_cards = closed_cards + 1 end
    plugin:setPreviewEnabled(false)
    T.check(closed_menu == 1 and closed_cards == 1,
        "setPreviewEnabled(false) closes open action menu and cards")
end

-- ============================================================================
-- 2. Small Menu overlap suppression on tall cards (85% / 100%)
-- ============================================================================
do
    settings = {}
    local function buildMenu(dict_popup, boxes, actions)
        return OverlayWidgets.FloatingActionMenu:new({
            actions = actions or {
                { text = "Highlight", callback = noop },
                { text = "Add Note", callback = noop },
                { text = "Save", callback = noop },
            },
            boxes = boxes,
            anchor_top = false,
            border_thickness = 1,
            border_color = 1,
            plugin = {
                current_popup = dict_popup,
                getPopupBorderThickness = function() return 1 end,
                getPopupBorderColor = function() return 1 end,
                getPopupFontSize = function() return 20 end,
            },
        })
    end

    -- 85% card: suppressed even when word is near center.
    local m85 = buildMenu(
        { card_y = 150, height = 850 },
        { { x = 100, y = 480, w = 80, h = 30 } }
    )
    T.check(m85.suppressed == true and m85.card == nil and m85[1] == nil,
        "small menu suppressed on 85% tall card")

    -- 100% card: suppressed.
    local m100 = buildMenu(
        { card_y = 0, height = 1000 },
        { { x = 100, y = 480, w = 80, h = 30 } }
    )
    T.check(m100.suppressed == true and m100.card == nil and m100[1] == nil,
        "small menu suppressed on 100% tall card")

    -- Mid-screen 72% card leaving only ~130px top and ~130px bottom for a 3-row menu (~140px).
    local m_tight = buildMenu(
        { card_y = 140, height = 720 },
        { { x = 100, y = 480, w = 80, h = 30 } }
    )
    T.check(m_tight.suppressed == true,
        "small menu suppressed when neither top nor bottom strip fits without overlapping dict card")

    -- No selection boxes + 85% card: suppressed.
    local m_nobox = buildMenu({ card_y = 150, height = 850 }, nil)
    T.check(m_nobox.suppressed == true,
        "small menu suppressed on 85% card even without selection boxes")

    -- onShow/onCloseWidget safe no-ops on suppressed menu.
    local ok_lifecycle = pcall(function()
        m85:onShow()
        m85:onCloseWidget()
    end)
    T.check(ok_lifecycle, "suppressed FloatingActionMenu handles onShow/onCloseWidget safely")

    -- showFloatingActionMenuForSelection returns false and does not store a suppressed popup.
    local plugin = makePlugin()
    plugin:setPreviewEnabled(true)
    plugin:setSmallMenuEnabled(true)
    plugin:setCardHeightRatio(0.50)
    plugin.current_popup = { card_y = 150, height = 850 }
    local shown = plugin:showFloatingActionMenuForSelection(
        plugin.ui.dictionary, "word", { { x = 100, y = 480, w = 80, h = 30 } }, nil, nil)
    T.check(shown == false and plugin.action_menu_popup == nil,
        "showFloatingActionMenuForSelection refuses suppressed menu")

    -- isSmallMenuEnabled still forces off at >= 60% (including 85% and 100%).
    plugin:setCardHeightRatio(0.85)
    T.check(plugin:isSmallMenuEnabled() == false, "isSmallMenuEnabled is false at 85%")
    plugin:setCardHeightRatio(1.00)
    T.check(plugin:isSmallMenuEnabled() == false, "isSmallMenuEnabled is false at 100%")
end

-- ============================================================================
-- 3. Memory leak cleanup & bounded caches across repeated lookups
-- ============================================================================
do
    open_docs, open_bbs, shw_free_count, text_free_count, icon_free_count = 0, 0, 0, 0, 0
    local thumb_bb_frees = 0
    local thumb_widget_frees = 0
    for i = 1, 50 do
        local bb = {
            free = function(self_b)
                if not self_b._freed then
                    self_b._freed = true
                    thumb_bb_frees = thumb_bb_frees + 1
                end
            end,
        }
        local tw = {
            getSize = function() return { w = 100, h = 60 } end,
            free = function(self_t)
                if not self_t._freed then
                    self_t._freed = true
                    thumb_widget_frees = thumb_widget_frees + 1
                end
            end,
        }
        local p = Popup:new({
            style_id = C.POPUP_STYLE_CLASSIC,
            html_body = "<p>Definition " .. i .. "</p>",
            header_word = "Word" .. i,
            thumbnail_widget = tw,
            thumbnail_bb = bb,
            actions = {
                { spec = { icon = "appbar.search" }, callback = noop },
                { spec = { text = "Note" }, callback = noop },
            },
            anchor_top = false,
            popup_position_mode = C.POPUP_POSITION_BOTTOM,
        })
        p:onCloseWidget()
        T.check(p.htmlwidget == nil and p.thumbnail_bb == nil and p.thumbnail_widget == nil,
            "popup " .. i .. " clears htmlwidget and thumbnail refs on close")
    end
    T.check(open_docs == 0, "all 50 MuPDF documents closed (open_docs=" .. open_docs .. ")")
    T.check(open_bbs == 0, "all 50 HtmlBox Blitbuffers freed (open_bbs=" .. open_bbs .. ")")
    T.check(shw_free_count >= 50, "ScrollHtmlWidget:free called for all 50 popups")
    T.check(thumb_bb_frees == 50 and thumb_widget_frees == 50,
        "all 50 thumbnail widgets and Blitbuffers freed exactly once")
    T.check(text_free_count > 0 and icon_free_count > 0,
        "child TextWidget and IconWidget freed via InputContainer.free")

    -- freeHtmlWidget falls back to htmlbox_widget:free() when wrapper lacks child traversal.
    local fallback_freed = 0
    local stub_hw = {
        free = noop,
        htmlbox_widget = {
            document = {},
            bb = {},
            free = function(self_b)
                fallback_freed = fallback_freed + 1
                self_b.document = nil
                self_b.bb = nil
            end,
        },
    }
    Popup.freeHtmlWidget({}, stub_hw)
    T.check(fallback_freed == 1, "freeHtmlWidget frees uncollected htmlbox_widget fallback")

    -- Kobo Compact wrap replaces first/last PreviewButtons and frees discarded instances.
    mock_text_width = 160
    local before_text_frees = text_free_count
    local before_icon_frees = icon_free_count
    local wrap_popup = Popup:new({
        style_id = C.POPUP_STYLE_KOBO_COMPACT,
        html_body = "<p>Def</p>",
        header_word = "LongHeaderWord",
        actions = {
            { spec = { icon = "appbar.search" }, callback = noop },
            { spec = { text = "Wikipedia" }, callback = noop },
            { spec = { text = "Translate" }, callback = noop },
            { spec = { text = "Highlight" }, callback = noop },
            { id = C.ACTION_CLOSE_POPUP, spec = { icon = "close" }, callback = noop },
        },
        anchor_top = false,
    })
    T.check((icon_free_count - before_icon_frees) >= 1 and (text_free_count - before_text_frees) >= 1,
        "Kobo Compact row-2 wrap frees replaced first and last PreviewButtons")
    wrap_popup:onCloseWidget()
    mock_text_width = 40

    -- keepActionMenuOnTop deduplicates UIManager._window_stack across repeated Prev/Next.
    for i = #win_stack, 1, -1 do win_stack[i] = nil end
    local plugin = makePlugin()
    local menu_stub = { id = "action_menu" }
    plugin.action_menu_popup = menu_stub
    for _ = 1, 10 do
        plugin:keepActionMenuOnTop()
    end
    local count_in_stack = 0
    for _, entry in ipairs(win_stack) do
        if entry.widget == menu_stub then count_in_stack = count_in_stack + 1 end
    end
    T.check(count_in_stack == 1,
        "keepActionMenuOnTop keeps single action menu entry in window stack (got " .. count_in_stack .. ")")

    -- resolveIconFile caches repeated SVG lookups without re-opening disk file.
    local tmp_dir = "/tmp/floatdict_test_ur650_" .. tostring(os.time())
    local mkdir_rc = os.execute('mkdir -p "' .. tmp_dir .. '/cache/floatdict-svg"')
    assert(mkdir_rc == 0 or mkdir_rc == true)
    package.loaded["datastorage"] = { getDataDir = function() return tmp_dir end }
    local svg_path = tmp_dir .. "/sample.svg"
    local fh = assert(io.open(svg_path, "wb"))
    fh:write('<svg><path stroke="currentColor"/></svg>')
    fh:close()
    local orig_io_open = io.open
    local read_opens = 0
    io.open = function(path, mode)
        if path == svg_path and mode == "rb" then
            read_opens = read_opens + 1
        end
        return orig_io_open(path, mode)
    end
    local p1 = ButtonWidgets.resolveIconFile(svg_path)
    local p2 = ButtonWidgets.resolveIconFile(svg_path)
    local p3 = ButtonWidgets.resolveIconFile(svg_path)
    io.open = orig_io_open
    T.check(p1 == p2 and p2 == p3 and read_opens == 1,
        "resolveIconFile caches SVG lookup after first read (opens=" .. read_opens .. ")")
    T.rmrf(tmp_dir)

    -- DictZip:close() clears cached decompressed chunks.
    local DictZip = requireLocal("dictzip")
    local dz_file = "/tmp/floatdict_test_dz650_" .. tostring(os.time())
    local dz_mkdir_rc = os.execute('mkdir -p "' .. dz_file .. '"')
    assert(dz_mkdir_rc == 0 or dz_mkdir_rc == true)
    local dz_path = dz_file .. "/t.dict.dz"
    -- Build minimal valid dictzip file using python3 zlib.
    local cmd = string.format([[python3 -c '
import struct, zlib
data = b"hello world"
comp = zlib.compressobj(6, zlib.DEFLATED, -15)
chunk = comp.compress(data) + comp.flush(zlib.Z_FULL_FLUSH)
ra = struct.pack("<2sHHHHH", b"RA", 6, 1, 64, 1, len(chunk))
hdr = struct.pack("<4sIBBH", b"\x1f\x8b\x08\x04", 0, 0, 0, len(ra)) + ra
open(%q, "wb").write(hdr + chunk)
']], dz_path)
    local dz_rc = os.execute(cmd)
    local dz_ok = dz_rc == 0 or dz_rc == true
    T.check(dz_ok, "dictzip fixture generated")
    if dz_ok then
        local dz = assert(DictZip.open(dz_path))
        T.check(dz:read(0, 5) == "hello", "dictzip reads chunk")
        T.check(dz.cache_count == 1, "dictzip caches chunk after read")
        dz:close()
        T.check(dz.cache_count == 0 and next(dz.cache) == nil,
            "DictZip:close() clears decompressed chunk cache")
    end
    T.rmrf(dz_file)
end

-- ============================================================================
-- 4. anki.koplugin compatibility (window_list + selection restore + error notify)
-- ============================================================================
do
    -- Mirror Ajatt-Tools/anki.koplugin's AnkiNote:set_word_trim() verbatim.
    local function ankiSetWordTrim(note)
        local list = note.popup_dict.window_list
        if #list == 1 then
            return
        end
        local orig, last = list[1].word, list[#list].word
        local s_idx, e_idx = orig:find(last, 1, true)
        if not s_idx then
            note.contextual_lookup = false
        else
            note.word_trim = { before = orig:sub(1, s_idx - 1), after = orig:sub(e_idx + 1, #orig) }
        end
    end

    local captured_popup
    local hl = { selected_text = nil }
    local snapshot = { highlight = hl, selected_text = { text = "ephemeral", pos0 = "p0", pos1 = "p1" } }
    local plugin = makePlugin()
    plugin.isShowExternalButtonsEnabled = function() return true end
    plugin.isAssistantButtonId = function() return false end
    plugin.selection_snapshot = snapshot
    plugin.ui = {
        highlight = hl,
        dictionary = {
            _dict_buttons = {
                add_to_anki = {
                    id = "add_to_anki",
                    text = "Add to Anki",
                    callback = function(dp)
                        captured_popup = dp
                        local note = {
                            popup_dict = dp,
                            selected_dict = dp.results[dp.dict_index],
                            contextual_lookup = dp.ui.highlight.selected_text ~= nil,
                            word_trim = { before = "", after = "" },
                        }
                        ankiSetWordTrim(note)
                        T.check(note.contextual_lookup == true,
                            "AnkiNote keeps contextual_lookup=true after snapshot restore")
                        T.check(note.selected_dict.definition == "<p>short-lived</p>",
                            "AnkiNote reads results[dict_index].definition")
                    end,
                },
            },
        },
        handleEvent = noop,
    }

    local res = {
        word = "ephemeral",
        dict = "Oxford",
        definition = "<p>short-lived</p>",
        is_html = true,
        ifo_lang = { lang_in = "en", lang_out = "en" },
    }
    local specs = plugin:discoverExternalButtons(plugin.ui.dictionary, "ephemeral", res, 1, { res }, nil, nil)
    T.check(#specs == 1 and specs[1].id == "add_to_anki", "add_to_anki discovered")
    plugin:runExternalButtonCallback(plugin.ui.dictionary, specs[1], false, true, { notify_on_error = true })
    T.check(captured_popup ~= nil
        and type(captured_popup.window_list) == "table"
        and #captured_popup.window_list == 1
        and captured_popup.window_list[1] == captured_popup,
        "single lookup sets fake_popup.window_list = { fake_popup }")

    -- Cascade lookup (広大な -> 広大) populates ordered window_list for set_word_trim().
    plugin.cascade_history = { { word = "広大な" }, { word = "広大" } }
    local cascade_res = { word = "広大", dict = "JMdict", definition = "vast", is_html = false }
    local cspecs = plugin:discoverExternalButtons(
        plugin.ui.dictionary, "広大", cascade_res, 1, { cascade_res }, nil, nil)
    local cascade_note = { popup_dict = nil, contextual_lookup = true, word_trim = { before = "", after = "" } }
    plugin.ui.dictionary._dict_buttons.add_to_anki.callback = function(dp)
        cascade_note.popup_dict = dp
        ankiSetWordTrim(cascade_note)
    end
    plugin:runExternalButtonCallback(plugin.ui.dictionary, cspecs[1], false, true, { notify_on_error = true })
    T.check(#cascade_note.popup_dict.window_list == 2
        and cascade_note.popup_dict.window_list[1].word == "広大な"
        and cascade_note.popup_dict.window_list[2].word == "広大"
        and cascade_note.word_trim.after == "な",
        "cascade lookup populates window_list so AnkiNote trims suffix correctly")

    -- Callback error notifies user when notify_on_error = true.
    notified = {}
    plugin:runExternalButtonCallback(plugin.ui.dictionary, {
        id = "broken_ext",
        callback = function() error("boom") end,
    }, false, true, { notify_on_error = true })
    T.check(#notified == 1, "external button error surfaces notification instead of failing silently")
end

-- ============================================================================
-- 5. Residual highlight clear & e-ink refresh guarantees
-- ============================================================================
do
    local CardRenderer = requireLocal("modules/card_renderer")
    local orig_setDirty = UIManager.setDirty
    local orig_defaults = G_defaults
    local dirty_calls = {}
    UIManager.setDirty = function(_, target, mode)
        table.insert(dirty_calls, { target = target, mode = mode })
    end

    local reader_dialog = { tag = "reader_ui" }
    local plugin = makePlugin()
    plugin.ui = {
        dialog = reader_dialog,
        dictionary = { dialog = reader_dialog },
        handleEvent = noop,
    }

    -- 5a. Delayed clear with hold_pos == nil (clear() returns nil) forces setDirty(dialog, "ui")
    G_defaults = {
        readSetting = function(_, k)
            if k == "DELAY_CLEAR_HIGHLIGHT_S" then return 0.5 end
        end,
    }
    local clear_calls = 0
    local hl_nil_hold = {
        dialog = reader_dialog,
        clear_id = nil,
        getClearId = function(self)
            self.clear_id = "cid-1"
            return self.clear_id
        end,
        clear = function(self, cid)
            if cid and cid ~= self.clear_id then return end
            self.clear_id = nil
            clear_calls = clear_calls + 1
            return nil -- simulates KOReader ReaderHighlight:clear() when hold_pos == nil
        end,
    }
    scheduled = {}
    dirty_calls = {}
    CardRenderer.clearSession(plugin, nil, hl_nil_hold)
    T.check(#scheduled == 1 and scheduled[1].delay == 0.5,
        "CardRenderer.clearSession forwards ui_highlight and schedules delayed clear")
    scheduled[1].fn()
    T.check(clear_calls == 1 and #dirty_calls == 1
        and dirty_calls[1].target == reader_dialog and dirty_calls[1].mode == "ui",
        "Delayed highlight:clear() returning nil forces UIManager:setDirty(dialog, 'ui')")

    -- 5b. Delayed clear with hold_pos ~= nil (clear() returns true) does NOT duplicate setDirty
    local hl_active_hold = {
        dialog = reader_dialog,
        clear_id = nil,
        getClearId = function(self)
            self.clear_id = "cid-2"
            return self.clear_id
        end,
        clear = function(self, cid)
            if cid and cid ~= self.clear_id then return end
            self.clear_id = nil
            return true -- simulates KOReader ReaderHighlight:clear() already calling setDirty
        end,
    }
    scheduled = {}
    dirty_calls = {}
    plugin:scheduleClearOriginalHighlight(nil, hl_active_hold)
    scheduled[1].fn()
    T.check(#dirty_calls == 0,
        "Delayed highlight:clear() returning true does not double-dirty UIManager")

    -- 5c. Stale timer when a new selection invalidated clear_id skips clear and setDirty
    local stale_clears = 0
    local hl_stale = {
        dialog = reader_dialog,
        clear_id = nil,
        getClearId = function(self)
            self.clear_id = "cid-old"
            return self.clear_id
        end,
        clear = function()
            stale_clears = stale_clears + 1
            return nil
        end,
    }
    scheduled = {}
    dirty_calls = {}
    plugin:scheduleClearOriginalHighlight(nil, hl_stale)
    hl_stale.clear_id = nil -- invalidated by a newer selection
    scheduled[1].fn()
    T.check(stale_clears == 0 and #dirty_calls == 0,
        "Stale highlight clear timer aborts cleanly without clearing or dirtying")

    -- 5d. Synchronous path (delay == 0) forces setDirty when clear() returns nil
    G_defaults = { readSetting = function() return 0 end }
    dirty_calls = {}
    clear_calls = 0
    plugin:scheduleClearOriginalHighlight(nil, hl_nil_hold)
    T.check(clear_calls == 1 and #dirty_calls == 1
        and dirty_calls[1].target == reader_dialog and dirty_calls[1].mode == "ui",
        "Synchronous highlight:clear() returning nil forces UIManager:setDirty(dialog, 'ui')")

    -- 5e. Dictionary / Small Menu -> Translate bridge preserves dict_close_callback
    local captured_bridge
    local close_cb = function() end
    plugin.isFloatingTranslateEnabled = function() return true end
    plugin.translateText = function(self)
        captured_bridge = self._pending_bridge_ctx
        return true
    end
    plugin.closeAllCards = noop
    package.loaded["ui/network/manager"] = { runWhenOnline = function(_, fn) fn() end }
    plugin:runAction(C.ACTION_TRANSLATE, plugin.ui.dictionary, "word", close_cb)
    T.check(captured_bridge ~= nil and captured_bridge.close_callback == close_cb,
        "runAction(ACTION_TRANSLATE) preserves dict_close_callback in _pending_bridge_ctx")
    captured_bridge = nil
    plugin:runSmallMenuAction(C.ACTION_TRANSLATE, plugin.ui.dictionary, "word", "word", close_cb)
    T.check(captured_bridge ~= nil and captured_bridge.close_callback == close_cb,
        "runSmallMenuAction(ACTION_TRANSLATE) preserves dict_close_callback in _pending_bridge_ctx")

    -- 5f. animation.lua partial-region wipe preserves refreshes outside card region
    local anim_refreshes = {}
    local anim_ui = {
        _window_stack = {
            {
                widget = {
                    paintTo = noop,
                },
                x = 0,
                y = 0,
            },
        },
        _dirty = {},
        _refresh_func_stack = {},
        _refresh_stack = {
            -- Inside card region (0, 600, 800, 400): already repainted by wipe
            { mode = "partial", region = { x = 20, y = 620, w = 200, h = 100 } },
            -- Outside card region (reader highlight at y = 120): must be kept!
            { mode = "ui", region = { x = 50, y = 120, w = 180, h = 30 } },
        },
        _refresh = noop,
        yieldToEPDC = noop,
    }
    local fake_screen = package.loaded["device"].screen
    local fake_bb = {
        getWidth = function() return 800 end,
        getHeight = function() return 1000 end,
        getType = function() return 1 end,
        blitFrom = noop,
        copy = function(self) return self end,
        free = noop,
    }
    fake_screen.bb = fake_bb
    fake_screen.swipe_animations = true
    fake_screen.swipe_forward = true
    fake_screen.saved_bb = fake_bb
    fake_screen.saved_region = { x = 0, y = 600, w = 800, h = 400 }
    fake_screen.refreshUI = noop
    fake_screen.beforePaint = noop
    fake_screen.afterPaint = noop
    local refresh_methods = {
        ui = function(_, x, y, w, h)
            table.insert(anim_refreshes, { mode = "ui", x = x, y = y, w = w, h = h })
        end,
        partial = function(_, x, y, w, h)
            table.insert(anim_refreshes, { mode = "partial", x = x, y = y, w = w, h = h })
        end,
        full = function(_, x, y, w, h)
            table.insert(anim_refreshes, { mode = "full", x = x, y = y, w = w, h = h })
        end,
    }
    package.loaded["userpatch"] = {
        getUpValue = function(_, name)
            if name == "refresh_methods" then return refresh_methods end
            if name == "update_dither" then return function(d) return d end end
        end,
    }
    package.loaded["dbg"] = { v = noop }
    UIManager._floatingdictionary_repaint_patched = nil
    UIManager._repaint = noop
    package.loaded["floatingdictionary.modules/animation"] = nil
    requireLocal("modules/animation")
    UIManager._repaint(anim_ui)
    T.check(#anim_refreshes == 1 and anim_refreshes[1].mode == "ui" and anim_refreshes[1].y == 120,
        "animation.lua partial wipe preserves refreshes outside animated card region (got " .. #anim_refreshes .. ")")

    UIManager.setDirty = orig_setDirty
    G_defaults = orig_defaults
end

-- ============================================================================
-- 6. uanitasuanitatum fixes: runAction highlight lifecycle & vararg onLookupWord
-- ============================================================================
do
    local p = makePlugin()
    local closed_all = 0
    local closed_menu = 0
    local saved_word = nil
    local cleared_hl = 0
    local close_cb_calls = 0
    local opened_vocab = 0
    local opened_settings = 0

    p.closeAllCards = function() closed_all = closed_all + 1 end
    p.closeActionMenu = function() closed_menu = closed_menu + 1 end
    p.addSelectionToWordReview = function(_, w) saved_word = w; return true end
    p.scheduleClearOriginalHighlight = function() cleared_hl = cleared_hl + 1 end
    p.openVocabBuilder = function() opened_vocab = opened_vocab + 1; return true end
    p.onFloatDictOpenMenu = function() opened_settings = opened_settings + 1; return true end

    local dict_stub = { highlight = { clear = function() return true end } }
    local close_cb = function() close_cb_calls = close_cb_calls + 1 end

    -- ACTION_VOCABULARY keeps the card open and closes Small Menu so it never floats behind "Vocabulary exists"
    p:runAction(C.ACTION_VOCABULARY, dict_stub, "ephemeral", close_cb, "short-lived")
    T.check(saved_word == "ephemeral" and closed_all == 0 and closed_menu == 1,
        "runAction(ACTION_VOCABULARY) keeps dictionary card open and closes Small Menu")

    -- ACTION_OPEN_VOCAB closes card and clears original highlight
    p:runAction(C.ACTION_OPEN_VOCAB, dict_stub, "ephemeral", close_cb)
    T.check(closed_all == 1 and cleared_hl == 1 and close_cb_calls == 1 and opened_vocab == 1,
        "runAction(ACTION_OPEN_VOCAB) clears original highlight and invokes dict_close_callback")

    -- ACTION_SETTINGS closes card and clears original highlight
    p:runAction(C.ACTION_SETTINGS, dict_stub, "ephemeral", close_cb)
    T.check(closed_all == 2 and cleared_hl == 2 and close_cb_calls == 2 and opened_settings == 1,
        "runAction(ACTION_SETTINGS) clears original highlight and invokes dict_close_callback")

    -- keepActionMenuOnTop closes Small Menu if rebuilt/swiped dictionary card now overlaps it
    local p_ov = makePlugin()
    local ov_closed = 0
    p_ov.closeActionMenu = function(self_p)
        ov_closed = ov_closed + 1
        self_p.action_menu_popup = nil
    end
    p_ov.action_menu_popup = { card = { dimen = { x = 100, y = 300, w = 140, h = 150 } } }
    p_ov.current_popup = { card_y = 400, height = 350 } -- overlaps y=400..450
    p_ov:keepActionMenuOnTop()
    T.check(ov_closed == 1 and p_ov.action_menu_popup == nil,
        "keepActionMenuOnTop closes Small Menu when rebuilt dictionary card overlaps it")

    -- Non-overlapping Small Menu stays open and moves to top
    p_ov.action_menu_popup = { card = { dimen = { x = 100, y = 100, w = 140, h = 150 } } }
    p_ov.current_popup = { card_y = 400, height = 350 } -- no overlap (100..250 vs 400..750)
    p_ov:keepActionMenuOnTop()
    T.check(ov_closed == 1 and p_ov.action_menu_popup ~= nil,
        "keepActionMenuOnTop preserves Small Menu when dictionary card does not overlap it")

    -- Cascade step dismisses root Small Menu so it never overlaps the cascaded card
    local p_cas = makePlugin()
    p_cas.showPreview = nil
    local cas_closed = 0
    p_cas.closeActionMenu = function(self_p)
        cas_closed = cas_closed + 1
        self_p.action_menu_popup = nil
    end
    p_cas.renderCascadeFrame = function() return true end
    p_cas.cascade_history = { { word = "root", results = { { word = "root", definition = "r" } } } }
    p_cas.popup_stack = {}
    p_cas.action_menu_popup = { id = "root_small_menu" }
    p_cas.pending_cascade_step = true
    p_cas:showPreview({}, "child", { { word = "child", definition = "c" } }, nil, nil, nil)
    T.check(cas_closed == 1 and p_cas.action_menu_popup == nil,
        "showPreview dismisses root Small Menu when entering a cascade step")

    -- lookupSelectedWord handles vararg-wrapped onLookupWord (e.g. xray.koplugin wrapper)
    local captured_args = nil
    local hl_stub = { _is_highlight = true }
    p.ui = { highlight = hl_stub }
    local wrapped_dict = {
        onLookupWord = function(_self, ...)
            captured_args = { n = select("#", ...), ... }
        end,
    }
    p:lookupSelectedWord(wrapped_dict, "character")
    T.check(captured_args ~= nil
        and captured_args[1] == "character"
        and captured_args[2] == false
        and captured_args[3] == nil
        and captured_args[4] == hl_stub,
        "lookupSelectedWord uses 6-arg signature for vararg-wrapped onLookupWord (highlight stays arg 4, not boxes)")
end

-- ============================================================================
-- 7. End-to-end Save / Small Menu highlight cleanup (#0036)
-- ============================================================================
do
    local CardRenderer = requireLocal("modules/card_renderer")
    local orig_createPopup = CardRenderer.createPopup

    -- 7a. Classic / Kobo / Kobo Compact: tapping Save through onActionButton keeps
    -- the dictionary card open, leaves popup_stack intact, and dismissing the card
    -- afterwards clears the highlight cleanly.
    for _, style_id in ipairs({ C.POPUP_STYLE_CLASSIC, C.POPUP_STYLE_KOBO, C.POPUP_STYLE_KOBO_COMPACT }) do
        local p = makePlugin()
        p.showPreview = nil -- use real Preview:showPreview
        local created_popup
        local cleared_hl = 0
        local saved_word, saved_def = nil, nil
        local close_cb_calls = 0

        p.getPopupStyle = function() return style_id end
        p.isMinimalModeEnabled = function() return false end
        p.getVisibleActions = function()
            return {
                { id = C.ACTION_VOCABULARY, label = "Save for review", short_label = "Save" },
                { id = C.ACTION_CLOSE_POPUP, label = "Close", short_label = "Close" },
            }
        end
        p.getActionIconSpec = function(_, id) return { text = id } end
        p.getActionCustomLabel = function() return nil end
        p.getFontFamilyOverride = function() return nil end
        p.getPopupFontSize = function() return 20 end
        p.addSelectionToWordReview = function(_, w, def)
            saved_word, saved_def = w, def
            return true
        end
        p.scheduleClearOriginalHighlight = function() cleared_hl = cleared_hl + 1 end

        CardRenderer.createPopup = function(_, _payload, opts)
            created_popup = Popup:extend({}):new({
                actions = opts.actions,
                close_preview_callback = opts.close_preview_callback,
            })
            return created_popup
        end

        closed_widgets = {}
        local dict_stub = { highlight = { clear = function() return true end } }
        p:showPreview(dict_stub, "ephemeral", { { word = "ephemeral", dict = "Dict", definition = "<p>short-lived</p>" } }, nil, nil, function()
            close_cb_calls = close_cb_calls + 1
        end)

        local save_idx
        for idx, act in ipairs(created_popup.actions or {}) do
            if act.id == C.ACTION_VOCABULARY then save_idx = idx end
        end
        T.check(save_idx ~= nil and created_popup.actions[save_idx].keep_open == true,
            style_id .. ": ACTION_VOCABULARY sets keep_open=true in dictionary card action_specs")

        local closes_before_save = #closed_widgets
        created_popup:onActionButton(save_idx)
        T.check(saved_word == "ephemeral"
            and saved_def == "short-lived"
            and created_popup._closed_by_action ~= true
            and #closed_widgets == closes_before_save
            and #p.popup_stack == 1
            and cleared_hl == 0,
            style_id .. ": onActionButton(Save) keeps card open and popup_stack intact")

        -- Closing the card afterwards clears the highlight and runs dict_close_callback
        created_popup:onClose()
        T.check(cleared_hl == 1 and close_cb_calls == 1 and #p.popup_stack == 0 and #p.cascade_history == 0,
            style_id .. ": dismissing card after Save clears highlight and empties stack")
    end

    -- 7b. Kindle tabs: ACTION_VOCABULARY is disabled on X-Ray entries and passes definition_text on real entries
    do
        local p = makePlugin()
        p.showPreview = nil
        local captured_opts
        local saved_word, saved_def = nil, nil

        p.getPopupStyle = function() return C.POPUP_STYLE_KINDLE end
        p.isKindleTabIconsEnabled = function() return false end
        p.isMinimalModeEnabled = function() return false end
        p.getVisibleActions = function()
            return {
                { id = C.ACTION_VOCABULARY, label = "Save for review", short_label = "Save" },
            }
        end
        p.getActionIconSpec = function(_, id) return { text = id } end
        p.getActionCustomLabel = function() return nil end
        p.getFontFamilyOverride = function() return nil end
        p.getPopupFontSize = function() return 20 end
        p.addSelectionToWordReview = function(_, w, def)
            saved_word, saved_def = w, def
            return true
        end

        CardRenderer.createPopup = function(_, _payload, opts)
            captured_opts = opts
            return { actions = opts.actions, kindle_tabs = opts.kindle_tabs }
        end

        p:showPreview({}, "Bilbo", { { word = "Bilbo", dict = "X-Ray", definition = "Hobbit", _is_xray = true } }, nil, nil, nil)
        local xray_save_tab
        for _, tab in ipairs(captured_opts.kindle_tabs or {}) do
            if tab.id == C.ACTION_VOCABULARY then xray_save_tab = tab end
        end
        T.check(xray_save_tab ~= nil and xray_save_tab.disabled == true,
            "Kindle Save tab is disabled on X-Ray entries (matches Classic/Kobo)")

        p:showPreview({}, "ephemeral", { { word = "ephemeral", dict = "Dict", definition = "<p>short-lived</p>" } }, nil, nil, nil)
        local dict_save_tab
        for _, tab in ipairs(captured_opts.kindle_tabs or {}) do
            if tab.id == C.ACTION_VOCABULARY then dict_save_tab = tab end
        end
        T.check(dict_save_tab ~= nil and not dict_save_tab.disabled,
            "Kindle Save tab is enabled on real dictionary entries")
        dict_save_tab.callback()
        T.check(saved_word == "ephemeral" and saved_def == "short-lived",
            "Kindle Save tab invokes runAction with definition_text")
    end

    CardRenderer.createPopup = orig_createPopup

    -- 7c. Small Menu highlight lifecycle: Save with/without card, Open Vocab, Settings, Lookup History
    do
        local p = makePlugin()
        local cleared_hl = 0
        local close_cb_calls = 0
        local opened_vocab = 0
        local opened_settings = 0
        local history_calls = {}
        local save_saw_snapshot = nil

        p.closeAllCards = function(self_p)
            self_p.current_popup = nil
            self_p.popup_stack = {}
            self_p.cascade_history = {}
        end
        p.closeActionMenu = noop
        p.addSelectionToWordReview = function(self_p)
            save_saw_snapshot = self_p.selection_snapshot ~= nil
            return true
        end
        p.scheduleClearOriginalHighlight = function() cleared_hl = cleared_hl + 1 end
        p.openVocabBuilder = function() opened_vocab = opened_vocab + 1; return true end
        p.onFloatDictOpenMenu = function() opened_settings = opened_settings + 1; return true end
        p.showLookupHistory = function(_, _, restore_ctx)
            table.insert(history_calls, restore_ctx or false)
            return true
        end

        local dict_stub = { highlight = { clear = function() return true end } }
        local close_cb = function() close_cb_calls = close_cb_calls + 1 end

        -- Save with open dictionary card: keeps highlight alive until card closes
        p.current_popup = { id = "card" }
        p.popup_stack = { p.current_popup }
        p.selection_snapshot = { selected_text = { text = "word" } }
        p:runSmallMenuAction(C.ACTION_VOCABULARY, dict_stub, "word", "word", close_cb, "def")
        T.check(save_saw_snapshot == true and cleared_hl == 0 and close_cb_calls == 0 and p.selection_snapshot ~= nil,
            "runSmallMenuAction(ACTION_VOCABULARY) keeps highlight while dictionary card is open")

        -- Save standalone (no dictionary card): saves while selection is live, then clears highlight
        p.current_popup = nil
        p.popup_stack = {}
        p.selection_snapshot = { selected_text = { text = "two words" } }
        save_saw_snapshot = nil
        p:runSmallMenuAction(C.ACTION_VOCABULARY, dict_stub, "two words", "two words", close_cb, nil)
        T.check(save_saw_snapshot == true and cleared_hl == 1 and close_cb_calls == 1 and p.selection_snapshot == nil,
            "runSmallMenuAction(ACTION_VOCABULARY) standalone clears highlight after saving")

        -- Open Vocab Builder from Small Menu clears highlight and invokes dict_close_callback
        p.selection_snapshot = { selected_text = { text = "word" } }
        p:runSmallMenuAction(C.ACTION_OPEN_VOCAB, dict_stub, "word", "word", close_cb, nil)
        T.check(opened_vocab == 1 and cleared_hl == 2 and close_cb_calls == 2 and p.selection_snapshot == nil,
            "runSmallMenuAction(ACTION_OPEN_VOCAB) clears highlight and invokes dict_close_callback")

        -- Settings from Small Menu clears highlight and invokes dict_close_callback
        p.selection_snapshot = { selected_text = { text = "word" } }
        p:runSmallMenuAction(C.ACTION_SETTINGS, dict_stub, "word", "word", close_cb, nil)
        T.check(opened_settings == 1 and cleared_hl == 3 and close_cb_calls == 3 and p.selection_snapshot == nil,
            "runSmallMenuAction(ACTION_SETTINGS) clears highlight and invokes dict_close_callback")

        -- Lookup History from Small Menu with cascade restores context (does not clear prematurely)
        p.cascade_history = { { word = "word", results = { { word = "word", definition = "d" } } } }
        p.selection_snapshot = { selected_text = { text = "word" } }
        p:runSmallMenuAction(C.ACTION_LOOKUP_HISTORY, dict_stub, "word", "word", close_cb, nil)
        T.check(#history_calls == 1 and type(history_calls[1]) == "table" and cleared_hl == 3,
            "runSmallMenuAction(ACTION_LOOKUP_HISTORY) with open card passes restore_context")

        -- Lookup History from standalone Small Menu (no card) clears highlight
        p.cascade_history = {}
        p.selection_snapshot = { selected_text = { text = "word" } }
        p:runSmallMenuAction(C.ACTION_LOOKUP_HISTORY, dict_stub, "word", "word", close_cb, nil)
        T.check(#history_calls == 2 and history_calls[2] == false and cleared_hl == 4 and close_cb_calls == 4,
            "runSmallMenuAction(ACTION_LOOKUP_HISTORY) standalone clears highlight")
    end
end

-- ============================================================================
-- 8. Regression tests for Save/snapshot & releaseSavedSelection fixes (#0037)
-- ============================================================================
do
    local WordReview = requireLocal("wordreview")
    local orig_record = WordReview.recordLookup
    WordReview.recordLookup = noop

    -- 8a. Bug 1: cross-reference link cascade (link ~= nil, pending_cascade_step = false)
    -- through patched ReaderDictionary:showDict after Save preserves root selection_snapshot.
    do
        local p = makePlugin()
        p.enabled = true
        p.isPreviewEnabled = function() return true end
        p.isSmallMenuEnabled = function() return false end
        p.isMinimalModeEnabled = function() return false end
        local hl = {
            hold_pos = { page = 1, x = 10, y = 20 },
            selected_text = { text = "ephemeral", pos0 = "/p/1", pos1 = "/p/2" },
            clear = function(self_h)
                if self_h.hold_pos then
                    self_h.hold_pos = nil
                    self_h.selected_text = nil
                    return true
                end
            end,
        }
        local dict = {
            highlight = hl,
            showDict = noop,
        }
        p.ui = {
            dictionary = dict,
            highlight = hl,
            document = {
                getSelectedWordContext = function() return "prev", "next" end,
            },
            handleEvent = noop,
        }
        p:patchDictionary()

        -- Initial root lookup captures snapshot
        dict:showDict("ephemeral", { { word = "ephemeral", dict = "Dict", definition = "short-lived" } }, nil, nil, nil)
        T.check(p.selection_snapshot ~= nil and p.selection_snapshot.selected_text.text == "ephemeral",
            "#0037 Bug 1 setup: root lookup captures selection_snapshot")

        -- Save clears live highlight immediately while keeping selection_snapshot
        p:addSelectionToWordReview("ephemeral", "short-lived")
        T.check(hl.hold_pos == nil and hl.selected_text == nil and p.selection_snapshot ~= nil,
            "#0037 Bug 1 setup: Save clears live highlight and keeps selection_snapshot")

        -- Follow-up lookup via cross-reference link (link ~= nil, pending_cascade_step = false)
        p.pending_cascade_step = false
        dict:showDict("transitory", { { word = "transitory", dict = "Dict", definition = "brief" } }, nil, { url = "ref" }, nil)
        T.check(p.selection_snapshot ~= nil
            and p.selection_snapshot.selected_text ~= nil
            and p.selection_snapshot.selected_text.text == "ephemeral",
            "#0037 Bug 1: cross-ref link cascade after Save preserves root selection_snapshot")
    end

    -- 8b. Bug 2: External plugin on Translate/Wikipedia (opts.before_callback = seedSelection)
    -- after Save restores active_hl.selected_text before invoking external callback.
    do
        local p = makePlugin()
        local hl = {
            hold_pos = { page = 1, x = 10, y = 20 },
            selected_text = { text = "ephemeral", pos0 = "/p/1", pos1 = "/p/2" },
            clear = function(self_h)
                if self_h.hold_pos then
                    self_h.hold_pos = nil
                    self_h.selected_text = nil
                    return true
                end
            end,
        }
        local dict = { highlight = hl }
        p.ui = {
            dictionary = dict,
            highlight = hl,
            document = { getSelectedWordContext = function() return "prev", "next" end },
            handleEvent = noop,
        }
        p:rememberSelection(dict)
        p:addSelectionToWordReview("ephemeral", "short-lived")

        local ext_saw_text = nil
        p:runExternalButtonCallback(dict, {
            callback = function()
                ext_saw_text = hl.selected_text and hl.selected_text.text or nil
            end,
        }, false, true, {
            before_callback = function()
                p:seedSelectionSnapshot(hl)
            end,
        })
        T.check(ext_saw_text == "ephemeral",
            "#0037 Bug 2: runExternalButtonCallback restores selected_text even when before_callback is provided")
    end

    -- 8c. Bug 3: Direct Translate/Wikipedia Save (selection_snapshot == nil) captures
    -- live selected_text before releaseSavedSelection(), so Highlight & second Save work;
    -- also falls back to selected_text_backup when live selected_text is nil.
    do
        local p = makePlugin()
        local saved_highlights = {}
        local hl = {
            hold_pos = { page = 2, x = 30, y = 40 },
            selected_text = { text = "serendipity", pos0 = "/p/3", pos1 = "/p/4" },
            clear = function(self_h)
                if self_h.hold_pos then
                    self_h.hold_pos = nil
                    self_h.selected_text = nil
                    return true
                end
            end,
            showHighlightPrompt = function(self_h, cb)
                if self_h.selected_text and self_h.selected_text.pos0 and self_h.selected_text.pos1 then
                    table.insert(saved_highlights, self_h.selected_text.text)
                    self_h:clear()
                    if cb then cb(#saved_highlights) end
                end
            end,
        }
        local ctx_captured = nil
        WordReview.recordLookup = function(_, _, _, ctx)
            ctx_captured = ctx
        end
        p.ui = {
            highlight = hl,
            document = { getSelectedWordContext = function() return "before", "after" end },
            handleEvent = noop,
        }
        p.selection_snapshot = nil

        p:addSelectionToWordReview("serendipity", "happy chance")
        T.check(p.selection_snapshot ~= nil
            and p.selection_snapshot.selected_text ~= nil
            and p.selection_snapshot.selected_text.text == "serendipity",
            "#0037 Bug 3a: Save with nil snapshot snapshots live selected_text before clearing")
        T.check(ctx_captured ~= nil and ctx_captured:find("before", 1, true) ~= nil,
            "#0037 Bug 3a: Save with nil snapshot captures WordReview context from live selection")
        T.check(hl.hold_pos == nil and hl.selected_text == nil,
            "#0037 Bug 3a: Save clears live highlight immediately")

        scheduled = {}
        p:highlightSelection(nil, nil)
        for _, item in ipairs(scheduled) do item.fn() end
        T.check(#saved_highlights == 1 and saved_highlights[1] == "serendipity",
            "#0037 Bug 3a: Highlight after direct Save succeeds using captured snapshot")

        -- Bug 3b: fallback to selected_text_backup when selected_text was already cleared
        local hl_b = {
            hold_pos = nil,
            selected_text = nil,
            selected_text_backup = { text = "lucid", pos0 = "/p/5", pos1 = "/p/6" },
            clear = function() return nil end,
        }
        ctx_captured = nil
        p.ui.highlight = hl_b
        p.selection_snapshot = nil
        p:addSelectionToWordReview("lucid", "clear")
        T.check(p.selection_snapshot ~= nil
            and p.selection_snapshot.selected_text ~= nil
            and p.selection_snapshot.selected_text.text == "lucid"
            and ctx_captured ~= nil,
            "#0037 Bug 3b: Save with nil snapshot falls back to selected_text_backup when live selected_text is nil")

        WordReview.recordLookup = noop
    end

    -- 8d. Hardening 4: releaseSavedSelection() clears selected_text and calls setDirty
    -- even when highlight.hold_pos is nil (so KOReader ReaderHighlight:clear returns nil).
    do
        local p = makePlugin()
        local dirty_calls = 0
        local orig_setDirty = UIManager.setDirty
        UIManager.setDirty = function(_, target, mode)
            if target and mode == "ui" then
                dirty_calls = dirty_calls + 1
            end
        end
        local hl = {
            dialog = { id = "reader_dialog" },
            hold_pos = nil,
            selected_text = { text = "orphan", pos0 = "/p/7", pos1 = "/p/8" },
            clear = function(self_h)
                -- Matches KOReader ReaderHighlight:clear when hold_pos == nil
                if self_h.hold_pos then
                    self_h.hold_pos = nil
                    self_h.selected_text = nil
                    UIManager:setDirty(self_h.dialog, "ui")
                    return true
                end
                return nil
            end,
        }
        p.ui = { highlight = hl, dialog = hl.dialog }
        p.selection_snapshot = { highlight = hl, selected_text = { text = "orphan" } }

        p:releaseSavedSelection()
        UIManager.setDirty = orig_setDirty

        T.check(hl.selected_text == nil and dirty_calls == 1,
            "#0037 Hardening 4: releaseSavedSelection clears selected_text and marks dirty when clear() returns falsy")
    end

    WordReview.recordLookup = orig_record
end

T.finish("test_user_reports_650")
