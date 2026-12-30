--[[--
Unit tests for modules/floating_translate.lua and shared CardRenderer:
  - default ON toggle, default Google engine, independent persistence/flush
  - apikeys.lua loader (trims/ignores whitespace, settings override file)
  - RTL detection (text & language code)
  - DeepL (:fx free vs Pro, iw -> HE, header auth)
  - Gemini (x-goog-api-key header, no ?key= URL, thinkingConfig only for
    gemini-3*, ignores thought parts, Hebrew niqqud scoped to he/iw only)
  - fallback chain (Gemini -> DeepL -> Google, DeepL -> Google, Google only)
  - Translator.showTranslation hook: bypass when OFF or detailed_view==false,
    no auto-clipboard, selected_text_backup, Copy copies translation, Details
    escalates to native Translator, Dict restores cascade context, all 4 styles
--]]
local HERE = arg[0]:match("^(.*)/") or "."
package.path = HERE .. "/?.lua;" .. package.path
local T = require("common")

local settings = {}
local flush_count = 0
G_reader_settings = {
    readSetting = function(_, k) return settings[k] end,
    saveSetting = function(_, k, v) settings[k] = v end,
    delSetting = function(_, k) settings[k] = nil end,
    nilOrTrue = function(_, k) return settings[k] ~= false end,
    isTrue = function(_, k) return settings[k] == true end,
    flush = function() flush_count = flush_count + 1 end,
}

local clipboard = nil
local shown_popups = {}
local closed_popups = {}
local notified = {}
local orig_translator_calls = {}
local events_fired = {}

package.loaded["device"] = {
    screen = {
        scaleBySize = function(_, n) return math.floor(n * 2) end,
        getWidth = function() return 1080 end,
        getHeight = function() return 1440 end,
        getSize = function() return { w = 1080, h = 1440 } end,
    },
    input = {
        setClipboardText = function(txt) clipboard = txt end,
    },
    isTouchDevice = function() return true end,
    hasKeys = function() return false end,
}
package.loaded["ui/uimanager"] = {
    show = function(_, w) table.insert(shown_popups, w) end,
    close = function(_, w) table.insert(closed_popups, w) end,
    scheduleIn = function() end,
    setDirty = function() end,
}
package.loaded["ui/event"] = { new = function(_, name, ...) return { name = name, args = { ... } } end }
package.loaded["ui/widget/inputdialog"] = { new = function(_, o) return o end }
package.loaded["ui/network/manager"] = {
    willRerunWhenOnline = function() return false end,
    runWhenOnline = function(_, fn) fn() end,
}
package.loaded["ui/trapper"] = {
    wrap = function(_, fn) return fn() end,
    dismissableRunInSubprocess = function(_, fn) return true, fn() end,
}
local Translator = {
    showTranslation = function(_, text, detailed_view, source_lang, target_lang, ui_highlight, index)
        table.insert(orig_translator_calls, {
            text = text,
            detailed_view = detailed_view,
            source_lang = source_lang,
            target_lang = target_lang,
            ui_highlight = ui_highlight,
            index = index,
        })
    end,
    getTargetLanguage = function() return "it" end,
    getSourceLanguage = function() return "en" end,
    getLanguageName = function(_, code)
        if code == "it" then return "Italian", true end
        if code == "he" then return "Hebrew", true end
        if code == "fr" then return "French", true end
        return code, false
    end,
    genSettingsMenu = function()
        return {
            text = "Translation settings",
            sub_item_table = {
                { text = "Translate from book language" },
                { text = "Translate from", sub_item_table = { { text_func = function() return "English (en)" end } } },
                {
                    text_func = function() return "Translate to: Italian" end,
                    sub_item_table = {
                        {
                            text_func = function() return "French (fr)" end,
                            checked_func = function() return settings.translator_to_language == "fr" end,
                            radio = true,
                            callback = function() settings.translator_to_language = "fr" end,
                        },
                        {
                            text_func = function() return "Italian (it)" end,
                            checked_func = function() return (settings.translator_to_language or "it") == "it" end,
                            radio = true,
                            callback = function() settings.translator_to_language = "it" end,
                        },
                    },
                },
            },
        }
    end,
    translate = function(_, q, dst, src) return "google:" .. q .. ":" .. tostring(src) .. "->" .. tostring(dst) end,
}
package.loaded["ui/translator"] = Translator
package.loaded["ui/font"] = { getFace = function() return { name = "cfont" } end }
package.loaded["ffi/blitbuffer"] = {
    COLOR_WHITE = 255,
    COLOR_BLACK = 0,
    COLOR_GRAY = 128,
    COLOR_LIGHT_GRAY = 200,
    Color8 = function(v) return v end,
}
package.loaded["ui/size"] = { border = { thin = 1 }, padding = { button = 4 } }
package.loaded["ffi/util"] = {
    template = function(fmt, ...)
        local args = { ... }
        return (fmt:gsub("%%(%d+)", function(i) return tostring(args[tonumber(i)] or "") end))
    end,
}

local captured_popups = {}
local fake_popup_mod = {
    new = function(_, o)
        table.insert(captured_popups, o)
        return o
    end,
}

local function requireLocal(name)
    local key = "floatingdictionary." .. name
    if package.loaded[key] == nil then
        if name == "modules/popup_widget" then
            package.loaded[key] = fake_popup_mod
        else
            package.loaded[key] = assert(dofile(T.plugin .. "/" .. name .. ".lua"))
        end
    end
    return package.loaded[key]
end
package.loaded["floatingdictionary._require"] = requireLocal

local C = requireLocal("modules/constants")
local FT = requireLocal("modules/floating_translate")

-- 1. Pure helpers: RTL
T.check(FT.isRtlText("שלום עולם") == true, "Hebrew detected as RTL")
T.check(FT.isRtlText("مرحبا") == true, "Arabic detected as RTL")
T.check(FT.isRtlText("Hello world") == false, "English detected as LTR")
T.check(FT.isRtlLang("he") == true, "he lang RTL")
T.check(FT.isRtlLang("he-IL") == true, "he-IL lang RTL")
T.check(FT.isRtlLang("ar") == true, "ar lang RTL")
T.check(FT.isRtlLang("it") == false, "it lang LTR")

