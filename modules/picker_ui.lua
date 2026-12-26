local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")

local Screen = Device.screen

local M = {}

function M.S(v)
	return Screen:scaleBySize(v)
end

-- Always resolve UI font faces through KOReader fontmap aliases or valid font
-- paths, falling back safely if a font file is missing or fails to load.
function M.safeGetFace(name, size, fallback, faceindex)
	if name then
		local ok, face = pcall(Font.getFace, Font, name, size, faceindex)
		if ok and face then
			return face
		end
	end
	local ok_fb, fb_face = pcall(Font.getFace, Font, fallback or "cfont", size)
	if ok_fb and fb_face then
		return fb_face
	end
	return nil
end

-- Never compare Blitbuffer cdata colors with `== nil` / `~= nil`: in LuaJIT
-- that invokes ffi/blitbuffer's __eq metamethod and crashes on a nil operand.
function M.paintFilledRect(bb, is_color8, x, y, w, h, color)
	if w <= 0 or h <= 0 or not color then
		return
	end
	if is_color8 then
		bb:paintRect(x, y, w, h, color)
	else
		bb:paintRectRGB32(x, y, w, h, color)
	end
end

function M.paintRounded(bb, x, y, w, h, color, radius)
	if w <= 0 or h <= 0 or not color then
		return
	end
	local is_color8 = Blitbuffer.isColor8(color)
	local r = math.min(radius or 0, math.floor(w / 2), math.floor(h / 2))
	if r > 0 and is_color8 and bb.paintRoundedRect then
		bb:paintRoundedRect(x, y, w, h, color, r)
	elseif r > 0 and not is_color8 and bb.paintRoundedRectRGB32 then
		bb:paintRoundedRectRGB32(x, y, w, h, color, r)
	else
		M.paintFilledRect(bb, is_color8, x, y, w, h, color)
	end
end

function M.paintFrame(bb, x, y, w, h, bw, color, radius)
	if bw <= 0 or w <= 0 or h <= 0 or not color then
		return
	end
	local r = math.min(radius or 0, math.floor(w / 2), math.floor(h / 2))
	if bb.paintBorder then
		bb:paintBorder(x, y, w, h, bw, color, r)
	else
		local is_color8 = Blitbuffer.isColor8(color)
		M.paintFilledRect(bb, is_color8, x, y, w, bw, color)
		M.paintFilledRect(bb, is_color8, x, y + h - bw, w, bw, color)
		M.paintFilledRect(bb, is_color8, x, y, bw, h, color)
		M.paintFilledRect(bb, is_color8, x + w - bw, y, bw, h, color)
	end
end

-- Crisp vector checkbox (avoids missing Unicode glyphs across Kindle/Kobo fonts).
function M.paintCheckbox(bb, x, y, size, checked, black, white, border_color)
	local r = math.max(2, M.S(4))
	local bw = math.max(1, M.S(1.5))
	if checked then
		M.paintRounded(bb, x, y, size, size, black, r)
		local is_c8 = Blitbuffer.isColor8(white)
		local t = math.max(2, math.floor(size / 8))
		local x0 = x + math.floor(size * 0.22)
		local y0 = y + math.floor(size * 0.54)
		local xm = x + math.floor(size * 0.42)
		local ym = y + math.floor(size * 0.74)
		local x1 = x + math.floor(size * 0.78)
		local y1 = y + math.floor(size * 0.28)
		local d1 = math.max(1, xm - x0)
		for i = 0, d1 do
			local px = x0 + i
			local py = y0 + math.floor((ym - y0) * i / d1 + 0.5)
			M.paintFilledRect(bb, is_c8, px, py - math.floor(t / 2), t, t, white)
		end
		local d2 = math.max(1, x1 - xm)
		for i = 0, d2 do
			local px = xm + i
			local py = ym + math.floor((y1 - ym) * i / d2 + 0.5)
			M.paintFilledRect(bb, is_c8, px, py - math.floor(t / 2), t, t, white)
		end
	else
		M.paintRounded(bb, x, y, size, size, white, r)
		M.paintFrame(bb, x, y, size, size, bw, border_color or black, r)
	end
end

-- Crisp vector radio circle (font-independent on e-ink devices).
function M.paintRadio(bb, x, y, size, checked, black, border_color)
	local r = math.floor(size / 2)
	local bw = math.max(1, M.S(1.5))
	M.paintFrame(bb, x, y, size, size, bw, checked and black or (border_color or black), r)
	if checked then
		local inset = math.max(3, math.floor(size * 0.24))
		local inner = size - 2 * inset
		if inner > 0 then
			M.paintRounded(bb, x + inset, y + inset, inner, inner, black, math.floor(inner / 2))
		end
	end
end

function M.flushSettings()
	if G_reader_settings and G_reader_settings.flush then
		G_reader_settings:flush()
	end
end

return M
