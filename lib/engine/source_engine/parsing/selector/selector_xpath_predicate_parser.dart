/// Recursive-descent evaluator for XPath positional predicates involving
/// `position()` and `last()` (e.g. `position()>1 and position()<last()`).
class XPathPosPredParser {
  final String input;
  final int positionValue;
  final int lastValue;
  int _pos = 0;

  XPathPosPredParser(this.input, this.positionValue, this.lastValue);

  static bool evalPositionalPredicate(String pred, int pos, int last) {
    try {
      final parser = XPathPosPredParser(pred, pos, last);
      final value = parser.parsePredicate();
      if (value is bool) return value;
      if (value is int) return pos == value;
      return false;
    } catch (_) {
      return false;
    }
  }

  Object parsePredicate() {
    final val = _parseOr();
    _skipWs();
    if (_pos != input.length) {
      throw const FormatException('Trailing tokens in XPath predicate');
    }
    return val;
  }

  Object _parseOr() {
    var left = _parseAnd();
    while (true) {
      _skipWs();
      if (_matchKeyword('or')) {
        final right = _parseAnd();
        left = _toBool(left) || _toBool(right);
      } else {
        break;
      }
    }
    return left;
  }

  Object _parseAnd() {
    var left = _parseCompare();
    while (true) {
      _skipWs();
      if (_matchKeyword('and')) {
        final right = _parseCompare();
        left = _toBool(left) && _toBool(right);
      } else {
        break;
      }
    }
    return left;
  }

  Object _parseCompare() {
    final left = _parseAdd();
    _skipWs();
    String? op;
    for (final candidate in const <String>['<=', '>=', '!=', '==', '=', '<', '>']) {
      if (input.startsWith(candidate, _pos)) {
        op = candidate;
        _pos += candidate.length;
        break;
      }
    }
    if (op == null) return left;
    final right = _parseAdd();
    final lInt = _toInt(left);
    final rInt = _toInt(right);
    return switch (op) {
      '=' || '==' => lInt == rInt,
      '!=' => lInt != rInt,
      '<' => lInt < rInt,
      '<=' => lInt <= rInt,
      '>' => lInt > rInt,
      '>=' => lInt >= rInt,
      _ => false,
    };
  }

  Object _parseAdd() {
    var left = _parseMul();
    while (true) {
      _skipWs();
      if (_pos < input.length &&
          (input[_pos] == '+' || input[_pos] == '-')) {
        final op = input[_pos++];
        final right = _parseMul();
        final lInt = _toInt(left);
        final rInt = _toInt(right);
        left = op == '+' ? lInt + rInt : lInt - rInt;
      } else {
        break;
      }
    }
    return left;
  }

  Object _parseMul() {
    var left = _parseUnary();
    while (true) {
      _skipWs();
      if (_pos < input.length && input[_pos] == '*') {
        _pos++;
        left = _toInt(left) * _toInt(_parseUnary());
      } else if (_matchKeyword('div')) {
        final r = _toInt(_parseUnary());
        left = r == 0 ? 0 : _toInt(left) ~/ r;
      } else if (_matchKeyword('mod')) {
        final r = _toInt(_parseUnary());
        left = r == 0 ? 0 : _toInt(left) % r;
      } else {
        break;
      }
    }
    return left;
  }

  Object _parseUnary() {
    _skipWs();
    if (_pos < input.length && input[_pos] == '-') {
      _pos++;
      return -_toInt(_parseUnary());
    }
    if (_pos < input.length && input[_pos] == '+') {
      _pos++;
      return _toInt(_parseUnary());
    }
    return _parsePrimary();
  }

  Object _parsePrimary() {
    _skipWs();
    if (_pos >= input.length) {
      throw const FormatException('Unexpected end of XPath predicate');
    }
    if (input[_pos] == '(') {
      _pos++;
      final inner = _parseOr();
      _skipWs();
      if (_pos >= input.length || input[_pos] != ')') {
        throw const FormatException('Unclosed paren in XPath predicate');
      }
      _pos++;
      return inner;
    }

    final ident = _readIdent();
    if (ident.isNotEmpty) {
      _skipWs();
      if (_pos < input.length && input[_pos] == '(') {
        _pos++;
        _skipWs();
        final lower = ident.toLowerCase();
        if (lower == 'not') {
          final inner = _parseOr();
          _skipWs();
          if (_pos >= input.length || input[_pos] != ')') {
            throw const FormatException('Unclosed not() in XPath predicate');
          }
          _pos++;
          return !_toBool(inner);
        }
        if (_pos >= input.length || input[_pos] != ')') {
          throw const FormatException('Expected () for zero-arg XPath func');
        }
        _pos++;
        return switch (lower) {
          'position' => positionValue,
          'last' => lastValue,
          'true' => true,
          'false' => false,
          _ => throw FormatException('Unsupported XPath func $ident'),
        };
      }
      final lower = ident.toLowerCase();
      if (lower == 'true') return true;
      if (lower == 'false') return false;
      throw FormatException('Unknown identifier $ident in XPath predicate');
    }

    final start = _pos;
    while (_pos < input.length &&
        input.codeUnitAt(_pos) >= 0x30 &&
        input.codeUnitAt(_pos) <= 0x39) {
      _pos++;
    }
    if (_pos == start) {
      throw FormatException('Unexpected char in XPath predicate at $_pos');
    }
    return int.parse(input.substring(start, _pos));
  }

  bool _matchKeyword(String kw) {
    if (_pos + kw.length > input.length) return false;
    final sub = input.substring(_pos, _pos + kw.length).toLowerCase();
    if (sub != kw) return false;
    if (_pos + kw.length < input.length) {
      final next = input.codeUnitAt(_pos + kw.length);
      if (_isIdentChar(next)) return false;
    }
    _pos += kw.length;
    return true;
  }

  String _readIdent() {
    if (_pos >= input.length || !_isIdentStart(input.codeUnitAt(_pos))) {
      return '';
    }
    final start = _pos;
    _pos++;
    while (_pos < input.length && _isIdentChar(input.codeUnitAt(_pos))) {
      _pos++;
    }
    return input.substring(start, _pos);
  }

  void _skipWs() {
    while (_pos < input.length) {
      final c = input.codeUnitAt(_pos);
      if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D) {
        _pos++;
      } else {
        break;
      }
    }
  }

  bool _toBool(Object v) {
    if (v is bool) return v;
    if (v is int) return positionValue == v;
    return false;
  }

  int _toInt(Object v) {
    if (v is int) return v;
    if (v is bool) return v ? 1 : 0;
    return 0;
  }

  static bool _isIdentStart(int code) =>
      (code >= 0x61 && code <= 0x7A) ||
      (code >= 0x41 && code <= 0x5A) ||
      code == 0x5F;

  static bool _isIdentChar(int code) =>
      _isIdentStart(code) || (code >= 0x30 && code <= 0x39);
}
