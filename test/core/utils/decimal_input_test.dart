import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/core/utils/decimal_input.dart';

void main() {
  test('reads the Italian comma and the dot alike', () {
    expect(parseDecimal('1,5'), 1.5);
    expect(parseDecimal(' 12.50 '), 12.5);
    expect(parseDecimal(',5'), 0.5);
    expect(parseDecimal('12,'), 12);
    expect(parseDecimal('-9,19'), -9.19);
  });

  test('refuses anything it would have to guess at', () {
    for (final text in ['', 'abc', '1,5,2', '1.250,50', '45.46, 9.19', ',', '1e3']) {
      expect(parseDecimal(text), isNull, reason: text);
    }
  });

  test('an empty optional field is valid, typed rubbish is not', () {
    expect(optionalDecimalValidator(''), isNull);
    expect(optionalDecimalValidator('12,50'), isNull);
    expect(optionalDecimalValidator('12,50,1'), isNotNull);
  });
}
