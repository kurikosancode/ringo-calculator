import 'dart:math' as math;

const String errorMessage = 'Syntax Error';

/// A small scientific expression evaluator.
///
/// Supports `+ - * / % ^`, parentheses, unary minus, implicit
/// multiplication (`2pi`), the constants `pi` and `e`, and the functions
/// `sin cos tan asin acos atan sqrt ln log abs exp floor ceil round`.
/// Trigonometric functions use [degrees] when it is true.
class MathEvaluator {
  MathEvaluator({this.degrees = true});

  bool degrees;

  String evaluate(String expression) {
    final trimmed = expression.trim();
    if (trimmed.isEmpty) {
      return '0';
    }
    try {
      final parser = _Parser(_tokenize(trimmed), degrees: degrees);
      final value = parser.parseExpression();
      parser.expectEnd();
      if (value.isNaN || value.isInfinite) {
        return errorMessage;
      }
      return _format(value);
    } on FormatException {
      return errorMessage;
    } on Object {
      return errorMessage;
    }
  }

  double evaluateValue(String expression) {
    final parser = _Parser(_tokenize(expression.trim()), degrees: degrees);
    final value = parser.parseExpression();
    parser.expectEnd();
    return value;
  }

  static String _format(double value) {
    if (value == value.roundToDouble() && value.abs() < 1e15) {
      return value.toInt().toString();
    }
    if (value != 0 && value.abs() < 1e-6) {
      return value.toStringAsExponential(4);
    }
    var text = value.toStringAsPrecision(10);
    if (text.contains('e')) {
      return text;
    }
    text = text.replaceFirst(RegExp(r'0+$'), '');
    text = text.replaceFirst(RegExp(r'\.$'), '');
    return text;
  }
}

// ---------------------------------------------------------------------------
// Tokenizer
// ---------------------------------------------------------------------------

enum _TokenType { number, identifier, operator, lparen, rparen }

class _Token {
  const _Token(this.type, this.text, [this.value]);

  final _TokenType type;
  final String text;
  final double? value;
}

bool _isDigit(String c) => c.codeUnitAt(0) >= 48 && c.codeUnitAt(0) <= 57;

bool _isLetter(String c) =>
    RegExp(r'[a-zA-Z]').hasMatch(c);

List<_Token> _tokenize(String input) {
  final tokens = <_Token>[];
  var i = 0;
  while (i < input.length) {
    final c = input[i];
    if (c == ' ') {
      i++;
      continue;
    }
    if (_isDigit(c) || c == '.') {
      final start = i;
      while (i < input.length && (_isDigit(input[i]) || input[i] == '.')) {
        i++;
      }
      final text = input.substring(start, i);
      final value = double.tryParse(text);
      if (value == null) {
        throw FormatException('Invalid number: $text');
      }
      tokens.add(_Token(_TokenType.number, text, value));
      continue;
    }
    if (_isLetter(c)) {
      final start = i;
      while (i < input.length && _isLetter(input[i])) {
        i++;
      }
      tokens.add(
        _Token(_TokenType.identifier, input.substring(start, i).toLowerCase()),
      );
      continue;
    }
    switch (c) {
      case '+':
      case '-':
      case '*':
      case '/':
      case '%':
      case '^':
        tokens.add(_Token(_TokenType.operator, c));
        i++;
      case '(':
        tokens.add(const _Token(_TokenType.lparen, '('));
        i++;
      case ')':
        tokens.add(const _Token(_TokenType.rparen, ')'));
        i++;
      default:
        throw FormatException('Unexpected character: $c');
    }
  }
  return tokens;
}

// ---------------------------------------------------------------------------
// Parser
// ---------------------------------------------------------------------------

class _Parser {
  _Parser(this._tokens, {required this.degrees});

  final List<_Token> _tokens;
  final bool degrees;
  int _pos = 0;

  _Token? get _peek => _pos < _tokens.length ? _tokens[_pos] : null;

  _Token? _advance() {
    if (_pos >= _tokens.length) {
      return null;
    }
    return _tokens[_pos++];
  }

