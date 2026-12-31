-- Full-screen Wikipedia article view.
--
-- KOReader's native full article window (DictQuickLookup with
-- is_wiki_fullpage) is intercepted in FloatingDictionary:patchWikipedia()
-- and shown with this standalone widget instead: a plain-text
-- ScrollTextWidget with the article images, a header row (other languages,
-- close), a word row with a search lens, and an EPUB button.
--
-- The widgets stack like native DictQuickLookup windows: a new article (other
-- language, article found with the lens) opens on top of the current one and
-- closing it reveals the previous one. Long-press on the close icon closes
-- all of them.
local Device = require("device")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template

local function requireLocal(name)
	local loader = package.loaded["floatingdictionary._require"]
	if loader then
		return loader(name)
	end
	local key = "floatingdictionary." .. name
	if package.loaded[key] == nil then
		local root = (debug.getinfo(1, "S").source or ""):match("^@(.*/)modules/[^/]+$") or ""
		package.loaded[key] = assert(dofile(root .. name .. ".lua"))
	end
	return package.loaded[key]
end

local L10n = requireLocal("l10n")
local _ = L10n.gettext
local U = requireLocal("modules/utils")
local CardRenderer = requireLocal("modules/card_renderer")
local Screen = Device.screen

local M = {}

-- Widget ----------------------------------------------------------------------

local function iconPath(plugin, name)
	local root = plugin and plugin.path
	if type(root) ~= "string" then
		return nil
	end
	local path = root .. "/floatingdictionary-images/" .. name
	local fh = io.open(path, "rb")
	if not fh then
		return nil
	end
	fh:close()
	return path
end

local function freeImages(images)
	if type(images) ~= "table" then
		return
	end
	for _idx, im in ipairs(images) do
		if im.bb and im.bb.free then
			im.bb:free()
		end
		if im.hi_bb and im.hi_bb.free then
			im.hi_bb:free()
		end
		im.bb = nil
		im.hi_bb = nil
	end
end

-- Other-language articles menu: languages configured by the user first (bold),
-- same rule as KOReader's DictQuickLookup:showWikiFullOtherLangsMenu().
local function showOtherLanguagesMenu(self)
	local ButtonDialog = require("ui/widget/buttondialog")
	local result = self.result
	local lang_links = result.lang_links or {}
	local user_langs = {}
	local wiki = self.plugin.ui and self.plugin.ui.wikipedia
	if wiki and type(wiki.getWikiLanguages) == "function" then
		local ok, langs = pcall(wiki.getWikiLanguages, wiki)
		if ok and type(langs) == "table" then
			for _idx, lang in ipairs(langs) do
				user_langs[lang] = true
			end
		end
	end
	local ordered, rest = {}, {}
	for _idx, link in ipairs(lang_links) do
		table.insert(user_langs[link.lang] and ordered or rest, link)
	end
	local nb_user = #ordered
	for _idx, link in ipairs(rest) do
		table.insert(ordered, link)
	end

	local dialog
	local buttons = {}
	for idx, link in ipairs(ordered) do
		local lang, page = link.lang, link["*"]
		table.insert(buttons, {
			{
				text = T("%1: %2", lang, page),
				font_size = 18,
				font_bold = idx <= nb_user,
				align = "left",
				callback = function()
					if dialog then
						UIManager:close(dialog)
					end
					self.on_language(lang, page)
				end,
			},
		})
	end
	if #buttons == 0 then
		table.insert(buttons, {
			{ text = _("No article in any other language"), font_size = 18, align = "left" },
		})
	end
	dialog = ButtonDialog:new({
		width = math.floor(Screen:getWidth() * 0.75),
		shrink_unneeded_width = true,
		buttons = buttons,
	})
	UIManager:show(dialog)
	return true
end