-- 2. apikeys.lua loader
local tmpdir = "/tmp/floatdict_apikeys_test_" .. tostring(os.time())
os.execute('mkdir -p "' .. tmpdir .. '"')
local f = assert(io.open(tmpdir .. "/apikeys.lua", "w"))
f:write('return { gemini = "  gm-key  ", deepl = " ", gemini_model = "gemini-3.1-flash-lite" }\n')
f:close()
local loaded_keys = FT.loadApiKeysFromFile(tmpdir)
T.check(loaded_keys.gemini == "gm-key", "apikeys.lua trims gemini key")
T.check(loaded_keys.deepl == nil, "apikeys.lua ignores whitespace-only deepl key")
T.check(loaded_keys.gemini_model == "gemini-3.1-flash-lite", "apikeys.lua loads gemini_model")
T.rmrf(tmpdir)

-- 3. DeepL
do
    local seen_url, seen_headers, seen_payload
    local res, err = FT.translateDeepL("hello", "iw", "abc:fx", function(url, headers, payload)
        seen_url, seen_headers, seen_payload = url, headers, payload
        return { translations = { { text = "שלום" } } }
    end)
    T.check(res == "שלום" and err == nil, "DeepL free succeeds")
    T.check(seen_url == "https://api-free.deepl.com/v2/translate", "DeepL :fx hits free endpoint")
    T.check(seen_headers.Authorization == "DeepL-Auth-Key abc:fx", "DeepL sends auth header")
    T.check(seen_payload.target_lang == "HE", "DeepL maps iw -> HE")

    FT.translateDeepL("hello", "it", "pro-key", function(url)
        seen_url = url
        return { translations = { { text = "ciao" } } }
    end)
    T.check(seen_url == "https://api.deepl.com/v2/translate", "DeepL Pro hits pro endpoint")

    local r2, e2 = FT.translateDeepL("hello", "it", "   ", function() return nil end)
    T.check(r2 == nil and e2 ~= nil, "DeepL rejects blank key")
end

-- 4. Gemini
do
    local seen_url, seen_headers, seen_payload
    local res = FT.translateGemini("ciao", "it", "gem-123", "gemini-3.5-flash-lite", function(url, headers, payload)
        seen_url, seen_headers, seen_payload = url, headers, payload
        return {
            candidates = { {
                content = {
                    parts = {
                        { text = "thinking...", thought = true },
                        { text = "hello" },
                    },
                },
            } },
        }
    end, "Italian")
    T.check(res == "hello", "Gemini joins non-thought parts only")
    T.check(not seen_url:find("key=", 1, true), "Gemini API key not placed in URL query string")
    T.check(seen_url:find("gemini%-3%.5%-flash%-lite:generateContent") ~= nil, "Gemini uses default 3.5 flash-lite model")
    T.check(seen_headers["x-goog-api-key"] == "gem-123", "Gemini sends x-goog-api-key header")
    T.check(seen_payload.generationConfig.thinkingConfig.thinkingLevel == "minimal", "Gemini 3 sets minimal thinkingLevel")
    T.check(not seen_payload.systemInstruction.parts[1].text:find("niqqud", 1, true), "Gemini omits niqqud prompt for Italian")

    FT.translateGemini("ciao", "it", "gem-123", "gemini-2.0-flash", function(_, _, payload)
        seen_payload = payload
        return { candidates = { { content = { parts = { { text = "hi" } } } } } }
    end, "Italian")
    T.check(seen_payload.generationConfig.thinkingConfig == nil, "Non-gemini-3 model omits thinkingConfig")

    local he_res = FT.translateGemini("hello", "he", "gem-123", nil, function(_, _, payload)
        seen_payload = payload
        return { candidates = { { content = { parts = { { text = "שָׁלוֹם" } } } } } }
    end, "Hebrew")
    T.check(seen_payload.systemInstruction.parts[1].text:find("niqqud", 1, true) ~= nil, "Gemini includes niqqud instruction for Hebrew")
    T.check(he_res == "שלום", "Gemini strips Hebrew niqqud for Hebrew target")
end

-- 5. Fallback chain
do
    local g_fn = function(q) return "G:" .. q end
    local r1 = FT.translateWithFallback({
        text = "book",
        target_lang = "it",
        engine = C.TRANSLATE_ENGINE_GEMINI,
        keys = { gemini = "g", deepl = "d" },
        google_fn = g_fn,
        http_post = function(url)
            if url:find("generativelanguage", 1, true) then
                return nil, "HTTP 429"
            end
            return { translations = { { text = "libro" } } }
        end,
    })
    T.check(r1.text == "libro" and r1.engine_label == "DeepL (Fallback)", "Gemini failure falls back to DeepL")

    local r2 = FT.translateWithFallback({
        text = "book",
        target_lang = "it",
        engine = C.TRANSLATE_ENGINE_GEMINI,
        keys = { gemini = "g", deepl = "d" },
        google_fn = g_fn,
        http_post = function() return nil, "HTTP 500" end,
    })
    T.check(r2.text == "G:book" and r2.engine_label == "Google Translate (Fallback)", "Gemini+DeepL failure falls back to Google")

    local r3 = FT.translateWithFallback({
        text = "book",
        target_lang = "it",
        engine = C.TRANSLATE_ENGINE_DEEPL,
        keys = { deepl = "d" },
        google_fn = g_fn,
        http_post = function() return nil, "HTTP 403" end,
    })
    T.check(r3.text == "G:book" and r3.engine_label == "Google Translate (Fallback)", "DeepL failure falls back to Google")

    local r4 = FT.translateWithFallback({
        text = "book",
        target_lang = "it",
        engine = C.TRANSLATE_ENGINE_GOOGLE,
        google_fn = g_fn,
    })
    T.check(r4.text == "G:book" and r4.engine_label == "Google Translate", "Google default works")
end

-- 6. Plugin integration & Translator.showTranslation hook
local restored_ctx = nil
local plugin = {
    ui = {
        dictionary = {},
        handleEvent = function(_, ev) table.insert(events_fired, ev) end,
    },
    getFontFamilyOverride = function() return nil end,
    getPopupFontSize = function() return 20 end,
    getPopupStyle = function() return settings._style or C.POPUP_STYLE_CLASSIC end,
    isMinimalModeEnabled = function() return false end,
    isKindleTabIconsEnabled = function() return false end,
    isPinCloseRightEnabled = function() return true end,
    getCardHeightRatio = function() return 0.38 end,
    isCardHeightFixed = function() return false end,
    getActionCustomIcon = function() return nil end,
    getPopupBorderThickness = function() return 1 end,
    getPopupBorderColor = function() return 0 end,
    getInterfaceFontSize = function() return 20 end,
    getPopupPositionMode = function() return C.POPUP_POSITION_NEAR_WORD end,
    getKindleTopBarHeight = function() return 40 end,
    getKindleBottomBarHeight = function() return 46 end,
    notify = function(_, msg) table.insert(notified, msg) end,
    restoreCascadeContext = function(_, ctx) restored_ctx = ctx; return true end,
    lookupSelectedWord = function() return true end,
    lookupWikipedia = function() return true end,
    addSelectionToWordReview = function() return true end,
    highlightSelection = function() return true end,
}
FT.attach(plugin)

