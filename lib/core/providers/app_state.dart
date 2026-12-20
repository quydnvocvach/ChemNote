import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../../features/books/book_models.dart';
import '../models/drawing_elements.dart';
import '../models/folder.dart';
import '../models/note_page.dart';
import '../models/notebook.dart';
import '../services/hardware_service.dart';
import '../storage/local_storage_service.dart';

class BookmarkedPageRef {
  final Notebook notebook;
  final NotePage page;

  const BookmarkedPageRef({
    required this.notebook,
    required this.page,
  });
}

class SearchResult {
  final Notebook notebook;
  final NotePage? page;
  final String matchSnippet;
  final String matchSource;

  const SearchResult({
    required this.notebook,
    this.page,
    required this.matchSnippet,
    required this.matchSource,
  });
}

class AppState extends ChangeNotifier {
  final LocalStorageService _storage;
  final Uuid _uuid;

  List<Folder> _folders = [];
  List<Notebook> _notebooks = [];
  final List<String> _openNotebookIds = [];
  bool _isLoading = false;

  // Mặc định Obsidian Dark theo phong cách Huawei Notes × GoodNotes 6
  ThemeMode _themeMode = ThemeMode.dark;

  // Danh sách bút ưa thích BẮT ĐẦU TRỐNG — chỉ chứa các bút do người dùng tự ghim bằng nút Sao (★)
  List<PenPreset> _favoritePens = [];
  bool _showFavoritesBar = true;
  double? _favoritesDockTopFraction;

  // Danh sách đường dẫn hình dán tùy chỉnh được thêm từ ảnh đã cắt ("Thêm vào hình dán")
  List<String> _customStickers = [];

  // Danh sách ảnh bìa cá nhân do người dùng thêm trong "TÙY CHỈNH"
  List<String> _customCoverPaths = [];

  // Kho ảnh bìa ngẫu nhiên trong Cài đặt ứng dụng (tự bốc random khi tạo ghi chú mới)
  List<String> _randomCoverPaths = [];
  bool _randomCoverEnabled = true;
  String? _lastRandomCoverPicked;
  final math.Random _random = math.Random();

  // Danh sách đường dẫn ảnh chèn gần đây ("Ảnh gần đây" trong Image Popover)
  List<String> _recentImagePaths = [];

  // Thư mục xuất PDF mặc định (null => /storage/emulated/0/Documents/ChemNote)
  String? _pdfExportDirectory;

  // Thư mục mở mặc định khi nhập PDF / Word / PPT (null => Download)
  String? _defaultImportDirectory;

  // Cấu hình bút gần nhất (tự động khôi phục khi mở lại sổ hoặc khởi động lại app)
  ToolType _lastPenTool = ToolType.fountainPen;
  int _lastPenColorValue = 0xFF1D4ED8;
  double _lastPenWidth = 1.6;
  double _lastPenOpacity = 1.0;
  double _lastPressureSensitivity = 0.75;
  bool _lastSmoothingEnabled = true;
  double _lastSmoothingStrength = 0.45;
  int _lastHighlighterColorValue = 0xFFFDE047;
  double _lastHighlighterWidth = 16.0;
  double _lastEraserRadius = 22.0;
  List<int> _quickPenColors = const [
    0xFF0F172A,
    0xFF1D4ED8,
    0xFFDC2626,
    0xFF059669,
    0xFF7C3AED,
  ];

  // Tùy chọn lướt trang & đồng bộ tiết kiệm pin (v3.5.0)
  double _scrollSpeedMultiplier = 1.0;
  int _foregroundSyncMinutes = 15; // 0 (thủ công), 5, 15, 45, 120
  int _idleSyncDays = 1; // 0 (tắt), 1, 3, 5
  bool _wifiOnlySync = true;
  bool _autoExportPdfOnSync = true;

  // Chế độ Khoá lòng bàn tay (Chống tỳ tay: Bút viết, 1 ngón tay cuộn trang)
  bool _palmRejectionEnabled = true;

  // Chế độ Chỉ đọc (Read-Only): khóa toàn bộ thao tác viết để xem bài an toàn
  bool _readOnlyMode = false;

  // Tùy chọn trình ghi chú (Huawei Notes × GoodNotes 6 + MatePad 11.5"S)
  bool _verticalContinuousScroll = true;
  bool _freePaperMovement = true;
  bool _zoomAdaptiveStroke = false;
  bool _doubleTapToZoom = true;
  bool _quickGesturesEnabled = true;
  bool _mPencilDoubleTapEraser = true;
  bool _keepScreenAwake = false;
  bool _scribbleToErase = false;
  bool _holdToSnapShape = true;

  // Tùy chọn không gian Sách (Book World & Reader)
  BookViewMode _bookViewMode = BookViewMode.flip;
  bool _bookFlipSoundEnabled = true;
  double _bookFlipSoundVolume = 0.85;
  BookFlipSoundStyle _bookFlipSoundStyle = BookFlipSoundStyle.style1;
  BookReadingTheme _bookReadingTheme = BookReadingTheme.cream;
  BookFontFamily _bookFontFamily = BookFontFamily.serif;
  double _bookFontSize = 18.0;
  double _bookLineHeight = 1.65;
  double _bookHorizontalMargin = 48.0;

  /// Hook tùy chọn để SyncManager đồng bộ khi sổ tay thay đổi hoặc bị xóa.
  Future<void> Function(Notebook notebook)? onNotebookChangedForSync;
  Future<void> Function(String notebookId)? onNotebookDeletedForSync;
  Future<void> Function(Notebook notebook)? onNotebookPermanentlyDeletedForSync;

  // Debounce lưu đĩa cho các thay đổi trang liên tiếp (tránh nghẽn luồng UI / ANR khi viết nhanh)
  final Map<String, Timer> _pendingSaveTimers = {};
  final Map<String, Notebook> _pendingSaveNotebooks = {};
  final Set<String> _pendingSaveTriggerSync = {};
  final Map<String, Set<String>> _pendingDirtyPageIds = {};
  final Map<String, Set<String>> _pendingDeletedPageIds = {};
  final Set<String> _pendingFullSaveNotebookIds = {};
  final Set<String> _pendingViewportDirtyIds = {};
  int _libraryUiRevision = 0;

  // Trạng thái Kho sao lưu bền vững trên thiết bị (Documents/ChemNote/Vault)
  bool _isDeviceVaultConnected = false;
  String? _deviceVaultPath;
  int _lastVaultRestoredCount = 0;

  int get libraryUiRevision => _libraryUiRevision;
  bool get isDeviceVaultConnected => _isDeviceVaultConnected;
  String? get deviceVaultPath => _deviceVaultPath;
  int get lastVaultRestoredCount => _lastVaultRestoredCount;
  bool get hasPendingSaves => _pendingSaveNotebooks.isNotEmpty;
  bool get hasPendingEditedSaves => _pendingSaveTriggerSync.isNotEmpty;
  void _bumpLibraryRevision() {
    _libraryUiRevision++;
  }

  AppState({
    LocalStorageService? storage,
    Uuid? uuid,
  })  : _storage = storage ?? LocalStorageService(),
        _uuid = uuid ?? const Uuid() {
    _storage.isUserWritingBusy = () => isUserWritingBusy;
  }

  LocalStorageService get storage => _storage;
  List<Folder> get folders => List.unmodifiable(_folders);
  List<Notebook> get notebooks => List.unmodifiable(_notebooks);
  List<Notebook> get activeNotebooks => List.unmodifiable(
        _notebooks.where((n) => !n.isTrashed && !n.isBook),
      );
  List<Notebook> get favoriteNotebooks => List.unmodifiable(
        _notebooks.where((n) => !n.isTrashed && !n.isBook && n.isFavorite),
      );
  List<Notebook> get lockedNotebooks => List.unmodifiable(
        _notebooks.where((n) => !n.isTrashed && !n.isBook && n.isLocked),
      );
  List<Notebook> get trashedNotebooks => List.unmodifiable(
        _notebooks.where((n) => n.isTrashed && !n.isBook),
      );

  List<Notebook> get activeBooks {
    final result = _notebooks.where((n) => !n.isTrashed && n.isBook).toList();
    result.sort(_compareByLastOpened);
    return List.unmodifiable(result);
  }

  List<Notebook> get favoriteBooks {
    final result = _notebooks
        .where((n) => !n.isTrashed && n.isBook && n.isFavorite)
        .toList();
    result.sort(_compareByLastOpened);
    return List.unmodifiable(result);
  }

  List<Notebook> get trashedBooks =>
      List.unmodifiable(_notebooks.where((n) => n.isTrashed && n.isBook));

  List<String> get openNotebookIds => List.unmodifiable(_openNotebookIds);
  List<Notebook> get openNotebooks {
    final result = <Notebook>[];
    for (final id in _openNotebookIds) {
      final nb = getNotebookById(id);
      if (nb != null && !nb.isTrashed) {
        result.add(nb);
      }
    }
    return List.unmodifiable(result);
  }

  List<PenPreset> get favoritePens => List.unmodifiable(_favoritePens);
  bool get showFavoritesBar => _showFavoritesBar;
  double? get favoritesDockTopFraction => _favoritesDockTopFraction;
  List<String> get customStickers => List.unmodifiable(_customStickers);
  List<String> get customCoverPaths => List.unmodifiable(_customCoverPaths);
  List<String> get randomCoverPaths => List.unmodifiable(_randomCoverPaths);
  bool get randomCoverEnabled => _randomCoverEnabled;
  List<String> get recentImagePaths => List.unmodifiable(_recentImagePaths);
  String? get pdfExportDirectory => _pdfExportDirectory;
  String? get defaultImportDirectory => _defaultImportDirectory;
  ToolType get lastPenTool => _lastPenTool;
  int get lastPenColorValue => _lastPenColorValue;
  double get lastPenWidth => _lastPenWidth;
  double get lastPenOpacity => _lastPenOpacity;
  double get lastPressureSensitivity => _lastPressureSensitivity;
  bool get lastSmoothingEnabled => _lastSmoothingEnabled;
  double get lastSmoothingStrength => _lastSmoothingStrength;
  int get lastHighlighterColorValue => _lastHighlighterColorValue;
  double get lastHighlighterWidth => _lastHighlighterWidth;
  double get lastEraserRadius => _lastEraserRadius;
  List<int> get quickPenColors => List.unmodifiable(_quickPenColors);
  double get scrollSpeedMultiplier => _scrollSpeedMultiplier;
  int get foregroundSyncMinutes => _foregroundSyncMinutes;
  int get idleSyncDays => _idleSyncDays;
  bool get wifiOnlySync => _wifiOnlySync;
  bool get autoExportPdfOnSync => _autoExportPdfOnSync;
  bool get palmRejectionEnabled => _palmRejectionEnabled;
  bool get readOnlyMode => _readOnlyMode;

  bool get isLoading => _isLoading;
  ThemeMode get themeMode => _themeMode;
  bool get isDarkMode => _themeMode == ThemeMode.dark;

  bool get verticalContinuousScroll => _verticalContinuousScroll;
  bool get freePaperMovement => _freePaperMovement;
  bool get zoomAdaptiveStroke => _zoomAdaptiveStroke;
  bool get doubleTapToZoom => _doubleTapToZoom;
  bool get quickGesturesEnabled => _quickGesturesEnabled;
  bool get mPencilDoubleTapEraser => _mPencilDoubleTapEraser;
  bool get keepScreenAwake => _keepScreenAwake;
  bool get scribbleToErase => _scribbleToErase;
  bool get holdToSnapShape => _holdToSnapShape;
  BookViewMode get bookViewMode => _bookViewMode;
  bool get bookFlipSoundEnabled => _bookFlipSoundEnabled;
  double get bookFlipSoundVolume => _bookFlipSoundVolume;
  BookFlipSoundStyle get bookFlipSoundStyle => _bookFlipSoundStyle;
  BookReadingTheme get bookReadingTheme => _bookReadingTheme;
  BookFontFamily get bookFontFamily => _bookFontFamily;
  double get bookFontSize => _bookFontSize;
  double get bookLineHeight => _bookLineHeight;
  double get bookHorizontalMargin => _bookHorizontalMargin;

  void setThemeMode(ThemeMode mode) {
    if (_themeMode == mode) return;
    _themeMode = mode;
    _bumpLibraryRevision();
    notifyListeners();
  }

  void setDarkMode(bool dark) {
    setThemeMode(dark ? ThemeMode.dark : ThemeMode.light);
  }

  void toggleTheme() {
    _themeMode =
        _themeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    _bumpLibraryRevision();
    notifyListeners();
  }

  void setShowFavoritesBar(bool value) {
    if (_showFavoritesBar == value) return;
    _showFavoritesBar = value;
    notifyListeners();
  }

  void setFavoritesDockTopFraction(double fraction) {
    if (!fraction.isFinite) return;
    final double clamped = fraction.clamp(0.0, 1.0).toDouble();
    if (_favoritesDockTopFraction != null &&
        (_favoritesDockTopFraction! - clamped).abs() < 0.001) {
      return;
    }
    _favoritesDockTopFraction = clamped;
    notifyListeners();
    _persistPrefsMap();
  }

  void setPdfExportDirectory(String? dir) {
    final normalized = (dir == null || dir.trim().isEmpty) ? null : dir.trim();
    if (_pdfExportDirectory == normalized) return;
    _pdfExportDirectory = normalized;
    notifyListeners();
    unawaited(_storage.savePdfExportDirectory(normalized));
  }

  void setDefaultImportDirectory(String? dir) {
    final normalized = (dir == null || dir.trim().isEmpty) ? null : dir.trim();
    if (_defaultImportDirectory == normalized) return;
    _defaultImportDirectory = normalized;
    notifyListeners();
    unawaited(_storage.saveImportDirectory(normalized));
  }

