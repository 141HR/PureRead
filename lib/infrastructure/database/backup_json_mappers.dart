part of 'drift_backup_repository.dart';

Map<String, Object?> _bookGroupToJson(BookGroup group) {
  return <String, Object?>{
    'id': group.id,
    'name': group.name,
    'sort_order': group.sortOrder,
    'created_at': toEpochMs(group.createdAt),
    'updated_at': toEpochMs(group.updatedAt),
  };
}

BookGroup _bookGroupFromJson(Map<String, Object?> json) {
  return BookGroup(
    id: _requireNonEmptyString(json, 'id'),
    name: _requireString(json, 'name'),
    sortOrder: _optionalInt(json, 'sort_order') ?? 0,
    createdAt: _requireDateTime(json, 'created_at'),
    updatedAt: _requireDateTime(json, 'updated_at'),
  );
}

Map<String, Object?> _bookToJson(Book book) {
  return <String, Object?>{
    'id': book.id,
    'source_id': book.sourceId,
    'provider_type': providerTypeToDb(book.providerType),
    'origin_book_url': book.originBookUrl,
    'toc_url': book.tocUrl,
    'title': book.title,
    'author': book.author,
    'cover_path': book.coverPath,
    'intro': book.intro,
    'local_file_path': book.localFilePath,
    'file_encoding': book.fileEncoding,
    'file_size_bytes': book.fileSizeBytes,
    'file_hash': book.fileHash,
    'group_id': book.groupId,
    'is_pinned': book.isPinned,
    'total_chapters': book.totalChapters,
    'unread_count': book.unreadCount,
    'last_chapter_title': book.lastChapterTitle,
    'last_read_at': toEpochMsNullable(book.lastReadAt),
    'latest_chapter_at': toEpochMsNullable(book.latestChapterAt),
    'created_at': toEpochMs(book.createdAt),
    'updated_at': toEpochMs(book.updatedAt),
  };
}

Book _bookFromJson(Map<String, Object?> json) {
  return Book(
    id: _requireNonEmptyString(json, 'id'),
    sourceId: _optionalString(json, 'source_id'),
    providerType: providerTypeFromDb(_requireString(json, 'provider_type')),
    originBookUrl: _optionalString(json, 'origin_book_url'),
    tocUrl: _optionalString(json, 'toc_url'),
    title: _requireString(json, 'title'),
    author: _optionalString(json, 'author') ?? '',
    coverPath: _optionalString(json, 'cover_path'),
    intro: _optionalString(json, 'intro') ?? '',
    localFilePath: _optionalString(json, 'local_file_path'),
    fileEncoding: _optionalString(json, 'file_encoding'),
    fileSizeBytes: _optionalInt(json, 'file_size_bytes'),
    fileHash: _optionalString(json, 'file_hash'),
    groupId: _optionalString(json, 'group_id'),
    isPinned: _optionalBool(json, 'is_pinned') ?? false,
    totalChapters: _optionalInt(json, 'total_chapters') ?? 0,
    unreadCount: _optionalInt(json, 'unread_count') ?? 0,
    lastChapterTitle: _optionalString(json, 'last_chapter_title') ?? '',
    lastReadAt: _optionalDateTime(json, 'last_read_at'),
    latestChapterAt: _optionalDateTime(json, 'latest_chapter_at'),
    createdAt: _requireDateTime(json, 'created_at'),
    updatedAt: _requireDateTime(json, 'updated_at'),
  );
}

Map<String, Object?> _readingProgressToJson(ReadingProgress progress) {
  return <String, Object?>{
    'book_id': progress.bookId,
    'chapter_index': progress.chapterIndex,
    'char_offset': progress.charOffset,
    'chapter_title_snapshot': progress.chapterTitleSnapshot,
    'progress_percent': progress.progressPercent,
    'reading_duration_sec': progress.readingDurationSec,
    'updated_at': toEpochMs(progress.updatedAt),
    'device_id': progress.deviceId,
  };
}

ReadingProgress _readingProgressFromJson(Map<String, Object?> json) {
  return ReadingProgress(
    bookId: _requireNonEmptyString(json, 'book_id'),
    chapterIndex: _optionalInt(json, 'chapter_index') ?? 0,
    charOffset: _optionalInt(json, 'char_offset') ?? 0,
    chapterTitleSnapshot: _optionalString(json, 'chapter_title_snapshot') ?? '',
    progressPercent: _optionalDouble(json, 'progress_percent') ?? 0.0,
    readingDurationSec: _optionalInt(json, 'reading_duration_sec') ?? 0,
    updatedAt: _requireDateTime(json, 'updated_at'),
    deviceId: _optionalString(json, 'device_id') ?? '',
  );
}

