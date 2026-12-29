@echo off
chcp 65001 >nul
setlocal EnableExtensions
cd /d "%~dp0"
set "AUTO_DC_APP_DIR=%~dp0"
set "PYTHONUTF8=1"
set "PYTHONIOENCODING=utf-8"

set "PY_CMD="
call :try_python "%LOCALAPPDATA%\Programs\Python\Python312\python.exe"
call :try_python "%LOCALAPPDATA%\Programs\Python\Python313\python.exe"
call :try_python "%LOCALAPPDATA%\Programs\Python\Python311\python.exe"
call :try_python "%ProgramFiles%\Python312\python.exe"
call :try_python "%ProgramFiles%\Python313\python.exe"
call :try_python "python3.14"
call :try_python "python"
call :try_python "python3"
call :try_python "%USERPROFILE%\.local\bin\python3.14.exe"

if not defined PY_CMD (
    py -3 -c "import sys, tkinter; sys.exit(0)" >nul 2>&1
    if %errorlevel%==0 set "PY_CMD=py -3"
)

if defined PY_CMD goto :run_py

echo ============================================================================
echo   TU DONG CAI DAT PYTHON CHINH THUC (KHONG CAN QUYEN ADMIN)
echo ============================================================================
where winget >nul 2>&1
if %errorlevel%==0 (
    winget install -e --id Python.Python.3.12 --scope user --silent --accept-package-agreements --accept-source-agreements
)
call :try_python "%LOCALAPPDATA%\Programs\Python\Python312\python.exe"
call :try_python "python"
if defined PY_CMD goto :run_py

echo Dang tai bo cai Python 3.12.8 chinh thuc tu python.org...
set "PY_INSTALLER=%TEMP%\python-3.12.8-amd64.exe"
powershell -NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12; (New-Object Net.WebClient).DownloadFile('https://www.python.org/ftp/python/3.12.8/python-3.12.8-amd64.exe', '%PY_INSTALLER%')"
if exist "%PY_INSTALLER%" (
    "%PY_INSTALLER%" /quiet InstallAllUsers=0 PrependPath=1 Include_test=0 Include_tcltk=1
)
call :try_python "%LOCALAPPDATA%\Programs\Python\Python312\python.exe"
if not defined PY_CMD (
    echo [LOI] Khong the tu dong cai dat Python!
    pause
    exit /b 1
)

:run_py
%PY_CMD% -c "import os,sys; m='# ==='+'PY_START==='; d=open(sys.argv[1],'r',encoding='utf-8').read().split(m,1)[1].lstrip(); p=os.path.join(os.environ['LOCALAPPDATA'],'Auto_DC_Lab'); os.makedirs(p,exist_ok=True); fp=os.path.join(p,'Auto_DC_Lab.py'); open(fp,'w',encoding='utf-8').write(d)" "%~f0"
if errorlevel 1 (
    echo [LOI] Khong the giai nen ma nguon Python!
    pause
    exit /b 1
)
%PY_CMD% "%LOCALAPPDATA%\Auto_DC_Lab\Auto_DC_Lab.py" %*
set "EC=%errorlevel%"
endlocal & exit /b %EC%

:try_python
if defined PY_CMD exit /b 0
%~1 -c "import sys, tkinter; sys.exit(0)" >nul 2>&1
if %errorlevel%==0 set "PY_CMD=%~1"
exit /b 0

# ===PY_START===
"""
Auto Domain Controller Lab Builder (All-in-One)
- Windows Server 2012 R2 (Domain Controller + DNS) + Windows 10 Pro / Windows 7 Pro (Client)
- Hỗ trợ tự động nhận diện máy ảo có sẵn hoặc tự tạo mới dựa trên cấu hình máy thật.
- Tự lưu trạng thái vào dc_lab_state.json để tự động tiếp tục nếu ngắt kết nối / tắt cửa sổ.
"""

from __future__ import annotations

import argparse
import base64
import ctypes
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import time
import tkinter as tk
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from tkinter import filedialog


def xml_escape(text: str) -> str:
    return text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")

DEFAULT_PASSWORD = "123456@"
DEFAULT_DOMAIN_INPUT = "BkapTech"

_env_app_dir = os.environ.get("AUTO_DC_APP_DIR", "").strip()
if _env_app_dir:
    APP_DIR = Path(_env_app_dir).resolve()
elif getattr(sys, "frozen", False):
    APP_DIR = Path(sys.executable).resolve().parent
else:
    APP_DIR = Path(__file__).resolve().parent

STATE_FILE = APP_DIR / "dc_lab_state.json"
WORK_DIR = APP_DIR / "auto_dc_work"


# ============================================================================
# Giao diện Console Tiếng Việt Có Dấu + Màu Sắc & Hiệu Ứng
# ============================================================================

def _enable_console_utf8_and_ansi() -> bool:
    """Bật UTF-8 (chcp 65001) và ANSI Virtual Terminal trên Windows Console."""
    ansi_ok = False
    if os.name == "nt":
        try:
            k32 = ctypes.windll.kernel32
            k32.SetConsoleOutputCP(65001)
            k32.SetConsoleCP(65001)
            for std_id in (-11, -12):  # STD_OUTPUT_HANDLE, STD_ERROR_HANDLE
                h = k32.GetStdHandle(std_id)
                mode = ctypes.c_ulong()
                if k32.GetConsoleMode(h, ctypes.byref(mode)):
                    k32.SetConsoleMode(h, mode.value | 0x0004)  # ENABLE_VIRTUAL_TERMINAL_PROCESSING
                    ansi_ok = True
        except Exception:
            pass
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except Exception:
            pass
    try:
        sys.stdin.reconfigure(encoding="utf-8-sig", errors="replace")
    except Exception:
        pass
    return ansi_ok


USE_ANSI = _enable_console_utf8_and_ansi()


def _c(code: str, text: str) -> str:
    return f"\033[{code}m{text}\033[0m" if USE_ANSI else text


def c_cyan(t: str) -> str: return _c("96", t)
def c_green(t: str) -> str: return _c("92", t)
def c_yellow(t: str) -> str: return _c("93", t)
def c_red(t: str) -> str: return _c("91", t)
def c_bold(t: str) -> str: return _c("1", t)
def c_dim(t: str) -> str: return _c("90", t)


def print_banner() -> None:
    if USE_ANSI and sys.stdout.isatty():
        os.system("cls" if os.name == "nt" else "clear")
    line = "═" * 74
    print(c_cyan(f"╔{line}╗"))
    print(c_cyan("║") + c_bold("  TOOL TỰ ĐỘNG CÀI ĐẶT HỆ THỐNG DOMAIN CONTROLLER (ALL-IN-ONE)            ") + c_cyan("║"))
    print(c_cyan("║") + "  Server mặc định: Windows Server 2012 R2 | Client: Win 10 Pro/Win 7 Pro  " + c_cyan("║"))
    print(c_cyan("║") + f"  Mật khẩu đồng bộ toàn hệ thống: {c_yellow(DEFAULT_PASSWORD)}                                 " + c_cyan("║"))
    print(c_cyan(f"╚{line}╝"))
    print(c_yellow("⚠  CẢNH BÁO QUAN TRỌNG:"))
    print(c_yellow("   • Trong lúc tool chạy tự động, VUI LÒNG KHÔNG ĐỤNG VÀO 2 MÁY ẢO"))
    print(c_yellow("     (không click chuột, không gõ phím trong VM, không tắt VM thủ công)."))
    print(c_dim("   • Nếu phiên trước đang cài dở chưa xong, mở lại tool sẽ tự sửa và cài lại sạch sẽ từ đầu.\n"))


def print_step(title: str) -> None:
    print("\n" + c_cyan("▶ " + c_bold(title)))
    print(c_dim("─" * 74))


def spinner_sleep(seconds: int, message: str) -> None:
    frames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
    end_at = time.time() + seconds
    idx = 0
    while time.time() < end_at:
        rem = max(0, int(end_at - time.time()))
        ch = frames[idx % len(frames)]
        print(f"\r  {c_cyan(ch)} {message} (còn {rem:2d}s)...", end="", flush=True)
        idx += 1
        time.sleep(0.25)
    print("\r" + " " * 78 + "\r", end="", flush=True)


# ============================================================================
# Lưu & Khôi Phục Trạng Thái (Resume khi ngắt kết nối / tắt tool)
# ============================================================================

def save_state(state: dict) -> None:
    state["updated_at"] = datetime.now().isoformat(timespec="seconds")
    tmp = STATE_FILE.with_suffix(".tmp")
    tmp.write_text(json.dumps(state, indent=2, ensure_ascii=False), encoding="utf-8")
    os.replace(tmp, STATE_FILE)


def load_state() -> dict | None:
    if not STATE_FILE.is_file():
        return None
    try:
        return json.loads(STATE_FILE.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None


def parse_domain_input(raw: str) -> tuple[str, str]:
    """
    Chuyển tên người dùng nhập thành (domain_fqdn, netbios_name).
    Nếu Enter (rỗng) -> ('bkaptech.local', 'BkapTech').
    """
    cleaned = raw.strip()
    if not cleaned:
        cleaned = DEFAULT_DOMAIN_INPUT

    if "." in cleaned:
        parts = [re.sub(r"[^A-Za-z0-9-]", "", p) for p in cleaned.split(".")]
        parts = [p for p in parts if p]
        if len(parts) >= 2:
            domain_fqdn = ".".join(parts).lower()
            netbios = parts[0][:15]
            return domain_fqdn, netbios

    label = re.sub(r"[^A-Za-z0-9-]", "", cleaned) or DEFAULT_DOMAIN_INPUT
    netbios = label[:15]
    domain_fqdn = f"{netbios.lower()}.local"
    return domain_fqdn, netbios


def prompt_domain_name() -> tuple[str, str]:
    raw = input(
        c_bold(f"Nhập tên Domain Controller / Domain (nhấn Enter để mặc định là '{DEFAULT_DOMAIN_INPUT}'): ")
    )
    domain_fqdn, netbios = parse_domain_input(raw)
    print(f"  {c_green('✓')} Tên Domain FQDN: {c_bold(domain_fqdn)} | Tên NetBIOS: {c_bold(netbios)}\n")
    return domain_fqdn, netbios


def prompt_number_choice(prompt_text: str, valid_indices: set[int], allow_cancel: bool = True) -> int | None:
    while True:
        raw = input(prompt_text).strip()
        if allow_cancel and raw.lower() in ("0", "q", "exit", "huy", "hủy"):
            return None
        if raw.isdigit() and int(raw) in valid_indices:
            return int(raw)
        print(c_red("  ✗ Số không hợp lệ, vui lòng nhập lại số trong danh sách."))


# ============================================================================
# Làm việc với ISO & WIM Metadata (Không cần quyền Admin)
# ============================================================================

@dataclass
class WimImageInfo:
    index: str
    name: str
    edition_id: str
    installation_type: str
    major: str
    minor: str
    build: str
    arch: str


def default_iso_dir() -> str:
    user_profile = Path(os.environ.get("USERPROFILE", str(Path.home())))
    for p in (user_profile / "Downloads" / "Tools", user_profile / "Downloads", user_profile):
        if p.exists() and p.is_dir():
            return str(p)
    return str(Path.cwd())


def pick_iso_file(title: str, initial_dir: str | None = None) -> str | None:
    start_dir = initial_dir if (initial_dir and Path(initial_dir).is_dir()) else default_iso_dir()
    try:
        root = tk.Tk()
        root.withdraw()
        root.attributes("-topmost", True)
        try:
            selected = filedialog.askopenfilename(
                parent=root,
                title=title,
                initialdir=start_dir,
                filetypes=[("File ảnh đĩa ISO (*.iso)", "*.iso"), ("Tất cả tệp (*.*)", "*.*")],
            )
        finally:
            root.destroy()
        return os.path.normpath(selected) if selected else None
    except tk.TclError:
        raw = input(f"  {title} (nhập đường dẫn file .iso, Enter để hủy): ").strip().strip('"')
        return os.path.normpath(raw) if (raw and os.path.isfile(raw)) else None


def _run_ps(script: str, timeout: int = 120) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", script],
        capture_output=True,
        text=True,
        timeout=timeout,
    )


def inspect_windows_iso(iso_path: str) -> list[WimImageInfo]:
    escaped = iso_path.replace("'", "''")
    mount_script = (
        f"$m = Mount-DiskImage -ImagePath '{escaped}' -PassThru -ErrorAction Stop; "
        "$v = $m | Get-Volume; "
        f"if (-not $v -or -not $v.DriveLetter) {{ Start-Sleep -Milliseconds 500; $v = Get-DiskImage -ImagePath '{escaped}' | Get-Volume }}; "
        "Write-Output $v.DriveLetter"
    )
    res = _run_ps(mount_script, timeout=60)
    if res.returncode != 0 or not res.stdout.strip():
        raise RuntimeError(f"Không thể mount file ISO '{iso_path}': {res.stderr.strip()}")

    drive_letter = res.stdout.strip().splitlines()[-1].strip().rstrip(":")
    drive_root = f"{drive_letter}:\\"
    try:
        wim_path = None
        for rel in ("sources\\install.wim", "sources\\install.esd"):
            candidate = os.path.join(drive_root, rel)
            if os.path.isfile(candidate):
                wim_path = candidate
                break
        if not wim_path:
            return []

        with open(wim_path, "rb") as f:
            hdr = f.read(208)
            if len(hdr) < 96 or hdr[:5] != b"MSWIM":
                raise RuntimeError(f"Tệp WIM không hợp lệ trong ISO: {wim_path}")
            sz_flags, offset = struct.unpack_from("<QQ", hdr, 72)
            xml_size = sz_flags & ((1 << 56) - 1)
            f.seek(offset)
            raw_xml = f.read(xml_size)

        xml_text = raw_xml.decode("utf-16-le", errors="replace").lstrip("\ufeff").strip("\x00")
        root = ET.fromstring(xml_text)
        images: list[WimImageInfo] = []
        for img in root.findall("IMAGE"):
            images.append(
                WimImageInfo(
                    index=img.attrib.get("INDEX", ""),
                    name=(img.findtext("NAME") or "").strip(),
                    edition_id=(img.findtext("WINDOWS/EDITIONID") or "").strip(),
                    installation_type=(img.findtext("WINDOWS/INSTALLATIONTYPE") or "").strip(),
                    major=(img.findtext("WINDOWS/VERSION/MAJOR") or "").strip(),
                    minor=(img.findtext("WINDOWS/VERSION/MINOR") or "").strip(),
                    build=(img.findtext("WINDOWS/VERSION/BUILD") or "").strip(),
                    arch=(img.findtext("WINDOWS/ARCH") or "").strip(),
                )
            )
        return images
    finally:
        _run_ps(f"Dismount-DiskImage -ImagePath '{escaped}' -ErrorAction SilentlyContinue | Out-Null", timeout=30)


def detect_server_2012r2_image(images: list[WimImageInfo]) -> WimImageInfo | None:
    candidates = [
        im
        for im in images
        if (im.major == "6" and im.minor == "3" and "server" in (im.installation_type + " " + im.name).lower())
        or "2012 r2" in im.name.lower()
    ]
    if not candidates:
        return None
    for im in candidates:
        if "core" not in im.name.lower() and "standard" in im.name.lower():
            return im
    for im in candidates:
        if "core" not in im.name.lower():
            return im
    return candidates[0]


def detect_client_image(images: list[WimImageInfo]) -> tuple[str, WimImageInfo] | None:
    for im in images:
        name_l = im.name.lower()
        ed_l = im.edition_id.lower()
        build_num = int(im.build) if im.build.isdigit() else 0
        if im.major == "10" and build_num < 22000 and ("windows 10 pro" == name_l or ed_l == "professional"):
            return ("win10pro", im)
    for im in images:
        if im.major == "10" and "pro" in im.name.lower() and "n" not in im.edition_id.lower():
            return ("win10pro", im)
    for im in images:
        name_l = im.name.lower()
        ed_l = im.edition_id.lower()
        if im.major == "6" and im.minor == "1" and (ed_l == "professional" or "professional" in name_l):
            return ("win7pro", im)
    return None


def _stage_tools_from_iso(tools_iso: str, dest_dir: Path) -> None:
    escaped = tools_iso.replace("'", "''")
    dest_escaped = str(dest_dir).replace("'", "''")
    script = (
        f"$m = Mount-DiskImage -ImagePath '{escaped}' -PassThru -ErrorAction Stop; "
        "try { "
        "$drv = ($m | Get-Volume).DriveLetter + ':'; "
        f"New-Item -ItemType Directory -Path '{dest_escaped}' -Force | Out-Null; "
        f"Copy-Item \"$drv\\*\" '{dest_escaped}' -Recurse -Force "
        "} finally { "
        f"Dismount-DiskImage -ImagePath '{escaped}' -ErrorAction SilentlyContinue | Out-Null "
        "}"
    )
    res = _run_ps(script, timeout=180)
    if res.returncode != 0:
        raise RuntimeError(f"Lỗi giải nén VMware Tools từ '{tools_iso}': {res.stderr.strip()}")


def build_unattend_iso(
    stage_dir: Path,
    iso_path: Path,
    autounattend_xml: str,
    postinstall_cmd: str,
    postinstall_ps1: str,
    tools_iso: str | None = None,
    hotfix_iso: str | None = None,
) -> None:
    if stage_dir.exists():
        shutil.rmtree(stage_dir, ignore_errors=True)
    stage_dir.mkdir(parents=True, exist_ok=True)
    iso_path.parent.mkdir(parents=True, exist_ok=True)

    (stage_dir / "autounattend.xml").write_text(autounattend_xml, encoding="utf-8")
    (stage_dir / "postinstall.cmd").write_text(postinstall_cmd, encoding="ascii")
    (stage_dir / "postinstall.ps1").write_text(postinstall_ps1, encoding="utf-8-sig")

    if tools_iso and os.path.isfile(tools_iso):
        _stage_tools_from_iso(tools_iso, stage_dir / "VMTools")
    if hotfix_iso and os.path.isfile(hotfix_iso):
        _stage_tools_from_iso(hotfix_iso, stage_dir / "Hotfix")

    stage_esc = str(stage_dir).replace("'", "''")
    iso_esc = str(iso_path).replace("'", "''")
    imapi_script = f"""
$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @"
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
public class IsoWriter {{
    public static void Write(object comStream, string outPath) {{
        IStream stream = (IStream)comStream;
        byte[] buf = new byte[65536];
        IntPtr readPtr = Marshal.AllocHGlobal(sizeof(int));
        try {{
            using (var fs = File.Create(outPath)) {{
                while (true) {{
                    stream.Read(buf, buf.Length, readPtr);
                    int n = Marshal.ReadInt32(readPtr);
                    if (n <= 0) break;
                    fs.Write(buf, 0, n);
                }}
            }}
        }} finally {{
            Marshal.FreeHGlobal(readPtr);
        }}
    }}
}}
"@
if (Test-Path '{iso_esc}') {{ Remove-Item '{iso_esc}' -Force }}
$fsi = New-Object -ComObject IMAPI2FS.MsftFileSystemImage
$fsi.FileSystemsToCreate = 3
$fsi.VolumeName = "UNATTEND"
$fsi.FreeMediaBlocks = 2295104
$fsi.Root.AddTree('{stage_esc}', $false)
$res = $fsi.CreateResultImage()
$stream = $res.ImageStream
[IsoWriter]::Write($stream, '{iso_esc}')
[Runtime.InteropServices.Marshal]::ReleaseComObject($stream) | Out-Null
[Runtime.InteropServices.Marshal]::ReleaseComObject($res) | Out-Null
[Runtime.InteropServices.Marshal]::ReleaseComObject($fsi) | Out-Null
"""
    res = _run_ps(imapi_script, timeout=180)
    shutil.rmtree(stage_dir, ignore_errors=True)
    if res.returncode != 0 or not iso_path.is_file():
        raise RuntimeError(f"Không thể tạo Unattend ISO '{iso_path}': {res.stderr.strip()}")