  /// Cập nhật và lưu cấu hình bút gần nhất để không bao giờ bị reset về mặc định khi mở lại sổ.
  void updatePenPrefs({
    ToolType? lastPenTool,
    int? lastPenColorValue,
    double? lastPenWidth,
    double? lastPenOpacity,
    double? lastPressureSensitivity,
    bool? lastSmoothingEnabled,
    double? lastSmoothingStrength,
    int? lastHighlighterColorValue,
    double? lastHighlighterWidth,
    double? lastEraserRadius,
    List<int>? quickPenColors,
  }) {
    if (lastPenTool != null) _lastPenTool = lastPenTool;
    if (lastPenColorValue != null) _lastPenColorValue = lastPenColorValue;
    if (lastPenWidth != null) _lastPenWidth = lastPenWidth;
    if (lastPenOpacity != null) _lastPenOpacity = lastPenOpacity;
    if (lastPressureSensitivity != null) {
      _lastPressureSensitivity = lastPressureSensitivity;
    }
    if (lastSmoothingEnabled != null) {
      _lastSmoothingEnabled = lastSmoothingEnabled;
    }
    if (lastSmoothingStrength != null) {
      _lastSmoothingStrength = lastSmoothingStrength;
    }
    if (lastHighlighterColorValue != null) {
      _lastHighlighterColorValue = lastHighlighterColorValue;
    }
    if (lastHighlighterWidth != null) {
      _lastHighlighterWidth = lastHighlighterWidth;
    }
    if (lastEraserRadius != null) _lastEraserRadius = lastEraserRadius;
    if (quickPenColors != null && quickPenColors.isNotEmpty) {
      _quickPenColors = List<int>.from(quickPenColors);
    }

    notifyListeners();
    _persistPrefsMap();
  }

  void setScrollSpeedMultiplier(double value) {
    final clamped = value.clamp(1.0, 25.0);
    if ((_scrollSpeedMultiplier - clamped).abs() < 0.01) return;
    _scrollSpeedMultiplier = clamped;
    notifyListeners();
    _persistPrefsMap();
  }

  void setForegroundSyncMinutes(int minutes) {
    if (_foregroundSyncMinutes == minutes) return;
    _foregroundSyncMinutes = minutes;
    notifyListeners();
    _persistPrefsMap();
  }

  void setIdleSyncDays(int days) {
    if (_idleSyncDays == days) return;
    _idleSyncDays = days;
    notifyListeners();
    _persistPrefsMap();
  }

  void setWifiOnlySync(bool value) {
    if (_wifiOnlySync == value) return;
    _wifiOnlySync = value;
    notifyListeners();
    _persistPrefsMap();
  }

  void setAutoExportPdfOnSync(bool value) {
    if (_autoExportPdfOnSync == value) return;
    _autoExportPdfOnSync = value;
    notifyListeners();
    _persistPrefsMap();
  }

  void setBookViewMode(BookViewMode mode) {
    if (_bookViewMode == mode) return;
    _bookViewMode = mode;
    notifyListeners();
    _persistPrefsMap();
  }

  void setBookFlipSoundEnabled(bool enabled) {
    if (_bookFlipSoundEnabled == enabled) return;
    _bookFlipSoundEnabled = enabled;
    notifyListeners();
    _persistPrefsMap();
  }

  void setBookFlipSoundVolume(double volume) {
    final clamped = volume.clamp(0.0, 1.0).toDouble();
    if ((_bookFlipSoundVolume - clamped).abs() < 0.005) return;
    _bookFlipSoundVolume = clamped;
    notifyListeners();
    _persistPrefsMap();
  }

  void setBookFlipSoundStyle(BookFlipSoundStyle style) {
    if (_bookFlipSoundStyle == style) return;
    _bookFlipSoundStyle = style;
    notifyListeners();
    _persistPrefsMap();
  }

  void setBookReadingTheme(BookReadingTheme theme) {
    if (_bookReadingTheme == theme) return;
    _bookReadingTheme = theme;
    notifyListeners();
    _persistPrefsMap();
  }

  void setBookFontFamily(BookFontFamily family) {
    if (_bookFontFamily == family) return;
    _bookFontFamily = family;
    notifyListeners();
    _persistPrefsMap();
  }

  void setBookFontSize(double size) {
    final clamped = size.clamp(13.0, 28.0).toDouble();
    if ((_bookFontSize - clamped).abs() < 0.05) return;
    _bookFontSize = clamped;
    notifyListeners();
    _persistPrefsMap();
  }

  void setBookLineHeight(double height) {
    final clamped = height.clamp(1.2, 2.2).toDouble();
    if ((_bookLineHeight - clamped).abs() < 0.01) return;
    _bookLineHeight = clamped;
    notifyListeners();
    _persistPrefsMap();
  }

  void setBookHorizontalMargin(double margin) {
    final clamped = margin.clamp(20.0, 96.0).toDouble();
    if ((_bookHorizontalMargin - clamped).abs() < 0.25) return;
    _bookHorizontalMargin = clamped;
    notifyListeners();
    _persistPrefsMap();
  }

  Map<String, dynamic> _buildPenPrefsMap() {
    return <String, dynamic>{
      'lastPenTool': _lastPenTool.name,
      'lastPenColorValue': _lastPenColorValue,
      'lastPenWidth': _lastPenWidth,
      'lastPenOpacity': _lastPenOpacity,
      'lastPressureSensitivity': _lastPressureSensitivity,
      'lastSmoothingEnabled': _lastSmoothingEnabled,
      'lastSmoothingStrength': _lastSmoothingStrength,
      'lastHighlighterColorValue': _lastHighlighterColorValue,
      'lastHighlighterWidth': _lastHighlighterWidth,
      'lastEraserRadius': _lastEraserRadius,
      'quickPenColors': _quickPenColors,
      'scrollSpeedMultiplier': _scrollSpeedMultiplier,
      'foregroundSyncMinutes': _foregroundSyncMinutes,
      'idleSyncDays': _idleSyncDays,
      'wifiOnlySync': _wifiOnlySync,
      'autoExportPdfOnSync': _autoExportPdfOnSync,
      'randomCoverEnabled': _randomCoverEnabled,
      'scribbleToErase': _scribbleToErase,
      'holdToSnapShape': _holdToSnapShape,
      'palmRejectionEnabled': _palmRejectionEnabled,
      'verticalContinuousScroll': _verticalContinuousScroll,
      'freePaperMovement': _freePaperMovement,
      'zoomAdaptiveStroke': _zoomAdaptiveStroke,
      'doubleTapToZoom': _doubleTapToZoom,
      'quickGesturesEnabled': _quickGesturesEnabled,
      'mPencilDoubleTapEraser': _mPencilDoubleTapEraser,
      'keepScreenAwake': _keepScreenAwake,
      'bookViewMode': _bookViewMode.storageValue,
      'bookFlipSoundEnabled': _bookFlipSoundEnabled,
      'bookFlipSoundVolume': _bookFlipSoundVolume,
      'bookFlipSoundStyle': _bookFlipSoundStyle.storageValue,
      'bookReadingTheme': _bookReadingTheme.storageValue,
      'bookFontFamily': _bookFontFamily.storageValue,
      'bookFontSize': _bookFontSize,
      'bookLineHeight': _bookLineHeight,
      'bookHorizontalMargin': _bookHorizontalMargin,
      if (_favoritesDockTopFraction != null)
        'favoritesDockTopFraction': _favoritesDockTopFraction,
    };
  }

  void _applyPenPrefsMap(Map<String, dynamic> penPrefs) {
    if (penPrefs.isEmpty) return;
    _lastPenTool = toolTypeFromJson(penPrefs['lastPenTool']);
    _lastPenColorValue =
        (penPrefs['lastPenColorValue'] as num?)?.toInt() ?? _lastPenColorValue;
    _lastPenWidth =
        (penPrefs['lastPenWidth'] as num?)?.toDouble() ?? _lastPenWidth;
    _lastPenOpacity =
        (penPrefs['lastPenOpacity'] as num?)?.toDouble() ?? _lastPenOpacity;
    _lastPressureSensitivity =
        (penPrefs['lastPressureSensitivity'] as num?)?.toDouble() ??
            _lastPressureSensitivity;
    _lastSmoothingEnabled =
        penPrefs['lastSmoothingEnabled'] as bool? ?? _lastSmoothingEnabled;
    _lastSmoothingStrength =
        (penPrefs['lastSmoothingStrength'] as num?)?.toDouble() ??
            _lastSmoothingStrength;
    _lastHighlighterColorValue =
        (penPrefs['lastHighlighterColorValue'] as num?)?.toInt() ??
            _lastHighlighterColorValue;
    _lastHighlighterWidth =
        (penPrefs['lastHighlighterWidth'] as num?)?.toDouble() ??
            _lastHighlighterWidth;
    _lastEraserRadius =
        (penPrefs['lastEraserRadius'] as num?)?.toDouble() ??
            _lastEraserRadius;
    final rawColors = penPrefs['quickPenColors'] as List<dynamic>?;
    if (rawColors != null && rawColors.isNotEmpty) {
      _quickPenColors =
          rawColors.whereType<num>().map((n) => n.toInt()).toList();
    }
    _scrollSpeedMultiplier =
        ((penPrefs['scrollSpeedMultiplier'] as num?)?.toDouble() ??
                _scrollSpeedMultiplier)
            .clamp(1.0, 25.0)
            .toDouble();
    _foregroundSyncMinutes =
        (penPrefs['foregroundSyncMinutes'] as num?)?.toInt() ??
            _foregroundSyncMinutes;
    _idleSyncDays =
        (penPrefs['idleSyncDays'] as num?)?.toInt() ?? _idleSyncDays;
    _wifiOnlySync = penPrefs['wifiOnlySync'] as bool? ?? _wifiOnlySync;
    _autoExportPdfOnSync =
        penPrefs['autoExportPdfOnSync'] as bool? ?? _autoExportPdfOnSync;
    _randomCoverEnabled =
        penPrefs['randomCoverEnabled'] as bool? ?? _randomCoverEnabled;
    _scribbleToErase =
        penPrefs['scribbleToErase'] as bool? ?? _scribbleToErase;
    _holdToSnapShape =
        penPrefs['holdToSnapShape'] as bool? ?? _holdToSnapShape;
    _palmRejectionEnabled =
        penPrefs['palmRejectionEnabled'] as bool? ?? _palmRejectionEnabled;
    _verticalContinuousScroll =
        penPrefs['verticalContinuousScroll'] as bool? ??
            _verticalContinuousScroll;
    _freePaperMovement =
        penPrefs['freePaperMovement'] as bool? ?? _freePaperMovement;
    _zoomAdaptiveStroke =
        penPrefs['zoomAdaptiveStroke'] as bool? ?? _zoomAdaptiveStroke;
    _doubleTapToZoom =
        penPrefs['doubleTapToZoom'] as bool? ?? _doubleTapToZoom;
    _quickGesturesEnabled =
        penPrefs['quickGesturesEnabled'] as bool? ?? _quickGesturesEnabled;
    _mPencilDoubleTapEraser = penPrefs['mPencilDoubleTapEraser'] as bool? ??
        _mPencilDoubleTapEraser;
    _keepScreenAwake =
        penPrefs['keepScreenAwake'] as bool? ?? _keepScreenAwake;
    if (penPrefs.containsKey('bookViewMode')) {
      _bookViewMode = BookViewModeX.fromStorage(penPrefs['bookViewMode']);
    }
    _bookFlipSoundEnabled =
        penPrefs['bookFlipSoundEnabled'] as bool? ?? _bookFlipSoundEnabled;
    _bookFlipSoundVolume =
        ((penPrefs['bookFlipSoundVolume'] as num?)?.toDouble() ??
                _bookFlipSoundVolume)
            .clamp(0.0, 1.0)
            .toDouble();
    if (penPrefs.containsKey('bookFlipSoundStyle')) {
      _bookFlipSoundStyle =
          BookFlipSoundStyleX.fromStorage(penPrefs['bookFlipSoundStyle']);
    }
    if (penPrefs.containsKey('bookReadingTheme')) {
      _bookReadingTheme =
          BookReadingThemeX.fromStorage(penPrefs['bookReadingTheme']);
    }
    if (penPrefs.containsKey('bookFontFamily')) {
      _bookFontFamily =
          BookFontFamilyX.fromStorage(penPrefs['bookFontFamily']);
    }
    _bookFontSize =
        ((penPrefs['bookFontSize'] as num?)?.toDouble() ?? _bookFontSize)
            .clamp(13.0, 28.0)
            .toDouble();
    _bookLineHeight =
        ((penPrefs['bookLineHeight'] as num?)?.toDouble() ?? _bookLineHeight)
            .clamp(1.2, 2.2)
            .toDouble();
    _bookHorizontalMargin =
        ((penPrefs['bookHorizontalMargin'] as num?)?.toDouble() ??
                _bookHorizontalMargin)
            .clamp(20.0, 96.0)
            .toDouble();
    final rawFavDockFrac = penPrefs['favoritesDockTopFraction'];
    if (rawFavDockFrac is num && rawFavDockFrac.isFinite) {
      _favoritesDockTopFraction =
          rawFavDockFrac.toDouble().clamp(0.0, 1.0).toDouble();
    }
    if (_keepScreenAwake) {
      unawaited(HardwareService.instance.setKeepScreenOn(true));
    }
  }

  void _persistPrefsMap() {
    unawaited(_storage.savePenPrefs(_buildPenPrefsMap()));
  }

  void setPalmRejectionEnabled(bool value) {
    if (_palmRejectionEnabled == value) return;
    _palmRejectionEnabled = value;
    notifyListeners();
    _persistPrefsMap();
  }

  void togglePalmRejection() {
    _palmRejectionEnabled = !_palmRejectionEnabled;
    notifyListeners();
    _persistPrefsMap();
  }

  void setReadOnlyMode(bool value) {
    if (_readOnlyMode == value) return;
    _readOnlyMode = value;
    notifyListeners();
  }

  void toggleReadOnlyMode() {
    _readOnlyMode = !_readOnlyMode;
    notifyListeners();
  }

  /// Băm mã PIN bằng SHA-256 thuần Dart (FIPS 180-4, không phụ thuộc gói ngoài).
  static String hashPin(String pin) {
    final trimmed = pin.trim();
    if (trimmed.startsWith('sha256_')) return trimmed;
    return 'sha256_${_sha256Hex('chemnote_pin_v3:$trimmed')}';
  }

  /// Xác thực mã PIN (tương thích ngược với mã PIN thuần cũ như '1234' hoặc '0000').
  static bool verifyPin(String input, String? storedPin) {
    final candidate = input.trim();
    final expected = (storedPin ?? '0000').trim();
    if (expected.startsWith('sha256_')) {
      return hashPin(candidate) == expected;
    }
    return candidate == expected;
  }

