# ChemNote — Antigravity New-Laptop Handoff & Context Pack

> **Dành cho Antigravity trên máy mới:** Khi người dùng mở thư mục `ChemNote` này trên laptop mới và nhờ kiểm tra / tiếp tục dự án, hãy thực hiện ngay mục **1. Quy trình tự động kiểm tra & hướng dẫn (Auto-Onboarding)** trước khi làm bất kỳ việc gì khác. Không cần hỏi lại những thông tin đã ghi sẵn trong file này.

---

## 0. Prompt khởi động nhanh (Người dùng copy dán cho Antigravity ở máy mới)

Sau khi mở thư mục `ChemNote` trong Antigravity trên laptop mới, bạn chỉ cần nhắn đúng 1 câu:

> `Đọc file ANTIGRAVITY_HANDOFF.md, kiểm tra môi trường máy mới này và hướng dẫn mình thiết lập để làm tiếp ChemNote.`

---

## 1. Quy trình tự động kiểm tra & hướng dẫn (Dành cho Antigravity)

Khi được người dùng yêu cầu kiểm tra/tiếp tục trên laptop mới, **Antigravity hãy làm 3 việc theo đúng thứ tự:**

1. **Chạy 1 lệnh chẩn đoán read-only** để kiểm tra toàn bộ công cụ trên máy mới (trên Windows dùng PowerShell nối lệnh bằng `;`):
   ```powershell
   git status --short; git remote -v; git config user.name; git config user.email; git log -n 3 --oneline; Get-Command flutter,dart,adb,node,python -ErrorAction SilentlyContinue | Select-Object Name,Source; Test-Path "tools\platform-tools\adb.exe"
   ```
   *(Đồng thời gọi `list_plugin_accounts` để xem plugin Google Drive `gdrive` đã cài/đăng nhập chưa.)*

2. **Đối chiếu kết quả và hướng dẫn người dùng từng bước ngắn gọn bằng tiếng Việt:**
   - **Nếu `git remote -v` chưa trỏ `origin` hoặc thư mục không có `.git`** -> Hướng dẫn người dùng clone lại từ `https://github.com/quydnvocvach/ChemNote.git` (hoặc cấu hình remote) để giữ đồng bộ với GitHub Actions.
   - **Nếu `git config user.name` hoặc `git config user.email` trống** -> Nhờ người dùng cung cấp tên + email và chạy:
     ```powershell
     git config --global user.name "<Tên>"
     git config --global user.email "<Email>"
     ```
   - **Kiểm tra quyền push GitHub:** Chạy thử `git ls-remote origin HEAD` — nếu đòi đăng nhập, hướng dẫn người dùng đăng nhập GitHub qua trình duyệt (Git Credential Manager) để Antigravity có thể `git push` kích hoạt CI build APK.
   - **Nếu máy mới CHƯA có `flutter` / `dart`:**
     - Giải thích rõ: **vẫn code & build APK bình thường qua GitHub Actions** (`build-apk.yml` tự chạy `flutter test` và build APK trên `ubuntu-latest`), nhưng nếu cài thêm Flutter SDK (`>= 3.24.0`, Dart `>= 3.4.0`) thì Antigravity chạy được `flutter analyze` và `flutter test` ngay tại chỗ trong vài giây thay vì chờ ~5 phút CI.
     - Hỏi người dùng xem họ có muốn hướng dẫn cài Flutter SDK ngay không, hay dùng luồng CI như máy cũ.
   - **Nếu `tools\platform-tools\adb.exe` chưa có (chưa copy thư mục `tools/` bị `.gitignore`):**
     - Báo cho người dùng biết `tools/` (gồm `platform-tools/`, `keep_adb_tunnel.ps1`, `restart_wifi_server.ps1`) không nằm trên Git; chỉ cần copy sang nếu họ muốn debug/cài APK qua ADB vào Huawei MatePad 11.5"S.
   - **Nếu `gdrive` plugin chưa kết nối:**
     - Chỉ nhắc nhẹ: máy cũ có bật plugin `gdrive` (`antigravity-plugins-official/plugin/gdrive`); nếu cần dùng Drive trong Antigravity thì cài/đăng nhập lại trong **Plugins Manager** (không copy token cũ giữa 2 máy).
   - **Nhắc nạp đủ 5 skills dự án:** Kiểm tra `.agents/skills/` đã đủ 5 skill và đọc skill tương ứng trước khi sửa code.

