"""AI 컴패니언 창 - Ctrl+Space로 ChatGPT / Claude / Gemini 작은 창을 띄우고 숨긴다.

동작
- Ctrl+Space : 현재 서비스 창 보이기 / 숨기기 (다른 창 뒤에 있으면 앞으로)
- 컴패니언 창이 앞에 있을 때만
    Alt+1 / Alt+2 / Alt+3 : ChatGPT / Claude / Gemini 전환 (같은 자리에 뜸)
    Esc                   : 숨기기 (ESC_HIDES = False로 끌 수 있음)
- 트레이 아이콘 : 서비스 열기, 종료(컴패니언 창도 같이 닫음)

페이지 캐시는 CACHE_MB로 상한을 둔다. 이 설정은 전용 프로필의 Chrome이 새로 시작될 때 적용된다.

창은 Chrome(없으면 Edge)의 --app 창이다. 전용 프로필
(%LOCALAPPDATA%\\AICompanion\\profile)을 쓰므로 처음 한 번만 각 서비스에 로그인하면 유지된다.
"""

import ctypes
import ctypes.wintypes as wt
import json
import os
import subprocess
import sys
import threading
import time
from pathlib import Path
from urllib.parse import quote, urlsplit, urlunsplit

import psutil
import pystray
from PIL import Image, ImageDraw

# ── 설정 ─────────────────────────────────────────────
SERVICES = [
    # (키, 표시 이름, 주소, 창 제목에 들어가는 글자)
    ("gpt", "ChatGPT", "https://chatgpt.com/", "ChatGPT"),
    ("claude", "Claude", "https://claude.ai/new", "Claude"),
    ("gemini", "Gemini", "https://gemini.google.com/app", "Gemini"),
]
WIN_W, WIN_H = 460, 760  # 기본 창 크기(96dpi 기준, 화면 배율에 맞춰 키움)
MARGIN = 16
ESC_HIDES = True
CACHE_MB = 100  # 페이지 캐시 상한(MB). Code Cache 등 다른 저장소는 따로 쌓인다.

# 계정 추가·전환은 서비스가 새 창으로 연다. --app 창 밖의 일반 창으로 열려
# 컴패니언 창(항상 위) 뒤에 가려지고, 로그인이 끝나도 본창에 반영되지 않는다.
# 그래서 새 창의 주소를 읽어 로그인 흐름이면 컴패니언 자리로 올리고,
# 서비스 주소에 도착하면 그 주소로 본창을 다시 연다.
SERVICE_HOSTS = {
    "gpt": ("chatgpt.com",),
    "claude": ("claude.ai",),
    "gemini": ("gemini.google.com",),
}
LOGIN_HOSTS = (  # 정확히 이 호스트일 때만 로그인 흐름으로 본다
    "accounts.google.com", "accounts.google.co.kr", "accounts.youtube.com",
    "auth.openai.com", "auth0.openai.com", "appleid.apple.com",
    "login.microsoftonline.com", "login.live.com",
)
WATCH_MS = 700  # 새 창 확인 간격

APP_DIR = Path(os.environ["LOCALAPPDATA"]) / "AICompanion"
PROFILE_DIR = APP_DIR / "profile"
STATE_FILE = APP_DIR / "state.json"
LOG_FILE = APP_DIR / "log.txt"

BROWSERS = [
    r"C:\Program Files\Google\Chrome\Application\chrome.exe",
    r"C:\Program Files (x86)\Google\Chrome\Application\chrome.exe",
    os.path.expandvars(r"%LOCALAPPDATA%\Google\Chrome\Application\chrome.exe"),
    r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
    r"C:\Program Files\Microsoft\Edge\Application\msedge.exe",
]

# ── Win32 ────────────────────────────────────────────
user32 = ctypes.WinDLL("user32", use_last_error=True)
kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)

try:  # 화면 배율과 상관없이 실제 픽셀 좌표를 쓰기 위해
    user32.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4))
except Exception:
    pass