# ============================================================================
# Quản lý VMware Workstation (Phát hiện VM, Cấu hình phần cứng, vmrun)
# ============================================================================

@dataclass
class VmInfo:
    vmx_path: str
    display_name: str
    guest_os: str
    memsize_mb: int
    num_vcpus: int
    net_type: str
    is_running: bool

    @property
    def is_server_2012r2_guess(self) -> bool:
        gos = self.guest_os.lower()
        name = self.display_name.lower()
        return gos.startswith("windows8srv") or "2012" in name


@dataclass
class HostResources:
    ram_gb: float
    cpu_cores: int
    drives: list[tuple[str, float, float]]


@dataclass
class NatConfig:
    subnet_prefix: str
    gateway_ip: str
    netmask: str
    server_ip: str
    client_ip: str


def find_vmware_binaries() -> tuple[str, str]:
    bases = [
        Path(r"C:\Program Files (x86)\VMware\VMware Workstation"),
        Path(r"C:\Program Files\VMware\VMware Workstation"),
    ]
    vmrun = vdisk = None
    for b in bases:
        if (b / "vmrun.exe").is_file():
            vmrun = str(b / "vmrun.exe")
        if (b / "vmware-vdiskmanager.exe").is_file():
            vdisk = str(b / "vmware-vdiskmanager.exe")
    vmrun = vmrun or shutil.which("vmrun.exe")
    vdisk = vdisk or shutil.which("vmware-vdiskmanager.exe")
    if not vmrun or not vdisk:
        raise FileNotFoundError("Không tìm thấy vmrun.exe hoặc vmware-vdiskmanager.exe của VMware Workstation!")
    return vmrun, vdisk


def find_tools_isos() -> tuple[str | None, str | None]:
    user_profile = Path(os.environ.get("USERPROFILE", str(Path.home())))
    search_roots = [
        user_profile / "Downloads",
        Path(r"C:\Program Files (x86)\VMware\VMware Workstation"),
        Path(r"C:\Program Files\VMware\VMware Workstation"),
    ]
    tools_iso = win7_hotfix_iso = None
    for root in search_roots:
        if not root.exists():
            continue
        for p in root.rglob("VMware-tools-windows-*.iso"):
            tools_iso = str(p)
            break
        if tools_iso:
            break
    if not tools_iso:
        for base in (
            Path(r"C:\Program Files (x86)\VMware\VMware Workstation\windows.iso"),
            Path(r"C:\Program Files\VMware\VMware Workstation\windows.iso"),
        ):
            if base.is_file():
                tools_iso = str(base)
                break
    dl = user_profile / "Downloads"
    if dl.exists():
        for p in dl.rglob("*win7*.iso"):
            if "tool" in p.name.lower() or "fix" in p.name.lower():
                win7_hotfix_iso = str(p)
                break
    return tools_iso, win7_hotfix_iso


def get_nat_config() -> NatConfig:
    prefix, gateway = "192.168.112", "192.168.112.2"
    nat_conf = Path(r"C:\ProgramData\VMware\vmnetnat.conf")
    if nat_conf.is_file():
        text = nat_conf.read_text(encoding="utf-8", errors="ignore")
        m = re.search(r"(?m)^\s*ip\s*=\s*(\d+\.\d+\.\d+)\.(\d+)/24", text)
        if m:
            prefix = m.group(1)
            gateway = f"{prefix}.{m.group(2)}"
    return NatConfig(
        subnet_prefix=prefix,
        gateway_ip=gateway,
        netmask="255.255.255.0",
        server_ip=f"{prefix}.10",
        client_ip=f"{prefix}.20",
    )


def inspect_host_resources() -> HostResources:
    class MEMORYSTATUSEX(ctypes.Structure):
        _fields_ = [
            ("dwLength", ctypes.c_ulong),
            ("dwMemoryLoad", ctypes.c_ulong),
            ("ullTotalPhys", ctypes.c_ulonglong),
            ("ullAvailPhys", ctypes.c_ulonglong),
            ("ullTotalPageFile", ctypes.c_ulonglong),
            ("ullAvailPageFile", ctypes.c_ulonglong),
            ("ullTotalVirtual", ctypes.c_ulonglong),
            ("ullAvailVirtual", ctypes.c_ulonglong),
            ("sullAvailExtendedVirtual", ctypes.c_ulonglong),
        ]

    mem = MEMORYSTATUSEX()
    mem.dwLength = ctypes.sizeof(MEMORYSTATUSEX)
    ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(mem))
    ram_gb = round(mem.ullTotalPhys / (1024**3), 2)
    cpu_cores = os.cpu_count() or 2

    drives: list[tuple[str, float, float]] = []
    bitmask = ctypes.windll.kernel32.GetLogicalDrives()
    for i in range(26):
        if bitmask & (1 << i):
            root = f"{chr(65 + i)}:\\"
            if ctypes.windll.kernel32.GetDriveTypeW(root) == 3:
                try:
                    usage = shutil.disk_usage(root)
                    drives.append((root, round(usage.total / (1024**3), 2), round(usage.free / (1024**3), 2)))
                except OSError:
                    pass
    return HostResources(ram_gb=ram_gb, cpu_cores=cpu_cores, drives=drives)


def recommend_vm_allocation(host: HostResources) -> dict:
    if not host.drives:
        raise RuntimeError("Không tìm thấy ổ đĩa cứng nào trên máy!")
    sys_drive = (os.environ.get("SystemDrive", "C:") + "\\").upper()
    non_sys = [d for d in host.drives if d[0].upper() != sys_drive and d[2] >= 30.0]
    chosen = max(non_sys, key=lambda d: d[2]) if non_sys else max(host.drives, key=lambda d: d[2])
    drive_root, _, free_gb = chosen

    if free_gb < 25.0:
        raise RuntimeError(f"Ổ đĩa {drive_root} chỉ còn {free_gb:.1f} GB trống (< 25 GB), không đủ tạo 2 máy ảo!")

    if free_gb >= 80.0:
        srv_gb, cli_gb = 40, 40
    elif free_gb >= 50.0:
        srv_gb, cli_gb = 32, 32
    else:
        srv_gb, cli_gb = 25, 25

    if host.ram_gb >= 15.0:
        srv_ram, cli_ram = 4096, 4096
    elif host.ram_gb >= 7.0:
        srv_ram, cli_ram = 2048, 2048
    elif host.ram_gb >= 5.5:
        srv_ram, cli_ram = 1536, 1536
    else:
        srv_ram, cli_ram = 1024, 1024

    vcpus = 4 if host.cpu_cores >= 8 else (2 if host.cpu_cores >= 4 else 1)
    return {
        "vm_base_dir": os.path.join(drive_root, "VMware"),
        "chosen_drive": drive_root,
        "drive_free_gb": free_gb,
        "server_ram_mb": srv_ram,
        "client_ram_mb": cli_ram,
        "vcpus": vcpus,
        "server_disk_gb": srv_gb,
        "client_disk_gb": cli_gb,
    }


def _parse_vmx(vmx_path: str) -> dict[str, str]:
    data: dict[str, str] = {}
    try:
        for line in Path(vmx_path).read_text(encoding="utf-8", errors="ignore").splitlines():
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                data[k.strip()] = v.strip().strip('"')
    except OSError:
        pass
    return data


def list_running_vmx(vmrun: str) -> set[str]:
    res = subprocess.run([vmrun, "list"], capture_output=True, text=True, timeout=20)
    running: set[str] = set()
    for line in res.stdout.splitlines():
        line = line.strip()
        if line.lower().endswith(".vmx") and os.path.isfile(line):
            running.add(os.path.normcase(os.path.abspath(line)))
    return running


def discover_vms(vmrun: str) -> list[VmInfo]:
    candidates: set[str] = set()
    appdata = os.environ.get("APPDATA", "")

    def add_if_vmx(path_str: str) -> None:
        p = path_str.strip().strip('"')
        if p and p.lower().endswith(".vmx") and os.path.isfile(p):
            candidates.add(os.path.abspath(p))

    inv = Path(appdata) / "VMware" / "inventory.vmls"
    if inv.is_file():
        for line in inv.read_text(encoding="utf-8", errors="ignore").splitlines():
            if ".config" in line and "=" in line:
                add_if_vmx(line.split("=", 1)[1])

    search_dirs: list[Path] = [Path.home() / "Documents" / "Virtual Machines", Path(r"D:\VMware")]
    prefs = Path(appdata) / "VMware" / "preferences.ini"
    if prefs.is_file():
        for line in prefs.read_text(encoding="utf-8", errors="ignore").splitlines():
            if "prefvmx.defaultVMPath" in line and "=" in line:
                search_dirs.append(Path(line.split("=", 1)[1].strip().strip('"')))

    for d in search_dirs:
        if d.is_dir():
            try:
                for p in d.rglob("*.vmx"):
                    if len(p.relative_to(d).parts) <= 3:
                        add_if_vmx(str(p))
            except OSError:
                pass

    running_set = list_running_vmx(vmrun)
    for r in running_set:
        if not any(os.path.normcase(c) == r for c in candidates):
            add_if_vmx(r)

    vms: list[VmInfo] = []
    for vmx in sorted(candidates, key=lambda x: x.lower()):
        cfg = _parse_vmx(vmx)
        vms.append(
            VmInfo(
                vmx_path=vmx,
                display_name=cfg.get("displayName", Path(vmx).stem),
                guest_os=cfg.get("guestOS", "unknown"),
                memsize_mb=int(cfg.get("memsize", "0") or 0) if cfg.get("memsize", "0").isdigit() else 0,
                num_vcpus=int(cfg.get("numvcpus", "1") or 1) if cfg.get("numvcpus", "1").isdigit() else 1,
                net_type=cfg.get("ethernet0.connectionType", "unknown"),
                is_running=os.path.normcase(vmx) in running_set,
            )
        )
    return vms


def update_vmx_nat(vmx_path: str) -> None:
    p = Path(vmx_path)
    lines = p.read_text(encoding="utf-8", errors="ignore").splitlines()
    updates = {
        "ethernet0.present": '"TRUE"',
        "ethernet0.connectionType": '"nat"',
        "ethernet0.startConnected": '"TRUE"',
    }
    out: list[str] = []
    seen: set[str] = set()
    for line in lines:
        key = line.split("=", 1)[0].strip() if "=" in line else ""
        if key in updates:
            out.append(f"{key} = {updates[key]}")
            seen.add(key)
        else:
            out.append(line)
    for k, v in updates.items():
        if k not in seen:
            out.append(f"{k} = {v}")
    p.write_text("\n".join(out) + "\n", encoding="utf-8")


def create_vmdk(vdiskmanager: str, vmdk_path: Path, size_gb: int) -> None:
    vmdk_path.parent.mkdir(parents=True, exist_ok=True)
    if vmdk_path.is_file():
        vmdk_path.unlink()
    res = subprocess.run(
        [vdiskmanager, "-c", "-s", f"{size_gb}GB", "-a", "lsisas1068", "-t", "0", str(vmdk_path)],
        capture_output=True,
        text=True,
        timeout=120,
    )
    if res.returncode != 0 or not vmdk_path.is_file():
        raise RuntimeError(f"Tạo ổ đĩa ảo thất bại ({vmdk_path}): {res.stdout} {res.stderr}")


def write_vmx_file(
    vmx_path: Path, display_name: str, guest_os: str, mem_mb: int, vcpus: int, os_iso: str, unattend_iso: str
) -> None:
    vmx_content = f""".encoding = "UTF-8"
config.version = "8"
virtualHW.version = "21"
displayName = "{display_name}"
guestOS = "{guest_os}"
memsize = "{mem_mb}"
numvcpus = "{vcpus}"
cpuid.coresPerSocket = "1"
firmware = "bios"
floppy0.present = "FALSE"
sound.present = "FALSE"
usb.present = "FALSE"
pciBridge0.present = "TRUE"
pciBridge4.present = "TRUE"
pciBridge4.virtualDev = "pcieRootPort"
pciBridge4.functions = "8"
pciBridge5.present = "TRUE"
pciBridge5.virtualDev = "pcieRootPort"
pciBridge5.functions = "8"
pciBridge6.present = "TRUE"
pciBridge6.virtualDev = "pcieRootPort"
pciBridge6.functions = "8"
pciBridge7.present = "TRUE"
pciBridge7.virtualDev = "pcieRootPort"
pciBridge7.functions = "8"
scsi0.present = "TRUE"
scsi0.virtualDev = "lsisas1068"
scsi0:0.present = "TRUE"
scsi0:0.fileName = "disk.vmdk"
ide1:0.present = "TRUE"
ide1:0.deviceType = "cdrom-image"
ide1:0.fileName = "{os_iso}"
ide1:1.present = "TRUE"
ide1:1.deviceType = "cdrom-image"
ide1:1.fileName = "{unattend_iso}"
ethernet0.present = "TRUE"
ethernet0.virtualDev = "e1000e"
ethernet0.connectionType = "nat"
ethernet0.addressType = "generated"
ethernet0.startConnected = "TRUE"
"""
    vmx_path.write_text(vmx_content, encoding="utf-8")


def clear_stale_vm_locks(vmx_path: str) -> list[str]:
    """Xóa các thư mục .lck cũ còn sót lại khi VM đã tắt để tránh lỗi VMware bị khóa."""
    removed: list[str] = []
    vm_dir = Path(vmx_path).parent
    if vm_dir.is_dir():
        for item in vm_dir.glob("*.lck"):
            if item.is_dir():
                shutil.rmtree(item, ignore_errors=True)
                removed.append(item.name)
            elif item.is_file():
                try:
                    item.unlink()
                    removed.append(item.name)
                except OSError:
                    pass
    return removed


def repair_vmx_file(vmx_path: str, min_ram_mb: int = 1024) -> list[str]:
    """Kiểm tra & tự sửa lỗi file .vmx (card mạng NAT, RAM tối thiểu, ISO hỏng)."""
    fixes: list[str] = []
    p = Path(vmx_path)
    cfg = _parse_vmx(vmx_path)
    lines = p.read_text(encoding="utf-8", errors="ignore").splitlines()

    # Kiểm tra ổ đĩa ảo
    vmdk_name = cfg.get("scsi0:0.fileName") or cfg.get("nvme0:0.fileName") or cfg.get("ide0:0.fileName") or "disk.vmdk"
    vmdk_path = Path(vmdk_name) if os.path.isabs(vmdk_name) else (p.parent / vmdk_name)
    os_already_on_disk = vmdk_path.is_file() and vmdk_path.stat().st_size > 500 * 1024 * 1024

    updates: dict[str, str] = {}
    if cfg.get("ethernet0.present", "").lower() != "true":
        updates["ethernet0.present"] = '"TRUE"'
        fixes.append("Bật card mạng ethernet0")
    if cfg.get("ethernet0.connectionType", "").lower() != "nat":
        updates["ethernet0.connectionType"] = '"nat"'
        fixes.append(f"Đổi mạng '{cfg.get('ethernet0.connectionType', 'none')}' -> NAT (VMnet8)")
    if cfg.get("ethernet0.startConnected", "").lower() != "true":
        updates["ethernet0.startConnected"] = '"TRUE"'
        fixes.append("Bật startConnected cho ethernet0")

    mem_val = int(cfg.get("memsize", "0") or 0) if cfg.get("memsize", "0").isdigit() else 0
    if 0 < mem_val < min_ram_mb:
        updates["memsize"] = f'"{min_ram_mb}"'
        fixes.append(f"Nâng RAM tối thiểu {mem_val} MB -> {min_ram_mb} MB")

    # Gỡ ISO trỏ nhầm tới file không còn tồn tại (tránh popup lỗi khi boot)
    for k, val in cfg.items():
        if k.endswith(".fileName") and val.lower().endswith(".iso") and not os.path.isfile(val):
            dev_prefix = k[:-len(".fileName")]
            if os_already_on_disk:
                updates[f"{dev_prefix}.present"] = '"FALSE"'
                updates[f"{dev_prefix}.startConnected"] = '"FALSE"'
                fixes.append(f"Ngắt ISO bị thiếu '{os.path.basename(val)}' ở {dev_prefix}")

    if not updates:
        return fixes

    out: list[str] = []
    seen: set[str] = set()
    for line in lines:
        key = line.split("=", 1)[0].strip() if "=" in line else ""
        if key in updates:
            out.append(f"{key} = {updates[key]}")
            seen.add(key)
        else:
            out.append(line)
    for k, v in updates.items():
        if k not in seen:
            out.append(f"{k} = {v}")
    p.write_text("\n".join(out) + "\n", encoding="utf-8")
    return fixes


def stop_vm(vmrun: str, vmx_path: str, hard: bool = False) -> None:
    if os.path.normcase(os.path.abspath(vmx_path)) not in list_running_vmx(vmrun):
        return
    mode = "hard" if hard else "soft"
    subprocess.run([vmrun, "-T", "ws", "stop", vmx_path, mode], capture_output=True, text=True, timeout=60)
    time.sleep(2)


def start_vm(vmrun: str, vmx_path: str, gui: bool = False) -> None:
    if os.path.normcase(os.path.abspath(vmx_path)) in list_running_vmx(vmrun):
        return
    clear_stale_vm_locks(vmx_path)
    mode = "gui" if gui else "nogui"
    res = subprocess.run([vmrun, "-T", "ws", "start", vmx_path, mode], capture_output=True, text=True, timeout=120)
    if res.returncode != 0:
        # Tự sửa lỗi khi VM bị treo trạng thái suspend (.vmss/.lck)
        print(c_yellow(f"  [Tự sửa lỗi VM] Khởi động lần 1 thất bại ({Path(vmx_path).name}), đang dọn trạng thái treo & thử lại..."))
        stop_vm(vmrun, vmx_path, hard=True)
        clear_stale_vm_locks(vmx_path)
        for ext in ("*.vmss", "*.vmem"):
            for f in Path(vmx_path).parent.glob(ext):
                try:
                    f.unlink()
                except OSError:
                    pass
        res2 = subprocess.run([vmrun, "-T", "ws", "start", vmx_path, mode], capture_output=True, text=True, timeout=120)
        if res2.returncode != 0:
            raise RuntimeError(f"Không thể bật máy ảo '{vmx_path}': {res2.stdout} {res2.stderr}")


def check_tools_state(vmrun: str, vmx_path: str) -> str:
    try:
        res = subprocess.run([vmrun, "-T", "ws", "checkToolsState", vmx_path], capture_output=True, text=True, timeout=15)
        return res.stdout.strip().lower() or "unknown"
    except subprocess.TimeoutExpired:
        return "unknown"


