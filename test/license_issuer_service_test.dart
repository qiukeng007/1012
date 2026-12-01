import 'package:flutter_test/flutter_test.dart';

import 'package:pospal_stock_app/services/license_issuer_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('normalizes a machine code copied with spaces or hyphens', () {
    expect(
      LicenseIssuerService.normalizeMachineCode('abcd ef01-2345 6789abcd'),
      'ABCD-EF01-2345-6789-ABCD',
    );
  });

  test('rejects an invalid machine code', () async {
    await expectLater(
      LicenseIssuerService.instance.generate('ABCD-1234'),
      throwsA(isA<LicenseIssuerException>()),
    );
  });

  test('generates the same code as the command-line signing tool', () async {
    final code = await LicenseIssuerService.instance.generate(
      'ABCD-EF01-2345-6789-ABCD',
    );
    expect(
      code,
      'PSS1.eyJ2IjoxLCJwa2ciOiJjb20ucWl1a2VuZy5wb3NwYWxzdG9jay5zZWxsIiwibWFjaGluZSI6IkFCQ0QtRUYwMS0yMzQ1LTY3ODktQUJDRCJ9.BM8huB1h49jnvSoT3Szi5rKJ76suK8UPr1rWTGrozPRIrjLTnO6T-5nXtVerZ1z7jzQB-QGLXoXx9T-jb-G_Ag',
    );
  });
}
