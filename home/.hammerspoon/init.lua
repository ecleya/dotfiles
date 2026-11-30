-- ============================================================================
-- Hammerspoon 슬롯 기반 창 관리 엔진 (init.lua)
-- ============================================================================
-- 핵심 구조:
--   - 트리거 앱이 왼쪽 메인 자리를 결정하고, 짝 앱과 모든 독립 앱은 오른쪽에 도킹됩니다.
--   - 2분할(left / right)을 기본으로 하며, 3~4분할(left_top, left_bottom, right_top, right_bottom)
--     슬롯 구조를 그대로 지원합니다.

hs.window.animationDuration = 0

local config = require("config")

-- 가비지 컬렉션 방지를 위해 전역 테이블에 엔진 상태와 워처를 보관합니다.
local WM = {
  slots = {},           -- 현재 배치된 슬롯 -> hs.window
  activeGroupId = nil,  -- 현재 활성 그룹 id (또는 "adhoc:<app>" 세션 키)
  ratios = {},          -- 세션별 비율 저장: [sessionKey] = { left, rightTop, leftTop }
  fullscreen = nil,     -- 임시 전체화면 상태: { winId = number, win = hs.window }
  pip = { stashed = false, lastPos = nil, stashSide = nil, animTimer = nil },
  lastRightSlot = "right_top",
  lastLeftSlot  = "left_top",
  suppressDepth = 0,
  suppressUntil = 0,
  watchers = {},
  hotkeys = {},
}
_G.SlotWM = WM

-- ----------------------------------------------------------------------------
-- 유틸리티: 알림, 가드, 비율 관리
-- ----------------------------------------------------------------------------

local function notify(msg)
  if config.showAlerts then
    hs.alert.closeAll(0)
    hs.alert.show(msg, config.alertDuration or 0.8)
  end
end

local function clamp(val, minVal, maxVal)
  if val < minVal then return minVal end
  if val > maxVal then return maxVal end
  return val
end

local function isSuppressed()
  return WM.suppressDepth > 0 or hs.timer.secondsSinceEpoch() < WM.suppressUntil
end

local function withSuppressedWatcher(fn, cooldown)
  WM.suppressDepth = WM.suppressDepth + 1
  local ok, err = pcall(fn)
  WM.suppressDepth = math.max(0, WM.suppressDepth - 1)
  WM.suppressUntil = hs.timer.secondsSinceEpoch() + (cooldown or 0.25)
  if not ok then
    hs.printf("[SlotWM] Error: %s", tostring(err))
  end
  return ok
end

local function currentSessionKey()
  return WM.activeGroupId or "__default__"
end

local function getRatios(sessionKey)
  local key = sessionKey or currentSessionKey()
  if not WM.ratios[key] then
    WM.ratios[key] = {
      left     = config.defaultLeftRatio or 0.60,
      rightTop = config.defaultRightTopRatio or 0.50,
      leftTop  = config.defaultLeftTopRatio or 0.50,
    }
  end
  return WM.ratios[key]
end

-- ----------------------------------------------------------------------------
-- 앱 및 창 판별 유틸리티
-- ----------------------------------------------------------------------------

local function isValidWindow(win)
  if not win then return false end
  local ok, id = pcall(function() return win:id() end)
  if not ok or not id then return false end
  local okStd, isStd = pcall(function() return win:isStandard() end)
  if not okStd or not isStd then return false end
  local okMin, isMin = pcall(function() return win:isMinimized() end)
  if not okMin or isMin then return false end
  local okApp, app = pcall(function() return win:application() end)
  if not okApp or not app or not app:isRunning() then return false end
  return true
end

local function matchesAppSpec(app, spec)
  if not app or not spec then return false end
  local appBundle = app:bundleID()
  local appName   = app:name()

  if type(spec) == "string" then
    return (appBundle ~= nil and appBundle == spec) or (appName ~= nil and appName == spec)
  end

  if type(spec) == "table" then
    -- Bundle ID가 지정되어 있으면 Bundle ID 일치를 최우선으로 확인
    if spec.bundleID and spec.bundleID ~= "" then
      if appBundle and appBundle ~= "" then
        return appBundle == spec.bundleID
      end
      return spec.name ~= nil and appName == spec.name
    end
    if spec.name and spec.name ~= "" then
      return appName == spec.name
    end
  end

  return false
end

local function getAppKey(app)
  if not app then return nil end
  for key, spec in pairs(config.apps or {}) do
    if matchesAppSpec(app, spec) then
      return key
    end
  end
  return nil
end

local function isSharedApp(app)
  local key = getAppKey(app)
  if not key then return false end
  for _, sharedKey in ipairs(config.sharedApps or {}) do
    if sharedKey == key then
      return true
    end
  end
  return false
end

local function isExcludedApp(app)
  if not app then return true end
  for _, entry in ipairs(config.excludedApps or {}) do
    if matchesAppSpec(app, entry) then
      return true
    end
  end
  return false
end

local function isFullscreenApp(app)
  if not app then return false end
  for _, entry in ipairs(config.fullscreenApps or {}) do
    if matchesAppSpec(app, entry) then
      return true
    end
  end
  return false
end

