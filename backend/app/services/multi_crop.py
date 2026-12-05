"""Multi-photo detection and 4-point perspective crop service."""

from __future__ import annotations

import logging
import uuid
from pathlib import Path
from typing import Iterable, Sequence

import cv2
import numpy as np

logger = logging.getLogger(__name__)


def order_corners(pts: Sequence[Sequence[float]] | np.ndarray) -> np.ndarray:
    """Order 4 polygon vertices deterministically as [top-left, top-right, bottom-right, bottom-left]."""
    arr = np.asarray(pts, dtype=np.float32).reshape(4, 2)
    centroid = np.mean(arr, axis=0)

    # In image coordinates (+x right, +y down), ascending atan2 angle goes clockwise: TL -> TR -> BR -> BL.
    angles = np.arctan2(arr[:, 1] - centroid[1], arr[:, 0] - centroid[0])
    sorted_pts = arr[np.argsort(angles)]

    # Rotate sequence so the point closest to top-left (smallest x + y) is index 0.
    tl_idx = int(np.argmin(sorted_pts[:, 0] + sorted_pts[:, 1]))
    ordered = np.roll(sorted_pts, -tl_idx, axis=0)
    return ordered.astype(np.float32)


def four_point_warp(image: np.ndarray, pts: Sequence[Sequence[float]] | np.ndarray) -> np.ndarray:
    """Apply 4-point perspective transform to rectify a quadrilateral photo region."""
    rect = order_corners(pts)
    tl, tr, br, bl = rect

    width_bottom = float(np.linalg.norm(br - bl))
    width_top = float(np.linalg.norm(tr - tl))
    max_width = max(int(round(width_bottom)), int(round(width_top)), 16)

    height_right = float(np.linalg.norm(tr - br))
    height_left = float(np.linalg.norm(tl - bl))
    max_height = max(int(round(height_right)), int(round(height_left)), 16)

    dst = np.array(
        [
            [0.0, 0.0],
            [float(max_width - 1), 0.0],
            [float(max_width - 1), float(max_height - 1)],
            [0.0, float(max_height - 1)],
        ],
        dtype=np.float32,
    )

    matrix = cv2.getPerspectiveTransform(rect, dst)
    warped = cv2.warpPerspective(
        image,
        matrix,
        (max_width, max_height),
        flags=cv2.INTER_CUBIC,
        borderMode=cv2.BORDER_REPLICATE,
    )
    return warped


def _compute_quad_iou(quad_a: np.ndarray, quad_b: np.ndarray) -> float:
    """Compute approximate IoU between two quads using convex polygon intersection."""
    poly_a = order_corners(quad_a).astype(np.float32)
    poly_b = order_corners(quad_b).astype(np.float32)

    area_a = float(cv2.contourArea(poly_a))
    area_b = float(cv2.contourArea(poly_b))
    if area_a <= 0.0 or area_b <= 0.0:
        return 0.0

    inter_area, _ = cv2.intersectConvexConvex(poly_a, poly_b)
    union_area = area_a + area_b - float(inter_area)
    if union_area <= 0.0:
        return 0.0
    return float(inter_area) / union_area


def _is_contained_in(inner_quad: np.ndarray, outer_quad: np.ndarray, threshold: float = 0.8) -> bool:
    """Return True if inner_quad lies mostly inside outer_quad."""
    poly_in = order_corners(inner_quad).astype(np.float32)
    poly_out = order_corners(outer_quad).astype(np.float32)
    area_in = float(cv2.contourArea(poly_in))
    area_out = float(cv2.contourArea(poly_out))
    if area_in <= 0.0 or area_out <= area_in * 1.15:
        return False
    inter_area, _ = cv2.intersectConvexConvex(poly_in, poly_out)
    return (float(inter_area) / area_in) >= threshold


def _extract_quad_from_contour(cnt: np.ndarray) -> tuple[np.ndarray, float]:
    """Approximate a contour with a 4-corner polygon and return (ordered_quad, quality_score)."""
    cnt_area = float(cv2.contourArea(cnt))
    if cnt_area <= 0.0:
        return np.zeros((4, 2), dtype=np.float32), 0.0

    hull = cv2.convexHull(cnt)
    for candidate in (cnt, hull):
        peri = float(cv2.arcLength(candidate, True))
        if peri <= 0.0:
            continue
        for eps_factor in (0.015, 0.02, 0.03, 0.04, 0.05):
            approx = cv2.approxPolyDP(candidate, eps_factor * peri, True)
            if len(approx) == 4 and cv2.isContourConvex(approx):
                quad = order_corners(approx.reshape(4, 2))
                quad_area = float(cv2.contourArea(quad))
                if quad_area > 0.0:
                    fill_ratio = min(cnt_area, quad_area) / max(cnt_area, quad_area)
                    if fill_ratio >= 0.72:
                        return quad, fill_ratio

    min_rect = cv2.minAreaRect(cnt)
    box = cv2.boxPoints(min_rect)
    quad = order_corners(box)
    quad_area = float(cv2.contourArea(quad))
    fill_ratio = (cnt_area / quad_area) if quad_area > 0.0 else 0.0
    return quad, fill_ratio * 0.9


