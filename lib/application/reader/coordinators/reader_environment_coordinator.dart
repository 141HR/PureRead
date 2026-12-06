import 'dart:async';
import 'dart:developer' as developer;

import '../../../domain/domain.dart';
import '../reader_session_state.dart';
import '../reader_theme_x.dart';
import 'reader_session_context.dart';

typedef InitialEnvironmentSnapshot = ({
  List<ReaderTheme> themes,
  ReaderTheme activeTheme,
  bool keepScreenOn,
  bool volumeKeyPaging,
  bool safeAreaEnabled,
});

/// Coordinates reader themes, typography updates, custom font loading/import,
/// overlay/TOC-order UI flags, and OS hardware controls (keep-screen-on,
/// volume-key paging, immersive mode, safe area, and boss key).
class ReaderEnvironmentCoordinator {
  ReaderEnvironmentCoordinator({
    required this._context,
    required this._readThemeRepo,
    required this._readPlatform,
    required this._readFontGateway,
    required this._onNextPage,
    required this._onPrevPage,
    required this._onLayoutAffectingThemeChanged,
    required this._onFlushProgress,
  });

  static const String activeThemeKey = 'active_theme_id';
  static const String keepScreenOnKey = 'reader_keep_screen_on';
  static const String volumeKeyPagingKey = 'reader_volume_key_paging';
  static const String safeAreaEnabledKey = 'reader_safe_area_enabled';

  final ReaderSessionContext _context;
  final ThemeRepository Function() _readThemeRepo;
  final PlatformBridge Function() _readPlatform;
  final FontLoaderGateway Function() _readFontGateway;
  final Future<void> Function() _onNextPage;
  final Future<void> Function() _onPrevPage;
  final Future<void> Function() _onLayoutAffectingThemeChanged;
  final Future<void> Function() _onFlushProgress;

  bool _keepScreenOnActivated = false;
  bool _volumeKeyPagingActivated = false;
  StreamSubscription<VolumeKeyDirection>? _volumeSub;

  /// Resets internal hardware-activation flags on `build()`.
  void reset() {
    _keepScreenOnActivated = false;
    _volumeKeyPagingActivated = false;
  }

  /// Loads saved themes/preferences, registers any custom font, subscribes to
  /// volume-key paging events, and applies hardware flags.
  Future<InitialEnvironmentSnapshot> initializeEnvironment() async {
    final themeRepo = _readThemeRepo();
    final platform = _readPlatform();
    final fontGateway = _readFontGateway();

    var themes = buildDefaultReaderThemes();
    var activeTheme = themes.first;
    var keepScreenOn = false;
    var volumeKeyPaging = false;
    var safeAreaEnabled = true;

    try {
      final storedThemes = await themeRepo.listThemes();
      if (!_context.isAlive) {
        return (
          themes: themes,
          activeTheme: activeTheme,
          keepScreenOn: keepScreenOn,
          volumeKeyPaging: volumeKeyPaging,
          safeAreaEnabled: safeAreaEnabled,
        );
      }
      if (storedThemes.isNotEmpty) {
        themes = storedThemes;
      }
      final activeThemeSetting = await themeRepo.getSetting(activeThemeKey);
      if (!_context.isAlive) {
        return (
          themes: themes,
          activeTheme: activeTheme,
          keepScreenOn: keepScreenOn,
          volumeKeyPaging: volumeKeyPaging,
          safeAreaEnabled: safeAreaEnabled,
        );
      }
      if (activeThemeSetting != null) {
        activeTheme = themes.firstWhere(
          (t) => t.id == activeThemeSetting.value,
          orElse: () => themes.first,
        );
      }

      final keepSetting = await themeRepo.getSetting(keepScreenOnKey);
      if (_context.isAlive) {
        keepScreenOn = keepSetting?.value == 'true';
      }

      final volSetting = await themeRepo.getSetting(volumeKeyPagingKey);
      if (_context.isAlive) {
        volumeKeyPaging = volSetting?.value == 'true';
      }

      final safeSetting = await themeRepo.getSetting(safeAreaEnabledKey);
      if (_context.isAlive && safeSetting != null) {
        safeAreaEnabled = safeSetting.value != 'false';
      }
    } catch (_) {
      // Keep default themes/preferences on storage error.
    }

    if (_context.isAlive &&
        activeTheme.fontPath != null &&
        activeTheme.fontPath!.isNotEmpty) {
      try {
        await fontGateway.ensureFontLoaded(
          activeTheme.fontFamily,
          activeTheme.fontPath,
        );
      } catch (_) {
        // Fallback silently to system font if custom font is unavailable.
      }
    }

    if (_context.isAlive) {
      await _volumeSub?.cancel();
      if (_context.isAlive) {
        _volumeSub = platform.volumeKeyEvents.listen((direction) {
          if (!_context.isAlive || !_context.state.volumeKeyPaging) return;
          if (direction == VolumeKeyDirection.up) {
            unawaited(_onPrevPage());
          } else {
            unawaited(_onNextPage());
          }
        });
      }
    }

    if (_context.isAlive && keepScreenOn) {
      _keepScreenOnActivated = true;
      try {
        await platform.setKeepScreenOn(true);
      } catch (_) {
        // Hardware keep-screen-on failure must not block reading.
      }
    }
    if (_context.isAlive && volumeKeyPaging) {
      _volumeKeyPagingActivated = true;
      try {
        await platform.setVolumeKeyPaging(true);
      } catch (_) {
        // Hardware volume-key paging failure must not block reading.
      }
    }

    return (
      themes: themes,
      activeTheme: activeTheme,
      keepScreenOn: keepScreenOn,
      volumeKeyPaging: volumeKeyPaging,
      safeAreaEnabled: safeAreaEnabled,
    );
  }

