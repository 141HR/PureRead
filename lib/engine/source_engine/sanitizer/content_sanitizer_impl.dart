import 'dart:async';
import 'dart:collection';
import 'dart:developer' as developer;

import '../../../domain/entities/replace_rule.dart';
import '../../../domain/repositories/source_repository.dart';
import '../../../domain/services/content_sanitizer.dart';
import '../../../domain/value_objects/sanitize_context.dart';
import 'regex_risk_screener.dart';
import 'regex_sandbox.dart';

/// Callback loading candidate [ReplaceRule]s for a given [SanitizeContext].
typedef ReplaceRuleLoader = Future<List<ReplaceRule>> Function(
  SanitizeContext context,
);

/// Production [ContentSanitizer] implementation.
///
/// Loads rules via [ruleLoader] or [sourceRepository], filters to enabled rules
/// matching [SanitizeContext] scope, executes them in `global -> source -> book`
/// priority order sorted by `sortOrder`, and normalizes line breaks, paragraph
/// whitespace, and excessive blank lines without inserting artificial indent
/// spaces.
///
/// Regex rules are user-supplied and can trigger catastrophic backtracking in
/// Dart's non-interruptible `RegExp`. They therefore run inside a killable
/// sandbox isolate with a per-rule timeout; a rule that stalls is dropped for
/// the rest of the session instead of freezing the reader. Only patterns the
/// static [RegexRiskScreener] proves safe may run inline (before the sandbox
/// is warm, or when it cannot be spawned at all).
class ContentSanitizerImpl implements ContentSanitizer, ContentSanitizerRuleCache {
  ContentSanitizerImpl({
    ReplaceRuleLoader? ruleLoader,
    SourceRepository? sourceRepository,
    this.maxCachedRegexes = 256,
    this.maxConsecutiveBlankLines = 1,
    this.maxRegexPatternLength = defaultMaxRegexPatternLength,
    this.regexTimeout = defaultRegexTimeout,
    this.regexBudget = defaultRegexBudget,
    this.ruleCacheTtl = defaultRuleCacheTtl,
    RegexSandbox? sandbox,
  })  : assert(
          ruleLoader == null || sourceRepository == null,
          'Provide either ruleLoader or sourceRepository, not both.',
        ),
        _cacheLoadedRules = sourceRepository != null,
        _sandbox = sandbox ?? RegexSandbox(),
        _ruleLoader = ruleLoader ??
            (sourceRepository != null
                ? ((context) => sourceRepository.listReplaceRules(
                      enabledOnly: true,
                      sourceId: context.sourceId,
                      bookId: context.bookId,
                    ))
                : _emptyRuleLoader);

  /// Hard cap on a single regex pattern; longer rules are skipped.
  static const int defaultMaxRegexPatternLength = 16 * 1024;

  /// Budget for one regex rule between two progress reports.
  static const Duration defaultRegexTimeout = Duration(seconds: 2);

  /// Upper bound for the regex stage of one [sanitize] call, bounding the
  /// stall caused by a rule set full of pathological patterns.
  static const Duration defaultRegexBudget = Duration(seconds: 5);

  /// Repository-backed rule sets are memoized for this long so in-book search
  /// does not re-query the database for every chapter.
  static const Duration defaultRuleCacheTtl = Duration(seconds: 5);

  static const int _maxCachedRuleContexts = 32;
  static const int _maxTimedOutPatterns = 256;

  final ReplaceRuleLoader _ruleLoader;
  final bool _cacheLoadedRules;
  final RegexSandbox _sandbox;
  final int maxCachedRegexes;
  final int maxConsecutiveBlankLines;
  final int maxRegexPatternLength;
  final Duration regexTimeout;
  final Duration regexBudget;
  final Duration ruleCacheTtl;

  final LinkedHashMap<String, RegExp?> _regexCache =
      LinkedHashMap<String, RegExp?>();
  final Map<String, RegexRiskReport> _riskCache = <String, RegexRiskReport>{};
  final LinkedHashSet<String> _timedOutPatterns = LinkedHashSet<String>();
  final Map<String, _CachedRuleSet> _ruleCache = <String, _CachedRuleSet>{};
  Future<void> _sandboxLock = Future<void>.value();

  int get regexCacheSize => _regexCache.length;

  /// Patterns dropped after exceeding [regexTimeout] in the sandbox.
  List<String> get timedOutPatterns =>
      List<String>.unmodifiable(_timedOutPatterns);

  void clearRegexCache() {
    _regexCache.clear();
    _riskCache.clear();
  }

  @override
  void invalidateRules() {
    _ruleCache.clear();
  }

  /// Kills the sandbox isolate; the sanitizer stays usable inline.
  void dispose() {
    _sandbox.dispose();
  }