MOD_ALT, MOD_CONTROL, MOD_NOREPEAT = 0x1, 0x2, 0x4000
VK_SPACE, VK_ESCAPE = 0x20, 0x1B
WM_HOTKEY, WM_CLOSE, WM_QUIT, WM_TIMER, WM_APP = 0x0312, 0x0010, 0x0012, 0x0113, 0x8000
SW_HIDE, SW_SHOW, SW_RESTORE = 0, 5, 9
HWND_TOPMOST = wt.HWND(-1)
SWP_NOSIZE, SWP_NOMOVE, SWP_SHOWWINDOW = 0x1, 0x2, 0x40
EVENT_SYSTEM_FOREGROUND = 0x0003
WINEVENT_OUTOFCONTEXT = 0x0000
GA_ROOT = 2

HK_TOGGLE, HK_ESC, HK_SVC = 1, 2, 10  # HK_SVC + 0..2

WNDENUMPROC = ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)
WINEVENTPROC = ctypes.WINFUNCTYPE(
    None, wt.HANDLE, wt.DWORD, wt.HWND, wt.LONG, wt.LONG, wt.DWORD, wt.DWORD
)


class MONITORINFO(ctypes.Structure):
    _fields_ = [("cbSize", wt.DWORD), ("rcMonitor", wt.RECT),
                ("rcWork", wt.RECT), ("dwFlags", wt.DWORD)]


user32.EnumWindows.argtypes = [WNDENUMPROC, wt.LPARAM]
user32.GetClassNameW.argtypes = [wt.HWND, wt.LPWSTR, ctypes.c_int]
user32.GetWindowTextW.argtypes = [wt.HWND, wt.LPWSTR, ctypes.c_int]
user32.GetWindowThreadProcessId.argtypes = [wt.HWND, ctypes.POINTER(wt.DWORD)]
user32.GetWindowThreadProcessId.restype = wt.DWORD
for name in ("IsWindow", "IsWindowVisible", "IsIconic", "SetForegroundWindow", "BringWindowToTop"):
    getattr(user32, name).argtypes = [wt.HWND]
user32.ShowWindow.argtypes = [wt.HWND, ctypes.c_int]
user32.SetWindowPos.argtypes = [wt.HWND, wt.HWND, ctypes.c_int, ctypes.c_int,
                                ctypes.c_int, ctypes.c_int, ctypes.c_uint]
user32.GetForegroundWindow.restype = wt.HWND
user32.GetAncestor.argtypes = [wt.HWND, ctypes.c_uint]
user32.GetAncestor.restype = wt.HWND
user32.GetWindowRect.argtypes = [wt.HWND, ctypes.POINTER(wt.RECT)]
user32.RegisterHotKey.argtypes = [wt.HWND, ctypes.c_int, ctypes.c_uint, ctypes.c_uint]
user32.UnregisterHotKey.argtypes = [wt.HWND, ctypes.c_int]
user32.SetTimer.argtypes = [wt.HWND, ctypes.c_size_t, wt.UINT, ctypes.c_void_p]
user32.SetTimer.restype = ctypes.c_size_t
user32.KillTimer.argtypes = [wt.HWND, ctypes.c_size_t]
user32.PostMessageW.argtypes = [wt.HWND, ctypes.c_uint, wt.WPARAM, wt.LPARAM]
user32.PostThreadMessageW.argtypes = [wt.DWORD, ctypes.c_uint, wt.WPARAM, wt.LPARAM]
user32.MonitorFromPoint.argtypes = [wt.POINT, wt.DWORD]
user32.MonitorFromPoint.restype = wt.HMONITOR
user32.GetMonitorInfoW.argtypes = [wt.HMONITOR, ctypes.POINTER(MONITORINFO)]
user32.AttachThreadInput.argtypes = [wt.DWORD, wt.DWORD, wt.BOOL]
user32.SetWinEventHook.argtypes = [wt.DWORD, wt.DWORD, wt.HMODULE, WINEVENTPROC,
                                   wt.DWORD, wt.DWORD, wt.DWORD]