-- Lens: search another Wikipedia article. The summary card that comes back can
-- itself open a new full article on top of this one.
local function showSearchDialog(self)
	local InputDialog = require("ui/widget/inputdialog")
	local dialog
	dialog = InputDialog:new({
		title = _("Search Wikipedia"),
		input = "",
		buttons = {
			{
				{
					text = _("Cancel"),
					id = "close",
					callback = function()
						UIManager:close(dialog)
					end,
				},
				{
					text = _("Search"),
					is_enter_default = true,
					callback = function()
						local query = U.trim(dialog:getInputText() or "")
						if query == "" then
							return
						end
						UIManager:close(dialog)
						self.on_search(query)
					end,
				},
			},
		},
	})
	UIManager:show(dialog)
	if type(dialog.onShowKeyboard) == "function" then
		dialog:onShowKeyboard()
	end
	return true
end

-- "Save as EPUB": same flow as KOReader's native fullpage "Save as EPUB" button.
local function saveAsEpub(self)
	local BD = require("ui/bidi")
	local ConfirmBox = require("ui/widget/confirmbox")
	local InfoMessage = require("ui/widget/infomessage")
	local lfs = require("libs/libkoreader-lfs")
	local util = require("util")
	local result = self.result
	local lang = result.lang
	if type(lang) ~= "string" or lang == "" then
		return true
	end
	local dir
	if G_reader_settings:isTrue("wikipedia_save_in_book_dir") and self.plugin.ui and self.plugin.ui.highlight then
		local last_file = G_reader_settings:readSetting("lastfile")
		dir = last_file and last_file:match("(.*)/")
	end
	if not dir then
		dir = G_reader_settings:readSetting("wikipedia_save_dir")
	end
	if not dir then
		local DictQuickLookup = require("ui/widget/dictquicklookup")
		dir = DictQuickLookup.getWikiSaveEpubDefaultDir()
	end
	if not util.pathExists(dir) then
		lfs.mkdir(dir)
	end
	local filename = (result.word .. "." .. string.upper(lang) .. ".epub")
	filename = util.getSafeFilename(filename, dir):gsub("_", " ")
	local epub_path = dir .. "/" .. filename
	UIManager:show(ConfirmBox:new({
		text = T(_("Save as %1?"), BD.filename(filename)),
		ok_callback = function()
			UIManager:scheduleIn(0.1, function()
				local Wikipedia = require("ui/wikipedia")
				Wikipedia:createEpubWithUI(epub_path, result.word, lang, function(success)
					if not success then
						UIManager:show(InfoMessage:new({
							text = _("Saving Wikipedia article failed or interrupted."),
						}))
						return
					end
					UIManager:show(ConfirmBox:new({
						text = T(_("Article saved to:\n%1\n\nWould you like to read the downloaded article now?"), BD.filepath(epub_path)),
						ok_callback = function()
							self.close_all(true)
							UIManager:scheduleIn(1.0, function()
								UIManager:broadcastEvent(Event:new("SetupShowReader"))
								local ui = self.plugin.ui
								if ui then
									if ui.highlight and ui.highlight.highlight_dialog then
										ui.highlight:onClose()
									end
									ui:onClose()
								end
								require("apps/reader/readerui"):showReader(epub_path)
							end)
						end,
					}))
				end)
			end)
		end,
	}))
	return true
end

local widget_class