local function isManageableWindow(win)
  if not isValidWindow(win) then return false end

  local app = win:application()
  if isExcludedApp(app) then return false end

  -- 팝업, 시트, 시스템 다이얼로그, 플로팅 유틸리티 제외
  local okSub, subrole = pcall(function() return win:subrole() end)
  if okSub and subrole and subrole ~= "AXStandardWindow" then
    return false
  end

  -- 제목 패턴 예외 확인
  local okTitle, title = pcall(function() return win:title() end)
  if okTitle and title and title ~= "" then
    for _, pat in ipairs(config.excludedWindowTitlePatterns or {}) do
      if string.find(title, pat) then
        return false
      end
    end
  end

  -- 네이티브 macOS 전체화면 창은 간섭하지 않음
  local okFull, isNativeFull = pcall(function() return win:isFullScreen() end)
  if okFull and isNativeFull then
    return false
  end

  return true
end

local function getStandardWindow(app)
  if not app or not app:isRunning() then return nil end

  local main = app:mainWindow()
  if isManageableWindow(main) then
    return main
  end

  for _, w in ipairs(app:allWindows() or {}) do
    if isManageableWindow(w) then
      return w
    end
  end
  return nil
end

-- 실행 중인 앱만 조회 (미실행 앱은 절대 새로 실행하지 않음)
local function findRunningAppByKey(appKey)
  local spec = config.apps and config.apps[appKey]
  if not spec then return nil end

  if spec.bundleID and spec.bundleID ~= "" then
    local apps = hs.application.applicationsForBundleID(spec.bundleID)
    if apps and #apps > 0 then
      for _, app in ipairs(apps) do
        if app:isRunning() then
          return app
        end
      end
    end
  end

  for _, app in ipairs(hs.application.runningApplications()) do
    if app:isRunning() and matchesAppSpec(app, spec) then
      return app
    end
  end

  return nil
end

local function findGroupByTriggerApp(app)
  if not app or isSharedApp(app) then return nil end
  local appKey = getAppKey(app)
  if not appKey then return nil end

  for _, group in ipairs(config.groups or {}) do
    if group.trigger == appKey then
      return group
    end
  end
  return nil
end

-- Electron/Safari WebApp의 AXEnhancedUserInterface 간섭을 피해 즉시 정확한 크기로 배치
local function setWindowFrame(win, rect)
  if not isValidWindow(win) or not rect then return end
  local app = win:application()
  local axApp = nil
  local wasEnhanced = false

  if app and hs.axuielement and hs.axuielement.applicationElement then
    local okAx, elem = pcall(hs.axuielement.applicationElement, app)
    if okAx and elem then
      axApp = elem
      local ok, val = pcall(function() return axApp.AXEnhancedUserInterface end)
      if ok and val then
        wasEnhanced = true
        pcall(function() axApp.AXEnhancedUserInterface = false end)
      end
    end
  end

  pcall(function() win:setFrame(rect, 0) end)

  if wasEnhanced and axApp then
    pcall(function() axApp.AXEnhancedUserInterface = true end)
  end
end

-- ----------------------------------------------------------------------------
-- 슬롯 상태 관리 및 기하 계산 (2~4분할 확장 지원)
-- ----------------------------------------------------------------------------

local LEFT_SLOTS  = { "left", "left_top", "left_bottom" }
local RIGHT_SLOTS = { "right", "right_top", "right_bottom" }
local ALL_SLOTS   = { "left", "left_top", "left_bottom", "right", "right_top", "right_bottom" }

local function pruneInvalidSlots()
  for _, slot in ipairs(ALL_SLOTS) do
    local win = WM.slots[slot]
    if win then
      local valid = isValidWindow(win)
      local app = valid and win:application()
      if not valid or (app and app:isHidden()) then
        WM.slots[slot] = nil
      end
    end
  end
end

local function getSlotOfWindow(win)
  if not win then return nil end
  local ok, targetId = pcall(function() return win:id() end)
  if not ok or not targetId then return nil end

  for _, slot in ipairs(ALL_SLOTS) do
    local w = WM.slots[slot]
    if w and isValidWindow(w) and w:id() == targetId then
      return slot
    end
  end
  return nil
end

local function getActiveSideSlots(sideList)
  local active = {}
  for _, slot in ipairs(sideList) do
    if WM.slots[slot] and isValidWindow(WM.slots[slot]) then
      table.insert(active, slot)
    end
  end
  return active
end

local function getTargetScreen()
  local focused = hs.window.focusedWindow()
  if focused and isValidWindow(focused) then
    return focused:screen()
  end
  for _, slot in ipairs(ALL_SLOTS) do
    if WM.slots[slot] and isValidWindow(WM.slots[slot]) then
      return WM.slots[slot]:screen()
    end
  end
  return hs.screen.mainScreen()
end