Map<String, Object?> _bookmarkToJson(Bookmark bookmark) {
  return <String, Object?>{
    'id': bookmark.id,
    'book_id': bookmark.bookId,
    'chapter_index': bookmark.chapterIndex,
    'char_offset': bookmark.charOffset,
    'excerpt': bookmark.excerpt,
    'note': bookmark.note,
    'created_at': toEpochMs(bookmark.createdAt),
  };
}

Bookmark _bookmarkFromJson(Map<String, Object?> json) {
  return Bookmark(
    id: _requireNonEmptyString(json, 'id'),
    bookId: _requireNonEmptyString(json, 'book_id'),
    chapterIndex: _requireInt(json, 'chapter_index'),
    charOffset: _requireInt(json, 'char_offset'),
    excerpt: _requireString(json, 'excerpt'),
    note: _optionalString(json, 'note') ?? '',
    createdAt: _requireDateTime(json, 'created_at'),
  );
}

Map<String, Object?> _bookSourceToJson(BookSource source) {
  return <String, Object?>{
    'id': source.id,
    'name': source.name,
    'group_name': source.groupName,
    'engine_type': sourceEngineTypeToDb(source.engineType),
    'base_url': source.baseUrl,
    'raw_definition': source.rawDefinition,
    'enabled': source.enabled,
    'weight': source.weight,
    'rate_limit_ms': source.rateLimitMs,
    'last_check_status': sourceCheckStatusToDb(source.lastCheckStatus),
    'last_error_summary': source.lastErrorSummary,
    'created_at': toEpochMs(source.createdAt),
    'updated_at': toEpochMs(source.updatedAt),
  };
}

BookSource _bookSourceFromJson(Map<String, Object?> json) {
  return BookSource(
    id: _requireNonEmptyString(json, 'id'),
    name: _requireString(json, 'name'),
    groupName: _optionalString(json, 'group_name') ?? '默认',
    engineType: sourceEngineTypeFromDb(_requireString(json, 'engine_type')),
    baseUrl: _requireString(json, 'base_url'),
    rawDefinition: _requireString(json, 'raw_definition'),
    enabled: _optionalBool(json, 'enabled') ?? true,
    weight: _optionalInt(json, 'weight') ?? 0,
    rateLimitMs: _optionalInt(json, 'rate_limit_ms') ?? 500,
    lastCheckStatus: sourceCheckStatusFromDb(
      _optionalString(json, 'last_check_status') ?? 'unknown',
    ),
    lastErrorSummary: _optionalString(json, 'last_error_summary'),
    createdAt: _requireDateTime(json, 'created_at'),
    updatedAt: _requireDateTime(json, 'updated_at'),
  );
}

Map<String, Object?> _replaceRuleToJson(ReplaceRule rule) {
  return <String, Object?>{
    'id': rule.id,
    'name': rule.name,
    'group_name': rule.groupName,
    'pattern': rule.pattern,
    'replacement': rule.replacement,
    'is_regex': rule.isRegex,
    'scope_type': ruleScopeTypeToDb(rule.scopeType),
    'scope_target_id': rule.scopeTargetId,
    'enabled': rule.enabled,
    'sort_order': rule.sortOrder,
    'updated_at': toEpochMs(rule.updatedAt),
  };
}

ReplaceRule _replaceRuleFromJson(Map<String, Object?> json) {
  return ReplaceRule(
    id: _requireNonEmptyString(json, 'id'),
    name: _requireString(json, 'name'),
    groupName: _optionalString(json, 'group_name') ?? '通用',
    pattern: _requireString(json, 'pattern'),
    replacement: _optionalString(json, 'replacement') ?? '',
    isRegex: _optionalBool(json, 'is_regex') ?? true,
    scopeType: ruleScopeTypeFromDb(
      _optionalString(json, 'scope_type') ?? 'global',
    ),
    scopeTargetId: _optionalString(json, 'scope_target_id'),
    enabled: _optionalBool(json, 'enabled') ?? true,
    sortOrder: _optionalInt(json, 'sort_order') ?? 0,
    updatedAt: _requireDateTime(json, 'updated_at'),
  );
}

Map<String, Object?> _readerThemeToJson(ReaderTheme theme) {
  return <String, Object?>{
    'id': theme.id,
    'name': theme.name,
    'is_builtin': theme.isBuiltin,
    'is_dark': theme.isDark,
    'bg_color': theme.bgColor,
    'text_color': theme.textColor,
    'secondary_text_color': theme.secondaryTextColor,
    'bg_texture_path': theme.bgTexturePath,
    'font_family': theme.fontFamily,
    'font_path': theme.fontPath,
    'font_size': theme.fontSize,
    'font_weight': theme.fontWeight,
    'line_height': theme.lineHeight,
    'paragraph_spacing': theme.paragraphSpacing,
    'letter_spacing': theme.letterSpacing,
    'paragraph_indent_chars': theme.paragraphIndentChars,
    'margin_horizontal': theme.marginHorizontal,
    'margin_vertical': theme.marginVertical,
    'column_mode': columnModeToDb(theme.columnMode),
    'max_content_width': theme.maxContentWidth,
    'page_turn_mode': pageTurnModeToDb(theme.pageTurnMode),
    'enable_punctuation_hanging': theme.enablePunctuationHanging,
    'enable_cjk_spacing': theme.enableCjkSpacing,
    'updated_at': toEpochMs(theme.updatedAt),
  };
}

