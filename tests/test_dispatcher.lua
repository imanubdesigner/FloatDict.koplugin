--[[--
Unit tests for the native KOReader Dispatcher action in main.lua:
  - floatdict_open_menu registration and idempotency (general = true only, so
    KOReader's Dispatcher:isActionEnabled keeps it enabled in FileManager as
    well as Reader paging/rolling).
  - onFloatDictOpenMenu jumping directly into FloatDict's real TouchMenu
    submenu (including non-first tabs, nested custom menu orders, closing an
    already-open menu, and avoiding lazy sub_item_table_func side effects).
  - Fallback standalone single-tab TouchMenu when hidden via KOMenu:disabled
    or when the host menu has no onShowMenu.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local registered_actions = {}
local shown = {}
local closed = {}

package.loaded["dispatcher"] = {
    registerAction = function(_, id, def)
        if registered_actions[id] == nil then
            registered_actions[id] = def
        end
        return true
    end,
}

package.loaded["ui/uimanager"] = {
    show = function(_, widget)
        shown[#shown + 1] = widget
    end,
    close = function(_, widget)
        closed[#closed + 1] = widget
    end,
    unschedule = function() end,
}

local WidgetContainer = {}
WidgetContainer.__index = WidgetContainer
function WidgetContainer:extend(o)
    o = o or {}
    o.__index = o
    return setmetatable(o, self)
end
function WidgetContainer:new(o)
    return setmetatable(o or {}, self)
end
package.loaded["ui/widget/container/widgetcontainer"] = WidgetContainer

package.loaded["ui/widget/container/centercontainer"] = {
    new = function(_, o)
        return setmetatable(o or {}, { __index = {} })
    end,
}

local last_touch_menu_opts
package.loaded["ui/widget/touchmenu"] = {
    new = function(_, o)
        last_touch_menu_opts = o
        return o
    end,
}

package.loaded["device"] = {
    screen = {
        getWidth = function() return 600 end,
        getHeight = function() return 800 end,
        getSize = function() return { w = 600, h = 800 } end,
        scaleBySize = function(_, size) return size end,
    },
}

package.loaded["ffi/util"] = {
    template = function(s, ...)
        return s
    end,
}

G_reader_settings = {
    data = {},
    readSetting = function(self, k) return self.data[k] end,
    saveSetting = function(self, k, v) self.data[k] = v end,
    flush = function() end,
}

-- Stub plugin-local modules loaded by main.lua via dofile() so only main.lua's
-- own Dispatcher and menu logic runs.
local noop_attach = { attach = function() end }
local stub_locals = {
    ["modules/constants"] = {
        SETTING_UPDATE_INSTALL_SOURCE = "update_source",
    },
    ["l10n"] = {
        gettext = function(s) return s end,
    },
    ["updater"] = {
        setLegacyIconAliases = function() end,
    },
    ["about"] = {},
    ["wordreview"] = {
        genMenu = function() return {} end,
        showManageWordsScreen = function() end,
    },
    ["modules/animation"] = {},
    ["modules/highlight_styles"] = noop_attach,
    ["modules/fastdict"] = noop_attach,
    ["modules/dictionaries"] = noop_attach,
    ["modules/external_plugins"] = noop_attach,
    ["modules/appearance_settings"] = noop_attach,
    ["modules/button_settings"] = noop_attach,
    ["modules/actions"] = noop_attach,
    ["modules/reader_patches"] = noop_attach,
    ["modules/preview"] = noop_attach,
    ["modules/floating_translate"] = noop_attach,
    ["modules/floating_wikipedia"] = noop_attach,
    ["modules/wiki_fullpage"] = noop_attach,
}

local real_dofile = dofile
local main_path = T.plugin .. "/main.lua"
_G.dofile = function(path)
    for name, mod in pairs(stub_locals) do
        if path:sub(-(#name + 4)) == name .. ".lua" then
            return mod
        end
    end
    return real_dofile(path)
end
local FloatingDictionary = real_dofile(main_path)
_G.dofile = real_dofile

local function resetState()
    registered_actions = {}
    shown = {}
    closed = {}
    last_touch_menu_opts = nil
end

local function makePlugin(opts)
    opts = opts or {}
    local p = FloatingDictionary:new({
        ui = opts.ui,
        isPreviewEnabled = function() return true end,
        migrateLegacyBundledIcons = function() end,
        patchDictionary = function() end,
        patchFastDict = function() end,
        patchHighlightMenu = function() end,
        patchHoldRelease = function() end,
        patchVocabBuilder = function() end,
        patchTranslator = function() end,
        patchWikipedia = function() end,
    })
    return p
end

T.case("init registers floatdict_open_menu with general=true only", function()
    resetState()
    local menu_registered = false
    local p = makePlugin({
        ui = {
            document = {},
            menu = {
                registerToMainMenu = function(_, widget)
                    menu_registered = (widget ~= nil)
                end,
            },
        },
    })
    p:init()
    T.eq(menu_registered, true, "main menu registration still runs")

    local action = registered_actions.floatdict_open_menu
    T.check(action ~= nil, "action registered")
    T.eq(action.category, "none")
    T.eq(action.event, "FloatDictOpenMenu")
    T.eq(action.title, "Open FloatDict menu")
    T.eq(action.general, true)
    -- Setting reader/rolling/paging alongside general disables the action in FileManager.
    T.eq(action.reader, nil, "reader flag omitted so FileManager stays enabled")
    T.eq(action.rolling, nil)
    T.eq(action.paging, nil)

    -- Re-running onDispatcherRegisterActions is safe and idempotent.
    p:onDispatcherRegisterActions()
    T.eq(registered_actions.floatdict_open_menu, action)
end)

T.case("onFloatDictOpenMenu jumps directly into TouchMenu submenu and closes existing menu", function()
    resetState()
    local lazy_called = false
    local close_called = false
    local set_update_called = false
    local shown_tab, shown_hidden
    local selected_item, selected_idx_at_call, is_fresh_before_show
    local float_item = {
        id = "floatingdictionary",
        text = "Floating Dictionary",
        sub_item_table = { { text = "Appearance" } },
    }
    local stale_container = { tag = "old_menu" }
    local touch_menu = {
        is_fresh = false,
        onMenuSelect = function(self, item)
            selected_item = item
            selected_idx_at_call = item.idx
        end,
    }
    local new_container = { touch_menu }
    local orig_show = package.loaded["ui/uimanager"].show
    package.loaded["ui/uimanager"].show = function(_, widget)
        if widget == new_container then
            is_fresh_before_show = touch_menu.is_fresh
        end
        shown[#shown + 1] = widget
    end

    local menu = {
        menu_container = stale_container,
        tab_item_table = nil,
        onCloseReaderMenu = function(self)
            close_called = true
            self.menu_container = nil
        end,
        setUpdateItemTable = function(self)
            set_update_called = true
            self.tab_item_table = {
                {
                    {
                        text = "Other plugin",
                        sub_item_table_func = function()
                            lazy_called = true
                            return {}
                        end,
                    },
                },
                {
                    { text = "Other 1" },
                    { text = "Other 2" },
                    float_item,
                },
            }
        end,
        onShowMenu = function(self, tab_idx, do_not_show)
            shown_tab = tab_idx
            shown_hidden = do_not_show
            self.menu_container = new_container
        end,
    }

    local p = makePlugin({ ui = { document = {}, menu = menu } })
    local consumed = p:onFloatDictOpenMenu()
    package.loaded["ui/uimanager"].show = orig_show

    T.eq(consumed, true)
    T.eq(close_called, true, "existing open menu closed before reopening")
    T.eq(set_update_called, true, "tab_item_table built lazily when nil")
    T.eq(lazy_called, false, "unrelated sub_item_table_func not invoked")
    T.eq(shown_tab, 2, "opened on Settings tab index")
    T.eq(shown_hidden, true, "opened hidden before jumping to submenu")
    T.eq(selected_item, float_item)
    T.eq(selected_idx_at_call, 3, "item.idx populated from parent table index")
    T.eq(is_fresh_before_show, true, "is_fresh reset before UIManager:show")
    T.eq(shown[1], new_container)
end)

T.case("onFloatDictOpenMenu restores ancestor path when moved into a submenu", function()
    resetState()
    local restored_path, restored_page
    local events = {}
    local float_item = {
        id = "floatingdictionary",
        text = "Floating Dictionary",
        sub_item_table = { { text = "Appearance" } },
    }
    local touch_menu = {
        is_fresh = false,
        restoreState = function(_, path, page)
            events[#events + 1] = "restore"
            restored_path = path
            restored_page = page
        end,
        onMenuSelect = function(_, item)
            events[#events + 1] = "select:" .. item.id
        end,
    }
    local container = { touch_menu }
    local menu = {
        tab_item_table = {
            {
                {
                    text = "Custom Tools",
                    sub_item_table = {
                        { text = "Sibling" },
                        float_item,
                    },
                },
            },
        },
        onShowMenu = function(self)
            self.menu_container = container
        end,
    }

    local p = makePlugin({ ui = { document = {}, menu = menu } })
    T.eq(p:onFloatDictOpenMenu(), true)
    T.eq(events[1], "restore")
    T.eq(events[2], "select:floatingdictionary")
    T.eq(#restored_path, 1)
    T.eq(restored_path[1].idx, 1)
    T.eq(restored_path[1].text, "Custom Tools")
    T.eq(restored_path[1].sub_count, 2)
    T.eq(restored_page, 1)
    T.eq(shown[1], container)
end)

T.case("onFloatDictOpenMenu falls back to standalone TouchMenu when hidden or menu missing", function()
    resetState()
    -- Reader mode with item hidden via KOMenu:disabled
    local p_reader = makePlugin({
        ui = {
            document = {},
            menu = {
                tab_item_table = { { { id = "other", text = "Other" } } },
                onShowMenu = function() error("must not call onShowMenu when target missing") end,
            },
        },
    })
    T.eq(p_reader:onFloatDictOpenMenu(), true)
    T.check(last_touch_menu_opts ~= nil, "fallback TouchMenu created")
    T.eq(#last_touch_menu_opts.tab_item_table, 1)
    T.eq(last_touch_menu_opts.tab_item_table[1].icon, "appbar.settings")
    T.eq(#last_touch_menu_opts.tab_item_table[1], 10, "reader fallback has all 10 FloatDict entries")
    local wiki_entry = last_touch_menu_opts.tab_item_table[1][8]
    T.eq(wiki_entry.text_func(), "Wikipedia", "8th entry is symmetric Wikipedia submenu")
    T.check(type(wiki_entry.sub_item_table_func) == "function", "Wikipedia entry is a submenu")
    T.eq(wiki_entry.checked_func, nil, "Wikipedia entry is not a top-level checkbox")
    T.eq(shown[1][1], last_touch_menu_opts)

    last_touch_menu_opts.close_callback()
    T.eq(closed[1], shown[1], "close_callback closes standalone container")

    -- Docless FileManager mode with no ui.menu
    resetState()
    local p_fm = makePlugin({ ui = {} })
    T.eq(p_fm:onFloatDictOpenMenu(), true)
    T.check(last_touch_menu_opts ~= nil)
    T.eq(#last_touch_menu_opts.tab_item_table[1], 2, "docless fallback has Word Review + About & Updates")
end)

T.finish("test_dispatcher")
