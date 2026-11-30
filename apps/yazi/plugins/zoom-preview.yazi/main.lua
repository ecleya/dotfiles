local helper_path = os.getenv("HOME") .. "/.config/yazi/plugins/zoom-preview.yazi/image-crop"

local IMAGE_EXTS = {
	png = true, jpg = true, jpeg = true, webp = true,
	gif = true, bmp = true, tiff = true, tif = true,
	heic = true, heif = true, avif = true, dng = true,
	icns = true, ico = true, jxl = true,
}

-- 1단계마다 약 25%(1.25배)씩 부드럽게 커지도록 세밀한 배율 단계 설정
local ZOOM_STEPS = { 1.0, 1.25, 1.56, 1.95, 2.44, 3.05, 3.81, 4.77, 6.0 }

local function is_image_file(file)
	if not file then return false end
	if file.mime and type(file.mime) == "function" then
		local m = file:mime()
		if m and m:find("^image/") then return true end
	end
	local name = tostring(file.url or file.name or ""):lower()
	local ext = name:match("%.([a-z0-9]+)$")
	return ext and IMAGE_EXTS[ext] or false
end

local function ensure_helper()
	local f = io.open(helper_path, "r")
	if f then
		f:close()
		return true
	end
	local swift_src = helper_path .. ".swift"
	local f_src = io.open(swift_src, "r")
	if f_src then
		f_src:close()
		os.execute("swiftc -module-cache-path /tmp/swift-module-cache -O '" .. swift_src .. "' -framework AppKit -framework CoreGraphics -framework ImageIO -framework UniformTypeIdentifiers -o '" .. helper_path .. "' 2>/dev/null")
		local f_check = io.open(helper_path, "r")
		if f_check then
			f_check:close()
			return true
		end
	end
	return false
end

local get_zoom_state = ya.sync(function(st, file_url_str)
	if not st.file_path or st.file_path ~= file_url_str then
		st.file_path = file_url_str
		st.zoom_idx = 1
		st.pan_x = 0.5
		st.pan_y = 0.5
		st.seq = 0
	end
	local idx = st.zoom_idx or 1
	return {
		zoom_idx = idx,
		zoom = ZOOM_STEPS[idx] or 1.0,
		pan_x = st.pan_x or 0.5,
		pan_y = st.pan_y or 0.5,
		seq = st.seq or 0,
	}
end)

local update_zoom_state = ya.sync(function(st, action)
	local h = cx and cx.active and cx.active.current and cx.active.current.hovered
	if not h or h.cha.is_dir then
		return { handled = false, fallback = action }
	end

	local p = tostring(h.url)
	local is_img = is_image_file(h)

	if st.file_path ~= p then
		st.file_path = p
		st.zoom_idx = 1
		st.pan_x = 0.5
		st.pan_y = 0.5
		st.seq = 0
	end

	local cur_idx = st.zoom_idx or 1
	local cur_zoom = ZOOM_STEPS[cur_idx] or 1.0
	local step = 0.20 / math.max(1.0, cur_zoom * 0.75)

	if action == "in" then
		if not is_img then
			return { handled = false }
		end
		st.zoom_idx = math.min(#ZOOM_STEPS, cur_idx + 1)
		st.seq = (st.seq or 0) + 1
		return { handled = true, zoom = ZOOM_STEPS[st.zoom_idx], seq = st.seq }
	elseif action == "out" then
		if not is_img or cur_idx <= 1 then
			return { handled = false }
		end
		st.zoom_idx = math.max(1, cur_idx - 1)
		if st.zoom_idx == 1 then
			st.pan_x = 0.5
			st.pan_y = 0.5
			st.seq = 0
		else
			st.seq = (st.seq or 0) + 1
		end
		return { handled = true, zoom = ZOOM_STEPS[st.zoom_idx], seq = st.seq }
	elseif action == "reset" then
		if not is_img or cur_idx <= 1 then
			return { handled = false }
		end
		st.zoom_idx = 1
		st.pan_x = 0.5
		st.pan_y = 0.5
		st.seq = 0
		return { handled = true, zoom = 1.0, seq = 0 }
	elseif action == "left" or action == "right" or action == "up" or action == "down" then
		if is_img and cur_idx > 1 then
			if action == "left" then
				st.pan_x = math.max(0.0, (st.pan_x or 0.5) - step)
			elseif action == "right" then
				st.pan_x = math.min(1.0, (st.pan_x or 0.5) + step)
			elseif action == "up" then
				st.pan_y = math.max(0.0, (st.pan_y or 0.5) - step)
			elseif action == "down" then
				st.pan_y = math.min(1.0, (st.pan_y or 0.5) + step)
			end
			st.seq = (st.seq or 0) + 1
			return { handled = true, zoom = ZOOM_STEPS[cur_idx], seq = st.seq }
		else
			return { handled = false, fallback = action }
		end
	end

	return { handled = false }
end)

local M = {}

function M:peek(job)
	local file_url_str = tostring(job.file.url)
	local state = get_zoom_state(file_url_str)
	local zoom_val = state and state.zoom or 1.0

	-- 1.0x 초기 상태에서도 동일한 image-crop 기준 스케일을 사용하여 + / - 시 갑작스러운 크기 점프를 원천 방지
	ensure_helper()
	local file_path = job.file.path and tostring(job.file.path) or file_url_str
	local seq_num = state and state.seq or 0
	local prev_tmp = string.format("/tmp/yazi-zoom-%d.jpg", (seq_num - 1) % 8)
	local out_tmp = string.format("/tmp/yazi-zoom-%d.jpg", seq_num % 8)
	if seq_num > 0 then
		os.remove(prev_tmp)
	end

	local area_w = job.area and job.area.w or 80
	local area_h = job.area and job.area.h or 40

	local out = Command(helper_path)
		:arg(file_path)
		:arg(out_tmp)
		:arg(string.format("%.4f", zoom_val))
		:arg(string.format("%.4f", state and state.pan_x or 0.5))
		:arg(string.format("%.4f", state and state.pan_y or 0.5))
		:arg(tostring(area_w))
		:arg(tostring(area_h))
		:output()

	if out and out.status.success then
		local _, err = ya.image_show(Url(out_tmp), job.area)
		ya.preview_widget(job, err)
	else
		return require("image"):peek(job)
	end
end

function M:seek(job)
	return require("image"):seek(job)
end

function M:preload(job)
	return true
end

function M:entry(job)
	local action = job and job.args and job.args[1] or ""
	local res = update_zoom_state(action)
	if not res then
		return
	end

	if res.handled then
		ya.emit("peek", { res.seq or 0, force = true })
	elseif res.fallback then
		if res.fallback == "down" then
			ya.emit("seek", { 5 })
		elseif res.fallback == "up" then
			ya.emit("seek", { -5 })
		elseif res.fallback == "left" then
			ya.emit("back", {})
		elseif res.fallback == "right" then
			ya.emit("forward", {})
		end
	end
end

return M