local function computeSlotFrames(screenFrame, ratios)
  local g = config.gap or 0
  local x = screenFrame.x + g
  local y = screenFrame.y + g
  local w = screenFrame.w - (g * 2)
  local h = screenFrame.h - (g * 2)

  local leftActive  = getActiveSideSlots(LEFT_SLOTS)
  local rightActive = getActiveSideSlots(RIGHT_SLOTS)

  local hasLeft  = #leftActive > 0
  local hasRight = #rightActive > 0

  local frames = {}
  if not hasLeft and not hasRight then
    return frames
  end

  local leftX, leftW, rightX, rightW
  if hasLeft and hasRight then
    leftW  = math.floor((w - g) * ratios.left + 0.5)
    rightW = (w - g) - leftW
    leftX  = x
    rightX = x + leftW + g
  elseif hasLeft then
    -- 오른쪽에 활성 창이 없으면 왼쪽 메인 창이 화면 전체(100%)를 채움
    leftX, leftW = x, w
  else
    -- 왼쪽 슬롯이 비어 있어도 우측 도킹 앱은 전체화면으로 퍼지지 않고 오른쪽(40%) 슬롯을 유지
    leftW  = math.floor((w - g) * ratios.left + 0.5)
    rightW = (w - g) - leftW
    rightX = x + leftW + g
  end

  local function assignColumn(activeList, fullSlot, topSlot, bottomSlot, colX, colW, topRatio)
    if #activeList == 0 then return end
    local hasTop    = WM.slots[topSlot] ~= nil
    local hasBottom = WM.slots[bottomSlot] ~= nil
    local hasFull   = WM.slots[fullSlot] ~= nil

    if hasTop and hasBottom then
      local topH = math.floor((h - g) * topRatio + 0.5)
      local botH = (h - g) - topH
      frames[topSlot]    = { x = colX, y = y,            w = colW, h = topH }
      frames[bottomSlot] = { x = colX, y = y + topH + g, w = colW, h = botH }
    else
      local onlySlot = hasFull and fullSlot or (hasTop and topSlot or bottomSlot)
      frames[onlySlot] = { x = colX, y = y, w = colW, h = h }
    end
  end

  assignColumn(leftActive,  "left",  "left_top",  "left_bottom",  leftX,  leftW,  ratios.leftTop)
  assignColumn(rightActive, "right", "right_top", "right_bottom", rightX, rightW, ratios.rightTop)

  return frames
end

local function applyLayout(screenOverride)
  pruneInvalidSlots()

  if WM.fullscreen then
    if isValidWindow(WM.fullscreen.win) then
      local scr = screenOverride or WM.fullscreen.win:screen() or getTargetScreen()
      setWindowFrame(WM.fullscreen.win, scr:frame())
      return
    else
      WM.fullscreen = nil
    end
  end

  local scr = screenOverride or getTargetScreen()
  if not scr then return end

  local ratios = getRatios()
  local frames = computeSlotFrames(scr:frame(), ratios)

  for slot, rect in pairs(frames) do
    local win = WM.slots[slot]
    if win and isValidWindow(win) then
      setWindowFrame(win, rect)
    end
  end
end

local function clearRightSlots()
  for _, slot in ipairs(RIGHT_SLOTS) do
    WM.slots[slot] = nil
  end
end

local function clearLeftSlots()
  for _, slot in ipairs(LEFT_SLOTS) do
    WM.slots[slot] = nil
  end
end

local function hideAppsInSlots(slotList, keepApp)
  local keepPid = keepApp and keepApp:pid() or nil
  local hiddenPids = {}

  for _, slot in ipairs(slotList) do
    local win = WM.slots[slot]
    if win and isValidWindow(win) then
      local app = win:application()
      if app and app:isRunning() then
        local pid = app:pid()
        if pid ~= keepPid and not hiddenPids[pid] then
          hiddenPids[pid] = true
          pcall(function() app:hide() end)
        end
      end
    end
  end
end

local function rememberSlotFocus(slot)
  if slot == "right_top" or slot == "right_bottom" then
    WM.lastRightSlot = slot
  elseif slot == "left_top" or slot == "left_bottom" then
    WM.lastLeftSlot = slot
  end
end

-- ----------------------------------------------------------------------------
-- 핵심 동작 1: 트리거 앱 전환
-- ----------------------------------------------------------------------------

local function activateGroup(group, triggerApp)
  local triggerWin = getStandardWindow(triggerApp)
  if not triggerWin then return end

  -- 이미 같은 그룹이 활성화되어 있고 트리거 창이 현재 왼쪽 슬롯에 떠 있으면
  -- 사용자 비율과 현재 오른쪽 창(독립 앱 등)을 그대로 유지합니다.
  local existingSlot = getSlotOfWindow(triggerWin)
  if WM.activeGroupId == group.id and existingSlot then
    rememberSlotFocus(existingSlot)
    return
  end

  withSuppressedWatcher(function()
    WM.fullscreen = nil

    -- 이전 왼쪽 메인 앱 숨김 처리 (단, 새로 활성화된 트리거 앱 자신은 제외)
    hideAppsInSlots(LEFT_SLOTS, triggerApp)

    WM.activeGroupId = group.id
    clearLeftSlots()
    clearRightSlots()

    -- 그룹에 정의된 슬롯별 실행 중인 앱 매칭 (미실행 앱은 절대 실행하지 않음)
    local pairedWindowsToRaise = {}

    for slot, appKey in pairs(group.slots or {}) do
      if appKey == group.trigger then
        WM.slots[slot] = triggerWin
      else
        local pairedApp = findRunningAppByKey(appKey)
        if pairedApp then
          -- 숨겨져 있던 짝 앱이라면 잠깐 unhide 후 실제 창이 있는지 확인
          local wasHidden = pairedApp:isHidden()
          if wasHidden then
            pcall(function() pairedApp:unhide() end)
          end
          local pairedWin = getStandardWindow(pairedApp)
          if pairedWin then
            WM.slots[slot] = pairedWin
            table.insert(pairedWindowsToRaise, pairedWin)
          elseif wasHidden then
            -- 창이 전혀 없는 앱이었다면 다시 원래 숨김 상태로 복원
            pcall(function() pairedApp:hide() end)
          end
        end
      end
    end

    -- 그룹 slots에 트리거가 명시되지 않았을 경우 안전장치로 left에 배치
    if not getSlotOfWindow(triggerWin) then
      WM.slots.left = triggerWin
    end

    -- 짝 앱을 전면으로 올린 뒤, 트리거 앱에 포커스를 유지
    for _, pw in ipairs(pairedWindowsToRaise) do
      pcall(function() pw:raise() end)
    end
    pcall(function() triggerWin:raise() end)
    pcall(function() triggerWin:focus() end)

    applyLayout(triggerWin:screen())
  end, 0.30)
