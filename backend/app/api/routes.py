"""FastAPI routes for PhotoMyne album scanning, manual crop, and AI restoration."""

from __future__ import annotations

import asyncio
import io
import json
import uuid
from pathlib import Path
from typing import Any

import cv2
import numpy as np
from fastapi import APIRouter, File, HTTPException, Request, UploadFile
from fastapi.responses import Response
from PIL import Image
from pydantic import BaseModel, Field

from app.config import settings
from app.services.ai_restorer import (
    DOWNLOAD_HINT_CMD,
    PROVIDER_PRIORITY,
    ModelNotAvailableError,
    model_manager,
    restorer_service,
    select_execution_providers,
)
from app.services.model_downloader import model_downloader
from app.services.multi_crop import detect_and_crop_photos, manual_perspective_crop

router = APIRouter()


class ManualCropRequest(BaseModel):
    scan_id: str | None = None
    image_url: str | None = None
    photo_id: str | None = None
    corners: list[list[float]] = Field(..., min_length=4, max_length=4)


def _validate_upscale_factor(value: int) -> int:
    if value not in (2, 4):
        raise ValueError("upscale_factor yalnizca 2 veya 4 olabilir.")
    return value


try:
    from pydantic import field_validator as _field_validator  # pydantic v2
except Exception:  # pragma: no cover
    _field_validator = None  # type: ignore[assignment]
try:
    from pydantic import validator as _validator  # pydantic v1
except Exception:  # pragma: no cover
    _validator = None  # type: ignore[assignment]


class EnhanceRequest(BaseModel):
    image_url: str | None = None
    auto_color: bool = False
    face_restore: bool = False
    colorize: bool = False
    upscale: bool = False
    upscale_factor: int = 2
    strict_onnx: bool = False
    face_model: str | None = None
    colorize_model: str | None = None
    upscale_model: str | None = None
    scratch_repair: bool = False
    denoise_deblur: bool = False
    glare_remove: bool = False
    defade_restore: bool = False
    motion_deblur: bool = False

    if _field_validator is not None:
        @_field_validator("upscale_factor")
        @classmethod
        def _check_upscale_factor(cls, value: int) -> int:
            return _validate_upscale_factor(int(value))
    elif _validator is not None:  # pragma: no cover
        @_validator("upscale_factor")
        def _check_upscale_factor_v1(cls, value: int) -> int:
            return _validate_upscale_factor(int(value))


class BrushStroke(BaseModel):
    points: list[list[float]] = Field(..., min_length=1)
    radius: float = Field(0.025, gt=0.002, le=0.2)


class InpaintMaskRequest(BaseModel):
    image_url: str
    strokes: list[BrushStroke] = Field(..., min_length=1)


class ModelDownloadRequest(BaseModel):
    models: list[str] | None = None
    force: bool = False


class StorageCleanupRequest(BaseModel):
    keep_urls: list[str] = Field(default_factory=list)
    delete_all: bool = False


class RotateRequest(BaseModel):
    image_url: str
    angle: int = 90


class AdjustRequest(BaseModel):
    image_url: str
    brightness: float = Field(0.0, ge=-100.0, le=100.0)
    contrast: float = Field(1.0, ge=0.3, le=2.5)
    warmth: float = Field(0.0, ge=-50.0, le=50.0)
    sharpness: float = Field(0.0, ge=0.0, le=2.0)


class ExportRequest(BaseModel):
    image_url: str
    format: str = "png"
    quality: int = Field(92, ge=60, le=100)
    note: str = ""
    year: str = ""


def _decode_image_bytes(raw_bytes: bytes) -> np.ndarray:
    if not raw_bytes:
        raise HTTPException(status_code=400, detail="Bos goruntu dosyasi gonderildi.")
    arr = np.frombuffer(raw_bytes, dtype=np.uint8)
    img = cv2.imdecode(arr, cv2.IMREAD_COLOR)
    if img is None or img.size == 0:
        raise HTTPException(status_code=400, detail="Goruntu dosyasi cozulemedi (gecersiz format).")
    return img


