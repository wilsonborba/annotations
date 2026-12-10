import importlib.util
from pathlib import Path
import unittest
import subprocess
import sys

spec = importlib.util.spec_from_file_location('pruner', Path(__file__).parents[1]/'prune_archived_android.py')
p = importlib.util.module_from_spec(spec)
spec.loader.exec_module(p)
SHA = 'a' * 64


def release(digest='sha256:'+SHA, **changes):
    value = {'draft': False, 'published_at': '2026-12-10T00:00:00Z', 'tag_name': 'v2.4.2',
             'assets': [{'digest': digest, 'size': 100, 'name': 'annotations-android.apk',
                         'browser_download_url': 'https://github.com/wilsonborba/annotations/releases/download/v2.4.2/annotations-android.apk'}]}
    value.update(changes)
    return value


def item(key='old', **changes):
    value = {'app': 'annotations', 'album': 'app-releases', 'key': key,
             'filename': 'annotations-android.apk', 'content_type': p.APK_MIME,
             'checksum_sha256': SHA, 'size_bytes': 100}
    value.update(changes)
    return value


class RetentionTests(unittest.TestCase):
    def test_guards_are_unconditional_under_optimized_python(self):
        code = "import importlib.util; s=importlib.util.spec_from_file_location('p'," + repr(str(Path(__file__).parents[1]/'prune_archived_android.py')) + "); p=importlib.util.module_from_spec(s); s.loader.exec_module(p); p.require(False,'blocked optimized deletion')"
        result = subprocess.run([sys.executable, '-O', '-c', code], capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('blocked optimized deletion', result.stderr)

    def test_drive_identity_never_invents_missing_size_or_digest(self):
        owned = item(drive_file_id='physical-a')
        for metadata in [ {'id':'physical-a'}, {'id':'physical-b','size':'100'}, {'id':'physical-a','size':'101'}, {'id':'physical-a','size':'100','appProperties':{'fsm_sha256':'b'*64}}, {'id':'physical-a','size':'100','appProperties':{'fsm_app':'cortex'}} ]:
            with self.assertRaises(RuntimeError):
                p.drive_identity_evidence(owned, metadata)
        evidence = p.drive_identity_evidence(owned, {'id':'physical-a','size':'100'})
        self.assertIn('Legacy no Drive digest property', evidence)
        evidence = p.drive_identity_evidence(owned, {'id':'physical-a','size':'100','appProperties':{'fsm_app':'annotations','fsm_sha256':SHA}})
        self.assertIn('Drive digest/size', evidence)

    def test_only_exact_archived_own_inactive_apks_are_candidates(self):
        archives = p.archive_map([release()])
        rows = [item(), item('active'), item('linux-reference'),
                item('same-size-other-bytes', checksum_sha256='b'*64),
                item('foreign', app='cortex'), item('linux', filename='annotations-linux-x64.tar.gz'),
                item('different-album', album='notes'), item('wrong-mime', content_type='image/png')]
        eligible, unmatched = p.candidates(rows, 'active', {'linux-reference'}, archives)
        self.assertEqual([r['key'] for r in eligible], ['old'])
        self.assertEqual([r['key'] for r in unmatched], ['same-size-other-bytes'])

    def test_draft_unpublished_missing_or_invalid_digest_is_preserved(self):
        for r in [release(draft=True), release(published_at=None), release(digest=''), release(digest='sha256:'+'g'*64)]:
            self.assertEqual(p.archive_map([r]), {})

    def test_archive_must_belong_to_the_existing_public_repository(self):
        r = release()
        r['assets'][0]['browser_download_url'] = 'https://example.test/annotations-android.apk'
        self.assertEqual(p.archive_map([r]), {})

    def test_same_digest_different_size_does_not_authorize_deletion(self):
        eligible, unmatched = p.candidates([item(size_bytes=101)], 'active', set(), p.archive_map([release()]))
        self.assertFalse(eligible)
        self.assertEqual(len(unmatched), 1)

    def test_shared_identical_old_alias_is_allowed_but_active_alias_is_protected(self):
        eligible, _ = p.candidates([item('old'), item('active')], 'active', set(), p.archive_map([release()]))
        self.assertEqual([r['key'] for r in eligible], ['old'])

if __name__ == '__main__':
    unittest.main()