3. **Xác nhận sẵn sàng:** Sau khi xử lý xong checklist (hoặc xác nhận người dùng chưa cần cài thêm gì), hỏi người dùng tính năng/lỗi tiếp theo họ muốn làm trên **ChemNote Pro**.

---

## 2. Tổng quan & Trạng thái hiện tại của dự án

- **Repository GitHub:** `https://github.com/quydnvocvach/ChemNote` (nhánh chính: `main`).
- **Phiên bản mới nhất đã xác minh xanh CI & phát hành APK:** **`v3.8.10` (`3.8.10+46`)** — Release tag `v3.8.10` có file `ChemNote-MatePad-11.5s-release.apk`.
- **Thiết bị mục tiêu:**
  - **Huawei MatePad 11.5"S** (màn hình 144Hz PaperMatte, bút **M-Pencil 3 NearLink**, HarmonyOS **không có GMS**).
  - **Windows Laptop** (kiểm thử PWA / phát triển).
- **Hai nhánh codebase trong repo:**
  - **Flutter APK:** thư mục `lib/`, `android/` (`applicationId`: `com.chemnote.app`, `minSdk`: `23`, `compileSdk`: `36`).
  - **Web / PWA:** `index.html`, `sw.js`, `manifest.json` (lưu ý luôn tăng `CACHE_NAME` trong `sw.js` mỗi khi sửa `index.html`).
- **Keystore ký APK cố định:** `android/app/chemnote-release.p12` (mật khẩu/alias cấu hình trong `.github/workflows/build-apk.yml`). **Tuyệt đối không xóa hoặc tạo keystore mới** vì sẽ làm MatePad không cài đè (update in-place) được bản APK cũ.
- **Quy tắc nâng version bắt buộc mỗi đợt phát hành:** Phải cập nhật đồng bộ **cả 3 file**:
  1. `pubspec.yaml` (`version: X.Y.Z+BUILD`)
  2. `lib/core/services/app_updater_service.dart` (`kAppVersion = 'X.Y.Z'`)
  3. `.github/workflows/build-apk.yml` (step `Publish Release vX.Y.Z with APK` + `tag_name: vX.Y.Z` + changelog)

---

## 3. Bản đồ kiến trúc & Các nâng cấp cốt lõi (`v3.8.6` → `v3.8.10`)

### A. Pipeline viết 144Hz & Khử biến dạng nét (`v3.8.8` – `v3.8.10`)
1. **Phân lớp vẽ 3 tầng trong `NoteEditorScreen` (`lib/features/canvas/note_editor_screen.dart`):**
   - **Layer 0 (`_PageBackgroundPainter`):** Giấy + nền PDF khóa cứng (`pdfBg`), cô lập bằng `_pageMediaNotifiers` (tải/loại ảnh PDF chỉ vẽ lại đúng trang đó, không `setState`, dùng `FilterQuality.medium`).
   - **Layer 1 (`CanvasPainter`):** Nét đã hoàn tất, ảnh, stencil, tape. Cô lập qua `_pageStrokeVersionNotifiers` + **`fastInkCommit`** trong `_commitPage(..., fastInkCommit: true)`: khi kết thúc 1 nét bút/tẩy (không có sticky note, không phát audio, không bật zoom window), gọi `AppState.updatePage(..., notify: false)` và tăng đúng notifier của trang đó — **không rebuild toàn màn hình `NoteEditorScreen`** (tránh khựng UI làm rơi điểm đầu nét viết nhanh tiếp theo). Chỉ `setState` khi trạng thái `canUndo` / `canRedo` thay đổi.
   - **Layer 2 (`ActiveStrokePainter`):** Pre-warm sẵn trên **trang hiện tại và 2 trang kề (`±1`)**, lọc vẽ bằng `pageId` / `activePageId` và `_pageLiveLayerTicks` để đặt bút sang trang mới vẽ tức thì ở frame 0 mà không phải cấp phát `RepaintBoundary` mới lúc chạm bút.
