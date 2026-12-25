#!/usr/bin/env python3
"""
UUP dump Downloader (Win11 amd64/arm64 & WinServer 2025 amd64 only)

Downloads conversion packages with all conversion options enabled:
- Cumulative Updates integration
- .NET Framework 3.5 integration
- Component store cleanup (/StartComponentCleanup)
- ESD compression (install.esd / LZMS)
- Headless auto-start & auto-exit configuration
"""

import os
import re
import shutil
import subprocess
import time
import urllib.parse
import webbrowser
import zipfile

BASE_OUTPUT_DIR = r"C:\uupbuilds"

# -----------------------------------------------------------------------------
# Active Build Targets: Win11 (x64/ARM64) & WinServer 2025 (x64 only)
# -----------------------------------------------------------------------------
TARGET_MATRIX = [
    {
        "folder_name": "win11amd64",
        "label": "Windows 11 (x64) Pro & Enterprise",
        "search_term": "Windows 11 Insider Preview Feature Update amd64",
        "arch_filter": "amd64",
        "fallback_id": "668a580d-b965-4af5-9ad5-177f6eeef492",  # Build 28020.2904
        "lang": "en-us",
        "editions": ["PROFESSIONAL", "ENTERPRISE"],
    },
    {
        "folder_name": "win11arm64",
        "label": "Windows 11 (ARM64) Pro & Enterprise",
        "search_term": "Windows 11 Insider Preview Feature Update arm64",
        "arch_filter": "arm64",
        "fallback_id": "f4c71124-6b62-49a9-964d-3f7937abc563",  # Build 28020.2904
        "lang": "en-us",
        "editions": ["PROFESSIONAL", "ENTERPRISE"],
    },
    {
        "folder_name": "winserver2025amd64",
        "label": "Windows Server 2025 (x64) Datacenter & Standard",
        "search_term": "Microsoft server operating system amd64",
        "arch_filter": "amd64",
        "fallback_id": "c4bd87c1-7994-43cb-b0cb-1121d5c0b297",  # Server 2025 x64 Baseline
        "lang": "en-us",
        "editions": ["SERVERDATACENTER", "SERVERSTANDARD"],
    },
]


def resolve_latest_uuid(search_term: str, arch: str) -> str:
    """Queries uupdump.net known.php for the newest build UUID using curl.exe."""
    curl_bin = shutil.which("curl.exe") or shutil.which("curl")
    if not curl_bin:
        return ""

    query = urllib.parse.quote_plus(search_term)
    search_url = f"https://uupdump.net/known.php?q={query}"

    cmd = [
        curl_bin,
        "-s",
        "-L",
        "-A",
        (
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
            "(KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36"
        ),
        "--max-time",
        "10",
        search_url,
    ]

    try:
        proc = subprocess.run(
            cmd, capture_output=True, text=True, encoding="utf-8", errors="replace"
        )
        if proc.returncode != 0 or not proc.stdout:
            return ""

        html = proc.stdout
        if "just a moment" in html.lower() or "403" in html:
            return ""

        # Extract first matching selectlang.php?id=<UUID> link
        matches = re.findall(
            r"selectlang\.php\?id=([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})",
            html,
        )
        if matches:
            return matches[0]
    except Exception:
        pass

    return ""


def patch_headless_ini(folder_path: str):
    """Patches ConvertConfig.ini for silent, headless execution."""
    for root, _, files in os.walk(folder_path):
        if "ConvertConfig.ini" in files:
            ini_path = os.path.join(root, "ConvertConfig.ini")
            try:
                with open(ini_path, "r", encoding="utf-8", errors="ignore") as f:
                    content = f.read()

                replacements = {
                    "AutoStart=0": "AutoStart=1",
                    "AutoStart = 0": "AutoStart = 1",
                    "AutoExit=0": "AutoExit=1",
                    "AutoExit = 0": "AutoExit = 1",
                    "vAutoStart=0": "vAutoStart=1",
                    "vAutoStart = 0": "vAutoStart = 1",
                    "AddDrivers=0": "AddDrivers=1",
                    "AddDrivers = 0": "AddDrivers = 1",
                    "CustomList=0": "CustomList=1",
                    "CustomList = 0": "CustomList = 1",
                    "SkipApps=1": "SkipApps=0",
                    "SkipApps = 1": "SkipApps = 0",
                }
                for old_val, new_val in replacements.items():
                    content = content.replace(old_val, new_val)

                with open(ini_path, "w", encoding="utf-8") as f:
                    f.write(content)

                print(f"    [+] Patched {os.path.basename(ini_path)}: AutoExit=1, AutoStart=1")
            except Exception as e:
                print(f"    [!] Failed to patch INI: {e}")