def _resolve_outputs_path(image_url: str) -> Path:
    """Safely map a /outputs/... URL (or full URL ending in /outputs/...) to a local file path."""
    cleaned = image_url.strip()
    if "/outputs/" in cleaned:
        cleaned = cleaned.split("/outputs/", 1)[1]
    elif cleaned.startswith("outputs/"):
        cleaned = cleaned[len("outputs/"):]
    cleaned = cleaned.lstrip("/\\")

    candidate = (settings.OUTPUTS_DIR / cleaned).resolve()
    outputs_root = settings.OUTPUTS_DIR.resolve()
    if not candidate.is_relative_to(outputs_root):
        raise HTTPException(status_code=400, detail="Gecersiz dosya yolu.")
    if not candidate.is_file():
        raise HTTPException(status_code=404, detail=f"Goruntu bulunamadi: {image_url}")
    return candidate


def _load_image_from_reference(
    scan_id: str | None = None,
    image_url: str | None = None,
) -> tuple[np.ndarray, str | None]:
    if scan_id:
        safe_id = Path(scan_id).name
        orig_path = (settings.ORIGINALS_DIR / f"{safe_id}.png").resolve()
        if orig_path.is_file():
            img = cv2.imread(str(orig_path), cv2.IMREAD_COLOR)
            if img is not None:
                return img, f"/outputs/originals/{safe_id}.png"

    if image_url:
        file_path = _resolve_outputs_path(image_url)
        img = cv2.imread(str(file_path), cv2.IMREAD_COLOR)
        if img is not None:
            rel = file_path.relative_to(settings.OUTPUTS_DIR.resolve()).as_posix()
            return img, f"/outputs/{rel}"

    raise HTTPException(
        status_code=400,
        detail="Gecerli bir goruntu dosyasi, scan_id veya image_url saglanmali.",
    )


def _parse_bool(value: Any, default: bool = False) -> bool:
    if value is None:
        return default
    if isinstance(value, bool):
        return value
    return str(value).strip().lower() in {"1", "true", "yes", "on"}


@router.get("/health")
async def health_check() -> dict[str, Any]:
    """Return service health, loaded ONNX models, and active hardware execution provider."""
    models_status = model_manager.get_status()
    loaded_models = [
        {
            "task": task,
            "file": info["active_file"],
            "provider": info["active_provider"],
        }
        for task, info in models_status.items()
        if info["loaded"]
    ]
    return {
        "status": "ok",
        "service": settings.APP_NAME,
        "version": settings.APP_VERSION,
        "active_provider": model_manager.get_active_provider(),
        "available_providers": select_execution_providers(),
        "provider_priority": list(PROVIDER_PRIORITY),
        "loaded_models": loaded_models,
        "models": models_status,
        "setup_hint": f"Eksik modeller icin calistirin: {DOWNLOAD_HINT_CMD}",
    }


@router.post("/scan/detect-and-crop")
async def scan_detect_and_crop(
    file: UploadFile = File(...),
    min_area_ratio: float = settings.MIN_PHOTO_AREA_RATIO,
) -> dict[str, Any]:
    """Detect multiple photos on an album page, apply perspective warp, and return crop URLs & corners."""
    raw_bytes = await file.read()
    image_bgr = _decode_image_bytes(raw_bytes)

    scan_id = uuid.uuid4().hex[:12]
    settings.ensure_directories()
    original_filename = f"{scan_id}.png"
    original_path = settings.ORIGINALS_DIR / original_filename
    if not cv2.imwrite(str(original_path), image_bgr):
        raise HTTPException(status_code=500, detail="Orijinal tarama dosyasi kaydedilemedi.")

    result = await asyncio.to_thread(
        detect_and_crop_photos,
        image_bgr=image_bgr,
        output_dir=settings.OUTPUTS_DIR,
        scan_id=scan_id,
        min_area_ratio=float(min_area_ratio),
    )

    public_photos = [
        {
            "id": item["id"],
            "index": item["index"],
            "crop_url": item["crop_url"],
            "corners_normalized": item["corners_normalized"],
            "corners_px": item["corners_px"],
            "width": item["width"],
            "height": item["height"],
        }
        for item in result["photos"]
    ]

    return {
        "scan_id": result["scan_id"],
        "original_url": f"/outputs/originals/{original_filename}",
        "original_width": result["original_width"],
        "original_height": result["original_height"],
        "count": result["count"],
        "photos": public_photos,
    }