  /// Restores system hardware flags on disposal without reading Riverpod `ref`.
  void restoreDefaultsOnDispose(
    ReaderSessionState snapshot,
    PlatformBridge platform,
  ) {
    unawaited(_volumeSub?.cancel());
    _volumeSub = null;
    if (snapshot.keepScreenOn || _keepScreenOnActivated) {
      _keepScreenOnActivated = false;
      unawaited(platform.setKeepScreenOn(false));
    }
    if (snapshot.volumeKeyPaging || _volumeKeyPagingActivated) {
      _volumeKeyPagingActivated = false;
      unawaited(platform.setVolumeKeyPaging(false));
    }
    if (snapshot.isImmersive) {
      unawaited(platform.setImmersiveMode(false));
    }
  }

  /// Activates a saved/built-in theme by [themeId] and repaginates as needed.
  Future<void> selectTheme(String themeId) async {
    if (!_context.isAlive) return;
    final state = _context.state;
    final target = state.availableThemes.firstWhere(
      (t) => t.id == themeId,
      orElse: () => state.activeTheme,
    );
    await updateTheme(target, persistTheme: false);
    if (!_context.isAlive) return;
    await _saveSetting(activeThemeKey, target.id);
  }

  /// Quickly toggles between a light day theme and a dark night theme.
  Future<void> toggleDayNightTheme() async {
    if (!_context.isAlive) return;
    final state = _context.state;
    final wantDark = !state.activeTheme.isDark;
    final match = state.availableThemes.where((t) => t.isDark == wantDark);
    if (match.isNotEmpty) {
      await selectTheme(match.first.id);
    } else {
      final toggled = state.activeTheme.copyWith(
        isDark: wantDark,
        bgColor: wantDark ? 0xFF1E2022 : 0xFFF7F4EC,
        textColor: wantDark ? 0xFFCFCFCF : 0xFF2C2A26,
        secondaryTextColor: wantDark ? 0xFF8C9299 : 0xFF78736A,
        updatedAt: DateTime.now(),
      );
      await updateTheme(toggled);
    }
  }

  /// Updates typography or colors on [updated] via [ThemeRepository].
  Future<void> updateTheme(
    ReaderTheme updated, {
    bool persistTheme = true,
  }) async {
    if (!_context.isAlive) return;
    final fontGateway = _readFontGateway();
    final themeRepo = _readThemeRepo();

    final withTimestamp = updated.copyWith(updatedAt: DateTime.now());
    if (withTimestamp.fontPath != null && withTimestamp.fontPath!.isNotEmpty) {
      try {
        await fontGateway.ensureFontLoaded(
          withTimestamp.fontFamily,
          withTimestamp.fontPath,
        );
      } catch (_) {
        // Continue safely with fallback font if load fails.
      }
      if (!_context.isAlive) return;
    }

    final state = _context.state;
    final updatedThemes = List<ReaderTheme>.from(state.availableThemes);
    final idx = updatedThemes.indexWhere((t) => t.id == withTimestamp.id);
    if (idx >= 0) {
      updatedThemes[idx] = withTimestamp;
    } else {
      updatedThemes.add(withTimestamp);
    }

    final needsRepaginate = paginationAffectingChanged(
      state.activeTheme,
      withTimestamp,
    );

    _context.commit(
      state.copyWith(
        activeTheme: withTimestamp,
        availableThemes: updatedThemes,
      ),
    );

    if (persistTheme) {
      try {
        await themeRepo.saveTheme(withTimestamp);
        if (!_context.isAlive) return;
        await _saveSetting(activeThemeKey, withTimestamp.id);
        if (!_context.isAlive) return;
      } catch (error) {
        if (_context.isAlive) {
          _context.commit(
            _context.state.copyWith(
              errorMessage: ReaderSessionContext.formatError(error),
            ),
          );
        }
      }
    }

    if (_context.isAlive && needsRepaginate) {
      await _onLayoutAffectingThemeChanged();
    }
  }