2. **Khử rebuild `InteractiveViewer` trùng lặp:** `_bumpViewportGate()` băm bitmask qua `_computeViewportGateSignature()` và bỏ qua nếu trạng thái cổng cuộn/zoom không đổi.
3. **Độ mượt & chống gãy nét nhanh (`lib/features/canvas/stroke_engine.dart`, `lib/features/canvas/canvas_painter.dart`):**
   - `StrokeEngine.filterLivePoint`: làm mượt đầu bút **thích ứng vận tốc** (`speedBoost` nâng `alpha` lên gần `1.0` khi nhảy đoạn nhanh; giảm `minDistance` xuống `0.85 + stabilization * 0.9`) để ngòi không tụt hậu và giữ đủ điểm trên nét cong nhanh.
   - `CanvasPainter._isSmoothOpenThreePointArc`: cung cong 3 điểm mở mượt (`cosAngle > 0.15`) được vẽ bằng 1 đường `quadraticBezierTo` liên tục, loại bỏ lỗi nửa đầu thẳng đơ rồi gập khúc góc nhọn.
   - Android Native (`android/app/src/main/kotlin/com/chemnote/app/MainActivity.kt`): `enableUnbufferedStylusInput()` gọi đệ quy `requestUnbufferedDispatch(InputDevice.SOURCE_STYLUS)` lên cả `window.decorView` và `FlutterView`.

### B. Chống mất nét do tỳ tay, Cuộn thông minh & Tẩy 144Hz (`v3.8.8` – `v3.8.9`)
- **Quyền sở hữu bút tuyệt đối:** `_activeDrawingPointerId` bảo vệ nét M-Pencil 3 không bị lòng bàn tay hay `PointerCancelEvent` hủy; tách `_maxSimultaneousPointers >= 2` khỏi luồng nhấc bút; luôn đọc `_latestPage(page)` ở `_handlePointerDown`, `_eraseAlongSegment`, `_handlePointerUp`.
- **Chống tỳ tay & Undo nhầm:** `MainActivity.kt` có `hasActiveStylusPointer`, hồi phục `isNativeStylusDown` khi hover, bỏ làm mới cooldown ở `ACTION_HOVER_EXIT`, cooldown `110ms` / hover timeout `180ms`; phía Dart chặn lòng bàn tay qua `PalmRejectionFilter.isLikelyPalmTouch` và cửa sổ `320ms` sau khi nhấc bút để không nhận nhầm 2 ngón Undo.
- **Cuộn dọc thông minh (`lib/features/canvas/smart_scroll_helper.dart`):** `SmartScrollTracker` khóa trục dọc khi `dy >= 1.2 * dx`, lọc thông thấp tốc độ vuốt (`_smoothedSpeedY`), đà trượt theo gia tốc suy giảm mượt `exp(-2.65 * dt)`. `StalePointerReconciler` dọn pointer kẹt khi lỡ `PointerUp`.
- **Tẩy nhanh:** `hitTestStrokeSegment` + `precisionEraseStrokeAlongSegment` 1 lượt kết hợp `_pageErasingNotifiers` theo từng trang.

### C. Giữ vẽ hình học (Hold-to-Snap) & Đoạn thẳng ngắn (`v3.8.10`)
- Trong `_scheduleShapeHoldTimer()` (`note_editor_screen.dart`): thời gian chờ giảm còn **`400ms`** (bút) và **`320ms`** (highlight / hình học), ngưỡng rung đầu bút `3.6px`.
- Trong `StrokeEngine.recognizeShape()`: tách riêng ngưỡng `minLineLength` (`20.0px` bút / `16.0px` highlight & hình học) khỏi `minDiag` (`46.0px` bút cho hình khép kín), giúp vẽ đoạn thẳng ngắn **1–2 cm** nhận chuẩn xác mà vẫn không bắt nhầm chữ nhỏ (`o`, `0`, `a`, `c`, `Δ`).

