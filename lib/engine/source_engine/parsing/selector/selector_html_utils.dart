import 'package:html/dom.dart';

import '../jsoup_css_selector.dart';

/// HTML text cleanup, entity decoding, and attribute/extractor utilities.
abstract final class SelectorHtmlUtils {
  static final RegExp _plainIdentifierRegex = RegExp(
    r'^[a-zA-Z_][a-zA-Z0-9_-]*$',
  );
  static final RegExp _htmlCommentRegex = RegExp(
    r'<!--[\s\S]*?-->',
    caseSensitive: false,
  );
  static final RegExp _scriptTagRegex = RegExp(
    r'<script[\s\S]*?</script>',
    caseSensitive: false,
  );
  static final RegExp _styleTagRegex = RegExp(
    r'<style[\s\S]*?</style>',
    caseSensitive: false,
  );
  static final RegExp _brTagRegex = RegExp(r'<br\s*/?>', caseSensitive: false);
  static final RegExp _blockCloseTagRegex = RegExp(
    r'</(p|div|li|h[1-6]|tr)\s*>',
    caseSensitive: false,
  );
  static final RegExp _pDivOpenTagRegex = RegExp(
    r'<(p|div)[^>]*>',
    caseSensitive: false,
  );
  static final RegExp _anyHtmlTagRegex = RegExp(r'<[^>]+>');
  static final RegExp _numericHtmlEntityRegex = RegExp(
    r'&#(x?[0-9a-fA-F]+);',
  );
  static final RegExp _inlineSpaceCollapseRegex = RegExp(r'[ \t\r\f]+');
  static final RegExp _excessBlankLinesRegex = RegExp(r'\n{3,}');
  static final RegExp _cssIdentRegex = RegExp(r'^[a-zA-Z_-][a-zA-Z0-9_-]*$');

  static const Set<String> knownExtractors = <String>{
    'text',
    'textnodes',
    'owntext',
    'html',
    'all',
    'outerhtml',
    'innerhtml',
    'href',
    'src',
  };

  static const Set<String> commonAttributes = <String>{
    'href',
    'src',
    'data-src',
    'data-original',
    'data-url',
    'content',
    'value',
    'alt',
    'action',
    'onclick',
    'placeholder',
    'url',
    'target',
    'rel',
    'type',
  };

  static const Set<String> htmlTagNames = <String>{
    'a', 'p', 'div', 'span', 'li', 'ul', 'ol', 'dl', 'dt', 'dd',
    'tr', 'td', 'th', 'tbody', 'thead', 'tfoot', 'table',
    'h1', 'h2', 'h3', 'h4', 'h5', 'h6',
    'em', 'strong', 'i', 'b', 'u', 's', 'small', 'big',
    'img', 'br', 'hr', 'body', 'head', 'section', 'article',
    'header', 'footer', 'nav', 'main', 'aside', 'pre', 'code',
    'blockquote', 'form', 'label', 'input', 'select', 'option',
    'button', 'font', 'center', 'cite',
  };

  static bool isLikelyExtractorToken(String token) {
    final lower = token.toLowerCase();
    if (knownExtractors.contains(lower)) return true;
    if (commonAttributes.contains(lower)) return true;
    if (lower.startsWith('data-')) return true;
    if (htmlTagNames.contains(lower)) return false;
    return isPlainIdentifier(token);
  }

  static bool isPlainIdentifier(String token) =>
      _plainIdentifierRegex.hasMatch(token);

  static String extractValue(
    Element el,
    String extractor, {
    bool preserveRawHtml = false,
  }) {
    switch (extractor.toLowerCase()) {
      case 'text':
        return cleanText(el.text);
      case 'textnodes':
      case 'owntext':
        return cleanText(directText(el));
      case 'html':
      case 'all':
        return preserveRawHtml
            ? stripScriptAndStyle(el.innerHtml).trim()
            : htmlToParagraphs(el.innerHtml);
      case 'innerhtml':
        return el.innerHtml.trim();
      case 'outerhtml':
        return el.outerHtml.trim();
      default:
        return (JsoupCssSelector.findAttributeValue(el, extractor) ?? '').trim();
    }
  }

  static String stripScriptAndStyle(String htmlSnippet) {
    return htmlSnippet
        .replaceAll(_htmlCommentRegex, '')
        .replaceAll(_scriptTagRegex, '')
        .replaceAll(_styleTagRegex, '');
  }

  static String directText(Element el) {
    return el.nodes
        .where((n) => n.nodeType == Node.TEXT_NODE)
        .map((n) => n.text ?? '')
        .join('\n');
  }

  static String htmlToParagraphs(String htmlSnippet) {
    var text = stripScriptAndStyle(htmlSnippet)
        .replaceAll(_brTagRegex, '\n')
        .replaceAll(_blockCloseTagRegex, '\n')
        .replaceAll(_pDivOpenTagRegex, '')
        .replaceAll(_anyHtmlTagRegex, '');

    text = decodeHtmlEntities(text);

    final lines = text
        .split('\n')
        .map((line) => line.replaceAll('\u00A0', ' ').trim())
        .where((line) => line.isNotEmpty);
    return lines.join('\n');
  }

  static String decodeHtmlEntities(String input) {
    var out = input
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&ensp;', ' ')
        .replaceAll('&emsp;', ' ')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&#39;', "'");
    if (out.contains('&#')) {
      out = out.replaceAllMapped(_numericHtmlEntityRegex, (m) {
        final raw = m.group(1)!;
        final code = raw.startsWith('x') || raw.startsWith('X')
            ? int.tryParse(raw.substring(1), radix: 16)
            : int.tryParse(raw);
        if (code != null && code > 0 && code <= 0x10FFFF) {
          return String.fromCharCode(code);
        }
        return m.group(0)!;
      });
    }
    return out;
  }

  static String cleanText(String raw) {
    return raw
        .replaceAll('\u00A0', ' ')
        .replaceAll(_inlineSpaceCollapseRegex, ' ')
        .replaceAll(_excessBlankLinesRegex, '\n\n')
        .trim();
  }

  static String escapeCssIdentIfNeeded(String className) {
    if (_cssIdentRegex.hasMatch(className)) {
      return className;
    }
    return '[class~="${className.replaceAll('"', r'\"')}"]';
  }
}
