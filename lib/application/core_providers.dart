import 'package:flutter_riverpod/flutter_riverpod.dart';

export 'di/reader_port_providers.dart';
export 'di/repository_providers.dart';
export 'di/source_port_providers.dart';
export 'di/update_port_providers.dart';

/// Application display title provider.
final appTitleProvider = Provider<String>((ref) => 'PureRead');