def probe_guest_file(vmrun: str, vmx_path: str, user: str, password: str, guest_path: str, timeout: int = 12) -> bool:
    try:
        res = subprocess.run(
            [vmrun, "-T", "ws", "-gu", user, "-gp", password, "fileExistsInGuest", vmx_path, guest_path],
            capture_output=True,
            text=True,
            timeout=timeout,
        )
        return res.returncode == 0
    except subprocess.TimeoutExpired:
        return False


def test_guest_login(vmrun: str, vmx_path: str, user: str, password: str, timeout: int = 15) -> bool:
    try:
        res = subprocess.run(
            [vmrun, "-T", "ws", "-gu", user, "-gp", password, "directoryExistsInGuest", vmx_path, r"C:\Windows"],
            capture_output=True,
            text=True,
            timeout=timeout,
        )
        return res.returncode == 0
    except subprocess.TimeoutExpired:
        return False


def run_guest_ps1(
    vmrun: str,
    vmx_path: str,
    user: str,
    password: str,
    local_script: Path,
    guest_script_path: str,
    guest_log_path: str,
    local_log_path: Path,
    timeout: int = 300,
) -> tuple[int, str]:
    res_cp = subprocess.run(
        [vmrun, "-T", "ws", "-gu", user, "-gp", password, "copyFileFromHostToGuest", vmx_path, str(local_script), guest_script_path],
        capture_output=True,
        text=True,
        timeout=60,
    )
    if res_cp.returncode != 0:
        raise RuntimeError(f"copyFileFromHostToGuest thất bại ({vmx_path}): {res_cp.stdout} {res_cp.stderr}")

    res_run = subprocess.run(
        [
            vmrun, "-T", "ws", "-gu", user, "-gp", password, "runProgramInGuest", vmx_path,
            r"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe",
            "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", guest_script_path,
        ],
        capture_output=True,
        text=True,
        timeout=timeout,
    )

    log_text = ""
    try:
        res_get = subprocess.run(
            [vmrun, "-T", "ws", "-gu", user, "-gp", password, "copyFileFromGuestToHost", vmx_path, guest_log_path, str(local_log_path)],
            capture_output=True,
            text=True,
            timeout=20,
        )
        if res_get.returncode == 0 and local_log_path.is_file():
            log_text = local_log_path.read_text(encoding="utf-8", errors="replace")
    except subprocess.TimeoutExpired:
        pass

    if not log_text:
        log_text = (res_run.stdout or "") + "\n" + (res_run.stderr or "")
    return res_run.returncode, log_text


def wait_for_tools_running(
    vmrun: str,
    vmx_path: str,
    label: str,
    max_wait_sec: int = 600,
    probe_user: str = "Administrator",
    probe_pw: str = DEFAULT_PASSWORD,
    gui: bool = False,
) -> None:
    start = time.time()
    recovered_once = False
    while time.time() - start < max_wait_sec:
        if os.path.normcase(os.path.abspath(vmx_path)) not in list_running_vmx(vmrun):
            print(c_yellow(f"  [Tự sửa lỗi] Máy {label} bị tắt bất ngờ, đang bật lại..."))
            start_vm(vmrun, vmx_path, gui=gui)
        state = check_tools_state(vmrun, vmx_path)
        if state == "running":
            return
        if state == "installed" and test_guest_login(vmrun, vmx_path, probe_user, probe_pw, timeout=10):
            return
        elapsed = int(time.time() - start)
        if not recovered_once and elapsed >= 180 and state in ("unknown", "notrunning"):
            recovered_once = True
            print(c_yellow(f"  [Tự sửa lỗi] {label} chưa phản hồi sau {elapsed}s, thử unpause / soft-reset VM..."))
            subprocess.run([vmrun, "-T", "ws", "unpause", vmx_path], capture_output=True, timeout=15)
            time.sleep(5)
            if check_tools_state(vmrun, vmx_path) != "running":
                subprocess.run([vmrun, "-T", "ws", "reset", vmx_path, "soft"], capture_output=True, timeout=30)
                time.sleep(10)
        spinner_sleep(10, f"[{label}] Đang chờ VMware Tools sẵn sàng ({elapsed}s | trạng thái: {state})")
    raise TimeoutError(f"Quá thời gian chờ VMware Tools trên {label} ({max_wait_sec}s).")


# ============================================================================
# Template XML Unattend & Script PowerShell Trong Máy Ảo
# ============================================================================

POSTINSTALL_CMD = (
    "@echo off\r\n"
    'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0postinstall.ps1"\r\n'
)

_SECEDIT_PS = (
    "secedit /export /cfg C:\\sec.inf; "
    "(Get-Content C:\\sec.inf) -replace 'PasswordComplexity = 1','PasswordComplexity = 0' "
    "-replace 'MinimumPasswordLength = \\d+','MinimumPasswordLength = 4' | Set-Content C:\\sec.inf; "
    "secedit /configure /db C:\\Windows\\security\\local.sdb /cfg C:\\sec.inf /areas SECURITYPOLICY; "
    "Remove-Item C:\\sec.inf -Force -ErrorAction SilentlyContinue"
)
_SECEDIT_RELAX_CMD = (
    "powershell.exe -NoProfile -ExecutionPolicy Bypass -EncodedCommand "
    + base64.b64encode(_SECEDIT_PS.encode("utf-16-le")).decode("ascii")
)


def render_server_unattend(image_name: str, password: str = DEFAULT_PASSWORD, computer_name: str = "DC01", arch: str = "amd64") -> str:
    pw, img, host = xml_escape(password), xml_escape(image_name), xml_escape(computer_name)
    return f"""<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend">
  <settings pass="windowsPE">
    <component name="Microsoft-Windows-International-Core-WinPE" processorArchitecture="{arch}" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
      <SetupUILanguage><UILanguage>en-US</UILanguage></SetupUILanguage>
      <InputLocale>en-US</InputLocale><SystemLocale>en-US</SystemLocale><UILanguage>en-US</UILanguage><UserLocale>en-US</UserLocale>
    </component>
    <component name="Microsoft-Windows-Setup" processorArchitecture="{arch}" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
      <DiskConfiguration>
        <Disk wcm:action="add"><DiskID>0</DiskID><WillWipeDisk>true</WillWipeDisk>
          <CreatePartitions>
            <CreatePartition wcm:action="add"><Order>1</Order><Size>350</Size><Type>Primary</Type></CreatePartition>
            <CreatePartition wcm:action="add"><Order>2</Order><Extend>true</Extend><Type>Primary</Type></CreatePartition>
          </CreatePartitions>
          <ModifyPartitions>
            <ModifyPartition wcm:action="add"><Order>1</Order><PartitionID>1</PartitionID><Active>true</Active><Format>NTFS</Format><Label>System Reserved</Label></ModifyPartition>
            <ModifyPartition wcm:action="add"><Order>2</Order><PartitionID>2</PartitionID><Format>NTFS</Format><Label>ServerOS</Label><Letter>C</Letter></ModifyPartition>
          </ModifyPartitions>
        </Disk>
      </DiskConfiguration>
      <ImageInstall><OSImage><InstallFrom><MetaData wcm:action="add"><Key>/IMAGE/NAME</Key><Value>{img}</Value></MetaData></InstallFrom><InstallTo><DiskID>0</DiskID><PartitionID>2</PartitionID></InstallTo></OSImage></ImageInstall>
      <UserData><AcceptEula>true</AcceptEula><FullName>Admin</FullName><Organization>BkapTech</Organization></UserData>
    </component>
  </settings>
  <settings pass="specialize">
    <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="{arch}" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
      <ComputerName>{host}</ComputerName><TimeZone>SE Asia Standard Time</TimeZone>
    </component>
    <component name="Microsoft-Windows-ServerManager-SvrMgrNc" processorArchitecture="{arch}" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
      <DoNotOpenServerManagerAtLogon>true</DoNotOpenServerManagerAtLogon>
    </component>
    <component name="Microsoft-Windows-Deployment" processorArchitecture="{arch}" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
      <RunSynchronous><RunSynchronousCommand wcm:action="add"><Order>1</Order><Path>{_SECEDIT_RELAX_CMD}</Path><Description>Relax password policy</Description></RunSynchronousCommand></RunSynchronous>
    </component>
  </settings>
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="{arch}" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
      <UserAccounts><AdministratorPassword><Value>{pw}</Value><PlainText>true</PlainText></AdministratorPassword></UserAccounts>
      <AutoLogon><Password><Value>{pw}</Value><PlainText>true</PlainText></Password><Enabled>true</Enabled><LogonCount>99</LogonCount><Username>Administrator</Username></AutoLogon>
      <OOBE><HideEULAPage>true</HideEULAPage><NetworkLocation>Work</NetworkLocation><ProtectYourPC>3</ProtectYourPC><SkipMachineOOBE>true</SkipMachineOOBE><SkipUserOOBE>true</SkipUserOOBE></OOBE>
      <FirstLogonCommands><SynchronousCommand wcm:action="add"><Order>1</Order><CommandLine>cmd.exe /c "for %d in (D E F G) do if exist %d:\\postinstall.cmd call %d:\\postinstall.cmd"</CommandLine><Description>Postinstall</Description></SynchronousCommand></FirstLogonCommands>
    </component>
  </settings>
</unattend>
"""


def render_client_unattend(
    client_os_type: str, image_name: str, password: str = DEFAULT_PASSWORD, computer_name: str = "CLIENT-PC01", arch: str = "amd64"
) -> str:
    pw, img, host = xml_escape(password), xml_escape(image_name), xml_escape(computer_name)
    if client_os_type == "win10pro":
        sys_mb, label = "500", "Windows10"
        pk = "<ProductKey><Key>VK7JG-NPHTM-C97JM-9MPGT-3V66T</Key><WillShowUI>OnError</WillShowUI></ProductKey>"
        oobe = "<OOBE><HideEULAPage>true</HideEULAPage><HideLocalAccountScreen>true</HideLocalAccountScreen><HideOEMRegistrationScreen>true</HideOEMRegistrationScreen><HideOnlineAccountScreens>true</HideOnlineAccountScreens><HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE><NetworkLocation>Work</NetworkLocation><ProtectYourPC>3</ProtectYourPC></OOBE>"
    else:
        sys_mb, label, pk = "100", "Windows7", ""
        oobe = "<OOBE><HideEULAPage>true</HideEULAPage><NetworkLocation>Work</NetworkLocation><ProtectYourPC>3</ProtectYourPC></OOBE>"

    return f"""<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend">
  <settings pass="windowsPE">
    <component name="Microsoft-Windows-International-Core-WinPE" processorArchitecture="{arch}" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
      <SetupUILanguage><UILanguage>en-US</UILanguage></SetupUILanguage>
      <InputLocale>en-US</InputLocale><SystemLocale>en-US</SystemLocale><UILanguage>en-US</UILanguage><UserLocale>en-US</UserLocale>
    </component>
    <component name="Microsoft-Windows-Setup" processorArchitecture="{arch}" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
      <DiskConfiguration>
        <Disk wcm:action="add"><DiskID>0</DiskID><WillWipeDisk>true</WillWipeDisk>
          <CreatePartitions>
            <CreatePartition wcm:action="add"><Order>1</Order><Size>{sys_mb}</Size><Type>Primary</Type></CreatePartition>
            <CreatePartition wcm:action="add"><Order>2</Order><Extend>true</Extend><Type>Primary</Type></CreatePartition>
          </CreatePartitions>
          <ModifyPartitions>
            <ModifyPartition wcm:action="add"><Order>1</Order><PartitionID>1</PartitionID><Active>true</Active><Format>NTFS</Format><Label>System Reserved</Label></ModifyPartition>
            <ModifyPartition wcm:action="add"><Order>2</Order><PartitionID>2</PartitionID><Format>NTFS</Format><Label>{label}</Label><Letter>C</Letter></ModifyPartition>
          </ModifyPartitions>
        </Disk>
      </DiskConfiguration>
      <ImageInstall><OSImage><InstallFrom><MetaData wcm:action="add"><Key>/IMAGE/NAME</Key><Value>{img}</Value></MetaData></InstallFrom><InstallTo><DiskID>0</DiskID><PartitionID>2</PartitionID></InstallTo></OSImage></ImageInstall>
      <UserData><AcceptEula>true</AcceptEula><FullName>Admin</FullName><Organization>BkapTech</Organization>{pk}</UserData>
    </component>
  </settings>
  <settings pass="specialize">
    <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="{arch}" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
      <ComputerName>{host}</ComputerName><TimeZone>SE Asia Standard Time</TimeZone>
    </component>
    <component name="Microsoft-Windows-Deployment" processorArchitecture="{arch}" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
      <RunSynchronous><RunSynchronousCommand wcm:action="add"><Order>1</Order><Path>{_SECEDIT_RELAX_CMD}</Path><Description>Relax password policy</Description></RunSynchronousCommand></RunSynchronous>
    </component>
  </settings>
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-International-Core" processorArchitecture="{arch}" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
      <InputLocale>en-US</InputLocale><SystemLocale>en-US</SystemLocale><UILanguage>en-US</UILanguage><UserLocale>en-US</UserLocale>
    </component>
    <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="{arch}" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
      <UserAccounts><LocalAccounts><LocalAccount wcm:action="add"><Password><Value>{pw}</Value><PlainText>true</PlainText></Password><Description>Local Admin</Description><DisplayName>Admin</DisplayName><Group>Administrators</Group><Name>Admin</Name></LocalAccount></LocalAccounts></UserAccounts>
      <AutoLogon><Password><Value>{pw}</Value><PlainText>true</PlainText></Password><Enabled>true</Enabled><LogonCount>99</LogonCount><Username>Admin</Username></AutoLogon>
      {oobe}
      <FirstLogonCommands><SynchronousCommand wcm:action="add"><Order>1</Order><CommandLine>cmd.exe /c "for %d in (D E F G) do if exist %d:\\postinstall.cmd call %d:\\postinstall.cmd"</CommandLine><Description>Postinstall</Description></SynchronousCommand></FirstLogonCommands>
    </component>
  </settings>
</unattend>
"""


def render_postinstall_ps1(ip: str, gateway: str, dns: str, marker_tag: str) -> str:
    return f"""$ErrorActionPreference = 'Continue'
Start-Transcript -Path "C:\\postinstall.log" -Force
$nicWmi = Get-WmiObject Win32_NetworkAdapter | Where-Object {{ $_.NetConnectionID -and $_.PhysicalAdapter -eq $true }} | Select-Object -First 1
if (-not $nicWmi) {{ $nicWmi = Get-WmiObject Win32_NetworkAdapter | Where-Object {{ $_.NetConnectionID }} | Select-Object -First 1 }}
if ($nicWmi -and $nicWmi.NetEnabled -eq $false) {{
    & netsh interface set interface name="$($nicWmi.NetConnectionID)" admin=enabled 2>$null | Out-Null
    Start-Sleep -Seconds 3
    Write-Host "[ĐÃ SỬA] Card mạng $($nicWmi.NetConnectionID) trên Client bị Disable -> Đã bật lại"
}}
if ($nicWmi) {{
    $ifName = $nicWmi.NetConnectionID
    & netsh interface ip set address name="$ifName" static {ip} 255.255.255.0 {gateway}
    & netsh interface ip set dns name="$ifName" static {dns}
}}
& netsh advfirewall set allprofiles state off
$osInfo = Get-WmiObject Win32_OperatingSystem
if ($osInfo.Version -like "6.1*" -and [int]$osInfo.ServicePackMajorVersion -ge 1) {{
    $hotfixDir = Join-Path $PSScriptRoot "Hotfix"
    if (Test-Path $hotfixDir) {{
        Get-ChildItem $hotfixDir -Filter "*.msu" | ForEach-Object {{ Start-Process -FilePath "wusa.exe" -ArgumentList "`"$($_.FullName)`" /quiet /norestart" -Wait }}
    }}
}}
$tools64 = Join-Path $PSScriptRoot "VMTools\\setup64.exe"
$tools32 = Join-Path $PSScriptRoot "VMTools\\setup.exe"
$installer = if (Test-Path $tools64) {{ $tools64 }} elseif (Test-Path $tools32) {{ $tools32 }} else {{ $null }}
if ($installer) {{ Start-Process -FilePath $installer -ArgumentList '/s /v"/qn REBOOT=R"' -Wait }}
Set-Content -Path "C:\\postinstall_done.txt" -Value "{marker_tag} $(Get-Date)"
Stop-Transcript
"""


def render_inspect_os_ps1() -> str:
    return r"""$os = Get-WmiObject Win32_OperatingSystem
$cs = Get-WmiObject Win32_ComputerSystem
@("CAPTION=$($os.Caption)", "VERSION=$($os.Version)", "DOMAINROLE=$($cs.DomainRole)", "PARTOFDOMAIN=$($cs.PartOfDomain)", "DOMAIN=$($cs.Domain)", "NAME=$($cs.Name)") | Out-File "C:\guest_os_info.txt" -Encoding ascii
"""


def render_promote_dc_ps1(ip: str, gateway: str, domain: str, netbios: str, password: str) -> str:
    pw_esc = password.replace("'", "''")
    return f"""$ErrorActionPreference = "Stop"
Start-Transcript -Path "C:\\dc01_ad_promote.log" -Force

$os = Get-WmiObject Win32_OperatingSystem
if ($os.Caption -notlike "*2012 R2*") {{ throw "Máy Server không phải Windows Server 2012 R2: $($os.Caption)" }}

secedit /export /cfg C:\\sec_tmp.inf | Out-Null
(Get-Content C:\\sec_tmp.inf) -replace 'PasswordComplexity = 1','PasswordComplexity = 0' -replace 'MinimumPasswordLength = \\d+','MinimumPasswordLength = 4' | Set-Content C:\\sec_tmp.inf
secedit /configure /db C:\\Windows\\security\\local.sdb /cfg C:\\sec_tmp.inf /areas SECURITYPOLICY | Out-Null
Remove-Item C:\\sec_tmp.inf -Force -ErrorAction SilentlyContinue

$nic = Get-NetAdapter | Where-Object {{ $_.Status -eq "Up" }} | Select-Object -First 1
if (-not $nic) {{
    $nic = Get-NetAdapter | Where-Object {{ $_.Name -notlike "*Loopback*" }} | Select-Object -First 1
    if ($nic -and $nic.Status -eq "Disabled") {{
        Enable-NetAdapter -Name $nic.Name -Confirm:$false -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 3
        Write-Host "[ĐÃ SỬA] Card mạng $($nic.Name) trên DC01 bị Disable -> Đã bật lại"
    }}
}}
& netsh interface ip set address name="$($nic.Name)" static {ip} 255.255.255.0 {gateway}
& netsh interface ip set dns name="$($nic.Name)" static {ip}
& netsh interface ip add dns name="$($nic.Name)" 127.0.0.1 index=2 | Out-Null
& netsh interface ipv6 set dnsservers "$($nic.Name)" dhcp 2>$null | Out-Null
& netsh advfirewall set allprofiles state off

$cs = Get-WmiObject Win32_ComputerSystem
if ($cs.DomainRole -ge 4 -and $cs.Domain -eq "{domain}") {{
    "ADDS_ALREADY_PROMOTED $(Get-Date -Format 's')" | Out-File "C:\\dc01_ad_promote_done.txt" -Encoding ascii
    Stop-Transcript
    exit 0
}}

& net.exe user Administrator '{pw_esc}' | Out-Null
Install-WindowsFeature -Name AD-Domain-Services -IncludeManagementTools | Out-Null
Import-Module ADDSDeployment
$safePw = ConvertTo-SecureString '{pw_esc}' -AsPlainText -Force
$tempSafePw = ConvertTo-SecureString 'Tmp@Dsrm2026!' -AsPlainText -Force
try {{
    Install-ADDSForest -DomainName "{domain}" -DomainNetbiosName "{netbios}" -ForestMode "Win2012R2" -DomainMode "Win2012R2" `
        -DatabasePath "C:\\Windows\\NTDS" -LogPath "C:\\Windows\\NTDS" -SysvolPath "C:\\Windows\\SYSVOL" `
        -InstallDns:$true -CreateDnsDelegation:$false -SafeModeAdministratorPassword $safePw -NoRebootOnCompletion:$true -Force:$true
}} catch {{
    Install-ADDSForest -DomainName "{domain}" -DomainNetbiosName "{netbios}" -ForestMode "Win2012R2" -DomainMode "Win2012R2" `
        -DatabasePath "C:\\Windows\\NTDS" -LogPath "C:\\Windows\\NTDS" -SysvolPath "C:\\Windows\\SYSVOL" `
        -InstallDns:$true -CreateDnsDelegation:$false -SafeModeAdministratorPassword $tempSafePw -NoRebootOnCompletion:$true -Force:$true
}}
"ADDS_PROMOTED_{netbios}_$(Get-Date -Format 's')" | Out-File "C:\\dc01_ad_promote_done.txt" -Encoding ascii
Stop-Transcript
shutdown.exe /r /t 3 /f
"""


