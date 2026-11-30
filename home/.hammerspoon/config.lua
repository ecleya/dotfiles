-- ============================================================================
-- Hammerspoon 슬롯 기반 창 관리 설정 (config.lua)
-- ============================================================================
-- 비율, 앱 정의, 그룹, 예외 목록, 단축키를 이 파일에서 한눈에 수정할 수 있습니다.
-- 수정 후 단축키(Ctrl + Option + R) 또는 메뉴바 Reload Config로 즉시 반영됩니다.

local config = {}

-- ----------------------------------------------------------------------------
-- 1. 기본 비율 및 레이아웃 설정
-- ----------------------------------------------------------------------------
config.defaultLeftRatio     = 0.60 -- 왼쪽 메인 비율 (예: 0.60 = 60%, 0.65 = 65%)
config.defaultRightTopRatio = 0.50 -- 오른쪽 상/하 분할 시 상단 비율 (3~4분할용)
config.defaultLeftTopRatio  = 0.50 -- 왼쪽 상/하 분할 시 상단 비율 (4분할용)

config.resizeStep = 0.05           -- 경계선 크기 조절 단위 (5%)
config.minRatio   = 0.20           -- 최소 슬롯 비율 (20%)
config.maxRatio   = 0.80           -- 최대 슬롯 비율 (80%)
config.gap        = 0              -- 창 사이 여백(px). 0이면 빈틈/겹침 없이 밀착

config.showAlerts = true           -- 단축키 실행/리로드 시 화면 알림 표시 여부
config.alertDuration = 0.8         -- 알림 표시 시간(초)
config.pipAnimationDuration = 0.22 -- PiP 이동/숨김 애니메이션 시간(초). 0이면 즉시 이동

-- ----------------------------------------------------------------------------
-- 2. 앱 정의 (Bundle ID 우선 매칭 → 없으면 정확한 앱 이름으로 매칭)
-- ----------------------------------------------------------------------------
-- Threadmux / Threadmux dev는 ~/Applications의 Safari WebApp Bundle ID로 정확히 구분됩니다.
-- Loggie / Obsidian의 실제 Bundle ID는 포커스 상태에서 Ctrl + Option + I 로 확인해 보강할 수 있습니다.
config.apps = {
  threadmux = {
    name     = "Threadmux",
    bundleID = "com.apple.Safari.WebApp.7E33FB82-1619-416A-A75D-C3B2000E4002",
  },
  threadmux_dev = {
    name     = "Threadmux dev",
    bundleID = "com.apple.Safari.WebApp.53E1ABA5-4440-4EA2-B23D-B87CA5D938C3",
  },
  obsidian = {
    name     = "Obsidian",
    bundleID = "md.obsidian",
  },
  loggie = {
    name     = "Loggie",
    -- bundleID = "여기에_BundleID_입력", -- 필요 시 Ctrl+Option+I로 확인 후 추가
  },
}

-- ----------------------------------------------------------------------------
-- 3. 그룹 정의 (최대 4분할 슬롯 확장 지원)
-- ----------------------------------------------------------------------------
-- 사용 가능한 슬롯 이름:
--   2분할: left, right
--   3분할: left, right_top, right_bottom  (또는 left_top, left_bottom, right)
--   4분할: left_top, left_bottom, right_top, right_bottom
--
-- [동작 규칙]
-- - trigger 앱이 활성화되면 해당 그룹이 활성화되고 이전 왼쪽 메인 앱은 숨겨집니다.
-- - 같은 그룹의 짝 앱은 "이미 실행 중이고 창이 있을 때만" 오른쪽 슬롯으로 불러옵니다.
-- - 짝 앱이 꺼져 있거나 창이 없으면 왼쪽 메인 앱이 화면 전체(100%)를 채웁니다.
config.groups = {
  {
    id      = "dev1",
    name    = "개발1",
    trigger = "threadmux",
    slots   = {
      left  = "threadmux",
      right = "loggie",
      -- 3분할 확장 예시:
      -- right_top    = "loggie",
      -- right_bottom = "ghostty",
    },
  },
  {
    id      = "dev2",
    name    = "개발2",
    trigger = "threadmux_dev",
    slots   = {
      left  = "threadmux_dev",
      right = "loggie",
    },
  },
  {
    id      = "review",
    name    = "리뷰",
    trigger = "obsidian",
    slots   = {
      left  = "obsidian",
      right = "loggie",
    },
  },
}

-- ----------------------------------------------------------------------------
-- 4. 공유 앱 (트리거 제외 목록)
-- ----------------------------------------------------------------------------
-- 여러 그룹에 공통으로 들어가는 앱입니다. 포커스해도 현재 왼쪽 메인 그룹을 바꾸지 않습니다.
config.sharedApps = {
  "loggie",
}