local function getWidgetClass()
	if widget_class then
		return widget_class
	end
	local Blitbuffer = require("ffi/blitbuffer")
	local ButtonTable = require("ui/widget/buttontable")
	local CenterContainer = require("ui/widget/container/centercontainer")
	local Font = require("ui/font")
	local FrameContainer = require("ui/widget/container/framecontainer")
	local Geom = require("ui/geometry")
	local GestureRange = require("ui/gesturerange")
	local HorizontalGroup = require("ui/widget/horizontalgroup")
	local HorizontalSpan = require("ui/widget/horizontalspan")
	local InputContainer = require("ui/widget/container/inputcontainer")
	local LeftContainer = require("ui/widget/container/leftcontainer")
	local LineWidget = require("ui/widget/linewidget")
	local ScrollTextWidget = require("ui/widget/scrolltextwidget")
	local Size = require("ui/size")
	local TextWidget = require("ui/widget/textwidget")
	local VerticalGroup = require("ui/widget/verticalgroup")
	local VerticalSpan = require("ui/widget/verticalspan")
	local time = require("ui/time")
	local ButtonWidgets = requireLocal("modules/button_widgets")
	local Styles = requireLocal("modules/styles")
	local PreviewButton = ButtonWidgets.PreviewButton

	local Fullpage = InputContainer:extend({
		name = "FloatDictWikiFullpage",
		covers_fullscreen = true,
		-- Supplied by FloatingDictionary:showWikiFullpage():
		plugin = nil,
		result = nil, -- ReaderWikipedia result: word, dict, definition, lang, rtl_lang, images, lang_links
		on_language = nil, -- function(lang, page)
		on_search = nil, -- function(query)
		on_select = nil, -- function(selected_text, switch_domain, clear_cb)
		on_close = nil, -- function(widget, no_clear)
		close_all = nil, -- function(no_clear)
	})

	function Fullpage:init()
		local plugin, result = self.plugin, self.result
		local sw, sh = Screen:getWidth(), Screen:getHeight()
		self.dimen = Geom:new({ x = 0, y = 0, w = sw, h = sh })

		local pad = Size.padding.large
		local btn = Screen:scaleBySize(48)
		local icon = Screen:scaleBySize(28)
		local font_size = (type(plugin.getPopupFontSize) == "function" and plugin:getPopupFontSize())
			or G_reader_settings:readSetting("dict_font_size")
			or 20
		local line_h = Size.line.thin

		local function headerButton(icon_name, fallback_icon, callback, hold_callback)
			local icon_file = iconPath(plugin, icon_name)
			return PreviewButton:new({
				icon_file = icon_file,
				icon = (not icon_file) and fallback_icon or nil,
				icon_width = icon,
				icon_height = icon,
				width = btn,
				height = btn,
				callback = callback,
				hold_callback = hold_callback,
				show_parent = self,
			})
		end

		-- Header: other languages (left), source name, close (right).
		local lang_button = headerButton("Translate.svg", "appbar.menu", function()
			return showOtherLanguagesMenu(self)
		end)
		local close_button = headerButton("Close.svg", "close", function()
			return self:onClose()
		end, function()
			return self:onHoldClose()
		end)
		local title_w = sw - 2 * btn
		local header = HorizontalGroup:new({
			lang_button,
			CenterContainer:new({
				dimen = Geom:new({ w = title_w, h = btn }),
				TextWidget:new({
					text = result.dict or _("Wikipedia"),
					face = Font:getFace("x_smalltfont", 20),
					bold = true,
					max_width = title_w - 2 * pad,
				}),
			}),
			close_button,
		})

		-- Word row: article title with the search lens on the right.
		local word_w = sw - btn - 2 * pad
		local word_row = HorizontalGroup:new({
			HorizontalSpan:new({ width = pad }),
			LeftContainer:new({
				dimen = Geom:new({ w = word_w, h = btn }),
				TextWidget:new({
					text = result.word or "",
					face = Font:getFace("tfont", math.max(22, font_size)),
					bold = true,
					max_width = word_w,
				}),
			}),
			headerButton("Search.svg", "appbar.search", function()
				return showSearchDialog(self)
			end),
		})

		-- Footer.
		local buttons = ButtonTable:new({
			width = sw,
			show_parent = self,
			buttons = {
				{
					{
						text = _("Save as EPUB"),
						callback = function()
							return saveAsEpub(self)
						end,
					},
					{
						text = _("Close"),
						callback = function()
							return self:onClose()
						end,
						hold_callback = function()
							return self:onHoldClose()
						end,
					},
				},
			},
		})
		self.button_table = buttons

		local function hline()
			return LineWidget:new({
				dimen = Geom:new({ w = sw, h = line_h }),
				background = Blitbuffer.COLOR_BLACK,
			})
		end
		local word_to_body_span = VerticalSpan:new({ width = pad })
		local fixed_h = header:getSize().h
			+ word_row:getSize().h
			+ word_to_body_span:getSize().h
			+ buttons:getSize().h
			+ 3 * line_h
		local body_h = math.max(Screen:scaleBySize(100), sh - fixed_h)

		local face = (Styles.getDocFontFace and Styles.getDocFontFace(plugin, font_size))
			or Font:getFace("cfont", font_size)
		local function buildText(height)
			return ScrollTextWidget:new({
				text = result.definition or "",
				face = face,
				image_alt_face = Font:getFace("cfont", math.max(8, font_size - 4)),
				width = sw - 2 * pad,
				height = height,
				dialog = self,
				justified = (not result.rtl_lang) and G_reader_settings:nilOrTrue("dict_justify"),
				lang = type(result.lang) == "string" and result.lang:lower() or nil,
				para_direction_rtl = result.rtl_lang,
				images = result.images,
				highlight_text_selection = true,
			})
		end
		self.text_widget = buildText(body_h)
		-- The widget can measure a few pixels taller than requested (scrollbar
		-- and text box rounding): shrink once so the whole view fits the screen.
		local excess = self.text_widget:getSize().h - body_h
		if excess > 0 then
			self.text_widget:free()
			self.text_widget = buildText(body_h - excess)
		end

		self.frame = FrameContainer:new({
			width = sw,
			height = sh,
			background = Blitbuffer.COLOR_WHITE,
			bordersize = 0,
			margin = 0,
			padding = 0,
			VerticalGroup:new({
				align = "left",
				header,
				hline(),
				word_row,
				hline(),
				word_to_body_span,
				FrameContainer:new({
					bordersize = 0,
					padding = 0,
					padding_left = pad,
					padding_right = pad,
					self.text_widget,
				}),
				hline(),
				buttons,
			}),
		})
		self[1] = self.frame
		if Device:isTouchDevice() then
			local range = Geom:new({ x = 0, y = 0, w = sw, h = sh })
			local hold_pan_rate = G_reader_settings:readSetting("hold_pan_rate")
			if not hold_pan_rate then
				hold_pan_rate = Screen.low_pan_rate and 5.0 or 30.0
			end
			self.ges_events = {
				HoldStartText = {
					GestureRange:new({
						ges = "hold",
						range = range,
					}),
				},
				HoldPanText = {
					GestureRange:new({
						ges = "hold_pan",
						range = range,
						rate = hold_pan_rate,
					}),
				},
				HoldReleaseText = {
					GestureRange:new({
						ges = "hold_release",
						range = range,
					}),
					args = function(text, hold_duration, pos0, pos1)
						local ui = self.plugin and self.plugin.ui
						if ui and ui.languagesupport and ui.languagesupport:hasActiveLanguagePlugins() and pos0 and pos1 then
							local textbox = self.text_widget and self.text_widget.text_widget
							if textbox and textbox.charlist then
								local improved = ui.languagesupport:improveWordSelection({
									text = text,
									pos0 = pos0,
									pos1 = pos1,
								}, textbox, self.result and self.result.lang)
								if improved and improved.text then
									text = improved.text
								end
							end
						end
						-- Short hold: same domain (Wikipedia); long hold (>= 3s): switch to Dictionary.
						self:lookupSelection(text, hold_duration ~= nil and hold_duration >= time.s(3))
					end,
				},
			}
		end
		self:registerKeyEvents()
	end

	function Fullpage:clearSelectionHighlight()
		if self._closed then
			return
		end
		local textbox = self.text_widget and self.text_widget.text_widget
		if textbox and type(textbox.scheduleClearHighlightAndRedraw) == "function" then
			textbox:scheduleClearHighlightAndRedraw()
		end
	end

	function Fullpage:lookupSelection(selected_text, switch_domain)
		if type(selected_text) ~= "string" or U.trim(selected_text) == "" then
			return false
		end
		local close_cb = function()
			self:clearSelectionHighlight()
		end
		if self.on_select then
			self.on_select(selected_text, switch_domain and true or false, close_cb)
			return true
		end
		return false
	end

	function Fullpage:registerKeyEvents()
		if Device:hasKeys() then
			local group = Device.input and Device.input.group
			self.key_events = self.key_events or {}
			if group and group.Back then
				self.key_events.Close = { { group.Back } }
			end
		end
	end

	function Fullpage:onShow()
		UIManager:setDirty(self, function()
			return "ui", self.dimen
		end)
		return true
	end

	function Fullpage:onClose(no_clear)
		if self._closed then
			return true
		end
		self._closed = true
		UIManager:close(self)
		if self.on_close then
			self.on_close(self, no_clear)
		end
		return true
	end

	function Fullpage:onHoldClose(no_clear)
		if self.close_all then
			self.close_all(no_clear)
		else
			self:onClose(no_clear)
		end
		return true
	end

	-- Images are blitbuffers owned by the lookup result (not by the widget tree):
	-- free them exactly once when the window goes away.
	function Fullpage:onCloseWidget()
		local textbox = self.text_widget and self.text_widget.text_widget
		if textbox and type(textbox.unscheduleClearHighlightAndRedraw) == "function" then
			textbox:unscheduleClearHighlightAndRedraw()
		end
		if not self._images_freed then
			self._images_freed = true
			freeImages(self.result and self.result.images)
		end
		UIManager:setDirty(nil, function()
			return "ui", self.dimen
		end)
	end

	widget_class = Fullpage
	return widget_class