user32.SetWinEventHook.restype = wt.HANDLE


def log(msg):
    try:
        APP_DIR.mkdir(parents=True, exist_ok=True)
        with open(LOG_FILE, "a", encoding="utf-8") as f:
            f.write(time.strftime("%Y-%m-%d %H:%M:%S ") + msg + "\n")
    except Exception:
        pass


def find_browser():
    for p in BROWSERS:
        if os.path.exists(p):
            return p
    return None


_pid_cache = {}


def is_our_pid(pid):
    """창 주인 프로세스가 전용 프로필로 띄운 브라우저인지 확인."""
    if pid in _pid_cache:
        return _pid_cache[pid]
    ok = False
    try:
        cmd = " ".join(psutil.Process(pid).cmdline()).lower()
        ok = str(PROFILE_DIR).lower() in cmd
    except Exception:
        pass
    _pid_cache[pid] = ok
    return ok


def window_pid(hwnd):
    pid = wt.DWORD()
    user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
    return pid.value


def window_title(hwnd):
    buf = ctypes.create_unicode_buffer(512)
    user32.GetWindowTextW(hwnd, buf, 512)
    return buf.value


def our_windows():
    """전용 프로필 브라우저의 최상위 창 목록(숨긴 창 포함)."""
    found = []

    def cb(hwnd, _):
        cls = ctypes.create_unicode_buffer(64)
        user32.GetClassNameW(hwnd, cls, 64)
        if cls.value == "Chrome_WidgetWin_1" and window_title(hwnd) and is_our_pid(window_pid(hwnd)):
            found.append(hwnd)
        return True

    user32.EnumWindows(WNDENUMPROC(cb), 0)
    return found


_uia_desktop = None


def window_url(hwnd):
    """Chrome 창 주소창의 주소를 UI 자동화로 읽는다. 못 읽으면 빈 문자열."""
    global _uia_desktop
    try:
        if _uia_desktop is None:
            import warnings
            warnings.filterwarnings("ignore")
            from pywinauto import Desktop
            _uia_desktop = Desktop(backend="uia")
        win = _uia_desktop.window(handle=hwnd)
        # 페이지 안 입력칸이 아니라 브라우저 자체 주소창(OmniboxViewViews)만 읽는다
        for edit in win.descendants(control_type="Edit", class_name="OmniboxViewViews"):
            try:
                value = (edit.iface_value.CurrentValue or "").strip()
            except Exception:
                continue
            if value:
                return value if "://" in value else "https://" + value
    except Exception as e:
        log(f"주소 읽기 실패: {type(e).__name__}")
    return ""


def parse_url(url):
    """브라우저처럼 해석한 (호스트, 경로). 믿을 수 없는 주소면 None."""
    if not url or "\\" in url or any(ord(c) < 0x21 for c in url):
        return None
    try:
        parts = urlsplit(url)
        host = parts.hostname
    except ValueError:
        return None
    if parts.scheme not in ("http", "https") or not host:
        return None
    if parts.username is not None or parts.password is not None or parts.port is not None:
        return None
    return host.lower().rstrip("."), parts.path or "/"


def url_host(url):
    parsed = parse_url(url)
    return parsed[0] if parsed else ""


def service_for_url(url):
    host = url_host(url)
    for key, hosts in SERVICE_HOSTS.items():
        if host in hosts:  # 정확히 같은 호스트만
            return key
    return None


def service_url(url):
    """검증한 호스트와 경로만으로 https 주소를 다시 만든다(질의·조각은 버림)."""
    parsed = parse_url(url)
    if not parsed or not service_for_url(url):
        return None
    host, path = parsed
    return urlunsplit(("https", host, quote(path, safe="/-._~%"), "", ""))


def is_login_url(url):
    return url_host(url) in LOGIN_HOSTS


