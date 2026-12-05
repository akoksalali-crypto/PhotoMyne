"""Hardware-accelerated local ONNX Runtime AI restoration service with singleton ModelManager."""

from __future__ import annotations

import gc
import logging
import os
import sys
import threading
import uuid
from pathlib import Path
from typing import Any

import cv2
import numpy as np

from app.config import settings
from app.services.color_enhance import auto_color_enhance

logger = logging.getLogger(__name__)

try:
    import onnxruntime as ort
except ImportError:  # pragma: no cover - optional runtime guard
    ort = None


PROVIDER_PRIORITY: tuple[str, ...] = (
    "CUDAExecutionProvider",
    "DmlExecutionProvider",
    "CPUExecutionProvider",
)

DOWNLOAD_HINT_CMD = "python scripts/download_models.py"


def _is_test_env() -> bool:
    return (
        "pytest" in sys.modules
        or "unittest" in sys.modules
        or bool(os.getenv("PHOTOMYNE_TEST_MODE"))
    )


class ModelNotAvailableError(RuntimeError):
    """Raised when strict ONNX mode is enabled and required model files are missing."""


def select_execution_providers(available_providers: list[str] | None = None) -> list[str]:
    """Return ONNX execution providers ordered by CUDA -> DirectML -> CPU priority."""
    if available_providers is None:
        if ort is None:
            return []
        available_providers = list(ort.get_available_providers())

    selected = [provider for provider in PROVIDER_PRIORITY if provider in available_providers]
    if selected:
        return selected
    return list(available_providers)


