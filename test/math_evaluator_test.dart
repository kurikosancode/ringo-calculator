import 'package:flutter_test/flutter_test.dart';
import 'package:ringo_calculator/logic/math_evaluator.dart';

void main() {
  final evaluator = MathEvaluator();

  test('basic arithmetic', () {
    expect(evaluator.evaluate('1+2*3'), '7');
    expect(evaluator.evaluate('(1+2)*3'), '9');
    expect(evaluator.evaluate('10/4'), '2.5');
    expect(evaluator.evaluate('2-5'), '-3');
    expect(evaluator.evaluate('2^3^2'), '512');
    expect(evaluator.evaluate('-3+5'), '2');
    expect(evaluator.evaluate('10%3'), '1');
  });

  test('decimals', () {
    expect(evaluator.evaluate('.5+1'), '1.5');
    expect(evaluator.evaluate('2.5+2.5'), '5');
  });

  test('scientific functions in degrees', () {
    expect(evaluator.evaluate('sin(30)'), '0.5');
    expect(evaluator.evaluate('cos(60)'), '0.5');
    expect(evaluator.evaluate('sqrt(16)'), '4');
    expect(evaluator.evaluate('log(100)'), '2');
    expect(evaluator.evaluate('ln(e)'), '1');
  });

  test('radians mode', () {
    final radians = MathEvaluator(degrees: false);
    expect(radians.evaluate('sin(pi/2)'), '1');
  });

  test('constants and implicit multiplication', () {
    expect(evaluator.evaluate('2pi'), '6.283185307');
    expect(evaluator.evaluate('3(2+1)'), '9');
  });

  test('errors', () {
    expect(evaluator.evaluate('1/0'), errorMessage);
    expect(evaluator.evaluate('abc'), errorMessage);
    expect(evaluator.evaluate('1+'), errorMessage);
    expect(evaluator.evaluate('sqrt(-1)'), errorMessage);
    expect(evaluator.evaluate('(1+2'), errorMessage);
    expect(evaluator.evaluate(''), '0');
  });
}
