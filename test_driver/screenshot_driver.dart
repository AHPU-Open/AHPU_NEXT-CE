import 'dart:io';

import 'package:integration_test/integration_test_driver_extended.dart';

Future<void> main() async {
  await integrationDriver(
    onScreenshot: (
      String name,
      List<int> bytes, [
      Map<String, Object?>? args,
    ]) async {
      final File out = File('screenshots/$name.png');
      await out.parent.create(recursive: true);
      await out.writeAsBytes(bytes, flush: true);
      return true;
    },
  );
}
