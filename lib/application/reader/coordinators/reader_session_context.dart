import '../../../domain/domain.dart';
import '../reader_session_state.dart';

/// Shared plain-Dart runtime context passed to reader session coordinators.
///
/// Holds lifecycle guards, monotonic invalidation epochs, and active
/// pagination cancellation tokens without coupling coordinators back to
/// `ReaderSessionController`.
class ReaderSessionContext {
  ReaderSessionContext({
    required this.bookId,
    required this._isAlive,
    required this._readState,
    required this._commit,
  });

  final String bookId;
  final bool Function() _isAlive;
  final ReaderSessionState Function() _readState;
  final void Function(ReaderSessionState next) _commit;

  int sessionEpoch = 0;
  int layoutEpoch = 0;
  int sourceEpoch = 0;
  bool isLoadingChapterInFlight = false;

  CancellationToken? activePaginationCancelToken;
  CancellationToken? prewarmCancelToken;

  /// Whether the owning session is still mounted and undisposed.
  bool get isAlive => _isAlive();

  /// Current immutable session state snapshot.
  ReaderSessionState get state => _readState();

  /// Commits [next] when the session is alive.
  void commit(ReaderSessionState next) {
    if (!_isAlive()) return;
    _commit(next);
  }

  /// Cancels any active foreground or prewarm incremental pagination tokens.
  void cancelPaginationTokens() {
    activePaginationCancelToken?.cancel();
    activePaginationCancelToken = null;
    prewarmCancelToken?.cancel();
    prewarmCancelToken = null;
  }

  /// Whether [sessionEpoch] and [sourceEpoch] still match the live session.
  bool matchesSession(int sessionEpoch, int sourceEpoch) =>
      _isAlive() &&
      sessionEpoch == this.sessionEpoch &&
      sourceEpoch == this.sourceEpoch;

  /// Whether [layoutEpoch], [sessionEpoch], and [sourceEpoch] still match.
  bool matchesEpochs(int layoutEpoch, int sessionEpoch, int sourceEpoch) =>
      matchesSession(sessionEpoch, sourceEpoch) &&
      layoutEpoch == this.layoutEpoch;

  /// Replaces and returns a new [CancellationToken] for active or prewarm work.
  CancellationToken replacePaginationToken({required bool isPrewarm}) {
    final token = CancellationToken();
    if (isPrewarm) {
      prewarmCancelToken?.cancel();
      prewarmCancelToken = token;
    } else {
      activePaginationCancelToken?.cancel();
      activePaginationCancelToken = token;
    }
    return token;
  }

  /// Clears [token] if it is still the active or prewarm token.
  void clearPaginationToken(CancellationToken token, {required bool isPrewarm}) {
    if (isPrewarm && identical(prewarmCancelToken, token)) {
      prewarmCancelToken = null;
    } else if (!isPrewarm && identical(activePaginationCancelToken, token)) {
      activePaginationCancelToken = null;
    }
  }

  /// Releases tokens on controller disposal.
  void dispose() {
    cancelPaginationTokens();
  }

  /// Whether [book] is backed by an online source provider.
  static bool isOnlineBook(Book book) =>
      book.providerType == ProviderType.jsPlugin ||
      book.providerType == ProviderType.legado;

  /// Formats [error] consistently for user-visible error banners.
  static String formatError(Object error) {
    if (error is AppFailure) return error.message;
    return error.toString();
  }
}
