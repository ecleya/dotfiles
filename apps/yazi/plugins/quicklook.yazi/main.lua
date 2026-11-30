local plugin_dir = os.getenv("HOME") .. "/.config/yazi/plugins/quicklook.yazi"
local helper_path = plugin_dir .. "/yazi-ql"
local plist_path = plugin_dir .. "/Info.plist"

local get_targets = ya.sync(function()
	local tab = cx and cx.active
	if not tab then
		return {}
	end
	local paths = {}
	for _, u in pairs(tab.selected) do
		local p = (type(u) == "userdata" and u.path) and tostring(u.path) or tostring(u)
		table.insert(paths, p)
	end
	if #paths == 0 and tab.current and tab.current.hovered then
		local h = tab.current.hovered
		local p = h.url and tostring(h.url) or tostring(h.path)
		table.insert(paths, p)
	end
	return paths
end)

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
		local cmd = string.format(
			"swiftc -module-cache-path /tmp/swift-module-cache -O '%s' -framework AppKit -framework Quartz -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker '%s' -o '%s' 2>/dev/null",
			swift_src,
			plist_path,
			helper_path
		)
		os.execute(cmd)
		local f_check = io.open(helper_path, "r")
		if f_check then
			f_check:close()
			return true
		end
	end
	return false
end

return {
	entry = function()
		local paths = get_targets()
		if #paths == 0 then
			return
		end

		Command("killall"):arg("yazi-ql"):arg("qlmanage"):output()

		if ensure_helper() then
			local cmd = Command(helper_path)
			for _, p in ipairs(paths) do
				cmd = cmd:arg(p)
			end
			-- 비동기 워커 안에서 실행 완료(창 닫힘)까지 유지하여 프로세스가 가비지 컬렉션으로 종료되지 않게 함
			cmd:output()
		else
			local cmd = Command("qlmanage"):arg("-p")
			for _, p in ipairs(paths) do
				cmd = cmd:arg(p)
			end
			cmd:output()
		end
	end,
}
