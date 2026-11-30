local state_dir = os.getenv("HOME") .. "/.local/state/yazi"
local cache_file = state_dir .. "/folder_sizes.cache"
local FOLDER_SIZE_TTL = 7200 -- 2시간 (초)
local folder_sizes = {}

-- 볼륨별 독립 단일 순차 큐 (Per-Volume Sequential Worker Queues)
-- 예: "local" (내장 SSD), "/Volumes/Data" (NAS 볼륨 1), "/Volumes/Backup" (외장 볼륨 2) 등
local volume_queues = {}
local dirty_cache = false
local is_paused = false
local active_cwd_vol = "local"

local helper_path = os.getenv("HOME") .. "/.config/yazi/plugins/folder-size.yazi/icloud-calc"

local function get_volume_key(path)
	if not path then
		return "local"
	end
	local vol = path:match("^(/Volumes/[^/]+)")
	return vol or "local"
end

local function get_vol_state(vol_key)
	vol_key = vol_key or "local"
	local vq = volume_queues[vol_key]
	if not vq then
		vq = {
			key = vol_key,
			queue = {},
			running = false,
			epoch = 0,
			done = 0,
			total = 0,
			in_flight = nil,
		}
		volume_queues[vol_key] = vq
	end
	return vq
end

local function load_cache()
	local f = io.open(cache_file, "r")
	if not f then
		return
	end
	local now = os.time()
	for line in f:lines() do
		local t, phys, log, is_cloud, is_dir, st, pct, m, p = line:match("^(%d+)\t(%d+)\t(%d+)\t([01])\t([01])\t([^\t]+)\t(%d+)\t(%d+)\t(.+)$")
		if t and phys and log and is_cloud and is_dir and st and pct and m and p then
			local timestamp = tonumber(t)
			if now - timestamp < FOLDER_SIZE_TTL then
				folder_sizes[p] = {
					time = timestamp,
					physical = tonumber(phys),
					logical = tonumber(log),
					is_cloud = (is_cloud == "1"),
					is_dir = (is_dir == "1"),
					status = (st ~= "-" and st or nil),
					pct = (pct ~= "0" and tonumber(pct) or nil),
					mtime = tonumber(m) or 0,
				}
			end
		else
			local t2, s2, m2, p2 = line:match("^(%d+)%s+(%d+)%s+(%d+)%s+(.+)$")
			if t2 and s2 and m2 and p2 then
				local timestamp = tonumber(t2)
				if now - timestamp < FOLDER_SIZE_TTL then
					folder_sizes[p2] = {
						time = timestamp,
						physical = tonumber(s2),
						logical = tonumber(s2),
						is_cloud = false,
						is_dir = true,
						mtime = tonumber(m2) or 0,
					}
				end
			end
		end
	end
	f:close()
end

local function save_cache()
	os.execute("mkdir -p '" .. state_dir:gsub("'", "'\\''") .. "'")
	local f = io.open(cache_file, "w")
	if not f then
		return
	end
	local now = os.time()
	for p, item in pairs(folder_sizes) do
		if now - item.time < FOLDER_SIZE_TTL then
			f:write(string.format(
				"%d\t%d\t%d\t%d\t%d\t%s\t%d\t%d\t%s\n",
				item.time,
				item.physical or item.size or 0,
				item.logical or item.size or 0,
				item.is_cloud and 1 or 0,
				item.is_dir and 1 or 0,
				item.status or "-",
				item.pct or 0,
				item.mtime or 0,
				p
			))
		end
	end
	f:close()
end

local function get_info(path, mtime)
	local cached = folder_sizes[path]
	if not cached then
		return nil
	end

	local now = os.time()
	if (now - cached.time) >= FOLDER_SIZE_TTL then
		folder_sizes[path] = nil
		return nil
	end

	if mtime and cached.mtime and cached.mtime > 0 then
		local cur_mtime = math.floor(tonumber(mtime) or 0)
		if cur_mtime > cached.mtime then
			folder_sizes[path] = nil
			return nil
		end
	end

	return cached
end

local function get_size(path, mtime)
	local info = get_info(path, mtime)
	if not info then
		return nil
	end
	return info.logical or info.physical or info.size
end

local function get_progress()
	local vq = volume_queues[active_cwd_vol]
	if not vq or not vq.running or vq.total <= 0 then
		return nil
	end
	return {
		done = math.min(vq.done + 1, vq.total),
		total = vq.total,
	}
end

