# -*- coding: utf-8 -*-
"""Gói danh sách GitHub: gộp (không ghi đè), sao lưu, đưa lên chỉ gộp vào bản trên GitHub."""
import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from kv import packs  # noqa: E402
from kv.excel_lists import read_list, write_list  # noqa: E402


def xlsx_bytes(kind, rows):
    fd, p = tempfile.mkstemp(suffix='.xlsx')
    os.close(fd)
    write_list(p, kind, rows)
    with open(p, 'rb') as f:
        data = f.read()
    os.remove(p)
    return data


class Packs(unittest.TestCase):
    def test_merge_adds_only_new_and_keeps_local_note(self):
        out, n = packs.merge_rows([('a.com', 'mine')], [('A.com', 'theirs'), ('b.com', 'x')])
        self.assertEqual(out, [('a.com', 'mine'), ('b.com', 'x')])
        self.assertEqual(n, 1)

    def test_kind_and_names(self):
        self.assertEqual(packs._kind_of('AllowPage.xlsx'), 'allow')
        self.assertIsNotNone(packs._kind_of('AllowPage--Lop 6.xlsx'))
        self.assertIsNone(packs._kind_of('Other.xlsx'))
        self.assertFalse(packs.NAME_RE.match('../AllowPage.xlsx'))

    def test_pull_merges_and_backs_up(self):
        d = tempfile.mkdtemp()
        ld = os.path.join(d, 'lists')
        os.makedirs(ld)
        write_list(os.path.join(ld, 'AllowPage.xlsx'), 'allow', [('a.com', 'mine')])
        remote = xlsx_bytes('allow', [('a.com', ''), ('b.com', 'x')])
        with mock.patch.object(packs, '_local_dir', return_value=ld), \
                mock.patch.object(packs, '_cfg', return_value={'repo': 'o/r', 'dir': 'p', 'branch': 'main'}), \
                mock.patch.object(packs, '_remote_list', return_value={'AllowPage.xlsx': {'name': 'AllowPage.xlsx', 'sha': 's'}}), \
                mock.patch.object(packs, '_download', return_value=remote):
            r = packs.api_pack_pull({'names': ['AllowPage.xlsx', '../x.xlsx']})
        self.assertEqual(r['results'], [{'name': 'AllowPage.xlsx', 'added': 1}])
        self.assertEqual([a for a, _ in read_list(os.path.join(ld, 'AllowPage.xlsx'))], ['a.com', 'b.com'])
        self.assertTrue(os.path.isfile(os.path.join(r['backup'], 'AllowPage.xlsx')))

    def test_push_merges_into_remote(self):
        d = tempfile.mkdtemp()
        write_list(os.path.join(d, 'AllowPage.xlsx'), 'allow', [('mine.com', '')])
        remote = xlsx_bytes('allow', [('theirs.com', '')])
        sent = {}

        def fake_http(url, method='GET', body=None, token='', raw=False):
            sent.update(method=method, body=body, token=token)
            return {}
        with mock.patch.object(packs, '_local_dir', return_value=d), mock.patch.object(packs, '_token', return_value='tok'), \
                mock.patch.object(packs, '_cfg', return_value={'repo': 'o/r', 'dir': 'p', 'branch': 'main'}), \
                mock.patch.object(packs, '_remote_list', return_value={'AllowPage.xlsx': {'name': 'AllowPage.xlsx', 'sha': 'abc'}}), \
                mock.patch.object(packs, '_download', return_value=remote), mock.patch.object(packs, '_http', fake_http):
            r = packs.api_pack_push({'names': ['AllowPage.xlsx']})
        self.assertEqual(r['results'][0]['added'], 1)
        self.assertEqual(sent['method'], 'PUT')
        self.assertEqual(sent['body']['sha'], 'abc')
        import base64
        rows = packs._rows_from_bytes(base64.b64decode(sent['body']['content']))
        self.assertEqual([a for a, _ in rows], ['theirs.com', 'mine.com'])

    def test_push_needs_token(self):
        with mock.patch.object(packs, '_token', return_value=''), mock.patch.object(packs, '_cfg', return_value={'repo': 'o/r', 'dir': 'p', 'branch': 'main'}):
            with self.assertRaises(Exception):
                packs.api_pack_push({'names': ['AllowPage.xlsx']})


if __name__ == '__main__':
    unittest.main()