-- ----------------------------------------------------------------------------
-- 5. 예외 앱 및 창 필터 (레이아웃 제어 제외)
-- ----------------------------------------------------------------------------
-- Spotlight, Raycast, 시스템 팝업/설정, 미니 유틸리티, 기존 플로팅 앱 등을 제외합니다.
-- 문자열로 Bundle ID 또는 정확한 앱 이름을 넣으면 됩니다.
config.excludedApps = {
  -- 런처 / 시스템 유틸리티
  "com.apple.Spotlight",
  "com.raycast.macos",
  "com.runningwithcrayons.Alfred",
  "org.hammerspoon.Hammerspoon",
  "com.apple.systempreferences",
  "com.apple.SystemPreferences",
  "com.apple.ActivityMonitor",
  "com.apple.notificationcenterui",
  "com.apple.controlcenter",
  "com.apple.ScreenSharing",
  "com.apple.Passwords",
  "com.apple.SecurityAgent",
  "com.apple.UserNotificationCenter",
  "com.apple.loginwindow",
  "com.apple.finder.QuickLookUIService",
  "com.apple.PIPAgent",
  "PIPAgent",
  "Spotlight",
  "Raycast",
  "Hammerspoon",

  -- 플로팅 예외 앱 (원치 않으면 주석 처리하세요)
  "com.colliderli.iina",
  "org.videolan.vlc",
  "ru.keepcoder.Telegram",
  "jp.naver.line.mac",
  "com.yapp.filemanager",
  "tv.plex.plexamp",
}

-- 창 제목에 아래 패턴(Lua 패턴)이 포함된 창은 레이아웃 제어에서 제외합니다.
config.excludedWindowTitlePatterns = {
  "^Quick Look",
  "Quick Look —",
  "Yazi",
}

-- ----------------------------------------------------------------------------
-- 6. 항상 전체화면(100%)으로 열릴 예외 앱 목록
-- ----------------------------------------------------------------------------
-- 나중에 전체화면으로 열고 싶은 앱의 Bundle ID 또는 앱 이름을 추가하세요.
-- 예시:
-- config.fullscreenApps = {
--   "com.apple.FinalCut",
--   "Figma",
-- }
config.fullscreenApps = {}

-- ----------------------------------------------------------------------------
-- 7. 키보드 단축키 설정 (Lily58 WM 레이어 Option 기반 키맵 계승)
-- ----------------------------------------------------------------------------
-- Lily58 WM 레이어의 Option 기반 키맵(h/j/k/l, f, b 등)에 맞춰 구성했습니다.
config.hotkeys = {
  -- 방향 포커스 이동 (Lily58: WM + A/S/D/F → Option + h/j/k/l)
  focusLeft  = { { "alt" }, "h" },
  focusDown  = { { "alt" }, "j" },
  focusUp    = { { "alt" }, "k" },
  focusRight = { { "alt" }, "l" },

  -- 좌·우(및 상·하) 자리 맞바꾸기 (Lily58: WM + Z/X/C/V → Option + Shift + h/j/k/l)
  swapLeft   = { { "alt", "shift" }, "h" },
  swapDown   = { { "alt", "shift" }, "j" },
  swapUp     = { { "alt", "shift" }, "k" },
  swapRight  = { { "alt", "shift" }, "l" },

  -- 오른쪽 도킹 앱을 왼쪽 메인(60%)으로 승격 (Option+Return 멀티라인 충돌 방지)
  promoteToLeft = { { "ctrl", "alt" }, "return" },

  -- 경계선 연동 크기 조절 (±5%, Ctrl + Option + h/j/k/l)
  resizeLeftShrink  = { { "ctrl", "alt" }, "h" }, -- 좌/우 경계 왼쪽으로 5% 이동
  resizeLeftGrow    = { { "ctrl", "alt" }, "l" }, -- 좌/우 경계 오른쪽으로 5% 이동
  resizeTopShrink   = { { "ctrl", "alt" }, "k" }, -- 상/하 경계 위로 5% 이동 (3~4분할)
  resizeTopGrow     = { { "ctrl", "alt" }, "j" }, -- 상/하 경계 아래로 5% 이동 (3~4분할)

  -- 임시 전체화면 토글 — 스페이스 전환 없음 (Lily58: WM + G → Option + f)
  toggleFullscreen = { { "alt" }, "f" },

  -- 기본 비율(60:40) 리셋 (Option + b)
  resetRatios = { { "alt" }, "b" },

  -- 설정 리로드 + 알림 표시
  reloadConfig = { { "ctrl", "alt" }, "r" },

  -- 현재 포커스된 앱의 이름 및 Bundle ID 확인 (디버깅/그룹 추가용)
  inspectApp = { { "ctrl", "alt" }, "i" },

  -- 애플 기본 PiP (PIPAgent) 제어
  pipMoveCorner = { { "alt" }, "p" },          -- PiP 4모서리 시계 방향 순환 이동
  pipToggleHide = { { "alt", "shift" }, "p" }, -- PiP 가장 가까운 좌/우 바깥으로 숨기기/꺼내기 토글
}

return config