def render_post_promote_dc_ps1(gateway: str, domain: str, password: str) -> str:
    pw_esc = password.replace("'", "''")
    return f"""$ErrorActionPreference = "Continue"
Start-Transcript -Path "C:\\dc01_verify.log" -Force
Import-Module ActiveDirectory
Import-Module DnsServer

for ($i = 0; $i -lt 24; $i++) {{
    try {{ if (Get-ADDomain -ErrorAction Stop) {{ break }} }} catch {{ Start-Sleep -Seconds 5 }}
}}

Set-ADDefaultDomainPasswordPolicy -Identity "{domain}" -ComplexityEnabled $false -MinPasswordLength 4 -MinPasswordAge (New-TimeSpan -Days 0)
$newPw = ConvertTo-SecureString '{pw_esc}' -AsPlainText -Force
Set-ADAccountPassword -Identity "Administrator" -Reset -NewPassword $newPw
Set-ADUser -Identity "Administrator" -PasswordNeverExpires $true -Enabled $true

$u = Get-ADUser -Filter "SamAccountName -eq 'user01'" -ErrorAction SilentlyContinue
if (-not $u) {{
    New-ADUser -Name "User 01" -SamAccountName "user01" -UserPrincipalName "user01@{domain}" -AccountPassword $newPw -Enabled $true -PasswordNeverExpires $true
}} else {{
    Set-ADAccountPassword -Identity "user01" -Reset -NewPassword $newPw
    Set-ADUser -Identity "user01" -PasswordNeverExpires $true -Enabled $true
}}

& ntdsutil.exe "set dsrm password" "sync from domain account Administrator" q q 2>&1 | Out-String | Write-Host
$wlPath = "HKLM:\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Winlogon"
if (Get-ItemProperty -Path $wlPath -Name "DefaultPassword" -ErrorAction SilentlyContinue) {{
    Set-ItemProperty -Path $wlPath -Name "DefaultPassword" -Value '{pw_esc}'
}}
& netsh advfirewall set allprofiles state off
Add-DnsServerForwarder -IPAddress "{gateway}" -ErrorAction SilentlyContinue
Add-DnsServerForwarder -IPAddress "8.8.8.8" -ErrorAction SilentlyContinue

Get-Service NTDS, DNS, Netlogon, Kdc, DFSR, W32Time | Format-Table Name, Status -AutoSize
Get-ADDomain | Format-List Name, NetBIOSName, DNSRoot, DomainMode
"DC01_READY_$(Get-Date -Format 's')" | Out-File "C:\\dc01_ready.txt" -Encoding ascii
Stop-Transcript
"""


def render_join_client_ps1(client_ip: str, gateway: str, dc_ip: str, domain: str, netbios: str, password: str) -> str:
    pw_esc = password.replace("'", "''")
    return f"""$ErrorActionPreference = "Continue"
Start-Transcript -Path "C:\\client_join.log" -Force
$cs = Get-WmiObject Win32_ComputerSystem

$nicWmi = Get-WmiObject Win32_NetworkAdapter | Where-Object {{ $_.NetConnectionID -and $_.PhysicalAdapter -eq $true }} | Select-Object -First 1
if (-not $nicWmi) {{ $nicWmi = Get-WmiObject Win32_NetworkAdapter | Where-Object {{ $_.NetConnectionID }} | Select-Object -First 1 }}
if ($nicWmi -and $nicWmi.NetEnabled -eq $false) {{
    & netsh interface set interface name="$($nicWmi.NetConnectionID)" admin=enabled 2>$null | Out-Null
    Start-Sleep -Seconds 3
    Write-Host "[ĐÃ SỬA] Card mạng $($nicWmi.NetConnectionID) trên Client bị Disable -> Đã bật lại"
}}
if ($nicWmi) {{
    $ifName = $nicWmi.NetConnectionID
    & netsh interface ip set address name="$ifName" static {client_ip} 255.255.255.0 {gateway}
    & netsh interface ip set dns name="$ifName" static {dc_ip}
}}
& netsh advfirewall set allprofiles state off
& ipconfig /flushdns

& secedit /export /cfg C:\\sec_tmp.inf | Out-Null
(Get-Content C:\\sec_tmp.inf) -replace 'PasswordComplexity = 1','PasswordComplexity = 0' -replace 'MinimumPasswordLength = \\d+','MinimumPasswordLength = 4' | Set-Content C:\\sec_tmp.inf
& secedit /configure /db C:\\Windows\\security\\local.sdb /cfg C:\\sec_tmp.inf /areas SECURITYPOLICY | Out-Null
Remove-Item C:\\sec_tmp.inf -Force -ErrorAction SilentlyContinue
& net.exe user Admin '{pw_esc}' 2>$null | Out-Null
& net.exe user Admin /expires:never 2>$null | Out-Null
& net.exe user Administrator '{pw_esc}' 2>$null | Out-Null
$wlPath = "HKLM:\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Winlogon"
if (Get-ItemProperty -Path $wlPath -Name "DefaultPassword" -ErrorAction SilentlyContinue) {{
    Set-ItemProperty -Path $wlPath -Name "DefaultPassword" -Value '{pw_esc}'
}}

if ($cs.PartOfDomain -and $cs.Domain -eq "{domain}") {{
    "JOINED_$(Get-Date -Format 's')" | Out-File "C:\\client_join_done.txt" -Encoding ascii
    Stop-Transcript
    exit 0
}}

$reachable = $false
for ($i = 0; $i -lt 10; $i++) {{
    try {{
        $tcp = New-Object System.Net.Sockets.TcpClient
        $iar = $tcp.BeginConnect("{dc_ip}", 389, $null, $null)
        if ($iar.AsyncWaitHandle.WaitOne(3000, $false) -and $tcp.Connected) {{ $tcp.EndConnect($iar); $tcp.Close(); $reachable = $true; break }}
        $tcp.Close()
    }} catch {{}}
    Start-Sleep -Seconds 3
}}
if (-not $reachable) {{ throw "Không kết nối được cổng 389 (LDAP) tới DC {dc_ip}" }}

$secPw = ConvertTo-SecureString '{pw_esc}' -AsPlainText -Force
$cred = New-Object System.Management.Automation.PSCredential("{netbios}\\Administrator", $secPw)
$ErrorActionPreference = "Stop"
Add-Computer -DomainName "{domain}" -Credential $cred -Force -Verbose
"JOINED_$(Get-Date -Format 's')" | Out-File "C:\\client_join_done.txt" -Encoding ascii
Stop-Transcript
shutdown.exe /r /t 3 /f
"""


def render_verify_client_ps1(domain: str, dc_fqdn: str, dc_ip: str) -> str:
    return f"""$ErrorActionPreference = "Continue"
Start-Transcript -Path "C:\\client_verify.log" -Force
$cs = Get-WmiObject Win32_ComputerSystem
Write-Host "Name=$($cs.Name) Domain=$($cs.Domain) PartOfDomain=$($cs.PartOfDomain)"
& nltest /sc_verify:{domain}
& nslookup {dc_fqdn} {dc_ip}
& ping -n 2 {dc_ip}
& ping -n 2 {dc_fqdn}
Stop-Transcript
"""


def render_verify_dc_post_ps1(domain: str) -> str:
    return f"""$ErrorActionPreference = "Continue"
Start-Transcript -Path "C:\\dc01_post_join_verify.log" -Force
Import-Module ActiveDirectory
Import-Module DnsServer
Get-ADComputer -Filter * -Properties OperatingSystem, IPv4Address, Enabled | Select-Object Name, DNSHostName, OperatingSystem, IPv4Address, Enabled | Format-Table -AutoSize
Get-DnsServerResourceRecord -ZoneName "{domain}" -RRType "A" | Select-Object HostName, @{{N="IPv4Address";E={{$_.RecordData.IPv4Address}}}} | Format-Table -AutoSize
Stop-Transcript
"""


def render_demote_dc_ps1(password: str) -> str:
    pw_esc = password.replace("'", "''")
    return f"""$ErrorActionPreference = "Stop"
Start-Transcript -Path "C:\\dc01_demote.log" -Force
Import-Module ADDSDeployment
$pw = ConvertTo-SecureString '{pw_esc}' -AsPlainText -Force
$cs = Get-WmiObject Win32_ComputerSystem
if ($cs.DomainRole -ge 4) {{
    Uninstall-ADDSDomainController `
        -DemoteOperationMasterRole:$true `
        -RemoveApplicationPartitions:$true `
        -LastDomainControllerInDomain:$true `
        -LocalAdministratorPassword $pw `
        -NoRebootOnCompletion:$true `
        -Force:$true
}}
"DEMOTED_$(Get-Date -Format 's')" | Out-File "C:\\dc01_demote_done.txt" -Encoding ascii
Stop-Transcript
shutdown.exe /r /t 3 /f
"""


def render_unjoin_client_ps1(admin_user: str, admin_pw: str) -> str:
    u_esc = admin_user.replace("'", "''")
    pw_esc = admin_pw.replace("'", "''")
    return f"""$ErrorActionPreference = "Continue"
Start-Transcript -Path "C:\\client_unjoin.log" -Force
$cs = Get-WmiObject Win32_ComputerSystem
if ($cs.PartOfDomain) {{
    $sec = ConvertTo-SecureString '{pw_esc}' -AsPlainText -Force
    $cred = New-Object System.Management.Automation.PSCredential("{u_esc}", $sec)
    Remove-Computer -UnjoinDomainCredential $cred -WorkgroupName "WORKGROUP" -Force -ErrorAction SilentlyContinue
}}
Stop-Transcript
shutdown.exe /r /t 3 /f
"""


def render_audit_repair_dc_ps1(ip: str, gateway: str, domain: str, netbios: str, password: str) -> str:
    """Kiểm tra toàn diện cấu hình AD/DNS/Mạng/Internet (NCSI) trên DC01 và tự động sửa mọi thiết lập sai."""
    pw_esc = password.replace("'", "''")
    octets = ip.split(".")
    rev_net = f"{octets[0]}.{octets[1]}.{octets[2]}.0/24"
    rev_zone = f"{octets[2]}.{octets[1]}.{octets[0]}.in-addr.arpa"
    dc_ptr = octets[3]
    return f"""$ErrorActionPreference = "Continue"
Start-Transcript -Path "C:\\dc01_audit_repair.log" -Force
Import-Module ActiveDirectory
Import-Module DnsServer

Write-Host "=== [AUDIT & AUTO-REPAIR DC01] ==="
$nic = Get-NetAdapter | Where-Object {{ $_.Status -eq "Up" }} | Select-Object -First 1
if (-not $nic) {{
    $nic = Get-NetAdapter | Where-Object {{ $_.Name -notlike "*Loopback*" }} | Select-Object -First 1
    if ($nic -and $nic.Status -eq "Disabled") {{
        Enable-NetAdapter -Name $nic.Name -Confirm:$false -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 3
        Write-Host "[ĐÃ SỬA] Card mạng $($nic.Name) trên DC01 bị Disable -> Đã bật lại"
    }}
}}

# 1. Kiem tra & sua IP / Subnet / Gateway
$ipObj = Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1
$rt = Get-NetRoute -InterfaceIndex $nic.ifIndex -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue | Select-Object -First 1
$dhcp = (Get-NetIPInterface -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).Dhcp
if ($dhcp -eq "Enabled" -or -not $ipObj -or $ipObj.IPAddress -ne "{ip}" -or $ipObj.PrefixLength -ne 24 -or -not $rt -or $rt.NextHop -ne "{gateway}") {{
    Write-Host "[ĐÃ SỬA] IP/Gateway trên $($nic.Name) bị sai (IP=$($ipObj.IPAddress), DHCP=$dhcp, GW=$($rt.NextHop)) -> Đặt lại {ip}/24 GW {gateway}"
    & netsh interface ip set address name="$($nic.Name)" static {ip} 255.255.255.0 {gateway}
}} else {{
    Write-Host "[ĐẠT] IP tĩnh DC01: {ip}/24, Gateway: {gateway}"
}}

# 2. Kiem tra & sua DNS NIC cua DC ({ip} chinh + 127.0.0.1 phu, xoa ::1 IPv6 tranh NCSI bao No Internet)
$dnsAddrs = @((Get-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4).ServerAddresses)
$dnsV6 = @((Get-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv6 -ErrorAction SilentlyContinue).ServerAddresses)
if ($dnsAddrs.Count -eq 0 -or $dnsAddrs[0] -ne "{ip}" -or ($dnsV6 -contains "::1")) {{
    & netsh interface ip set dns name="$($nic.Name)" static {ip} | Out-Null
    & netsh interface ip add dns name="$($nic.Name)" 127.0.0.1 index=2 | Out-Null
    & netsh interface ipv6 set dnsservers "$($nic.Name)" dhcp 2>$null | Out-Null
    Write-Host "[ĐÃ SỬA] Chuẩn hóa DNS NIC DC01 ({ip}, 127.0.0.1) & xóa ::1 gây lỗi trạng thái mạng"
}} else {{
    Write-Host "[ĐẠT] DNS NIC trên DC01: $($dnsAddrs -join ', ')"
}}

# 3. Kiem tra & tat Firewall neu dang bat
$fwOut = (& netsh advfirewall show allprofiles state | Out-String)
if ($fwOut -match "State\\s+ON") {{
    & netsh advfirewall set allprofiles state off | Out-Null
    Write-Host "[ĐÃ SỬA] Windows Firewall đang BẬT -> Đã TẮT tất cả profiles"
}} else {{
    Write-Host "[ĐẠT] Windows Firewall đang TẮT"
}}

# 4. Kiem tra NLA Profile (tranh bi ket Public)
$prof = Get-NetConnectionProfile -InterfaceIndex $nic.ifIndex -ErrorAction SilentlyContinue
if ($prof -and $prof.NetworkCategory -eq "Public") {{
    Set-NetConnectionProfile -InterfaceIndex $nic.ifIndex -NetworkCategory Private -ErrorAction SilentlyContinue
    Write-Host "[ĐÃ SỬA] Network Profile bị Public -> Đổi sang Private"
}}

# 5. Kiem tra & bat lai cac dich vu cot loi AD/DNS/Time
foreach ($svcName in @("NTDS","DNS","Netlogon","Kdc","DFSR","ADWS","W32Time","LanmanServer")) {{
    $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
    if ($svc) {{
        $startMode = (Get-WmiObject Win32_Service -Filter "Name='$svcName'").StartMode
        if ($svc.Status -ne "Running" -or $startMode -ne "Auto") {{
            Set-Service -Name $svcName -StartupType Automatic -ErrorAction SilentlyContinue
            Start-Service -Name $svcName -ErrorAction SilentlyContinue
            Write-Host "[ĐÃ SỬA] Dịch vụ $svcName ($($svc.Status)/$startMode) -> Đã bật Automatic & Running"
        }} else {{
            Write-Host "[ĐẠT] Dịch vụ $svcName đang Running"
        }}
    }}
}}

# 6. Chinh sach mat khau, mo khoa tai khoan & dong bo mat khau {password} + DSRM
$pol = Get-ADDefaultDomainPasswordPolicy -Identity "{domain}"
if ($pol.ComplexityEnabled -or $pol.MinPasswordLength -gt 4 -or $pol.MinPasswordAge.TotalDays -gt 0) {{
    Set-ADDefaultDomainPasswordPolicy -Identity "{domain}" -ComplexityEnabled $false -MinPasswordLength 4 -MinPasswordAge (New-TimeSpan -Days 0)
    Write-Host "[ĐÃ SỬA] Nới chính sách mật khẩu Domain để dùng mật khẩu {password}"
}} else {{
    Write-Host "[ĐẠT] Chính sách mật khẩu Domain phù hợp"
}}

$newPw = ConvertTo-SecureString '{pw_esc}' -AsPlainText -Force
foreach ($acc in @("Administrator", "user01")) {{
    $adU = Get-ADUser -Filter "SamAccountName -eq '$acc'" -Properties LockedOut, Enabled, PasswordNeverExpires -ErrorAction SilentlyContinue
    if (-not $adU -and $acc -eq "user01") {{
        New-ADUser -Name "User 01" -SamAccountName "user01" -UserPrincipalName "user01@{domain}" -AccountPassword $newPw -Enabled $true -PasswordNeverExpires $true
        Write-Host "[ĐÃ SỬA] Tạo lại tài khoản mẫu {netbios}\\user01"
    }} else {{
        if ($adU.LockedOut) {{ Unlock-ADAccount -Identity $acc; Write-Host "[ĐÃ SỬA] Mở khóa tài khoản {netbios}\\$acc" }}
        Set-ADAccountPassword -Identity $acc -Reset -NewPassword $newPw
        Set-ADUser -Identity $acc -Enabled $true -PasswordNeverExpires $true
    }}
}}
& ntdsutil.exe "set dsrm password" "sync from domain account Administrator" q q 2>&1 | Out-Null
$wlPath = "HKLM:\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Winlogon"
if (Get-ItemProperty -Path $wlPath -Name "DefaultPassword" -ErrorAction SilentlyContinue) {{
    Set-ItemProperty -Path $wlPath -Name "DefaultPassword" -Value '{pw_esc}'
}}
Write-Host "[ĐẠT] Đã đồng bộ mật khẩu {netbios}\\Administrator, {netbios}\\user01 & DSRM"

# 7. DNS Forwarders, Reverse Lookup Zone & Share SYSVOL/NETLOGON
$fwds = @((Get-DnsServerForwarder).IPAddress | ForEach-Object {{ $_.IPAddressToString }})
foreach ($fIp in @("{gateway}", "8.8.8.8")) {{
    if ($fwds -notcontains $fIp) {{
        Add-DnsServerForwarder -IPAddress $fIp -ErrorAction SilentlyContinue
        Write-Host "[ĐÃ SỬA] Thêm DNS Forwarder $fIp"
    }}
}}
if (-not (Get-DnsServerZone -Name "{rev_zone}" -ErrorAction SilentlyContinue)) {{
    Add-DnsServerPrimaryZone -NetworkID "{rev_net}" -ReplicationScope "Domain" -ErrorAction SilentlyContinue
    Write-Host "[ĐÃ SỬA] Tạo Reverse DNS Zone {rev_zone}"
}}
Add-DnsServerResourceRecordPtr -Name "{dc_ptr}" -ZoneName "{rev_zone}" -PtrDomainName "dc01.{domain}" -ErrorAction SilentlyContinue

$shares = (& net share | Out-String)
if ($shares -notmatch "SYSVOL" -or $shares -notmatch "NETLOGON") {{
    Restart-Service Netlogon, DFSR -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 3
    Write-Host "[ĐÃ SỬA] Thiếu share SYSVOL/NETLOGON -> Đã khởi động lại Netlogon & DFSR"
}} else {{
    Write-Host "[ĐẠT] Share SYSVOL & NETLOGON sẵn sàng"
}}
& ipconfig /flushdns | Out-Null
& ipconfig /registerdns | Out-Null
& nltest /dsregdns | Out-Null

# 8. Kiem tra ket noi Internet NAT & NCSI tren DC01
$ncsiReg = "HKLM:\\SYSTEM\\CurrentControlSet\\Services\\NlaSvc\\Parameters\\Internet"
if (Test-Path $ncsiReg) {{
    Set-ItemProperty -Path $ncsiReg -Name "EnableActiveProbing" -Type DWord -Value 1 -ErrorAction SilentlyContinue
}}
$profNow = Get-NetConnectionProfile -InterfaceIndex $nic.ifIndex -ErrorAction SilentlyContinue
if ($profNow -and $profNow.IPv4Connectivity -ne "Internet") {{
    Restart-NetAdapter -Name $nic.Name -Confirm:$false -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 6
    $profNow = Get-NetConnectionProfile -InterfaceIndex $nic.ifIndex -ErrorAction SilentlyContinue
    Write-Host "[ĐÃ SỬA] Làm mới card mạng & NCSI trên DC01 -> Trạng thái: $($profNow.IPv4Connectivity)"
}} else {{
    Write-Host "[ĐẠT] Trạng thái mạng DC01: $($profNow.IPv4Connectivity)"
}}
$natOk = Test-Connection -ComputerName "{gateway}" -Count 1 -Quiet -ErrorAction SilentlyContinue
$inetOk = Test-Connection -ComputerName "8.8.8.8" -Count 1 -Quiet -ErrorAction SilentlyContinue
if ($natOk -and $inetOk) {{
    Write-Host "[ĐẠT] Kết nối NAT Gateway ({gateway}) & Internet (8.8.8.8) thông suốt"
}} else {{
    Write-Host "[CẢNH BÁO] Kết nối ngoài DC01 chưa thông (NAT=$natOk, Inet=$inetOk) - hãy kiểm tra VMware NAT Service / mạng máy gốc"
}}
Stop-Transcript
"""