@router.post("/scan/manual-crop")
async def scan_manual_crop(request: Request) -> dict[str, Any]:
    """Re-warp a photo using user-adjusted 4 corners (supports JSON or multipart/form-data)."""
    content_type = request.headers.get("content-type", "")
    image_bgr: np.ndarray | None = None
    photo_id: str | None = None
    corners: list[list[float]] | None = None

    if "application/json" in content_type:
        payload = ManualCropRequest.model_validate(await request.json())
        image_bgr, _ = _load_image_from_reference(scan_id=payload.scan_id, image_url=payload.image_url)
        photo_id = payload.photo_id
        corners = payload.corners
    else:
        form = await request.form()
        upload = form.get("file")
        scan_id = form.get("scan_id")
        image_url = form.get("image_url")
        photo_id = form.get("photo_id")
        corners_raw = form.get("corners")

        if corners_raw is None:
            raise HTTPException(status_code=422, detail="'corners' alani zorunludur.")
        try:
            corners = json.loads(str(corners_raw))
        except json.JSONDecodeError as exc:
            raise HTTPException(status_code=422, detail=f"'corners' gecerli JSON degil: {exc}") from exc

        if isinstance(upload, UploadFile) or hasattr(upload, "read"):
            raw = await upload.read()
            if raw:
                image_bgr = _decode_image_bytes(raw)

        if image_bgr is None:
            image_bgr, _ = _load_image_from_reference(
                scan_id=str(scan_id) if scan_id else None,
                image_url=str(image_url) if image_url else None,
            )

    if not corners or len(corners) != 4:
        raise HTTPException(status_code=422, detail="Tam olarak 4 kose koordinati gereklidir.")

    cropped = await asyncio.to_thread(
        manual_perspective_crop,
        image_bgr=image_bgr,
        corners=corners,
        output_dir=settings.OUTPUTS_DIR,
        photo_id=str(photo_id) if photo_id else None,
    )

    return {
        "id": cropped["id"],
        "crop_url": cropped["crop_url"],
        "corners_normalized": cropped["corners_normalized"],
        "corners_px": cropped["corners_px"],
        "width": cropped["width"],
        "height": cropped["height"],
    }


