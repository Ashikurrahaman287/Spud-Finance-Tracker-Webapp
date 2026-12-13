import os
import sys
from pathlib import Path

import httpx


def bot_process_running(
    proc_root: Path = Path("/proc"),
    current_pid: int | None = None,
) -> bool:
    this_pid = current_pid or os.getpid()
    try:
        for process in proc_root.iterdir():
            if not process.name.isdigit() or int(process.name) == this_pid:
                continue
            try:
                arguments = (process / "cmdline").read_bytes().split(b"\0")
            except OSError:
                continue
            if b"-m" in arguments and b"finance_tracker_bot" in arguments:
                return True
    except OSError:
        return False
    return False


def backend_is_healthy(base_url: str) -> bool:
    try:
        response = httpx.get(
            f"{base_url.rstrip('/')}/api/v1/health",
            timeout=httpx.Timeout(3.0),
        )
    except httpx.HTTPError:
        return False
    return response.status_code == 200


def main() -> int:
    base_url = os.environ.get("BACKEND_API_BASE_URL", "").strip()
    if not base_url or not bot_process_running():
        return 1
    return 0 if backend_is_healthy(base_url) else 1


if __name__ == "__main__":
    sys.exit(main())