  @override
  Future<String> sanitize(String rawContent, SanitizeContext context) async {
    if (rawContent.isEmpty) return '';

    var text = _normalizeLineEndings(rawContent);
    final candidateRules = await _loadCandidateRules(context);
    final orderedRules = _selectAndOrderRules(candidateRules, context);

    // Rules must observe each other's output in order, so only runs of
    // adjacent regex rules can be batched into one sandbox round trip.
    var index = 0;
    while (index < orderedRules.length) {
      final rule = orderedRules[index];
      if (rule.pattern.isEmpty) {
        index++;
        continue;
      }
      if (!rule.isRegex) {
        text = text.replaceAll(rule.pattern, rule.replacement);
        index++;
        continue;
      }
      var end = index;
      while (end < orderedRules.length &&
          orderedRules[end].isRegex &&
          orderedRules[end].pattern.isNotEmpty) {
        end++;
      }
      text = await _applyRegexRun(text, orderedRules.sublist(index, end));
      index = end;
    }

    return _normalizeWhitespace(
      _normalizeLineEndings(text),
      maxBlankLines: maxConsecutiveBlankLines,
    );
  }

  List<ReplaceRule> _selectAndOrderRules(
    List<ReplaceRule> rules,
    SanitizeContext context,
  ) {
    final matched = <({ReplaceRule rule, int scopeRank, int originalIndex})>[];
    for (var i = 0; i < rules.length; i++) {
      final rule = rules[i];
      if (!rule.enabled || rule.pattern.isEmpty) continue;
      final matchesScope = switch (rule.scopeType) {
        RuleScopeType.global => true,
        RuleScopeType.source =>
          context.sourceId != null && rule.scopeTargetId == context.sourceId,
        RuleScopeType.book => rule.scopeTargetId == context.bookId,
      };
      if (!matchesScope) continue;
      matched.add((
        rule: rule,
        scopeRank: _scopePriority(rule.scopeType),
        originalIndex: i,
      ));
    }

    matched.sort((a, b) {
      final scopeCmp = a.scopeRank.compareTo(b.scopeRank);
      if (scopeCmp != 0) return scopeCmp;
      final orderCmp = a.rule.sortOrder.compareTo(b.rule.sortOrder);
      if (orderCmp != 0) return orderCmp;
      return a.originalIndex.compareTo(b.originalIndex);
    });

    return matched.map((entry) => entry.rule).toList(growable: false);
  }

  static int _scopePriority(RuleScopeType scope) => switch (scope) {
        RuleScopeType.global => 0,
        RuleScopeType.source => 1,
        RuleScopeType.book => 2,
      };

  Future<List<ReplaceRule>> _loadCandidateRules(SanitizeContext context) async {
    if (!_cacheLoadedRules) return _ruleLoader(context);

    final key = '${context.sourceId ?? ''}\u0000${context.bookId}';
    final now = DateTime.now();
    final hit = _ruleCache.remove(key);
    if (hit != null && now.difference(hit.loadedAt) < ruleCacheTtl) {
      _ruleCache[key] = hit;
      return hit.rules;
    }

    final rules = await _ruleLoader(context);
    while (_ruleCache.length >= _maxCachedRuleContexts &&
        _ruleCache.isNotEmpty) {
      _ruleCache.remove(_ruleCache.keys.first);
    }
    _ruleCache[key] = _CachedRuleSet(
      List<ReplaceRule>.unmodifiable(rules),
      DateTime.now(),
    );
    return rules;
  }

  Future<String> _applyRegexRun(String text, List<ReplaceRule> run) async {
    final pending = <ReplaceRule>[];
    for (final rule in run) {
      if (rule.pattern.length > maxRegexPatternLength) {
        _logOnce(
          'Skipped replace rule "${rule.name}": pattern exceeds '
          '$maxRegexPatternLength characters',
        );
        continue;
      }
      if (_timedOutPatterns.contains(rule.pattern)) continue;
      pending.add(rule);
    }
    if (pending.isEmpty) return text;

    final hasRisky = pending.any((rule) => _riskOf(rule.pattern).isRisky);

    if (_sandbox.isUnavailable) {
      return _applyInline(text, pending, skipRisky: true);
    }
    if (!_sandbox.isReady && !hasRisky) {
      // Warm the sandbox for later chapters without delaying this one.
      _sandbox.warmUp();
      return _applyInline(text, pending, skipRisky: false);
    }
    return _enqueueSandbox(
      () => _runSandboxed(text, pending),
    );
  }

  /// Serializes sandbox jobs so a per-rule timeout is never inflated by queue
  /// wait time.
  Future<String> _enqueueSandbox(Future<String> Function() action) {
    final previous = _sandboxLock;
    final release = Completer<void>();
    _sandboxLock = release.future;
    return previous
        .then((_) => action())
        .whenComplete(() {
          if (!release.isCompleted) release.complete();
        });
  }

