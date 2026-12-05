"""Color enhancement and faded-photo restoration utilities in LAB/BGR color spaces."""

from __future__ import annotations

import cv2
import numpy as np


def apply_gray_world_wb(image_bgr: np.ndarray) -> np.ndarray:
    """Apply Gray World automatic white balance with clamped channel gains."""
    img_f = image_bgr.astype(np.float32)
    channel_means = np.mean(img_f, axis=(0, 1))
    channel_means = np.maximum(channel_means, 1.0)
    gray_mean = float(np.mean(channel_means))

    gains = np.clip(gray_mean / channel_means, 0.65, 1.45)
    balanced = np.clip(img_f * gains[None, None, :], 0.0, 255.0)
    return balanced.astype(np.uint8)


def apply_white_patch_wb(image_bgr: np.ndarray, percentile: float = 99.0) -> np.ndarray:
    """Apply White Patch (percentile Max-RGB) white balance to remove vintage color casts."""
    img_f = image_bgr.astype(np.float32)
    ref_white = np.percentile(img_f, percentile, axis=(0, 1))
    ref_white = np.maximum(ref_white, 1.0)

    target_max = float(np.max(ref_white))
    gains = np.clip(target_max / ref_white, 0.70, 1.45)
    balanced = np.clip(img_f * gains[None, None, :], 0.0, 255.0)
    return balanced.astype(np.uint8)


def apply_clahe_lab(
    image_bgr: np.ndarray,
    clip_limit: float = 2.2,
    tile_grid_size: tuple[int, int] = (8, 8),
) -> np.ndarray:
    """Enhance local contrast on the luminance (L) channel in CIE LAB color space."""
    lab = cv2.cvtColor(image_bgr, cv2.COLOR_BGR2LAB)
    l_chan, a_chan, b_chan = cv2.split(lab)

    clahe = cv2.createCLAHE(clipLimit=clip_limit, tileGridSize=tile_grid_size)
    l_enhanced = clahe.apply(l_chan)

    merged = cv2.merge((l_enhanced, a_chan, b_chan))
    return cv2.cvtColor(merged, cv2.COLOR_LAB2BGR)


def auto_color_enhance(
    image_bgr: np.ndarray,
    clip_limit: float = 2.2,
    wb_mode: str = "hybrid",
    saturation_boost: float = 1.12,
) -> np.ndarray:
    """Restore faded vintage photos via white balance, LAB CLAHE, and gentle saturation recovery."""
    if image_bgr is None or image_bgr.size == 0:
        raise ValueError("Gecerli bir goruntu saglanmadi.")

    if wb_mode == "gray_world":
        wb_img = apply_gray_world_wb(image_bgr)
    elif wb_mode == "white_patch":
        wb_img = apply_white_patch_wb(image_bgr)
    else:
        gw = apply_gray_world_wb(image_bgr)
        wp = apply_white_patch_wb(image_bgr)
        wb_img = cv2.addWeighted(gw, 0.55, wp, 0.45, 0.0)

    contrast_img = apply_clahe_lab(wb_img, clip_limit=clip_limit)

    if abs(saturation_boost - 1.0) > 1e-3:
        hsv = cv2.cvtColor(contrast_img, cv2.COLOR_BGR2HSV).astype(np.float32)
        hsv[:, :, 1] = np.clip(hsv[:, :, 1] * saturation_boost, 0.0, 255.0)
        contrast_img = cv2.cvtColor(hsv.astype(np.uint8), cv2.COLOR_HSV2BGR)

    return contrast_img