end

-- ----------------------------------------------------------------------------
-- 핵심 동작 2: 공유 앱(Loggie) 및 독립 앱 우측 도킹
-- ----------------------------------------------------------------------------

local function dockToRight(app)
  local win = getStandardWindow(app)
  if not win then return end

  -- 이미 화면의 활성 슬롯에 배치된 창으로 포커스만 이동한 경우: 비율·레이아웃 유지
  local existingSlot = getSlotOfWindow(win)
  if existingSlot then
    rememberSlotFocus(existingSlot)
    return
  end

  -- 예외적으로 항상 전체화면(100%)으로 열리도록 지정된 앱 처리
  if isFullscreenApp(app) then
    withSuppressedWatcher(function()
      setWindowFrame(win, win:screen():frame())
    end, 0.15)
    return
  end

  withSuppressedWatcher(function()
    -- 임시 전체화면 상태였다면 해제하고 분할 복귀
    if WM.fullscreen and WM.fullscreen.winId ~= win:id() then
      WM.fullscreen = nil
    end

    -- 현재 왼쪽 메인 창은 건드리지 않고 오른쪽 40% 전체 높이에 도킹
    clearRightSlots()
    WM.slots.right = win
    applyLayout(win:screen())
  end, 0.20)
end

-- ----------------------------------------------------------------------------
-- 앱 활성화 이벤트 핸들러
-- ----------------------------------------------------------------------------

local function handleAppActivated(app, retryCount)
  if isSuppressed() then return end
  if not app or isExcludedApp(app) then return end

  -- 새로 실행된 웹앱(Safari WebApp)이나 Electron 앱은 창 생성이 약간 지연될 수 있어 짧게 재시도
  if not getStandardWindow(app) then
    local retries = retryCount or 0
    if retries < 3 then
      hs.timer.doAfter(0.20, function()
        local front = hs.application.frontmostApplication()
        if front and app:isRunning() and front:pid() == app:pid() then
          handleAppActivated(app, retries + 1)
        end
      end)
    end
    return
  end

  -- 1) 트리거 앱인지 확인 (공유 앱은 findGroupByTriggerApp 내부에서 제외됨)
  local group = findGroupByTriggerApp(app)
  if group then
    activateGroup(group, app)
    return
  end

  -- 2) 공유 앱(Loggie) 또는 모든 일반 독립 앱 -> 오른쪽 도킹 (왼쪽 메인 유지)
  dockToRight(app)
end

-- ----------------------------------------------------------------------------
-- 키보드 단축키 액션 (7가지 필수 기능 + 앱 정보 확인)
-- ----------------------------------------------------------------------------

-- 1. 방향 포커스 이동 (현재 활성 슬롯 창들 사이에서만 이동)
local function focusDirection(dir)
  pruneInvalidSlots()
  local focused = hs.window.focusedWindow()
  local curSlot = getSlotOfWindow(focused)

  local targetSlot = nil

  if dir == "right" then
    if curSlot == "left" or curSlot == "left_top" or curSlot == "left_bottom" or not curSlot then
      if WM.slots.right then
        targetSlot = "right"
      elseif WM.slots[WM.lastRightSlot] then
        targetSlot = WM.lastRightSlot
      elseif WM.slots.right_top then
        targetSlot = "right_top"
      elseif WM.slots.right_bottom then
        targetSlot = "right_bottom"
      end
    end
  elseif dir == "left" then
    if curSlot == "right" or curSlot == "right_top" or curSlot == "right_bottom" or not curSlot then
      if WM.slots.left then
        targetSlot = "left"
      elseif WM.slots[WM.lastLeftSlot] then
        targetSlot = WM.lastLeftSlot
      elseif WM.slots.left_top then
        targetSlot = "left_top"
      elseif WM.slots.left_bottom then
        targetSlot = "left_bottom"
      end
    end
  elseif dir == "down" then
    if curSlot == "right_top" and WM.slots.right_bottom then
      targetSlot = "right_bottom"
    elseif curSlot == "left_top" and WM.slots.left_bottom then
      targetSlot = "left_bottom"
    end
  elseif dir == "up" then
    if curSlot == "right_bottom" and WM.slots.right_top then
      targetSlot = "right_top"
    elseif curSlot == "left_bottom" and WM.slots.left_top then
      targetSlot = "left_top"
    end
  end

  if targetSlot and WM.slots[targetSlot] and isValidWindow(WM.slots[targetSlot]) then
    rememberSlotFocus(targetSlot)
    withSuppressedWatcher(function()
      WM.slots[targetSlot]:focus()
    end, 0.15)
  end
