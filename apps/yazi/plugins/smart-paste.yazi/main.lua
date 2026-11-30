local helper_path = os.getenv("HOME") .. "/.config/yazi/plugins/folder-size.yazi/icloud-calc"
local home = os.getenv("HOME")

local get_paste_context = ya.sync(function()
	local yanked = cx and cx.yanked
	if not yanked or #yanked == 0 then
		return nil
	end

	local srcs = {}
	for _, u in pairs(yanked) do
		local p = (type(u) == "userdata" and u.path) and tostring(u.path) or tostring(u)
		table.insert(srcs, p)
	end

	local cwd = cx.active and cx.active.current and tostring(cx.active.current.cwd) or ""
	return {
		is_cut = yanked.is_cut,
		srcs = srcs,
		dst_dir = cwd,
	}
end)

local function is_volumes_path(p)
	return p and p:sub(1, 9) == "/Volumes/"
end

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

local function get_volume_root(p)
	if not p then return nil end
	return p:match("^(/Volumes/[^/]+)")
end

local function path_exists(p)
	local out = Command("test"):arg("-e"):arg(p):output()
	return out and out.status.success
end

local function is_dir_path(p)
	local out = Command("test"):arg("-d"):arg(p):output()
	return out and out.status.success
end

local function unique_destination(dst_dir, basename)
	local base_dir = dst_dir:gsub("/+$", "")
	local candidate = base_dir .. "/" .. basename
	if not path_exists(candidate) then
		return candidate
	end

	local stem, ext = basename:match("^(.+)(%.[^%.]+)$")
	if not stem then
		stem = basename
		ext = ""
	end

	local idx = 1
	while true do
		local next_path = string.format("%s/%s_%d%s", base_dir, stem, idx, ext)
		if not path_exists(next_path) then
			return next_path
		end
		idx = idx + 1
	end
end