class ModelManager:
    """Thread-safe singleton cache for loaded ONNX InferenceSessions."""

    _instance: ModelManager | None = None
    _lock = threading.Lock()

    def __new__(cls, models_dir: Path | None = None) -> ModelManager:
        if cls._instance is None:
            with cls._lock:
                if cls._instance is None:
                    instance = super().__new__(cls)
                    instance._initialized = False
                    cls._instance = instance
        return cls._instance

    def __init__(self, models_dir: Path | None = None) -> None:
        if self._initialized:
            if models_dir is not None and Path(models_dir) != self.models_dir:
                self.reconfigure(Path(models_dir))
            return

        self.models_dir = Path(models_dir or settings.MODELS_DIR)
        self.models_dir.mkdir(parents=True, exist_ok=True)
        self._sessions: dict[str, Any] = {}
        self._session_meta: dict[str, dict[str, Any]] = {}
        self._gpu_lru: list[str] = []
        self._warned_missing: set[str] = set()
        self._op_lock = threading.Lock()
        self._initialized = True

    def reconfigure(self, models_dir: Path) -> None:
        """Switch models directory and clear cached sessions (useful in tests)."""
        with self._op_lock:
            self.models_dir = Path(models_dir)
            self.models_dir.mkdir(parents=True, exist_ok=True)
            self._sessions.clear()
            self._session_meta.clear()
            self._gpu_lru.clear()
            self._warned_missing.clear()

    def clear(self) -> None:
        """Release cached ONNX sessions on shutdown."""
        with self._op_lock:
            self._sessions.clear()
            self._session_meta.clear()
            self._gpu_lru.clear()

    _CPU_ONLY_MODEL_STEMS: frozenset[str] = frozenset({"lama_fp32", "lama", "scunet_color_real_gan", "scunet"})
    _MAX_GPU_SESSIONS: int = 2
    _HEAVY_MODEL_MIN_BYTES: int = 5 * 1024 * 1024

    _MODEL_STEM_TO_REGISTRY_KEY: dict[str, str] = {
        "gpen_bfr_1024": "face_restore_gpen1024",
        "restoreformer_plus_plus": "face_restore_restoreformer",
        "codeformer": "face_restore",
        "gfpganv1.4": "face_restore_gfpgan",
        "GFPGANv1.4": "face_restore_gfpgan",
        "ddcolor_artistic": "colorize_artistic",
        "ddcolor_modelscope": "colorize",
        "clear_reality_x4": "upscale_clear_reality",
        "ultra_sharp_x4": "upscale_ultra_sharp",
        "realesr-general-x4v3": "upscale",
        "lama_fp32": "scratch_repair",
        "lama": "scratch_repair",
        "scunet_color_real_gan": "denoise_deblur",
        "NAFNet-GoPro-width64_v1": "deblur_nafnet",
    }

    _REGISTRY_KEY_TO_TASK: dict[str, str] = {
        "face_restore_gpen1024": "face_restore",
        "face_restore_restoreformer": "face_restore",
        "face_restore_gfpgan": "face_restore",
        "colorize_artistic": "colorize",
        "upscale_clear_reality": "upscale",
        "upscale_ultra_sharp": "upscale",
    }

    def model_candidates(self) -> dict[str, list[Path]]:
        return {
            "face_restore": [
                self.models_dir / "gpen_bfr_1024.onnx",
                self.models_dir / "restoreformer_plus_plus.onnx",
                self.models_dir / "codeformer.onnx",
                self.models_dir / "GFPGANv1.4.onnx",
                self.models_dir / "gfpgan_1.4.onnx",
            ],
            "colorize": [
                self.models_dir / "ddcolor_artistic.onnx",
                self.models_dir / "ddcolor_modelscope.onnx",
                self.models_dir / "ddcolor.onnx",
            ],
            "upscale": [
                self.models_dir / "clear_reality_x4.onnx",
                self.models_dir / "ultra_sharp_x4.onnx",
                self.models_dir / "realesr-general-x4v3.onnx",
                self.models_dir / "realesrgan_x4.onnx",
                self.models_dir / "realesrgan_x2.onnx",
            ],
            "face_detector": [
                self.models_dir / "face_detection_yunet_2023mar.onnx",
            ],
            "scratch_repair": [
                self.models_dir / "lama_fp32.onnx",
                self.models_dir / "lama.onnx",
            ],
            "denoise_deblur": [
                self.models_dir / "scunet_color_real_gan.onnx",
                self.models_dir / "scunet.onnx",
            ],
            "deblur_nafnet": [
                self.models_dir / "NAFNet-GoPro-width64_v1.onnx",
                self.models_dir / "nafnet_deblur.onnx",
            ],
        }

    def missing_model_message(self, task: str) -> str:
        expected = ", ".join(p.name for p in self.model_candidates().get(task, []))
        return (
            f"'{task}' icin ONNX model dosyasi henuz hazir degil (beklenen: [{expected}] -> {self.models_dir}). "
            f"Model arka planda otomatik indiriliyor. Dilerseniz '{DOWNLOAD_HINT_CMD}' komutuyla manuel de indirebilirsiniz."
        )

    def _trigger_background_download(self, download_key: str) -> None:
        try:
            from app.services.model_downloader import model_downloader

            if (
                settings.AUTO_DOWNLOAD_MODELS
                and not _is_test_env()
                and not model_downloader.is_model_downloading(download_key)
            ):
                model_downloader.start_download_async(
                    [download_key],
                    on_complete_callback=lambda t: self.reload_session(t),
                )
        except Exception:
            pass

    def _touch_gpu_lru(self, cache_key: str) -> None:
        if cache_key in self._gpu_lru:
            self._gpu_lru.remove(cache_key)
            self._gpu_lru.append(cache_key)

    def _evict_gpu_sessions_if_needed(self, exclude_key: str | None = None) -> None:
        evicted = False
        while len(self._gpu_lru) >= self._MAX_GPU_SESSIONS:
            evict_idx = next(
                (idx for idx, key in enumerate(self._gpu_lru) if key != exclude_key),
                None,
            )
            if evict_idx is None:
                break
            evict_key = self._gpu_lru.pop(evict_idx)
            self._sessions.pop(evict_key, None)
            self._session_meta.pop(evict_key, None)
            evicted = True
        if evicted:
            gc.collect()

    def reload_session(self, task: str) -> tuple[Any | None, str | None]:
        """Evict cached session so the next foreground call lazily reloads from disk."""
        base_task = self._REGISTRY_KEY_TO_TASK.get(task, task)
        evicted = False
        with self._op_lock:
            for key in [k for k in self._sessions if k == base_task or k.startswith(f"{base_task}:")]:
                self._sessions.pop(key, None)
                self._session_meta.pop(key, None)
                if key in self._gpu_lru:
                    self._gpu_lru.remove(key)
                evicted = True
            self._warned_missing.discard(base_task)
        if evicted:
            gc.collect()
        return None, None

    def get_session(
        self,
        task: str,
        auto_download: bool = True,
        preferred_model: str | None = None,
    ) -> tuple[Any | None, str | None]:
        """Return cached ONNX InferenceSession for task, lazily loading it if present on disk."""
        clean_pref = (preferred_model or "").strip()
        if clean_pref.lower() == "auto":
            clean_pref = ""

        with self._op_lock:
            if clean_pref:
                pref_cache_key = f"{task}:{clean_pref}"
                if pref_cache_key in self._sessions:
                    self._touch_gpu_lru(pref_cache_key)
                    return self._sessions[pref_cache_key], self._session_meta[pref_cache_key]["model_name"]

                pref_name = Path(clean_pref).stem
                pref_path = self.models_dir / f"{pref_name}.onnx"
                if pref_path.is_file() and pref_path.stat().st_size > 0:
                    return self._load_session_for_path(task, pref_cache_key, pref_path)

                if auto_download:
                    dl_key = self._MODEL_STEM_TO_REGISTRY_KEY.get(pref_name)
                    if dl_key:
                        self._trigger_background_download(dl_key)

            if task in self._sessions:
                self._touch_gpu_lru(task)
                return self._sessions[task], self._session_meta[task]["model_name"]

            candidates = self.model_candidates().get(task, [])
            model_path = next((p for p in candidates if p.is_file() and p.stat().st_size > 0), None)
            if model_path is None:
                if auto_download:
                    self._trigger_background_download(task)

                if task not in self._warned_missing:
                    logger.warning(self.missing_model_message(task))
                    self._warned_missing.add(task)
                return None, None

            return self._load_session_for_path(task, task, model_path)

    def _load_session_for_path(
        self,
        task: str,
        cache_key: str,
        model_path: Path,
    ) -> tuple[Any | None, str | None]:
        if ort is None:
            logger.warning("onnxruntime yuklu degil; '%s' icin OpenCV fallback kullaniliyor.", task)
            return None, None

        # YuNet is executed via cv2.FaceDetectorYN rather than raw onnxruntime graph calls
        if task == "face_detector":
            self._sessions[cache_key] = str(model_path)
            self._session_meta[cache_key] = {
                "model_name": model_path.stem,
                "file": model_path.name,
                "providers": ["OpenCV-YuNet"],
                "active_provider": "OpenCV-YuNet",
            }
            return self._sessions[cache_key], model_path.stem

        try:
            is_cpu_only = (
                task in ("scratch_repair", "denoise_deblur")
                or model_path.stem.lower() in self._CPU_ONLY_MODEL_STEMS
            )
            providers = ["CPUExecutionProvider"] if is_cpu_only else select_execution_providers()
            sess_opts = ort.SessionOptions()
            sess_opts.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_ALL
            sess_opts.log_severity_level = 3

            is_heavy = model_path.stat().st_size >= self._HEAVY_MODEL_MIN_BYTES
            if "DmlExecutionProvider" in providers:
                sess_opts.enable_mem_pattern = False
                sess_opts.execution_mode = ort.ExecutionMode.ORT_SEQUENTIAL
                if is_heavy:
                    self._evict_gpu_sessions_if_needed(exclude_key=cache_key)

            session = ort.InferenceSession(str(model_path), sess_options=sess_opts, providers=providers)
            active_providers = list(session.get_providers())
            active_provider = active_providers[0] if active_providers else "CPUExecutionProvider"
            self._sessions[cache_key] = session
            self._session_meta[cache_key] = {
                "model_name": model_path.stem,
                "file": model_path.name,
                "providers": active_providers,
                "active_provider": active_provider,
            }
            if active_provider == "DmlExecutionProvider" and is_heavy:
                if cache_key in self._gpu_lru:
                    self._gpu_lru.remove(cache_key)
                self._gpu_lru.append(cache_key)
            elif cache_key in self._gpu_lru:
                self._gpu_lru.remove(cache_key)

            logger.info(
                "ONNX modeli yuklendi: %s (saglayici: %s)",
                model_path.name,
                active_provider,
            )
            return session, model_path.stem
        except Exception as exc:  # pragma: no cover - defensive guard
            logger.warning("ONNX modeli yuklenemedi (%s): %s. OpenCV fallback aktif.", model_path, exc)
            return None, None

    def _cache_key(self, task: str, preferred_model: str | None = None) -> str:
        clean_pref = (preferred_model or "").strip()
        if clean_pref and clean_pref.lower() != "auto":
            cand = f"{task}:{clean_pref}"
            if cand in self._sessions:
                return cand
        return task

    def get_task_provider(self, task: str, preferred_model: str | None = None) -> str | None:
        """Return the active execution provider for a loaded task, if any."""
        with self._op_lock:
            key = self._cache_key(task, preferred_model)
            meta = self._session_meta.get(key)
            return meta.get("active_provider") if meta else None

    def fallback_to_cpu(self, task: str, preferred_model: str | None = None) -> tuple[Any | None, str | None]:
        """Reload an ONNX model onto CPUExecutionProvider after a GPU runtime error."""
        with self._op_lock:
            if ort is None or task == "face_detector":
                return None, None
            cache_key = self._cache_key(task, preferred_model)
            meta = self._session_meta.get(cache_key, {})
            if meta.get("active_provider") == "CPUExecutionProvider":
                return None, None

            model_path: Path | None = None
            if meta.get("file"):
                candidate = self.models_dir / str(meta["file"])
                if candidate.is_file() and candidate.stat().st_size > 0:
                    model_path = candidate
            if model_path is None:
                candidates = self.model_candidates().get(task, [])
                model_path = next((p for p in candidates if p.is_file() and p.stat().st_size > 0), None)
            if model_path is None:
                return None, None

            try:
                sess_opts = ort.SessionOptions()
                sess_opts.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_ALL
                sess_opts.log_severity_level = 3
                session = ort.InferenceSession(
                    str(model_path),
                    sess_options=sess_opts,
                    providers=["CPUExecutionProvider"],
                )
                self._sessions[cache_key] = session
                self._session_meta[cache_key] = {
                    "model_name": model_path.stem,
                    "file": model_path.name,
                    "providers": ["CPUExecutionProvider"],
                    "active_provider": "CPUExecutionProvider",
                }
                if cache_key in self._gpu_lru:
                    self._gpu_lru.remove(cache_key)
                    gc.collect()
                logger.warning(
                    "'%s' GPU uzerinde calistirilamadi; CPUExecutionProvider ile yeniden deneniyor.",
                    task,
                )
                return session, model_path.stem
            except Exception as exc:  # pragma: no cover - defensive guard
                logger.warning("CPU ONNX yedek oturumu olusturulamadi (%s): %s", task, exc)
                return None, None

    def preload_models(self) -> dict[str, dict[str, Any]]:
        """Warm up all available ONNX models at FastAPI startup."""
        for task in ("face_restore", "colorize", "upscale", "face_detector", "scratch_repair", "denoise_deblur", "deblur_nafnet"):
            self.get_session(task, auto_download=False)
        return self.get_status()

    def get_active_provider(self) -> str:
        """Return the highest-priority execution provider active on this machine."""
        for meta in self._session_meta.values():
            prov = meta.get("active_provider")
            if prov and prov != "OpenCV-YuNet":
                return prov
        providers = select_execution_providers()
        return providers[0] if providers else "OpenCVFallback"

    def get_status(self) -> dict[str, dict[str, Any]]:
        """Report disk availability, loaded status, and active provider per model task."""
        status: dict[str, dict[str, Any]] = {}
        for task, paths in self.model_candidates().items():
            found = next((p for p in paths if p.is_file() and p.stat().st_size > 0), None)
            loaded_meta = self._session_meta.get(task)
            status[task] = {
                "available": found is not None,
                "loaded": task in self._sessions,
                "active_file": found.name if found else None,
                "expected_files": [p.name for p in paths],
                "active_provider": loaded_meta["active_provider"] if loaded_meta else None,
                "mode": "onnx" if (found is not None and ort is not None) else "opencv_fallback",
            }
        return status