def render_audit_repair_client_ps1(client_ip: str, gateway: str, dc_ip: str, domain: str, netbios: str, password: str) -> str:
    """Kiểm tra toàn diện 8 hạng mục trên Client (tương thích Win 7 PS 2.0 & Win 10 PS 5.1) và tự sửa mọi sai sót."""
    pw_esc = password.replace("'", "''")
    return f"""$ErrorActionPreference = "Continue"
Start-Transcript -Path "C:\\client_audit_repair.log" -Force
Write-Host "=== [AUDIT & AUTO-REPAIR CLIENT] ==="
Remove-Item "C:\\client_needs_reboot.flag" -Force -ErrorAction SilentlyContinue

$cs = Get-WmiObject Win32_ComputerSystem
$os = Get-WmiObject Win32_OperatingSystem
$fallbackName = if ($os.Version -like "6.1*") {{ "WIN7-PC01" }} else {{ "WIN10-PC01" }}

# 1. Kiem tra trung ten voi DC01
if ($cs.Name -eq "DC01") {{
    Write-Host "[ĐÃ SỬA] Tên máy Client bị trùng DC01 -> Đổi sang $fallbackName"
    Rename-Computer -NewName $fallbackName -Force -ErrorAction SilentlyContinue
    "REBOOT" | Out-File "C:\\client_needs_reboot.flag" -Encoding ascii
}}

# 2. Kiem tra IP tĩnh, Subnet, Gateway & DNS tro ve DC01
$nicWmi = Get-WmiObject Win32_NetworkAdapter | Where-Object {{ $_.NetConnectionID -and $_.PhysicalAdapter -eq $true }} | Select-Object -First 1
if (-not $nicWmi) {{ $nicWmi = Get-WmiObject Win32_NetworkAdapter | Where-Object {{ $_.NetConnectionID }} | Select-Object -First 1 }}
if ($nicWmi -and $nicWmi.NetEnabled -eq $false) {{
    & netsh interface set interface name="$($nicWmi.NetConnectionID)" admin=enabled 2>$null | Out-Null
    Start-Sleep -Seconds 3
    Write-Host "[ĐÃ SỬA] Card mạng $($nicWmi.NetConnectionID) trên Client bị Disable -> Đã bật lại"
}}
if ($nicWmi) {{
    $ifName = $nicWmi.NetConnectionID
    $cfg = Get-WmiObject Win32_NetworkAdapterConfiguration -Filter "Index=$($nicWmi.DeviceID)"
    $curIp = if ($cfg.IPAddress) {{ $cfg.IPAddress[0] }} else {{ "" }}
    $curGw = if ($cfg.DefaultIPGateway) {{ $cfg.DefaultIPGateway[0] }} else {{ "" }}
    $curDns = if ($cfg.DNSServerSearchOrder) {{ $cfg.DNSServerSearchOrder -join "," }} else {{ "" }}

    if ($cfg.DHCPEnabled -or $curIp -ne "{client_ip}" -or $curGw -ne "{gateway}") {{
        & netsh interface ip set address name="$ifName" static {client_ip} 255.255.255.0 {gateway}
        Write-Host "[ĐÃ SỬA] IP/Gateway Client bị sai (DHCP=$($cfg.DHCPEnabled), IP=$curIp, GW=$curGw) -> Đặt lại {client_ip}/24 GW {gateway}"
    }} else {{
        Write-Host "[ĐẠT] IP tĩnh Client: {client_ip}/24, Gateway: {gateway}"
    }}

    if ($curDns -ne "{dc_ip}") {{
        & netsh interface ip set dns name="$ifName" static {dc_ip}
        & netsh interface ipv6 set dnsservers "$ifName" dhcp 2>$null | Out-Null
        & ipconfig /flushdns | Out-Null
        Write-Host "[ĐÃ SỬA] DNS Client bị sai ($curDns) -> Đặt lại trỏ về DC {dc_ip}"
    }} else {{
        & netsh interface ipv6 set dnsservers "$ifName" dhcp 2>$null | Out-Null
        Write-Host "[ĐẠT] DNS Client trỏ đúng DC {dc_ip}"
    }}
}}

# 2b. Bat NCSI Active Probing & lam moi card mang neu Windows dang bao No Internet / NoTraffic
$ncsiReg = "HKLM:\\SYSTEM\\CurrentControlSet\\Services\\NlaSvc\\Parameters\\Internet"
if (Test-Path $ncsiReg) {{
    Set-ItemProperty -Path $ncsiReg -Name "EnableActiveProbing" -Type DWord -Value 1 -ErrorAction SilentlyContinue
}}
if ($ifName -and (Get-Command Get-NetConnectionProfile -ErrorAction SilentlyContinue)) {{
    $cProf = Get-NetConnectionProfile -InterfaceAlias $ifName -ErrorAction SilentlyContinue
    if ($cProf -and $cProf.IPv4Connectivity -ne "Internet") {{
        & netsh interface set interface name="$ifName" admin=disabled 2>$null | Out-Null
        Start-Sleep -Seconds 2
        & netsh interface set interface name="$ifName" admin=enabled 2>$null | Out-Null
        Start-Sleep -Seconds 6
        $cProf = Get-NetConnectionProfile -InterfaceAlias $ifName -ErrorAction SilentlyContinue
        Write-Host "[ĐÃ SỬA] Làm mới card mạng Client -> Trạng thái mạng: $($cProf.IPv4Connectivity)"
    }} else {{
        Write-Host "[ĐẠT] Trạng thái mạng Client: $($cProf.IPv4Connectivity)"
    }}
}}

# 3. Kiem tra Firewall
$fwOut = (& netsh advfirewall show allprofiles state | Out-String)
if ($fwOut -match "State\\s+ON") {{
    & netsh advfirewall set allprofiles state off | Out-Null
    Write-Host "[ĐÃ SỬA] Firewall trên Client đang BẬT -> Đã TẮT tất cả profiles"
}} else {{
    Write-Host "[ĐẠT] Firewall trên Client đang TẮT"
}}

# 4. Dong bo tai khoan & mat khau local
& secedit /export /cfg C:\\sec_tmp.inf | Out-Null
(Get-Content C:\\sec_tmp.inf) -replace 'PasswordComplexity = 1','PasswordComplexity = 0' -replace 'MinimumPasswordLength = \\d+','MinimumPasswordLength = 4' | Set-Content C:\\sec_tmp.inf
& secedit /configure /db C:\\Windows\\security\\local.sdb /cfg C:\\sec_tmp.inf /areas SECURITYPOLICY | Out-Null
Remove-Item C:\\sec_tmp.inf -Force -ErrorAction SilentlyContinue
& net.exe user Admin '{pw_esc}' /active:yes /expires:never 2>$null | Out-Null
& net.exe user Administrator '{pw_esc}' 2>$null | Out-Null
$wlPath = "HKLM:\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Winlogon"
if (Get-ItemProperty -Path $wlPath -Name "DefaultPassword" -ErrorAction SilentlyContinue) {{
    Set-ItemProperty -Path $wlPath -Name "DefaultPassword" -Value '{pw_esc}'
}}

# 5. Dong bo thoi gian voi DC (tranh loi Kerberos Clock Skew > 5 phut)
Start-Service W32Time -ErrorAction SilentlyContinue
& w32tm /config /syncfromflags:domhier /update 2>$null | Out-Null
& w32tm /resync /force 2>$null | Out-Null
& net time "\\\\{dc_ip}" /set /y 2>$null | Out-Null
Write-Host "[ĐẠT] Đã đồng bộ giờ hệ thống với DC {dc_ip}"

# 6. Kiem tra Domain Trust & Tu sua neu bi gay Secure Channel hoac Join sai Domain
$secPw = ConvertTo-SecureString '{pw_esc}' -AsPlainText -Force
$cred = New-Object System.Management.Automation.PSCredential("{netbios}\\Administrator", $secPw)
$cs = Get-WmiObject Win32_ComputerSystem
if ($cs.PartOfDomain -and $cs.Domain -eq "{domain}") {{
    $nlOut = (& nltest /sc_verify:{domain} 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0 -or $nlOut -notmatch "NERR_Success") {{
        Write-Host "[ĐÃ SỬA] Domain Trust bị gãy -> Đang tự sửa Secure Channel..."
        $repaired = $false
        if (Get-Command Test-ComputerSecureChannel -ErrorAction SilentlyContinue) {{
            try {{
                $repaired = Test-ComputerSecureChannel -Repair -Credential $cred -ErrorAction SilentlyContinue
            }} catch {{}}
        }}
        if (-not $repaired) {{
            Add-Computer -DomainName "{domain}" -Credential $cred -Force -ErrorAction SilentlyContinue
            "REBOOT" | Out-File "C:\\client_needs_reboot.flag" -Encoding ascii
        }}
    }} else {{
        Write-Host "[ĐẠT] Domain Trust ({domain}) hoạt động bình thường (NERR_Success)"
    }}
    & ipconfig /registerdns | Out-Null
}} elseif ($cs.PartOfDomain -and $cs.Domain -ne "{domain}") {{
    Write-Host "[ĐÃ SỬA] Client đang join sai domain '$($cs.Domain)' -> Gỡ ra để join lại '{domain}'"
    Remove-Computer -UnjoinDomainCredential $cred -WorkgroupName "WORKGROUP" -Force -ErrorAction SilentlyContinue
    Add-Computer -DomainName "{domain}" -Credential $cred -Force -ErrorAction SilentlyContinue
    "REBOOT" | Out-File "C:\\client_needs_reboot.flag" -Encoding ascii
}} else {{
    Write-Host "[ĐÃ SỬA] Client chưa join domain -> Đang tiến hành join vào '{domain}'"
    Add-Computer -DomainName "{domain}" -Credential $cred -Force
    "REBOOT" | Out-File "C:\\client_needs_reboot.flag" -Encoding ascii
}}

Stop-Transcript
if (Test-Path "C:\\client_needs_reboot.flag") {{
    shutdown.exe /r /t 3 /f
}}
"""


# ============================================================================
# Luồng xử lý chính (Có sẵn VM vs Tạo mới VM + State Machine)
# ============================================================================

def _parse_kv(text: str) -> dict[str, str]:
    res: dict[str, str] = {}
    for line in text.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            res[k.strip()] = v.strip()
    return res


def _resolve_existing_credentials(vmrun: str, vmx_path: str, role_label: str, candidates: list[tuple[str, str]]) -> tuple[str, str]:
    for user, pw in candidates:
        if test_guest_login(vmrun, vmx_path, user, pw, timeout=12):
            return user, pw
    print(c_yellow(f"\n[Cần đăng nhập] Không tự động đăng nhập được vào máy {role_label}."))
    while True:
        user = input(f"  Nhập username quản trị của {role_label} (vd: Administrator hoặc Admin): ").strip()
        pw = input(f"  Nhập password hiện tại của {role_label}: ")
        if user and test_guest_login(vmrun, vmx_path, user, pw, timeout=12):
            return user, pw
        print(c_red("  ✗ Sai tài khoản/mật khẩu hoặc VMware Tools chưa sẵn sàng. Thử lại..."))


def _ensure_nat_and_start(vmrun: str, vm: VmInfo, gui: bool) -> None:
    cfg = _parse_vmx(vm.vmx_path)
    vmx_net_bad = (
        vm.net_type.lower() != "nat"
        or cfg.get("ethernet0.present", "").lower() != "true"
        or cfg.get("ethernet0.startConnected", "").lower() != "true"
    )
    if vm.is_running and vmx_net_bad:
        print(f"  {c_yellow('•')} Máy '{vm.display_name}' bị sai cấu hình card mạng VMX, tạm tắt để tự sửa sang NAT (VMnet8)...")
        stop_vm(vmrun, vm.vmx_path, hard=False)
    if not vm.is_running or os.path.normcase(os.path.abspath(vm.vmx_path)) not in list_running_vmx(vmrun):
        fixes = repair_vmx_file(vm.vmx_path)
        for fx in fixes:
            print(f"  {c_green('[Tự sửa VMX]')} {vm.display_name}: {fx}")
    start_vm(vmrun, vm.vmx_path, gui=gui)
    # Đảm bảo card ethernet0 được cắm kết nối lúc runtime
    subprocess.run([vmrun, "-T", "ws", "connectNamedDevice", vm.vmx_path, "ethernet0"], capture_output=True, text=True, timeout=15)


def _print_vm_table(vm_list: list[VmInfo], highlight_2012: bool = True) -> None:
    print(c_dim("┌─────┬──────────────────────┬────────────────────┬─────────┬────────────┐"))
    print(c_dim("│") + " STT " + c_dim("│") + " Tên Máy Ảo           " + c_dim("│") + " Hệ điều hành (VMX) " + c_dim("│") + " Mạng    " + c_dim("│") + " Trạng thái " + c_dim("│"))
    print(c_dim("├─────┼──────────────────────┼────────────────────┼─────────┼────────────┤"))
    for idx, vm in enumerate(vm_list, 1):
        status = c_green("Đang chạy ") if vm.is_running else c_dim("Đang tắt  ")
        tag = " *" if (highlight_2012 and vm.is_server_2012r2_guess) else ""
        name_col = (vm.display_name + tag)[:20].ljust(20)
        os_col = vm.guest_os[:18].ljust(18)
        net_col = vm.net_type[:7].ljust(7)
        print(f"{c_dim('│')} [{c_cyan(str(idx))}] {c_dim('│')} {name_col} {c_dim('│')} {os_col} {c_dim('│')} {net_col} {c_dim('│')} {status} {c_dim('│')}")
        print(f"      {c_dim('↳ ' + vm.vmx_path)}")
    print(c_dim("└─────┴──────────────────────┴────────────────────┴─────────┴────────────┘"))


def _create_client_vm_from_iso(
    vdiskmanager: str,
    nat: NatConfig,
    alloc: dict,
    initial_iso_dir: str | None = None,
) -> tuple[str, str, str, str]:
    """Mở chọn file ISO Client (Win 10 Pro / Win 7 Pro), tạo ổ đĩa VMDK, unattend ISO & file .vmx."""
    print(c_cyan("Đang mở thư mục để bạn chọn file ISO MÁY KẾT NỐI (Windows 10 Pro hoặc Windows 7 Pro)..."))
    client_iso = pick_iso_file("Chọn file ISO cho Máy Kết Nối (Windows 10 / Windows 7)", initial_dir=initial_iso_dir)
    if not client_iso:
        print(c_red("✗ [HỦY TIẾN TRÌNH] Bạn chưa chọn file ISO máy kết nối."))
        sys.exit(1)

    print(f"  Đang kiểm tra ảnh đĩa trong ISO: {Path(client_iso).name} ...")
    cli_images = inspect_windows_iso(client_iso)
    detected_client = detect_client_image(cli_images)
    if not detected_client:
        found = ", ".join(im.name for im in cli_images) or "Không tìm thấy install.wim/esd"
        print(c_red(f"\n✗ [HỦY TIẾN TRÌNH] ISO '{Path(client_iso).name}' không có bản Windows 10 Pro hoặc Windows 7 Pro!"))
        print(c_red(f"  Các bản tìm thấy: {found}"))
        sys.exit(1)

    client_os_type, cli_img = detected_client
    cli_arch = "x86" if cli_img.arch == "0" else "amd64"
    if client_os_type == "win10pro":
        client_folder, client_host, client_display = "Win10Pro", "WIN10-PC01", "Client_Win10Pro"
        client_guest_os = "windows9-64" if cli_arch == "amd64" else "windows9"
        print(f"  {c_green('✓')} Phát hiện Windows 10 -> Tự động cài bản: {c_bold(cli_img.name)}\n")
    else:
        client_folder, client_host, client_display = "Win7Pro", "WIN7-PC01", "Client_Win7Pro"
        client_guest_os = "windows7-64" if cli_arch == "amd64" else "windows7"
        print(f"  {c_green('✓')} Phát hiện Windows 7 -> Tự động cài bản: {c_bold(cli_img.name)}\n")

    tools_iso, win7_hotfix_iso = find_tools_isos()
    base_dir = Path(alloc["vm_base_dir"])
    cli_dir = base_dir / client_folder
    # Tránh ghi đè nếu đã tồn tại VM khác trùng thư mục
    if (cli_dir / f"{client_folder}.vmx").is_file():
        suffix = datetime.now().strftime("%H%M%S")
        client_folder = f"{client_folder}_{suffix}"
        cli_dir = base_dir / client_folder
    cli_vmx = cli_dir / f"{client_folder}.vmx"
    cli_unattend = cli_dir / "unattend_client.iso"

    create_vmdk(vdiskmanager, cli_dir / "disk.vmdk", alloc["client_disk_gb"])
    print(f"  {c_green('✓')} Đã tạo {cli_dir / 'disk.vmdk'} ({alloc['client_disk_gb']} GB thin)")

    build_unattend_iso(
        base_dir / f"_stage_{client_folder}",
        cli_unattend,
        render_client_unattend(client_os_type, cli_img.name, DEFAULT_PASSWORD, client_host, cli_arch),
        POSTINSTALL_CMD,
        render_postinstall_ps1(nat.client_ip, nat.gateway_ip, nat.server_ip, "CLIENT_OK"),
        tools_iso=tools_iso,
        hotfix_iso=win7_hotfix_iso if client_os_type == "win7pro" else None,
    )
    print(f"  {c_green('✓')} Đã tạo {cli_unattend.name}")

    write_vmx_file(cli_vmx, client_display, client_guest_os, alloc["client_ram_mb"], alloc["vcpus"], client_iso, str(cli_unattend))
    return str(cli_vmx), client_host, client_os_type, client_iso