def _build_candidate_masks(image_bgr: np.ndarray) -> list[tuple[str, np.ndarray]]:
    """Build foreground binary masks using background color contrast, Canny edges, and adaptive threshold."""
    h, w = image_bgr.shape[:2]
    gray = cv2.cvtColor(image_bgr, cv2.COLOR_BGR2GRAY)
    blurred = cv2.GaussianBlur(gray, (5, 5), 0)

    # Strategy 1: LAB background color distance from page borders
    lab = cv2.cvtColor(cv2.GaussianBlur(image_bgr, (5, 5), 0), cv2.COLOR_BGR2LAB)
    margin_y = max(4, int(h * 0.025))
    margin_x = max(4, int(w * 0.025))
    border_pixels = np.concatenate(
        [
            lab[:margin_y, :, :].reshape(-1, 3),
            lab[-margin_y:, :, :].reshape(-1, 3),
            lab[:, :margin_x, :].reshape(-1, 3),
            lab[:, -margin_x:, :].reshape(-1, 3),
        ],
        axis=0,
    )
    bg_median = np.median(border_pixels, axis=0).astype(np.float32)
    diff = np.linalg.norm(lab.astype(np.float32) - bg_median[None, None, :], axis=2)
    diff_u8 = np.clip(diff * 2.0, 0, 255).astype(np.uint8)
    otsu_val, _ = cv2.threshold(diff_u8, 0, 255, cv2.THRESH_BINARY + cv2.THRESH_OTSU)
    effective_thresh = max(16.0, float(otsu_val) * 0.65)
    _, lab_mask = cv2.threshold(diff_u8, effective_thresh, 255, cv2.THRESH_BINARY)

    kernel_close = cv2.getStructuringElement(cv2.MORPH_RECT, (7, 7))
    kernel_open = cv2.getStructuringElement(cv2.MORPH_RECT, (3, 3))
    lab_mask = cv2.morphologyEx(lab_mask, cv2.MORPH_CLOSE, kernel_close, iterations=1)
    lab_mask = cv2.morphologyEx(lab_mask, cv2.MORPH_OPEN, kernel_open, iterations=1)

    # Strategy 2: Canny edge detection + morphological closing
    edges = cv2.Canny(blurred, 35, 110)
    edges_dilated = cv2.dilate(edges, kernel_open, iterations=1)
    canny_mask = cv2.morphologyEx(edges_dilated, cv2.MORPH_CLOSE, kernel_close, iterations=2)

    # Strategy 3: Adaptive threshold (captures high-contrast edges under uneven lighting)
    adaptive = cv2.adaptiveThreshold(
        blurred,
        255,
        cv2.ADAPTIVE_THRESH_GAUSSIAN_C,
        cv2.THRESH_BINARY_INV,
        25,
        7,
    )
    adaptive_mask = cv2.morphologyEx(adaptive, cv2.MORPH_CLOSE, kernel_close, iterations=1)
    adaptive_mask = cv2.morphologyEx(adaptive_mask, cv2.MORPH_OPEN, kernel_open, iterations=1)

    return [
        ("lab_bg", lab_mask),
        ("canny", canny_mask),
        ("adaptive", adaptive_mask),
    ]


def _sort_quads_reading_order(quads: Iterable[np.ndarray]) -> list[np.ndarray]:
    """Sort quads top-to-bottom (row-grouped) and left-to-right."""
    quad_list = list(quads)
    if not quad_list:
        return []

    def _center_and_height(q: np.ndarray) -> tuple[float, float, float]:
        cx = float(np.mean(q[:, 0]))
        cy = float(np.mean(q[:, 1]))
        h = float(np.max(q[:, 1]) - np.min(q[:, 1]))
        return cx, cy, h

    items = [(q, *_center_and_height(q)) for q in quad_list]
    median_h = float(np.median([it[3] for it in items])) if items else 100.0
    row_tolerance = max(25.0, median_h * 0.45)

    # Sort primarily by y, then group into horizontal bands
    items.sort(key=lambda x: x[2])
    rows: list[list[tuple[np.ndarray, float, float, float]]] = []
    for item in items:
        if not rows or abs(item[2] - rows[-1][0][2]) > row_tolerance:
            rows.append([item])
        else:
            rows[-1].append(item)

    ordered_quads: list[np.ndarray] = []
    for row in rows:
        row.sort(key=lambda x: x[1])
        ordered_quads.extend([r[0] for r in row])
    return ordered_quads


