from pathlib import Path
from unittest.mock import Mock, patch

import httpx

from finance_tracker_bot.healthcheck import backend_is_healthy, bot_process_running


def test_bot_process_health_check_finds_running_module(tmp_path: Path) -> None:
    current = tmp_path / "100"
    current.mkdir()
    (current / "cmdline").write_bytes(b"python\x00-m\x00finance_tracker_bot\x00")

    assert bot_process_running(tmp_path, current_pid=1)


def test_bot_process_health_check_ignores_healthcheck_and_other_processes(
    tmp_path: Path,
) -> None:
    self_process = tmp_path / "100"
    self_process.mkdir()
    (self_process / "cmdline").write_bytes(
        b"python\x00-m\x00finance_tracker_bot.healthcheck\x00"
    )
    unrelated = tmp_path / "101"
    unrelated.mkdir()
    (unrelated / "cmdline").write_bytes(b"python\x00-c\x00sleep\x00")

    assert not bot_process_running(tmp_path, current_pid=100)


def test_bot_process_health_check_fails_closed_when_proc_is_unavailable(
    tmp_path: Path,
) -> None:
    assert not bot_process_running(tmp_path / "missing", current_pid=1)


def test_backend_health_check_requires_successful_status() -> None:
    with patch(
        "finance_tracker_bot.healthcheck.httpx.get",
        return_value=Mock(status_code=200),
    ) as get:
        assert backend_is_healthy("https://example.test/")
        get.assert_called_once_with(
            "https://example.test/api/v1/health",
            timeout=httpx.Timeout(3.0),
        )

    with patch(
        "finance_tracker_bot.healthcheck.httpx.get",
        return_value=Mock(status_code=503),
    ):
        assert not backend_is_healthy("https://example.test")

    with patch(
        "finance_tracker_bot.healthcheck.httpx.get",
        side_effect=httpx.ConnectError("unavailable"),
    ):
        assert not backend_is_healthy("https://example.test")