ReaderTheme _readerThemeFromJson(Map<String, Object?> json) {
  return ReaderTheme(
    id: _requireNonEmptyString(json, 'id'),
    name: _requireString(json, 'name'),
    isBuiltin: _optionalBool(json, 'is_builtin') ?? false,
    isDark: _optionalBool(json, 'is_dark') ?? false,
    bgColor: _requireInt(json, 'bg_color'),
    textColor: _requireInt(json, 'text_color'),
    secondaryTextColor: _requireInt(json, 'secondary_text_color'),
    bgTexturePath: _optionalString(json, 'bg_texture_path'),
    fontFamily: _optionalString(json, 'font_family') ?? 'system',
    fontPath: _optionalString(json, 'font_path'),
    fontSize: _optionalDouble(json, 'font_size') ?? 18.0,
    fontWeight: _optionalInt(json, 'font_weight') ?? 400,
    lineHeight: _optionalDouble(json, 'line_height') ?? 1.65,
    paragraphSpacing: _optionalDouble(json, 'paragraph_spacing') ?? 12.0,
    letterSpacing: _optionalDouble(json, 'letter_spacing') ?? 0.2,
    paragraphIndentChars: _optionalInt(json, 'paragraph_indent_chars') ?? 2,
    marginHorizontal: _optionalDouble(json, 'margin_horizontal') ?? 20.0,
    marginVertical: _optionalDouble(json, 'margin_vertical') ?? 24.0,
    columnMode: columnModeFromDb(
      _optionalString(json, 'column_mode') ?? 'auto',
    ),
    maxContentWidth: _optionalDouble(json, 'max_content_width') ?? 760.0,
    pageTurnMode: pageTurnModeFromDb(
      _optionalString(json, 'page_turn_mode') ?? 'cover',
    ),
    enablePunctuationHanging:
        _optionalBool(json, 'enable_punctuation_hanging') ?? true,
    enableCjkSpacing: _optionalBool(json, 'enable_cjk_spacing') ?? true,
    updatedAt: _requireDateTime(json, 'updated_at'),
  );
}

Map<String, Object?> _appSettingToJson(AppSetting setting) {
  return <String, Object?>{
    'key': setting.key,
    'value': setting.value,
    'updated_at': toEpochMs(setting.updatedAt),
  };
}

AppSetting _appSettingFromJson(Map<String, Object?> json) {
  return AppSetting(
    key: _requireNonEmptyString(json, 'key'),
    value: _requireString(json, 'value'),
    updatedAt: _requireDateTime(json, 'updated_at'),
  );
}

String _requireString(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! String) {
    throw FormatException('Missing or invalid string field "$key"');
  }
  return value;
}

String _requireNonEmptyString(Map<String, Object?> json, String key) {
  final value = _requireString(json, key);
  if (value.trim().isEmpty) {
    throw FormatException('Field "$key" must not be empty');
  }
  return value;
}

String? _optionalString(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is! String) {
    throw FormatException('Invalid string field "$key"');
  }
  return value;
}

int _requireInt(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is int) return value;
  if (value is num && value == value.roundToDouble()) return value.toInt();
  throw FormatException('Missing or invalid integer field "$key"');
}

int? _optionalInt(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is int) return value;
  if (value is num && value == value.roundToDouble()) return value.toInt();
  throw FormatException('Invalid integer field "$key"');
}

double? _optionalDouble(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is num) return value.toDouble();
  throw FormatException('Invalid numeric field "$key"');
}

bool? _optionalBool(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is bool) return value;
  if (value is int && (value == 0 || value == 1)) return value == 1;
  throw FormatException('Invalid boolean field "$key"');
}

DateTime _requireDateTime(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is int) {
    return fromEpochMs(value);
  }
  if (value is String) {
    return DateTime.parse(value).toUtc();
  }
  throw FormatException('Missing or invalid timestamp field "$key"');
}

DateTime? _optionalDateTime(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is int) {
    return fromEpochMs(value);
  }
  if (value is String) {
    return DateTime.parse(value).toUtc();
  }
  throw FormatException('Invalid timestamp field "$key"');
}
