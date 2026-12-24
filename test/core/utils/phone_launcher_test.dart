import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/core/utils/phone_launcher.dart';

void main() {
  test('takes the first number that can be dialled, stripped of punctuation', () {
    expect(dialableNumber([null, '  ', 'interno', '02 123-45.67']), '021234567');
    expect(dialableNumber(['+39 (02) 1234567 / 333 1112222']), '+39021234567');
    expect(dialableNumber(['-', null]), isNull);
  });

  test('never glues an extension or a second number onto the first', () {
    expect(dialableNumber(['02 1234567 int. 12']), '021234567');
    expect(dialableNumber(['02 1234567 - 333 1112222']), '021234567');
    expect(dialableNumber(['02 1234567\n333 1112222']), '021234567');
    expect(dialableNumber(['Tel. 02 1234567']), '021234567');
    expect(dialableNumber(['1234567890123456', '333 1112222']), '3331112222');
  });
}