def detect_photo_quads(
    image_bgr: np.ndarray,
    min_area_ratio: float = 0.015,
    max_area_ratio: float = 0.94,
) -> list[np.ndarray]:
    """Detect multiple physical photo quadrilaterals on an album page image."""
    if image_bgr is None or image_bgr.size == 0:
        return []

    img_h, img_w = image_bgr.shape[:2]
    total_area = float(img_h * img_w)
    min_area = total_area * min_area_ratio
    max_area = total_area * max_area_ratio

    masks = _build_candidate_masks(image_bgr)
    candidates: list[tuple[np.ndarray, float, float]] = []

    strategy_weights = {"lab_bg": 1.15, "canny": 1.0, "adaptive": 0.9}

    for strategy_name, mask in masks:
        contours, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
        for cnt in contours:
            cnt_area = float(cv2.contourArea(cnt))
            if cnt_area < min_area or cnt_area > max_area:
                continue

            quad, fill_ratio = _extract_quad_from_contour(cnt)
            quad_area = float(cv2.contourArea(quad))
            if quad_area < min_area or quad_area > max_area or fill_ratio < 0.62:
                continue

            # Clip coordinates within image bounds
            quad[:, 0] = np.clip(quad[:, 0], 0.0, float(img_w - 1))
            quad[:, 1] = np.clip(quad[:, 1], 0.0, float(img_h - 1))

            # Reject ultra-thin strips that are likely border artifacts
            top_w = float(np.linalg.norm(quad[1] - quad[0]))
            left_h = float(np.linalg.norm(quad[3] - quad[0]))
            if min(top_w, left_h) < 24.0:
                continue
            aspect = max(top_w, left_h) / max(1.0, min(top_w, left_h))
            if aspect > 8.0:
                continue

            score = fill_ratio * strategy_weights.get(strategy_name, 1.0)
            candidates.append((quad, score, quad_area))

    if not candidates:
        return []

    # Sort candidates by score descending, then suppress overlapping duplicates
    candidates.sort(key=lambda item: (item[1], item[2]), reverse=True)
    selected: list[tuple[np.ndarray, float]] = []

    for quad, score, area in candidates:
        duplicate = False
        for existing_quad, _ in selected:
            if _compute_quad_iou(quad, existing_quad) > 0.35:
                duplicate = True
                break
        if not duplicate:
            selected.append((quad, score))

    # Remove large outer bounding quads that merely wrap multiple detected inner photos
    final_quads: list[np.ndarray] = []
    all_quads = [q for q, _ in selected]
    for i, q_outer in enumerate(all_quads):
        contained_children = [
            q_inner for j, q_inner in enumerate(all_quads) if i != j and _is_contained_in(q_inner, q_outer)
        ]
        if len(contained_children) >= 2:
            continue
        # If one child is contained with >75% area overlap, prefer the tighter child
        if len(contained_children) == 1:
            outer_area = float(cv2.contourArea(q_outer))
            child_area = float(cv2.contourArea(contained_children[0]))
            if child_area / max(outer_area, 1.0) > 0.65:
                continue
        final_quads.append(q_outer)

    return _sort_quads_reading_order(final_quads)


def normalize_corners(quad_px: np.ndarray, width: int, height: int) -> list[list[float]]:
    """Convert pixel coordinates [[x, y], ...] into normalized [0.0..1.0] coordinates."""
    w = max(float(width), 1.0)
    h = max(float(height), 1.0)
    ordered = order_corners(quad_px)
    return [
        [round(float(np.clip(pt[0] / w, 0.0, 1.0)), 6), round(float(np.clip(pt[1] / h, 0.0, 1.0)), 6)]
        for pt in ordered
    ]