def _new_client_for_existing_server_flow(
    vmrun: str,
    vdiskmanager: str,
    nat: NatConfig,
    server_vm: VmInfo,
    gui: bool,
) -> dict:
    """Tạo mới máy Client từ file ISO khi người dùng mới chỉ có máy Server 2012 R2."""
    host = inspect_host_resources()
    alloc = recommend_vm_allocation(host)
    print_step("Phân bổ tài nguyên tự động để tạo mới máy kết nối (Client)")
    print(f"  • RAM máy thật   : {c_bold(str(host.ram_gb) + ' GB')} | CPU logic: {c_bold(str(host.cpu_cores) + ' luồng')}")
    print(f"  {c_green('✓')} Thư mục lưu Client : {c_bold(alloc['vm_base_dir'])} (còn trống {alloc['drive_free_gb']:.1f} GB)")
    print(f"  {c_green('✓')} Tài nguyên Client  : {alloc['client_ram_mb']} MB RAM | {alloc['vcpus']} vCPU | Đĩa {alloc['client_disk_gb']} GB\n")

    domain_fqdn, netbios = prompt_domain_name()
    cli_vmx, client_host, client_os_type, client_iso = _create_client_vm_from_iso(vdiskmanager, nat, alloc)

    print(f"\n  • Khởi động máy Server sẵn có ({server_vm.display_name}) & máy Client vừa tạo...")
    _ensure_nat_and_start(vmrun, server_vm, gui)
    start_vm(vmrun, cli_vmx, gui=gui)
    print(c_yellow("\n⚠ Đã bật máy Client để cài Windows tự động (6–12 phút). Vui lòng KHÔNG đụng vào 2 máy ảo!\n"))

    return {
        "mode": "create_client",
        "phase": "WAITING_CLIENT_OS_INSTALL",
        "server_vmx": server_vm.vmx_path,
        "client_vmx": cli_vmx,
        "server_name": server_vm.display_name,
        "client_name": client_host,
        "client_os_type": client_os_type,
        "client_iso": client_iso,
        "server_user": "Administrator",
        "server_pass": DEFAULT_PASSWORD,
        "client_user": "Admin",
        "client_pass": DEFAULT_PASSWORD,
        "domain": domain_fqdn,
        "netbios": netbios,
        "password": DEFAULT_PASSWORD,
        "server_ip": nat.server_ip,
        "client_ip": nat.client_ip,
        "gateway_ip": nat.gateway_ip,
        "gui": gui,
    }


def setup_existing_vms_flow(vmrun: str, vdiskmanager: str, vms: list[VmInfo], nat: NatConfig, gui: bool) -> dict:
    print_step(f"Phát hiện {len(vms)} máy ảo có sẵn trên máy")
    _print_vm_table(vms)
    print(c_dim("  (* Ghi chú: dấu '*' là máy ảo nhận diện thuộc dòng Windows Server 2012 R2)\n"))

    server_candidates = [vm for vm in vms if vm.is_server_2012r2_guess]
    if not server_candidates:
        print(c_red("✗ [HỦY TIẾN TRÌNH] Không tìm thấy máy ảo Windows Server 2012 R2 nào!"))
        print(c_red("  Theo quy định, máy Server mặc định bắt buộc phải là Windows Server 2012 R2."))
        sys.exit(1)

    if len(server_candidates) == 1:
        server_vm = server_candidates[0]
        print(f"  {c_green('✓')} Máy Server mặc định (Windows Server 2012 R2): {c_bold(server_vm.display_name)}")
    else:
        print(c_cyan("Có nhiều máy ảo Windows Server 2012 R2. Hãy bấm số để chọn máy làm Domain Controller:"))
        _print_vm_table(server_candidates, highlight_2012=False)
        sel = prompt_number_choice(c_bold("Chọn số máy Server (nhập 0 để hủy): "), set(range(1, len(server_candidates) + 1)))
        if sel is None:
            print(c_yellow("Đã hủy theo lựa chọn của bạn."))
            sys.exit(0)
        server_vm = server_candidates[sel - 1]

    client_candidates = [vm for vm in vms if os.path.normcase(vm.vmx_path) != os.path.normcase(server_vm.vmx_path)]
    if not client_candidates:
        print(c_yellow(f"\nℹ Đã có máy Server '{server_vm.display_name}' (Windows Server 2012 R2) nhưng chưa có máy kết nối (Client)!"))
        print(c_cyan("  → Tool sẽ tự động mở chọn file ISO để tạo mới máy kết nối ngay sau đây...\n"))
        return _new_client_for_existing_server_flow(vmrun, vdiskmanager, nat, server_vm, gui)

    print(c_cyan("\nHãy bấm số để chọn máy ảo dùng làm MÁY KẾT NỐI VÔ (Client join Domain):"))
    _print_vm_table(client_candidates, highlight_2012=False)
    create_opt = len(client_candidates) + 1
    print(f"  [{c_cyan(str(create_opt))}] {c_bold('Tạo mới 1 máy kết nối (Client) từ file ISO (Win 10 Pro / Win 7 Pro)')}")
    sel_cli = prompt_number_choice(c_bold("Chọn số máy kết nối vô (nhập 0 để hủy): "), set(range(1, create_opt + 1)))
    if sel_cli is None:
        print(c_yellow("Đã hủy theo lựa chọn của bạn."))
        sys.exit(0)

    if sel_cli == create_opt:
        return _new_client_for_existing_server_flow(vmrun, vdiskmanager, nat, server_vm, gui)

    client_vm = client_candidates[sel_cli - 1]
    print(f"  {c_green('✓')} Đã chọn máy Client: {c_bold(client_vm.display_name)}\n")

    domain_fqdn, netbios = prompt_domain_name()
    return {
        "mode": "existing",
        "phase": "PREPARE_EXISTING",
        "server_vmx": server_vm.vmx_path,
        "client_vmx": client_vm.vmx_path,
        "server_name": server_vm.display_name,
        "client_name": client_vm.display_name,
        "client_os_type": "unknown",
        "server_user": "Administrator",
        "server_pass": DEFAULT_PASSWORD,
        "client_user": "Admin",
        "client_pass": DEFAULT_PASSWORD,
        "domain": domain_fqdn,
        "netbios": netbios,
        "password": DEFAULT_PASSWORD,
        "server_ip": nat.server_ip,
        "client_ip": nat.client_ip,
        "gateway_ip": nat.gateway_ip,
        "gui": gui,
    }


def setup_new_vms_flow(vmrun: str, vdiskmanager: str, nat: NatConfig, gui: bool) -> dict:
    print_step("Không có máy ảo nào -> Tự động kiểm tra cấu hình & Tạo mới 2 máy ảo")
    host = inspect_host_resources()
    alloc = recommend_vm_allocation(host)

    print(f"  • RAM máy thật   : {c_bold(str(host.ram_gb) + ' GB')} | CPU logic: {c_bold(str(host.cpu_cores) + ' luồng')}")
    for drv, tot, free in host.drives:
        print(f"  • Ổ đĩa {drv:<4}     : Tổng {tot:.1f} GB | Còn trống {c_green(f'{free:.1f} GB')}")
    print(f"  {c_green('✓')} Thư mục lưu VM : {c_bold(alloc['vm_base_dir'])}")
    print(f"  {c_green('✓')} Tài nguyên DC01: {alloc['server_ram_mb']} MB RAM | {alloc['vcpus']} vCPU | Đĩa {alloc['server_disk_gb']} GB")
    print(f"  {c_green('✓')} Tài nguyên CLI : {alloc['client_ram_mb']} MB RAM | {alloc['vcpus']} vCPU | Đĩa {alloc['client_disk_gb']} GB")
    print(f"  {c_green('✓')} Mạng VMnet8 NAT: DC01={nat.server_ip} | Client={nat.client_ip} | GW={nat.gateway_ip}\n")

    domain_fqdn, netbios = prompt_domain_name()

    print(c_cyan("[Bước 1/2] Đang mở thư mục để bạn chọn file ISO MÁY SERVER (bắt buộc Windows Server 2012 R2)..."))
    server_iso = pick_iso_file("Chọn file ISO Windows Server 2012 R2 (Bắt buộc)")
    if not server_iso:
        print(c_red("✗ [HỦY TIẾN TRÌNH] Bạn chưa chọn file ISO máy Server."))
        sys.exit(1)

    print(f"  Đang kiểm tra ảnh đĩa trong ISO: {Path(server_iso).name} ...")
    srv_images = inspect_windows_iso(server_iso)
    srv_img = detect_server_2012r2_image(srv_images)
    if not srv_img:
        found = ", ".join(im.name for im in srv_images) or "Không tìm thấy install.wim/esd"
        print(c_red(f"\n✗ [HỦY TIẾN TRÌNH] ISO '{Path(server_iso).name}' KHÔNG phải Windows Server 2012 R2!"))
        print(c_red(f"  Các bản trong ISO: {found}"))
        print(c_red("  Máy Server mặc định bắt buộc phải là Windows Server 2012 R2."))
        sys.exit(1)
    print(f"  {c_green('✓')} Xác nhận Server 2012 R2: {c_bold(srv_img.name)} (Index {srv_img.index})\n")

    print(c_cyan("[Bước 2/2] "), end="")
    cli_vmx, client_host, client_os_type, client_iso = _create_client_vm_from_iso(
        vdiskmanager, nat, alloc, initial_iso_dir=str(Path(server_iso).parent)
    )

    tools_iso, _ = find_tools_isos()
    srv_arch = "x86" if srv_img.arch == "0" else "amd64"
    base_dir = Path(alloc["vm_base_dir"])
    dc_dir = base_dir / "DC01"
    dc_vmx = dc_dir / "DC01.vmx"

    print_step("Đang tạo ổ đĩa ảo VMDK & Unattend ISO cho DC01")
    create_vmdk(vdiskmanager, dc_dir / "disk.vmdk", alloc["server_disk_gb"])
    print(f"  {c_green('✓')} Đã tạo {dc_dir / 'disk.vmdk'}")

    dc_unattend = dc_dir / "unattend_dc01.iso"
    build_unattend_iso(
        base_dir / "_stage_dc01", dc_unattend,
        render_server_unattend(srv_img.name, DEFAULT_PASSWORD, "DC01", srv_arch),
        POSTINSTALL_CMD, render_postinstall_ps1(nat.server_ip, nat.gateway_ip, "127.0.0.1", "DC01_OK"),
        tools_iso=tools_iso,
    )
    print(f"  {c_green('✓')} Đã tạo {dc_unattend.name}")

    write_vmx_file(dc_vmx, "DC01_Win2012R2", "windows8srv-64", alloc["server_ram_mb"], alloc["vcpus"], server_iso, str(dc_unattend))

    start_vm(vmrun, str(dc_vmx), gui=gui)
    start_vm(vmrun, cli_vmx, gui=gui)
    print(c_yellow("\n⚠ Đã khởi động cả 2 máy ảo! Vui lòng đợi hệ thống tự cài Windows (6–12 phút)."))
    print(c_yellow("  TUYỆT ĐỐI KHÔNG ĐỤNG VÀO CHUỘT/BÀN PHÍM HAY TẮT 2 MÁY ẢO NÀY!\n"))

    return {
        "mode": "create",
        "phase": "WAITING_OS_INSTALL",
        "server_vmx": str(dc_vmx),
        "client_vmx": cli_vmx,
        "server_name": "DC01",
        "client_name": client_host,
        "client_os_type": client_os_type,
        "server_iso": server_iso,
        "client_iso": client_iso,
        "server_user": "Administrator",
        "server_pass": DEFAULT_PASSWORD,
        "client_user": "Admin",
        "client_pass": DEFAULT_PASSWORD,
        "domain": domain_fqdn,
        "netbios": netbios,
        "password": DEFAULT_PASSWORD,
        "server_ip": nat.server_ip,
        "client_ip": nat.client_ip,
        "gateway_ip": nat.gateway_ip,
        "gui": gui,
    }


def check_host_vmnet8_health() -> None:
    """Kiểm tra dịch vụ VMware NAT/DHCP, card VMnet8 & kết nối Internet trên máy gốc (Host)."""
    print_step("Kiểm tra mạng VMware NAT (VMnet8) & Dịch vụ trên máy gốc")
    ps = r"""
$nat = Get-Service "VMware NAT Service" -ErrorAction SilentlyContinue
$dhcp = Get-Service "VMnetDHCP" -ErrorAction SilentlyContinue
foreach ($s in @($nat, $dhcp)) {
    if ($s -and $s.Status -ne 'Running') {
        try { Start-Service $s.Name -ErrorAction Stop; Write-Output "FIXED=$($s.Name)" }
        catch { Write-Output "WARN_SVC=$($s.Name):$($s.Status)" }
    } elseif ($s) {
        Write-Output "OK_SVC=$($s.Name)"
    }
}
$vm8 = Get-NetAdapter -Name "*VMnet8*" -ErrorAction SilentlyContinue | Select-Object -First 1
if ($vm8) {
    if ($vm8.Status -ne 'Up') {
        try { Enable-NetAdapter -Name $vm8.Name -Confirm:$false -ErrorAction Stop; Write-Output "FIXED_VM8=$($vm8.Name)" }
        catch { Write-Output "WARN_VM8=$($vm8.Name):$($vm8.Status)" }
    } else {
        Write-Output "OK_VM8=$($vm8.Name)"
    }
}
$inet = Test-Connection -ComputerName "8.8.8.8" -Count 1 -Quiet -ErrorAction SilentlyContinue
Write-Output "HOST_INET=$inet"
"""
    res = _run_ps(ps, timeout=20)
    for line in res.stdout.splitlines():
        line = line.strip()
        if line.startswith("OK_"):
            print(f"  {c_green('[ĐẠT]')} Máy gốc: {line.split('=', 1)[1]} đang hoạt động")
        elif line.startswith("FIXED"):
            print(f"  {c_yellow('[ĐÃ SỬA]')} Máy gốc: Đã tự khởi động lại {line.split('=', 1)[1]}")
        elif line.startswith("WARN_"):
            print(f"  {c_red('[CẢNH BÁO]')} Máy gốc: {line.split('=', 1)[1]} bị tắt (cần quyền Admin để bật lại)")
        elif line == "HOST_INET=True":
            print(f"  {c_green('[ĐẠT]')} Máy gốc đang có Internet ổn định")
        elif line == "HOST_INET=False":
            print(f"  {c_red('[CẢNH BÁO]')} Máy gốc chưa có Internet (8.8.8.8) -> Các máy ảo sẽ không ra ngoài qua NAT được!")


def _run_dc_audit_repair(vmrun: str, state: dict) -> None:
    check_host_vmnet8_health()
    print_step("Kiểm tra & Tự động sửa toàn bộ cấu hình trên Domain Controller (DC01)")
    netbios_adm = f"{state['netbios']}\\Administrator"
    wait_for_tools_running(vmrun, state["server_vmx"], "DC01", probe_user=netbios_adm, probe_pw=state["password"], gui=bool(state.get("gui", False)))
    u, p = _resolve_existing_credentials(
        vmrun, state["server_vmx"], "DC01",
        [(netbios_adm, state["password"]), (state["server_user"], state["server_pass"]), (netbios_adm, "123456a@"), ("Administrator", state["password"])],
    )
    audit_ps1 = WORK_DIR / "audit_repair_dc01.ps1"
    audit_ps1.write_text(
        render_audit_repair_dc_ps1(state["server_ip"], state["gateway_ip"], state["domain"], state["netbios"], state["password"]),
        encoding="utf-8-sig",
    )
    _, log = run_guest_ps1(
        vmrun, state["server_vmx"], u, p,
        audit_ps1, r"C:\audit_repair_dc01.ps1", r"C:\dc01_audit_repair.log", WORK_DIR / "dc01_audit_repair.log", timeout=240,
    )
    for line in log.splitlines():
        if line.startswith("[ĐẠT]"):
            print("  " + c_green(line))
        elif line.startswith("[ĐÃ SỬA]"):
            print("  " + c_yellow(line))
        elif line.startswith("[CẢNH BÁO]"):
            print("  " + c_red(line))
    state["server_user"], state["server_pass"] = netbios_adm, state["password"]


def _run_client_audit_repair(vmrun: str, state: dict) -> None:
    print_step(f"Kiểm tra & Tự động sửa toàn bộ cấu hình trên Client ({state['client_name']})")
    netbios_adm = f"{state['netbios']}\\Administrator"
    gui = bool(state.get("gui", False))
    wait_for_tools_running(vmrun, state["client_vmx"], state["client_name"], probe_user=state["client_user"], probe_pw=state["client_pass"], gui=gui)
    u, p = _resolve_existing_credentials(
        vmrun, state["client_vmx"], state["client_name"],
        [(state["client_user"], state["client_pass"]), ("Admin", state["password"]), (netbios_adm, state["password"]), ("Admin", "123456a@"), ("Administrator", state["password"])],
    )
    audit_ps1 = WORK_DIR / "audit_repair_client.ps1"
    audit_ps1.write_text(
        render_audit_repair_client_ps1(state["client_ip"], state["gateway_ip"], state["server_ip"], state["domain"], state["netbios"], state["password"]),
        encoding="utf-8-sig",
    )
    _, log = run_guest_ps1(
        vmrun, state["client_vmx"], u, p,
        audit_ps1, r"C:\audit_repair_client.ps1", r"C:\client_audit_repair.log", WORK_DIR / "client_audit_repair.log", timeout=240,
    )
    for line in log.splitlines():
        if line.startswith("[ĐẠT]"):
            print("  " + c_green(line))
        elif line.startswith("[ĐÃ SỬA]"):
            print("  " + c_yellow(line))
    state["client_pass"] = state["password"]

    if "REBOOT" in log or "Đang tiến hành join" in log or "Đang tự sửa Secure Channel" in log:
        if probe_guest_file(vmrun, state["client_vmx"], u, state["password"], r"C:\client_needs_reboot.flag", timeout=8):
            print(c_yellow("  • Client đang khởi động lại để áp dụng sửa đổi Domain..."))
            spinner_sleep(20, f"Đang chờ {state['client_name']} khởi động lại")
            wait_for_tools_running(vmrun, state["client_vmx"], state["client_name"], max_wait_sec=360, probe_user=netbios_adm, probe_pw=state["password"], gui=gui)