end

-- 2. 좌·우 (및 3~4분할 시 상·하) 자리 맞바꾸기
local function swapHorizontal()
  pruneInvalidSlots()
  local focused = hs.window.focusedWindow()
  local curSlot = getSlotOfWindow(focused)

  local leftSlot = (curSlot == "left" or curSlot == "left_top" or curSlot == "left_bottom") and curSlot
    or (WM.slots.left and "left")
    or (WM.slots[WM.lastLeftSlot] and WM.lastLeftSlot)
    or (WM.slots.left_top and "left_top")
    or (WM.slots.left_bottom and "left_bottom")

  local rightSlot = (curSlot == "right" or curSlot == "right_top" or curSlot == "right_bottom") and curSlot
    or (WM.slots.right and "right")
    or (WM.slots[WM.lastRightSlot] and WM.lastRightSlot)
    or (WM.slots.right_top and "right_top")
    or (WM.slots.right_bottom and "right_bottom")

  if not leftSlot or not rightSlot then
    notify("맞바꿀 좌·우 창이 모두 열려 있어야 합니다")
    return
  end

  withSuppressedWatcher(function()
    WM.fullscreen = nil
    WM.slots[leftSlot], WM.slots[rightSlot] = WM.slots[rightSlot], WM.slots[leftSlot]
    applyLayout()
    if focused and isValidWindow(focused) then
      focused:focus()
    end
  end, 0.20)
end

local function swapVertical()
  pruneInvalidSlots()
  local focused = hs.window.focusedWindow()
  local curSlot = getSlotOfWindow(focused)

  if (curSlot == "right_top" or curSlot == "right_bottom")
    and WM.slots.right_top and WM.slots.right_bottom then
    withSuppressedWatcher(function()
      WM.fullscreen = nil
      WM.slots.right_top, WM.slots.right_bottom = WM.slots.right_bottom, WM.slots.right_top
      applyLayout()
      if focused and isValidWindow(focused) then focused:focus() end
    end, 0.20)
  elseif (curSlot == "left_top" or curSlot == "left_bottom")
    and WM.slots.left_top and WM.slots.left_bottom then
    withSuppressedWatcher(function()
      WM.fullscreen = nil
      WM.slots.left_top, WM.slots.left_bottom = WM.slots.left_bottom, WM.slots.left_top
      applyLayout()
      if focused and isValidWindow(focused) then focused:focus() end
    end, 0.20)
  end
end

-- 3. 왼쪽 메인으로 승격 (오른쪽 도킹 창 → 왼쪽 메인 60%, 기존 왼쪽 앱 숨김)
local function promoteToLeft()
  pruneInvalidSlots()
  local focused = hs.window.focusedWindow()
  local curSlot = getSlotOfWindow(focused)

  local targetWin = nil
  local targetSlot = nil

  if curSlot == "right" or curSlot == "right_top" or curSlot == "right_bottom" then
    targetWin  = WM.slots[curSlot]
    targetSlot = curSlot
  elseif WM.slots.right then
    targetWin  = WM.slots.right
    targetSlot = "right"
  elseif WM.slots[WM.lastRightSlot] then
    targetWin  = WM.slots[WM.lastRightSlot]
    targetSlot = WM.lastRightSlot
  elseif WM.slots.right_top then
    targetWin  = WM.slots.right_top
    targetSlot = "right_top"
  elseif WM.slots.right_bottom then
    targetWin  = WM.slots.right_bottom
    targetSlot = "right_bottom"
  end

  if not targetWin or not isValidWindow(targetWin) then
    notify("오른쪽에 승격할 창이 없습니다")
    return
  end

  local targetApp = targetWin:application()

  withSuppressedWatcher(function()
    WM.fullscreen = nil

    -- 기존 왼쪽 메인 앱 숨김 처리
    hideAppsInSlots(LEFT_SLOTS, targetApp)
    clearLeftSlots()

    -- 승격 대상을 오른쪽 슬롯에서 빼고 왼쪽 메인으로 배치
    WM.slots[targetSlot] = nil
    WM.slots.left = targetWin

    -- 즉석(ad-hoc) 세션으로 전환해 추후 트리거 앱 복귀 시 정상 전환되도록 유지
    local appId = (targetApp and (targetApp:bundleID() or targetApp:name())) or tostring(targetWin:id())
    WM.activeGroupId = "adhoc:" .. appId

    -- 오른쪽에 남은 창이 없어도 왼쪽 메인 60% 자리로 배치해 다음 독립 앱 도킹 대기
    local scr = targetWin:screen() or getTargetScreen()
    local ratios = getRatios()
    local rightActive = getActiveSideSlots(RIGHT_SLOTS)

    if #rightActive > 0 then
      applyLayout(scr)
    else
      local g = config.gap or 0
      local f = scr:frame()
      local w = f.w - (g * 2)
      local h = f.h - (g * 2)
      local leftW = math.floor((w - g) * ratios.left + 0.5)
      setWindowFrame(targetWin, { x = f.x + g, y = f.y + g, w = leftW, h = h })
    end

    targetWin:focus()
  end, 0.25)

  local appName = targetApp and targetApp:name() or "창"
  notify(string.format("왼쪽 메인으로 승격: %s", appName))