end

-- Overridable factory (tests replace it with a lightweight fake).
function M.newWidget(opts)
	return getWidgetClass():new(opts)
end

-- Plugin glue ---------------------------------------------------------------------

function M.attach(FloatingDictionary)

-- Closes every open full article (top first). `no_clear` skips the delayed
-- reader-highlight clearing, same meaning as DictQuickLookup:onClose(no_clear).
function FloatingDictionary:closeWikiFullpages(no_clear)
	local stack = self._wiki_fullpages
	if not stack then
		return
	end
	for i = #stack, 1, -1 do
		local w = stack[i]
		if w and type(w.onClose) == "function" then
			w:onClose(no_clear)
		end
	end
end

function FloatingDictionary:showWikiFullpage(wiki_self, word, results, boxes, dict_close_callback)
	local result = type(results) == "table" and results[1] or nil
	if type(result) ~= "table" then
		return true
	end
	local plugin = self
	self:closeWikipediaPopup()
	local active_hl = plugin.ui and plugin.ui.highlight
	if active_hl and active_hl.highlight_dialog then
		local hl_dialog = active_hl.highlight_dialog
		active_hl.highlight_dialog = nil
		pcall(UIManager.close, UIManager, hl_dialog)
	end

	self._wiki_fullpages = self._wiki_fullpages or {}
	local stack = self._wiki_fullpages
	local callback_done = false

	local function lookup(query, is_sane, get_fullpage, lang)
		if plugin.ui and plugin.ui.handleEvent then
			plugin.ui:handleEvent(Event:new("LookupWikipedia", query, is_sane, boxes, get_fullpage, lang, nil))
		end
	end

	local widget = M.newWidget({
		plugin = plugin,
		result = result,
		on_language = function(lang, page)
			lookup(page, true, true, lang)
		end,
		on_search = function(query)
			lookup(query, false, false, result.lang)
		end,
		on_select = function(selected_text, switch_domain, clear_cb)
			if not (plugin.ui and plugin.ui.handleEvent) then
				return
			end
			if switch_domain then
				plugin.ui:handleEvent(Event:new("LookupWord", selected_text, nil, nil, nil, nil, clear_cb))
			else
				plugin.ui:handleEvent(Event:new("LookupWikipedia", selected_text, nil, boxes, false, result.lang, clear_cb))
			end
		end,
		on_close = function(w, no_clear)
			for i = #stack, 1, -1 do
				if stack[i] == w then
					table.remove(stack, i)
					break
				end
			end
			if dict_close_callback and not callback_done then
				callback_done = true
				pcall(dict_close_callback)
			end
			if #stack == 0 and not no_clear then
				CardRenderer.clearSession(plugin, plugin.ui and plugin.ui.dictionary, plugin.ui and plugin.ui.highlight)
			end
		end,
		close_all = function(no_clear)
			plugin:closeWikiFullpages(no_clear)
		end,
	})
	table.insert(stack, widget)
	UIManager:show(widget)
	return true
end

end

return M
