import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

void registerPortedUiLicenses() {
  LicenseRegistry.addLicense(narrationLicenses);
  LicenseRegistry.addLicense(() async* {
    for (final path in ['assets/licenses/legado_ng/NOTICE', 'LICENSE']) {
      yield LicenseEntryWithLineBreaks(const [
        'Legado NG',
      ], await rootBundle.loadString(path));
    }
  });
  LicenseRegistry.addLicense(() async* {
    // Retain both texts: the upstream NOTICE names its root LICENSE (v2)
    // and the separately bundled GPL-3.0.txt, without choosing one for it.
    for (final asset in ['PORTING.md', 'NOTICE', 'LICENSE', 'GPL-3.0.txt']) {
      yield LicenseEntryWithLineBreaks(const [
        'Wenku8 Flutter UI',
      ], await rootBundle.loadString('assets/licenses/wenku8/$asset'));
    }
  });
}

Stream<LicenseEntry> narrationLicenses() async* {
  yield LicenseEntryWithLineBreaks(const [
    '什锦铺',
    'novel-core',
  ], await rootBundle.loadString('LICENSE'));
  for (final file in ['PORTING.md', 'NOTICE', 'LICENSE']) {
    yield LicenseEntryWithLineBreaks(const [
      'Listen Time (TTS)',
    ], await rootBundle.loadString('assets/licenses/listen-time/$file'));
  }
}