def ensure_gray_theme():
    """창 위쪽 제목줄을 연한 회색으로 맞춘다(기본 연파랑 대신).
    전용 Chrome이 꺼져 있을 때만 호출한다. 켜져 있으면 Chrome이 설정 파일을 덮어쓴다."""
    pp = PROFILE_DIR / "Default" / "Preferences"
    try:
        d = json.loads(pp.read_text(encoding="utf-8"))
    except Exception:
        return  # 첫 실행이라 아직 설정 파일이 없음. 다음 실행부터 적용된다.
    th = d.setdefault("browser", {}).setdefault("theme", {})
    if th.get("is_grayscale") and th.get("is_grayscale2"):
        return
    th.clear()
    th.update({"is_grayscale": True, "is_grayscale2": True})
    try:
        pp.write_text(json.dumps(d), encoding="utf-8")
        log("제목줄 회색 테마 적용")
    except Exception as e:
        log(f"테마 적용 실패: {e!r}")


def cursor_work_area():
    pt = wt.POINT()
    user32.GetCursorPos(ctypes.byref(pt))
    hmon = user32.MonitorFromPoint(pt, 2)
    mi = MONITORINFO()
    mi.cbSize = ctypes.sizeof(MONITORINFO)
    user32.GetMonitorInfoW(hmon, ctypes.byref(mi))
    dpi = 96
    try:
        dx, dy = ctypes.c_uint(), ctypes.c_uint()
        ctypes.windll.shcore.GetDpiForMonitor(hmon, 0, ctypes.byref(dx), ctypes.byref(dy))
        dpi = dx.value or 96
    except Exception:
        pass
    return mi.rcWork, dpi / 96


