--[[--
Regression tests for custom button icon folder browsing & preview:
  1. Backwards-compatible bare filenames resolve inside floatingdictionary-images/,
     and paths inside that folder normalize back to bare filenames on save.
  2. External folders (including hidden /.*** directories) store absolute paths
     per button and stay valid after switching the browsing folder.
  3. getAvailableCustomIcons supports .svg and .png, ignores non-images, excludes
     logo.svg/logo.png only in the plugin default folder.
  4. Custom icons folder override persists, resets on nil/default, and falls back
     gracefully when the saved folder is missing.
  5. showCustomIconsFolderChooser temporarily enables FileChooser.show_hidden so
     hidden /.*** folders are browsable, filters to .svg/.png, restores show_hidden
     on close, and routes confirm/cancel/onHome cleanly.
  6. showActionCustomIconPicker switches folders via PathChooser, renders previews
     from the chosen folder, selects an external icon, and resets to Default.
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local tmp_root = "/tmp/floatdict_test_icons_" .. tostring(os.time()) .. "_" .. tostring(math.random(10000, 99999))
local plugin_dir = tmp_root .. "/FloatDict.koplugin"
local default_icons_dir = plugin_dir .. "/floatingdictionary-images"
local hidden_icons_dir = tmp_root .. "/.my-icons"

local function sh(cmd)
    local ok = os.execute(cmd)
    assert(ok == 0 or ok == true, "shell command failed: " .. cmd)
end

local function writeStubFile(path, content)
    local f = assert(io.open(path, "wb"))
    f:write(content or "<svg/>")
    f:close()
end

sh(string.format('mkdir -p "%s" "%s"', default_icons_dir, hidden_icons_dir))
writeStubFile(default_icons_dir .. "/logo.svg")
writeStubFile(default_icons_dir .. "/search.svg")
writeStubFile(default_icons_dir .. "/notes.txt", "ignore")
writeStubFile(hidden_icons_dir .. "/logo.svg")
writeStubFile(hidden_icons_dir .. "/star.svg")
writeStubFile(hidden_icons_dir .. "/Moon.PNG", "png")
writeStubFile(hidden_icons_dir .. "/readme.md", "ignore")

local function cleanup()
    os.execute(string.format('rm -rf "%s"', tmp_root))
end

local ok_all, run_err = pcall(function()
    local shown_widgets = {}
    local closed_widgets = {}
    local last_pathchooser = nil
    local filechooser_mod = { show_hidden = false }

    package.loaded["ui/uimanager"] = {
        show = function(_, widget)
            table.insert(shown_widgets, widget)
        end,
        close = function(_, widget)
            table.insert(closed_widgets, widget)
            if widget and widget.onCloseWidget then
                widget:onCloseWidget()
            end
        end,
        scheduleIn = function() end,
    }

    package.loaded["ui/widget/filechooser"] = filechooser_mod
    package.loaded["ui/widget/pathchooser"] = {
        new = function(_, opts)
            local instance = {
                opts = opts,
                show_hidden_at_init = filechooser_mod.show_hidden,
                onHome = function(self)
                    package.loaded["ui/uimanager"]:close(self)
                    return true
                end,
                onCloseWidget = function() end,
            }
            last_pathchooser = instance
            return instance
        end,
    }

    local created_chips = {}
    package.loaded["floatingdictionary.modules/button_widgets"] = {
        PreviewButton = {
            new = function(_, opts)
                table.insert(created_chips, opts)
                return opts
            end,
        },
    }

    local last_popup = nil
    package.loaded["floatingdictionary.modules/overlay_widgets"] = {
        FloatingDictionaryButtonSettingsPopup = {
            new = function(_, opts)
                opts.onClose = function(self)
                    package.loaded["ui/uimanager"]:close(self)
                    if self.close_callback then
                        self.close_callback()
                    end
                end
                last_popup = opts
                return opts
            end,
        },
    }

    -- Real filesystem checks backed by POSIX calls through io/os for test isolation
    local function pathMode(p)
        local f = io.open(p, "r")
        if f then
            local _, _, code = f:read(0)
            f:close()
            if code == 21 then
                return "directory"
            end
            return "file"
        end
        return nil
    end

    package.loaded["libs/libkoreader-lfs"] = {
        attributes = function(p, field)
            local m = pathMode(p)
            if not m then
                return nil
            end
            if field == "mode" then
                return m
            end
            return { mode = m }
        end,
        dir = function(p)
            assert(pathMode(p) == "directory", "not a directory: " .. tostring(p))
            local handle = assert(io.popen(string.format('ls -1A "%s"', p)))
            local entries = { ".", ".." }
            for line in handle:lines() do
                table.insert(entries, line)
            end
            handle:close()
            local idx = 0
            return function()
                idx = idx + 1
                return entries[idx]
            end
        end,
    }

    package.loaded["device"] = {
        screen = {
            scaleBySize = function(_, n) return n end,
            getWidth = function() return 800 end,
            getHeight = function() return 1000 end,
        },
    }
    package.loaded["ui/font"] = { getFace = function() return {} end }
    package.loaded["ui/geometry"] = { new = function(_, o) return o or {} end }
    package.loaded["ui/widget/horizontalgroup"] = { new = function(_, o) return o or {} end }
    package.loaded["ui/widget/verticalgroup"] = { new = function(_, o) return o or {} end }
    package.loaded["ui/widget/linewidget"] = { new = function(_, o) return o or {} end }
    local last_input_dialog = nil
    local last_spin_widget = nil
    package.loaded["ui/widget/inputdialog"] = {
        new = function(_, o)
            o = o or {}
            o._text = o.input or ""
            o.getInputText = function(self) return self._text end
            o.onShowKeyboard = function() end
            last_input_dialog = o
            return o
        end,
    }
    package.loaded["ui/widget/spinwidget"] = {
        new = function(_, o)
            o = o or {}
            last_spin_widget = o
            return o
        end,
    }
    package.loaded["ffi/blitbuffer"] = { COLOR_LIGHT_GRAY = 1 }
    package.loaded["ffi/util"] = {
        template = function(fmt, ...)
            local args = { ... }
            return (fmt:gsub("%%(%d)", function(i) return tostring(args[tonumber(i)] or "") end))
        end,
    }
    package.loaded["logger"] = { warn = function() end, dbg = function() end, info = function() end }

    local settings = {}
    G_reader_settings = {
        readSetting = function(_, k) return settings[k] end,
        saveSetting = function(_, k, v) settings[k] = v end,
    }

    local C = dofile(T.plugin .. "/modules/constants.lua")
    local ButtonSettings = dofile(T.plugin .. "/modules/button_settings.lua")

    local Plugin = {}
    Plugin.__index = Plugin
    ButtonSettings.attach(Plugin)
    function Plugin:getPopupBorderThickness() return 1 end
    function Plugin:getPopupBorderColor() return 1 end
    function Plugin:getExternalActions() return {} end

    local plugin = setmetatable({ path = plugin_dir }, Plugin)

    -- 1. Default folder scanning excludes logo.svg and non-image files
    local default_list = plugin:getAvailableCustomIcons()
    T.check(#default_list == 1 and default_list[1] == "search.svg",
        "default folder scans only non-logo .svg/.png files")

    -- 2. Hidden external folder scanning includes logo.svg, .svg, and .png (case-insensitive)
    local hidden_list = plugin:getAvailableCustomIcons(hidden_icons_dir)
    T.check(#hidden_list == 3
        and hidden_list[1] == "logo.svg"
        and hidden_list[2] == "Moon.PNG"
        and hidden_list[3] == "star.svg",
        "external hidden folder lists .svg and .png sorted case-insensitively without excluding logo.svg")

    -- 3. Backwards-compatible bare filename + normalization when saving from default folder
    plugin:setActionCustomIcon(C.ACTION_SEARCH_BOOK, default_icons_dir .. "/search.svg")
    T.check(settings[C.SETTING_ACTION_CUSTOM_ICONS][C.ACTION_SEARCH_BOOK] == "search.svg",
        "bundled icon path normalizes to bare filename")
    T.check(plugin:getActionCustomIcon(C.ACTION_SEARCH_BOOK) == default_icons_dir .. "/search.svg",
        "bare filename resolves inside default floatingdictionary-images/")

    -- 4. External hidden folder icon stores full path and survives switching active folder
    plugin:setActionCustomIcon(C.ACTION_WIKIPEDIA, hidden_icons_dir .. "/star.svg")
    T.check(settings[C.SETTING_ACTION_CUSTOM_ICONS][C.ACTION_WIKIPEDIA] == hidden_icons_dir .. "/star.svg",
        "external hidden icon stores full path")
    T.check(plugin:getActionCustomIcon(C.ACTION_WIKIPEDIA) == hidden_icons_dir .. "/star.svg",
        "external hidden icon resolves to full path")
    T.check(plugin:getActionCustomIcon(C.ACTION_SEARCH_BOOK) == default_icons_dir .. "/search.svg",
        "bundled icon on another button still resolves cleanly")

    -- 5. Folder override persistence, reset, and missing-folder fallback
    plugin:setCustomIconsDirOverride(hidden_icons_dir .. "/")
    T.check(plugin:getCustomIconsDirOverride() == hidden_icons_dir,
        "folder override trims trailing slash and persists")
    T.check(plugin:getCustomIconsDir() == hidden_icons_dir,
        "getCustomIconsDir returns active override")
    plugin:setCustomIconsDirOverride(default_icons_dir)
    T.check(settings[C.SETTING_CUSTOM_ICONS_DIR] == nil,
        "setting default folder clears override")
    T.check(plugin:getCustomIconsDir() == default_icons_dir,
        "getCustomIconsDir returns default after reset")
    settings[C.SETTING_CUSTOM_ICONS_DIR] = tmp_root .. "/.deleted-dir"
    T.check(plugin:getCustomIconsDirOverride() == nil and plugin:getCustomIconsDir() == default_icons_dir,
        "missing saved folder falls back gracefully to default")
    settings[C.SETTING_CUSTOM_ICONS_DIR] = nil

    -- 6. showCustomIconsFolderChooser toggles FileChooser.show_hidden and restores it
    filechooser_mod.show_hidden = false
    local confirmed, cancelled = nil, 0
    plugin:showCustomIconsFolderChooser(
        default_icons_dir,
        function(dir) confirmed = dir end,
        function() cancelled = cancelled + 1 end
    )
    T.check(last_pathchooser ~= nil, "PathChooser was created")
    T.check(last_pathchooser.show_hidden_at_init == true,
        "FileChooser.show_hidden is enabled while PathChooser initializes")
    T.check(filechooser_mod.show_hidden == true,
        "FileChooser.show_hidden remains enabled while PathChooser is open")
    T.check(last_pathchooser.opts.select_directory == true and last_pathchooser.opts.select_file == true,
        "PathChooser allows selecting either a folder or an icon file directly")
    T.check(last_pathchooser.opts.file_filter("icon.svg") == true
        and last_pathchooser.opts.file_filter("ICON.PNG") == true
        and last_pathchooser.opts.file_filter("notes.txt") == false,
        "PathChooser file_filter shows only .svg and .png files")

    last_pathchooser.opts.onConfirm(hidden_icons_dir)
    package.loaded["ui/uimanager"]:close(last_pathchooser)
    T.check(filechooser_mod.show_hidden == false,
        "FileChooser.show_hidden is restored after confirm close")
    T.check(confirmed == hidden_icons_dir and cancelled == 0,
        "on_confirm receives chosen folder without calling on_cancel")

    -- Cancel path restores show_hidden and calls on_cancel
    confirmed, cancelled = nil, 0
    plugin:showCustomIconsFolderChooser(default_icons_dir, function(d) confirmed = d end, function() cancelled = cancelled + 1 end)
    package.loaded["ui/uimanager"]:close(last_pathchooser)
    T.check(filechooser_mod.show_hidden == false, "FileChooser.show_hidden is restored after cancel")
    T.check(confirmed == nil and cancelled == 1, "cancel invokes on_cancel")

    -- Home path restores show_hidden without invoking on_cancel
    confirmed, cancelled = nil, 0
    plugin:showCustomIconsFolderChooser(default_icons_dir, function(d) confirmed = d end, function() cancelled = cancelled + 1 end)
    last_pathchooser:onHome()
    T.check(filechooser_mod.show_hidden == false, "FileChooser.show_hidden is restored after onHome")
    T.check(confirmed == nil and cancelled == 0, "onHome skips on_cancel")

    -- 7. Visual picker modal opens, switches to hidden folder via Browse, previews and selects icon
    local touchmenu_refreshed = 0
    local fake_touchmenu = {
        updateItems = function() touchmenu_refreshed = touchmenu_refreshed + 1 end,
    }
    created_chips = {}
    plugin:showActionCustomIconPicker(C.ACTION_HIGHLIGHT, fake_touchmenu)

    local browse_chip
    for _, chip in ipairs(created_chips) do
        if chip.text == "Browse" then
            browse_chip = chip
            break
        end
    end
    T.check(browse_chip ~= nil, "picker shows Browse chip on default folder")

    -- Tap Browse -> confirm hidden folder -> picker rebuilds with previews from hidden folder
    created_chips = {}
    browse_chip.callback()
    last_pathchooser.opts.onConfirm(hidden_icons_dir)
    package.loaded["ui/uimanager"]:close(last_pathchooser)

    local found_star_preview, found_moon_preview, default_reset_chip = nil, nil, nil
    for _, chip in ipairs(created_chips) do
        if chip.icon_file == hidden_icons_dir .. "/star.svg" then
            found_star_preview = chip
        elseif chip.icon_file == hidden_icons_dir .. "/Moon.PNG" then
            found_moon_preview = chip
        elseif chip.text == "Default" then
            default_reset_chip = chip
        end
    end
    T.check(found_star_preview ~= nil and found_moon_preview ~= nil,
        "picker renders previews for .svg and .png icons in hidden folder")
    T.check(default_reset_chip ~= nil, "picker shows Default reset chip when viewing custom folder")
    T.check(plugin:getLastBrowsedIconsDir() == hidden_icons_dir,
        "chosen folder is persisted as last browsed picker dir")
    T.check(plugin:getCustomIconsDirOverride() == nil,
        "browsing in single-button picker does not mutate global Custom folder pack")

    -- Select Moon.PNG from hidden folder
    found_moon_preview.callback()
    T.check(plugin:getActionCustomIcon(C.ACTION_HIGHLIGHT) == hidden_icons_dir .. "/Moon.PNG",
        "selecting external icon saves full path and resolves")
    T.check(touchmenu_refreshed == 1, "parent TouchMenu refreshes after selecting icon")

    -- Reopen picker for ACTION_HIGHLIGHT and tap Default reset chip
    created_chips = {}
    plugin:showActionCustomIconPicker(C.ACTION_HIGHLIGHT, fake_touchmenu)
    default_reset_chip = nil
    for _, chip in ipairs(created_chips) do
        if chip.text == "Default" then
            default_reset_chip = chip
            break
        end
    end
    T.check(default_reset_chip ~= nil, "reopening picker opens in the action's external icon folder")

    created_chips = {}
    default_reset_chip.callback()
    local saw_search_preview = false
    for _, chip in ipairs(created_chips) do
        if chip.icon_file == default_icons_dir .. "/search.svg" then
            saw_search_preview = true
        end
    end
    T.check(saw_search_preview and plugin:getLastBrowsedIconsDir() == nil,
        "tapping Default switches back to plugin icons folder and clears last browsed dir")
    T.check(plugin:getCustomIconsDirOverride() == nil,
        "tapping Default in single-button picker leaves global Custom folder pack untouched")
    T.check(plugin:getActionCustomIcon(C.ACTION_HIGHLIGHT) == hidden_icons_dir .. "/Moon.PNG",
        "switching folder back to Default preserves already-selected external icon")

    -- 7b. Direct file selection via Browse (PathChooser confirming a file path)
    created_chips = {}
    plugin:showActionCustomIconPicker(C.ACTION_TRANSLATE, fake_touchmenu)
    browse_chip = nil
    for _, chip in ipairs(created_chips) do
        if chip.text == "Browse" then
            browse_chip = chip
            break
        end
    end
    T.check(browse_chip ~= nil, "Browse chip available for direct file pick")
    browse_chip.callback()
    last_pathchooser.opts.onConfirm(hidden_icons_dir .. "/star.svg")
    package.loaded["ui/uimanager"]:close(last_pathchooser)
    T.check(plugin:getActionCustomIcon(C.ACTION_TRANSLATE) == hidden_icons_dir .. "/star.svg",
        "picking an icon file directly in PathChooser saves it immediately")
    T.check(plugin:getLastBrowsedIconsDir() == hidden_icons_dir,
        "picking an icon file directly remembers its parent folder in last browsed dir")
    T.check(plugin:getCustomIconsDirOverride() == nil,
        "picking an icon file directly does not mutate global Custom folder pack")

    -- 7c. Multi-token plain substring filtering (handles large icon packs and pattern chars)
    local sample_pack = { "A+.svg", "arrow-left.svg", "arrow-right.svg", "book-open.svg", "left_arrow_2.svg" }
    local arrow_left = plugin:filterCustomIconNames(sample_pack, "arrow left")
    T.check(#arrow_left == 2 and arrow_left[1] == "arrow-left.svg" and arrow_left[2] == "left_arrow_2.svg",
        "multi-token filter matches all whitespace-separated tokens regardless of order")
    local plus_match = plugin:filterCustomIconNames(sample_pack, "a+")
    T.check(#plus_match == 1 and plus_match[1] == "A+.svg",
        "filter uses plain substring matching so + and - are never Lua patterns")
    T.check(#plugin:filterCustomIconNames(sample_pack, "   ") == #sample_pack,
        "blank filter returns full list")

    -- 7d. In-picker Search dialog filters without rescanning + Clear restores + Go to page jumps
    local pack_dir = tmp_root .. "/.large-pack"
    sh(string.format('mkdir -p "%s"', pack_dir))
    for i = 1, 12 do
        writeStubFile(string.format("%s/icon-%02d.svg", pack_dir, i))
    end
    writeStubFile(pack_dir .. "/translate-badge.svg")
    plugin:setLastBrowsedIconsDir(pack_dir)

    created_chips = {}
    plugin:showActionCustomIconPicker(C.ACTION_VOCABULARY, fake_touchmenu)
    local search_chip, pager_chip = nil, nil
    for _, chip in ipairs(created_chips) do
        if chip.icon == C.ICON_SEARCH then
            search_chip = chip
        elseif type(chip.text) == "string" and chip.text:match("^1 / %d+$") then
            pager_chip = chip
        end
    end
    T.check(search_chip ~= nil and search_chip.disabled == false,
        "picker header exposes enabled Search icon chip")
    T.check(pager_chip ~= nil and type(pager_chip.callback) == "function",
        "multi-page picker makes page indicator tappable for Go to page")

    -- Jump to page 2 via SpinWidget
    last_spin_widget = nil
    pager_chip.callback()
    T.check(last_spin_widget ~= nil and last_spin_widget.value_max >= 2,
        "tapping page indicator opens SpinWidget bounded to total_pages")
    created_chips = {}
    last_spin_widget.callback({ value = 2 })
    local on_page_2 = false
    for _, chip in ipairs(created_chips) do
        if type(chip.text) == "string" and chip.text:match("^2 / %d+$") then
            on_page_2 = true
            break
        end
    end
    T.check(on_page_2, "confirming SpinWidget jumps to requested page")

    -- Filter via Search InputDialog -> only translate-badge.svg shown -> Clear restores full list
    last_input_dialog = nil
    search_chip.callback()
    T.check(last_input_dialog ~= nil, "tapping Search opens InputDialog")
    last_input_dialog._text = "translate"
    created_chips = {}
    -- Button 3 in row 1 is "Search"
    last_input_dialog.buttons[1][3].callback()
    local saw_translate, saw_icon01, clear_chip = false, false, nil
    for _, chip in ipairs(created_chips) do
        if chip.icon_file == pack_dir .. "/translate-badge.svg" then
            saw_translate = true
        elseif chip.icon_file == pack_dir .. "/icon-01.svg" then
            saw_icon01 = true
        elseif chip.text == "Clear" then
            clear_chip = chip
        end
    end
    T.check(saw_translate and not saw_icon01 and clear_chip ~= nil,
        "Search filters picker to matching icons and displays Clear button")

    created_chips = {}
    clear_chip.callback()
    local restored_icon01 = false
    for _, chip in ipairs(created_chips) do
        if chip.icon_file == pack_dir .. "/icon-01.svg" then
            restored_icon01 = true
            break
        end
    end
    T.check(restored_icon01, "tapping Clear restores full unfiltered icon list")

    -- Restore hidden_icons_dir before SVG currentColor check below
    plugin:setCustomIconsDirOverride(hidden_icons_dir)

    -- 8. resolveIconFile rewrites CSS currentColor SVGs to cached #000000 copies
    --    without touching the user's original file or normal #000000 / PNG icons.
    local svg_cache_root = tmp_root .. "/data"
    sh(string.format('mkdir -p "%s/cache/floatdict-svg"', svg_cache_root))
    package.loaded["datastorage"] = {
        getDataDir = function() return svg_cache_root end,
    }
    package.loaded["util"] = {
        makePath = function(p) sh(string.format('mkdir -p "%s"', p)) end,
    }
    package.loaded["ui/widget/container/centercontainer"] = { new = function(_, o) return o or {} end }
    package.loaded["ui/widget/container/framecontainer"] = { new = function(_, o) return o or {} end }
    package.loaded["ui/widget/container/inputcontainer"] = {
        extend = function(_, o) return o or {} end,
    }
    package.loaded["ui/widget/horizontalspan"] = { new = function(_, o) return o or {} end }
    package.loaded["ui/widget/iconwidget"] = { new = function(_, o) return o or {} end }
    package.loaded["ui/widget/textwidget"] = { new = function(_, o) return o or {} end }
    package.loaded["ui/gesturerange"] = { new = function(_, o) return o or {} end }
    package.loaded["ui/size"] = { padding = { button = 4 } }

    local RealButtonWidgets = dofile(T.plugin .. "/modules/button_widgets.lua")
    local tabler_svg = hidden_icons_dir .. "/tabler-arrow.svg"
    local tabler_content = '<svg stroke="currentColor" fill="none"><path d="M3 12h12"/></svg>'
    writeStubFile(tabler_svg, tabler_content)
    local black_svg = hidden_icons_dir .. "/plain-black.svg"
    writeStubFile(black_svg, '<svg stroke="#000000" fill="none"><path d="M3 12h12"/></svg>')

    T.check(RealButtonWidgets.resolveIconFile(black_svg) == black_svg,
        "SVG without currentColor is returned untouched")
    T.check(RealButtonWidgets.resolveIconFile(hidden_icons_dir .. "/Moon.PNG") == hidden_icons_dir .. "/Moon.PNG",
        "PNG icon is returned untouched")

    local resolved_tabler = RealButtonWidgets.resolveIconFile(tabler_svg)
    T.check(resolved_tabler ~= tabler_svg and resolved_tabler:sub(-4) == ".svg",
        "SVG with currentColor resolves to cached .svg copy")
    local fixed_content = T.readFile(resolved_tabler)
    T.check(fixed_content ~= nil and fixed_content:find('stroke="#000000"', 1, true) ~= nil
        and not fixed_content:lower():find("currentcolor", 1, true),
        "cached SVG replaces currentColor with #000000")
    T.check(T.readFile(tabler_svg) == tabler_content,
        "original user SVG file is never modified")

    -- 8b. U.fileExists uses lfs.attributes(..., "mode") == "file" without io.open,
    --     and resolveIconFile bounds its in-memory LRU cache to 128 entries.
    do
        local U_mod = dofile(T.plugin .. "/modules/utils.lua")
        local lfs_tbl = package.loaded["libs/libkoreader-lfs"]
        local orig_attr_fn = lfs_tbl.attributes
        local orig_open_fn = io.open
        local io_calls, attr_calls = 0, 0
        io.open = function(...)
            io_calls = io_calls + 1
            return orig_open_fn(...)
        end
        lfs_tbl.attributes = function(p, field)
            attr_calls = attr_calls + 1
            if p == black_svg then
                return field == "mode" and "file" or { mode = "file", modification = 1, size = 10 }
            end
            return nil
        end
        T.check(U_mod.fileExists(black_svg) == true, "U.fileExists returns true via lfs")
        T.check(U_mod.fileExists(hidden_icons_dir .. "/missing-file.svg") == false, "U.fileExists returns false via lfs")
        T.check(io_calls == 0 and attr_calls == 2, "U.fileExists skips io.open when lfs.attributes is available")

        io.open = orig_open_fn
        lfs_tbl.attributes = orig_attr_fn

        local lru_dir = hidden_icons_dir .. "/lru"
        os.execute('mkdir -p "' .. lru_dir .. '"')
        local first_svg = lru_dir .. "/icon_001.svg"
        for i = 1, 135 do
            writeStubFile(lru_dir .. string.format("/icon_%03d.svg", i), '<svg stroke="#000"/>')
        end
        -- Populate 135 entries so icon_001 is evicted (max cache size = 128).
        for i = 1, 135 do
            RealButtonWidgets.resolveIconFile(lru_dir .. string.format("/icon_%03d.svg", i))
        end
        -- Re-checking icon_001 must re-read from disk (not served from cache).
        local reopened = false
        io.open = function(p, mode)
            if p == first_svg then reopened = true end
            return orig_open_fn(p, mode)
        end
        RealButtonWidgets.resolveIconFile(first_svg)
        io.open = orig_open_fn
        T.check(reopened == true, "resolveIconFile evicts oldest entry beyond 128-entry LRU cap")
    end

    -- 9. Relative self.path (Kindle / Kobo / Android: "plugins/FloatDict.koplugin")
    --    must strip the relative default_dir prefix on save and resolve cleanly
    --    without doubling the path.
    local rel_plugin_dir = "plugins/FloatDict.koplugin"
    local rel_icons_dir = rel_plugin_dir .. "/floatingdictionary-images"
    local orig_file_exists_check = package.loaded["libs/libkoreader-lfs"].attributes
    -- Temporarily simulate a relative plugin install path without realpath
    local fake_rel_files = {
        [rel_icons_dir] = "directory",
        [rel_icons_dir .. "/FLECHA IZQUIERDA.svg"] = "file",
    }
    local orig_io_open = io.open
    io.open = function(p, mode)
        if fake_rel_files[p] == "file" then
            return {
                read = function() return "<svg/>" end,
                close = function() end,
            }
        end
        return orig_io_open(p, mode)
    end
    package.loaded["libs/libkoreader-lfs"].attributes = function(p, field)
        local m = fake_rel_files[p]
        if m then
            if field == "mode" then return m end
            return { mode = m }
        end
        return orig_file_exists_check(p, field)
    end

    local rel_plugin = setmetatable({ path = rel_plugin_dir }, Plugin)
    rel_plugin:setActionCustomIcon(C.ACTION_NAV_PREV, rel_icons_dir .. "/FLECHA IZQUIERDA.svg")
    T.check(settings[C.SETTING_ACTION_CUSTOM_ICONS][C.ACTION_NAV_PREV] == "FLECHA IZQUIERDA.svg",
        "relative self.path (Kindle/Kobo) normalizes bundled icon to bare filename")
    T.check(rel_plugin:getActionCustomIcon(C.ACTION_NAV_PREV) == rel_icons_dir .. "/FLECHA IZQUIERDA.svg",
        "relative self.path resolves bundled icon cleanly without doubling the path")

    -- Recovery: if a broken relative path was already persisted earlier, still resolve it
    settings[C.SETTING_ACTION_CUSTOM_ICONS][C.ACTION_NAV_PREV] = rel_icons_dir .. "/FLECHA IZQUIERDA.svg"
    T.check(rel_plugin:getActionCustomIcon(C.ACTION_NAV_PREV) == rel_icons_dir .. "/FLECHA IZQUIERDA.svg",
        "previously saved relative icon path still resolves gracefully")

    io.open = orig_io_open
    package.loaded["libs/libkoreader-lfs"].attributes = orig_file_exists_check

    -- 7. showButtonSettingsMenu paginates the Buttons tab on 800dp screens via ButtonBarEditor
    local screen = package.loaded["device"].screen
    local orig_h = screen.getHeight
    local orig_ui = package.loaded["ui/uimanager"]
    local orig_ic = package.loaded["ui/widget/container/inputcontainer"]
    local orig_font = package.loaded["ui/font"]
    local orig_tw = package.loaded["ui/widget/textwidget"]
    local orig_geom = package.loaded["ui/geometry"]
    local orig_gr = package.loaded["ui/gesturerange"]
    local orig_size = package.loaded["ui/size"]
    local orig_bb = package.loaded["ffi/blitbuffer"]
    local orig_is_touch = package.loaded["device"].isTouchDevice

    package.loaded["device"].isTouchDevice = function() return true end
    orig_bb.COLOR_WHITE = 0
    orig_bb.COLOR_GRAY_E = 14
    orig_bb.COLOR_LIGHT_GRAY = 12
    orig_bb.COLOR_DARK_GRAY = 6
    orig_bb.COLOR_GRAY = 8
    orig_bb.isColor8 = function() return true end
    orig_size.border = { thin = 1 }
    package.loaded["ui/font"] = { getFace = function(_, name, size) return { name = name, size = size } end }
    package.loaded["ui/widget/textwidget"] = {
        new = function(_, o)
            o.getSize = function() return { w = math.max(10, #(o.text or "") * 6), h = 16 } end
            o.paintTo = function() end
            o.free = function() end
            return o
        end,
    }
    package.loaded["ui/geometry"] = {
        new = function(cls, o)
            o = o or {}
            o.x = o.x or 0; o.y = o.y or 0; o.w = o.w or 0; o.h = o.h or 0
            o.notIntersectWith = function(a, b)
                return a.x < b.x or a.x >= b.x + b.w or a.y < b.y or a.y >= b.y + b.h
            end
            return o
        end,
    }
    package.loaded["ui/gesturerange"] = { new = function(_, o) return o end }
    package.loaded["ui/widget/container/inputcontainer"] = {
        extend = function(base, t)
            t = t or {}
            setmetatable(t, { __index = base })
            t.__index = t
            return t
        end,
        new = function(cls, o)
            o = o or {}
            setmetatable(o, { __index = cls })
            if o.init then o:init() end
            return o
        end,
    }
    orig_ui.setDirty = function() end
    screen.getHeight = function() return 800 end

    local actions = {}
    for i = 1, 15 do
        actions[i] = { id = "act_" .. i, label = "Action " .. i }
    end
    local paged_plugin = setmetatable({
        getOrderedActions = function() return actions end,
        getVisibleActions = function() return actions end,
        getActionById = function(_, id)
            for _, a in ipairs(actions) do
                if a.id == id then return a end
            end
        end,
        getActionOrderSetting = function()
            local ids = {}
            for i, a in ipairs(actions) do ids[i] = a.id end
            return ids
        end,
        setActionOrderSetting = function(_, ids)
            local by_id = {}
            for _, a in ipairs(actions) do by_id[a.id] = a end
            local next_actions = {}
            for i, id in ipairs(ids) do next_actions[i] = by_id[id] end
            actions = next_actions
        end,
        getActionButtonLabel = function(_, a) return a.id end,
        getActionIconSpec = function(_, a_id) return { text = a_id } end,
        getButtonDisplay = function() return C.BUTTON_DISPLAY_ICONS end,
        setButtonDisplay = function() end,
        getIconSet = function() return C.ICON_SET_LINE end,
        setIconSet = function() end,
        getCustomIconsDirOverride = function() return nil end,
        isShowExternalButtonsEnabled = function() return true end,
        setShowExternalButtonsEnabled = function() end,
        isActionVisible = function() return true end,
        setActionVisible = function() end,
        genFontFamilyMenu = function() return {} end,
        getPopupBorderThickness = function() return 1 end,
        getPopupBorderColor = function() return 0 end,
    }, Plugin)

    local editor = paged_plugin:showButtonSettingsMenu()
    local total_pages = math.ceil(#actions / editor.per_page)
    T.check(total_pages >= 2 and editor.buttons_page == 1, "Buttons tab paginates 15 actions at 800dp")
    local swipe_pos = package.loaded["ui/geometry"]:new({ x = editor.ox + 20, y = editor.oy + 20 })
    editor:onSwipe(nil, { pos = swipe_pos, direction = "west" })
    T.check(editor.buttons_page == 2, "Buttons tab shows page 2 after swipe west")
    local first_page2_id = actions[editor.per_page + 1].id
    editor.move_visible_action(first_page2_id, -1)
    editor:followAction(first_page2_id)
    T.check(editor.buttons_page == 1, "moving first row of page 2 up follows it back to page 1")
    editor:onSwipe(nil, { pos = swipe_pos, direction = "east" })
    T.check(editor.buttons_page == 1, "swipe east is a no-op on page 1")
    editor:onClose()

    package.loaded["ui/widget/container/inputcontainer"] = orig_ic
    package.loaded["ui/font"] = orig_font
    package.loaded["ui/widget/textwidget"] = orig_tw
    package.loaded["ui/geometry"] = orig_geom
    package.loaded["ui/gesturerange"] = orig_gr
    package.loaded["ui/size"] = orig_size
    package.loaded["device"].isTouchDevice = orig_is_touch
    screen.getHeight = orig_h
end)

cleanup()
if not ok_all then
    error(run_err)
end

T.finish("test_custom_icons")