  bool _matchOperator(String op) {
    final token = _peek;
    if (token != null && token.type == _TokenType.operator && token.text == op) {
      _pos++;
      return true;
    }
    return false;
  }

  bool _match(_TokenType type) {
    final token = _peek;
    if (token != null && token.type == type) {
      _pos++;
      return true;
    }
    return false;
  }

  void _expect(_TokenType type) {
    if (!_match(type)) {
      throw FormatException('Expected $type');
    }
  }

  void expectEnd() {
    if (_pos != _tokens.length) {
      throw const FormatException('Unexpected trailing tokens');
    }
  }

  double parseExpression() {
    var value = _parseTerm();
    while (true) {
      if (_matchOperator('+')) {
        value += _parseTerm();
      } else if (_matchOperator('-')) {
        value -= _parseTerm();
      } else {
        return value;
      }
    }
  }

  double _parseTerm() {
    var value = _parseUnary();
    while (true) {
      if (_matchOperator('*')) {
        value *= _parseUnary();
      } else if (_matchOperator('/')) {
        final rhs = _parseUnary();
        if (rhs == 0) {
          throw const FormatException('Division by zero');
        }
        value /= rhs;
      } else if (_matchOperator('%')) {
        final rhs = _parseUnary();
        if (rhs == 0) {
          throw const FormatException('Division by zero');
        }
        value %= rhs;
      } else if (_startsPrimary()) {
        // Implicit multiplication: 2pi, 3(4+1), 2sin(30)
        value *= _parseUnary();
      } else {
        return value;
      }
    }
  }

  bool _startsPrimary() {
    final token = _peek;
    if (token == null) {
      return false;
    }
    return token.type == _TokenType.number ||
        token.type == _TokenType.identifier ||
        token.type == _TokenType.lparen;
  }

  double _parseUnary() {
    if (_matchOperator('-')) {
      return -_parseUnary();
    }
    if (_matchOperator('+')) {
      return _parseUnary();
    }
    return _parsePower();
  }

  double _parsePower() {
    final base = _parsePrimary();
    if (_matchOperator('^')) {
      final exponent = _parseUnary();
      return math.pow(base, exponent).toDouble();
    }
    return base;
  }

  double _parsePrimary() {
    final token = _advance();
    if (token == null) {
      throw const FormatException('Unexpected end of expression');
    }
    switch (token.type) {
      case _TokenType.number:
        return token.value!;
      case _TokenType.lparen:
        final value = parseExpression();
        _expect(_TokenType.rparen);
        return value;
      case _TokenType.identifier:
        if (token.text == 'pi') {
          return math.pi;
        }
        if (token.text == 'e') {
          return math.e;
        }
        if (_match(_TokenType.lparen)) {
          final argument = parseExpression();
          _expect(_TokenType.rparen);
          return _applyFunction(token.text, argument);
        }
        throw FormatException('Unknown name: ${token.text}');
      default:
        throw FormatException('Unexpected token: ${token.text}');
    }
  }

  double _toRadians(double value) =>
      degrees ? value * math.pi / 180 : value;

  double _fromRadians(double value) =>
      degrees ? value * 180 / math.pi : value;

  double _applyFunction(String name, double x) {
    switch (name) {
      case 'sin':
        return math.sin(_toRadians(x));
      case 'cos':
        return math.cos(_toRadians(x));
      case 'tan':
        return math.tan(_toRadians(x));
      case 'asin':
        return _fromRadians(math.asin(x));
      case 'acos':
        return _fromRadians(math.acos(x));
      case 'atan':
        return _fromRadians(math.atan(x));
      case 'sqrt':
        return math.sqrt(x);
      case 'ln':
        return math.log(x);
      case 'log':
        return math.log(x) / math.ln10;
      case 'abs':
        return x.abs();
      case 'exp':
        return math.exp(x);
      case 'floor':
        return x.floorToDouble();
      case 'ceil':
        return x.ceilToDouble();
      case 'round':
        return x.roundToDouble();
      default:
        throw FormatException('Unknown function: $name');
    }
  }
}
