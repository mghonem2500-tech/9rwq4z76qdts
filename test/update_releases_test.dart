import 'package:cafe_cashier/updater.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const repo = 'mghonem2500-tech/example';
  Map<String, dynamic> release(String tag,
      {bool draft = false, bool missing = false, String? url}) {
    final name = 'cafe_cashier_update_v${Updater.buildFromTag(tag)}_public.apk';
    return {
      'tag_name': tag,
      'draft': draft,
      'prerelease': true,
      'assets': [
        if (!missing)
          {
            'name': name,
            'size': 42,
            'state': 'uploaded',
            'browser_download_url':
                url ?? 'https://github.com/$repo/releases/download/$tag/$name'
          }
      ]
    };
  }

  test(
      'published prereleases are compared by version code, not list or tag order',
      () {
    final updated = Updater.selectRelease([
      release('v1.0.9'),
      release('v1.0.10'),
      release('v1.0.99', draft: true),
      release('v38')
    ], 1000004, repo);
    expect(updated.update?.tag, 'v1.0.10');
    expect(updated.update?.build, 1000010);
    expect(updated.error, isNull);
    expect(Updater.selectRelease([release('v1.0.10')], 1000010, repo).update,
        isNull);
    expect(Updater.buildFromTag('nonsense3000000'), 0);
    expect(Updater.buildFromTag('v1.0.4-test.1000005'), 0);
  });
  test(
      'missing or wrong asset on newest release is a quiet error, not an older update',
      () {
    final bad = Updater.selectRelease(
        [release('v1.0.7', missing: true), release('v1.0.6')], 1000004, repo);
    expect(bad.update, isNull);
    expect(bad.error, isNotNull);
    final wrong = Updater.selectRelease(
        [release('v1.0.7', url: 'https://other.test/download.apk')],
        1000004,
        repo);
    expect(wrong.update, isNull);
    expect(wrong.error, isNotNull);
  });
  test('replacement 1.0.3 skips itself and offers 1.0.4 when released', () {
    expect(Updater.selectRelease([release('v1.0.3')], 1000003, repo).update,
        isNull);
    expect(
        Updater.selectRelease(
                [release('v1.0.3'), release('v1.0.4')], 1000003, repo)
            .update
            ?.tag,
        'v1.0.4');
  });
}