@router.post("/restore/enhance")
async def restore_enhance(request: Request) -> dict[str, Any]:
    """Apply selected enhancement / AI restoration steps to a single photo."""
    content_type = request.headers.get("content-type", "")
    image_bgr: np.ndarray | None = None
    original_url: str | None = None

    auto_color = False
    face_restore = False
    colorize = False
    upscale = False
    upscale_factor = 2
    strict_onnx = False
    face_model: str | None = None
    colorize_model: str | None = None
    upscale_model: str | None = None
    scratch_repair = False
    denoise_deblur = False
    glare_remove = False
    defade_restore = False
    motion_deblur = False

    if "application/json" in content_type:
        payload = EnhanceRequest.model_validate(await request.json())
        image_bgr, original_url = _load_image_from_reference(image_url=payload.image_url)
        auto_color = payload.auto_color
        face_restore = payload.face_restore
        colorize = payload.colorize
        upscale = payload.upscale
        upscale_factor = payload.upscale_factor
        strict_onnx = payload.strict_onnx
        face_model = payload.face_model
        colorize_model = payload.colorize_model
        upscale_model = payload.upscale_model
        scratch_repair = payload.scratch_repair
        denoise_deblur = payload.denoise_deblur
        glare_remove = payload.glare_remove
        defade_restore = payload.defade_restore
        motion_deblur = payload.motion_deblur
    else:
        form = await request.form()
        upload = form.get("file")
        image_url = form.get("image_url")

        auto_color = _parse_bool(form.get("auto_color"), False)
        face_restore = _parse_bool(form.get("face_restore"), False)
        colorize = _parse_bool(form.get("colorize"), False)
        upscale = _parse_bool(form.get("upscale"), False)
        strict_onnx = _parse_bool(form.get("strict_onnx"), False)
        scratch_repair = _parse_bool(form.get("scratch_repair"), False)
        denoise_deblur = _parse_bool(form.get("denoise_deblur"), False)
        glare_remove = _parse_bool(form.get("glare_remove"), False)
        defade_restore = _parse_bool(form.get("defade_restore"), False)
        motion_deblur = _parse_bool(form.get("motion_deblur"), False)
        face_model = str(form.get("face_model")) if form.get("face_model") else None
        colorize_model = str(form.get("colorize_model")) if form.get("colorize_model") else None
        upscale_model = str(form.get("upscale_model")) if form.get("upscale_model") else None
        raw_factor = form.get("upscale_factor")
        if raw_factor is not None:
            try:
                upscale_factor = int(str(raw_factor))
            except ValueError as exc:
                raise HTTPException(
                    status_code=422,
                    detail="upscale_factor tam sayi olmalidir (2 veya 4).",
                ) from exc
            if upscale_factor not in (2, 4):
                raise HTTPException(
                    status_code=422,
                    detail="upscale_factor yalnizca 2 veya 4 olabilir.",
                )

        if isinstance(upload, UploadFile) or hasattr(upload, "read"):
            raw = await upload.read()
            if raw:
                image_bgr = _decode_image_bytes(raw)
                saved_orig = f"upload_{uuid.uuid4().hex[:10]}.png"
                orig_path = settings.ORIGINALS_DIR / saved_orig
                cv2.imwrite(str(orig_path), image_bgr)
                original_url = f"/outputs/originals/{saved_orig}"

        if image_bgr is None and image_url:
            image_bgr, original_url = _load_image_from_reference(image_url=str(image_url))

    if image_bgr is None:
        raise HTTPException(
            status_code=400,
            detail="Restorasyon icin 'file' veya gecerli 'image_url' gonderilmelidir.",
        )

    try:
        result = await asyncio.to_thread(
            restorer_service.process_pipeline,
            image_bgr=image_bgr,
            output_dir=settings.OUTPUTS_DIR,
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
    except ModelNotAvailableError as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from exc

    return {
        "result_url": result["result_url"],
        "original_url": original_url,
        "applied_operations": result["applied_operations"],
        "engines_used": result["engines_used"],
        "active_provider": result["active_provider"],
        "warnings": result["warnings"],
        "width": result["width"],
        "height": result["height"],
    }


@router.get("/models/status")
async def get_models_status() -> dict[str, Any]:
    """Return status and download progress for all supported local ONNX AI models."""
    return model_downloader.get_status()


@router.post("/models/download")
async def trigger_models_download(payload: ModelDownloadRequest | None = None) -> dict[str, Any]:
    """Trigger background download and verification of missing or requested models."""
    keys = payload.models if payload else None
    force = payload.force if payload else False
    return model_downloader.start_download_async(
        tasks=keys,
        force=force,
        on_complete_callback=lambda task: model_manager.reload_session(task),
    )


@router.post("/models/cancel")
async def cancel_models_download() -> dict[str, Any]:
    """Cancel active or queued model downloads."""
    return model_downloader.cancel_downloads()


def _compute_storage_stats() -> dict[str, Any]:
    outputs_root = settings.OUTPUTS_DIR.resolve()
    file_count = 0
    total_bytes = 0
    if outputs_root.is_dir():
        for entry in outputs_root.rglob("*"):
            if entry.is_file():
                file_count += 1
                try:
                    total_bytes += entry.stat().st_size
                except OSError:
                    pass
    return {
        "file_count": file_count,
        "total_bytes": total_bytes,
        "total_mb": round(total_bytes / (1024 * 1024), 2),
        "outputs_dir": str(outputs_root),
    }


@router.get("/storage/stats")
async def get_storage_stats() -> dict[str, Any]:
    """Return file count and disk usage inside backend outputs directory."""
    return await asyncio.to_thread(_compute_storage_stats)


def _run_storage_cleanup(keep_urls: list[str], delete_all: bool) -> dict[str, Any]:
    outputs_root = settings.OUTPUTS_DIR.resolve()
    keep_paths: set[Path] = set()
    if not delete_all:
        for raw_url in keep_urls:
            cleaned = (raw_url or "").strip()
            if not cleaned:
                continue
            if "/outputs/" in cleaned:
                cleaned = cleaned.split("/outputs/", 1)[1]
            elif cleaned.startswith("outputs/"):
                cleaned = cleaned[len("outputs/"):]
            cleaned = cleaned.lstrip("/\\")
            candidate = (outputs_root / cleaned).resolve()
            if candidate.is_relative_to(outputs_root):
                keep_paths.add(candidate)

    deleted_count = 0
    freed_bytes = 0
    if outputs_root.is_dir():
        for entry in list(outputs_root.rglob("*")):
            if not entry.is_file():
                continue
            resolved = entry.resolve()
            if not delete_all and resolved in keep_paths:
                continue
            try:
                size = resolved.stat().st_size
                resolved.unlink(missing_ok=True)
                deleted_count += 1
                freed_bytes += size
            except OSError:
                pass

    remaining = _compute_storage_stats()
    return {
        "deleted_count": deleted_count,
        "freed_bytes": freed_bytes,
        "freed_mb": round(freed_bytes / (1024 * 1024), 2),
        "remaining_count": remaining["file_count"],
        "remaining_mb": remaining["total_mb"],
    }


@router.post("/storage/cleanup")
async def cleanup_storage(payload: StorageCleanupRequest) -> dict[str, Any]:
    """Remove unused generated files from outputs directory while keeping referenced URLs."""
    return await asyncio.to_thread(_run_storage_cleanup, payload.keep_urls, payload.delete_all)


def _rotate_and_save(image_bgr: np.ndarray, cv2_rotate_code: int) -> dict[str, Any]:
    rotated = cv2.rotate(image_bgr, cv2_rotate_code)
    filename = f"rotated_{uuid.uuid4().hex[:12]}.png"
    out_path = settings.OUTPUTS_DIR / filename
    if not cv2.imwrite(str(out_path), rotated):
        raise HTTPException(status_code=500, detail="Dondurulmus fotograf kaydedilemedi.")
    h, w = rotated.shape[:2]
    return {
        "result_url": f"/outputs/{filename}",
        "width": int(w),
        "height": int(h),
    }


@router.post("/restore/rotate")
async def restore_rotate(payload: RotateRequest) -> dict[str, Any]:
    """Losslessly rotate an output image by 90, 180, or 270 degrees."""
    normalized = payload.angle % 360
    rotate_map = {
        90: cv2.ROTATE_90_CLOCKWISE,
        180: cv2.ROTATE_180,
        270: cv2.ROTATE_90_COUNTERCLOCKWISE,
    }
    if normalized not in rotate_map:
        raise HTTPException(
            status_code=422,
            detail="Aci yalnizca 90, 180 veya 270 derece olabilir.",
        )

    image_bgr, _ = _load_image_from_reference(image_url=payload.image_url)
    return await asyncio.to_thread(_rotate_and_save, image_bgr, rotate_map[normalized])


def _adjust_and_save(
    image_bgr: np.ndarray,
    brightness: float,
    contrast: float,
    warmth: float,
    sharpness: float,
) -> dict[str, Any]:
    adjusted = cv2.convertScaleAbs(image_bgr, alpha=float(contrast), beta=float(brightness))

    if abs(warmth) > 0.5:
        b, g, r = cv2.split(adjusted.astype(np.float32))
        r = np.clip(r + warmth * 1.1, 0.0, 255.0)
        b = np.clip(b - warmth * 1.1, 0.0, 255.0)
        adjusted = cv2.merge((b, g, r)).astype(np.uint8)

    if sharpness > 0.01:
        blurred = cv2.GaussianBlur(adjusted, (0, 0), 1.1)
        adjusted = np.clip(
            cv2.addWeighted(adjusted, 1.0 + sharpness, blurred, -sharpness, 0.0),
            0,
            255,
        ).astype(np.uint8)

    filename = f"adjusted_{uuid.uuid4().hex[:12]}.png"
    out_path = settings.OUTPUTS_DIR / filename
    if not cv2.imwrite(str(out_path), adjusted):
        raise HTTPException(status_code=500, detail="Ayarlanmis fotograf kaydedilemedi.")
    h, w = adjusted.shape[:2]
    return {
        "result_url": f"/outputs/{filename}",
        "width": int(w),
        "height": int(h),
    }


@router.post("/restore/adjust")
async def restore_adjust(payload: AdjustRequest) -> dict[str, Any]:
    """Apply fine brightness, contrast, warmth, and sharpness adjustments."""
    image_bgr, _ = _load_image_from_reference(image_url=payload.image_url)
    return await asyncio.to_thread(
        _adjust_and_save,
        image_bgr,
        payload.brightness,
        payload.contrast,
        payload.warmth,
        payload.sharpness,
    )


def _encode_export_bytes(
    image_bgr: np.ndarray,
    fmt: str,
    quality: int,
    note: str,
    year: str,
) -> tuple[bytes, str]:
    rgb = cv2.cvtColor(image_bgr, cv2.COLOR_BGR2RGB)
    pil_img = Image.fromarray(rgb)

    exif = pil_img.getexif()
    clean_note = note.strip()
    clean_year = year.strip()
    has_exif = False
    if clean_note:
        exif[270] = clean_note  # ImageDescription
        has_exif = True
    if len(clean_year) == 4 and clean_year.isdigit():
        exif[36867] = f"{clean_year}:01:01 00:00:00"  # DateTimeOriginal
        has_exif = True

    buf = io.BytesIO()
    normalized_fmt = fmt.strip().lower()
    if normalized_fmt in {"jpg", "jpeg"}:
        save_kwargs: dict[str, Any] = {
            "format": "JPEG",
            "quality": max(60, min(100, int(quality))),
            "subsampling": 0,
        }
        if has_exif:
            save_kwargs["exif"] = exif.tobytes()
        pil_img.save(buf, **save_kwargs)
        return buf.getvalue(), "image/jpeg"

    save_kwargs = {"format": "PNG"}
    if has_exif:
        save_kwargs["exif"] = exif.tobytes()
    pil_img.save(buf, **save_kwargs)
    return buf.getvalue(), "image/png"


@router.post("/restore/export")
async def restore_export(payload: ExportRequest) -> Response:
    """Export an image in PNG or JPEG format with optional EXIF year/note metadata."""
    image_bgr, _ = _load_image_from_reference(image_url=payload.image_url)
    raw_bytes, media_type = await asyncio.to_thread(
        _encode_export_bytes,
        image_bgr,
        payload.format,
        payload.quality,
        payload.note,
        payload.year,
    )
    return Response(content=raw_bytes, media_type=media_type)


def _inpaint_from_strokes(image_bgr: np.ndarray, strokes: list[BrushStroke]) -> dict[str, Any]:
    h, w = image_bgr.shape[:2]
    mask = np.zeros((h, w), dtype=np.uint8)
    min_dim = max(1, min(h, w))

    for stroke in strokes:
        radius_px = max(2, int(round(stroke.radius * min_dim)))
        pts_px = [
            (
                max(0, min(w - 1, int(round(pt[0] * w)))),
                max(0, min(h - 1, int(round(pt[1] * h)))),
            )
            for pt in stroke.points
            if len(pt) >= 2
        ]
        if len(pts_px) == 1:
            cv2.circle(mask, pts_px[0], radius_px, 255, -1)
        elif len(pts_px) > 1:
            for idx in range(len(pts_px) - 1):
                cv2.line(mask, pts_px[idx], pts_px[idx + 1], 255, thickness=radius_px * 2)

    repaired, engine = restorer_service.inpaint_with_mask(image_bgr, mask)
    filename = f"inpainted_{uuid.uuid4().hex[:12]}.png"
    out_path = settings.OUTPUTS_DIR / filename
    if not cv2.imwrite(str(out_path), repaired):
        raise HTTPException(status_code=500, detail="Onarilmis fotograf kaydedilemedi.")
    return {
        "result_url": f"/outputs/{filename}",
        "engine": engine,
        "width": int(w),
        "height": int(h),
    }


@router.post("/restore/inpaint-mask")
async def restore_inpaint_mask(payload: InpaintMaskRequest) -> dict[str, Any]:
    """Erase user-painted regions using LaMa ONNX or OpenCV Telea inpainting."""
    image_bgr, _ = _load_image_from_reference(image_url=payload.image_url)
    return await asyncio.to_thread(_inpaint_from_strokes, image_bgr, payload.strokes)