end

-- 4. 경계선 연동 크기 조절 (좌/우 ±5%, 상/하 ±5%)
local function resizeHorizontal(delta)
  pruneInvalidSlots()
  if WM.fullscreen then
    WM.fullscreen = nil
  end

  local ratios = getRatios()
  ratios.left = clamp(ratios.left + delta, config.minRatio or 0.20, config.maxRatio or 0.80)
  applyLayout()

  local leftPct  = math.floor(ratios.left * 100 + 0.5)
  local rightPct = 100 - leftPct
  notify(string.format("분할 비율: %d%% : %d%%", leftPct, rightPct))
end

local function resizeVertical(delta)
  pruneInvalidSlots()
  if WM.fullscreen then
    WM.fullscreen = nil
  end

  local focused = hs.window.focusedWindow()
  local curSlot = getSlotOfWindow(focused)
  local ratios  = getRatios()

  local onLeftSplit  = (curSlot == "left_top" or curSlot == "left_bottom")
    and WM.slots.left_top and WM.slots.left_bottom
  local hasRightSplit = WM.slots.right_top and WM.slots.right_bottom

  if onLeftSplit then
    ratios.leftTop = clamp(ratios.leftTop + delta, config.minRatio or 0.20, config.maxRatio or 0.80)
    applyLayout()
    local topPct = math.floor(ratios.leftTop * 100 + 0.5)
    notify(string.format("좌측 상/하 비율: %d%% : %d%%", topPct, 100 - topPct))
  elseif hasRightSplit then
    ratios.rightTop = clamp(ratios.rightTop + delta, config.minRatio or 0.20, config.maxRatio or 0.80)
    applyLayout()
    local topPct = math.floor(ratios.rightTop * 100 + 0.5)
    notify(string.format("우측 상/하 비율: %d%% : %d%%", topPct, 100 - topPct))
  else
    notify("상/하 분할된 슬롯이 없습니다")
  end
end

-- 5. 임시 전체화면 토글 (스페이스 전환 없음, 복원 시 직전 비율 유지)
local function toggleFullscreen()
  local focused = hs.window.focusedWindow()
  if not focused or not isValidWindow(focused) then return end

  withSuppressedWatcher(function()
    if WM.fullscreen then
      local wasSame = (WM.fullscreen.winId == focused:id())
      WM.fullscreen = nil
      applyLayout(focused:screen())
      if wasSame then
        focused:focus()
        return
      end
    end

    WM.fullscreen = {
      winId = focused:id(),
      win   = focused,
    }
    setWindowFrame(focused, focused:screen():frame())
    focused:focus()
  end, 0.20)
end

-- 6. 기본 비율(60:40) 리셋
local function resetRatios()
  local key = currentSessionKey()
  WM.ratios[key] = {
    left     = config.defaultLeftRatio or 0.60,
    rightTop = config.defaultRightTopRatio or 0.50,
    leftTop  = config.defaultLeftTopRatio or 0.50,
  }
  WM.fullscreen = nil
  applyLayout()

  local leftPct = math.floor((config.defaultLeftRatio or 0.60) * 100 + 0.5)
  notify(string.format("기본 비율 복원 (%d%% : %d%%)", leftPct, 100 - leftPct))
end

-- 7. 설정 리로드
local function reloadConfig()
  hs.reload()
end

-- 보조: 현재 포커스된 앱의 이름과 Bundle ID 확인
local function inspectFocusedApp()
  local app = hs.application.frontmostApplication()
  if not app then return end
  local name = app:name() or "(unknown)"
  local bid  = app:bundleID() or "(nil)"
  local msg  = string.format("App: %s\nBundle ID: %s", name, bid)
  hs.printf("[SlotWM] %s", msg)
  hs.pasteboard.setContents(bid)
  hs.alert.show(msg .. "\n(Bundle ID 복사됨)", 2.5)
end

-- ----------------------------------------------------------------------------
-- 애플 기본 PiP (PIPAgent) 위치 이동 및 가장자리 숨기기 토글
-- ----------------------------------------------------------------------------

local function getPipWindow()
  local apps = hs.application.applicationsForBundleID("com.apple.PIPAgent")
  local app = (apps and apps[1]) or hs.application.find("PIPAgent")
  if not app or not app:isRunning() then return nil, nil end

  local axWin = nil
  if hs.axuielement and hs.axuielement.applicationElement then
    local ok, axApp = pcall(hs.axuielement.applicationElement, app)
    if ok and axApp then
      local okW, wins = pcall(function() return axApp.AXWindows end)
      if okW and wins and #wins > 0 then
        axWin = wins[1]
      end
    end
  end

  local hsWin = app:mainWindow() or (app:allWindows() and app:allWindows()[1]) or nil
  if not axWin and not hsWin then return nil, nil end
  return axWin, hsWin