model_manager = ModelManager()


class AIRestorerService:
    """Runs local ONNX AI pipelines (CodeFormer/GFPGAN, DDColor, Real-ESRGAN) with OpenCV fallbacks."""

    def __init__(self, models_dir: Path | None = None, manager: ModelManager | None = None) -> None:
        self._pipeline_lock = threading.RLock()
        if manager is not None:
            self.manager = manager
        elif models_dir is not None:
            self.manager = ModelManager()
            self.manager.reconfigure(Path(models_dir))
        else:
            self.manager = model_manager

    def get_model_status(self) -> dict[str, dict[str, Any]]:
        return self.manager.get_status()

    def get_active_provider(self) -> str:
        return self.manager.get_active_provider()

    @staticmethod
    def _unsharp_mask(image_bgr: np.ndarray, sigma: float = 1.15, amount: float = 0.55) -> np.ndarray:
        blurred = cv2.GaussianBlur(image_bgr, (0, 0), sigma)
        sharpened = cv2.addWeighted(image_bgr, 1.0 + amount, blurred, -amount, 0.0)
        return np.clip(sharpened, 0, 255).astype(np.uint8)

    @staticmethod
    def _feathered_face_blend(base_bgr: np.ndarray, restored_roi: np.ndarray, box: tuple[int, int, int, int]) -> np.ndarray:
        """Blend restored face ROI smoothly using an elliptical Gaussian alpha mask (with Poisson check)."""
        x0, y0, x1, y1 = box
        roi_h = y1 - y0
        roi_w = x1 - x0
        if roi_h < 8 or roi_w < 8:
            return base_bgr

        resized_roi = cv2.resize(restored_roi, (roi_w, roi_h), interpolation=cv2.INTER_CUBIC)
        mask = np.zeros((roi_h, roi_w), dtype=np.float32)
        center = (roi_w // 2, roi_h // 2)
        axes = (max(2, int(roi_w * 0.42)), max(2, int(roi_h * 0.44)))
        cv2.ellipse(mask, center, axes, 0, 0, 360, 1.0, -1)

        k_w = max(5, (roi_w // 6) | 1)
        k_h = max(5, (roi_h // 6) | 1)
        alpha = cv2.GaussianBlur(mask, (k_w, k_h), 0)[..., None]

        out = base_bgr.copy()
        orig_roi = out[y0:y1, x0:x1].astype(np.float32)
        blended = (resized_roi.astype(np.float32) * alpha) + (orig_roi * (1.0 - alpha))
        out[y0:y1, x0:x1] = np.clip(blended, 0, 255).astype(np.uint8)
        return out

    def _detect_faces(self, image_bgr: np.ndarray) -> list[tuple[int, int, int, int]]:
        """Detect face bounding boxes using YuNet ONNX if present, else Haar Cascade."""
        h, w = image_bgr.shape[:2]
        yunet_path, _ = self.manager.get_session("face_detector")
        if yunet_path and hasattr(cv2, "FaceDetectorYN"):
            try:
                detector = cv2.FaceDetectorYN.create(
                    str(yunet_path),
                    "",
                    (w, h),
                    score_threshold=0.65,
                    nms_threshold=0.3,
                    top_k=50,
                )
                _, faces_arr = detector.detect(image_bgr)
                if faces_arr is not None and len(faces_arr) > 0:
                    boxes = []
                    for row in faces_arr:
                        fx, fy, fw, fh = int(row[0]), int(row[1]), int(row[2]), int(row[3])
                        if fw >= 20 and fh >= 20:
                            boxes.append((max(0, fx), max(0, fy), fw, fh))
                    if boxes:
                        return boxes
            except Exception as exc:
                logger.warning("YuNet yuz tespiti basarisiz (%s); Haar Cascade deneniyor.", exc)

        gray = cv2.cvtColor(image_bgr, cv2.COLOR_BGR2GRAY)
        cascade_path = Path(cv2.data.haarcascades) / "haarcascade_frontalface_default.xml"
        if cascade_path.is_file():
            cascade = cv2.CascadeClassifier(str(cascade_path))
            detected = cascade.detectMultiScale(gray, scaleFactor=1.1, minNeighbors=4, minSize=(32, 32))
            return [tuple(map(int, box)) for box in detected]
        return []

    def _run_face_onnx_patch(
        self,
        session: Any,
        face_bgr: np.ndarray,
        is_codeformer: bool,
        model_name: str | None = None,
    ) -> np.ndarray:
        """Align a face patch to the model's expected resolution (512/1024/2048), run ONNX, and return BGR."""
        input_meta = session.get_inputs()[0]
        in_shape = getattr(input_meta, "shape", None) or []
        default_dim = 1024 if (model_name and "1024" in model_name) else 512
        target_h = in_shape[2] if len(in_shape) == 4 and isinstance(in_shape[2], int) and in_shape[2] > 0 else default_dim
        target_w = in_shape[3] if len(in_shape) == 4 and isinstance(in_shape[3], int) and in_shape[3] > 0 else default_dim

        aligned = cv2.resize(face_bgr, (target_w, target_h), interpolation=cv2.INTER_CUBIC)
        rgb = cv2.cvtColor(aligned, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
        rgb = (rgb - 0.5) / 0.5  # [-1, 1] normalization expected by CodeFormer, GFPGAN, GPEN, RestoreFormer
        nchw = np.transpose(rgb, (2, 0, 1))[None, ...]

        feeds: dict[str, Any] = {input_meta.name: nchw}
        for extra in session.get_inputs()[1:]:
            if extra.name in {"w", "weight", "fidelity"} or is_codeformer:
                feeds[extra.name] = np.array([0.7], dtype=np.float64)

        out_tensor = np.asarray(session.run(None, feeds)[0], dtype=np.float32)
        if out_tensor.ndim == 4:
            out_tensor = out_tensor[0]
        out_hwc = np.transpose(out_tensor, (1, 2, 0)) if out_tensor.shape[0] in (1, 3) else out_tensor
        if float(np.min(out_hwc)) < -0.05:
            out_hwc = (out_hwc * 0.5) + 0.5
        out_u8 = np.clip(out_hwc * 255.0, 0.0, 255.0).astype(np.uint8)
        return cv2.cvtColor(out_u8, cv2.COLOR_RGB2BGR)

    def _exec_face_restore_onnx(
        self,
        session: Any,
        model_name: str | None,
        image_bgr: np.ndarray,
        faces: list[tuple[int, int, int, int]],
    ) -> tuple[np.ndarray, str]:
        h, w = image_bgr.shape[:2]
        is_codeformer = "codeformer" in (model_name or "").lower()
        result = image_bgr.copy()
        if faces:
            for fx, fy, fw, fh in faces:
                pad_x = int(fw * 0.25)
                pad_y = int(fh * 0.28)
                x0 = max(0, fx - pad_x)
                y0 = max(0, fy - pad_y)
                x1 = min(w, fx + fw + pad_x)
                y1 = min(h, fy + fh + pad_y)
                patch = result[y0:y1, x0:x1]
                restored_patch = self._run_face_onnx_patch(session, patch, is_codeformer, model_name=model_name)
                result = self._feathered_face_blend(result, restored_patch, (x0, y0, x1, y1))
        else:
            restored_full = self._run_face_onnx_patch(session, result, is_codeformer, model_name=model_name)
            result = cv2.resize(restored_full, (w, h), interpolation=cv2.INTER_CUBIC)
        return result, f"onnx:{model_name}"

    def restore_faces(
        self,
        image_bgr: np.ndarray,
        strict_onnx: bool = False,
        preferred_model: str | None = None,
    ) -> tuple[np.ndarray, str]:
        """Detect faces, restore patches with GPEN/RestoreFormer/CodeFormer/GFPGAN ONNX, and blend smoothly."""
        session, model_name = self.manager.get_session("face_restore", preferred_model=preferred_model)
        if session is None and strict_onnx:
            raise ModelNotAvailableError(self.manager.missing_model_message("face_restore"))

        h, w = image_bgr.shape[:2]
        faces = self._detect_faces(image_bgr)

        if session is not None:
            try:
                return self._exec_face_restore_onnx(session, model_name, image_bgr, faces)
            except Exception as exc:
                logger.warning("ONNX yuz restorasyonu basarisiz (%s).", exc)
                cpu_session, cpu_model_name = self.manager.fallback_to_cpu(
                    "face_restore",
                    preferred_model=preferred_model,
                )
                if cpu_session is not None:
                    try:
                        return self._exec_face_restore_onnx(cpu_session, cpu_model_name, image_bgr, faces)
                    except Exception as cpu_exc:
                        logger.warning("CPU ONNX yuz restorasyonu da basarisiz (%s); OpenCV fallback uygulaniyor.", cpu_exc)

        # OpenCV fallback
        result = image_bgr.copy()
        if faces:
            for fx, fy, fw, fh in faces:
                pad_x = int(fw * 0.2)
                pad_y = int(fh * 0.25)
                x0 = max(0, fx - pad_x)
                y0 = max(0, fy - pad_y)
                x1 = min(w, fx + fw + pad_x)
                y1 = min(h, fy + fh + pad_y)
                roi = result[y0:y1, x0:x1]
                smooth = cv2.bilateralFilter(roi, d=7, sigmaColor=40, sigmaSpace=40)
                enhanced = cv2.detailEnhance(smooth, sigma_s=8, sigma_r=0.12)
                blended = cv2.addWeighted(roi, 0.35, enhanced, 0.65, 0.0)
                result = self._feathered_face_blend(result, self._unsharp_mask(blended, 1.0, 0.5), (x0, y0, x1, y1))
        else:
            smooth = cv2.bilateralFilter(result, d=5, sigmaColor=30, sigmaSpace=30)
            result = self._unsharp_mask(smooth, sigma=1.1, amount=0.45)

        return result, "fallback:opencv_detail"

    def _exec_colorize_onnx(
        self,
        session: Any,
        model_name: str | None,
        orig_l: np.ndarray,
        orig_w: int,
        orig_h: int,
    ) -> tuple[np.ndarray, str]:
        input_meta = session.get_inputs()[0]
        in_shape = input_meta.shape
        target_h = in_shape[2] if len(in_shape) == 4 and isinstance(in_shape[2], int) and in_shape[2] > 0 else 512
        target_w = in_shape[3] if len(in_shape) == 4 and isinstance(in_shape[3], int) and in_shape[3] > 0 else 512
        in_ch = in_shape[1] if len(in_shape) == 4 and isinstance(in_shape[1], int) else 3

        l_resized = cv2.resize(orig_l, (target_w, target_h), interpolation=cv2.INTER_AREA)
        if in_ch == 1:
            tensor_in = (l_resized.astype(np.float32) / 255.0)[None, None, ...]
        else:
            gray_rgb = cv2.cvtColor(l_resized, cv2.COLOR_GRAY2RGB).astype(np.float32) / 255.0
            tensor_in = np.transpose(gray_rgb, (2, 0, 1))[None, ...]

        out_tensor = np.asarray(session.run(None, {input_meta.name: tensor_in})[0], dtype=np.float32)
        if out_tensor.ndim == 4:
            out_tensor = out_tensor[0]
        out_hwc = np.transpose(out_tensor, (1, 2, 0)) if out_tensor.shape[0] in (2, 3) else out_tensor

        if out_hwc.shape[2] == 2:
            ab = out_hwc
            if float(np.max(np.abs(ab))) <= 1.5:
                ab = ab * 127.0
            ab_u8 = np.clip(ab + 128.0, 0.0, 255.0).astype(np.uint8)
            ab_resized = cv2.resize(ab_u8, (orig_w, orig_h), interpolation=cv2.INTER_CUBIC)
            a_chan, b_chan = ab_resized[:, :, 0], ab_resized[:, :, 1]
        else:
            if float(np.min(out_hwc)) < -0.05:
                out_hwc = (out_hwc * 0.5) + 0.5
            rgb_u8 = np.clip(out_hwc * 255.0, 0.0, 255.0).astype(np.uint8)
            pred_bgr = cv2.cvtColor(rgb_u8, cv2.COLOR_RGB2BGR)
            pred_lab = cv2.cvtColor(pred_bgr, cv2.COLOR_BGR2LAB)
            pred_lab_full = cv2.resize(pred_lab, (orig_w, orig_h), interpolation=cv2.INTER_CUBIC)
            a_chan = pred_lab_full[:, :, 1]
            b_chan = pred_lab_full[:, :, 2]

        merged_lab = cv2.merge((orig_l, a_chan, b_chan))
        colorized_bgr = cv2.cvtColor(merged_lab, cv2.COLOR_LAB2BGR)
        return colorized_bgr, f"onnx:{model_name}"

    def colorize_bw(
        self,
        image_bgr: np.ndarray,
        strict_onnx: bool = False,
        preferred_model: str | None = None,
    ) -> tuple[np.ndarray, str]:
        """Colorize B&W image by feeding L channel to DDColor ONNX and merging predicted AB with orig L."""
        session, model_name = self.manager.get_session("colorize", preferred_model=preferred_model)
        if session is None and strict_onnx:
            raise ModelNotAvailableError(self.manager.missing_model_message("colorize"))

        orig_h, orig_w = image_bgr.shape[:2]
        orig_lab = cv2.cvtColor(image_bgr, cv2.COLOR_BGR2LAB)
        orig_l = orig_lab[:, :, 0]

        if session is not None:
            try:
                return self._exec_colorize_onnx(session, model_name, orig_l, orig_w, orig_h)
            except Exception as exc:
                logger.warning("ONNX renklendirme basarisiz (%s).", exc)
                cpu_session, cpu_model_name = self.manager.fallback_to_cpu(
                    "colorize",
                    preferred_model=preferred_model,
                )
                if cpu_session is not None:
                    try:
                        return self._exec_colorize_onnx(cpu_session, cpu_model_name, orig_l, orig_w, orig_h)
                    except Exception as cpu_exc:
                        logger.warning("CPU ONNX renklendirme da basarisiz (%s); OpenCV LAB fallback uygulaniyor.", cpu_exc)

        # OpenCV fallback: preserve high-res L + luminance-guided warm AB channels
        clahe = cv2.createCLAHE(clipLimit=2.0, tileGridSize=(8, 8))
        l_chan = clahe.apply(orig_l)
        norm_l = l_chan.astype(np.float32) / 255.0
        midtone_mask = np.sin(np.pi * norm_l)
        a_chan = np.clip(128.0 + 10.0 * midtone_mask, 0.0, 255.0).astype(np.uint8)
        b_chan = np.clip(128.0 + 16.0 * midtone_mask - 4.0 * (1.0 - norm_l), 0.0, 255.0).astype(np.uint8)
        bgr = cv2.cvtColor(cv2.merge((l_chan, a_chan, b_chan)), cv2.COLOR_LAB2BGR)
        return bgr, "fallback:opencv_lab_colorize"

    def _tile_process_onnx(
        self,
        session: Any,
        image_bgr: np.ndarray,
        tile_size: int = 256,
        tile_pad: int = 16,
        model_scale: int = 4,
        pad_multiple: int = 1,
    ) -> np.ndarray:
        """Run memory-safe overlapping tile-based ONNX super-resolution inference."""
        h, w = image_bgr.shape[:2]
        out_h, out_w = h * model_scale, w * model_scale
        output_canvas = np.zeros((out_h, out_w, 3), dtype=np.uint8)

        input_meta = session.get_inputs()[0]
        in_shape = input_meta.shape
        fixed_h = in_shape[2] if len(in_shape) == 4 and isinstance(in_shape[2], int) and in_shape[2] > 0 else None
        fixed_w = in_shape[3] if len(in_shape) == 4 and isinstance(in_shape[3], int) and in_shape[3] > 0 else None

        tiles_x = max(1, int(np.ceil(w / tile_size)))
        tiles_y = max(1, int(np.ceil(h / tile_size)))

        for ty in range(tiles_y):
            for tx in range(tiles_x):
                ofs_x = tx * tile_size
                ofs_y = ty * tile_size

                in_start_x = max(ofs_x - tile_pad, 0)
                in_end_x = min(ofs_x + tile_size + tile_pad, w)
                in_start_y = max(ofs_y - tile_pad, 0)
                in_end_y = min(ofs_y + tile_size + tile_pad, h)

                tile = image_bgr[in_start_y:in_end_y, in_start_x:in_end_x]
                tile_h, tile_w = tile.shape[:2]

                # Pad to fixed input size or architectural spatial multiple (e.g. 64 for SCUNet)
                if fixed_h:
                    pad_bottom = max(0, fixed_h - tile_h)
                elif pad_multiple > 1:
                    pad_bottom = (pad_multiple - (tile_h % pad_multiple)) % pad_multiple
                else:
                    pad_bottom = 0

                if fixed_w:
                    pad_right = max(0, fixed_w - tile_w)
                elif pad_multiple > 1:
                    pad_right = (pad_multiple - (tile_w % pad_multiple)) % pad_multiple
                else:
                    pad_right = 0
                if pad_bottom > 0 or pad_right > 0:
                    tile_in = cv2.copyMakeBorder(tile, 0, pad_bottom, 0, pad_right, cv2.BORDER_REFLECT_101)
                else:
                    tile_in = tile

                rgb = cv2.cvtColor(tile_in, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
                nchw = np.transpose(rgb, (2, 0, 1))[None, ...]
                out_tensor = np.asarray(session.run(None, {input_meta.name: nchw})[0], dtype=np.float32)
                if out_tensor.ndim == 4:
                    out_tensor = out_tensor[0]
                out_hwc = np.transpose(out_tensor, (1, 2, 0)) if out_tensor.shape[0] in (1, 3) else out_tensor
                out_u8 = np.clip(out_hwc * 255.0, 0.0, 255.0).astype(np.uint8)
                out_bgr = cv2.cvtColor(out_u8, cv2.COLOR_RGB2BGR)

                # Strip static border padding if applied
                out_bgr = out_bgr[: tile_h * model_scale, : tile_w * model_scale]

                # Strip overlap padding and write exact core region to output canvas
                out_start_x = ofs_x * model_scale
                out_end_x = min(ofs_x + tile_size, w) * model_scale
                out_start_y = ofs_y * model_scale
                out_end_y = min(ofs_y + tile_size, h) * model_scale

                tile_start_x = (ofs_x - in_start_x) * model_scale
                tile_end_x = tile_start_x + (out_end_x - out_start_x)
                tile_start_y = (ofs_y - in_start_y) * model_scale
                tile_end_y = tile_start_y + (out_end_y - out_start_y)

                output_canvas[out_start_y:out_end_y, out_start_x:out_end_x] = out_bgr[
                    tile_start_y:tile_end_y, tile_start_x:tile_end_x
                ]

        return output_canvas

    def _exec_upscale_onnx(
        self,
        session: Any,
        model_name: str | None,
        image_bgr: np.ndarray,
        factor: int,
        tile_size: int,
        tile_pad: int,
    ) -> tuple[np.ndarray, str]:
        max_dim = settings.MAX_UPSCALE_DIMENSION
        h, w = image_bgr.shape[:2]
        if max(h, w) * factor > max_dim:
            max_in = max(16, max_dim // factor)
            ratio = max_in / float(max(h, w))
            image_bgr = cv2.resize(
                image_bgr,
                (max(16, int(round(w * ratio))), max(16, int(round(h * ratio)))),
                interpolation=cv2.INTER_AREA,
            )
            h, w = image_bgr.shape[:2]

        model_scale = 2 if (model_name and "x2" in model_name.lower() and "x4" not in model_name.lower()) else 4
        upscaled = self._tile_process_onnx(
            session,
            image_bgr,
            tile_size=tile_size,
            tile_pad=tile_pad,
            model_scale=model_scale,
        )
        if factor != model_scale:
            target_w = max(16, int(round(w * factor)))
            target_h = max(16, int(round(h * factor)))
            interp = cv2.INTER_AREA if factor < model_scale else cv2.INTER_CUBIC
            upscaled = cv2.resize(upscaled, (target_w, target_h), interpolation=interp)

        max_dim = settings.MAX_UPSCALE_DIMENSION
        if max(upscaled.shape[:2]) > max_dim:
            ratio = max_dim / float(max(upscaled.shape[:2]))
            upscaled = cv2.resize(
                upscaled,
                (max(16, int(round(upscaled.shape[1] * ratio))), max(16, int(round(upscaled.shape[0] * ratio)))),
                interpolation=cv2.INTER_AREA,
            )
        return upscaled, f"onnx:{model_name}"

    def upscale_image(
        self,
        image_bgr: np.ndarray,
        scale: int = 2,
        strict_onnx: bool = False,
        tile_size: int = 256,
        tile_pad: int = 16,
        preferred_model: str | None = None,
    ) -> tuple[np.ndarray, str]:
        """Super-resolve image (2x or 4x) via tile-based ONNX (ClearReality/UltraSharp/Real-ESRGAN) or Lanczos4 fallback."""
        factor = 4 if scale >= 4 else 2
        session, model_name = self.manager.get_session("upscale", preferred_model=preferred_model)
        if session is None and strict_onnx:
            raise ModelNotAvailableError(self.manager.missing_model_message("upscale"))

        h, w = image_bgr.shape[:2]
        if session is not None:
            is_dml = self.manager.get_task_provider("upscale", preferred_model=preferred_model) == "DmlExecutionProvider"
            effective_tile_size = min(tile_size, 128) if is_dml else tile_size
            try:
                return self._exec_upscale_onnx(
                    session,
                    model_name,
                    image_bgr,
                    factor=factor,
                    tile_size=effective_tile_size,
                    tile_pad=tile_pad,
                )
            except Exception as exc:
                logger.warning("ONNX upscale basarisiz (%s).", exc)
                cpu_session, cpu_model_name = self.manager.fallback_to_cpu(
                    "upscale",
                    preferred_model=preferred_model,
                )
                if cpu_session is not None:
                    try:
                        return self._exec_upscale_onnx(
                            cpu_session,
                            cpu_model_name,
                            image_bgr,
                            factor=factor,
                            tile_size=tile_size,
                            tile_pad=tile_pad,
                        )
                    except Exception as cpu_exc:
                        logger.warning("CPU ONNX upscale da basarisiz (%s); Lanczos4 fallback uygulaniyor.", cpu_exc)

        target_w = int(w * factor)
        target_h = int(h * factor)
        max_dim = settings.MAX_UPSCALE_DIMENSION
        if max(target_w, target_h) > max_dim:
            ratio = max_dim / float(max(target_w, target_h))
            target_w = max(16, int(round(target_w * ratio)))
            target_h = max(16, int(round(target_h * ratio)))

        enlarged = cv2.resize(image_bgr, (target_w, target_h), interpolation=cv2.INTER_LANCZOS4)
        denoised = cv2.bilateralFilter(enlarged, d=5, sigmaColor=20, sigmaSpace=20)
        crisp = self._unsharp_mask(denoised, sigma=1.1, amount=0.55)
        return crisp, f"fallback:lanczos4_x{factor}"

    @staticmethod
    def _detect_scratch_mask(image_bgr: np.ndarray) -> np.ndarray:
        """Detect thin bright dust/scratches and dark hairline creases in an image."""
        lab = cv2.cvtColor(image_bgr, cv2.COLOR_BGR2LAB)
        l_chan = lab[:, :, 0]
        kernel = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (9, 9))
        tophat = cv2.morphologyEx(l_chan, cv2.MORPH_TOPHAT, kernel)
        blackhat = cv2.morphologyEx(l_chan, cv2.MORPH_BLACKHAT, kernel)

        raw_mask = np.where((tophat > 38) | (blackhat > 45), 255, 0).astype(np.uint8)
        h, w = l_chan.shape[:2]
        max_comp_area = max(64, int(h * w * 0.005))

        num_labels, labels, stats, _ = cv2.connectedComponentsWithStats(raw_mask, connectivity=8)
        filtered = np.zeros_like(raw_mask)
        for lbl in range(1, num_labels):
            area = int(stats[lbl, cv2.CC_STAT_AREA])
            if 4 <= area <= max_comp_area:
                filtered[labels == lbl] = 255

        if np.count_nonzero(filtered) == 0:
            return filtered
        dilate_kernel = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (3, 3))
        return cv2.dilate(filtered, dilate_kernel, iterations=1)

    def _exec_lama_inpaint(
        self,
        session: Any,
        model_name: str | None,
        image_bgr: np.ndarray,
        mask: np.ndarray,
    ) -> tuple[np.ndarray, str]:
        """Run LaMa ONNX inpainting on detected scratch mask and blend only masked pixels."""
        orig_h, orig_w = image_bgr.shape[:2]
        inputs = session.get_inputs()
        in_shape = getattr(inputs[0], "shape", None) or []
        target_h = in_shape[2] if len(in_shape) == 4 and isinstance(in_shape[2], int) and in_shape[2] > 0 else 512
        target_w = in_shape[3] if len(in_shape) == 4 and isinstance(in_shape[3], int) and in_shape[3] > 0 else 512

        resized_bgr = cv2.resize(image_bgr, (target_w, target_h), interpolation=cv2.INTER_AREA)
        resized_rgb = cv2.cvtColor(resized_bgr, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
        img_tensor = np.transpose(resized_rgb, (2, 0, 1))[None, ...]

        resized_mask = cv2.resize(mask, (target_w, target_h), interpolation=cv2.INTER_NEAREST)
        mask_tensor = (resized_mask > 127).astype(np.float32)[None, None, ...]

        feeds: dict[str, Any] = {}
        for inp in inputs:
            if "mask" in inp.name.lower():
                feeds[inp.name] = mask_tensor
            else:
                feeds[inp.name] = img_tensor
        if len(feeds) < len(inputs):
            feeds[inputs[0].name] = img_tensor
            if len(inputs) > 1:
                feeds[inputs[1].name] = mask_tensor

        out_tensor = np.asarray(session.run(None, feeds)[0], dtype=np.float32)
        if out_tensor.ndim == 4:
            out_tensor = out_tensor[0]
        out_hwc = np.transpose(out_tensor, (1, 2, 0)) if out_tensor.shape[0] in (1, 3) else out_tensor
        if float(np.max(out_hwc)) <= 1.5:
            out_hwc = out_hwc * 255.0
        out_u8 = np.clip(out_hwc, 0.0, 255.0).astype(np.uint8)
        inpainted_bgr = cv2.cvtColor(out_u8, cv2.COLOR_RGB2BGR)
        inpainted_full = cv2.resize(inpainted_bgr, (orig_w, orig_h), interpolation=cv2.INTER_CUBIC)

        result = image_bgr.copy()
        mask_bool = mask > 0
        result[mask_bool] = inpainted_full[mask_bool]
        return result, f"onnx:{model_name}"

    def inpaint_with_mask(
        self,
        image_bgr: np.ndarray,
        mask: np.ndarray,
        strict_onnx: bool = False,
    ) -> tuple[np.ndarray, str]:
        """Inpaint an arbitrary binary mask using LaMa ONNX or OpenCV Telea fallback."""
        if mask is None or int(np.count_nonzero(mask)) == 0:
            return image_bgr.copy(), "noop:empty_mask"

        with self._pipeline_lock:
            session, model_name = self.manager.get_session("scratch_repair")
            if session is None and strict_onnx:
                raise ModelNotAvailableError(self.manager.missing_model_message("scratch_repair"))

            if session is not None:
                try:
                    return self._exec_lama_inpaint(session, model_name, image_bgr, mask)
                except Exception as exc:
                    logger.warning("ONNX inpainting basarisiz (%s).", exc)
                    cpu_session, cpu_model_name = self.manager.fallback_to_cpu("scratch_repair")
                    if cpu_session is not None:
                        try:
                            return self._exec_lama_inpaint(cpu_session, cpu_model_name, image_bgr, mask)
                        except Exception as cpu_exc:
                            logger.warning("CPU ONNX inpainting de basarisiz (%s); OpenCV inpaint uygulaniyor.", cpu_exc)

            repaired = cv2.inpaint(image_bgr, mask, 5, cv2.INPAINT_TELEA)
            return repaired, "fallback:opencv_inpaint"

    def repair_scratches(self, image_bgr: np.ndarray, strict_onnx: bool = False) -> tuple[np.ndarray, str]:
        """Detect dust/scratches/creases and inpaint via LaMa ONNX or OpenCV Telea fallback."""
        mask = self._detect_scratch_mask(image_bgr)
        if int(np.count_nonzero(mask)) == 0:
            return image_bgr.copy(), "noop:no_scratches"
        return self.inpaint_with_mask(image_bgr, mask, strict_onnx=strict_onnx)

    def remove_glare(self, image_bgr: np.ndarray, strict_onnx: bool = False) -> tuple[np.ndarray, str]:
        """Detect specular white glare/reflection regions and recover detail via inpainting."""
        hsv = cv2.cvtColor(image_bgr, cv2.COLOR_BGR2HSV)
        raw = np.where((hsv[:, :, 2] > 235) & (hsv[:, :, 1] < 32), 255, 0).astype(np.uint8)
        h, w = image_bgr.shape[:2]
        max_area = max(128, int(h * w * 0.12))

        num_labels, labels, stats, _ = cv2.connectedComponentsWithStats(raw, connectivity=8)
        mask = np.zeros_like(raw)
        for lbl in range(1, num_labels):
            area = int(stats[lbl, cv2.CC_STAT_AREA])
            if 16 <= area <= max_area:
                mask[labels == lbl] = 255

        if int(np.count_nonzero(mask)) == 0:
            return image_bgr.copy(), "noop:no_glare"

        dilated = cv2.dilate(mask, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (5, 5)), iterations=1)
        inpainted, engine = self.inpaint_with_mask(image_bgr, dilated, strict_onnx=strict_onnx)

        # Smooth edge feathering so recovered regions blend naturally without hard halos
        soft_mask = cv2.GaussianBlur(dilated.astype(np.float32) / 255.0, (9, 9), 0)[..., None]
        blended = (inpainted.astype(np.float32) * soft_mask) + (image_bgr.astype(np.float32) * (1.0 - soft_mask))
        return np.clip(blended, 0, 255).astype(np.uint8), engine

    @staticmethod
    def defade_photo(image_bgr: np.ndarray) -> tuple[np.ndarray, str]:
        """Restore faded/yellowed prints via per-channel percentile stretching and LAB chroma centering."""
        stretched = np.empty_like(image_bgr, dtype=np.float32)
        for ch in range(3):
            channel = image_bgr[:, :, ch].astype(np.float32)
            lo = float(np.percentile(channel, 1.0))
            hi = float(np.percentile(channel, 99.0))
            if hi - lo > 8.0:
                norm = (channel - lo) * (255.0 / (hi - lo))
                stretched[:, :, ch] = np.clip(norm, 0.0, 255.0)
            else:
                stretched[:, :, ch] = channel

        lab = cv2.cvtColor(stretched.astype(np.uint8), cv2.COLOR_BGR2LAB).astype(np.float32)
        for ch in (1, 2):
            mean_val = float(np.mean(lab[:, :, ch]))
            shift = (mean_val - 128.0) * 0.45
            lab[:, :, ch] = np.clip(128.0 + (lab[:, :, ch] - shift - 128.0) * 1.12, 0.0, 255.0)
        restored = cv2.cvtColor(lab.astype(np.uint8), cv2.COLOR_LAB2BGR)
        return restored, "opencv:spectral_defade"

    def _run_tiled_task_onnx(
        self,
        task: str,
        image_bgr: np.ndarray,
        strict_onnx: bool = False,
        tile_size: int = 256,
        tile_pad: int = 16,
    ) -> tuple[np.ndarray, str] | None:
        session, model_name = self.manager.get_session(task)
        if session is None and strict_onnx:
            raise ModelNotAvailableError(self.manager.missing_model_message(task))
        if session is None:
            return None

        is_dml = self.manager.get_task_provider(task) == "DmlExecutionProvider"
        effective_tile = min(tile_size, 128) if is_dml else tile_size
        try:
            out = self._tile_process_onnx(
                session,
                image_bgr,
                tile_size=effective_tile,
                tile_pad=tile_pad,
                model_scale=1,
                pad_multiple=64,
            )
            return out, f"onnx:{model_name}"
        except Exception as exc:
            logger.warning("ONNX '%s' basarisiz (%s).", task, exc)
            cpu_session, cpu_model_name = self.manager.fallback_to_cpu(task)
            if cpu_session is not None:
                try:
                    out = self._tile_process_onnx(
                        cpu_session,
                        image_bgr,
                        tile_size=tile_size,
                        tile_pad=tile_pad,
                        model_scale=1,
                        pad_multiple=64,
                    )
                    return out, f"onnx:{cpu_model_name}"
                except Exception as cpu_exc:
                    logger.warning("CPU ONNX '%s' da basarisiz (%s); OpenCV fallback uygulaniyor.", task, cpu_exc)
        return None

    def denoise_and_deblur(
        self,
        image_bgr: np.ndarray,
        strict_onnx: bool = False,
        tile_size: int = 256,
        tile_pad: int = 16,
    ) -> tuple[np.ndarray, str]:
        """Remove film grain and mild blur via SCUNet ONNX or OpenCV NL-Means fallback."""
        onnx_res = self._run_tiled_task_onnx(
            "denoise_deblur",
            image_bgr,
            strict_onnx=strict_onnx,
            tile_size=tile_size,
            tile_pad=tile_pad,
        )
        if onnx_res is not None:
            return onnx_res

        denoised = cv2.fastNlMeansDenoisingColored(image_bgr, None, 6, 6, 7, 21)
        crisp = self._unsharp_mask(denoised, sigma=0.9, amount=0.35)
        return crisp, "fallback:opencv_nlmeans_deblur"

    def deblur_motion(
        self,
        image_bgr: np.ndarray,
        strict_onnx: bool = False,
        tile_size: int = 256,
        tile_pad: int = 16,
    ) -> tuple[np.ndarray, str]:
        """Recover motion/focus blur via NAFNet ONNX or multi-scale OpenCV edge sharpening."""
        onnx_res = self._run_tiled_task_onnx(
            "deblur_nafnet",
            image_bgr,
            strict_onnx=strict_onnx,
            tile_size=tile_size,
            tile_pad=tile_pad,
        )
        if onnx_res is not None:
            return onnx_res

        detail = cv2.detailEnhance(image_bgr, sigma_s=6, sigma_r=0.10)
        crisp = self._unsharp_mask(detail, sigma=1.25, amount=0.75)
        return crisp, "fallback:opencv_deblur"

    def process_pipeline(
        self,
        image_bgr: np.ndarray,
        output_dir: Path,
        auto_color: bool = False,
        face_restore: bool = False,
        colorize: bool = False,
        upscale: bool = False,
        upscale_factor: int = 2,
        strict_onnx: bool = False,
        face_model: str | None = None,
        colorize_model: str | None = None,
        upscale_model: str | None = None,
        scratch_repair: bool = False,
        denoise_deblur: bool = False,
        glare_remove: bool = False,
        defade_restore: bool = False,
        motion_deblur: bool = False,
    ) -> dict[str, Any]:
        """Run selected restoration steps sequentially and save the output image."""
        if image_bgr is None or image_bgr.size == 0:
            raise ValueError("Gecerli bir goruntu saglanmadi.")

        with self._pipeline_lock:
            return self._process_pipeline_locked(
                image_bgr=image_bgr,
                output_dir=output_dir,
                auto_color=auto_color,
                face_restore=face_restore,
                colorize=colorize,
                upscale=upscale,
                upscale_factor=upscale_factor,
                strict_onnx=strict_onnx,
                face_model=face_model,
                colorize_model=colorize_model,
                upscale_model=upscale_model,
                scratch_repair=scratch_repair,
                denoise_deblur=denoise_deblur,
                glare_remove=glare_remove,
                defade_restore=defade_restore,
                motion_deblur=motion_deblur,
            )

    def _process_pipeline_locked(
        self,
        image_bgr: np.ndarray,
        output_dir: Path,
        auto_color: bool = False,
        face_restore: bool = False,
        colorize: bool = False,
        upscale: bool = False,
        upscale_factor: int = 2,
        strict_onnx: bool = False,
        face_model: str | None = None,
        colorize_model: str | None = None,
        upscale_model: str | None = None,
        scratch_repair: bool = False,
        denoise_deblur: bool = False,
        glare_remove: bool = False,
        defade_restore: bool = False,
        motion_deblur: bool = False,
    ) -> dict[str, Any]:
        output_dir.mkdir(parents=True, exist_ok=True)
        current = image_bgr.copy()
        applied_operations: list[str] = []
        engines_used: dict[str, str] = {}
        warnings: list[str] = []

        def _fallback_warning(task: str) -> str:
            available = self.manager.get_status().get(task, {}).get("available", False)
            if not available:
                return self.manager.missing_model_message(task)
            return f"'{task}' ONNX modeli calistirilamadi; gecici olarak OpenCV yedek motoru kullanildi."

        if scratch_repair:
            current, engine = self.repair_scratches(current, strict_onnx=strict_onnx)
            applied_operations.append("scratch_repair")
            engines_used["scratch_repair"] = engine
            if engine.startswith("fallback:"):
                warnings.append(_fallback_warning("scratch_repair"))

        if glare_remove:
            current, engine = self.remove_glare(current, strict_onnx=strict_onnx)
            applied_operations.append("glare_remove")
            engines_used["glare_remove"] = engine
            if engine.startswith("fallback:"):
                warnings.append(_fallback_warning("scratch_repair"))

        if denoise_deblur:
            current, engine = self.denoise_and_deblur(current, strict_onnx=strict_onnx)
            applied_operations.append("denoise_deblur")
            engines_used["denoise_deblur"] = engine
            if engine.startswith("fallback:"):
                warnings.append(_fallback_warning("denoise_deblur"))

        if motion_deblur:
            current, engine = self.deblur_motion(current, strict_onnx=strict_onnx)
            applied_operations.append("motion_deblur")
            engines_used["motion_deblur"] = engine
            if engine.startswith("fallback:"):
                warnings.append(_fallback_warning("deblur_nafnet"))

        if defade_restore:
            current, engine = self.defade_photo(current)
            applied_operations.append("defade_restore")
            engines_used["defade_restore"] = engine

        if colorize:
            current, engine = self.colorize_bw(
                current,
                strict_onnx=strict_onnx,
                preferred_model=colorize_model,
            )
            applied_operations.append("colorize")
            engines_used["colorize"] = engine
            if engine.startswith("fallback:"):
                warnings.append(_fallback_warning("colorize"))

        if auto_color:
            current = auto_color_enhance(current)
            applied_operations.append("auto_color")
            engines_used["auto_color"] = "opencv:lab_clahe_wb"

        if face_restore:
            current, engine = self.restore_faces(
                current,
                strict_onnx=strict_onnx,
                preferred_model=face_model,
            )
            applied_operations.append("face_restore")
            engines_used["face_restore"] = engine
            if engine.startswith("fallback:"):
                warnings.append(_fallback_warning("face_restore"))

        if upscale:
            current, engine = self.upscale_image(
                current,
                scale=upscale_factor,
                strict_onnx=strict_onnx,
                preferred_model=upscale_model,
            )
            applied_operations.append(f"upscale_{4 if upscale_factor >= 4 else 2}x")
            engines_used["upscale"] = engine
            if engine.startswith("fallback:"):
                warnings.append(_fallback_warning("upscale"))

        filename = f"restored_{uuid.uuid4().hex[:12]}.png"
        out_path = output_dir / filename
        if not cv2.imwrite(str(out_path), current):
            raise IOError(f"Restore edilmis fotograf kaydedilemedi: {out_path}")

        res_h, res_w = current.shape[:2]
        return {
            "result_url": f"/outputs/{filename}",
            "file_path": str(out_path),
            "applied_operations": applied_operations,
            "engines_used": engines_used,
            "active_provider": self.get_active_provider(),
            "warnings": warnings,
            "width": int(res_w),
            "height": int(res_h),
        }


restorer_service = AIRestorerService(manager=model_manager)
