import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// A release build must say which version it is: without these the app calls
/// itself by the source's defaults, and a report can't be tied to a build.
void main() {
  for (final name in ['release-android.yml', 'release-ios.yml']) {
    test('$name passes the version from pubspec.yaml to the build', () {
      // Without its comment lines, which speak of the build commands too.
      final workflow = File('.github/workflows/$name')
          .readAsLinesSync()
          .where((line) => !line.trimLeft().startsWith('#'))
          .join('\n');
      // The build command, with its continuation lines joined.
      final command = workflow
          .replaceAll(RegExp(r'\\\n\s*'), '')
          .split('\n')
          .singleWhere((line) => RegExp(r'flutter build (appbundle|ipa)\b').hasMatch(line));

      expect(command, contains(r'--dart-define=APP_VERSION="$APP_VERSION"'));
      expect(command, contains(r'--dart-define=BUILD_STAMP="$BUILD_STAMP"'));
      expect(workflow, contains('pubspec.yaml)'));
      expect(workflow.indexOf('APP_VERSION=\$'), lessThan(workflow.indexOf('flutter build ')));
    });
  }
}