local set_folder_sizes = ya.sync(function(_, entries)
	local now = os.time()
	if entries then
		for p, val in pairs(entries) do
			if type(val) == "table" then
				val.time = now
				folder_sizes[p] = val
			else
				folder_sizes[p] = {
					physical = val,
					logical = val,
					is_cloud = false,
					is_dir = true,
					time = now,
					mtime = 0,
				}
			end
		end
	end
	ui.render()
end)

local refresh_ui = ya.sync(function()
	local cur = cx and cx.active and cx.active.current
	if cur and cur.cwd and cur.files then
		local cwd = tostring(cur.cwd)
		local total_phys, total_log = 0, 0
		local all_known = true
		local has_cloud_only = false
		local is_cloud = false

		for i = 1, #cur.files do
			local f = cur.files[i]
			if f and f.cha then
				local p = tostring(f.url)
				local info = folder_sizes[p]
				if f.cha.is_dir then
					if not info then
						all_known = false
						break
					end
					total_phys = total_phys + (info.physical or 0)
					total_log = total_log + (info.logical or 0)
					if info.is_cloud then is_cloud = true end
					if info.status == "cloud_only" then has_cloud_only = true end
				else
					local sz = f.cha.len or 0
					if info then
						total_phys = total_phys + (info.physical or sz)
						total_log = total_log + (info.logical or sz)
						if info.is_cloud then is_cloud = true end
						if info.status == "cloud_only" then has_cloud_only = true end
					else
						total_phys = total_phys + sz
						total_log = total_log + sz
					end
				end
			end
		end

		if all_known and #cur.files > 0 and not folder_sizes[cwd] then
			folder_sizes[cwd] = {
				time = os.time(),
				physical = total_phys,
				logical = total_log,
				is_cloud = is_cloud,
				is_dir = true,
				status = is_cloud and (has_cloud_only and "cloud_only" or "downloaded") or nil,
				mtime = 0,
			}
		end
	end
	ui.render()
end)

-- 특정 볼륨 큐에서 다음 작업 1개를 꺼내는 sync 함수
local pop_next_task_for_vol = ya.sync(function(_, vol_key)
	local vq = get_vol_state(vol_key)
	if is_paused then
		return { paused = true }
	end
	if #vq.queue == 0 then
		vq.running = false
		vq.in_flight = nil
		vq.done = 0
		vq.total = 0
		ui.render()
		return nil
	end
	local task = table.remove(vq.queue, 1)
	vq.in_flight = task
	ui.render()
	return {
		task = task,
		epoch = vq.epoch,
		already_cached = (task.mode ~= "files-only") and (get_info(task.path, task.mtime) ~= nil),
	}
end)

local mark_task_done_for_vol = ya.sync(function(_, vol_key, task_epoch)
	local vq = get_vol_state(vol_key)
	vq.in_flight = nil
	if task_epoch == vq.epoch then
		vq.done = vq.done + 1
	end
	ui.render()
end)

local function calc_sizes_native(path, mode)
	local flag = "--" .. (mode or "single")
	local out, err = Command(helper_path):arg(flag):arg(path):output()
	if not out or not out.status.success then
		return nil, err
	end

	local results = {}
	for line in out.stdout:gmatch("[^\r\n]+") do
		local p, phys, log, is_cloud, is_dir, status, pct = line:match("^([^\t]+)\t(%d+)\t(%d+)\t([01])\t([01])\t([^\t]+)\t(%d+)$")
		if p then
			results[p] = {
				physical = tonumber(phys),
				logical = tonumber(log),
				is_cloud = (is_cloud == "1"),
				is_dir = (is_dir == "1"),
				status = (status ~= "-" and status or nil),
				pct = (pct ~= "0" and tonumber(pct) or nil),
			}
		end
	end
	return results
end

local function calc_sizes_du_single(path)
	local out, err = Command("du"):arg("-k"):arg("-s"):arg(path):output()
	if not out or not out.status.success then
		return nil, err
	end

	local results = {}
	for line in out.stdout:gmatch("[^\r\n]+") do
		local kb, dir_path = line:match("^(%d+)%s+(.+)$")
		if kb and dir_path then
			local sz = tonumber(kb) * 1024
			results[dir_path] = {
				physical = sz,
				logical = sz,
				is_cloud = false,
				is_dir = true,
				status = nil,
				pct = nil,
			}
		end
	end
	return results
end