  /// Picks a local `.ttf` / `.otf` file, registers it, and applies it to theme.
  Future<void> importCustomFont() async {
    if (!_context.isAlive) return;
    final platform = _readPlatform();
    final fontGateway = _readFontGateway();
    try {
      final paths = await platform.pickFiles(
        extensions: const <String>['ttf', 'otf'],
        allowMultiple: false,
      );
      if (!_context.isAlive || paths.isEmpty) return;

      final loaded = await fontGateway.importAndRegisterFont(paths.first);
      if (!_context.isAlive) return;

      await updateTheme(
        _context.state.activeTheme.copyWith(
          fontFamily: loaded.fontFamily,
          fontPath: loaded.relativeFontPath,
        ),
      );
    } catch (error) {
      if (!_context.isAlive) return;
      _context.commit(
        _context.state.copyWith(
          errorMessage: '导入字体失败：${ReaderSessionContext.formatError(error)}',
        ),
      );
    }
  }

  void toggleOverlay() {
    if (!_context.isAlive) return;
    _context.commit(
      _context.state.copyWith(showOverlay: !_context.state.showOverlay),
    );
  }

  void setOverlayVisible(bool visible) {
    final state = _context.state;
    if (!_context.isAlive || state.showOverlay == visible) return;
    _context.commit(state.copyWith(showOverlay: visible));
  }

  void toggleTocReversed() {
    if (!_context.isAlive) return;
    _context.commit(
      _context.state.copyWith(isTocReversed: !_context.state.isTocReversed),
    );
  }

  Future<void> toggleKeepScreenOn() async {
    if (!_context.isAlive) return;
    final platform = _readPlatform();
    final next = !_context.state.keepScreenOn;
    _keepScreenOnActivated = next;
    _context.commit(_context.state.copyWith(keepScreenOn: next));
    await platform.setKeepScreenOn(next);
    if (!_context.isAlive) return;
    await _saveSetting(keepScreenOnKey, next ? 'true' : 'false');
  }

  Future<void> toggleVolumeKeyPaging() async {
    if (!_context.isAlive) return;
    final platform = _readPlatform();
    final next = !_context.state.volumeKeyPaging;
    _volumeKeyPagingActivated = next;
    _context.commit(_context.state.copyWith(volumeKeyPaging: next));
    await platform.setVolumeKeyPaging(next);
    if (!_context.isAlive) return;
    await _saveSetting(volumeKeyPagingKey, next ? 'true' : 'false');
  }

  Future<void> toggleImmersive() => setImmersive(!_context.state.isImmersive);

  Future<void> setImmersive(bool enabled) async {
    if (!_context.isAlive || _context.state.isImmersive == enabled) return;
    final platform = _readPlatform();
    _context.commit(_context.state.copyWith(isImmersive: enabled));
    await platform.setImmersiveMode(enabled);
  }

  Future<void> toggleSafeArea() async {
    if (!_context.isAlive) return;
    final next = !_context.state.safeAreaEnabled;
    _context.commit(_context.state.copyWith(safeAreaEnabled: next));
    await _saveSetting(safeAreaEnabledKey, next ? 'true' : 'false');
  }

  Future<void> triggerBossKeyHide() async {
    if (!_context.isAlive) return;
    final platform = _readPlatform();
    await _onFlushProgress();
    await platform.bossKeyHide();
  }

  /// Whether layout-affecting typography/margin/column properties changed.
  static bool paginationAffectingChanged(ReaderTheme a, ReaderTheme b) {
    return a.fontFamily != b.fontFamily ||
        a.fontPath != b.fontPath ||
        a.fontSize != b.fontSize ||
        a.fontWeight != b.fontWeight ||
        a.lineHeight != b.lineHeight ||
        a.paragraphSpacing != b.paragraphSpacing ||
        a.letterSpacing != b.letterSpacing ||
        a.paragraphIndentChars != b.paragraphIndentChars ||
        a.marginHorizontal != b.marginHorizontal ||
        a.marginVertical != b.marginVertical ||
        a.columnMode != b.columnMode ||
        a.maxContentWidth != b.maxContentWidth ||
        a.enablePunctuationHanging != b.enablePunctuationHanging ||
        a.enableCjkSpacing != b.enableCjkSpacing;
  }

  Future<void> _saveSetting(String key, String value) async {
    if (!_context.isAlive) return;
    try {
      await _readThemeRepo().saveSetting(
        AppSetting(key: key, value: value, updatedAt: DateTime.now()),
      );
    } catch (error, stackTrace) {
      developer.log(
        'Failed to persist reader setting "$key"',
        name: 'ReaderSessionController',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}