T.check(plugin:isFloatingTranslateEnabled() == true, "Floating Translate defaults to ON")
T.check(plugin:getTranslateEngine() == C.TRANSLATE_ENGINE_GOOGLE, "Default engine is Google Translate")
T.check(plugin:getTranslateGeminiModel() == "gemini-3.5-flash-lite", "Default Gemini model is gemini-3.5-flash-lite")

plugin:setFloatingTranslateEnabled(false)
T.check(plugin:isFloatingTranslateEnabled() == false and flush_count > 0, "Disabling Floating Translate persists and flushes")

plugin:patchTranslator()

-- Toggle OFF -> passes through to original Translator
Translator:showTranslation("hello", true, "en", "it", nil, nil)
T.check(#orig_translator_calls == 1 and #captured_popups == 0, "Toggle OFF routes to native Translator")

-- Toggle ON + detailed_view == false (onTranslateCurrentPage) -> passes through to native
plugin:setFloatingTranslateEnabled(true)
Translator:showTranslation("whole page text", false, "en", "it", nil, nil)
T.check(#orig_translator_calls == 2 and #captured_popups == 0, "detailed_view==false routes to native TextViewer")

-- Toggle ON + detailed_view == true -> floating card across all 4 styles, NO auto-clipboard
local fake_hl = {
    selected_text = nil,
    selected_text_backup = {
        text = "hello world",
        pos0 = { x = 1 },
        pos1 = { x = 2 },
        sboxes = { { x = 10, y = 200, w = 100, h = 24 } },
    },
}
for _, style in ipairs({ C.POPUP_STYLE_CLASSIC, C.POPUP_STYLE_KOBO, C.POPUP_STYLE_KOBO_COMPACT, C.POPUP_STYLE_KINDLE }) do
    settings._style = style
    clipboard = "EXISTING"
    captured_popups = {}
    plugin._pending_bridge_ctx = { cascade_ctx = { id = "dict_ctx" }, boxes = { { x = 10, y = 200, w = 100, h = 24 } } }
    Translator:showTranslation("hello world", true, "en", "it", fake_hl, nil)
    T.check(#captured_popups == 1, style .. ": floating translate card opened")
    T.check(clipboard == "EXISTING", style .. ": does NOT overwrite clipboard automatically")
    local p = captured_popups[1]
    T.check(p.style_id == style, style .. ": style applied")
    T.check(T.contains(p.html_body, "google:hello world:en-&gt;it"), style .. ": translated text rendered")

    if style == C.POPUP_STYLE_CLASSIC then
        -- Copy action copies translated text
        local copy_act, details_act, dict_act
        for _, a in ipairs(p.actions) do
            if a.spec and a.spec.text == "Copy" then copy_act = a end
            if a.spec and a.spec.text == "Details" then details_act = a end
            if a.id == C.ACTION_SEARCH_DICT then dict_act = a end
        end
        T.check(copy_act ~= nil and details_act ~= nil and dict_act ~= nil, "Classic card exposes Copy, Details, Dict")
        copy_act.callback()
        T.check(clipboard == "google:hello world:en->it", "Copy copies translated text, not source text")
        local before_orig = #orig_translator_calls
        details_act.callback()
        T.check(#orig_translator_calls == before_orig + 1, "Details opens native Translator")
        dict_act.callback()
        T.check(restored_ctx and restored_ctx.id == "dict_ctx", "Dict pivot restores previous cascade context")
    elseif style == C.POPUP_STYLE_KOBO_COMPACT then
        T.check(p.header_word == "hello world", "Kobo Compact populates native header_word")
    elseif style == C.POPUP_STYLE_KINDLE then
        T.check(type(p.kindle_tabs) == "table" and p.kindle_tabs[1].active == true, "Kindle builds top tabs with Translate active")
    end
end

-- Menu includes Translate controls and Target language shortcut (reuses Translator:genSettingsMenu)
local menu = plugin:genTranslateMenu()
T.check(#menu == 7, "genTranslateMenu exposes 7 items (toggle, engine, target lang, 2 keys, model, header; no separate Buttons)")
T.check(menu[3].text_func() == "Target language: Italian", "genTranslateMenu item 3 shows Target language: Italian")
local lang_items = menu[3].sub_item_table_func()
T.check(#lang_items == 2 and lang_items[1].text_func() == "French (fr)" and lang_items[1].radio == true,
    "Target language submenu reuses KOReader Translator target language items")
local flushes_before = flush_count
lang_items[1].callback()
T.check(settings.translator_to_language == "fr" and flush_count > flushes_before,
    "Target language callback updates translator_to_language and flushes settings")
settings.translator_to_language = nil
for _idx, item in ipairs(menu) do
    local label = item.text_func and item.text_func() or ""
    T.check(label ~= "Buttons", "genTranslateMenu omits separate Buttons entry")
end
for idx, item in ipairs(menu) do
    if item.text_func then
        local label = item.text_func()
        T.check(type(label) == "string" and label ~= "", "genTranslateMenu item " .. idx .. " text_func returns label")
    end
    if item.sub_item_table_func then
        for sidx, sub in ipairs(item.sub_item_table_func()) do
            if sub.text_func then
                local slabel = sub.text_func()
                T.check(type(slabel) == "string" and slabel ~= "", "genTranslateMenu sub " .. idx .. "." .. sidx .. " text_func returns label")
            end
        end
    end
end
T.check(T.contains(menu[4].text_func(), "not set"), "DeepL key label handles unset key without shadowing _")
T.check(T.contains(menu[5].text_func(), "not set"), "Gemini key label handles unset key without shadowing _")
plugin:setTranslateApiKey(C.TRANSLATE_ENGINE_DEEPL, "abc:fx")
plugin:setTranslateApiKey(C.TRANSLATE_ENGINE_GEMINI, "gem-123")
T.check(T.contains(menu[4].text_func(), "saved"), "DeepL key label reports saved key")
T.check(T.contains(menu[5].text_func(), "saved"), "Gemini key label reports saved key")
plugin:setTranslateApiKey(C.TRANSLATE_ENGINE_DEEPL, "")
plugin:setTranslateApiKey(C.TRANSLATE_ENGINE_GEMINI, "")

-- Footer language formatting omits dangling arrow when source_lang is nil or "auto"
for _, src_val in ipairs({ false, "auto" }) do
    settings._style = C.POPUP_STYLE_CLASSIC
    captured_popups = {}
    plugin:showFloatingTranslationCard({
        source_text = "hello",
        translated_text = "ciao",
        engine_label = "Google Translate",
        source_lang = src_val or nil,
        target_lang = "it",
    })
    T.check(T.contains(captured_popups[1].html_body, "Google Translate \xC2\xB7 IT"),
        "source_lang=" .. tostring(src_val) .. " formats as 'Google Translate · IT'")
    T.check(not T.contains(captured_popups[1].html_body, "\xE2\x86\x92 IT"),
        "source_lang=" .. tostring(src_val) .. " omits dangling arrow")
end
captured_popups = {}
plugin:showFloatingTranslationCard({
    source_text = "hello",
    translated_text = "ciao",
    engine_label = "Google Translate",
    source_lang = "en",
    target_lang = "it",
})
T.check(T.contains(captured_popups[1].html_body, "Google Translate \xC2\xB7 EN \xE2\x86\x92 IT"),
    "explicit source_lang formats as 'Google Translate · EN → IT'")

-- Custom inherited/override actions (incl. Add Note, Edit, Search, History, Vocab, Settings)
do
    local called = {}
    local tr_order = {
        C.ACTION_TRANSLATE_DETAILS,
        C.SMALL_MENU_ACTION_ADD_NOTE,
        C.ACTION_HIGHLIGHT,
        C.ACTION_SEARCH_BOOK,
        C.ACTION_EDIT_WORD,
        C.ACTION_LOOKUP_HISTORY,
        C.ACTION_OPEN_VOCAB,
        C.ACTION_SETTINGS,
        C.ACTION_TRANSLATE_COPY,
        C.ACTION_WIKI_FULL,
        C.ACTION_CLOSE_POPUP,
    }
    local custom_plugin = setmetatable({
        getContextVisibleActions = function(_, ctx)
            T.check(ctx == "translate", "translate requests translate context actions")
            local out = {}
            for _, id in ipairs(tr_order) do
                out[#out + 1] = { id = id }
            end
            return out
        end,
        addNoteForSelection = function() called.note = true; return true end,
        showSearchDialog = function(_, txt) called.search = txt; return true end,
        showEditWordDialog = function(_, _, txt) called.edit = txt; return true end,
        showLookupHistory = function() called.history = true; return true end,
        openVocabBuilder = function() called.vocab = true; return true end,
        onFloatDictOpenMenu = function() called.settings = true; return true end,
        getActionIconSpec = function(_, id)
            if id == C.ACTION_TRANSLATE_COPY then
                return { icon_file = "floatingdictionary-images/Copy.svg" }
            elseif id == C.ACTION_TRANSLATE_DETAILS then
                return { icon_file = "floatingdictionary-images/Details.svg" }
            end
            return { text = id }
        end,
    }, { __index = plugin })
    FT.attach(custom_plugin)
    captured_popups = {}
    custom_plugin:showFloatingTranslationCard({
        source_text = "hello",
        translated_text = "ciao",
        engine_label = "Google Translate",
        source_lang = "en",
        target_lang = "it",
        ui_highlight = fake_hl,
    })
    local acts = captured_popups[1].actions
    T.check(#acts == 10
        and acts[1].id == C.ACTION_TRANSLATE_DETAILS
        and acts[2].id == C.SMALL_MENU_ACTION_ADD_NOTE
        and acts[3].id == C.ACTION_HIGHLIGHT
        and acts[4].id == C.ACTION_SEARCH_BOOK
        and acts[5].id == C.ACTION_EDIT_WORD
        and acts[6].id == C.ACTION_LOOKUP_HISTORY
        and acts[7].id == C.ACTION_OPEN_VOCAB
        and acts[8].id == C.ACTION_SETTINGS
        and acts[9].id == C.ACTION_TRANSLATE_COPY
        and acts[10].id == C.ACTION_CLOSE_POPUP,
        "translate card wires all compatible inherited actions and omits wiki_full")
    T.check(acts[1].spec.icon_file == "floatingdictionary-images/Details.svg",
        "translate Details button uses Details.svg icon spec")
    T.check(acts[9].spec.icon_file == "floatingdictionary-images/Copy.svg",
        "translate Copy button uses Copy.svg icon spec")
    acts[2].callback()
    acts[4].callback()
    acts[5].callback()
    acts[6].callback()
    acts[7].callback()
    acts[8].callback()
    T.check(called.note and called.search == "hello" and called.edit == "hello"
        and called.history and called.vocab and called.settings,
        "translate inherited action callbacks invoke plugin handlers")
end

-- External plugin buttons (ext:*) adapter: context fields, clean close, pcall guard, Kindle tabs
do
    local EP = requireLocal("modules/external_plugins")
    local received_ctx = nil
    local ok_calls, bad_calls = 0, 0
    local closed_all = 0
    local tr_notified = {}
    local tr_ui = {
        handleEvent = function() return false end,
        dictionary = {
            _dict_buttons = {
                ai_ok = {
                    id = "ai_ok",
                    text = "AI Ask",
                    callback = function(fp)
                        ok_calls = ok_calls + 1
                        received_ctx = {
                            word = fp.word,
                            lookupword = fp.lookupword,
                            definition = fp.definition,
                            is_wiki = fp.is_wiki,
                            is_wiki_fullpage = fp.is_wiki_fullpage,
                            lang_in = fp.lang_in,
                            lang_out = fp.lang_out,
                            pos0 = fp.pos0,
                            pos1 = fp.pos1,
                            shw_widget = fp.shw_widget,
                            dictionary = fp.dictionary,
                        }
                    end,
                },
                ai_bad = {
                    id = "ai_bad",
                    text = "Broken",
                    callback = function()
                        bad_calls = bad_calls + 1
                        error("unsupported widget field")
                    end,
                },
            },
        },
        highlight = fake_hl,
    }
    local ext_plugin = setmetatable({
        ui = tr_ui,
        notify = function(_, msg) table.insert(tr_notified, msg) end,
        closeAllCards = function() closed_all = closed_all + 1 end,
        getContextVisibleActions = function(_, ctx)
            T.check(ctx == "translate", "translate ext:* requests translate context actions")
            return {
                { id = "ext:ai_ok", ext_key = "ai_ok", kind = "external_button", label = "AI Ask", short_label = "AI" },
                { id = "ext:ai_bad", ext_key = "ai_bad", kind = "external_button", label = "Broken", short_label = "BR" },
                { id = C.ACTION_CLOSE_POPUP },
            }
        end,
        getActionIconSpec = function(_, id)
            if id == "ext:ai_ok" then
                return { icon_file = "floatingdictionary-images/AI.svg" }
            end
            return { text = id }
        end,
        isShowExternalButtonsEnabled = function() return true end,
    }, { __index = plugin })
    EP.attach(ext_plugin)
    FT.attach(ext_plugin)

    plugin:closeTranslatePopup()
    -- Standard card style
    captured_popups = {}
    ext_plugin:showFloatingTranslationCard({
        source_text = "serendipity",
        translated_text = "serendipità",
        engine_label = "Google Translate",
        source_lang = "en",
        target_lang = "it",
        ui_highlight = fake_hl,
    })
    local pop = captured_popups[1]
    pop.htmlwidget = { kind = "tr_html" }
    T.check(#pop.actions == 3 and pop.actions[1].id == "ext:ai_ok" and pop.actions[2].id == "ext:ai_bad",
        "translate card includes ext:* actions in footer order")
    T.check(pop.actions[1].keep_open == true,
        "translate ext:* action sets keep_open so callback sees live card state")
    T.check(pop.actions[1].spec.icon_file == "floatingdictionary-images/AI.svg",
        "translate ext:* action resolves real FloatDict icon spec")

    -- Incompatible plugin error is caught, notifies discreetly, keeps card open
    tr_notified = {}
    closed_popups = {}
    pop.actions[2].callback()
    T.check(bad_calls == 1 and #tr_notified == 1 and tr_notified[1] == "Action not supported in this view.",
        "incompatible ext:* on Translate notifies discreetly without crashing")
    T.check(ext_plugin.translate_popup == pop,
        "incompatible ext:* failure keeps Translate card open")

    -- Compatible plugin receives source_text / translated_text / backup positions / lazy shw_widget, then closes card cleanly
    pop.actions[1].callback()
    T.check(ok_calls == 1 and received_ctx ~= nil, "compatible ext:* callback executed on Translate")
    T.check(received_ctx.word == "serendipity" and received_ctx.lookupword == "serendipity"
        and received_ctx.definition == "serendipità"
        and received_ctx.is_wiki == false and received_ctx.is_wiki_fullpage == false
        and received_ctx.lang_in == "en" and received_ctx.lang_out == "it"
        and received_ctx.dictionary == "Google Translate"
        and received_ctx.pos0 ~= nil and received_ctx.pos1 ~= nil
        and received_ctx.shw_widget == pop.htmlwidget,
        "Translate ext:* adapter populates word, definition, langs, backup selection, and live shw_widget")
    T.check(ext_plugin.translate_popup == nil and closed_all == 1,
        "compatible ext:* closes Translate card cleanly after execution")

    -- Kindle tabs include ext:*
    local prev_style = settings._style
    settings._style = C.POPUP_STYLE_KINDLE
    captured_popups = {}
    ext_plugin:showFloatingTranslationCard({
        source_text = "hello",
        translated_text = "ciao",
        engine_label = "Google Translate",
        source_lang = "en",
        target_lang = "it",
        ui_highlight = fake_hl,
    })
    local ktabs = captured_popups[1].kindle_tabs
    T.check(ktabs ~= nil and ktabs[2] ~= nil and ktabs[2].id == "ext:ai_ok"
        and ktabs[3] ~= nil and ktabs[3].id == "ext:ai_bad",
        "Kindle Translate tab row includes ext:* buttons")
    settings._style = prev_style
end

-- User close (X / tap outside / Back / swipe) clears card, cascade state, and reader highlight;
-- internal pivots preserve selection for the next card/view.
do
    local clear_calls = {}
    local hl_clears = 0
    local sel_clears = 0
    local bridge_closes = 0
    local orig_hl = {
        hold_pos = { x = 10, y = 20 },
        selected_text = { text = "bollitore", pos0 = { x = 1 }, pos1 = { x = 2 } },
        clear = function(self)
            hl_clears = hl_clears + 1
            self.hold_pos = nil
            self.selected_text = nil
        end,
    }
    local fake_dict = { highlight = orig_hl }
    local close_plugin = setmetatable({
        ui = {
            dictionary = fake_dict,
            highlight = orig_hl,
            handleEvent = function(_, ev) table.insert(events_fired, ev) end,
        },
        scheduleClearOriginalHighlight = function(_, d)
            table.insert(clear_calls, d)
            if d and d.highlight then d.highlight:clear() end
            sel_clears = sel_clears + 1
        end,
    }, { __index = plugin })
    FT.attach(close_plugin)

    local function resetState()
        clear_calls = {}
        hl_clears = 0
        sel_clears = 0
        bridge_closes = 0
        orig_hl.hold_pos = { x = 10, y = 20 }
        orig_hl.selected_text = { text = "bollitore", pos0 = { x = 1 }, pos1 = { x = 2 } }
        fake_dict.highlight = orig_hl
        close_plugin.cascade_history = { { word = "bollitore" } }
        close_plugin.cascade_dict_self = fake_dict
        close_plugin.selection_snapshot = { selected_text = orig_hl.selected_text }
        captured_popups = {}
    end

    -- 1. Dismiss via close_preview_callback (tap outside / Back / swipe / auto X)
    settings._style = C.POPUP_STYLE_CLASSIC
    resetState()
    close_plugin:showFloatingTranslationCard({
        source_text = "bollitore",
        translated_text = "kettle",
        engine_label = "Google Translate",
        source_lang = "it",
        target_lang = "en",
        ui_highlight = false,
        bridge_close_callback = function() bridge_closes = bridge_closes + 1 end,
    })
    local p_close = captured_popups[1]
    p_close.close_preview_callback()
    p_close.close_preview_callback()
    T.check(close_plugin.translate_popup == nil, "Translate close_preview_callback closes popup")
    T.check(#clear_calls == 1 and clear_calls[1] == fake_dict, "Translate close_preview_callback calls scheduleClearOriginalHighlight once with cascade_dict_self")
    T.check(hl_clears == 1 and sel_clears == 1 and bridge_closes == 1, "Translate close_preview_callback clears highlight, selection, and bridge callback once")
    T.check(orig_hl.hold_pos == nil and orig_hl.selected_text == nil, "Translate close_preview_callback clears reader hold_pos and selected_text")
    T.check(#close_plugin.cascade_history == 0 and close_plugin.cascade_dict_self == nil and close_plugin.selection_snapshot == nil,
        "Translate close_preview_callback clears cascade_history, cascade_dict_self, and selection_snapshot")

    -- 2. Dismiss via ACTION_CLOSE_POPUP button with nil bridge_close_callback (Dict -> Translate flow)
    resetState()
    close_plugin:showFloatingTranslationCard({
        source_text = "bollitore",
        translated_text = "kettle",
        engine_label = "Google Translate",
        source_lang = "it",
        target_lang = "en",
        ui_highlight = false,
    })
    local close_btn
    for _, a in ipairs(captured_popups[1].actions) do
        if a.id == C.ACTION_CLOSE_POPUP then close_btn = a end
    end
    T.check(close_btn ~= nil, "Translate exposes ACTION_CLOSE_POPUP button")
    close_btn.callback()
    T.check(close_plugin.translate_popup == nil and #clear_calls == 1 and hl_clears == 1,
        "Translate Close button clears popup and highlight even when bridge_close_callback is nil")
    T.check(close_plugin.selection_snapshot == nil and close_plugin.cascade_dict_self == nil,
        "Translate Close button clears selection_snapshot and cascade_dict_self")

    -- 3. Fallback path without scheduleClearOriginalHighlight clears highlight:clear() and clearSelection()
    local fb_hl_clears, fb_sel_clears = 0, 0
    local fb_hl = {
        hold_pos = { x = 5, y = 5 },
        clear = function(self) fb_hl_clears = fb_hl_clears + 1; self.hold_pos = nil end,
    }
    local fb_plugin = setmetatable({
        ui = { dictionary = { highlight = fb_hl }, highlight = fb_hl },
        clearSelection = function() fb_sel_clears = fb_sel_clears + 1 end,
    }, { __index = plugin })
    FT.attach(fb_plugin)
    fb_plugin.selection_snapshot = { selected_text = { text = "bollitore" } }
    captured_popups = {}
    fb_plugin:showFloatingTranslationCard({
        source_text = "bollitore",
        translated_text = "kettle",
        engine_label = "Google Translate",
        source_lang = "it",
        target_lang = "en",
        ui_highlight = fb_hl,
    })
    captured_popups[1].close_preview_callback()
    T.check(fb_hl_clears == 1 and fb_sel_clears == 1 and fb_hl.hold_pos == nil and fb_plugin.selection_snapshot == nil,
        "Translate fallback cleanup invokes highlight:clear() and clearSelection()")

    -- 4. Internal pivots (Dict, Wiki, Details) preserve selection and do NOT clear highlight
    for _, target_id in ipairs({ C.ACTION_SEARCH_DICT, C.ACTION_WIKIPEDIA, C.ACTION_TRANSLATE_DETAILS }) do
        resetState()
        close_plugin:showFloatingTranslationCard({
            source_text = "bollitore",
            translated_text = "kettle",
            engine_label = "Google Translate",
            source_lang = "it",
            target_lang = "en",
            cascade_ctx = { id = "dict_ctx" },
            ui_highlight = orig_hl,
        })
        local pivot_btn
        for _, a in ipairs(captured_popups[1].actions) do
            if a.id == target_id then pivot_btn = a end
        end
        T.check(pivot_btn ~= nil, "Translate exposes pivot " .. target_id)
        pivot_btn.callback()
        T.check(#clear_calls == 0 and hl_clears == 0 and close_plugin.selection_snapshot ~= nil,
            "Translate pivot " .. target_id .. " preserves selection and does not clear highlight")
    end
end

-- Multi-line selection from ReaderHighlight:onTranslateText (KOReader v2026.07.2 passes boolean ui_highlight=true)
do
    local hl_dialog = { tag = "selection_menu" }
    local multiline_boxes = {
        { x = 40, y = 780, w = 820, h = 36 },
        { x = 40, y = 822, w = 760, h = 36 },
        { x = 40, y = 864, w = 510, h = 36 },
    }
    local multiline_hl = {
        -- ReaderHighlight:onTranslateText saves selected_text_backup then calls self:clear()
        selected_text = nil,
        hold_pos = nil,
        highlight_dialog = hl_dialog,
        selected_text_backup = {
            text = "First line of quote.\nSecond line continues.\nThird line ends here.",
            pos0 = { x = 40, y = 798 },
            pos1 = { x = 550, y = 882 },
            sboxes = multiline_boxes,
        },
        clear = function(self) self.cleared = true end,
    }
    local seeded_arg = "UNSET"
    local ml_plugin = setmetatable({
        ui = {
            highlight = multiline_hl,
            dictionary = {},
        },
        seedSelectionSnapshot = function(self, hl_arg)
            seeded_arg = hl_arg
            if not self.selection_snapshot and type(hl_arg) == "table" and hl_arg.selected_text_backup then
                self.selection_snapshot = {
                    highlight = hl_arg,
                    selected_text = {
                        text = hl_arg.selected_text_backup.text,
                        pos0 = hl_arg.selected_text_backup.pos0,
                        pos1 = hl_arg.selected_text_backup.pos1,
                    },
                    is_word_selection = false,
                }
            end
        end,
        highlightSelection = function() return true end,
    }, { __index = plugin })
    FT.attach(ml_plugin)
    ml_plugin:patchTranslator()

    local orig_net = package.loaded["ui/network/manager"].willRerunWhenOnline
    local orig_trapper_calls = 0
    local orig_dismiss = package.loaded["ui/trapper"].dismissableRunInSubprocess
    package.loaded["ui/network/manager"].willRerunWhenOnline = function() return false end
    package.loaded["ui/trapper"].dismissableRunInSubprocess = function(_, fn)
        orig_trapper_calls = orig_trapper_calls + 1
        return true, fn()
    end

    settings._style = C.POPUP_STYLE_CLASSIC
    captured_popups = {}
    closed_popups = {}
    orig_translator_calls = {}

    -- Simulate ReaderHighlight:onTranslateText passing boolean true as ui_highlight
    Translator:showTranslation(multiline_hl.selected_text_backup.text, true, "en", "it", true, nil)
    T.check(orig_trapper_calls == 1, "Multi-line translate runs inside Trapper subprocess")
    T.check(#captured_popups == 1, "Multi-line translate with boolean ui_highlight=true opens floating card")
    T.check(multiline_hl.highlight_dialog == nil, "Multi-line translate clears active highlight_dialog reference")
    local closed_hl_dialog = false
    for _, w in ipairs(closed_popups) do
        if w == hl_dialog then closed_hl_dialog = true end
    end
    T.check(closed_hl_dialog, "Multi-line translate closes open highlight_dialog via UIManager:close")
    local mp = captured_popups[1]
    T.check(type(mp.boxes) == "table" and #mp.boxes == 3, "Multi-line translate extracts all 3 sboxes from selected_text_backup")
    T.check(mp.anchor_top == true, "Multi-line translate anchors top when lowest box is in lower half")

    -- Highlight action stays enabled and receives table highlight (not boolean true)
    local hl_btn, details_btn
    for _, a in ipairs(mp.actions) do
        if a.id == C.ACTION_HIGHLIGHT then hl_btn = a end
        if a.id == C.ACTION_TRANSLATE_DETAILS then details_btn = a end
    end
    T.check(hl_btn ~= nil, "Multi-line translate keeps Highlight action enabled from selected_text_backup")
    hl_btn.callback()
    T.check(seeded_arg == multiline_hl, "Multi-line translate seedSelection normalizes boolean ui_highlight to plugin.ui.highlight")

    -- Details preserves raw ui_highlight=true for native KOReader compatibility
    T.check(details_btn ~= nil, "Multi-line translate exposes Details button")
    details_btn.callback()
    T.check(#orig_translator_calls == 1 and orig_translator_calls[1].ui_highlight == true,
        "Multi-line translate Details passes original boolean ui_highlight=true to native Translator")

    -- Table ui_highlight path also closes highlight_dialog
    local table_dialog = { tag = "selection_menu_table" }
    local table_hl = { highlight_dialog = table_dialog }
    closed_popups = {}
    captured_popups = {}
    ml_plugin:showFloatingTranslationCard({
        source_text = "Hello world",
        translated_text = "Ciao mondo",
        engine_label = "Google Translate",
        source_lang = "en",
        target_lang = "it",
        ui_highlight = table_hl,
    })
    local closed_table_dialog = false
    for _, w in ipairs(closed_popups) do
        if w == table_dialog then closed_table_dialog = true end
    end
    T.check(table_hl.highlight_dialog == nil and closed_table_dialog,
        "showFloatingTranslationCard closes highlight_dialog on table ui_highlight")

    -- Restore stubs and re-attach base plugin as owner
    package.loaded["ui/network/manager"].willRerunWhenOnline = orig_net
    package.loaded["ui/trapper"].dismissableRunInSubprocess = orig_dismiss
    plugin:patchTranslator()
end

-- Residual highlight regression: dialog wiring, abort cleanup, Wi-Fi cancel, and Details close
do
    local ui_mod = package.loaded["ui/uimanager"]
    local orig_sched = ui_mod.scheduleIn
    local orig_stack = ui_mod._window_stack
    local orig_net = package.loaded["ui/network/manager"].willRerunWhenOnline
    local orig_dismiss = package.loaded["ui/trapper"].dismissableRunInSubprocess

    local sched_queue = {}
    local win_stack = {}
    ui_mod._window_stack = win_stack
    ui_mod.scheduleIn = function(_, delay, fn)
        table.insert(sched_queue, { delay = delay, fn = fn })
    end

    local function drainScheduled()
        local guard = 0
        while #sched_queue > 0 and guard < 40 do
            guard = guard + 1
            local item = table.remove(sched_queue, 1)
            item.fn()
        end
    end

    local EP = requireLocal("modules/external_plugins")
    local reader_dialog = { tag = "reader_ui_dialog" }
    local clear_events = {}
    local active_hl = {
        hold_pos = { x = 10, y = 20 },
        clear = function(self)
            self.hold_pos = nil
            return true
        end,
    }
    local reg_plugin = setmetatable({
        ui = {
            dialog = reader_dialog,
            dictionary = { dialog = reader_dialog, highlight = active_hl },
            highlight = active_hl,
        },
        scheduleClearOriginalHighlight = function(_, dict_arg, hl_arg)
            table.insert(clear_events, { dict = dict_arg, hl = hl_arg })
        end,
    }, { __index = plugin })
    FT.attach(reg_plugin)
    EP.attach(reg_plugin)
    reg_plugin:patchTranslator()

    -- 1. showFloatingTranslationCard wires reader dialog (not nil)
    captured_popups = {}
    reg_plugin:showFloatingTranslationCard({
        source_text = "hello",
        translated_text = "ciao",
        engine_label = "Google Translate",
        source_lang = "en",
        target_lang = "it",
    })
    T.check(#captured_popups == 1 and captured_popups[1].dialog == reader_dialog,
        "Floating Translate passes reader ui.dialog to CardRenderer.createPopup (not nil)")

    -- 2. Trapper interrupted cleans up highlight_dialog, bridge_close_callback, and session
    local hl_dlg = { tag = "hl_dlg_abort" }
    active_hl.highlight_dialog = hl_dlg
    clear_events = {}
    closed_popups = {}
    local bridge_closed = 0
    reg_plugin._pending_bridge_ctx = {
        boxes = { { x = 10, y = 100, w = 80, h = 24 } },
        close_callback = function() bridge_closed = bridge_closed + 1 end,
    }
    package.loaded["ui/network/manager"].willRerunWhenOnline = function() return false end
    package.loaded["ui/trapper"].dismissableRunInSubprocess = function() return false, nil end
    Translator:showTranslation("hello", true, "en", "it", active_hl, nil)
    T.check(active_hl.highlight_dialog == nil and bridge_closed == 1 and #clear_events == 1 and clear_events[1].hl == active_hl,
        "Translate Trapper interrupt closes highlight_dialog, runs bridge_close_callback, and clears session")

    -- 3. Translation error cleans up highlight_dialog, bridge_close_callback, and session
    local hl_dlg_err = { tag = "hl_dlg_err" }
    active_hl.highlight_dialog = hl_dlg_err
    clear_events = {}
    bridge_closed = 0
    reg_plugin._pending_bridge_ctx = {
        close_callback = function() bridge_closed = bridge_closed + 1 end,
    }
    package.loaded["ui/trapper"].dismissableRunInSubprocess = function()
        return true, { err = "HTTP 500" }
    end
    Translator:showTranslation("hello", true, "en", "it", active_hl, nil)
    T.check(active_hl.highlight_dialog == nil and bridge_closed == 1 and #clear_events == 1,
        "Translate error closes highlight_dialog, runs bridge_close_callback, and clears session")

    -- 4. Wi-Fi prompt declined clears highlight_dialog, bridge_close_callback, and selection
    local hl_dlg_wifi = { tag = "hl_dlg_wifi" }
    local wifi_prompt = { tag = "wifi_confirm" }
    active_hl.highlight_dialog = hl_dlg_wifi
    clear_events = {}
    sched_queue = {}
    win_stack = {}
    ui_mod._window_stack = win_stack
    bridge_closed = 0
    reg_plugin._pending_bridge_ctx = {
        close_callback = function() bridge_closed = bridge_closed + 1 end,
    }
    package.loaded["ui/network/manager"].willRerunWhenOnline = function()
        table.insert(win_stack, { widget = wifi_prompt })
        return true
    end
    Translator:showTranslation("hello", true, "en", "it", active_hl, nil)
    -- Initial poll attaches onCloseWidget to wifi_prompt without clearing yet
    local first_poll = table.remove(sched_queue, 1)
    first_poll.fn()
    T.check(#clear_events == 0 and bridge_closed == 0,
        "Wi-Fi prompt keeps selection alive while user decides")
    -- User taps Cancel on Wi-Fi prompt
    table.remove(win_stack, 1)
    wifi_prompt:onCloseWidget()
    drainScheduled()
    T.check(active_hl.highlight_dialog == nil and bridge_closed == 1 and #clear_events == 1,
        "Declining Wi-Fi prompt closes highlight_dialog, runs bridge_close_callback, and clears highlight")

    -- 5. Wi-Fi prompt accepted skips abort cleanup and preserves _pending_bridge_ctx
    local wifi_prompt2 = { tag = "wifi_confirm_yes" }
    local saved_rerun
    clear_events = {}
    sched_queue = {}
    win_stack = {}
    ui_mod._window_stack = win_stack
    captured_popups = {}
    bridge_closed = 0
    reg_plugin._pending_bridge_ctx = {
        boxes = { { x = 10, y = 200, w = 80, h = 24 } },
        close_callback = function() bridge_closed = bridge_closed + 1 end,
    }
    package.loaded["ui/network/manager"].willRerunWhenOnline = function(_, rerun_fn)
        saved_rerun = rerun_fn
        table.insert(win_stack, { widget = wifi_prompt2 })
        return true
    end
    Translator:showTranslation("hello", true, "en", "it", active_hl, nil)
    table.remove(sched_queue, 1).fn()
    -- User connects Wi-Fi: rerun runs with online=true and preserved bridge context
    package.loaded["ui/network/manager"].willRerunWhenOnline = function() return false end
    package.loaded["ui/trapper"].dismissableRunInSubprocess = function()
        return true, { text = "ciao", engine_label = "Google Translate", source_lang = "en", target_lang = "it" }
    end
    table.remove(win_stack, 1)
    saved_rerun()
    wifi_prompt2:onCloseWidget()
    drainScheduled()
    T.check(#captured_popups == 1 and #clear_events == 0 and bridge_closed == 0,
        "Accepting Wi-Fi prompt skips abort cleanup and opens floating card with preserved bridge")

    -- 6. Details keeps highlight while native Translator is open, clears when it closes
    local native_viewer = { tag = "native_textviewer" }
    local orig_show = Translator._floatingdictionary_orig_showTranslation
    Translator._floatingdictionary_orig_showTranslation = function()
        table.insert(win_stack, { widget = native_viewer })
    end
    clear_events = {}
    sched_queue = {}
    win_stack = {}
    ui_mod._window_stack = win_stack
    local details_btn
    for _, a in ipairs(captured_popups[1].actions) do
        if a.id == C.ACTION_TRANSLATE_DETAILS then details_btn = a end
    end
    T.check(details_btn ~= nil, "Details button present for close-tracking test")
    details_btn.callback()
    table.remove(sched_queue, 1).fn()
    T.check(#clear_events == 0 and bridge_closed == 0,
        "Details preserves selection while native Translator dialog is open")
    table.remove(win_stack, 1)
    native_viewer:onCloseWidget()
    drainScheduled()
    T.check(#clear_events == 1 and bridge_closed == 1,
        "Closing native Details Translator clears highlight and runs bridge_close_callback")

    -- 7. Open Vocab, Settings, Search, and standalone History clear highlight session (#0036)
    for _, action_id in ipairs({ C.ACTION_OPEN_VOCAB, C.ACTION_SETTINGS, C.ACTION_SEARCH_BOOK, C.ACTION_LOOKUP_HISTORY }) do
        clear_events = {}
        captured_popups = {}
        reg_plugin.openVocabBuilder = function() return true end
        reg_plugin.onFloatDictOpenMenu = function() return true end
        reg_plugin.showSearchDialog = function() return true end
        reg_plugin.showLookupHistory = function() return true end
        reg_plugin.getContextVisibleActions = function() return { { id = action_id } } end
        reg_plugin:showFloatingTranslationCard({
            source_text = "hello",
            translated_text = "ciao",
            engine_label = "Google Translate",
            source_lang = "en",
            target_lang = "it",
            ui_highlight = active_hl,
        })
        local btn
        for _, a in ipairs(captured_popups[1].actions or {}) do
            if a.id == action_id then btn = a end
        end
        T.check(btn ~= nil, "Floating Translate exposes " .. action_id .. " for highlight cleanup test")
        btn.callback()
        T.check(#clear_events == 1 and clear_events[1].hl == active_hl,
            "Floating Translate " .. action_id .. " clears highlight via CardRenderer.clearSession")
    end
    reg_plugin.getContextVisibleActions = nil

    Translator._floatingdictionary_orig_showTranslation = orig_show
    ui_mod.scheduleIn = orig_sched
    ui_mod._window_stack = orig_stack
    package.loaded["ui/network/manager"].willRerunWhenOnline = orig_net
    package.loaded["ui/trapper"].dismissableRunInSubprocess = orig_dismiss
    plugin:patchTranslator()
end

-- unpatch clears owner so Translator reverts cleanly
plugin:unpatchTranslator()
local before = #orig_translator_calls
Translator:showTranslation("bye", true, "en", "it", nil, nil)
T.check(#orig_translator_calls == before + 1, "unpatchTranslator lets calls pass through to original")

T.finish("test_floating_translate")