local function calc_sizes(path, mode)
	mode = mode or "single"
	local results = calc_sizes_native(path, mode)
	if results and next(results) then
		return results
	end
	if mode == "single" then
		return calc_sizes_du_single(path)
	end
	return nil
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
		os.execute("swiftc -module-cache-path /tmp/swift-module-cache -O '" .. swift_src .. "' -o '" .. helper_path .. "' 2>/dev/null")
		local f_check = io.open(helper_path, "r")
		if f_check then
			f_check:close()
			return true
		end
	end
	return false
end

local home = os.getenv("HOME")
local function is_cloud_path(path)
	if not path then return false end
	if path:find("/Library/Mobile Documents", 1, true) or path:find("/com~apple~CloudDocs", 1, true) then
		return true
	end
	local p = path:gsub("/+$", "")
	if p == home .. "/Desktop" or p:sub(1, #home + 9) == home .. "/Desktop/" then
		return true
	end
	if p == home .. "/Documents" or p:sub(1, #home + 11) == home .. "/Documents/" then
		return true
	end
	if p == home .. "/Downloads" or p:sub(1, #home + 11) == home .. "/Downloads/" then
		return true
	end
	return false
end

-- 볼륨별로 정확히 1개씩만 독립 실행되는 순차 워커 시작기 (Sync 컨텍스트 전용)
local function ensure_vol_worker_started_from_sync(vol_key)
	local vq = get_vol_state(vol_key)
	if vq.running or #vq.queue == 0 then
		return
	end
	vq.running = true
	ui.render()

	ya.async(function()
		while true do
			local next_info = pop_next_task_for_vol(vol_key)
			if not next_info then
				break
			end

			if next_info.paused then
				ya.sleep(0.2)
			else
				local task = next_info.task
				if task and task.epoch == next_info.epoch and not next_info.already_cached then
					local results = calc_sizes(task.path, task.mode)
					if results and next(results) and not is_paused then
						if task.mtime and results[task.path] then
							results[task.path].mtime = task.mtime
						end
						set_folder_sizes(results)
						dirty_cache = true
					end
					if not is_paused and task.mode == "single" then
						mark_task_done_for_vol(vol_key, task.epoch)
					end
					ya.sleep(0.01)
				elseif task and task.mode == "single" then
					mark_task_done_for_vol(vol_key, task.epoch)
				end
			end
		end

		if dirty_cache then
			save_cache()
			dirty_cache = false
		end
		refresh_ui()
	end)
end

-- Sync 컨텍스트 전용: 해당 항목이 속한 볼륨 큐에 등록
local function enqueue_sync(item, priority)
	local vol_key = get_volume_key(item.path)
	local vq = get_vol_state(vol_key)

	for i, existing in ipairs(vq.queue) do
		if existing.path == item.path and existing.mode == item.mode then
			if priority and i > 1 then
				table.remove(vq.queue, i)
				table.insert(vq.queue, 1, item)
			end
			ensure_vol_worker_started_from_sync(vol_key)
			return
		end
	end

	if item.mode == "single" then
		vq.total = vq.total + 1
	end

	if priority then
		table.insert(vq.queue, 1, item)
	else
		table.insert(vq.queue, item)
	end
	ensure_vol_worker_started_from_sync(vol_key)
end

-- Sync 컨텍스트 전용: 현재 디렉토리가 속한 볼륨의 큐를 갱신 (다른 볼륨의 큐는 건드리지 않고 독립 유지!)
local rebuild_queue_sync = ya.sync(function()
	local cur = cx and cx.active and cx.active.current
	if not cur or not cur.cwd then
		return
	end

	local cwd = tostring(cur.cwd)
	local vol_key = get_volume_key(cwd)
	active_cwd_vol = vol_key

	local vq = get_vol_state(vol_key)
	vq.epoch = vq.epoch + 1
	local my_epoch = vq.epoch
	vq.queue = {}
	vq.done = 0
	vq.total = 0

	local hovered_path = cur.hovered and tostring(cur.hovered.url) or nil

	if is_cloud_path(cwd) then
		enqueue_sync({
			path = cwd,
			mode = "files-only",
			epoch = my_epoch,
		}, true)
	end

	if cur.files then
		local dirs = {}
		for i = 1, #cur.files do
			local f = cur.files[i]
			if f and f.cha and f.cha.is_dir then
				local p = tostring(f.url)
				local m = math.floor(f.cha.mtime or 0)
				if not get_info(p, m) then
					if p == hovered_path then
						table.insert(dirs, 1, { path = p, mtime = m })
					else
						table.insert(dirs, { path = p, mtime = m })
					end
				end
			end
		end

		for _, d in ipairs(dirs) do
			enqueue_sync({
				path = d.path,
				mode = "single",
				mtime = d.mtime,
				epoch = my_epoch,
			}, false)
		end
	end
end)

local invalidate_and_reschedule = ya.sync(function(_, paths)
	if paths and #paths > 0 then
		for _, raw_path in ipairs(paths) do
			local p = tostring(raw_path):gsub("/+$", "")
			local cur = p
			while cur and cur ~= "" and cur ~= "/" do
				folder_sizes[cur] = nil
				cur = cur:match("^(.+)/[^/]+$")
			end
			local prefix = p .. "/"
			for k in pairs(folder_sizes) do
				if k:sub(1, #prefix) == prefix then
					folder_sizes[k] = nil
				end
			end
		end
	end
	rebuild_queue_sync()
	ui.render()
end)

-- 파일 복사/이동 시작 시 즉시 용량 계산을 일시중지하고 실행 중인 icloud-calc를 선점(중단 후 재큐잉)하여 복사 지연 방지
local set_paused = ya.sync(function(_, val)
	is_paused = (val == true)
	if is_paused then
		for _, vq in pairs(volume_queues) do
			if vq.in_flight then
				table.insert(vq.queue, 1, vq.in_flight)
				vq.in_flight = nil
			end
		end
	else
		for vol_key, _ in pairs(volume_queues) do
			ensure_vol_worker_started_from_sync(vol_key)
		end
	end
end)

local function setup(self, opts)
	opts = opts or {}
	local ttl = opts.ttl or 7200
	FOLDER_SIZE_TTL = ttl

	ensure_helper()
	load_cache()

	-- 1. Hover 이벤트 (Sync 컨텍스트): 현재 호버된 폴더를 해당 볼륨 큐의 맨 앞(1순위)으로 즉시 승격
	ps.sub("hover", function()
		local h = cx and cx.active and cx.active.current and cx.active.current.hovered
		if not h then
			return
		end

		local path = tostring(h.url)
		local vol_key = get_volume_key(path)
		active_cwd_vol = vol_key
		local vq = get_vol_state(vol_key)

		local mtime = math.floor(h.cha.mtime or 0)
		if get_info(path, mtime) then
			return
		end

		if not h.cha.is_dir and not is_cloud_path(path) then
			return
		end

		if #vq.queue == 0 and not vq.running then
			rebuild_queue_sync()
		end

		enqueue_sync({
			path = path,
			mode = "single",
			mtime = mtime,
			epoch = vq.epoch,
		}, true)
	end)

	-- 2. CD 이벤트 (Sync 컨텍스트): 진입한 디렉토리가 속한 볼륨의 큐만 갱신 (타 볼륨 큐는 계속 백그라운드 진행)
	ps.sub("cd", function()
		rebuild_queue_sync()
	end)

	-- 3. 파일 변경 이벤트 (Sync 컨텍스트)
	ps.sub("trash", function(body)
		if not body or not body.urls then return end
		local paths = {}
		for _, u in ipairs(body.urls) do table.insert(paths, tostring(u)) end
		invalidate_and_reschedule(paths)
	end)

	ps.sub("delete", function(body)
		if not body or not body.urls then return end
		local paths = {}
		for _, u in ipairs(body.urls) do table.insert(paths, tostring(u)) end
		invalidate_and_reschedule(paths)
	end)

	ps.sub("move", function(body)
		if not body or not body.items then return end
		local paths = {}
		for _, item in ipairs(body.items) do
			if item.from then table.insert(paths, tostring(item.from)) end
			if item.to then table.insert(paths, tostring(item.to)) end
		end
		invalidate_and_reschedule(paths)
	end)

	ps.sub("duplicate", function(body)
		if not body or not body.items then return end
		local paths = {}
		for _, item in ipairs(body.items) do
			if item.to then table.insert(paths, tostring(item.to)) end
		end
		invalidate_and_reschedule(paths)
	end)

	ps.sub("rename", function(body)
		if not body then return end
		local paths = {}
		if body.from then table.insert(paths, tostring(body.from)) end
		if body.to then table.insert(paths, tostring(body.to)) end
		invalidate_and_reschedule(paths)
	end)

	ps.sub("bulk-rename", function(body)
		if not body then return end
		local paths = {}
		for from_u, to_u in pairs(body) do
			table.insert(paths, tostring(from_u))
			table.insert(paths, tostring(to_u))
		end
		invalidate_and_reschedule(paths)
	end)
end

return {
	setup = setup,
	get_size = get_size,
	get_info = get_info,
	get_progress = get_progress,
	set_paused = set_paused,
	invalidate = invalidate_and_reschedule,
}
