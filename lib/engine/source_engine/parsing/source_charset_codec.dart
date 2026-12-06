import 'package:charset/charset.dart';

import '../../../shared/network/url_utils.dart';

/// Encodes a query parameter or form value according to [charset]
/// (`gbk`/`gb2312`/`gb18030` or UTF-8).
String encodeQueryComponentForCharset(String value, {String? charset}) {
  final norm = normalizeCharsetName(charset);
  if (norm == 'gbk' || norm == 'gb2312' || norm == 'gb18030') {
    return percentEncodeFormBytes(gbk.encode(value));
  }
  return Uri.encodeQueryComponent(value);
}