end

local function getPipFrame(axWin, hsWin)
  if axWin then
    local okP, pos = pcall(function() return axWin.AXPosition end)
    local okS, size = pcall(function() return axWin.AXSize end)
    if okP and pos and okS and size then
      return { x = pos.x, y = pos.y, w = size.w, h = size.h }
    end
  end
  if hsWin then
    local ok, f = pcall(function() return hsWin:frame() end)
    if ok and f then return f end
  end
  return nil
end

local function setPipPosition(axWin, hsWin, x, y)
  if axWin then
    local ok = pcall(function() axWin.AXPosition = { x = x, y = y } end)
    if ok then return true end
  end
  if hsWin then
    local ok = pcall(function() hsWin:setTopLeft({ x = x, y = y }) end)
    if ok then return true end
  end
  return false
end

local function getScreenForRect(rect)
  local cx = rect.x + rect.w / 2
  local cy = rect.y + rect.h / 2
  for _, scr in ipairs(hs.screen.allScreens()) do
    local f = scr:fullFrame()
    if cx >= f.x and cx <= (f.x + f.w) and cy >= f.y and cy <= (f.y + f.h) then
      return scr
    end
  end
  return hs.screen.mainScreen()
end

local function isPipStashed(rect, screenFrame)
  local hiddenLeft  = rect.x < (screenFrame.x - rect.w * 0.35)
  local hiddenRight = (rect.x + rect.w) > (screenFrame.x + screenFrame.w + rect.w * 0.35)
  return hiddenLeft or hiddenRight
end

local function stopPipAnimation()
  if WM.pip.animTimer then
    WM.pip.animTimer:stop()
    WM.pip.animTimer = nil
  end
end

local function animatePipTo(axWin, hsWin, fromX, fromY, toX, toY, onComplete)
  stopPipAnimation()
  local duration = config.pipAnimationDuration
  if duration == nil then duration = 0.22 end

  if duration <= 0 then
    setPipPosition(axWin, hsWin, toX, toY)
    if onComplete then onComplete() end
    return
  end

  local startTime = hs.timer.secondsSinceEpoch()
  WM.pip.animTimer = hs.timer.doEvery(1 / 60, function()
    local elapsed = hs.timer.secondsSinceEpoch() - startTime
    local t = clamp(elapsed / duration, 0, 1)
    local ease = 1 - ((1 - t) ^ 3) -- easeOutCubic

    local curX = fromX + (toX - fromX) * ease
    local curY = fromY + (toY - fromY) * ease
    setPipPosition(axWin, hsWin, curX, curY)

    if t >= 1 then
      stopPipAnimation()
      setPipPosition(axWin, hsWin, toX, toY)
      if onComplete then onComplete() end
    end
  end)
end

local function hasAdjacentScreen(scr, side)
  local sf = scr:fullFrame()
  for _, other in ipairs(hs.screen.allScreens()) do
    if other:id() ~= scr:id() then
      local of = other:fullFrame()
      if side == "left" and math.abs((of.x + of.w) - sf.x) < 20 then
        return true
      elseif side == "right" and math.abs(of.x - (sf.x + sf.w)) < 20 then
        return true
      end
    end
  end
  return false
end

local function unhidePip(axWin, hsWin, rect, sf)
  local pad = 20
  local target = WM.pip.lastPos or {
    x = sf.x + sf.w - rect.w - pad,
    y = sf.y + sf.h - rect.h - pad,
  }
  WM.pip.stashed = false
  setPipPosition(axWin, hsWin, target.x, target.y)
  notify("PiP 표시")
end