  Future<String> _runSandboxed(String text, List<ReplaceRule> run) async {
    final watch = Stopwatch()..start();
    var index = 0;
    while (index < run.length) {
      if (watch.elapsed > regexBudget) {
        _logOnce(
          'Regex sanitization budget exhausted; skipped '
          '${run.length - index} rule(s) for this chapter',
        );
        break;
      }
      // A previous timeout killed the worker, so (re)start it per attempt.
      try {
        await _sandbox.ensureStarted();
      } catch (error, stackTrace) {
        developer.log(
          'Regex sandbox unavailable; screening rules and running inline',
          name: 'PureRead.ContentSanitizer',
          error: error,
          stackTrace: stackTrace,
        );
        return _applyInline(text, run.sublist(index), skipRisky: true);
      }
      try {
        final result = await _sandbox.run(
          text,
          <RegexRuleSpec>[
            for (var i = index; i < run.length; i++)
              RegexRuleSpec(run[i].pattern, run[i].replacement),
          ],
          ruleTimeout: regexTimeout,
        );
        return result.text;
      } on RegexSandboxTimeout catch (timeout) {
        text = timeout.partialText;
        final offender = index + timeout.completedRules;
        index = offender + 1;
        if (offender < run.length) {
          _markTimedOut(run[offender].pattern);
        }
      }
    }
    return text;
  }

  void _markTimedOut(String pattern) {
    if (_timedOutPatterns.remove(pattern)) {
      _timedOutPatterns.add(pattern);
      return;
    }
    while (_timedOutPatterns.length >= _maxTimedOutPatterns &&
        _timedOutPatterns.isNotEmpty) {
      _timedOutPatterns.remove(_timedOutPatterns.first);
    }
    _timedOutPatterns.add(pattern);
    _logOnce(
      'Dropped replace rule for this session: regex exceeded '
      '${regexTimeout.inMilliseconds}ms and would freeze the reader '
      '(${_riskOf(pattern)})',
    );
  }

  String _applyInline(
    String text,
    List<ReplaceRule> rules, {
    required bool skipRisky,
  }) {
    for (final rule in rules) {
      if (skipRisky && _riskOf(rule.pattern).isRisky) {
        _logOnce(
          'Skipped replace rule "${rule.name}": pattern is not safe to '
          'evaluate without a timeout',
        );
        continue;
      }
      final regex = _getOrCompileRegex(rule.pattern);
      if (regex == null) continue;
      try {
        text = text.replaceAll(regex, rule.replacement);
      } catch (error, stackTrace) {
        // Skip faulty replacement evaluation safely so reading never crashes.
        developer.log(
          'Replace rule "${rule.name}" failed',
          name: 'PureRead.ContentSanitizer',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    return text;
  }

  RegexRiskReport _riskOf(String pattern) {
    final cached = _riskCache[pattern];
    if (cached != null) return cached;
    if (_riskCache.length >= _maxTimedOutPatterns) {
      _riskCache.remove(_riskCache.keys.first);
    }
    return _riskCache[pattern] = RegexRiskScreener.screen(pattern);
  }

  RegExp? _getOrCompileRegex(String pattern) {
    if (maxCachedRegexes <= 0) {
      return _tryCompile(pattern);
    }

    final existing = _regexCache.remove(pattern);
    if (existing != null) {
      _regexCache[pattern] = existing;
      return existing;
    }

    final compiled = _tryCompile(pattern);
    if (_regexCache.length >= maxCachedRegexes) {
      _regexCache.remove(_regexCache.keys.first);
    }
    _regexCache[pattern] = compiled;
    return compiled;
  }

  static RegExp? _tryCompile(String pattern) {
    try {
      return RegExp(pattern, multiLine: true);
    } on FormatException {
      return null;
    }
  }

  static final Set<String> _loggedMessages = <String>{};

  /// Emits each distinct diagnostic once per process to keep logs readable.
  static void _logOnce(String message) {
    if (!_loggedMessages.add(message)) return;
    while (_loggedMessages.length > 128 && _loggedMessages.isNotEmpty) {
      _loggedMessages.remove(_loggedMessages.first);
    }
    developer.log(message, name: 'PureRead.ContentSanitizer');
  }

  static String _normalizeLineEndings(String text) {
    if (!text.contains('\r')) return text;
    return text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  }

  static String _normalizeWhitespace(
    String text, {
    required int maxBlankLines,
  }) {
    final rawLines = text.split('\n');
    final out = <String>[];
    var consecutiveBlanks = 0;

    for (final line in rawLines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        if (out.isEmpty) continue;
        if (consecutiveBlanks < maxBlankLines) {
          out.add('');
          consecutiveBlanks++;
        }
      } else {
        out.add(trimmed);
        consecutiveBlanks = 0;
      }
    }

    while (out.isNotEmpty && out.last.isEmpty) {
      out.removeLast();
    }

    return out.join('\n');
  }

  static Future<List<ReplaceRule>> _emptyRuleLoader(
    SanitizeContext context,
  ) async =>
      const <ReplaceRule>[];
}

class _CachedRuleSet {
  const _CachedRuleSet(this.rules, this.loadedAt);

  final List<ReplaceRule> rules;
  final DateTime loadedAt;
}
