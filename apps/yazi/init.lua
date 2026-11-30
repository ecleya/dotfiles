-- Yazi Lua 초기화 스크립트
-- UI 컴포넌트 플러그인을 활성화하고 커스텀 스타일을 적용합니다.
-- 문서: https://yazi-rs.github.io/docs/configuration/init.lua

-- 1. Git 상태 플러그인 설정
-- 파일 목록 우측에 Git 변경 상태 (M, D, ?, clean 등) 표시
require("git"):setup {
	order = 1500,
}

-- 2. 풀 보더 플러그인 설정
-- 3개 패널 사이에 둥근 모서리(ROUNDED) 테두리를 적용하여 깔끔하고 모던한 UI 제공
require("full-border"):setup {
	type = ui.Border.ROUNDED,
}

-- 3. 폴더 용량 0.5초 대기 자동 계산 (하위 폴더 동시 추출, 2시간 디스크 캐시 및 파일 변경 시 버블업 무효화)
local folder_size = require("folder-size")
folder_size:setup {
	delay = 0.5,
	ttl = 7200,
}

-- 4. 파일/폴더 크기 및 iCloud 동기화 상태 포맷팅 헬퍼
-- 세트 A 구름 아이콘 (대괄호 없이 미니멀 표기):
--   󰅣 (md-cloud_outline, U+F0163): 원격 전용 (로컬 미다운로드)
--   󰅟 (md-cloud, U+F015F): 로컬 다운로드 완료
--   󰅠 (md-cloud_check, U+F0160): 다운로드 유지 (Keep Downloaded)
--   󰅢 %d%% (md-cloud_download, U+F0162): 다운로드 중
--   󰅧 %d%% (md-cloud_upload, U+F0167): 업로드 중
-- 비iCloud 로컬 파일/폴더는 구름 아이콘 없이 일반 크기만 표시
local function format_item_size(info, fallback_size, is_dir, item_count)
	-- 캐시 정보가 없는 경우 기본값 처리
	if not info then
		if is_dir then
			if fallback_size then
				return ya.readable_size(fallback_size)
			elseif item_count then
				return string.format("%d items", item_count)
			else
				return "folder"
			end
		else
			return fallback_size and ya.readable_size(fallback_size) or ""
		end
	end

	-- iCloud 외부 항목인 경우: 순수 로컬 크기만 단독 표시 (구름 아이콘 노이즈 방지)
	if not info.is_cloud then
		local sz = info.logical or info.physical or fallback_size
		if sz then
			return ya.readable_size(sz)
		elseif is_dir then
			return item_count and string.format("%d items", item_count) or "folder"
		else
			return ""
		end
	end

	-- iCloud 내부 항목인 경우:
	-- 1. 상태별 구름 아이콘 결정 (세트 A)
	local icon = ""
	local st = info.status
	if st == "cloud_only" then
		icon = "󰅣 "
	elseif st == "pinned" then
		icon = "󰅠 "
	elseif st == "downloading" then
		if info.pct and info.pct > 0 then
			icon = string.format("󰅢 %d%% ", info.pct)
		else
			icon = "󰅢 "
		end
	elseif st == "uploading" then
		if info.pct and info.pct > 0 then
			icon = string.format("󰅧 %d%% ", info.pct)
		else
			icon = "󰅧 "
		end
	elseif st == "downloaded" then
		icon = "󰅟 "
	else
		icon = "󰅟 "
	end

	-- 2. 용량 표기: 파일/폴더의 실제 원본 크기(Logical size) 깔끔하게 단일 표시
	local sz = info.logical or info.physical or fallback_size or 0
	local size_text = ya.readable_size(sz)

	return icon .. size_text
end

-- 5. 파일 목록 라인모드 커스텀 (크기/항목수/iCloud상태 + 수정 날짜 동시 표시)
function Linemode:size_and_mtime()
	local time = math.floor(self._file.cha.mtime or 0)
	local time_str = ""
	if time > 0 then
		local now_year = os.date("%Y")
		local file_year = os.date("%Y", time)
		if now_year == file_year then
			time_str = os.date("%m/%d %H:%M", time)
		else
			time_str = os.date("%Y-%m-%d", time)
		end
	end

	local path = tostring(self._file.url)
	local info = folder_size.get_info(path, self._file.cha.mtime)
	local count = nil
	if self._file.cha.is_dir then
		local folder = cx.active:history(self._file.url)
		count = folder and #folder.files or nil
	end

	local fallback = self._file:size()
	if not self._file.cha.is_dir and not fallback then
		fallback = self._file.cha.len
	end

	local size_str = format_item_size(info, fallback, self._file.cha.is_dir, count)

	if size_str ~= "" and time_str ~= "" then
		return string.format("%s  %s", size_str, time_str)
	elseif size_str ~= "" then
		return size_str
	else
		return time_str
	end
end

-- 6. 하단 상태바(Status bar) 커스텀: 실제 크기 및 iCloud 상태 표시
function Status:length()
	local h = self._current.hovered
	if not h then
		return ui.Line {}
	end

	local path = tostring(h.url)
	local info = folder_size.get_info(path, h.cha.mtime)
	local count = nil
	if h.cha.is_dir then
		local folder = cx.active:history(h.url)
		count = folder and #folder.files or nil
	end

	local fallback = h:size()
	if not h.cha.is_dir and not fallback then
		fallback = h.cha.len
	end

	local size_str = format_item_size(info, fallback, h.cha.is_dir, count)
	local prog = folder_size.get_progress and folder_size.get_progress() or nil
	local prog_str = prog and string.format("  󰔟 %d/%d", prog.done, prog.total) or ""
	local str = " " .. size_str .. prog_str .. " "

	local style = self:style()
	return ui.Line {
		ui.Span(str):style(style.alt),
		ui.Span(th.status.sep_left.close):fg(style.alt:bg()),
	}
end