return {
	entry = function(_, job)
		local force = false
		if job and job.args then
			for _, a in ipairs(job.args) do
				if a == "force" or a == "--force" then
					force = true
				end
			end
			if job.args.force then
				force = true
			end
		end

		local ctx = get_paste_context()
		if not ctx or #ctx.srcs == 0 or ctx.dst_dir == "" then
			return
		end

		local ok_fs, folder_size = pcall(require, "folder-size")

		-- 1. iCloud 미다운로드(SF_DATALESS) 파일 확인 및 커널 동기 다운로드(Materialize)
		local check_cmd = Command(helper_path):arg("--has-dataless")
		for _, s in ipairs(ctx.srcs) do
			check_cmd = check_cmd:arg(s)
		end
		local check_out = check_cmd:output()
		local dataless_count = check_out and tonumber(check_out.stdout:match("(%d+)")) or 0

		if dataless_count and dataless_count > 0 then
			ya.notify {
				title = "iCloud 원본 다운로드",
				content = string.format("미다운로드 파일(%d개)을 클라우드에서 내려받는 중...", dataless_count),
				level = "info",
				timeout = 4,
			}

			local mat_cmd = Command(helper_path):arg("--materialize")
			for _, s in ipairs(ctx.srcs) do
				mat_cmd = mat_cmd:arg(s)
			end
			local mat_out = mat_cmd:output()
			if not mat_out or not mat_out.status.success then
				return ya.notify {
					title = "iCloud 다운로드 실패",
					content = "원본 파일을 iCloud에서 내려받지 못해 작업을 중단했습니다 (0B 방지).",
					level = "error",
					timeout = 5,
				}
			end
		end

		-- 2. iCloud 또는 NAS(/Volumes/...) 포함 여부 확인
		local use_safe_engine = is_volumes_path(ctx.dst_dir) or is_cloud_path(ctx.dst_dir) or (dataless_count > 0)
		local touches_volumes = is_volumes_path(ctx.dst_dir)
		for _, s in ipairs(ctx.srcs) do
			if is_volumes_path(s) then
				touches_volumes = true
				use_safe_engine = true
			elseif is_cloud_path(s) then
				use_safe_engine = true
			end
		end

		-- 순수 로컬 디스크 간 작업이면 Yazi 기본 paste 호출 (entry는 이미 async이므로 ya.async 호출 금지!)
		if not use_safe_engine then
			ya.emit("paste", { force = force })
			ya.sleep(0.3)
			if ok_fs and folder_size and folder_size.invalidate then
				local touched = { ctx.dst_dir }
				for _, s in ipairs(ctx.srcs) do table.insert(touched, s) end
				folder_size.invalidate(touched)
			end
			return
		end

		-- 3. iCloud 또는 NAS(/Volumes/...) 작업: _fclonefileat 0B 버그 및 SMB 잠금을 피해 rclone/mv로 1개씩 순차 전송
		if touches_volumes then
			Command("killall"):arg("ffmpeg"):arg("qlmanage"):output()
		end

		local action_label = ctx.is_cut and "이동" or "복사"
		local target_label = touches_volumes and "NAS" or "iCloud"
		if #ctx.srcs > 1 or touches_volumes or dataless_count > 0 then
			ya.notify {
				title = target_label .. " 순차 " .. action_label,
				content = string.format("%d개 항목을 하나씩 순차적으로 %s합니다...", #ctx.srcs, action_label),
				level = "info",
				timeout = 3,
			}
		end

		local rclone_bin = "/opt/homebrew/bin/rclone"
		local f_rc = io.open(rclone_bin, "r")
		if f_rc then
			f_rc:close()
		else
			rclone_bin = "rclone"
		end

		local failed = {}
		local dst_vol = get_volume_root(ctx.dst_dir)

		for _, src in ipairs(ctx.srcs) do
			local basename = src:gsub("/+$", ""):match("([^/]+)$")
			if basename then
				local dst_path
				if force and src ~= (ctx.dst_dir:gsub("/+$", "") .. "/" .. basename) then
					dst_path = ctx.dst_dir:gsub("/+$", "") .. "/" .. basename
				elseif ctx.is_cut and src == (ctx.dst_dir:gsub("/+$", "") .. "/" .. basename) then
					dst_path = nil -- 같은 자리에 잘라내기 붙여넣기 무시
				else
					dst_path = unique_destination(ctx.dst_dir, basename)
				end

				if dst_path then
					local done = false
					local src_vol = get_volume_root(src)

					-- 같은 볼륨 내에서의 이동(Cut)은 서버/파일시스템 즉시 rename(mv) 우선 시도
					if ctx.is_cut and src_vol == dst_vol then
						local mv_out = Command("mv"):arg("-f"):arg(src):arg(dst_path):output()
						if mv_out and mv_out.status.success then
							done = true
						end
					end

					-- rclone 순차 스트리밍 전송 (_fclonefileat 우회로 0B 복사 원천 차단 & SMB 호환)
					if not done then
						local subcmd = ctx.is_cut and "moveto" or "copyto"
						local cmd = Command(rclone_bin)
							:arg(subcmd)
							:arg(src)
							:arg(dst_path)
							:arg("--transfers=1")
							:arg("--checkers=1")
							:arg("--local-no-set-modtime")
							:arg("--no-update-modtime")
							:arg("--inplace")

						if ctx.is_cut and is_dir_path(src) then
							cmd = cmd:arg("--delete-empty-src-dirs")
						end

						local rc_out = cmd:output()
						if rc_out and rc_out.status.success then
							done = true
						else
							local fallback_out
							if ctx.is_cut then
								fallback_out = Command("mv"):arg("-f"):arg(src):arg(dst_path):output()
							else
								fallback_out = Command("cp"):arg("-R"):arg("-X"):arg(src):arg(dst_path):output()
							end
							if fallback_out and fallback_out.status.success then
								done = true
							else
								local err_str = (rc_out and rc_out.stderr or ""):gsub("^%s+", ""):gsub("%s+$", "")
								table.insert(failed, basename .. (err_str ~= "" and (" (" .. err_str .. ")") or ""))
							end
						end
					end
				end
			end
		end

		if ctx.is_cut and #failed == 0 then
			ya.emit("unyank", {})
		end

		ya.emit("refresh", {})

		if ok_fs and folder_size and folder_size.invalidate then
			local touched = { ctx.dst_dir }
			for _, s in ipairs(ctx.srcs) do table.insert(touched, s) end
			folder_size.invalidate(touched)
		end

		if #failed > 0 then
			ya.notify {
				title = action_label .. " 오류",
				content = "일부 항목 실패:\n" .. table.concat(failed, "\n"),
				level = "error",
				timeout = 6,
			}
		end
	end,
}