  static String _sha256Hex(String input) {
    const k = <int>[
      0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1,
      0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
      0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
      0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
      0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
      0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
      0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
      0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
      0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
      0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
      0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ];
    int h0 = 0x6a09e667, h1 = 0xbb67ae85, h2 = 0x3c6ef372, h3 = 0xa54ff53a;
    int h4 = 0x510e527f, h5 = 0x9b05688c, h6 = 0x1f83d9ab, h7 = 0x5be0cd19;

    final bytes = utf8.encode(input);
    final bitLen = bytes.length * 8;
    final paddedLen = ((bytes.length + 9 + 63) ~/ 64) * 64;
    final msg = Uint8List(paddedLen);
    msg.setRange(0, bytes.length, bytes);
    msg[bytes.length] = 0x80;
    final bd = ByteData.sublistView(msg);
    bd.setUint32(paddedLen - 8, (bitLen ~/ 0x100000000) & 0xffffffff);
    bd.setUint32(paddedLen - 4, bitLen & 0xffffffff);

    int rotr(int x, int n) => ((x & 0xffffffff) >> n) | ((x << (32 - n)) & 0xffffffff);

    final w = Uint32List(64);
    for (int offset = 0; offset < paddedLen; offset += 64) {
      for (int i = 0; i < 16; i++) {
        w[i] = bd.getUint32(offset + i * 4);
      }
      for (int i = 16; i < 64; i++) {
        final s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
        final s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
      }
      int a = h0, b = h1, c = h2, d = h3, e = h4, f = h5, g = h6, h = h7;
      for (int i = 0; i < 64; i++) {
        final s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
        final ch = (e & f) ^ ((~e & 0xffffffff) & g);
        final temp1 = (h + s1 + ch + k[i] + w[i]) & 0xffffffff;
        final s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
        final maj = (a & b) ^ (a & c) ^ (b & c);
        final temp2 = (s0 + maj) & 0xffffffff;
        h = g;
        g = f;
        f = e;
        e = (d + temp1) & 0xffffffff;
        d = c;
        c = b;
        b = a;
        a = (temp1 + temp2) & 0xffffffff;
      }
      h0 = (h0 + a) & 0xffffffff;
      h1 = (h1 + b) & 0xffffffff;
      h2 = (h2 + c) & 0xffffffff;
      h3 = (h3 + d) & 0xffffffff;
      h4 = (h4 + e) & 0xffffffff;
      h5 = (h5 + f) & 0xffffffff;
      h6 = (h6 + g) & 0xffffffff;
      h7 = (h7 + h) & 0xffffffff;
    }

    String hex8(int v) => (v & 0xffffffff).toRadixString(16).padLeft(8, '0');
    return '${hex8(h0)}${hex8(h1)}${hex8(h2)}${hex8(h3)}'
        '${hex8(h4)}${hex8(h5)}${hex8(h6)}${hex8(h7)}';
  }

