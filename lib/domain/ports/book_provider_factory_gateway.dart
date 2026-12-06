import 'dart:async';

import '../entities/book_source.dart';
import '../services/book_provider.dart';

/// Factory gateway creating a [BookProvider] instance for an online [BookSource].
abstract interface class BookProviderFactoryGateway {
  FutureOr<BookProvider> createProvider(BookSource source);
}