### D. Lưu bền vững cài đặt & vị trí đọc (`v3.8.9` – `v3.8.10`)
- **Cài đặt công tắc trình ghi chú (`AppState` + `LocalStorageService`):** `pen_prefs.json` lưu và khôi phục đầy đủ `scribbleToErase` (Gạch xoá nhanh), `holdToSnapShape`, `palmRejectionEnabled`, `verticalContinuousScroll`, `freePaperMovement`, `zoomAdaptiveStroke`, `doubleTapToZoom`, `quickGesturesEnabled`, `mPencilDoubleTapEraser`, `keepScreenAwake`, cùng cài đặt bút & `randomCoverEnabled`.
- **Chống race ghi file:** `LocalStorageService` tuần tự hóa mọi ghi sidecar (`folders`, `favorite_pens`, `custom_stickers`, `custom_covers`, `random_covers`, `pen_prefs`) bằng `_enqueueSidecarWrite`, tên file tạm duy nhất `.tmp.<us>.<seq>`, và được đợi hoàn tất trong `AppState.flushPendingSaves()`.
- **Nhớ đúng trang & vị trí zoom/cuộn:** `Notebook` lưu cục bộ `lastPageIndex`, `lastScrollOffsetX`, `lastScrollOffsetY`, `lastZoomScale` qua `AppState.saveNotebookViewportState` (không làm đổi `updatedAt`, không kích hoạt đồng bộ Drive thừa).

### E. Công cụ hóa học, Casio fx-880BTG & Ảnh bìa ngẫu nhiên (`v3.8.6` – `v3.8.7`)
- **Máy tính nổi Casio fx-880BTG:** `lib/features/calculator/casio_880_overlay.dart`, `lib/features/calculator/casio_math_engine.dart` (tính toán + bảng hóa học/hằng số, vỏ thu gọn, nút `—` / `✕` phóng to bên phải).
- **Random Cover Pool:** `AppState.randomCoverPaths` & `pickRandomCoverPath()` chọn bìa ngẫu nhiên không lặp liên tiếp cho sổ mới.

---

## 4. Quy tắc cứng & Cạm bẫy cần tuyệt đối tránh

1. **`AGENTS.md` Rule #1 (STRICT SCOPE LOCK):** Tuyệt đối KHÔNG xóa, ẩn, đổi tên, rút gọn hay làm hỏng bất kỳ tính năng, nút bấm, modal, mẫu giấy, phím tắt, máy tính Casio hay công cụ hóa học nào người dùng không yêu cầu sửa. Luôn kiểm tra `git diff` trước khi hoàn tất.
2. **Nạp Skills trước khi sửa code:** Đọc skill phù hợp trong `.agents/skills/`:
   - `chemistry-toolkit-standards`
   - `matepad-144hz-ink-engine`
   - `offline-storage-and-pdf`
   - `strict-scope-and-no-regression`
   - `token-efficient-workflow`
3. **Cấm khóa `preferredDisplayModeId`** trong `MainActivity.kt` (tránh crash/khựng màn hình HarmonyOS).
4. **An toàn vòng đời Flutter/Dart:**
   - Mọi `Timer`, `Ticker`, listener, và `ValueNotifier` mới tạo đều phải hủy/dispose sạch trong `dispose()`.
   - Sau `.clamp(...)` trong Dart luôn ép kiểu `.toDouble()` hoặc `.toInt()` khi cần đúng kiểu cụ thể.
   - Trong môi trường test/runtime không có thay đổi `updatedAt`, cẩn thận các tham số bắt buộc của `NotePage` (`updatedAt:`).
5. **Thói quen vận hành & CI:**
   - Trên Windows PowerShell dùng `;` thay `&&` khi nối nhiều lệnh.
   - Đừng dùng `research` subagent (sandbox không có mạng / lỗi chứng chỉ); hãy đọc trực tiếp file cần sửa.
   - Nếu máy mới chưa có Flutter SDK, kiểm chứng bằng `git push origin main`, đặt timer đợi GitHub Actions (`Run unit tests`, `Build Release APK`, `Publish Release vX.Y.Z with APK`) và kiểm tra live Release asset qua GitHub REST API trước khi báo thành công cho người dùng.
   - Với các commit chỉ sửa tài liệu/hướng dẫn (không đổi code app/test), thêm `[skip ci]` vào commit message để khỏi tốn lượt build APK.
   - Luôn trả lời ngắn gọn bằng tiếng Việt và gắn link clickable `file:///...` tới các file đã chạm.