  void addRecentImagePath(String path, {bool notify = true}) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return;
    _recentImagePaths = [
      trimmed,
      ..._recentImagePaths.where((p) => p != trimmed),
    ];
    if (_recentImagePaths.length > 12) {
      _recentImagePaths = _recentImagePaths.sublist(0, 12);
    }
    if (notify) {
      notifyListeners();
    }
  }

  void setVerticalContinuousScroll(bool value) {
    if (_verticalContinuousScroll == value) return;
    _verticalContinuousScroll = value;
    notifyListeners();
    _persistPrefsMap();
  }

  void setFreePaperMovement(bool value) {
    if (_freePaperMovement == value) return;
    _freePaperMovement = value;
    notifyListeners();
    _persistPrefsMap();
  }

  void setZoomAdaptiveStroke(bool value) {
    if (_zoomAdaptiveStroke == value) return;
    _zoomAdaptiveStroke = value;
    notifyListeners();
    _persistPrefsMap();
  }

  void setDoubleTapToZoom(bool value) {
    if (_doubleTapToZoom == value) return;
    _doubleTapToZoom = value;
    notifyListeners();
    _persistPrefsMap();
  }

  void setQuickGesturesEnabled(bool value) {
    if (_quickGesturesEnabled == value) return;
    _quickGesturesEnabled = value;
    notifyListeners();
    _persistPrefsMap();
  }

  void setMPencilDoubleTapEraser(bool value) {
    if (_mPencilDoubleTapEraser == value) return;
    _mPencilDoubleTapEraser = value;
    notifyListeners();
    _persistPrefsMap();
  }

  Future<void> setKeepScreenAwake(bool value) async {
    if (_keepScreenAwake == value) return;
    _keepScreenAwake = value;
    notifyListeners();
    _persistPrefsMap();
    await HardwareService.instance.setKeepScreenOn(value);
  }

  void setScribbleToErase(bool value) {
    if (_scribbleToErase == value) return;
    _scribbleToErase = value;
    notifyListeners();
    _persistPrefsMap();
  }

  void setHoldToSnapShape(bool value) {
    if (_holdToSnapShape == value) return;
    _holdToSnapShape = value;
    notifyListeners();
    _persistPrefsMap();
  }

  void openTab(String notebookId) {
    if (!_openNotebookIds.contains(notebookId)) {
      _openNotebookIds.add(notebookId);
      notifyListeners();
    }
  }

  void closeTab(String notebookId) {
    if (_openNotebookIds.remove(notebookId)) {
      notifyListeners();
    }
  }

  bool isPenStarred(
    ToolType toolType,
    int colorValue,
    double width, {
    double? opacity,
  }) {
    return _favoritePens.any(
      (p) =>
          p.toolType == toolType &&
          p.colorValue == colorValue &&
          (p.width - width).abs() < 0.25 &&
          (opacity == null || (p.opacity - opacity).abs() < 0.05),
    );
  }

  void toggleStarPen(PenPreset preset) {
    final existingIdx = _favoritePens.indexWhere(
      (p) =>
          p.id == preset.id ||
          (p.toolType == preset.toolType &&
              p.colorValue == preset.colorValue &&
              (p.width - preset.width).abs() < 0.25 &&
              (p.opacity - preset.opacity).abs() < 0.05),
    );
    if (existingIdx >= 0) {
      final updated = [..._favoritePens]..removeAt(existingIdx);
      _favoritePens = updated;
    } else {
      _favoritePens = [..._favoritePens, preset];
    }
    notifyListeners();
    unawaited(_storage.saveFavoritePens(_favoritePens));
  }

  void addFavoritePen(PenPreset preset) {
    _favoritePens = [..._favoritePens, preset];
    notifyListeners();
    unawaited(_storage.saveFavoritePens(_favoritePens));
  }

  void updateFavoritePen(PenPreset preset) {
    _favoritePens =
        _favoritePens.map((p) => p.id == preset.id ? preset : p).toList();
    notifyListeners();
    unawaited(_storage.saveFavoritePens(_favoritePens));
  }

  void removeFavoritePen(String presetId) {
    _favoritePens = _favoritePens.where((p) => p.id != presetId).toList();
    notifyListeners();
    unawaited(_storage.saveFavoritePens(_favoritePens));
  }

  void addCustomSticker(String path) {
    if (path.trim().isEmpty || _customStickers.contains(path)) return;
    _customStickers = [path, ..._customStickers];
    notifyListeners();
    unawaited(_storage.saveCustomStickers(_customStickers));
  }

  void removeCustomSticker(String path) {
    if (!_customStickers.contains(path)) return;
    _customStickers = _customStickers.where((p) => p != path).toList();
    notifyListeners();
    unawaited(_storage.saveCustomStickers(_customStickers));
  }

  void addCustomCoverPath(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return;
    _customCoverPaths = [
      trimmed,
      ..._customCoverPaths.where((p) => p != trimmed),
    ];
    _bumpLibraryRevision();
    notifyListeners();
    unawaited(_storage.saveCustomCovers(_customCoverPaths));
  }

  void removeCustomCoverPath(String path) {
    if (!_customCoverPaths.contains(path)) return;
    _customCoverPaths = _customCoverPaths.where((p) => p != path).toList();
    _bumpLibraryRevision();
    notifyListeners();
    unawaited(_storage.saveCustomCovers(_customCoverPaths));
  }

  void setRandomCoverEnabled(bool value) {
    if (_randomCoverEnabled == value) return;
    _randomCoverEnabled = value;
    _bumpLibraryRevision();
    notifyListeners();
    _persistPrefsMap();
  }

  void addRandomCoverPaths(Iterable<String> paths) {
    final cleaned = <String>[];
    for (final raw in paths) {
      final trimmed = raw.trim();
      if (trimmed.isNotEmpty && !cleaned.contains(trimmed)) {
        cleaned.add(trimmed);
      }
    }
    if (cleaned.isEmpty) return;
    final incomingSet = cleaned.toSet();
    _randomCoverPaths = [
      ...cleaned,
      ..._randomCoverPaths.where((p) => !incomingSet.contains(p)),
    ];
    _bumpLibraryRevision();
    notifyListeners();
    unawaited(_storage.saveRandomCovers(_randomCoverPaths));
  }

  void removeRandomCoverPath(String path) {
    if (!_randomCoverPaths.contains(path)) return;
    _randomCoverPaths = _randomCoverPaths.where((p) => p != path).toList();
    if (_lastRandomCoverPicked == path) {
      _lastRandomCoverPicked = null;
    }
    _bumpLibraryRevision();
    notifyListeners();
    unawaited(_storage.saveRandomCovers(_randomCoverPaths));
  }

  void clearRandomCoverPaths() {
    if (_randomCoverPaths.isEmpty) return;
    _randomCoverPaths = [];
    _lastRandomCoverPicked = null;
    _bumpLibraryRevision();
    notifyListeners();
    unawaited(_storage.saveRandomCovers(_randomCoverPaths));
  }

  /// Chọn ngẫu nhiên 1 ảnh bìa trong kho, ưu tiên không lặp lại ngay ảnh vừa chọn trước đó.
  String? pickRandomCoverPath({bool force = false}) {
    if (!force && !_randomCoverEnabled) return null;
    final pool =
        _randomCoverPaths.where((p) => p.trim().isNotEmpty).toList();
    if (pool.isEmpty) return null;
    final candidates = pool.length > 1 && _lastRandomCoverPicked != null
        ? pool.where((p) => p != _lastRandomCoverPicked).toList()
        : pool;
    final activePool = candidates.isNotEmpty ? candidates : pool;
    final chosen = activePool[_random.nextInt(activePool.length)];
    _lastRandomCoverPicked = chosen;
    return chosen;
  }

  Future<void> loadAll() async {
    _isLoading = true;
    _bumpLibraryRevision();
    notifyListeners();
    try {
      final results = await Future.wait<dynamic>([
        _storage.loadFolders(),
        _storage.loadNotebooks(),
        _storage.loadFavoritePens(),
        _storage.loadCustomStickers(),
        _storage.loadCustomCovers(),
        _storage.loadPdfExportDirectory(),
        _storage.loadPenPrefs(),
        _storage.loadImportDirectory(),
        _storage.loadRandomCovers(),
      ]);
      _folders = results[0] as List<Folder>;
      _notebooks = results[1] as List<Notebook>;
      _notebooks.sort(_compareByLastOpened);
      _favoritePens = results[2] as List<PenPreset>;
      _customStickers = results[3] as List<String>;
      _customCoverPaths = results[4] as List<String>;
      _pdfExportDirectory = results[5] as String?;
      _defaultImportDirectory = results[7] as String?;
      _randomCoverPaths = results[8] as List<String>;
      final penPrefs = results[6] as Map<String, dynamic>;
      if (penPrefs.isNotEmpty) {
        _applyPenPrefsMap(penPrefs);
      }

      // Kiểm tra Kho sao lưu bền vững trên máy (Documents/ChemNote/Vault):
      // chỉ tự khôi phục khi cục bộ đang trống (sau khi xóa cài lại app), KHÔNG sao lưu lặp lại toàn bộ mỗi lần mở app.
      final vaultAvailable = await _storage.isDeviceVaultAvailable();
      _isDeviceVaultConnected = vaultAvailable;
      _deviceVaultPath =
          vaultAvailable ? await _storage.getDeviceVaultPath() : null;
      if (vaultAvailable) {
        final bool needsRestore = _notebooks.isEmpty ||
            (_customCoverPaths.isEmpty && _randomCoverPaths.isEmpty);
        if (needsRestore) {
          final restored = await _restoreMissingFromDeviceVaultInternal(
            localPenPrefsWasEmpty: penPrefs.isEmpty,
          );
          _lastVaultRestoredCount = restored.notebooksRestored;
        }
      }
    } finally {
      _isLoading = false;
      _bumpLibraryRevision();
      notifyListeners();
    }
  }

  Future<({int notebooksRestored, int coversRestored})>
      _restoreMissingFromDeviceVaultInternal({
    required bool localPenPrefsWasEmpty,
  }) async {
    final existingIds = _notebooks.map((n) => n.id).toSet();
    final bundle = await _storage.restoreFromDeviceVault(
      existingNotebookIds: existingIds,
      restoreSidecars: true,
    );
    if (bundle == null) {
      return (notebooksRestored: 0, coversRestored: 0);
    }

    int notebooksAdded = 0;
    int coversAdded = 0;

    if (bundle.notebooks.isNotEmpty) {
      final mutable = List<Notebook>.from(_notebooks);
      for (final nb in bundle.notebooks) {
        if (existingIds.add(nb.id)) {
          mutable.add(nb);
          notebooksAdded++;
          await _storage.saveNotebook(nb);
        }
      }
      if (notebooksAdded > 0) {
        mutable.sort(_compareByLastOpened);
        _notebooks = mutable;
      }
    }

    if (bundle.folders != null && bundle.folders!.isNotEmpty) {
      final existingFolderIds = _folders.map((f) => f.id).toSet();
      final nextFolders = List<Folder>.from(_folders);
      bool changed = false;
      for (final f in bundle.folders!) {
        if (existingFolderIds.add(f.id)) {
          nextFolders.add(f);
          changed = true;
        }
      }
      if (changed) {
        _folders = nextFolders;
        await _storage.saveFolders(_folders);
      }
    }

    if (bundle.favoritePens != null &&
        bundle.favoritePens!.isNotEmpty &&
        _favoritePens.isEmpty) {
      _favoritePens = List<PenPreset>.from(bundle.favoritePens!);
      await _storage.saveFavoritePens(_favoritePens);
    }

    if (bundle.customCovers != null && bundle.customCovers!.isNotEmpty) {
      final existing = _customCoverPaths.toSet();
      final next = List<String>.from(_customCoverPaths);
      for (final path in bundle.customCovers!) {
        if (existing.add(path)) {
          next.add(path);
          coversAdded++;
        }
      }
      if (next.length != _customCoverPaths.length) {
        _customCoverPaths = next;
        await _storage.saveCustomCovers(_customCoverPaths);
      }
    }

    if (bundle.randomCovers != null && bundle.randomCovers!.isNotEmpty) {
      final existing = _randomCoverPaths.toSet();
      final next = List<String>.from(_randomCoverPaths);
      for (final path in bundle.randomCovers!) {
        if (existing.add(path)) {
          next.add(path);
          coversAdded++;
        }
      }
      if (next.length != _randomCoverPaths.length) {
        _randomCoverPaths = next;
        await _storage.saveRandomCovers(_randomCoverPaths);
      }
    }

    if (bundle.customStickers != null && bundle.customStickers!.isNotEmpty) {
      final existing = _customStickers.toSet();
      final next = List<String>.from(_customStickers);
      for (final path in bundle.customStickers!) {
        if (existing.add(path)) {
          next.add(path);
        }
      }
      if (next.length != _customStickers.length) {
        _customStickers = next;
        await _storage.saveCustomStickers(_customStickers);
      }
    }

    if (localPenPrefsWasEmpty &&
        bundle.penPrefs != null &&
        bundle.penPrefs!.isNotEmpty) {
      _applyPenPrefsMap(bundle.penPrefs!);
      _persistPrefsMap();
    }

    return (notebooksRestored: notebooksAdded, coversRestored: coversAdded);
  }

  /// Yêu cầu người dùng cấp quyền thư mục bền vững (`Documents/ChemNote/Vault`).
  Future<bool> requestDeviceVaultPermission() async {
    final granted =
        await HardwareService.instance.requestPersistentVaultPermission();
    if (granted) {
      await refreshDeviceVaultStatusAndRestore();
    }
    return granted;
  }

  /// Kiểm tra lại trạng thái quyền Device Vault (khi quay lại từ Cài đặt hệ thống hoặc bấm nút trong Cài đặt):
  /// chỉ chạy sao lưu toàn bộ khi vừa kết nối lần đầu (`!wasConnected && nowConnected`) hoặc `forceBackup == true`.
  Future<({int notebooksRestored, int coversRestored})>
      refreshDeviceVaultStatusAndRestore({bool forceBackup = false}) async {
    final bool wasConnected = _isDeviceVaultConnected;
    final vaultAvailable = await _storage.isDeviceVaultAvailable();
    final vaultPath =
        vaultAvailable ? await _storage.getDeviceVaultPath() : null;
    final bool statusChanged = _isDeviceVaultConnected != vaultAvailable ||
        _deviceVaultPath != vaultPath;
    _isDeviceVaultConnected = vaultAvailable;
    _deviceVaultPath = vaultPath;

    if (!vaultAvailable) {
      if (statusChanged) {
        _bumpLibraryRevision();
        notifyListeners();
      }
      return (notebooksRestored: 0, coversRestored: 0);
    }

    final restored = await _restoreMissingFromDeviceVaultInternal(
      localPenPrefsWasEmpty: false,
    );
    _lastVaultRestoredCount = restored.notebooksRestored;

    final bool shouldBackupAll = (!wasConnected && vaultAvailable) || forceBackup;
    if (shouldBackupAll &&
        (_notebooks.isNotEmpty ||
            _folders.isNotEmpty ||
            _customCoverPaths.isNotEmpty ||
            _randomCoverPaths.isNotEmpty ||
            _favoritePens.isNotEmpty ||
            _customStickers.isNotEmpty)) {
      unawaited(
        _storage.backupAllToDeviceVault(
          notebooks: List<Notebook>.from(_notebooks),
          folders: List<Folder>.from(_folders),
          favoritePens: List<PenPreset>.from(_favoritePens),
          customCovers: List<String>.from(_customCoverPaths),
          randomCovers: List<String>.from(_randomCoverPaths),
          customStickers: List<String>.from(_customStickers),
          penPrefs: _buildPenPrefsMap(),
        ),
      );
    }

    if (statusChanged ||
        restored.notebooksRestored > 0 ||
        restored.coversRestored > 0) {
      _bumpLibraryRevision();
      notifyListeners();
    }
    return restored;
  }

  List<Folder> getSubfolders(String? parentId) {
    final result = _folders.where((f) => f.parentId == parentId).toList();
    result.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return result;
  }

  Folder? getFolderById(String id) {
    for (final folder in _folders) {
      if (folder.id == id) return folder;
    }
    return null;
  }

  /// Trả về đường dẫn phân cấp từ thư mục gốc tới [folderId] (kèm chống vòng lặp).
  List<Folder> getFolderPath(String folderId) {
    final path = <Folder>[];
    final visited = <String>{};
    String? curId = folderId;
    while (curId != null && curId.isNotEmpty && visited.add(curId)) {
      final folder = getFolderById(curId);
      if (folder == null) break;
      path.add(folder);
      curId = folder.parentId;
    }
    return path.reversed.toList();
  }

  /// Thu thập toàn bộ ID thư mục con cháu bên trong [folderId].
  Set<String> getDescendantFolderIds(String folderId) {
    final result = <String>{};
    final queue = <String>[folderId];
    while (queue.isNotEmpty) {
      final current = queue.removeAt(0);
      for (final f in _folders) {
        if (f.parentId == current && result.add(f.id)) {
          queue.add(f.id);
        }
      }
    }
    return result;
  }

  /// Tổng số sổ tay không nằm trong thùng rác thuộc [folderId] và các thư mục con.
  int getTotalNotebookCountInFolder(String folderId) {
    final targetIds = <String>{folderId, ...getDescendantFolderIds(folderId)};
    int count = 0;
    for (final nb in _notebooks) {
      if (!nb.isTrashed &&
          !nb.isBook &&
          nb.folderId != null &&
          targetIds.contains(nb.folderId)) {
        count++;
      }
    }
    return count;
  }

  static int _compareByLastOpened(Notebook a, Notebook b) {
    final cmp = b.effectiveOpenedAt.compareTo(a.effectiveOpenedAt);
    if (cmp != 0) return cmp;
    return b.updatedAt.compareTo(a.updatedAt);
  }

  List<Notebook> getNotebooksInFolder(String? folderId) {
    final result = _notebooks
        .where((n) => !n.isTrashed && !n.isBook && n.folderId == folderId)
        .toList();
    result.sort(_compareByLastOpened);
    return result;
  }

  Notebook? getNotebookById(String id) {
    for (final notebook in _notebooks) {
      if (notebook.id == id) return notebook;
    }
    return null;
  }

  Future<Folder> createFolder({
    required String name,
    String? parentId,
    int colorValue = 0xFF3B82F6,
    String iconName = 'folder',
  }) async {
    final now = DateTime.now();
    final folder = Folder(
      id: _uuid.v4(),
      name: name.trim().isEmpty ? 'Thư mục mới' : name.trim(),
      parentId: parentId,
      colorValue: colorValue,
      iconName: iconName,
      createdAt: now,
      updatedAt: now,
    );
    _folders = [..._folders, folder];
    await _storage.saveFolders(_folders);
    _bumpLibraryRevision();
    notifyListeners();
    return folder;
  }

  Future<void> updateFolder(Folder folder) async {
    final updated = folder.copyWith(updatedAt: DateTime.now());
    _folders = _folders.map((f) => f.id == updated.id ? updated : f).toList();
    await _storage.saveFolders(_folders);
    _bumpLibraryRevision();
    notifyListeners();
  }

  Future<void> moveFolder(String folderId, String? targetParentId) async {
    final folder = getFolderById(folderId);
    if (folder == null) return;
    if (targetParentId == folderId) return;
    if (targetParentId != null &&
        getDescendantFolderIds(folderId).contains(targetParentId)) {
      return;
    }
    final now = DateTime.now();
    final updated = targetParentId == null
        ? folder.copyWith(clearParentId: true, updatedAt: now)
        : folder.copyWith(parentId: targetParentId, updatedAt: now);
    _folders = _folders.map((f) => f.id == folderId ? updated : f).toList();
    await _storage.saveFolders(_folders);
    _bumpLibraryRevision();
    notifyListeners();
  }

  Future<void> deleteFolder(String folderId) async {
    final deleted = getFolderById(folderId);
    final String? promotedParentId =
        (deleted?.parentId == folderId) ? null : deleted?.parentId;
    final now = DateTime.now();

    _folders = _folders.where((f) => f.id != folderId).map((f) {
      if (f.parentId == folderId) {
        return promotedParentId == null
            ? f.copyWith(clearParentId: true, updatedAt: now)
            : f.copyWith(parentId: promotedParentId, updatedAt: now);
      }
      return f;
    }).toList();

    final affectedNotebooks = <Notebook>[];
    _notebooks = _notebooks.map((n) {
      if (n.folderId == folderId) {
        final moved = promotedParentId == null
            ? n.copyWith(clearFolderId: true, updatedAt: now)
            : n.copyWith(folderId: promotedParentId, updatedAt: now);
        affectedNotebooks.add(moved);
        return moved;
      }
      return n;
    }).toList();

    await _storage.saveFolders(_folders);
    for (final nb in affectedNotebooks) {
      if (_pendingSaveNotebooks.containsKey(nb.id)) {
        _pendingSaveNotebooks[nb.id] = nb;
      }
      await _storage.saveNotebookMetadataOnly(nb);
    }
    _bumpLibraryRevision();
    notifyListeners();
  }

  Future<Notebook> createNotebook({
    required String title,
    String? folderId,
    String coverStyle = 'molecular',
    int coverColorValue = 0xFF1E3A5F,
    PaperTemplateType defaultTemplate = PaperTemplateType.sageRibbon,
    PaperColorType defaultPaperColor = PaperColorType.white,
    bool defaultOrientationLandscape = false,
    bool isWhiteboard = false,
    String? customCoverImagePath,
    bool useFirstPageAsCover = false,
    bool autoRandomCover = true,
    List<NotePage>? initialPages,
  }) async {
    final now = DateTime.now();
    final String? resolvedCustomCover = (customCoverImagePath != null &&
            customCoverImagePath.trim().isNotEmpty)
        ? customCoverImagePath.trim()
        : (!useFirstPageAsCover && autoRandomCover
            ? pickRandomCoverPath()
            : null);
    final pages = initialPages ??
        [
          NotePage(
            id: _uuid.v4(),
            index: 0,
            templateType: defaultTemplate,
            paperColor: defaultPaperColor,
            isLandscape: defaultOrientationLandscape,
            isInfiniteWhiteboard: isWhiteboard,
            updatedAt: now,
          ),
        ];

    final notebook = Notebook(
      id: _uuid.v4(),
      title: title.trim().isEmpty ? 'Sổ tay mới' : title.trim(),
      folderId: folderId,
      coverStyle: coverStyle,
      coverColorValue: coverColorValue,
      defaultTemplate: defaultTemplate,
      defaultPaperColor: defaultPaperColor,
      defaultOrientationLandscape: defaultOrientationLandscape,
      isWhiteboard: isWhiteboard,
      customCoverImagePath: resolvedCustomCover,
      useFirstPageAsCover: useFirstPageAsCover,
      pages: pages,
      createdAt: now,
      updatedAt: now,
      lastOpenedAt: now,
      syncStatus: SyncStatus.pendingUpload,
    );

    _notebooks = [notebook, ..._notebooks];
    _notebooks.sort(_compareByLastOpened);
    await _storage.saveNotebook(notebook);
    _bumpLibraryRevision();
    notifyListeners();
    onNotebookChangedForSync?.call(notebook);
    return notebook;
  }

  Future<Notebook> createBook({
    required String title,
    String? author,
    required List<NotePage> pages,
    String coverStyle = 'classic',
    int coverColorValue = 0xFF6B3F27,
    String? customCoverImagePath,
    bool useFirstPageAsCover = true,
  }) async {
    final now = DateTime.now();
    final cleanedTitle = title.trim().isEmpty ? 'Sách mới' : title.trim();
    final cleanedAuthor =
        (author == null || author.trim().isEmpty) ? null : author.trim();
    final cleanedCoverPath = (customCoverImagePath == null ||
            customCoverImagePath.trim().isEmpty)
        ? null
        : customCoverImagePath.trim();
    final normalizedPages = [
      for (int i = 0; i < pages.length; i++) pages[i].copyWith(index: i),
    ];

    final book = Notebook(
      id: _uuid.v4(),
      title: cleanedTitle,
      coverStyle: coverStyle,
      coverColorValue: coverColorValue,
      defaultTemplate: PaperTemplateType.blank,
      defaultPaperColor: PaperColorType.cream,
      defaultOrientationLandscape: false,
      pages: normalizedPages,
      createdAt: now,
      updatedAt: now,
      lastOpenedAt: null,
      syncStatus: SyncStatus.pendingUpload,
      customCoverImagePath: cleanedCoverPath,
      useFirstPageAsCover: useFirstPageAsCover,
      isBook: true,
      bookAuthor: cleanedAuthor,
    );

    _notebooks = [book, ..._notebooks];
    _notebooks.sort(_compareByLastOpened);
    await _storage.saveNotebook(book);
    _bumpLibraryRevision();
    notifyListeners();
    onNotebookChangedForSync?.call(book);
    return book;
  }

  Future<void> updateBookMeta(
    String bookId, {
    String? title,
    String? author,
    bool clearAuthor = false,
    String? customCoverImagePath,
    bool clearCustomCoverImagePath = false,
    bool? useFirstPageAsCover,
    int? coverColorValue,
  }) async {
    final book = getNotebookById(bookId);
    if (book == null) return;
    final cleanedTitle =
        title != null && title.trim().isNotEmpty ? title.trim() : null;
    final cleanedAuthor =
        author != null && author.trim().isNotEmpty ? author.trim() : null;
    final bool shouldClearAuthor =
        clearAuthor || (author != null && author.trim().isEmpty);
    final cleanedCoverPath = customCoverImagePath != null &&
            customCoverImagePath.trim().isNotEmpty
        ? customCoverImagePath.trim()
        : null;
    final bool shouldClearCover = clearCustomCoverImagePath ||
        (customCoverImagePath != null && customCoverImagePath.trim().isEmpty);

    final updated = book.copyWith(
      title: cleanedTitle,
      bookAuthor: shouldClearAuthor ? null : cleanedAuthor,
      clearBookAuthor: shouldClearAuthor,
      customCoverImagePath: shouldClearCover ? null : cleanedCoverPath,
      clearCustomCoverImagePath: shouldClearCover,
      useFirstPageAsCover: useFirstPageAsCover,
      coverColorValue: coverColorValue,
      syncStatus: SyncStatus.pendingUpload,
    );
    await _updateNotebookMetadata(updated);
  }

  Future<void> resetBookProgress(String bookId) async {
    final book = getNotebookById(bookId);
    if (book == null) return;
    _pendingViewportDirtyIds.remove(bookId);
    final updated = book.copyWith(
      lastPageIndex: 0,
      clearViewportState: true,
      clearLastOpenedAt: true,
      updatedAt: DateTime.now(),
      syncStatus: SyncStatus.pendingUpload,
    );
    _notebooks =
        _notebooks.map((n) => n.id == bookId ? updated : n).toList();
    _notebooks.sort(_compareByLastOpened);
    if (_pendingSaveNotebooks.containsKey(bookId)) {
      _pendingSaveNotebooks[bookId] = updated;
    }
    await _storage.saveNotebookMetadataOnly(updated);
    _bumpLibraryRevision();
    notifyListeners();
    onNotebookChangedForSync?.call(updated);
  }

  Future<void> saveBookTextContent(BookTextContent content) async {
    await _storage.saveBookContent(content.bookId, content.toJson());
  }

  Future<BookTextContent?> loadBookTextContent(String bookId) async {
    final raw = await _storage.loadBookContent(bookId);
    if (raw == null) return null;
    try {
      return BookTextContent.fromJson(raw);
    } catch (_) {
      return null;
    }
  }

  Future<Notebook> createNoteFromBookExcerpt({
    required String bookTitle,
    required int pageNumber,
    required String excerpt,
    String? targetNotebookId,
  }) async {
    final now = DateTime.now();
    final safeBookTitle = bookTitle.trim().isEmpty ? 'Sách' : bookTitle.trim();
    final safePageNumber = pageNumber < 1 ? 1 : pageNumber;
    final cleanedExcerpt = excerpt.trim();
    final quoteBody =
        cleanedExcerpt.isEmpty ? 'Trích dẫn từ sách' : cleanedExcerpt;
    final formattedText =
        '“$quoteBody”\n\n— Trích từ "$safeBookTitle" (Trang $safePageNumber)';
    final lineEstimate = (formattedText.length / 44).ceil() +
        '\n'.allMatches(formattedText).length +
        2;
    final boxHeight = (lineEstimate * 26.0).clamp(110.0, 520.0).toDouble();

    final textElement = TextElement(
      id: _uuid.v4(),
      x: 56.0,
      y: 68.0,
      width: 520.0,
      height: boxHeight,
      text: formattedText,
      fontSize: 17.0,
      colorValue: 0xFF1F2937,
    );

    final existingTarget = targetNotebookId != null
        ? getNotebookById(targetNotebookId)
        : null;
    if (existingTarget != null &&
        !existingTarget.isTrashed &&
        !existingTarget.isBook) {
      final newPage = NotePage(
        id: _uuid.v4(),
        index: existingTarget.pages.length,
        templateType: existingTarget.defaultTemplate,
        paperColor: existingTarget.defaultPaperColor,
        isLandscape: existingTarget.defaultOrientationLandscape,
        textElements: [textElement],
        title: 'Trích từ $safeBookTitle (Tr. $safePageNumber)',
        updatedAt: now,
      );
      final updated = existingTarget.copyWith(
        pages: [...existingTarget.pages, newPage],
        lastPageIndex: existingTarget.pages.length,
        lastOpenedAt: now,
        updatedAt: now,
        syncStatus: SyncStatus.pendingUpload,
      );
      await updateNotebook(updated);
      return getNotebookById(updated.id) ?? updated;
    }

    final firstPage = NotePage(
      id: _uuid.v4(),
      index: 0,
      templateType: PaperTemplateType.sageRibbon,
      paperColor: PaperColorType.cream,
      isLandscape: false,
      textElements: [textElement],
      title: 'Trích từ $safeBookTitle (Tr. $safePageNumber)',
      updatedAt: now,
    );
    return createNotebook(
      title: 'Ghi chú: $safeBookTitle',
      defaultTemplate: PaperTemplateType.sageRibbon,
      defaultPaperColor: PaperColorType.cream,
      initialPages: [firstPage],
    );
  }

  bool _hasPendingPageMutations(String notebookId) {
    return _pendingFullSaveNotebookIds.contains(notebookId) ||
        (_pendingDirtyPageIds[notebookId]?.isNotEmpty ?? false) ||
        (_pendingDeletedPageIds[notebookId]?.isNotEmpty ?? false);
  }

  void _cancelPendingSave(String notebookId) {
    _pendingSaveTimers.remove(notebookId)?.cancel();
    _pendingSaveNotebooks.remove(notebookId);
    _pendingSaveTriggerSync.remove(notebookId);
    _pendingDirtyPageIds.remove(notebookId);
    _pendingDeletedPageIds.remove(notebookId);
    _pendingFullSaveNotebookIds.remove(notebookId);
    _pendingViewportDirtyIds.remove(notebookId);
  }

  Future<void> _persistPendingNotebook(
    Notebook toPersist, {
    required bool shouldSync,
    required Set<String> dirtyPageIds,
    required Set<String> deletedPageIds,
    required bool requireFullSave,
    required bool viewportDirty,
  }) async {
    if (!shouldSync) {
      await _storage.saveNotebookViewportOnly(toPersist);
      return;
    }
    if (requireFullSave) {
      await _storage.saveNotebook(toPersist);
      return;
    }
    if (!_storage.isUsingSqlite) {
      await _storage.saveNotebook(toPersist);
      return;
    }
    if (deletedPageIds.isNotEmpty && dirtyPageIds.isEmpty) {
      await _storage.deleteNotebookPages(toPersist, deletedPageIds);
      if (viewportDirty) {
        await _storage.saveNotebookViewportOnly(toPersist);
      }
      return;
    }
    if (deletedPageIds.isEmpty &&
        dirtyPageIds.isNotEmpty &&
        dirtyPageIds.length <= 4) {
      final pagesToSave = <NotePage>[];
      for (final pid in dirtyPageIds) {
        NotePage? found;
        for (final p in toPersist.pages) {
          if (p.id == pid) {
            found = p;
            break;
          }
        }
        if (found == null) {
          pagesToSave.clear();
          break;
        }
        pagesToSave.add(found);
      }
      if (pagesToSave.length == dirtyPageIds.length) {
        for (final page in pagesToSave) {
          await _storage.saveSinglePage(toPersist, page);
        }
        if (viewportDirty) {
          await _storage.saveNotebookViewportOnly(toPersist);
        }
        return;
      }
    }
    await _storage.saveNotebook(toPersist);
  }

  Future<void> _updateNotebookMetadata(
    Notebook notebook, {
    bool markPendingSync = true,
  }) async {
    final updated = notebook.copyWith(
      updatedAt: DateTime.now(),
      syncStatus: markPendingSync && notebook.syncStatus != SyncStatus.localOnly
          ? SyncStatus.pendingUpload
          : notebook.syncStatus,
    );
    final exists = _notebooks.any((n) => n.id == updated.id);
    if (exists) {
      _notebooks =
          _notebooks.map((n) => n.id == updated.id ? updated : n).toList();
    } else {
      _notebooks = [updated, ..._notebooks];
    }
    _notebooks.sort(_compareByLastOpened);
    if (_pendingSaveNotebooks.containsKey(updated.id)) {
      _pendingSaveNotebooks[updated.id] = updated;
    }
    if (exists) {
      await _storage.saveNotebookMetadataOnly(updated);
    } else {
      await _storage.saveNotebook(updated);
    }
    _bumpLibraryRevision();
    notifyListeners();
    if (markPendingSync) {
      onNotebookChangedForSync?.call(updated);
    }
  }

  /// Nối danh sách trang mới vào cuối sổ tay một cách nguyên tử, hủy mọi bộ hẹn giờ lưu cũ
  /// để ngăn bản ghi cũ (viewport/stroke) ghi đè làm mất các trang PDF vừa nhập.
  Future<Notebook?> appendPages(
    String notebookId,
    List<NotePage> newPages,
  ) async {
    final hadPendingPages = _hasPendingPageMutations(notebookId);
    _cancelPendingSave(notebookId);
    final live = getNotebookById(notebookId);
    if (live == null || newPages.isEmpty) return live;

    final now = DateTime.now();
    final startIndex = live.pages.length;
    final normalizedNewPages = <NotePage>[
      for (int i = 0; i < newPages.length; i++)
        newPages[i].copyWith(index: startIndex + i),
    ];
    final combinedPages = <NotePage>[...live.pages, ...normalizedNewPages];

    final updated = live.copyWith(
      pages: combinedPages,
      updatedAt: now,
      syncStatus: live.syncStatus == SyncStatus.localOnly
          ? SyncStatus.localOnly
          : SyncStatus.pendingUpload,
    );
    _notebooks =
        _notebooks.map((n) => n.id == updated.id ? updated : n).toList();
    _notebooks.sort(_compareByLastOpened);
    if (hadPendingPages) {
      await _storage.saveNotebook(updated);
    } else {
      await _storage.appendNotebookPages(updated, normalizedNewPages);
    }
    await _storage.flushNotebookWrites();
    _bumpLibraryRevision();
    notifyListeners();
    onNotebookChangedForSync?.call(updated);
    return updated;
  }

  Future<void> updateNotebook(
    Notebook notebook, {
    bool markPendingSync = true,
  }) async {
    final existing = getNotebookById(notebook.id);
    final bool metadataOnly = existing != null &&
        identical(existing.pages, notebook.pages) &&
        !_hasPendingPageMutations(notebook.id);
    if (!metadataOnly) {
      _cancelPendingSave(notebook.id);
    }
    final updated = notebook.copyWith(
      updatedAt: DateTime.now(),
      syncStatus: markPendingSync && notebook.syncStatus != SyncStatus.localOnly
          ? SyncStatus.pendingUpload
          : notebook.syncStatus,
    );
    final exists = existing != null;
    if (exists) {
      _notebooks =
          _notebooks.map((n) => n.id == updated.id ? updated : n).toList();
    } else {
      _notebooks = [updated, ..._notebooks];
    }
    _notebooks.sort(_compareByLastOpened);
    if (metadataOnly) {
      if (_pendingSaveNotebooks.containsKey(updated.id)) {
        _pendingSaveNotebooks[updated.id] = updated;
      }
      await _storage.saveNotebookMetadataOnly(updated);
    } else {
      await _storage.saveNotebook(updated);
    }
    _bumpLibraryRevision();
    notifyListeners();
    if (markPendingSync) {
      onNotebookChangedForSync?.call(updated);
    }
  }

  /// Cập nhật mốc thời gian mở gần nhất của sổ tay để đưa lên đầu màn hình chính
  /// (chỉ lưu cục bộ, không làm thay đổi `updatedAt` hay đánh dấu cần đồng bộ Drive).
  Future<void> markNotebookOpened(
    String notebookId, {
    bool deferredSave = false,
  }) async {
    final notebook = getNotebookById(notebookId);
    if (notebook == null) return;
    final bool orderChanged =
        _notebooks.isNotEmpty && _notebooks.first.id != notebookId;
    final updated = notebook.copyWith(lastOpenedAt: DateTime.now());
    _notebooks =
        _notebooks.map((n) => n.id == notebookId ? updated : n).toList();
    _notebooks.sort(_compareByLastOpened);
    if (orderChanged) {
      _bumpLibraryRevision();
      notifyListeners();
    }
    if (deferredSave) {
      _pendingViewportDirtyIds.add(notebookId);
      final bool hadEditSync = _pendingSaveTriggerSync.contains(notebookId);
      _scheduleDebouncedNotebookSave(
        updated,
        delay: const Duration(milliseconds: 1200),
        triggerSync: hadEditSync,
      );
      return;
    }
    if (_pendingSaveNotebooks.containsKey(notebookId)) {
      _pendingSaveNotebooks[notebookId] = _pendingSaveNotebooks[notebookId]!
          .copyWith(lastOpenedAt: updated.lastOpenedAt);
    }
    await _storage.saveNotebookViewportOnly(updated);
  }

  /// Lưu lại đúng vị trí trang & cuộn/zoom cuối cùng của sổ tay (chỉ lưu cục bộ,
  /// không làm thay đổi `updatedAt`, không gọi `notifyListeners()` và không kích hoạt Drive sync).
  Future<void> saveNotebookViewportState(
    String notebookId, {
    required int lastPageIndex,
    double? lastScrollOffsetX,
    double? lastScrollOffsetY,
    double? lastZoomScale,
    int? bookTotalPages,
    bool flushImmediately = false,
  }) async {
    final notebook = getNotebookById(notebookId);
    if (notebook == null) return;
    final int? resolvedBookTotalPages =
        (bookTotalPages != null && bookTotalPages > 0)
            ? bookTotalPages
            : notebook.bookTotalPages;
    final int effectiveTotalPages = math.max(
      notebook.pages.length,
      resolvedBookTotalPages ?? 0,
    );
    final int clampedIdx = effectiveTotalPages <= 0
        ? 0
        : lastPageIndex.clamp(0, effectiveTotalPages - 1).toInt();
    final updated = notebook.copyWith(
      lastPageIndex: clampedIdx,
      lastScrollOffsetX: lastScrollOffsetX,
      lastScrollOffsetY: lastScrollOffsetY,
      lastZoomScale: lastZoomScale,
      bookTotalPages: resolvedBookTotalPages,
    );
    _notebooks =
        _notebooks.map((n) => n.id == notebookId ? updated : n).toList();
    if (_pendingSaveNotebooks.containsKey(notebookId)) {
      _pendingSaveNotebooks[notebookId] = _pendingSaveNotebooks[notebookId]!
          .copyWith(
        lastPageIndex: clampedIdx,
        lastScrollOffsetX: lastScrollOffsetX,
        lastScrollOffsetY: lastScrollOffsetY,
        lastZoomScale: lastZoomScale,
        bookTotalPages: resolvedBookTotalPages,
      );
    }
    if (flushImmediately) {
      if (!_pendingSaveTimers.containsKey(notebookId)) {
        await _storage.saveNotebookViewportOnly(updated);
      } else {
        final bool hadEditSync = _pendingSaveTriggerSync.contains(notebookId);
        final dirtyPageIds =
            Set<String>.from(_pendingDirtyPageIds[notebookId] ?? const {});
        final deletedPageIds =
            Set<String>.from(_pendingDeletedPageIds[notebookId] ?? const {});
        final requireFullSave =
            _pendingFullSaveNotebookIds.contains(notebookId);
        _cancelPendingSave(notebookId);
        await _persistPendingNotebook(
          updated,
          shouldSync: hadEditSync,
          dirtyPageIds: dirtyPageIds,
          deletedPageIds: deletedPageIds,
          requireFullSave: requireFullSave,
          viewportDirty: true,
        );
        if (hadEditSync) {
          onNotebookChangedForSync?.call(updated);
        }
      }
      return;
    }
    _pendingViewportDirtyIds.add(notebookId);
    final bool hasEditSync = _pendingSaveTriggerSync.contains(notebookId);
    if (hasEditSync) {
      // Do NOT shorten an active 2800ms edit debounce timer to 900ms on scroll stop!
      // _pendingSaveNotebooks[notebookId] already carries the latest viewport fields.
      return;
    }
    _scheduleDebouncedNotebookSave(
      updated,
      delay: const Duration(milliseconds: 900),
      triggerSync: false,
    );
  }

  Future<void> deleteNotebook(
    String notebookId, {
    bool cleanupOrphans = true,
  }) async {
    final deletedNotebook = getNotebookById(notebookId);
    _openNotebookIds.remove(notebookId);
    _cancelPendingSave(notebookId);
    _notebooks = _notebooks.where((n) => n.id != notebookId).toList();
    await _storage.deleteNotebookFile(notebookId);
    await _storage.deleteBookContent(notebookId);
    _bumpLibraryRevision();
    notifyListeners();
    if (deletedNotebook != null && onNotebookPermanentlyDeletedForSync != null) {
      unawaited(onNotebookPermanentlyDeletedForSync!(deletedNotebook));
    } else {
      onNotebookDeletedForSync?.call(notebookId);
    }
    if (cleanupOrphans) {
      unawaited(
        _storage.cleanupOrphanAssets(
          _notebooks,
          customStickers: _customStickers,
          customCovers: _customCoverPaths,
        ),
      );
    }
  }

  Future<void> toggleFavorite(String notebookId) async {
    final nb = getNotebookById(notebookId);
    if (nb == null) return;
    await _updateNotebookMetadata(nb.copyWith(isFavorite: !nb.isFavorite));
  }

  Future<void> setNotebookLock(
    String notebookId, {
    required bool isLocked,
    String? pinCode,
  }) async {
    final nb = getNotebookById(notebookId);
    if (nb == null) return;
    final hashedPin = pinCode != null
        ? hashPin(pinCode)
        : (nb.pinCode != null ? hashPin(nb.pinCode!) : hashPin('0000'));
    final updated = isLocked
        ? nb.copyWith(isLocked: true, pinCode: hashedPin)
        : nb.copyWith(isLocked: false, clearPinCode: true);
    await _updateNotebookMetadata(updated);
  }

  Future<void> moveToTrash(String notebookId) async {
    final nb = getNotebookById(notebookId);
    if (nb == null) return;
    _openNotebookIds.remove(notebookId);
    await _updateNotebookMetadata(
      nb.copyWith(isTrashed: true, trashedAt: DateTime.now()),
    );
  }

  Future<void> restoreFromTrash(String notebookId) async {
    final nb = getNotebookById(notebookId);
    if (nb == null) return;
    await _updateNotebookMetadata(
      nb.copyWith(isTrashed: false, clearTrashedAt: true),
    );
  }

  Future<void> emptyTrash() async {
    final trashedIds =
        _notebooks.where((n) => n.isTrashed).map((n) => n.id).toList();
    for (final id in trashedIds) {
      await deleteNotebook(id, cleanupOrphans: false);
    }
    if (trashedIds.isNotEmpty) {
      await _storage.cleanupOrphanAssets(
        _notebooks,
        customStickers: _customStickers,
        customCovers: _customCoverPaths,
      );
    }
  }

  Future<void> moveNotebook(String notebookId, String? targetFolderId) async {
    final notebook = getNotebookById(notebookId);
    if (notebook == null) return;
    final updated = targetFolderId == null
        ? notebook.copyWith(clearFolderId: true)
        : notebook.copyWith(folderId: targetFolderId);
    await _updateNotebookMetadata(updated);
  }

  Future<List<Notebook>> duplicateNotebooks(Iterable<String> notebookIds) async {
    final idSet = notebookIds.toSet();
    if (idSet.isEmpty) return const [];
    final now = DateTime.now();
    final created = <Notebook>[];

    for (final id in notebookIds) {
      final src = getNotebookById(id);
      if (src == null) continue;
      final clonedPages = <NotePage>[
        for (int i = 0; i < src.pages.length; i++)
          src.pages[i].copyWith(
            id: _uuid.v4(),
            index: i,
            updatedAt: now,
          ),
      ];
      final copy = Notebook(
        id: _uuid.v4(),
        title: '${src.title} (Bản sao)',
        folderId: src.folderId,
        coverStyle: src.coverStyle,
        coverColorValue: src.coverColorValue,
        defaultTemplate: src.defaultTemplate,
        defaultPaperColor: src.defaultPaperColor,
        defaultOrientationLandscape: src.defaultOrientationLandscape,
        pages: clonedPages,
        createdAt: now,
        updatedAt: now,
        lastOpenedAt: now,
        syncStatus: SyncStatus.pendingUpload,
        isFavorite: false,
        isLocked: false,
        isTrashed: false,
        isWhiteboard: src.isWhiteboard,
        customCoverImagePath: src.customCoverImagePath,
        useFirstPageAsCover: src.useFirstPageAsCover,
        isBook: src.isBook,
        bookAuthor: src.bookAuthor,
      );
      created.add(copy);
    }

    if (created.isEmpty) return const [];
    _notebooks = [...created, ..._notebooks];
    _notebooks.sort(_compareByLastOpened);
    for (final copy in created) {
      await _storage.saveNotebook(copy);
    }
    _bumpLibraryRevision();
    notifyListeners();
    for (final copy in created) {
      onNotebookChangedForSync?.call(copy);
    }
    return created;
  }

  Future<void> moveNotebooks(
    Iterable<String> notebookIds,
    String? targetFolderId,
  ) async {
    final idSet = notebookIds.toSet();
    if (idSet.isEmpty) return;
    final now = DateTime.now();
    final updatedList = <Notebook>[];
    _notebooks = _notebooks.map((nb) {
      if (!idSet.contains(nb.id)) return nb;
      final nextSync = nb.syncStatus != SyncStatus.localOnly
          ? SyncStatus.pendingUpload
          : nb.syncStatus;
      final updated = targetFolderId == null
          ? nb.copyWith(clearFolderId: true, updatedAt: now, syncStatus: nextSync)
          : nb.copyWith(folderId: targetFolderId, updatedAt: now, syncStatus: nextSync);
      updatedList.add(updated);
      return updated;
    }).toList();
    if (updatedList.isEmpty) return;
    _notebooks.sort(_compareByLastOpened);
    for (final nb in updatedList) {
      if (_pendingSaveNotebooks.containsKey(nb.id)) {
        _pendingSaveNotebooks[nb.id] = nb;
      }
      await _storage.saveNotebookMetadataOnly(nb);
    }
    _bumpLibraryRevision();
    notifyListeners();
    for (final nb in updatedList) {
      onNotebookChangedForSync?.call(nb);
    }
  }

  Future<void> updateNotebooksCover(
    Iterable<String> notebookIds, {
    String? coverStyle,
    int? coverColorValue,
    String? customCoverImagePath,
    bool clearCustomCoverImagePath = false,
    bool? useFirstPageAsCover,
  }) async {
    final idSet = notebookIds.toSet();
    if (idSet.isEmpty) return;
    final now = DateTime.now();
    final updatedList = <Notebook>[];
    _notebooks = _notebooks.map((nb) {
      if (!idSet.contains(nb.id)) return nb;
      final updated = nb.copyWith(
        coverStyle: coverStyle,
        coverColorValue: coverColorValue,
        customCoverImagePath: customCoverImagePath,
        clearCustomCoverImagePath: clearCustomCoverImagePath,
        useFirstPageAsCover: useFirstPageAsCover,
        updatedAt: now,
        syncStatus: nb.syncStatus != SyncStatus.localOnly
            ? SyncStatus.pendingUpload
            : nb.syncStatus,
      );
      updatedList.add(updated);
      return updated;
    }).toList();
    if (updatedList.isEmpty) return;
    _notebooks.sort(_compareByLastOpened);
    for (final nb in updatedList) {
      if (_pendingSaveNotebooks.containsKey(nb.id)) {
        _pendingSaveNotebooks[nb.id] = nb;
      }
      await _storage.saveNotebookMetadataOnly(nb);
    }
    _bumpLibraryRevision();
    notifyListeners();
    for (final nb in updatedList) {
      onNotebookChangedForSync?.call(nb);
    }
  }

  Future<void> moveNotebooksToTrash(Iterable<String> notebookIds) async {
    final idSet = notebookIds.toSet();
    if (idSet.isEmpty) return;
    for (final id in idSet) {
      _openNotebookIds.remove(id);
    }
    final now = DateTime.now();
    final updatedList = <Notebook>[];
    _notebooks = _notebooks.map((nb) {
      if (!idSet.contains(nb.id)) return nb;
      final updated = nb.copyWith(
        isTrashed: true,
        trashedAt: now,
        updatedAt: now,
        syncStatus: nb.syncStatus != SyncStatus.localOnly
            ? SyncStatus.pendingUpload
            : nb.syncStatus,
      );
      updatedList.add(updated);
      return updated;
    }).toList();
    if (updatedList.isEmpty) return;
    _notebooks.sort(_compareByLastOpened);
    for (final nb in updatedList) {
      if (_pendingSaveNotebooks.containsKey(nb.id)) {
        _pendingSaveNotebooks[nb.id] = nb;
      }
      await _storage.saveNotebookMetadataOnly(nb);
    }
    _bumpLibraryRevision();
    notifyListeners();
    for (final nb in updatedList) {
      onNotebookChangedForSync?.call(nb);
    }
  }

  Future<void> restoreNotebooksFromTrash(Iterable<String> notebookIds) async {
    final idSet = notebookIds.toSet();
    if (idSet.isEmpty) return;
    final now = DateTime.now();
    final updatedList = <Notebook>[];
    _notebooks = _notebooks.map((nb) {
      if (!idSet.contains(nb.id)) return nb;
      final updated = nb.copyWith(
        isTrashed: false,
        clearTrashedAt: true,
        updatedAt: now,
        syncStatus: nb.syncStatus != SyncStatus.localOnly
            ? SyncStatus.pendingUpload
            : nb.syncStatus,
      );
      updatedList.add(updated);
      return updated;
    }).toList();
    if (updatedList.isEmpty) return;
    _notebooks.sort(_compareByLastOpened);
    for (final nb in updatedList) {
      if (_pendingSaveNotebooks.containsKey(nb.id)) {
        _pendingSaveNotebooks[nb.id] = nb;
      }
      await _storage.saveNotebookMetadataOnly(nb);
    }
    _bumpLibraryRevision();
    notifyListeners();
    for (final nb in updatedList) {
      onNotebookChangedForSync?.call(nb);
    }
  }

  Future<void> deleteNotebooks(Iterable<String> notebookIds) async {
    final ids = notebookIds.toSet().toList();
    if (ids.isEmpty) return;
    for (final id in ids) {
      await deleteNotebook(id, cleanupOrphans: false);
    }
    await _storage.cleanupOrphanAssets(
      _notebooks,
      customStickers: _customStickers,
      customCovers: _customCoverPaths,
    );
  }

  Future<void> upsertNotebookFromSync(Notebook remoteNotebook) async {
    final pendingLocal = _pendingSaveNotebooks[remoteNotebook.id];
    if (pendingLocal != null &&
        pendingLocal.updatedAt.isAfter(remoteNotebook.updatedAt)) {
      return;
    }
    final existing = getNotebookById(remoteNotebook.id);
    if (existing != null &&
        existing.syncStatus == SyncStatus.pendingUpload &&
        existing.pages.length > remoteNotebook.pages.length) {
      return;
    }
    _cancelPendingSave(remoteNotebook.id);

    final synced = remoteNotebook.copyWith(
      syncStatus: SyncStatus.synced,
      lastOpenedAt: existing?.lastOpenedAt ?? remoteNotebook.lastOpenedAt,
      lastPageIndex: existing?.lastPageIndex ?? remoteNotebook.lastPageIndex,
      lastScrollOffsetX:
          existing?.lastScrollOffsetX ?? remoteNotebook.lastScrollOffsetX,
      lastScrollOffsetY:
          existing?.lastScrollOffsetY ?? remoteNotebook.lastScrollOffsetY,
      lastZoomScale: existing?.lastZoomScale ?? remoteNotebook.lastZoomScale,
      bookTotalPages:
          existing?.bookTotalPages ?? remoteNotebook.bookTotalPages,
    );
    final exists = existing != null;
    if (exists) {
      _notebooks =
          _notebooks.map((n) => n.id == synced.id ? synced : n).toList();
    } else {
      _notebooks = [synced, ..._notebooks];
    }
    _notebooks.sort(_compareByLastOpened);
    await _storage.saveNotebook(synced);
    _bumpLibraryRevision();
    notifyListeners();
  }

  final Set<String> _pendingDeferredSyncMetaIds = <String>{};
  Timer? _deferredSyncMetaTimer;
  bool _hasDeferredSyncNotify = false;

  void _scheduleDeferredSyncMetadataFlush({
    Duration delay = const Duration(milliseconds: 2000),
  }) {
    _deferredSyncMetaTimer?.cancel();
    _deferredSyncMetaTimer = Timer(delay, () {
      if (isUserWritingBusy) {
        _scheduleDeferredSyncMetadataFlush(
          delay: const Duration(milliseconds: 2000),
        );
        return;
      }
      _deferredSyncMetaTimer = null;
      final ids = Set<String>.from(_pendingDeferredSyncMetaIds);
      _pendingDeferredSyncMetaIds.clear();
      for (final id in ids) {
        final live = getNotebookById(id);
        if (live != null) {
          unawaited(_storage.saveNotebookMetadataOnly(live));
        }
      }
      if (_hasDeferredSyncNotify) {
        _hasDeferredSyncNotify = false;
        notifyListeners();
      }
    });
  }

  Future<void> _drainDeferredSyncMetadata() async {
    _deferredSyncMetaTimer?.cancel();
    _deferredSyncMetaTimer = null;
    final ids = Set<String>.from(_pendingDeferredSyncMetaIds);
    _pendingDeferredSyncMetaIds.clear();
    for (final id in ids) {
      final live = getNotebookById(id);
      if (live != null) {
        await _storage.saveNotebookMetadataOnly(live);
      }
    }
    if (_hasDeferredSyncNotify) {
      _hasDeferredSyncNotify = false;
      notifyListeners();
    }
  }

  Future<void> updateNotebookSyncStatus(
    String notebookId,
    SyncStatus status, {
    String? driveFileId,
    String? drivePdfFileId,
  }) async {
    final notebook = getNotebookById(notebookId);
    if (notebook == null) return;
    final updated = notebook.copyWith(
      syncStatus: status,
      driveFileId: driveFileId ?? notebook.driveFileId,
      drivePdfFileId: drivePdfFileId ?? notebook.drivePdfFileId,
    );
    _notebooks =
        _notebooks.map((n) => n.id == notebookId ? updated : n).toList();
    if (_pendingSaveNotebooks.containsKey(notebookId)) {
      _pendingSaveNotebooks[notebookId] = updated;
    }
    final bool busy = isUserWritingBusy;
    final bool skipDiskWrite = status == SyncStatus.syncing &&
        driveFileId == null &&
        drivePdfFileId == null;
    if (!skipDiskWrite) {
      if (busy) {
        _pendingDeferredSyncMetaIds.add(notebookId);
        _scheduleDeferredSyncMetadataFlush();
      } else {
        await _storage.saveNotebookMetadataOnly(updated);
      }
    }
    _bumpLibraryRevision();
    if (busy) {
      _hasDeferredSyncNotify = true;
      _scheduleDeferredSyncMetadataFlush();
    } else {
      notifyListeners();
    }
  }

  Future<NotePage?> addPage(
    String notebookId, {
    PaperTemplateType? templateType,
    PaperColorType? paperColor,
    bool? isLandscape,
    bool? isInfiniteWhiteboard,
    String? pdfBackgroundPath,
    int? pdfPageNumber,
    String? title,
    int? insertAfterIndex,
    bool deferSave = false,
  }) async {
    final notebook = getNotebookById(notebookId);
    if (notebook == null) return null;
    final now = DateTime.now();
    final targetIndex = insertAfterIndex != null
        ? (insertAfterIndex + 1).clamp(0, notebook.pages.length)
        : notebook.pages.length;

    final page = NotePage(
      id: _uuid.v4(),
      index: targetIndex,
      templateType: templateType ?? notebook.defaultTemplate,
      paperColor: paperColor ?? notebook.defaultPaperColor,
      isLandscape: isLandscape ?? notebook.defaultOrientationLandscape,
      isInfiniteWhiteboard: isInfiniteWhiteboard ?? notebook.isWhiteboard,
      pdfBackgroundPath: pdfBackgroundPath,
      pdfPageNumber: pdfPageNumber,
      title: title,
      updatedAt: now,
    );

    final updatedPages = [...notebook.pages]..insert(targetIndex, page);
    final reindexed = [
      for (int i = 0; i < updatedPages.length; i++)
        updatedPages[i].copyWith(index: i)
    ];

    final updatedNotebook = notebook.copyWith(
      pages: reindexed,
      updatedAt: now,
      syncStatus: notebook.syncStatus != SyncStatus.localOnly
          ? SyncStatus.pendingUpload
          : notebook.syncStatus,
    );
    if (deferSave) {
      _notebooks =
          _notebooks.map((n) => n.id == updatedNotebook.id ? updatedNotebook : n).toList();
      _notebooks.sort(_compareByLastOpened);
      _bumpLibraryRevision();
      notifyListeners();
      _pendingFullSaveNotebookIds.add(updatedNotebook.id);
      _scheduleDebouncedNotebookSave(
        updatedNotebook,
        delay: const Duration(milliseconds: 500),
      );
      return reindexed[targetIndex];
    }
    await updateNotebook(updatedNotebook);
    return reindexed[targetIndex];
  }

  bool _isStylusDrawingActive = false;
  int _lastStylusActivityMs = 0;
  bool _isViewportScrollingActive = false;
  int _lastViewportScrollMs = 0;
  bool get isStylusDrawingActive => _isStylusDrawingActive;
  bool get isUserWritingBusy {
    if (_isStylusDrawingActive || _isViewportScrollingActive) return true;
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    if (_lastStylusActivityMs > 0 && (nowMs - _lastStylusActivityMs) < 3500) {
      return true;
    }
    if (_lastViewportScrollMs > 0 && (nowMs - _lastViewportScrollMs) < 1200) {
      return true;
    }
    return false;
  }

  void setStylusDrawingActive(bool active) {
    _isStylusDrawingActive = active;
    _lastStylusActivityMs = DateTime.now().millisecondsSinceEpoch;
  }

  void setViewportScrollingActive(bool active) {
    _isViewportScrollingActive = active;
    _lastViewportScrollMs = DateTime.now().millisecondsSinceEpoch;
  }

  void notifyViewportScrollActivity() {
    _lastViewportScrollMs = DateTime.now().millisecondsSinceEpoch;
  }

  /// Refreshes the writing-busy cooldown (e.g. on M-Pencil 3 hover) without
  /// triggering widget rebuilds so background JSON/Vault/Drive work yields
  /// before the nib touches the screen.
  void notifyStylusActivity() {
    _lastStylusActivityMs = DateTime.now().millisecondsSinceEpoch;
  }

  Future<void> updatePage(
    String notebookId,
    NotePage page, {
    bool notify = true,
  }) async {
    final notebook = getNotebookById(notebookId);
    if (notebook == null) return;
    final now = DateTime.now();
    final updatedPage = page.copyWith(updatedAt: now);
    final pages = notebook.pages
        .map((p) => p.id == updatedPage.id ? updatedPage : p)
        .toList();
    final updated = notebook.copyWith(
      pages: pages,
      updatedAt: now,
      syncStatus: notebook.syncStatus != SyncStatus.localOnly
          ? SyncStatus.pendingUpload
          : notebook.syncStatus,
    );
    _notebooks =
        _notebooks.map((n) => n.id == updated.id ? updated : n).toList();
    final bool dayChanged = notebook.updatedAt.year != now.year ||
        notebook.updatedAt.month != now.month ||
        notebook.updatedAt.day != now.day;
    final bool syncChanged = updated.syncStatus != notebook.syncStatus;
    if (dayChanged || syncChanged) {
      _bumpLibraryRevision();
    }
    if (notify) {
      notifyListeners();
    }
    _pendingDirtyPageIds
        .putIfAbsent(updated.id, () => <String>{})
        .add(updatedPage.id);
    _scheduleDebouncedNotebookSave(updated);
  }

  void _scheduleDebouncedNotebookSave(
    Notebook notebook, {
    Duration delay = const Duration(milliseconds: 2800),
    bool triggerSync = true,
  }) {
    _pendingSaveNotebooks[notebook.id] = notebook;
    if (triggerSync) {
      _pendingSaveTriggerSync.add(notebook.id);
    }
    _pendingSaveTimers[notebook.id]?.cancel();
    _pendingSaveTimers[notebook.id] = Timer(
      delay,
      () {
        if (isUserWritingBusy) {
          final latest = _pendingSaveNotebooks[notebook.id];
          if (latest != null) {
            _scheduleDebouncedNotebookSave(
              latest,
              delay: const Duration(milliseconds: 1500),
              triggerSync: _pendingSaveTriggerSync.contains(notebook.id),
            );
          }
          return;
        }
        _pendingSaveTimers.remove(notebook.id);
        final pending = _pendingSaveNotebooks.remove(notebook.id);
        final shouldSync = _pendingSaveTriggerSync.remove(notebook.id);
        final dirtyPageIds = _pendingDirtyPageIds.remove(notebook.id) ??
            const <String>{};
        final deletedPageIds = _pendingDeletedPageIds.remove(notebook.id) ??
            const <String>{};
        final requireFullSave =
            _pendingFullSaveNotebookIds.remove(notebook.id);
        final viewportDirty = _pendingViewportDirtyIds.remove(notebook.id);
        if (pending != null) {
          final live = getNotebookById(pending.id);
          if (live == null) return;
          final Notebook toPersist;
          if (!shouldSync) {
            // Lưu viewport-only: chỉ ghép các trường vị trí trang/cuộn/zoom vào sổ live mới nhất,
            // tuyệt đối không ghi đè danh sách trang bằng snapshot cũ.
            toPersist = live.copyWith(
              lastPageIndex: pending.lastPageIndex,
              lastScrollOffsetX: pending.lastScrollOffsetX,
              lastScrollOffsetY: pending.lastScrollOffsetY,
              lastZoomScale: pending.lastZoomScale,
              bookTotalPages: pending.bookTotalPages ?? live.bookTotalPages,
              lastOpenedAt: pending.lastOpenedAt ?? live.lastOpenedAt,
            );
          } else {
            toPersist = live.updatedAt.isAfter(pending.updatedAt) ||
                    live.pages.length > pending.pages.length
                ? live
                : pending;
          }
          unawaited(
            _persistPendingNotebook(
              toPersist,
              shouldSync: shouldSync,
              dirtyPageIds: dirtyPageIds,
              deletedPageIds: deletedPageIds,
              requireFullSave: requireFullSave,
              viewportDirty: viewportDirty,
            ),
          );
          if (shouldSync) {
            onNotebookChangedForSync?.call(toPersist);
          }
        }
      },
    );
  }

  /// Ghi ngay toàn bộ các sổ tay đang chờ debounce xuống đĩa (gọi khi thoát trình ghi chú / tạm dừng app).
  Future<void> flushPendingSaves({
    bool onlyEdited = false,
    bool checkpoint = false,
  }) async {
    await _drainDeferredSyncMetadata();
    if (!onlyEdited) {
      for (final timer in _pendingSaveTimers.values) {
        timer.cancel();
      }
      _pendingSaveTimers.clear();
      if (_pendingSaveNotebooks.isEmpty) {
        _pendingSaveTriggerSync.clear();
        _pendingDirtyPageIds.clear();
        _pendingDeletedPageIds.clear();
        _pendingFullSaveNotebookIds.clear();
        _pendingViewportDirtyIds.clear();
        await _storage.flushNotebookWrites();
        await _storage.flushSidecarWrites();
        if (checkpoint) {
          await _storage.checkpointWal();
        }
        return;
      }
      final batch = List<Notebook>.from(_pendingSaveNotebooks.values);
      _pendingSaveNotebooks.clear();
      final syncIds = Set<String>.from(_pendingSaveTriggerSync);
      _pendingSaveTriggerSync.clear();
      final dirtyByNotebook = Map<String, Set<String>>.from(_pendingDirtyPageIds);
      _pendingDirtyPageIds.clear();
      final deletedByNotebook =
          Map<String, Set<String>>.from(_pendingDeletedPageIds);
      _pendingDeletedPageIds.clear();
      final fullSaveIds = Set<String>.from(_pendingFullSaveNotebookIds);
      _pendingFullSaveNotebookIds.clear();
      final viewportDirtyIds = Set<String>.from(_pendingViewportDirtyIds);
      _pendingViewportDirtyIds.clear();
      for (final nb in batch) {
        final live = getNotebookById(nb.id);
        if (live == null) continue;
        final isSyncEdit = syncIds.contains(nb.id);
        final toPersist = isSyncEdit
            ? (live.updatedAt.isAfter(nb.updatedAt) ||
                    live.pages.length > nb.pages.length
                ? live
                : nb)
            : live.copyWith(
                lastPageIndex: nb.lastPageIndex,
                lastScrollOffsetX: nb.lastScrollOffsetX,
                lastScrollOffsetY: nb.lastScrollOffsetY,
                lastZoomScale: nb.lastZoomScale,
                bookTotalPages: nb.bookTotalPages ?? live.bookTotalPages,
                lastOpenedAt: nb.lastOpenedAt ?? live.lastOpenedAt,
              );
        await _persistPendingNotebook(
          toPersist,
          shouldSync: isSyncEdit,
          dirtyPageIds: dirtyByNotebook[nb.id] ?? const <String>{},
          deletedPageIds: deletedByNotebook[nb.id] ?? const <String>{},
          requireFullSave: fullSaveIds.contains(nb.id),
          viewportDirty: viewportDirtyIds.contains(nb.id),
        );
        if (isSyncEdit) {
          onNotebookChangedForSync?.call(toPersist);
        }
      }
      await _storage.flushNotebookWrites();
      await _storage.flushSidecarWrites();
      if (checkpoint) {
        await _storage.checkpointWal();
      }
      return;
    }

    if (_pendingSaveTriggerSync.isEmpty || _pendingSaveNotebooks.isEmpty) {
      await _storage.flushNotebookWrites();
      await _storage.flushSidecarWrites();
      if (checkpoint) {
        await _storage.checkpointWal();
      }
      return;
    }
    final editedIds = Set<String>.from(_pendingSaveTriggerSync);
    final batch = <({
      Notebook notebook,
      Set<String> dirtyPageIds,
      Set<String> deletedPageIds,
      bool requireFullSave,
      bool viewportDirty,
    })>[];
    for (final id in editedIds) {
      _pendingSaveTimers.remove(id)?.cancel();
      _pendingSaveTriggerSync.remove(id);
      final pending = _pendingSaveNotebooks.remove(id);
      final dirtyPageIds = _pendingDirtyPageIds.remove(id) ?? const <String>{};
      final deletedPageIds =
          _pendingDeletedPageIds.remove(id) ?? const <String>{};
      final requireFullSave = _pendingFullSaveNotebookIds.remove(id);
      final viewportDirty = _pendingViewportDirtyIds.remove(id);
      if (pending != null) {
        final live = getNotebookById(id);
        if (live != null) {
          batch.add((
            notebook: live.updatedAt.isAfter(pending.updatedAt) ||
                    live.pages.length > pending.pages.length
                ? live
                : pending,
            dirtyPageIds: dirtyPageIds,
            deletedPageIds: deletedPageIds,
            requireFullSave: requireFullSave,
            viewportDirty: viewportDirty,
          ));
        }
      }
    }
    for (final entry in batch) {
      await _persistPendingNotebook(
        entry.notebook,
        shouldSync: true,
        dirtyPageIds: entry.dirtyPageIds,
        deletedPageIds: entry.deletedPageIds,
        requireFullSave: entry.requireFullSave,
        viewportDirty: entry.viewportDirty,
      );
      onNotebookChangedForSync?.call(entry.notebook);
    }
    await _storage.flushNotebookWrites();
    await _storage.flushSidecarWrites();
    if (checkpoint) {
      await _storage.checkpointWal();
    }
  }

  @override
  void dispose() {
    _deferredSyncMetaTimer?.cancel();
    _deferredSyncMetaTimer = null;
    _pendingDeferredSyncMetaIds.clear();
    _hasDeferredSyncNotify = false;
    for (final timer in _pendingSaveTimers.values) {
      timer.cancel();
    }
    _pendingSaveTimers.clear();
    _pendingSaveNotebooks.clear();
    _pendingSaveTriggerSync.clear();
    _pendingDirtyPageIds.clear();
    _pendingDeletedPageIds.clear();
    _pendingFullSaveNotebookIds.clear();
    _pendingViewportDirtyIds.clear();
    super.dispose();
  }

  Future<void> deletePage(
    String notebookId,
    String pageId, {
    bool deferSave = false,
  }) async {
    final notebook = getNotebookById(notebookId);
    if (notebook == null || notebook.pages.length <= 1) return;
    final remaining = notebook.pages.where((p) => p.id != pageId).toList();
    if (remaining.length == notebook.pages.length) return;
    final reindexed = [
      for (int i = 0; i < remaining.length; i++) remaining[i].copyWith(index: i)
    ];
    final updated = notebook.copyWith(
      pages: reindexed,
      updatedAt: DateTime.now(),
      syncStatus: notebook.syncStatus != SyncStatus.localOnly
          ? SyncStatus.pendingUpload
          : notebook.syncStatus,
    );
    if (!deferSave) {
      final hadPendingPages = _hasPendingPageMutations(notebookId);
      _cancelPendingSave(notebookId);
      _notebooks =
          _notebooks.map((n) => n.id == updated.id ? updated : n).toList();
      _notebooks.sort(_compareByLastOpened);
      if (hadPendingPages) {
        await _storage.saveNotebook(updated);
      } else {
        await _storage.deleteNotebookPages(updated, <String>{pageId});
      }
      _bumpLibraryRevision();
      notifyListeners();
      onNotebookChangedForSync?.call(updated);
      return;
    }
    _notebooks =
        _notebooks.map((n) => n.id == updated.id ? updated : n).toList();
    _bumpLibraryRevision();
    notifyListeners();
    _pendingDirtyPageIds[notebookId]?.remove(pageId);
    _pendingDeletedPageIds
        .putIfAbsent(notebookId, () => <String>{})
        .add(pageId);
    _scheduleDebouncedNotebookSave(
      updated,
      delay: const Duration(milliseconds: 650),
      triggerSync: true,
    );
  }

  /// Chèn một hoặc nhiều trang vào vị trí [insertIndex] (mặc định cuối sổ tay) và đánh số lại chỉ mục.
  Future<void> insertPagesAt(
    String notebookId,
    List<NotePage> newPages, {
    int? insertIndex,
  }) async {
    if (newPages.isEmpty) return;
    final notebook = getNotebookById(notebookId);
    if (notebook == null) return;
    final targetIdx = (insertIndex ?? notebook.pages.length)
        .clamp(0, notebook.pages.length)
        .toInt();
    final updatedList = [...notebook.pages]..insertAll(targetIdx, newPages);
    final reindexed = [
      for (int i = 0; i < updatedList.length; i++)
        updatedList[i].copyWith(index: i)
    ];
    await updateNotebook(notebook.copyWith(pages: reindexed));
  }

  /// Xóa hàng loạt trang theo [pageIds] nhưng luôn giữ lại tối thiểu 1 trang trong sổ tay.
  Future<void> deletePages(
    String notebookId,
    Set<String> pageIds, {
    bool deferSave = false,
  }) async {
    if (pageIds.isEmpty) return;
    final notebook = getNotebookById(notebookId);
    if (notebook == null || notebook.pages.length <= 1) return;
    var remaining =
        notebook.pages.where((p) => !pageIds.contains(p.id)).toList();
    if (remaining.isEmpty) {
      remaining = [notebook.pages.first];
    }
    if (remaining.length == notebook.pages.length) return;
    final remainingIds = remaining.map((p) => p.id).toSet();
    final deletedIds = notebook.pages
        .where((p) => !remainingIds.contains(p.id))
        .map((p) => p.id)
        .toSet();
    final reindexed = [
      for (int i = 0; i < remaining.length; i++) remaining[i].copyWith(index: i)
    ];
    final updated = notebook.copyWith(
      pages: reindexed,
      updatedAt: DateTime.now(),
      syncStatus: notebook.syncStatus != SyncStatus.localOnly
          ? SyncStatus.pendingUpload
          : notebook.syncStatus,
    );
    if (!deferSave) {
      final hadPendingPages = _hasPendingPageMutations(notebookId);
      _cancelPendingSave(notebookId);
      _notebooks =
          _notebooks.map((n) => n.id == updated.id ? updated : n).toList();
      _notebooks.sort(_compareByLastOpened);
      if (hadPendingPages) {
        await _storage.saveNotebook(updated);
      } else {
        await _storage.deleteNotebookPages(updated, deletedIds);
      }
      _bumpLibraryRevision();
      notifyListeners();
      onNotebookChangedForSync?.call(updated);
      return;
    }
    _notebooks =
        _notebooks.map((n) => n.id == updated.id ? updated : n).toList();
    _bumpLibraryRevision();
    notifyListeners();
    _pendingDirtyPageIds[notebookId]?.removeAll(deletedIds);
    _pendingDeletedPageIds
        .putIfAbsent(notebookId, () => <String>{})
        .addAll(deletedIds);
    _scheduleDebouncedNotebookSave(
      updated,
      delay: const Duration(milliseconds: 650),
      triggerSync: true,
    );
  }

  Future<void> toggleBookmark(String notebookId, String pageId) async {
    final notebook = getNotebookById(notebookId);
    if (notebook == null) return;
    final now = DateTime.now();
    NotePage? toggledPage;
    final pages = notebook.pages.map((p) {
      if (p.id == pageId) {
        toggledPage = p.copyWith(
          isBookmarked: !p.isBookmarked,
          updatedAt: now,
        );
        return toggledPage!;
      }
      return p;
    }).toList();
    final targetPage = toggledPage;
    if (targetPage == null) return;
    final updated = notebook.copyWith(
      pages: pages,
      updatedAt: now,
      syncStatus: notebook.syncStatus != SyncStatus.localOnly
          ? SyncStatus.pendingUpload
          : notebook.syncStatus,
    );
    _notebooks =
        _notebooks.map((n) => n.id == updated.id ? updated : n).toList();
    _notebooks.sort(_compareByLastOpened);
    if (_pendingSaveNotebooks.containsKey(notebookId)) {
      _pendingSaveNotebooks[notebookId] = updated;
    }
    _pendingDirtyPageIds[notebookId]?.remove(pageId);
    await _storage.saveSinglePage(updated, targetPage);
    _bumpLibraryRevision();
    notifyListeners();
    onNotebookChangedForSync?.call(updated);
  }

  /// Cập nhật hoặc xóa tiêu đề (tên) của một trang cụ thể trong sổ tay (lưu riêng 1 trang qua SQLite).
  Future<void> updatePageTitle(
    String notebookId,
    String pageId,
    String? title,
  ) async {
    final String? normalized =
        (title == null || title.trim().isEmpty) ? null : title.trim();
    final notebook = getNotebookById(notebookId);
    if (notebook == null) return;
    NotePage? existingPage;
    for (final p in notebook.pages) {
      if (p.id == pageId) {
        existingPage = p;
        break;
      }
    }
    if (existingPage == null) return;
    final String? currentNormalized =
        (existingPage.title == null || existingPage.title!.trim().isEmpty)
            ? null
            : existingPage.title!.trim();
    if (currentNormalized == normalized) return;

    final now = DateTime.now();
    NotePage? renamedPage;
    final pages = notebook.pages.map((p) {
      if (p.id == pageId) {
        renamedPage = normalized == null
            ? p.copyWith(clearTitle: true, updatedAt: now)
            : p.copyWith(title: normalized, updatedAt: now);
        return renamedPage!;
      }
      return p;
    }).toList();
    final targetPage = renamedPage;
    if (targetPage == null) return;
    final updated = notebook.copyWith(
      pages: pages,
      updatedAt: now,
      syncStatus: notebook.syncStatus != SyncStatus.localOnly
          ? SyncStatus.pendingUpload
          : notebook.syncStatus,
    );
    _notebooks =
        _notebooks.map((n) => n.id == updated.id ? updated : n).toList();
    _notebooks.sort(_compareByLastOpened);
    if (_pendingSaveNotebooks.containsKey(notebookId)) {
      _pendingSaveNotebooks[notebookId] = updated;
    }
    _pendingDirtyPageIds[notebookId]?.remove(pageId);
    await _storage.saveSinglePage(updated, targetPage);
    _bumpLibraryRevision();
    notifyListeners();
    onNotebookChangedForSync?.call(updated);
  }

  Future<void> reorderPages(
    String notebookId,
    int oldIndex,
    int newIndex,
  ) async {
    final notebook = getNotebookById(notebookId);
    if (notebook == null) return;
    if (oldIndex < 0 ||
        oldIndex >= notebook.pages.length ||
        newIndex < 0 ||
        newIndex >= notebook.pages.length) {
      return;
    }
    final list = [...notebook.pages];
    final item = list.removeAt(oldIndex);
    list.insert(newIndex, item);
    final reindexed = [
      for (int i = 0; i < list.length; i++) list[i].copyWith(index: i)
    ];
    final hadPendingPages = _hasPendingPageMutations(notebookId);
    _cancelPendingSave(notebookId);
    final updated = notebook.copyWith(
      pages: reindexed,
      updatedAt: DateTime.now(),
      syncStatus: notebook.syncStatus != SyncStatus.localOnly
          ? SyncStatus.pendingUpload
          : notebook.syncStatus,
    );
    _notebooks =
        _notebooks.map((n) => n.id == updated.id ? updated : n).toList();
    _notebooks.sort(_compareByLastOpened);
    if (hadPendingPages) {
      await _storage.saveNotebook(updated);
    } else {
      await _storage.reorderNotebookPages(updated);
    }
    _bumpLibraryRevision();
    notifyListeners();
    onNotebookChangedForSync?.call(updated);
  }

  /// Khôi phục nguyên vẹn danh sách trang của sổ tay (dùng cho Hoàn tác / Làm lại cấp trang).
  Future<void> replaceNotebookPages(
    String notebookId,
    List<NotePage> pages,
  ) async {
    if (pages.isEmpty) return;
    final notebook = getNotebookById(notebookId);
    if (notebook == null) return;
    final reindexed = [
      for (int i = 0; i < pages.length; i++) pages[i].copyWith(index: i),
    ];
    await updateNotebook(
      notebook.copyWith(
        pages: reindexed,
        updatedAt: DateTime.now(),
      ),
    );
  }

  List<BookmarkedPageRef> get bookmarkedPages {
    final refs = <BookmarkedPageRef>[];
    for (final notebook in _notebooks) {
      if (notebook.isTrashed) continue;
      for (final page in notebook.pages) {
        if (page.isBookmarked) {
          refs.add(BookmarkedPageRef(notebook: notebook, page: page));
        }
      }
    }
    refs.sort((a, b) => b.page.updatedAt.compareTo(a.page.updatedAt));
    return refs;
  }

  List<SearchResult> search(String query) {
    final normalized = query.trim().toLowerCase();
    if (normalized.isEmpty) return [];

    final results = <SearchResult>[];
    for (final notebook in _notebooks) {
      if (notebook.isTrashed) continue;
      if (notebook.title.toLowerCase().contains(normalized)) {
        results.add(
          SearchResult(
            notebook: notebook,
            matchSnippet: notebook.title,
            matchSource: 'Tên sổ tay',
          ),
        );
      }

      for (final page in notebook.pages) {
        if (page.title != null &&
            page.title!.toLowerCase().contains(normalized)) {
          results.add(
            SearchResult(
              notebook: notebook,
              page: page,
              matchSnippet: page.title!,
              matchSource: 'Tiêu đề trang ${page.index + 1}',
            ),
          );
        }

        for (final textEl in page.textElements) {
          if (textEl.text.toLowerCase().contains(normalized)) {
            results.add(
              SearchResult(
                notebook: notebook,
                page: page,
                matchSnippet: textEl.text.trim(),
                matchSource: 'Nội dung trang ${page.index + 1}',
              ),
            );
            break;
          }
        }
      }
    }
    return results;
  }
}
