# PhotoMyne — Akıllı Fotoğraf Tarayıcı & Yerel AI Restorasyon Stüdyosu

Photomyne tarzında tek bir albüm sayfasından birden fazla fiziksel fotoğrafı otomatik tespit edip perspektif düzeltmesi yapan, ardından tamamen yerel **ONNX Runtime (CUDA / DirectML / CPU)** altyapısı ile renk iyileştirme, yüz netleştirme, siyah-beyaz renklendirme ve tile-tabanlı süper çözünürlük (2x/4x upscale) sunan tam yığın (Full-Stack) uygulama.

---

## 1. Proje Klasör Yapısı

```text
PhotoMyne/
├── backend/                     # Python 3.11+ FastAPI & OpenCV / ONNX Runtime
│   ├── app/
│   │   ├── api/
│   │   │   └── routes.py        # /health, /scan/detect-and-crop, /scan/manual-crop, /restore/enhance
│   │   ├── services/
│   │   │   ├── multi_crop.py    # OpenCV çoklu kontur, 4-köşe poligon ve warpPerspective
│   │   │   ├── color_enhance.py # LAB CLAHE kontrast & Gray World / White Patch dengesi
│   │   │   └── ai_restorer.py   # Singleton ModelManager, CUDA/DirectML/CPU & ONNX pipeline
│   │   ├── config.py
│   │   └── main.py              # FastAPI lifespan (startup preload), CORS & /outputs statik sunumu
│   ├── models/
│   │   └── README.md            # Yerel .onnx model dosyaları kurulum rehberi
│   ├── scripts/
│   │   └── download_models.py   # İlerleme çubuklu ONNX model indirme ve doğrulama CLI aracı
│   ├── outputs/                 # Kırpılmış ve restore edilmiş çıktılar (/outputs/...)
│   ├── tests/
│   │   ├── test_multi_crop.py   # Sentetik albüm sayfası perspektif kesim & API testleri
│   │   └── test_ai_restorer.py  # ModelManager, Execution Provider & ONNX çıkarım testleri
│   └── requirements.txt
├── frontend/                    # Flutter (Mobil + Masaüstü) Material 3 İstemci
│   ├── lib/
│   │   ├── core/
│   │   │   ├── models/          # ScanSession, DetectedPhoto, RestoreOptions
│   │   │   ├── network/         # Dio tabanlı PhotoMyneApiService
│   │   │   ├── providers/       # Riverpod durum yönetimi (galeri, tarama, ayarlar)
│   │   │   └── theme/           # Material 3 açık & koyu tema
│   │   ├── features/
│   │   │   ├── gallery/         # HomeScreen (tarih/albüm bazlı grid & Albüm Tara)
│   │   │   ├── scanner/         # MultiScanResultScreen, Kamera & 4-Köşe Manuel Düzenleyici
│   │   │   ├── editor/          # PhotoEditorScreen & Before-After Split Slider
│   │   │   └── settings/        # SettingsScreen (Backend URL & bağlantı testi)
│   │   └── main.dart
│   └── pubspec.yaml
└── README.md
```

---

## 2. Backend Kurulumu ve Çalıştırma (`/backend`)

### Sanal Ortam Oluşturma ve Bağımlılıkları Kurma

**Windows (PowerShell):**
```powershell
cd backend
python -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -r requirements.txt
```

> **GPU Hızlandırma Notu:**
> - **NVIDIA CUDA GPU:** `pip install onnxruntime-gpu` kurduğunuzda sistem otomatik olarak `CUDAExecutionProvider` önceliğini seçer.
> - **Windows DirectX 12 GPU (AMD / Intel / NVIDIA):** `pip install -r requirements-directml.txt` (`onnxruntime-directml`) kurduğunuzda `DmlExecutionProvider` otomatik seçilir.
> - Harici GPU sağlayıcısı yoksa sistem otomatik olarak `CPUExecutionProvider` üzerinde çalışır.

**Linux / macOS:**
```bash
cd backend
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
```

### Yerel ONNX AI Modellerini İndirme ve Doğrulama

Modelleri (`codeformer.onnx`, `ddcolor_modelscope.onnx`, `realesr-general-x4v3.onnx`) indirmek ve `onnxruntime.InferenceSession` ile doğrulamak için:

```powershell
cd backend
python scripts/download_models.py
```

Opsiyonel yüz algılayıcı (`face_detection_yunet_2023mar.onnx`) ve `GFPGANv1.4.onnx` için `--include-optional` bayrağını, mevcut dosyaları yeniden indirmek için `--force` bayrağını kullanabilirsiniz. Modeller FastAPI başlatıldığında (`lifespan`) tek seferde `ModelManager` belleğine yüklenir.

### Sunucuyu Başlatma

```powershell
cd backend
uvicorn app.main:app --reload --host 0.0.0.0 --port 8742
```

- API Dokümantasyonu (Swagger UI): `http://127.0.0.1:8742/docs`
- Sağlık & Aktif GPU/CPU Sağlayıcı Kontrolü: `http://127.0.0.1:8742/api/v1/health`
- Üretilen Görseller: `http://127.0.0.1:8742/outputs/...`

### Birim ve Entegrasyon Testlerini Çalıştırma

```powershell
cd backend
python -m unittest discover -s tests -p "test_*.py" -v
```

---

## 3. Frontend Kurulumu ve Çalıştırma (`/frontend`)

Flutter SDK (3.19+ / Dart 3.3+) kurulu olmalıdır.

```powershell
cd frontend
flutter pub get
```

### Çalıştırma

- **Windows / Linux / macOS Masaüstü:**
  ```powershell
  flutter run -d windows
  ```
- **Android / iOS Cihaz veya Emülatör:**
  ```powershell
  flutter run
  ```
  > **Not:** Android emülatör üzerinden yerel backend'e bağlanmak için uygulama içi **Ayarlar** ekranından sunucu adresini `http://10.0.2.2:8742` (veya Cloudflare Tunnel adresiniz) olarak seçip **"Kaydet ve Bağlantıyı Test Et"** butonunu kullanabilirsiniz.

---

## 4. API Uç Noktaları Özeti

| Metod | Yol | Açıklama |
| :--- | :--- | :--- |
| `GET` | `/api/v1/health` | Sunucu durumu, yüklü ONNX modelleri ve aktif Execution Provider (`CUDA` / `DirectML` / `CPU`) |
| `POST` | `/api/v1/scan/detect-and-crop` | Albüm sayfasından çoklu fotoğraf tespiti, perspektif düzeltme ve normalize köşe koordinatları |
| `POST` | `/api/v1/scan/manual-crop` | Kullanıcının sürüklediği 4 köşe koordinatı ile yeniden perspektif kırpma |
| `POST` | `/api/v1/restore/enhance` | `auto_color`, `face_restore`, `colorize`, `upscale` (`2x`/`4x`, `256x256` tile) restorasyon hattı |