class Companion:
    def __init__(self):
        self.browser = find_browser()
        self.hwnds = {}  # 서비스 키 -> 창 핸들
        self.current = SERVICES[0][0]
        self.fg_keys = False
        self.thread_id = None
        self.tray = None
        self.extra = {}  # 서비스가 따로 연 창 -> 연 당시 서비스 키 (None이면 관여하지 않는 창)
        self._load_state()
        # 시작할 때 이미 떠 있던 기타 창은 건드리지 않는다
        for hwnd in our_windows():
            if hwnd not in self.hwnds.values():
                self.extra[hwnd] = None

    # ── 상태 저장 ──
    def _load_state(self):
        try:
            data = json.loads(STATE_FILE.read_text(encoding="utf-8"))
            self.current = data.get("current", self.current)
            for key, h in data.get("hwnds", {}).items():
                if user32.IsWindow(h) and is_our_pid(window_pid(h)):
                    self.hwnds[key] = h
        except Exception:
            pass
        # 이전 실행에서 남은 창을 제목으로 다시 연결
        for hwnd in our_windows():
            if hwnd in self.hwnds.values():
                continue
            title = window_title(hwnd)
            for key, _, _, word in SERVICES:
                if key not in self.hwnds and word.lower() in title.lower():
                    self.hwnds[key] = hwnd
                    break

    def _save_state(self):
        try:
            APP_DIR.mkdir(parents=True, exist_ok=True)
            STATE_FILE.write_text(json.dumps(
                {"current": self.current, "hwnds": {k: int(v) for k, v in self.hwnds.items()}}),
                encoding="utf-8")
        except Exception:
            pass

    # ── 창 다루기 ──
    def valid(self, key):
        h = self.hwnds.get(key)
        return bool(h) and user32.IsWindow(h)

    def default_rect(self):
        work, scale = cursor_work_area()
        w = int(WIN_W * scale)
        h = min(int(WIN_H * scale), work.bottom - work.top - 2 * MARGIN)
        x = work.right - w - int(MARGIN * scale)
        y = work.bottom - h - int(MARGIN * scale)
        return x, y, w, h

    def launch(self, key, url=None):
        if not self.browser:
            self.notify("Chrome이나 Edge를 찾지 못했어.")
            return None
        url = url or next(s[2] for s in SERVICES if s[0] == key)
        before = set(our_windows())
        if not before:
            ensure_gray_theme()
        subprocess.Popen([
            self.browser, f"--user-data-dir={PROFILE_DIR}", f"--app={url}",
            f"--disk-cache-size={CACHE_MB * 1024 * 1024}",
            "--no-first-run", "--no-default-browser-check",
        ])
        deadline = time.time() + 15
        while time.time() < deadline:
            time.sleep(0.2)
            _pid_cache.clear()
            new = [h for h in our_windows() if h not in before and user32.IsWindowVisible(h)]
            if new:
                hwnd = new[0]
                self.hwnds[key] = hwnd
                x, y, w, h = self.default_rect()
                user32.SetWindowPos(hwnd, HWND_TOPMOST, x, y, w, h, SWP_SHOWWINDOW)
                # 새 창은 뜨는 도중에 포커스를 놓칠 때가 있어 몇 번 다시 잡는다
                for _ in range(5):
                    self.focus(hwnd)
                    time.sleep(0.3)
                    if user32.GetAncestor(user32.GetForegroundWindow(), GA_ROOT) == hwnd:
                        break
                log(f"창 열림: {key} {hwnd}")
                return hwnd
        log(f"창을 찾지 못함: {key}")
        self.notify("창이 뜨지 않았어. 다시 Ctrl+Space를 눌러줘.")
        return None

    def focus(self, hwnd):
        if user32.IsIconic(hwnd):
            user32.ShowWindow(hwnd, SW_RESTORE)
        user32.ShowWindow(hwnd, SW_SHOW)
        user32.SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW)
        if not user32.SetForegroundWindow(hwnd):
            fg = user32.GetForegroundWindow()
            a = user32.GetWindowThreadProcessId(fg, None)
            b = kernel32.GetCurrentThreadId()
            user32.AttachThreadInput(b, a, True)
            user32.BringWindowToTop(hwnd)
            user32.SetForegroundWindow(hwnd)
            user32.AttachThreadInput(b, a, False)
    def is_ours_foreground(self):
        fg = user32.GetAncestor(user32.GetForegroundWindow(), GA_ROOT)
        return fg and fg in self.hwnds.values()

    def show(self, key, rect=None):
        self.current = key
        if not self.valid(key):
            self.hwnds.pop(key, None)
            self.launch(key)
        else:
            hwnd = self.hwnds[key]
            if rect:
                x, y, w, h = rect
                user32.SetWindowPos(hwnd, HWND_TOPMOST, x, y, w, h, SWP_SHOWWINDOW)
            self.focus(hwnd)
        self._save_state()

    def hide_all(self):
        for key in list(self.hwnds):
            if self.valid(key):
                user32.ShowWindow(self.hwnds[key], SW_HIDE)

    def toggle(self):
        key = self.current
        if self.valid(key) and user32.IsWindowVisible(self.hwnds[key]) and not user32.IsIconic(self.hwnds[key]):
            if self.is_ours_foreground():
                self.hide_all()
            else:
                self.focus(self.hwnds[key])
        else:
            self.show(key)

    def switch(self, key):
        rect = None
        cur = self.hwnds.get(self.current)
        if cur and user32.IsWindow(cur) and user32.IsWindowVisible(cur):
            r = wt.RECT()
            user32.GetWindowRect(cur, ctypes.byref(r))
            rect = (r.left, r.top, r.right - r.left, r.bottom - r.top)
        if key == self.current and self.valid(key):
            self.focus(self.hwnds[key])
            return
        self.hide_all()
        if not self.valid(key) and rect:
            self.show(key)
            if self.valid(key):
                x, y, w, h = rect
                user32.SetWindowPos(self.hwnds[key], HWND_TOPMOST, x, y, w, h, SWP_SHOWWINDOW)
        else:
            self.show(key, rect)

    def close_all(self):
        for hwnd in our_windows():
            user32.PostMessageW(hwnd, WM_CLOSE, 0, 0)

    # ── 서비스가 따로 연 창(계정 추가·전환, 로그인) 처리 ──
    def companion_rect(self, key):
        h = self.hwnds.get(key)
        if h and user32.IsWindow(h):
            r = wt.RECT()
            user32.GetWindowRect(h, ctypes.byref(r))
            if r.right - r.left > 100:
                return r.left, r.top, r.right - r.left, r.bottom - r.top
        return self.default_rect()

    def watch_extra_windows(self):
        for hwnd in list(self.extra):
            if not user32.IsWindow(hwnd):
                self.extra.pop(hwnd, None)
        tracked = set(self.hwnds.values())
        for hwnd in our_windows():
            if hwnd in tracked or not user32.IsWindowVisible(hwnd):
                continue
            if hwnd in self.extra and self.extra[hwnd] is None:
                continue  # 관여하지 않기로 한 창
            url = window_url(hwnd)
            if not url:
                continue
            target = service_for_url(url)
            if hwnd not in self.extra:
                # 새로 뜬 창: 로그인 흐름이나 서비스 주소일 때만 관여한다
                if not (target or is_login_url(url)):
                    self.extra[hwnd] = None
                    continue
                origin = self.current
                self.extra[hwnd] = origin
                x, y, w, h = self.companion_rect(origin)
                user32.SetWindowPos(hwnd, HWND_TOPMOST, x, y, w, h, SWP_SHOWWINDOW)
                self.focus(hwnd)
                log(f"새 창 감지({origin}): {url_host(url)}")
            if target:
                self.adopt(hwnd, target, url)

    def adopt(self, hwnd, key, url):
        """따로 열린 창이 서비스 주소에 도착하면 그 주소로 본창을 다시 연다."""
        safe_url = service_url(url)
        if not safe_url:
            return
        origin = self.extra.pop(hwnd, None) or key
        x, y, w, h = self.companion_rect(origin)
        old = self.hwnds.pop(key, None)
        user32.PostMessageW(hwnd, WM_CLOSE, 0, 0)
        if old and user32.IsWindow(old):
            user32.PostMessageW(old, WM_CLOSE, 0, 0)
        log(f"본창 교체: {key} -> {url_host(safe_url)}")
        self.current = key
        new = self.launch(key, safe_url)
        if new:
            # Chrome이 뜬 직후 자기 기억 위치로 한 번 더 옮기므로 잠시 뒤 다시 맞춘다
            for _ in range(3):
                user32.SetWindowPos(new, HWND_TOPMOST, x, y, w, h, SWP_SHOWWINDOW)
                time.sleep(0.4)
            self.focus(new)
        self._save_state()

    # ── 컴패니언 창이 앞에 있을 때만 쓰는 단축키 ──
    def set_fg_keys(self, on):
        if on == self.fg_keys:
            return
        self.fg_keys = on
        if on:
            for i in range(len(SERVICES)):
                user32.RegisterHotKey(None, HK_SVC + i, MOD_ALT | MOD_NOREPEAT, 0x31 + i)
            if ESC_HIDES:
                user32.RegisterHotKey(None, HK_ESC, MOD_NOREPEAT, VK_ESCAPE)
        else:
            for i in range(len(SERVICES)):
                user32.UnregisterHotKey(None, HK_SVC + i)
            user32.UnregisterHotKey(None, HK_ESC)

    def notify(self, text):
        log(text)
        try:
            if self.tray:
                self.tray.notify(text, "AI 컴패니언")
        except Exception:
            pass

    # ── 메시지 루프(단축키 스레드) ──
    def _register_toggle_hotkey(self):
        """Ctrl+Space 전역 단축키를 등록한다. 성공 시 True 반환."""
        return bool(user32.RegisterHotKey(None, HK_TOGGLE, MOD_CONTROL | MOD_NOREPEAT, VK_SPACE))

    def run_loop(self):
        self.thread_id = kernel32.GetCurrentThreadId()
        # 부팅 직후 다른 앱과 타이밍이 겹쳐 등록 실패(오류 1409)할 수 있으므로,
        # 실패 시 3초 간격 타이머로 성공할 때까지 자동 재시도한다.
        retry_timer_id = 0
        hotkey_registered = self._register_toggle_hotkey()
        if hotkey_registered:
            log("Ctrl+Space 등록 완료")
        else:
            self.notify("Ctrl+Space가 사용 중이라 3초마다 자동 재시도합니다.")
            log(f"Ctrl+Space 등록 실패, 오류 {ctypes.get_last_error()} (자동 재시도 시작)")
            retry_timer_id = user32.SetTimer(None, 0, 3000, None)

        def on_fg(hook, event, hwnd, *rest):
            root = user32.GetAncestor(hwnd, GA_ROOT) if hwnd else None
            self.set_fg_keys(bool(root) and root in self.hwnds.values())

        self._fg_proc = WINEVENTPROC(on_fg)  # 참조 유지
        user32.SetWinEventHook(EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_FOREGROUND, None,
                               self._fg_proc, 0, 0, WINEVENT_OUTOFCONTEXT)

        watch_timer_id = user32.SetTimer(None, 0, WATCH_MS, None)

        msg = wt.MSG()
        while user32.GetMessageW(ctypes.byref(msg), None, 0, 0) > 0:
            try:
                if msg.message == WM_TIMER and msg.wParam == watch_timer_id:
                    self.watch_extra_windows()
                elif msg.message == WM_TIMER and not hotkey_registered:
                    if self._register_toggle_hotkey():
                        hotkey_registered = True
                        if retry_timer_id:
                            user32.KillTimer(None, retry_timer_id)
                            retry_timer_id = 0
                        log("Ctrl+Space 재시도 등록 완료")
                elif msg.message == WM_HOTKEY:
                    hk = msg.wParam
                    if hk == HK_TOGGLE:
                        self.toggle()
                    elif hk == HK_ESC:
                        self.hide_all()
                    elif HK_SVC <= hk < HK_SVC + len(SERVICES):
                        self.switch(SERVICES[hk - HK_SVC][0])
                elif msg.message == WM_APP:
                    cmd = msg.wParam
                    if cmd == 99:
                        self.close_all()
                        break
                    if 0 <= cmd < len(SERVICES):
                        self.switch(SERVICES[cmd][0])
            except Exception as e:
                log(f"오류: {e!r}")
        if retry_timer_id:
            user32.KillTimer(None, retry_timer_id)
        user32.KillTimer(None, watch_timer_id)
        self.set_fg_keys(False)
        user32.UnregisterHotKey(None, HK_TOGGLE)
        self._save_state()

    def post(self, cmd):
        if self.thread_id:
            user32.PostThreadMessageW(self.thread_id, WM_APP, cmd, 0)


