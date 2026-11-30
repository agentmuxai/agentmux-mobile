import 'dart:convert';
import 'dart:io';

import 'package:agentmux_mobile/core/deeplinks/open.dart';
import 'package:agentmux_mobile/core/deeplinks/parse.dart';
import 'package:agentmux_mobile/core/deeplinks/registry.dart';
import 'package:flutter_test/flutter_test.dart';

// The conformance file both of the desktop's parsers run, run here too
// (assets/deeplinks/conformance.json, a copy at the commit in
// assets/deeplinks/PIN), and the app's own opener on top of the registry.

Object _text(Object w) =>
    w is Map
        ? '${w['prefix']}${(w['repeat'] as String) * (w['count'] as int)}'
        : w;

Map<String, Object> _expected(Map<String, dynamic> m) => {
  for (final e in m.entries)
    e.key: e.value is Map ? _text(e.value as Object) : e.value as Object,
};

void main() {
  final registry = DeepLinkRegistry.fromJsonText(
    File('assets/deeplinks/destinations.json').readAsStringSync(),
  );
  final conformance =
      jsonDecode(File('assets/deeplinks/conformance.json').readAsStringSync())
          as Map<String, dynamic>;
  final valid =
      (conformance['valid'] as List<dynamic>).cast<Map<String, dynamic>>();
  final invalid =
      (conformance['invalid'] as List<dynamic>).cast<Map<String, dynamic>>();

  group('the conformance file', () {
    test('was read', () {
      expect(valid.length, greaterThan(10));
      expect(invalid.length, greaterThan(20));
    });

    for (final c in valid) {
      final link = _text(c['link'] as Object) as String;
      final short = link.length > 80 ? link.substring(0, 80) : link;
      test('reads $short', () {
        final got = parseDeepLink(link, registry);
        if (got is DeepLinkRefusal) fail('$link: refused with ${got.code}');
        final read = (got as DeepLinkRead).link;
        final ok = c['ok'] as Map<String, dynamic>;
        expect(read.view, ok['view']);
        expect(read.place, ok['place']);
        expect(read.values, _expected(ok['values'] as Map<String, dynamic>));
        expect(read.params, _expected(ok['params'] as Map<String, dynamic>));
        expect(read.anchor, ok['anchor']);
        expect(read.host, ok['host']);
        expect(
          read.canonical,
          c['canonical'] != null ? _text(c['canonical'] as Object) : link,
        );
      });
    }

    for (final c in invalid) {
      final link = _text(c['link'] as Object) as String;
      final short = link.length > 80 ? link.substring(0, 80) : link;
      test('refuses $short as ${c['error']}', () {
        final got = parseDeepLink(link, registry);
        expect(
          got is DeepLinkRefusal
              ? got.code
              : 'parsed as ${(got as DeepLinkRead).link.canonical}',
          c['error'],
        );
        expect((got as DeepLinkRefusal).reason, registry.errors[c['error']]);
      });
    }
  });

  group('the written form', () {
    test('formats a destination the way the parser reads it back', () {
      final link = formatDeepLink(
        registry,
        view: 'editor',
        place: 'file',
        values: {'path': 'C:/work/a b.md'},
        params: {'line': 4},
      );
      expect(link, 'agentmux://editor/C%3A%2Fwork%2Fa%20b.md?line=4');
      final back = (parseDeepLink(link, registry) as DeepLinkRead).link;
      expect(back.values['path'], 'C:/work/a b.md');
      expect(back.params['line'], 4);
    });

    test(
      'a link that is not in its written form is refused, never rewritten',
      () {
        expect(
          (parseDeepLink('agentmux://settings/%72ecording', registry)
                  as DeepLinkRefusal)
              .code,
          'not_canonical',
        );
      },
    );
  });

  group('opening in this app', () {
    test(
      'every view of the pinned registry is one this app lacks, and says what would work',
      () {
        final opener = DeepLinkOpener(registry: registry);
        final out = opener.open('agentmux://kanban/task/12');
        expect(out, isA<DeepLinkRefused>());
        final refused = out as DeepLinkRefused;
        expect(refused.code, notOnThisSurface);
        expect(refused.remedy, registry.fallback);
        expect(refused.message, contains(registry.fallback));
      },
    );

    test(
      'a link the grammar refuses is refused by its name, with the registry sentence',
      () {
        final opener = DeepLinkOpener(registry: registry);
        final out = opener.open('agentmux://nowhere') as DeepLinkRefused;
        expect(out.code, 'unknown_view');
        expect(out.reason, registry.errors['unknown_view']);
        expect(out.remedy, isNull);
      },
    );

    test('a place of a later build says what would work', () {
      final opener = DeepLinkOpener(registry: registry);
      final out = opener.open('agentmux://agent/sorrel') as DeepLinkRefused;
      expect(out.code, 'not_yet');
      expect(out.remedy, registry.fallback);
    });

    test(
      'surrounding spaces from a scan or a paste are ignored, nothing else is',
      () {
        final opener = DeepLinkOpener(registry: registry);
        expect(
          (opener.open('  agentmux://help \n') as DeepLinkRefused).code,
          notOnThisSurface,
        );
        expect(
          (opener.open('agentmux://he lp') as DeepLinkRefused).code,
          'bad_syntax',
        );
      },
    );

    // The registry file today lists no `mobile` view, so these use a copy that
    // gives help and the kanban board a mobile surface.
    final json =
        jsonDecode(
              File('assets/deeplinks/destinations.json').readAsStringSync(),
            )
            as Map<String, dynamic>;
    for (final v
        in (json['views'] as List<dynamic>).cast<Map<String, dynamic>>()) {
      if (v['id'] == 'help' || v['id'] == 'kanban') {
        v['surfaces'] = [...(v['surfaces'] as List<dynamic>), 'mobile'];
      }
    }
    final withMobile = DeepLinkRegistry.fromJson(json);
    final routes = <String, DeepLinkRoute>{
      'help': (_) => '/help',
      'kanban':
          (link) =>
              link.place == 'task' ? '/tasks/${link.values['task']}' : null,
    };
    final opener = DeepLinkOpener(registry: withMobile, routes: routes);

    test('a view with the mobile surface and a route opens there', () {
      final out = opener.open('agentmux://kanban/task/12') as DeepLinkOpened;
      expect(out.location, '/tasks/12');
      expect(out.link.canonical, 'agentmux://kanban/task/12');
      expect(
        (opener.open('agentmux://help') as DeepLinkOpened).location,
        '/help',
      );
    });

    test('an alias opens the view it stands for', () {
      expect(
        (opener.open('agentmux://task/12') as DeepLinkOpened).location,
        '/tasks/12',
      );
    });

    test(
      'a place of a mobile view that has no screen yet is refused with the fallback',
      () {
        final out = opener.open('agentmux://kanban/pulls') as DeepLinkRefused;
        expect(out.code, notOnThisSurface);
        expect(out.remedy, withMobile.fallback);
      },
    );

    test('a link that names another computer is never opened here', () {
      final out = opener.open('agentmux://help?host=studio') as DeepLinkRefused;
      expect(out.code, notOnThisSurface);
    });

    test('a view that lists mobile only opens when the app has its route', () {
      final bare = DeepLinkOpener(registry: withMobile);
      expect(
        (bare.open('agentmux://help') as DeepLinkRefused).code,
        notOnThisSurface,
      );
    });
  });
}
