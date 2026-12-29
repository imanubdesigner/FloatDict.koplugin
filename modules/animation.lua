local Device = require("device")
local UIManager = require("ui/uimanager")
local logger = require("logger")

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

local C = requireLocal("modules/constants")
local Screen = Device.screen

-- =============================================================================
-- Embedded page-turn "wipe" animation (adapted from the standalone
-- `2-Page-turn-animation.lua` patch), self-contained so this plugin does not
-- depend on that patch being installed separately.
--
-- Only the minimum needed is monkey-patched onto Screen/UIManager, and only
-- once (idempotent guard below), so re-loading this plugin is safe. The
-- actual animation is only ever triggered when *this* plugin explicitly
-- arms it (via FloatingDictAnim.animateShow/animateClose helpers below),
-- so it never fires for unrelated page turns or other UI.
-- =============================================================================
local FloatingDictAnim = {}

-- Resolves the screen-space bounding rect of an animated popup/card, clamped
-- to [0, screen_w] x [0, screen_h]. Returns nil when no tighter rect is known
-- (or when it already spans the full screen), falling back to a full copy.
local function getAnimationRegion(widget, screen_w, screen_h)
	if not widget or not screen_w or not screen_h or screen_w <= 0 or screen_h <= 0 then
		return nil
	end
	local r
	local container = widget.container
	if container and container.dimen and container.dimen.w and container.dimen.h
		and container.dimen.w > 0 and container.dimen.h > 0
		and (container.dimen.x ~= 0 or container.dimen.y ~= 0) then
		r = container.dimen
	elseif widget.width and widget.height and widget.card_y
		and widget.width > 0 and widget.height > 0 then
		r = {
			x = math.floor((screen_w - widget.width) / 2),
			y = widget.card_y,
			w = widget.width,
			h = widget.height,
		}
	elseif widget.card and widget.card.dimen and widget.card.dimen.w and widget.card.dimen.h
		and widget.card.dimen.w > 0 and widget.card.dimen.h > 0
		and (widget.card.dimen.x ~= 0 or widget.card.dimen.y ~= 0) then
		r = widget.card.dimen
	end
	if not r then
		return nil
	end
	local rx = math.max(0, math.floor(r.x or 0))
	local ry = math.max(0, math.floor(r.y or 0))
	local rx2 = math.min(screen_w, math.ceil((r.x or 0) + r.w))
	local ry2 = math.min(screen_h, math.ceil((r.y or 0) + r.h))
	local rw, rh = rx2 - rx, ry2 - ry
	if rw <= 0 or rh <= 0 or (rw == screen_w and rh == screen_h) then
		return nil
	end
	return { x = rx, y = ry, w = rw, h = rh }
end