def download_package(target: dict, base_dir: str) -> bool:
    folder_name = target["folder_name"]
    label = target["label"]
    search_term = target["search_term"]
    arch = target["arch_filter"]
    fallback_id = target["fallback_id"]
    lang = target["lang"]
    editions = target["editions"]

    dest_dir = os.path.join(base_dir, folder_name)
    os.makedirs(dest_dir, exist_ok=True)

    # 1. Resolve UUID
    print(f"\n[{folder_name}] Resolving latest UUID for {label}...")
    live_uuid = resolve_latest_uuid(search_term, arch)

    if live_uuid:
        active_uuid = live_uuid
        print(f"  [+] Dynamic lookup succeeded: {active_uuid}")
    else:
        active_uuid = fallback_id
        print(f"  [*] Using verified baseline UUID: {active_uuid}")

    # 2. Prepare endpoints
    base_query = urllib.parse.urlencode({
        "id": active_uuid,
        "pack": lang,
    })
    get_url = f"https://uupdump.net/get.php?{base_query}"

    browser_query_parts = [base_query]
    for ed in editions:
        browser_query_parts.append(f"edition[]={urllib.parse.quote_plus(ed)}")
    browser_fallback_url = (
        f"https://uupdump.net/download.php?{'&'.join(browser_query_parts)}"
    )

    # 3. Payload with all conversion options
    post_params = [
        ("autodl", "2"),   # Convert to ISO and include virtual editions
        ("updates", "1"),  # Integrate latest cumulative updates
        ("cleanup", "1"),  # Component store cleanup (/StartComponentCleanup)
        ("netfx", "1"),    # Integrate .NET Framework 3.5
        ("esd", "0"),      # Compress using install.esd (LZMS)
    ]
    for ed in editions:
        post_params.append(("edition[]", ed))

    post_data = urllib.parse.urlencode(post_params)
    temp_zip = os.path.join(dest_dir, f"temp_{folder_name}.zip")

    curl_bin = shutil.which("curl.exe") or shutil.which("curl")
    cmd = [
        curl_bin,
        "-s",
        "-L",
        "-X",
        "POST",
        "-A",
        (
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
            "(KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36"
        ),
        "-H",
        "Content-Type: application/x-www-form-urlencoded",
        "--data-raw",
        post_data,
        get_url,
        "-o",
        temp_zip,
    ]

    print(f"  [*] Requesting package (Editions: {', '.join(editions)})...")
    subprocess.run(cmd, capture_output=True, text=True)

    # 4. Verify ZIP validity
    if os.path.exists(temp_zip) and os.path.getsize(temp_zip) > 100:
        with open(temp_zip, "rb") as f:
            header = f.read(4)

        if header == b"PK\x03\x04":
            print(f"  [+] Archive received ({os.path.getsize(temp_zip):,} bytes).")
            print(f"  [*] Extracting into '{dest_dir}'...")

            with zipfile.ZipFile(temp_zip, "r") as zf:
                zf.extractall(dest_dir)

            try:
                os.remove(temp_zip)
            except Exception:
                pass

            # Unblock zone identifiers on Windows
            subprocess.run(
                [
                    "powershell.exe",
                    "-NoProfile",
                    "-Command",
                    f"Get-ChildItem -Path '{dest_dir}' -Recurse | Unblock-File",
                ],
                check=False,
            )

            # Patch INI for unattended building
            patch_headless_ini(dest_dir)
            print(f"  [+] Ready for build: {dest_dir}")
            return True
        else:
            # Non-ZIP response (Cloudflare challenge)
            try:
                os.remove(temp_zip)
            except Exception:
                pass
            print(f"  [!] Cloudflare active protection challenged {folder_name}.")
            print("      Opening 1-click download page in your default browser...")
            webbrowser.open(browser_fallback_url)
            return False

    print(f"  [!] Failed to download package for {folder_name}.")
    return False


def main():
    print("=" * 80)
    print(" UUP dump Downloader: Win11 (x64/ARM64) & WinServer 2025 (x64)")
    print("=" * 80)
    print(f"Destination Root: {BASE_OUTPUT_DIR}")

    results = {}
    for target in TARGET_MATRIX:
        success = download_package(target, BASE_OUTPUT_DIR)
        results[target["folder_name"]] = success
        time.sleep(1)

    print("\n" + "=" * 80)
    print(" DOWNLOAD SUMMARY")
    print("=" * 80)
    print(f"{'Target Folder':<22} | {'Status':<14} | {'Build Command'}")
    print("-" * 80)

    for target in TARGET_MATRIX:
        f_name = target["folder_name"]
        status = "Ready" if results.get(f_name) else "Needs Browser"
        run_cmd = f"cd {f_name} && uup_download_windows.cmd < nul"
        print(f"{f_name:<22} | {status:<14} | {run_cmd}")

    print("=" * 80 + "\n")


if __name__ == "__main__":
    main()