-- PiP 4모서리 시계 방향 순환 이동 (숨김 상태라면 먼저 숨기기 해제만 수행)
local function pipMoveCorner()
  stopPipAnimation()
  local axWin, hsWin = getPipWindow()
  local rect = getPipFrame(axWin, hsWin)
  if not rect then
    notify("실행 중인 PiP 창이 없습니다")
    return
  end

  local scr = getScreenForRect(rect)
  local sf  = scr:frame()

  -- 숨김 상태에서는 모서리를 건너뛰지 않고 숨기기 해제만 수행
  if isPipStashed(rect, sf) or WM.pip.stashed then
    unhidePip(axWin, hsWin, rect, sf)
    return
  end

  local pad = 20
  local corners = {
    { name = "우상단", x = sf.x + sf.w - rect.w - pad, y = sf.y + pad },
    { name = "우하단", x = sf.x + sf.w - rect.w - pad, y = sf.y + sf.h - rect.h - pad },
    { name = "좌하단", x = sf.x + pad,                 y = sf.y + sf.h - rect.h - pad },
    { name = "좌상단", x = sf.x + pad,                 y = sf.y + pad },
  }

  local nearestIdx = 1
  local bestDist = math.huge
  for i, c in ipairs(corners) do
    local dx = rect.x - c.x
    local dy = rect.y - c.y
    local d = dx * dx + dy * dy
    if d < bestDist then
      bestDist = d
      nearestIdx = i
    end
  end

  local nextIdx = (nearestIdx % #corners) + 1
  local target  = corners[nextIdx]

  WM.pip.stashed = false
  WM.pip.lastPos = { x = target.x, y = target.y }
  animatePipTo(axWin, hsWin, rect.x, rect.y, target.x, target.y)
  notify("PiP 이동: " .. target.name)
end

-- PiP 즉시 화면 바깥으로 완전히 숨기기 / 원래 위치로 복원 토글 (블러 방지, 애니메이션/드래그 없음)
local function pipToggleHide()
  stopPipAnimation()
  local axWin, hsWin = getPipWindow()
  local rect = getPipFrame(axWin, hsWin)
  if not rect then
    notify("실행 중인 PiP 창이 없습니다")
    return
  end

  local scr = getScreenForRect(rect)
  local sf  = scr:frame()

  if isPipStashed(rect, sf) or WM.pip.stashed then
    unhidePip(axWin, hsWin, rect, sf)
    return
  end

  -- 보이는 상태 → 가장 가까운 외곽 바깥으로 즉시 이동해 깔끔하게 숨김
  WM.pip.lastPos = { x = rect.x, y = rect.y }
  local centerX   = rect.x + rect.w / 2
  local distLeft  = centerX - sf.x
  local distRight = (sf.x + sf.w) - centerX
  local goLeft    = distLeft < distRight

  if goLeft and hasAdjacentScreen(scr, "left") and not hasAdjacentScreen(scr, "right") then
    goLeft = false
  elseif (not goLeft) and hasAdjacentScreen(scr, "right") and not hasAdjacentScreen(scr, "left") then
    goLeft = true
  end

  WM.pip.stashSide = goLeft and "left" or "right"
  WM.pip.stashed   = true

  local tabPeek = 20
  local targetX = goLeft and (sf.x - rect.w + tabPeek) or (sf.x + sf.w - tabPeek)
  setPipPosition(axWin, hsWin, targetX, rect.y)
  notify("PiP 숨김")
end

-- ----------------------------------------------------------------------------
-- 단축키 바인딩 및 워처 시작
-- ----------------------------------------------------------------------------

local function bindKey(spec, fn)
  if not spec or not spec[1] or not spec[2] then return end
  table.insert(WM.hotkeys, hs.hotkey.bind(spec[1], spec[2], fn))
end

local hk = config.hotkeys or {}
local step = config.resizeStep or 0.05

bindKey(hk.focusLeft,        function() focusDirection("left")  end)
bindKey(hk.focusDown,        function() focusDirection("down")  end)
bindKey(hk.focusUp,          function() focusDirection("up")    end)
bindKey(hk.focusRight,       function() focusDirection("right") end)

bindKey(hk.swapLeft,         swapHorizontal)
bindKey(hk.swapRight,        swapHorizontal)
bindKey(hk.swapUp,           swapVertical)
bindKey(hk.swapDown,         swapVertical)

bindKey(hk.promoteToLeft,    promoteToLeft)

bindKey(hk.resizeLeftShrink, function() resizeHorizontal(-step) end)
bindKey(hk.resizeLeftGrow,   function() resizeHorizontal(step)  end)
bindKey(hk.resizeTopShrink,  function() resizeVertical(-step)   end)
bindKey(hk.resizeTopGrow,    function() resizeVertical(step)    end)

bindKey(hk.toggleFullscreen, toggleFullscreen)
bindKey(hk.resetRatios,      resetRatios)
bindKey(hk.reloadConfig,     reloadConfig)
bindKey(hk.inspectApp,       inspectFocusedApp)
bindKey(hk.pipMoveCorner,    pipMoveCorner)
bindKey(hk.pipToggleHide,    pipToggleHide)

local function isAppInActiveSlots(app)
  if not app then return false end
  local okPid, pid = pcall(function() return app:pid() end)
  if not okPid or not pid then return false end
  for _, slot in ipairs(ALL_SLOTS) do
    local w = WM.slots[slot]
    if w then
      local okW, wApp = pcall(function() return w:application() end)
      if okW and wApp and wApp:pid() == pid then
        return true
      end
    end
  end
  return false
end

-- 앱 활성화/종료 워처
WM.watchers.app = hs.application.watcher.new(function(_, eventType, app)
  if eventType == hs.application.watcher.activated then
    handleAppActivated(app)
  elseif eventType == hs.application.watcher.terminated then
    -- 현재 슬롯에 배치돼 있던 앱이 종료된 경우에만 레이아웃 재정렬 (백그라운드/PiP 헬퍼 종료 무시)
    if isAppInActiveSlots(app) then
      hs.timer.doAfter(0.15, function()
        if not isSuppressed() then
          applyLayout()
        end
      end)
    end
  end
end)
WM.watchers.app:start()

-- 모니터 연결/해상도 변경 시 현재 슬롯 레이아웃 자동 재적용
WM.watchers.screen = hs.screen.watcher.new(function()
  hs.timer.doAfter(0.3, function()
    applyLayout()
  end)
end)
WM.watchers.screen:start()

notify("Hammerspoon 슬롯 창 관리 로드 완료")
