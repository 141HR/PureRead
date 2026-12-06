import 'dart:async';

import '../../domain/services/book_provider.dart';

/// Optional internal lifecycle interface implemented by [BookProvider]
/// instances that retain reusable runtime resources (such as a scoped JS VM)
/// and need deterministic cleanup on cache eviction or shutdown.
abstract interface class DisposableBookProvider implements BookProvider {
  FutureOr<void> dispose();
}