def make_icon():
    img = Image.new("RGBA", (64, 64), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle((4, 4, 60, 60), radius=14, fill=(0, 102, 204, 255))
    d.ellipse((22, 22, 42, 42), fill=(255, 255, 255, 255))
    return img


def main():
    mutex = kernel32.CreateMutexW(None, False, "AICompanion_single_instance")
    if ctypes.get_last_error() == 183:  # 이미 실행 중
        return
    comp = Companion()
    t = threading.Thread(target=comp.run_loop, daemon=True)
    t.start()

    def open_svc(i):
        return lambda icon, item: comp.post(i)

    def quit_app(icon, item):
        comp.post(99)
        t.join(timeout=3)
        icon.stop()

    menu = pystray.Menu(
        *[pystray.MenuItem(f"{name} 열기 (Alt+{i + 1})", open_svc(i), default=(i == 0))
          for i, (_, name, _, _) in enumerate(SERVICES)],
        pystray.Menu.SEPARATOR,
        pystray.MenuItem("종료 (창도 닫음)", quit_app),
    )
    comp.tray = pystray.Icon("AICompanion", make_icon(), "AI 컴패니언 (Ctrl+Space)", menu)
    log("시작")
    comp.tray.run()
    del mutex


if __name__ == "__main__":
    main()