def denormalize_corners(corners: Sequence[Sequence[float]], width: int, height: int) -> np.ndarray:
    """Convert normalized [0..1] corners (or pixel corners if > 1.5) to image pixel coordinates."""
    arr = np.asarray(corners, dtype=np.float32).reshape(4, 2)
    is_normalized = bool(np.max(arr) <= 1.5 and np.min(arr) >= -0.1)
    if is_normalized:
        arr[:, 0] = np.clip(arr[:, 0], 0.0, 1.0) * float(width - 1)
        arr[:, 1] = np.clip(arr[:, 1], 0.0, 1.0) * float(height - 1)
    else:
        arr[:, 0] = np.clip(arr[:, 0], 0.0, float(width - 1))
        arr[:, 1] = np.clip(arr[:, 1], 0.0, float(height - 1))
    return order_corners(arr)


def detect_and_crop_photos(
    image_bgr: np.ndarray,
    output_dir: Path,
    scan_id: str | None = None,
    min_area_ratio: float = 0.015,
) -> dict:
    """Detect all physical photos on an album page, warp them, and save cropped PNG files."""
    if image_bgr is None or image_bgr.size == 0:
        raise ValueError("Gecerli bir goruntu saglanmadi.")

    output_dir.mkdir(parents=True, exist_ok=True)
    scan_id = scan_id or uuid.uuid4().hex[:12]
    img_h, img_w = image_bgr.shape[:2]

    quads = detect_photo_quads(image_bgr, min_area_ratio=min_area_ratio)

    # Fallback: if no distinct sub-photos detected, treat the whole frame as one photo
    if not quads:
        logger.warning("Sayfada coklu fotograf tespit edilemedi; tam kare fallback uygulanacak.")
        quads = [
            np.array(
                [
                    [0.0, 0.0],
                    [float(img_w - 1), 0.0],
                    [float(img_w - 1), float(img_h - 1)],
                    [0.0, float(img_h - 1)],
                ],
                dtype=np.float32,
            )
        ]

    photos: list[dict] = []
    for idx, quad in enumerate(quads, start=1):
        ordered_px = order_corners(quad)
        cropped = four_point_warp(image_bgr, ordered_px)
        photo_id = f"{scan_id}_p{idx}_{uuid.uuid4().hex[:6]}"
        filename = f"crop_{photo_id}.png"
        out_path = output_dir / filename

        success = cv2.imwrite(str(out_path), cropped)
        if not success:
            raise IOError(f"Kirpilmis fotograf diske yazilamadi: {out_path}")

        crop_h, crop_w = cropped.shape[:2]
        photos.append(
            {
                "id": photo_id,
                "index": idx,
                "crop_url": f"/outputs/{filename}",
                "file_path": str(out_path),
                "corners_normalized": normalize_corners(ordered_px, img_w, img_h),
                "corners_px": [[round(float(p[0]), 2), round(float(p[1]), 2)] for p in ordered_px],
                "width": int(crop_w),
                "height": int(crop_h),
            }
        )

    return {
        "scan_id": scan_id,
        "original_width": int(img_w),
        "original_height": int(img_h),
        "count": len(photos),
        "photos": photos,
    }


def manual_perspective_crop(
    image_bgr: np.ndarray,
    corners: Sequence[Sequence[float]],
    output_dir: Path,
    photo_id: str | None = None,
) -> dict:
    """Perform a manual 4-corner perspective warp using user-adjusted corners."""
    if image_bgr is None or image_bgr.size == 0:
        raise ValueError("Gecerli bir goruntu saglanmadi.")
    if len(corners) != 4:
        raise ValueError("Tam olarak 4 kose koordinati [ [x, y], ... ] gereklidir.")

    output_dir.mkdir(parents=True, exist_ok=True)
    img_h, img_w = image_bgr.shape[:2]
    ordered_px = denormalize_corners(corners, img_w, img_h)

    warped = four_point_warp(image_bgr, ordered_px)
    resolved_id = photo_id or f"manual_{uuid.uuid4().hex[:10]}"
    filename = f"crop_{resolved_id}_{uuid.uuid4().hex[:6]}.png"
    out_path = output_dir / filename

    success = cv2.imwrite(str(out_path), warped)
    if not success:
        raise IOError(f"Manuel kirpilmis fotograf yazilamadi: {out_path}")

    crop_h, crop_w = warped.shape[:2]
    return {
        "id": resolved_id,
        "crop_url": f"/outputs/{filename}",
        "file_path": str(out_path),
        "corners_normalized": normalize_corners(ordered_px, img_w, img_h),
        "corners_px": [[round(float(p[0]), 2), round(float(p[1]), 2)] for p in ordered_px],
        "width": int(crop_w),
        "height": int(crop_h),
    }