def run_phase_machine(vmrun: str, state: dict) -> None:
    WORK_DIR.mkdir(parents=True, exist_ok=True)
    srv_vmx, cli_vmx = state["server_vmx"], state["client_vmx"]
    gui = bool(state.get("gui", False))

    while state["phase"] != "COMPLETED":
        phase = state["phase"]
        running = list_running_vmx(vmrun)
        if phase != "PREPARE_EXISTING":
            if os.path.normcase(os.path.abspath(srv_vmx)) not in running:
                print(c_yellow(f"  [Tự sửa lỗi] Máy Server đang tắt, tự động sửa VMX & bật lại: {srv_vmx}"))
                repair_vmx_file(srv_vmx)
                start_vm(vmrun, srv_vmx, gui=gui)
            if os.path.normcase(os.path.abspath(cli_vmx)) not in running:
                print(c_yellow(f"  [Tự sửa lỗi] Máy Client đang tắt, tự động sửa VMX & bật lại: {cli_vmx}"))
                repair_vmx_file(cli_vmx)
                start_vm(vmrun, cli_vmx, gui=gui)

        if phase == "PREPARE_EXISTING":
            print_step("[1/5] Khởi động, Tự kiểm tra VMX & Phát hiện trạng thái Domain 2 máy ảo")
            print(c_yellow("  Nhắc nhở: KHÔNG đụng vào 2 máy ảo trong khi tool thao tác!"))
            all_vms = discover_vms(vmrun)
            srv_info = next((v for v in all_vms if os.path.normcase(v.vmx_path) == os.path.normcase(srv_vmx)), None)
            cli_info = next((v for v in all_vms if os.path.normcase(v.vmx_path) == os.path.normcase(cli_vmx)), None)
            _ensure_nat_and_start(vmrun, srv_info, gui) if srv_info else start_vm(vmrun, srv_vmx, gui=gui)
            _ensure_nat_and_start(vmrun, cli_info, gui) if cli_info else start_vm(vmrun, cli_vmx, gui=gui)

            wait_for_tools_running(vmrun, srv_vmx, "Server", max_wait_sec=300, gui=gui)
            wait_for_tools_running(vmrun, cli_vmx, "Client", max_wait_sec=300, gui=gui)

            pw = state["password"]
            srv_u, srv_p = _resolve_existing_credentials(
                vmrun, srv_vmx, "Server 2012 R2",
                [(f"{state['netbios']}\\Administrator", pw), ("Administrator", pw), ("BkapTech\\Administrator", "123456a@"), ("LAB\\Administrator", "123456a@"), ("Administrator", "123456a@"), ("Administrator", "P@ssw0rd123")],
            )
            cli_u, cli_p = _resolve_existing_credentials(
                vmrun, cli_vmx, "Client",
                [("Admin", pw), ("Administrator", pw), ("Admin", "123456a@"), ("Admin", "P@ssw0rd123"), ("Administrator", "123456a@")],
            )
            state["server_user"], state["server_pass"] = srv_u, srv_p
            state["client_user"], state["client_pass"] = cli_u, cli_p

            inspect_ps1 = WORK_DIR / "inspect_os.ps1"
            inspect_ps1.write_text(render_inspect_os_ps1(), encoding="utf-8-sig")
            run_guest_ps1(vmrun, srv_vmx, srv_u, srv_p, inspect_ps1, r"C:\inspect_os.ps1", r"C:\guest_os_info.txt", WORK_DIR / "srv_os.txt")
            srv_meta = _parse_kv((WORK_DIR / "srv_os.txt").read_text(encoding="utf-8", errors="ignore"))
            print(f"  • OS Server thực tế : {c_bold(srv_meta.get('CAPTION', 'Unknown'))} | Domain={srv_meta.get('DOMAIN')} (Role={srv_meta.get('DOMAINROLE')})")
            if "2012 r2" not in srv_meta.get("CAPTION", "").lower():
                print(c_red("\n✗ [HỦY TIẾN TRÌNH] Máy Server không phải Windows Server 2012 R2!"))
                sys.exit(1)

            run_guest_ps1(vmrun, cli_vmx, cli_u, cli_p, inspect_ps1, r"C:\inspect_os.ps1", r"C:\guest_os_info.txt", WORK_DIR / "cli_os.txt")
            cli_meta = _parse_kv((WORK_DIR / "cli_os.txt").read_text(encoding="utf-8", errors="ignore"))
            cli_caption = cli_meta.get("CAPTION", "")
            print(f"  • OS Client thực tế : {c_bold(cli_caption)} | Domain={cli_meta.get('DOMAIN')} (Joined={cli_meta.get('PARTOFDOMAIN')})")
            state["client_os_type"] = "win7pro" if "windows 7" in cli_caption.lower() else "win10pro"
            state["client_name"] = cli_meta.get("NAME", state["client_name"])

            srv_role = int(srv_meta.get("DOMAINROLE", "0") or 0)
            srv_dom = srv_meta.get("DOMAIN", "").lower()
            cli_joined = cli_meta.get("PARTOFDOMAIN", "").lower() == "true"
            cli_dom = cli_meta.get("DOMAIN", "").lower()
            target_dom = state["domain"].lower()

            if srv_role >= 4 and srv_dom != target_dom:
                print(c_yellow(f"\n  [Tự sửa lỗi] DC01 đang chạy domain '{srv_dom}' khác với yêu cầu '{target_dom}' -> Tự gỡ Client, hạ cấp DC & cài lại '{target_dom}'!"))
                if cli_joined:
                    unj_ps1 = WORK_DIR / "unjoin_cli.ps1"
                    unj_ps1.write_text(render_unjoin_client_ps1(srv_u, srv_p), encoding="utf-8-sig")
                    run_guest_ps1(vmrun, cli_vmx, cli_u, cli_p, unj_ps1, r"C:\unjoin_cli.ps1", r"C:\client_unjoin.log", WORK_DIR / "client_unjoin.log", timeout=120)
                dem_ps1 = WORK_DIR / "demote_dc.ps1"
                dem_ps1.write_text(render_demote_dc_ps1(pw), encoding="utf-8-sig")
                run_guest_ps1(vmrun, srv_vmx, srv_u, srv_p, dem_ps1, r"C:\demote_dc.ps1", r"C:\dc01_demote.log", WORK_DIR / "dc01_demote.log", timeout=300)
                spinner_sleep(40, "Đang chờ DC01 hạ cấp domain cũ & khởi động lại")
                wait_for_tools_running(vmrun, srv_vmx, "DC01", max_wait_sec=360, probe_user="Administrator", probe_pw=pw, gui=gui)
                state["server_user"], state["server_pass"] = "Administrator", pw
                state["phase"] = "PROMOTING_DC"
            elif srv_role >= 4 and srv_dom == target_dom and cli_joined and cli_dom == target_dom:
                print(c_green(f"\n  ✓ Phát hiện bạn đã tạo xong Domain '{target_dom}' và kết nối máy Client!"))
                print(c_cyan("  → Tự động rà soát từng bước kiểm tra xem còn thiếu/sai chỗ nào để sửa cho hoàn hảo...\n"))
                state["phase"] = "AUDIT_AND_REPAIR"
            elif srv_role >= 4 and srv_dom == target_dom:
                print(c_green(f"\n  ✓ DC01 đã là Domain Controller của '{target_dom}'. Sẽ kiểm tra DC & join lại Client..."))
                state["phase"] = "AUDIT_AND_REPAIR"
            else:
                state["phase"] = "PROMOTING_DC"
            save_state(state)

        elif phase == "WAITING_CLIENT_OS_INSTALL":
            print_step("[1/5] Đang đợi cài đặt Windows & VMware Tools trên máy Client vừa tạo")
            print(c_yellow("  Vui lòng KHÔNG đụng chạm hay tắt 2 máy ảo trong lúc chờ!"))
            cli_ready = False
            start_ts = time.time()
            while not cli_ready:
                if time.time() - start_ts > 2700:
                    raise TimeoutError("Quá thời gian chờ cài đặt Windows Client (45 phút).")
                cli_tools = check_tools_state(vmrun, cli_vmx)
                if cli_tools in ("running", "installed"):
                    cli_ready = probe_guest_file(vmrun, cli_vmx, state["client_user"], state["client_pass"], r"C:\postinstall_done.txt")
                elapsed = int(time.time() - start_ts)
                c_tag = c_green("Xong") if cli_ready else c_yellow(cli_tools)
                print(f"  [{elapsed:4d}s] Client({state['client_name']}): {c_tag}")
                if not cli_ready:
                    spinner_sleep(18, "Đang cài đặt hệ điều hành trên máy Client")

            state["phase"] = "PREPARE_EXISTING"
            save_state(state)

        elif phase == "WAITING_OS_INSTALL":
            print_step("[1/5] Đang đợi Windows & VMware Tools cài xong trên 2 máy ảo")
            print(c_yellow("  Vui lòng KHÔNG đụng chạm hay tắt 2 máy ảo trong lúc chờ!"))
            srv_ready = cli_ready = False
            start_ts = time.time()
            while not (srv_ready and cli_ready):
                if time.time() - start_ts > 2700:
                    raise TimeoutError("Quá thời gian chờ cài đặt Windows (45 phút).")
                srv_tools = check_tools_state(vmrun, srv_vmx)
                cli_tools = check_tools_state(vmrun, cli_vmx)
                if not srv_ready and srv_tools in ("running", "installed"):
                    srv_ready = probe_guest_file(vmrun, srv_vmx, state["server_user"], state["server_pass"], r"C:\postinstall_done.txt")
                if not cli_ready and cli_tools in ("running", "installed"):
                    cli_ready = probe_guest_file(vmrun, cli_vmx, state["client_user"], state["client_pass"], r"C:\postinstall_done.txt")

                elapsed = int(time.time() - start_ts)
                s_tag = c_green("Xong") if srv_ready else c_yellow(srv_tools)
                c_tag = c_green("Xong") if cli_ready else c_yellow(cli_tools)
                print(f"  [{elapsed:4d}s] DC01: {s_tag} | Client: {c_tag}")
                if not (srv_ready and cli_ready):
                    spinner_sleep(18, "Đang cài đặt hệ điều hành trên 2 máy ảo")

            state["phase"] = "PROMOTING_DC"
            save_state(state)

        elif phase == "PROMOTING_DC":
            print_step(f"[2/5] Nâng cấp DC01 lên Domain Controller ({state['domain']} | {state['netbios']})")
            wait_for_tools_running(vmrun, srv_vmx, "DC01", probe_user=state["server_user"], probe_pw=state["server_pass"], gui=gui)

            promote_ps1 = WORK_DIR / "promote_dc01.ps1"
            promote_ps1.write_text(
                render_promote_dc_ps1(state["server_ip"], state["gateway_ip"], state["domain"], state["netbios"], state["password"]),
                encoding="utf-8-sig",
            )
            code, log = run_guest_ps1(
                vmrun, srv_vmx, state["server_user"], state["server_pass"],
                promote_ps1, r"C:\promote_dc01.ps1", r"C:\dc01_ad_promote.log", WORK_DIR / "dc01_ad_promote.log", timeout=420,
            )
            if code != 0:
                print(log[-1200:])
                raise RuntimeError(f"Nâng cấp AD DS trên DC01 thất bại (exit={code}).")
            print(f"  {c_green('✓')} Cài đặt AD DS & DCPROMO thành công! DC01 đang khởi động lại...")
            state["phase"] = "WAITING_DC_REBOOT"
            save_state(state)
            spinner_sleep(25, "Đang chờ DC01 khởi động lại sau nâng cấp Domain")

        elif phase == "WAITING_DC_REBOOT":
            print_step(f"[3/5] Chờ DC01 khởi động xong & đồng bộ mật khẩu {state['password']}")
            netbios_adm = f"{state['netbios']}\\Administrator"
            wait_for_tools_running(vmrun, srv_vmx, "DC01", max_wait_sec=420, probe_user=netbios_adm, probe_pw=state["password"], gui=gui)
            time.sleep(10)

            u, p = _resolve_existing_credentials(
                vmrun, srv_vmx, "DC01",
                [(netbios_adm, state["password"]), (netbios_adm, state["server_pass"])],
            )
            post_dc_ps1 = WORK_DIR / "post_promote_dc01.ps1"
            post_dc_ps1.write_text(render_post_promote_dc_ps1(state["gateway_ip"], state["domain"], state["password"]), encoding="utf-8-sig")
            code, log = run_guest_ps1(
                vmrun, srv_vmx, u, p,
                post_dc_ps1, r"C:\post_promote_dc01.ps1", r"C:\dc01_verify.log", WORK_DIR / "dc01_verify.log", timeout=240,
            )
            if code != 0 or not probe_guest_file(vmrun, srv_vmx, netbios_adm, state["password"], r"C:\dc01_ready.txt"):
                print(log[-1200:])
                raise RuntimeError("Cấu hình sau DCPROMO trên DC01 chưa hoàn tất.")

            state["server_user"], state["server_pass"] = netbios_adm, state["password"]
            print(f"  {c_green('✓')} DC01 hoạt động ổn định! Đã đặt mật khẩu {state['password']} cho toàn bộ tài khoản & DSRM.")
            state["phase"] = "JOINING_CLIENT"
            save_state(state)

        elif phase == "JOINING_CLIENT":
            print_step(f"[4/5] Cấu hình mạng & Join {state['client_name']} ({state['client_os_type']}) vào {state['domain']}")
            wait_for_tools_running(vmrun, cli_vmx, state["client_name"], probe_user=state["client_user"], probe_pw=state["client_pass"], gui=gui)

            join_ps1 = WORK_DIR / "join_client.ps1"
            join_ps1.write_text(
                render_join_client_ps1(state["client_ip"], state["gateway_ip"], state["server_ip"], state["domain"], state["netbios"], state["password"]),
                encoding="utf-8-sig",
            )
            code, log = run_guest_ps1(
                vmrun, cli_vmx, state["client_user"], state["client_pass"],
                join_ps1, r"C:\join_client.ps1", r"C:\client_join.log", WORK_DIR / "client_join.log", timeout=180,
            )
            if code != 0:
                print(log[-1200:])
                raise RuntimeError(f"Join Domain cho Client thất bại (exit={code}).")

            state["client_pass"] = state["password"]
            print(f"  {c_green('✓')} Đã Join vào domain {state['domain']} ({state['netbios']})! Client đang khởi động lại...")
            state["phase"] = "WAITING_CLIENT_REBOOT"
            save_state(state)
            spinner_sleep(20, "Đang chờ máy Client khởi động lại")

        elif phase == "WAITING_CLIENT_REBOOT":
            netbios_adm = f"{state['netbios']}\\Administrator"
            wait_for_tools_running(vmrun, cli_vmx, state["client_name"], max_wait_sec=360, probe_user=netbios_adm, probe_pw=state["password"], gui=gui)
            state["phase"] = "AUDIT_AND_REPAIR"
            save_state(state)

        elif phase == "AUDIT_AND_REPAIR":
            _run_dc_audit_repair(vmrun, state)
            _run_client_audit_repair(vmrun, state)
            state["phase"] = "VERIFYING_ALL"
            save_state(state)

        elif phase == "VERIFYING_ALL":
            print_step("[5/5] Tự động kiểm tra kết nối 2 chiều (Domain Trust, AD, DNS, Ping)")
            netbios_adm = f"{state['netbios']}\\Administrator"
            wait_for_tools_running(vmrun, srv_vmx, "DC01", probe_user=netbios_adm, probe_pw=state["password"], gui=gui)
            wait_for_tools_running(vmrun, cli_vmx, state["client_name"], probe_user=netbios_adm, probe_pw=state["password"], gui=gui)

            v_cli = WORK_DIR / "verify_client.ps1"
            v_cli.write_text(render_verify_client_ps1(state["domain"], f"dc01.{state['domain']}", state["server_ip"]), encoding="utf-8-sig")
            _, cli_log = run_guest_ps1(vmrun, cli_vmx, netbios_adm, state["password"], v_cli, r"C:\verify_client.ps1", r"C:\client_verify.log", WORK_DIR / "client_verify.log")

            v_dc = WORK_DIR / "verify_dc_post.ps1"
            v_dc.write_text(render_verify_dc_post_ps1(state["domain"]), encoding="utf-8-sig")
            _, dc_log = run_guest_ps1(vmrun, srv_vmx, netbios_adm, state["password"], v_dc, r"C:\verify_dc_post.ps1", r"C:\dc01_post_join_verify.log", WORK_DIR / "dc01_post_join_verify.log")

            trust_ok = "NERR_Success" in cli_log and "PartOfDomain=True" in cli_log
            user01_ok = test_guest_login(vmrun, cli_vmx, f"{state['netbios']}\\user01", state["password"], timeout=15)

            print(c_dim("\n--- Kết quả kiểm tra trên Client ---"))
            print(cli_log.strip())
            print(c_dim("\n--- Kết quả kiểm tra trên DC01 ---"))
            print(dc_log.strip())

            if not trust_ok or not user01_ok:
                print(c_yellow("\n  [Tự sửa lỗi] Phát hiện kết nối chưa thông -> Chạy sửa lại DC & Client 1 lần nữa..."))
                _run_dc_audit_repair(vmrun, state)
                _run_client_audit_repair(vmrun, state)
                _, cli_log2 = run_guest_ps1(vmrun, cli_vmx, netbios_adm, state["password"], v_cli, r"C:\verify_client.ps1", r"C:\client_verify.log", WORK_DIR / "client_verify.log")
                trust_ok = "NERR_Success" in cli_log2 and "PartOfDomain=True" in cli_log2
                user01_ok = test_guest_login(vmrun, cli_vmx, f"{state['netbios']}\\user01", state["password"], timeout=15)
                if not trust_ok or not user01_ok:
                    raise RuntimeError(f"Kiểm tra kết nối vẫn chưa đạt (trust_ok={trust_ok}, user01_login={user01_ok}).")

            state["phase"] = "COMPLETED"
            save_state(state)
            line = "═" * 74
            print(c_green(f"\n╔{line}╗"))
            print(c_green("║") + c_bold("  HOÀN TẤT 100%! HỆ THỐNG DOMAIN CONTROLLER ĐÃ SẴN SÀNG!                 ") + c_green("║"))
            print(c_green(f"╚{line}╝"))
            print(f"  • Server VM (DC01)   : {srv_vmx}")
            print(f"  • Client VM          : {cli_vmx} ({state['client_os_type']})")
            print(f"  • Domain / NetBIOS   : {c_bold(state['domain'])} / {c_bold(state['netbios'])}")
            print(f"  • IP DC01 / Client   : {state['server_ip']} / {state['client_ip']} (Gateway: {state['gateway_ip']})")
            print(f"  • Tài khoản Admin AD : {c_bold(state['netbios'] + '\\Administrator')}  | Mật khẩu: {c_yellow(state['password'])}")
            print(f"  • Tài khoản User mẫu : {c_bold(state['netbios'] + '\\user01')}         | Mật khẩu: {c_yellow(state['password'])}")
            print(f"  • Client Local Admin : {state['client_user']}                      | Mật khẩu: {c_yellow(state['password'])}")
            print(c_green(f"╚{'═' * 74}╝\n"))


