import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('iOS declares photo-library add access and Android declares legacy gallery write', () {
    final infoPlist = File('ios/Runner/Info.plist').readAsStringSync().replaceAll('\r\n', '\n');
    expect(infoPlist, contains('<key>NSPhotoLibraryAddUsageDescription</key>'));
    expect(infoPlist, contains('Sanad saves images you download into your photo library'));
    expect(
      infoPlist,
      contains('<key>NSPhotoLibraryUsageDescription</key>'),
      reason: 'the existing attach picker permission stays declared',
    );

    final androidManifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(androidManifest, contains('android:name="android.permission.WRITE_EXTERNAL_STORAGE"'));
    expect(androidManifest, contains('android:maxSdkVersion="29"'));
    expect(androidManifest, isNot(contains('android:requestLegacyExternalStorage')));
  });
}