if not UIManager._floatingdictionary_repaint_patched then
	UIManager._floatingdictionary_repaint_patched = true

	local userpatch = require("userpatch")
	local dbg = require("dbg")
	local ok_bb, Blitbuffer = pcall(require, "ffi/blitbuffer")

	local function copyRegion(bb, region)
		if region and ok_bb and Blitbuffer and type(Blitbuffer.new) == "function"
			and type(bb.getType) == "function" and type(bb.blitFrom) == "function" then
			local ok_new, sub = pcall(Blitbuffer.new, region.w, region.h, bb:getType())
			if ok_new and sub then
				sub:blitFrom(bb, 0, 0, region.x, region.y, region.w, region.h)
				return sub, region
			end
		end
		return bb:copy(), nil
	end

	-- Framebuffer snapshot + explicit swipe-state setters, same as the patch.
	if not Screen.beforePaint then
		Screen.beforePaint = function(self)
			if not self.painting then
				self.painting = true
				if self.swipe_animations then
					if self.saved_bb then self.saved_bb:free() end
					self.saved_bb, self.saved_region = copyRegion(self.bb, self.swipe_region)
				end
			end
		end
	end

	if not Screen.afterPaint then
		Screen.afterPaint = function(self)
			self.painting = false
		end
	end

	if not Screen.setSwipeAnimations then
		Screen.setSwipeAnimations = function(self, enabled)
			self.swipe_animations = enabled
			if not enabled then
				self.swipe_region = nil
			end
		end
	end

	if not Screen.setSwipeDirection then
		Screen.setSwipeDirection = function(self, direction)
			self.swipe_forward = direction
		end
	end

	if not Screen.setSwipeRegion then
		Screen.setSwipeRegion = function(self, region)
			self.swipe_region = region
		end
	end

	local orig_repaint = UIManager._repaint
	local refresh_methods = userpatch.getUpValue(orig_repaint, "refresh_methods")
	local update_dither = userpatch.getUpValue(orig_repaint, "update_dither")

	if not refresh_methods or not update_dither then
		logger.warn("FloatingDictAnim: UIManager._repaint upvalues unavailable; swipe animation disabled.")
	else
	local FLOATINGDICT_ANIM_STEPS = 10

	UIManager._repaint = function(self)
		local dirty = false
		local dithered = false

		local start_idx = 1
		for i = #self._window_stack, 1, -1 do
			if self._window_stack[i].widget.covers_fullscreen then
				start_idx = i
				break
			end
		end

		for i = start_idx, #self._window_stack do
			local window = self._window_stack[i]
			local widget = window.widget
			if dirty or self._dirty[widget] then
				Screen:beforePaint()
				widget:paintTo(Screen.bb, window.x, window.y, self._dirty[widget])
				self._dirty[widget] = nil
				dirty = true
				if widget.dithered then
					dithered = true
				end
			end
		end

		for _, refreshfunc in ipairs(self._refresh_func_stack) do
			local refreshtype, region, dither = refreshfunc()
			dither = update_dither(dither, dithered)
			if refreshtype then
				self:_refresh(refreshtype, region, dither)
			end
		end
		self._refresh_func_stack = {}

		if dirty and not self._refresh_stack[1] then
			logger.dbg("no refresh got enqueued. Will do a partial full screen refresh, which might be inefficient")
			self:_refresh("partial")
		end

		-- === software swipe animation (armed only by FloatingDictAnim) ===
		local software_animate = false
		if Screen.swipe_animations then
			local is_mtk = Screen.device and Screen.device.isMTK and Screen.device:isMTK()
			if not is_mtk then
				software_animate = true
			end
		end

		if software_animate then
			Screen.swipe_animations = false
			local saved_bb = Screen.saved_bb
			local region = Screen.saved_region
			Screen.saved_bb = nil
			Screen.saved_region = nil
			Screen.swipe_region = nil
			if saved_bb then
				local new_bb = copyRegion(Screen.bb, region)
				local steps = FLOATINGDICT_ANIM_STEPS
				local screen_w = Screen.bb:getWidth()
				local screen_h = Screen.bb:getHeight()
				local base_x = region and region.x or 0
				local base_y = region and region.y or 0
				local anim_w = region and region.w or screen_w
				local anim_h = region and region.h or screen_h
				local swipe_forward = Screen.swipe_forward
				local prev_dx = 0

				for i = 1, steps do
					local progress = i / steps
					local dx = math.floor(anim_w * progress)
					local strip_w = dx - prev_dx

					if swipe_forward then
						Screen.bb:blitFrom(saved_bb, base_x, base_y, 0, 0, anim_w - dx, anim_h)
						Screen.bb:blitFrom(new_bb, base_x + anim_w - dx, base_y, anim_w - dx, 0, dx, anim_h)

						if i < steps then
							if strip_w > 0 then
								Screen:refreshUI(base_x + anim_w - dx, base_y, strip_w, anim_h)
								self:yieldToEPDC(40000)
							end
						else
							Screen:refreshUI(base_x, base_y, anim_w, anim_h)
						end
					else
						Screen.bb:blitFrom(new_bb, base_x, base_y, 0, 0, dx, anim_h)
						Screen.bb:blitFrom(saved_bb, base_x + dx, base_y, dx, 0, anim_w - dx, anim_h)

						if i < steps then
							if strip_w > 0 then
								Screen:refreshUI(base_x + prev_dx, base_y, strip_w, anim_h)
								self:yieldToEPDC(40000)
							end
						else
							Screen:refreshUI(base_x, base_y, anim_w, anim_h)
						end
					end

					prev_dx = dx
				end

				local kept_refreshes = {}
				for _, refresh in ipairs(self._refresh_stack) do
					local outside_region = false
					if region then
						local rr = refresh.region
						if not rr or rr.x < base_x or rr.y < base_y
							or (rr.x + rr.w) > (base_x + anim_w)
							or (rr.y + rr.h) > (base_y + anim_h) then
							outside_region = true
						end
					end
					if refresh.mode == "full" or outside_region then
						table.insert(kept_refreshes, refresh)
					end
				end
				self._refresh_stack = kept_refreshes

				new_bb:free()
				saved_bb:free()
			end
		end
		-- === end software swipe animation ===

		for _, refresh in ipairs(self._refresh_stack) do
			refresh.dither = update_dither(refresh.dither, dithered)
			if not Screen.hw_dithering then
				refresh.dither = nil
			end
			dbg:v("triggering refresh", refresh)
			refresh_methods[refresh.mode](Screen,
				refresh.region.x, refresh.region.y,
				refresh.region.w, refresh.region.h,
				refresh.dither)
		end

		if dirty then
			Screen:afterPaint()
		end

		self._refresh_stack = {}
		self.refresh_counted = false
	end
	end
end

-- Whether the user has animations enabled. Defaults to on (matches the
-- plugin's previous, always-on behaviour) so upgrading users see no change
-- until they explicitly opt out via the menu option.
function FloatingDictAnim.isEnabled()
	return G_reader_settings:nilOrTrue(C.SETTING_ANIMATIONS_ENABLED)
end

local function armSwipe(widget, forward)
	if FloatingDictAnim.isEnabled()
		and Device.canDoSwipeAnimation and Device:canDoSwipeAnimation() and Screen.setSwipeAnimations then
		if Screen.setSwipeRegion and Screen.bb then
			Screen:setSwipeRegion(getAnimationRegion(widget, Screen.bb:getWidth(), Screen.bb:getHeight()))
		end
		Screen:setSwipeDirection(forward)
		Screen:setSwipeAnimations(true)
	end
end

-- Arms the wipe animation (direction = true for left-to-right, false for
-- right-to-left) and shows the widget. Falls back to a plain UIManager:show
-- if the device can't do the software animation, or if animations have been
-- disabled by the user in the plugin settings.
function FloatingDictAnim.animateShow(widget, forward)
	armSwipe(widget, forward)
	UIManager:show(widget)
end

-- Arms the wipe animation and closes the widget. No-ops the animation (but
-- still closes the widget, instantly) when animations are disabled.
function FloatingDictAnim.animateClose(widget, forward)
	armSwipe(widget, forward)
	UIManager:close(widget)
end

return FloatingDictAnim