def render_network_repair_workgroup_ps1(gateway: str) -> str:
    """Kiểm tra & tự sửa mạng Internet / NAT trên máy ảo thường (Workgroup, PS 2.0+ & 5.1)."""
    return f"""$ErrorActionPreference = "Continue"
Start-Transcript -Path "C:\\vm_net_repair.log" -Force
Write-Host "=== [KIỂM TRA & SỬA MẠNG MÁY ẢO WORKGROUP] ==="
$nicWmi = Get-WmiObject Win32_NetworkAdapter | Where-Object {{ $_.NetConnectionID -and $_.PhysicalAdapter -eq $true }} | Select-Object -First 1
if (-not $nicWmi) {{ $nicWmi = Get-WmiObject Win32_NetworkAdapter | Where-Object {{ $_.NetConnectionID }} | Select-Object -First 1 }}
if ($nicWmi -and $nicWmi.NetEnabled -eq $false) {{
    & netsh interface set interface name="$($nicWmi.NetConnectionID)" admin=enabled 2>$null | Out-Null
    Start-Sleep -Seconds 3
    Write-Host "[ĐÃ SỬA] Đã bật lại card mạng $($nicWmi.NetConnectionID)"
}}
if ($nicWmi) {{
    $ifName = $nicWmi.NetConnectionID
    $cfg = Get-WmiObject Win32_NetworkAdapterConfiguration -Filter "Index=$($nicWmi.DeviceID)"
    $curGw = if ($cfg.DefaultIPGateway) {{ $cfg.DefaultIPGateway[0] }} else {{ "" }}
    if (-not $curGw -or $curGw -ne "{gateway}") {{
        & netsh interface ip set address name="$ifName" dhcp | Out-Null
        Start-Sleep -Seconds 2
        Write-Host "[ĐÃ SỬA] Gateway không hợp lệ ('$curGw') -> Đặt lại DHCP nhận NAT VMnet8"
    }}
    & netsh interface ip set dns name="$ifName" static {gateway} | Out-Null
    & netsh interface ip add dns name="$ifName" 8.8.8.8 index=2 | Out-Null
    & netsh interface ipv6 set dnsservers "$ifName" dhcp 2>$null | Out-Null
    & ipconfig /flushdns | Out-Null
    Write-Host "[ĐẠT] Đã đặt DNS về {gateway}, 8.8.8.8"
}}
& netsh advfirewall set allprofiles state off | Out-Null
$ncsiReg = "HKLM:\\SYSTEM\\CurrentControlSet\\Services\\NlaSvc\\Parameters\\Internet"
if (Test-Path $ncsiReg) {{ Set-ItemProperty -Path $ncsiReg -Name "EnableActiveProbing" -Type DWord -Value 1 -ErrorAction SilentlyContinue }}
if ($nicWmi -and (Get-Command Get-NetConnectionProfile -ErrorAction SilentlyContinue)) {{
    $p = Get-NetConnectionProfile -InterfaceAlias $nicWmi.NetConnectionID -ErrorAction SilentlyContinue
    if ($p -and $p.IPv4Connectivity -ne "Internet") {{
        & netsh interface set interface name="$($nicWmi.NetConnectionID)" admin=disabled 2>$null | Out-Null
        Start-Sleep -Seconds 2
        & netsh interface set interface name="$($nicWmi.NetConnectionID)" admin=enabled 2>$null | Out-Null
        Start-Sleep -Seconds 6
        $p = Get-NetConnectionProfile -InterfaceAlias $nicWmi.NetConnectionID -ErrorAction SilentlyContinue
    }}
    Write-Host "[TRẠNG THÁI MẠNG] $($p.IPv4Connectivity)"
}}
$gwOk = Test-Connection -ComputerName "{gateway}" -Count 1 -Quiet -ErrorAction SilentlyContinue
$inOk = Test-Connection -ComputerName "8.8.8.8" -Count 1 -Quiet -ErrorAction SilentlyContinue
Write-Host "[KẾT QUẢ PING] Gateway({gateway})=$gwOk | Internet(8.8.8.8)=$inOk"
Stop-Transcript
"""


def _reset_incomplete_create_vms(vmrun: str, vdiskmanager: str, nat: NatConfig, old_state: dict, gui: bool) -> dict:
    """Dừng & tạo lại sạch sẽ máy đang cài dở (chỉ xóa Client nếu Server là máy có sẵn)."""
    srv_vmx = old_state.get("server_vmx", "")
    cli_vmx = old_state.get("client_vmx", "")
    targets = [cli_vmx] if old_state.get("mode") == "create_client" else [srv_vmx, cli_vmx]
    print(c_yellow("  • Đang tắt và dọn sạch máy ảo cài dở để thiết lập lại từ đầu..."))
    for vmx in targets:
        if vmx and os.path.isfile(vmx):
            stop_vm(vmrun, vmx, hard=True)
            clear_stale_vm_locks(vmx)
            shutil.rmtree(Path(vmx).parent, ignore_errors=True)
    if STATE_FILE.is_file():
        STATE_FILE.unlink(missing_ok=True)
    vms = discover_vms(vmrun)
    return setup_existing_vms_flow(vmrun, vdiskmanager, vms, nat, gui=gui) if vms else setup_new_vms_flow(vmrun, vdiskmanager, nat, gui=gui)


def run_network_repair_module(vmrun: str, nat: NatConfig, gui: bool) -> None:
    """Module 2: Kiểm tra mạng máy gốc, file .vmx và tự động sửa lỗi mạng bên trong các máy ảo có sẵn."""
    check_host_vmnet8_health()
    vms = discover_vms(vmrun)
    if not vms:
        print(c_red("\n✗ Chưa tìm thấy máy ảo nào trên máy để kiểm tra mạng!"))
        return

    print_step("Chọn máy ảo cần kiểm tra & sửa lỗi mạng")
    _print_vm_table(vms)
    all_opt = len(vms) + 1
    print(f"  [{c_cyan(str(all_opt))}] {c_bold('Kiểm tra & Tự sửa TẤT CẢ máy ảo ở trên')}")
    sel = prompt_number_choice(c_bold(f"Chọn số máy ảo (1..{all_opt}, nhập 0 để thoát): "), set(range(1, all_opt + 1)))
    if sel is None:
        print(c_yellow("Đã thoát module kiểm tra mạng."))
        return

    targets = vms if sel == all_opt else [vms[sel - 1]]
    WORK_DIR.mkdir(parents=True, exist_ok=True)
    inspect_ps1 = WORK_DIR / "inspect_os.ps1"
    inspect_ps1.write_text(render_inspect_os_ps1(), encoding="utf-8-sig")

    inspected: list[tuple[VmInfo, str, str, dict[str, str]]] = []
    for vm in targets:
        print_step(f"Đang kiểm tra VM: {vm.display_name}")
        _ensure_nat_and_start(vmrun, vm, gui)
        wait_for_tools_running(vmrun, vm.vmx_path, vm.display_name, max_wait_sec=240, gui=gui)
        u, p = _resolve_existing_credentials(
            vmrun, vm.vmx_path, vm.display_name,
            [
                ("BkapTech\\Administrator", "123456a@"), ("BkapTech\\Administrator", DEFAULT_PASSWORD),
                ("LAB\\Administrator", "123456a@"), ("LAB\\Administrator", DEFAULT_PASSWORD),
                ("Administrator", DEFAULT_PASSWORD), ("Administrator", "123456a@"),
                ("Admin", DEFAULT_PASSWORD), ("Admin", "123456a@"), ("Administrator", "P@ssw0rd123"), ("Admin", "P@ssw0rd123"),
            ],
        )
        run_guest_ps1(vmrun, vm.vmx_path, u, p, inspect_ps1, r"C:\inspect_os.ps1", r"C:\guest_os_info.txt", WORK_DIR / "mod2_os.txt")
        meta = _parse_kv((WORK_DIR / "mod2_os.txt").read_text(encoding="utf-8", errors="ignore"))
        inspected.append((vm, u, p, meta))

    # Xác định xem trong các máy đã chọn có Domain Controller nào không (không phá domain hiện tại!)
    dc_entry = next((item for item in inspected if int(item[3].get("DOMAINROLE", "0") or 0) >= 4), None)
    if dc_entry:
        dc_vm, dc_u, dc_p, dc_meta = dc_entry
        active_dom = dc_meta.get("DOMAIN", "bkaptech.local") or "bkaptech.local"
        active_nb = dc_u.split("\\", 1)[0] if "\\" in dc_u else active_dom.split(".")[0]
        state_tmp = {
            "server_vmx": dc_vm.vmx_path,
            "server_user": dc_u,
            "server_pass": dc_p,
            "domain": active_dom,
            "netbios": active_nb,
            "password": dc_p,
            "server_ip": nat.server_ip,
            "gateway_ip": nat.gateway_ip,
            "client_ip": nat.client_ip,
            "gui": gui,
        }
        print(f"\n  {c_green('✓')} Phát hiện Domain Controller hiện tại: {c_bold(dc_vm.display_name)} ({active_dom}) — giữ nguyên domain & sửa toàn bộ mạng/AD/DNS...")
        audit_dc = WORK_DIR / "mod2_audit_dc.ps1"
        audit_dc.write_text(render_audit_repair_dc_ps1(nat.server_ip, nat.gateway_ip, active_dom, active_nb, dc_p), encoding="utf-8-sig")
        _, dc_log = run_guest_ps1(vmrun, dc_vm.vmx_path, dc_u, dc_p, audit_dc, r"C:\audit_repair_dc01.ps1", r"C:\dc01_audit_repair.log", WORK_DIR / "mod2_dc_repair.log", timeout=240)
        for line in dc_log.splitlines():
            if line.startswith("[ĐẠT]"):
                print("  " + c_green(line))
            elif line.startswith(("[ĐÃ SỬA]", "[CẢNH BÁO]")):
                print("  " + c_yellow(line))

    for idx, (vm, u, p, meta) in enumerate(inspected, 1):
        role = int(meta.get("DOMAINROLE", "0") or 0)
        if role >= 4:
            continue
        if meta.get("PARTOFDOMAIN", "").lower() == "true":
            cli_dom = meta.get("DOMAIN", "bkaptech.local")
            cli_nb = dc_entry[1].split("\\", 1)[0] if (dc_entry and "\\" in dc_entry[1]) else cli_dom.split(".")[0]
            cli_pw = dc_entry[2] if dc_entry else p
            cli_ip = nat.client_ip if len(inspected) <= 2 else f"{nat.subnet_prefix}.{19 + idx}"
            audit_cli = WORK_DIR / f"mod2_audit_cli_{idx}.ps1"
            audit_cli.write_text(render_audit_repair_client_ps1(cli_ip, nat.gateway_ip, nat.server_ip, cli_dom, cli_nb, cli_pw), encoding="utf-8-sig")
            print_step(f"Kiểm tra & Sửa mạng cho Client Domain ({vm.display_name} -> {cli_dom})")
            _, cli_log = run_guest_ps1(vmrun, vm.vmx_path, u, p, audit_cli, r"C:\audit_repair_client.ps1", r"C:\client_audit_repair.log", WORK_DIR / f"mod2_cli_{idx}.log", timeout=240)
            for line in cli_log.splitlines():
                if line.startswith("[ĐẠT]"):
                    print("  " + c_green(line))
                elif line.startswith(("[ĐÃ SỬA]", "[CẢNH BÁO]")):
                    print("  " + c_yellow(line))
            if "REBOOT" in cli_log or "Đang tự sửa Secure Channel" in cli_log:
                if probe_guest_file(vmrun, vm.vmx_path, u, cli_pw, r"C:\client_needs_reboot.flag", timeout=8):
                    spinner_sleep(20, f"Đang chờ {vm.display_name} khởi động lại sau sửa Domain Trust")
                    wait_for_tools_running(vmrun, vm.vmx_path, vm.display_name, max_wait_sec=300, probe_user=f"{cli_nb}\\Administrator", probe_pw=cli_pw, gui=gui)
        else:
            wg_ps1 = WORK_DIR / f"mod2_wg_{idx}.ps1"
            wg_ps1.write_text(render_network_repair_workgroup_ps1(nat.gateway_ip), encoding="utf-8-sig")
            print_step(f"Kiểm tra & Sửa mạng Workgroup ({vm.display_name})")
            _, wg_log = run_guest_ps1(vmrun, vm.vmx_path, u, p, wg_ps1, r"C:\vm_net_repair.ps1", r"C:\vm_net_repair.log", WORK_DIR / f"mod2_wg_{idx}.log", timeout=180)
            for line in wg_log.splitlines():
                if line.startswith(("[ĐẠT]", "[ĐÃ SỬA]", "[TRẠNG THÁI MẠNG]", "[KẾT QUẢ PING]")):
                    print("  " + c_green(line))

    print(c_green("\n✓ Hoàn tất kiểm tra & tự động sửa lỗi mạng cho các máy ảo đã chọn!"))


def _prompt_return_or_exit() -> bool:
    """Hỏi người dùng muốn quay về Menu chính (True) hay thoát tool (False) sau khi xong."""
    print("\n" + c_dim("─" * 74))
    print(f"  [{c_cyan('1')}] {c_bold('Quay về Menu chính')}")
    print(f"  [{c_dim('0')}] Thoát tool")
    while True:
        try:
            raw = input(c_bold("Chọn [Enter = Quay về Menu chính]: ")).strip().lstrip("\ufeff").lower()
        except EOFError:
            return False
        if raw in ("", "1", "m", "menu"):
            return True
        if raw in ("0", "q", "exit", "thoat", "thoát"):
            return False
        print(c_red("  ✗ Chỉ nhập 1 (Quay về Menu chính) hoặc 0 (Thoát)."))


def _prompt_startup_module() -> int:
    print_step("Chọn chức năng muốn thực hiện")
    print(f"  [{c_cyan('1')}] {c_bold('Tự động cài đặt Domain Controller')} (tạo mới hoặc kiểm tra hoàn thiện 2 máy đã có)")
    print(f"  [{c_cyan('2')}] {c_bold('Kiểm tra mạng máy ảo & Tự động sửa lỗi kết nối')} (Host VMnet8 + VMX + Guest)")
    print(f"  [{c_dim('0')}] Thoát\n")
    while True:
        raw = input(c_bold("Chọn số chức năng [Enter = 1]: ")).strip().lstrip("\ufeff")
        if raw == "":
            return 1
        if raw in ("0", "q", "exit", "huy", "hủy"):
            return 0
        if raw in ("1", "2"):
            return int(raw)
        print(c_red("  ✗ Chỉ nhập 1, 2 hoặc 0 (Enter để chọn mặc định 1)."))


def main() -> None:
    parser = argparse.ArgumentParser(description="Auto Domain Controller Lab Builder (All-in-One)")
    parser.add_argument("--gui", action="store_true", help="Hiển thị cửa sổ VMware Workstation GUI khi bật máy ảo")
    parser.add_argument("--fresh", action="store_true", help="Bỏ qua trạng thái cũ và chạy mới từ đầu")
    parser.add_argument("--mode", type=int, choices=[1, 2], help="Chọn nhanh module: 1=Cài/Kiểm tra Domain, 2=Sửa mạng VM")
    parser.add_argument("--no-pause", action="store_true", help="Không dừng chờ Enter khi kết thúc")
    args = parser.parse_args()

    exit_code = 0
    explicit_exit = False
    try:
        vmrun, vdiskmanager = find_vmware_binaries()
        nat = get_nat_config()
        first_loop = True

        while True:
            print_banner()
            old_state = None if (args.fresh or not first_loop) else load_state()
            if first_loop and old_state and old_state.get("phase") != "COMPLETED":
                print(c_yellow("⚠ [PHÁT HIỆN PHIÊN CÀI ĐẶT TRƯỚC ĐÓ CHƯA HOÀN TẤT]"))
                print(f"  • Đang dở ở bước : {c_bold(str(old_state.get('phase')))}")
                print(f"  • Chế độ         : {old_state.get('mode')}")
                print(c_yellow("  → Tự động THIẾT LẬP LẠI TỪ ĐẦU sạch sẽ để đảm bảo không lỗi!\n"))

                if old_state.get("phase") in ("WAITING_OS_INSTALL", "WAITING_CLIENT_OS_INSTALL"):
                    state = _reset_incomplete_create_vms(vmrun, vdiskmanager, nat, old_state, gui=args.gui)
                else:
                    STATE_FILE.unlink(missing_ok=True)
                    vms = discover_vms(vmrun)
                    state = setup_existing_vms_flow(vmrun, vdiskmanager, vms, nat, gui=args.gui) if vms else setup_new_vms_flow(vmrun, vdiskmanager, nat, gui=args.gui)
                save_state(state)
                run_phase_machine(vmrun, state)
            else:
                choice = args.mode if (first_loop and args.mode is not None) else _prompt_startup_module()
                if choice == 0:
                    print(c_yellow("Đã thoát chương trình."))
                    explicit_exit = True
                    break
                if choice == 2:
                    run_network_repair_module(vmrun, nat, gui=args.gui)
                else:
                    vms = discover_vms(vmrun)
                    state = setup_existing_vms_flow(vmrun, vdiskmanager, vms, nat, gui=args.gui) if vms else setup_new_vms_flow(vmrun, vdiskmanager, nat, gui=args.gui)
                    save_state(state)
                    run_phase_machine(vmrun, state)

            first_loop = False
            if args.no_pause and args.mode is not None:
                explicit_exit = True
                break
            if not _prompt_return_or_exit():
                print(c_yellow("Đã thoát chương trình."))
                explicit_exit = True
                break
    except KeyboardInterrupt:
        print(c_yellow("\n[TẠM DỪNG] Tiến trình chưa hoàn tất đã được đánh dấu. Lần chạy sau tool sẽ tự cài/kiểm tra lại từ đầu sạch sẽ!"))
        exit_code = 130
    except SystemExit as se:
        exit_code = int(se.code) if isinstance(se.code, int) else 0
        if exit_code == 0:
            explicit_exit = True
    except Exception as exc:
        print(c_red(f"\n[LỖI] {exc}"))
        print(c_yellow("Lần chạy sau tool sẽ tự phát hiện tiến trình dở dang và sửa/cài lại từ đầu!"))
        exit_code = 1
    finally:
        if not args.no_pause and not explicit_exit:
            try:
                input(c_dim("\nNhấn [Enter] để đóng cửa sổ..."))
            except (EOFError, KeyboardInterrupt):
                pass
    sys.exit(exit_code)


if __name__ == "__main__":
    main()
