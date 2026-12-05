"""Thread-safe background model downloader with progress tracking and automatic reload."""

from __future__ import annotations

import logging
import os
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any, Callable

from app.config import settings
from scripts.download_models import (
    MODEL_REGISTRY,
    validate_onnx_file,
)

logger = logging.getLogger(__name__)


class _DownloadCancelled(Exception):
    """Internal signal raised when the user cancels active downloads."""


class ModelDownloader:
    """Manages background downloading of ONNX models with progress telemetry."""

    _instance: ModelDownloader | None = None
    _lock = threading.Lock()

    def __new__(cls, models_dir: Path | None = None) -> ModelDownloader:
        if cls._instance is None:
            with cls._lock:
                if cls._instance is None:
                    instance = super().__new__(cls)
                    instance._initialized = False
                    cls._instance = instance
        return cls._instance

    def __init__(self, models_dir: Path | None = None) -> None:
        if getattr(self, "_initialized", False):
            return

        self.models_dir = Path(models_dir or settings.MODELS_DIR)
        self.models_dir.mkdir(parents=True, exist_ok=True)
        self._states: dict[str, dict[str, Any]] = {}
        self._queue: list[str] = []
        self._on_complete_callback: Callable[[str], None] | None = None
        self._cancel_event = threading.Event()
        self._worker_thread: threading.Thread | None = None
        self._state_lock = threading.RLock()
        self._initialized = True
        self.refresh_status()

    def refresh_status(self) -> None:
        """Scan models directory and update idle / ready states."""
        with self._state_lock:
            for key, meta in MODEL_REGISTRY.items():
                target = self.models_dir / meta["filename"]
                is_ready = target.is_file() and target.stat().st_size >= int(meta.get("min_bytes", 1000))
                current = self._states.get(key, {})
                current_status = current.get("status")
                if not is_ready and current_status in {"queued", "downloading", "validating", "failed", "cancelled"}:
                    continue

                self._states[key] = {
                    "task": key,
                    "filename": meta["filename"],
                    "description": meta.get("description", ""),
                    "status": "ready" if is_ready else "not_installed",
                    "progress_pct": 100.0 if is_ready else 0.0,
                    "downloaded_bytes": target.stat().st_size if is_ready else 0,
                    "total_bytes": target.stat().st_size if is_ready else None,
                    "speed_mbps": 0.0,
                    "eta_seconds": 0 if is_ready else None,
                    "active_mirror": None,
                    "error": None,
                    "optional": bool(meta.get("optional", False)),
                }

    def get_status(self) -> dict[str, Any]:
        """Return download status and progress per model."""
        self.refresh_status()
        with self._state_lock:
            items = {k: dict(v) for k, v in self._states.items()}
            active_statuses = {"queued", "downloading", "validating"}
            is_active = any(s.get("status") in active_statuses for s in items.values())
            active_task = next(
                (k for k, s in items.items() if s.get("status") in {"downloading", "validating"}),
                None,
            )
            required_items = [s for s in items.values() if not s.get("optional", False)]
            required_count = len(required_items)
            ready_count = sum(1 for s in required_items if s.get("status") == "ready")
            overall_progress_pct = (
                round(sum(float(s.get("progress_pct", 0.0)) for s in required_items) / required_count, 1)
                if required_count > 0
                else 100.0
            )
            return {
                "is_downloading": is_active,
                "active_task": active_task,
                "ready_count": ready_count,
                "required_count": required_count,
                "overall_progress_pct": overall_progress_pct,
                "models_dir": str(self.models_dir),
                "models": items,
            }

    def is_model_downloading(self, task: str) -> bool:
        with self._state_lock:
            return self._states.get(task, {}).get("status") in {"queued", "downloading", "validating"}

    def is_model_ready(self, task: str) -> bool:
        spec = MODEL_REGISTRY.get(task)
        if not spec:
            return False
        target = self.models_dir / spec["filename"]
        min_bytes = int(spec.get("min_bytes", 1000))
        return target.is_file() and target.stat().st_size >= min_bytes

    def start_download_async(
        self,
        tasks: list[str] | None = None,
        force: bool = False,
        on_complete_callback: Callable[[str], None] | None = None,
    ) -> dict[str, Any]:
        """Initiate background thread to download requested or missing models."""
        with self._state_lock:
            self._cancel_event.clear()
            if on_complete_callback is not None:
                self._on_complete_callback = on_complete_callback

            available_keys = list(MODEL_REGISTRY.keys())
            target_keys = tasks or [k for k in available_keys if not MODEL_REGISTRY[k].get("optional", False)]

            new_keys: list[str] = []
            for k in target_keys:
                if k not in MODEL_REGISTRY:
                    continue
                already_queued = k in self._queue
                currently_active = self._states.get(k, {}).get("status") in {"queued", "downloading", "validating"}
                if (force or not self.is_model_ready(k)) and not already_queued and not currently_active:
                    new_keys.append(k)
                    self._queue.append(k)
                    self._states[k] = {
                        "task": k,
                        "filename": MODEL_REGISTRY[k]["filename"],
                        "description": MODEL_REGISTRY[k].get("description", ""),
                        "status": "queued",
                        "progress_pct": 0.0,
                        "downloaded_bytes": 0,
                        "total_bytes": None,
                        "speed_mbps": 0.0,
                        "eta_seconds": None,
                        "active_mirror": None,
                        "error": None,
                        "optional": bool(MODEL_REGISTRY[k].get("optional", False)),
                    }

            if self._worker_thread is not None and self._worker_thread.is_alive():
                if new_keys:
                    return {
                        "started": True,
                        "queued_models": new_keys,
                        "message": f"{len(new_keys)} model indirme kuyruguna eklendi.",
                    }
                return {
                    "started": False,
                    "message": "Indirme islemi zaten devam ediyor.",
                    "status": self.get_status(),
                }

            if not self._queue:
                return {
                    "started": False,
                    "message": "Tum secilen modeller zaten mevcut.",
                    "status": self.get_status(),
                }

            self._worker_thread = threading.Thread(
                target=self._run_download_worker,
                daemon=True,
                name="PhotoMyne-ModelDownloader",
            )
            self._worker_thread.start()

            return {
                "started": True,
                "queued_models": list(new_keys),
                "message": f"{len(new_keys)} model arka planda indirilmeye baslandi.",
            }

    def cancel_downloads(self) -> dict[str, Any]:
        """Cancel active and queued downloads while keeping partial .part files for resume."""
        with self._state_lock:
            self._cancel_event.set()
            self._queue.clear()
            for key, st in self._states.items():
                if st.get("status") in {"queued", "downloading"}:
                    st.update(
                        {
                            "status": "cancelled",
                            "speed_mbps": 0.0,
                            "eta_seconds": None,
                            "error": None,
                        }
                    )
                    self._states[key] = st
            return {
                "cancelled": True,
                "status": self.get_status(),
            }

    def _run_download_worker(self) -> None:
        while True:
            with self._state_lock:
                if self._cancel_event.is_set() or not self._queue:
                    break
                key = self._queue.pop(0)
                cb = self._on_complete_callback
                st = self._states.get(key, {})
                st.update(
                    {
                        "status": "downloading",
                        "progress_pct": 0.0,
                        "downloaded_bytes": 0,
                        "speed_mbps": 0.0,
                        "eta_seconds": None,
                        "error": None,
                    }
                )
                self._states[key] = st

            logger.info("Model indirme gorevi baslatildi: %s", key)
            spec = MODEL_REGISTRY[key]
            dest_path = self.models_dir / spec["filename"]
            urls = spec["urls"]

            def _progress_cb(downloaded: int, total: int | None, speed: float, target_key: str = key) -> None:
                eta: int | None = None
                if total and total > downloaded and speed > 0.01:
                    eta = int((total - downloaded) / (speed * 1024 * 1024))
                with self._state_lock:
                    st = self._states.get(target_key, {})
                    pct = min(100.0, (downloaded / total * 100.0)) if (total and total > 0) else 0.0
                    st.update(
                        {
                            "status": "downloading",
                            "downloaded_bytes": downloaded,
                            "total_bytes": total,
                            "progress_pct": round(pct, 1),
                            "speed_mbps": round(speed, 2),
                            "eta_seconds": eta,
                        }
                    )
                    self._states[target_key] = st

            try:
                self._download_file(urls, dest_path, _progress_cb)
                with self._state_lock:
                    self._states[key].update(
                        {
                            "status": "validating",
                            "progress_pct": 100.0,
                            "eta_seconds": 0,
                        }
                    )
                validate_onnx_file(dest_path)

                with self._state_lock:
                    self._states[key].update(
                        {
                            "status": "ready",
                            "progress_pct": 100.0,
                            "downloaded_bytes": dest_path.stat().st_size,
                            "total_bytes": dest_path.stat().st_size,
                            "speed_mbps": 0.0,
                            "eta_seconds": 0,
                            "error": None,
                        }
                    )
                logger.info("Model basariyla indirildi ve dogrulandi: %s", spec["filename"])

                if cb is not None:
                    try:
                        cb(key)
                    except Exception as cb_err:
                        logger.warning("Model tamamlama callback hatasi (%s): %s", key, cb_err)

            except _DownloadCancelled:
                logger.info("Model indirme kullanici tarafindan iptal edildi: %s", key)
                with self._state_lock:
                    self._states[key].update(
                        {
                            "status": "cancelled",
                            "speed_mbps": 0.0,
                            "eta_seconds": None,
                            "error": None,
                        }
                    )
                break
            except Exception as exc:
                logger.error("Model indirilemedi (%s): %s", key, exc)
                with self._state_lock:
                    self._states[key].update(
                        {
                            "status": "failed",
                            "speed_mbps": 0.0,
                            "eta_seconds": None,
                            "error": str(exc),
                        }
                    )

    def _download_file(
        self,
        urls: list[str],
        dest_path: Path,
        progress_cb: Callable[[int, int | None, float], None],
        timeout: int = 60,
    ) -> None:
        dest_path.parent.mkdir(parents=True, exist_ok=True)
        temp_path = dest_path.with_suffix(dest_path.suffix + ".part")
        last_error: Exception | None = None

        for url in urls:
            if self._cancel_event.is_set():
                raise _DownloadCancelled()
            try:
                existing = temp_path.stat().st_size if temp_path.is_file() else 0
                headers = {"User-Agent": "PhotoMyne-ModelDownloader/1.0"}
                if existing > 0:
                    headers["Range"] = f"bytes={existing}-"

                req = urllib.request.Request(url, headers=headers)
                with urllib.request.urlopen(req, timeout=timeout) as response:
                    status_code = getattr(response, "status", response.getcode())
                    is_resume = existing > 0 and status_code == 206

                    total_bytes: int | None = None
                    content_range = response.headers.get("Content-Range")
                    if is_resume and content_range and "/" in content_range:
                        total_part = content_range.rsplit("/", 1)[-1].strip()
                        if total_part.isdigit():
                            total_bytes = int(total_part)

                    total_hdr = response.headers.get("Content-Length")
                    if total_bytes is None and total_hdr and total_hdr.isdigit():
                        total_bytes = existing + int(total_hdr) if is_resume else int(total_hdr)

                    base_downloaded = existing if is_resume else 0
                    downloaded = base_downloaded
                    start = time.monotonic()
                    last_update = 0.0
                    open_mode = "ab" if is_resume else "wb"

                    with open(temp_path, open_mode) as fh:
                        while True:
                            if self._cancel_event.is_set():
                                raise _DownloadCancelled()
                            chunk = response.read(1024 * 256)
                            if not chunk:
                                break
                            fh.write(chunk)
                            downloaded += len(chunk)
                            now = time.monotonic()
                            if now - last_update >= 0.25:
                                elapsed = now - start
                                session_bytes = downloaded - base_downloaded
                                speed = (session_bytes / (1024 * 1024) / elapsed) if elapsed > 0.05 else 0.0
                                progress_cb(downloaded, total_bytes, speed)
                                last_update = now

                if temp_path.stat().st_size == 0:
                    raise IOError(f"Indirilen dosya bos: {url}")
                os.replace(temp_path, dest_path)
                return
            except _DownloadCancelled:
                raise
            except urllib.error.HTTPError as exc:
                last_error = exc
                if exc.code == 416 and temp_path.exists():
                    try:
                        temp_path.unlink(missing_ok=True)
                    except OSError:
                        pass
                logger.warning("Mirror baglanti basarisiz (%s): %s", url, exc)
            except Exception as exc:
                last_error = exc
                if temp_path.exists() and temp_path.stat().st_size == 0:
                    try:
                        temp_path.unlink(missing_ok=True)
                    except OSError:
                        pass
                logger.warning("Mirror baglanti basarisiz (%s): %s", url, exc)

        raise RuntimeError(f"Model indirilemedi ({dest_path.name}): {last_error}")


model_downloader = ModelDownloader()
