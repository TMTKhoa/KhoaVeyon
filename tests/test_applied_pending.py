# -*- coding: utf-8 -*-
import os
import tempfile
import unittest
from unittest import mock

from kv import applied


class AppliedPendingTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.p = mock.patch.object(applied, 'applied_path', lambda: os.path.join(self.tmp, 'applied.json'))
        self.p.start()
        applied.APPLIED.clear()

    def tearDown(self):
        self.p.stop()
        applied.APPLIED.clear()

    def test_failed_open_command_is_kept_so_old_restriction_is_not_replayed(self):
        applied.applied_record('pc2', 'allowpage')                 # đã hạn chế thành công
        applied.applied_record('pc2', 'allowall', ok=False)        # lệnh mở bị hụt (máy mất mạng)
        self.assertEqual(applied.applied_active('pc2'), ['allowall'])   # gửi bù lệnh MỞ, không áp lại allowpage
        self.assertEqual(applied.applied_list('pc2'), [])
        self.assertEqual([k for k, _ in applied.applied_pending('pc2')], ['allowall'])

    def test_success_clears_pending(self):
        applied.applied_record('pc2', 'allowall', ok=False)
        applied.applied_record('pc2', 'allowall')
        self.assertEqual(applied.applied_active('pc2'), [])
        self.assertEqual(applied.applied_pending('pc2'), [])

    def test_gives_up_after_max_tries(self):
        for _ in range(applied.MAX_TRIES + 1):
            applied.applied_record('pc2', 'allowall', ok=False)
        self.assertEqual(applied.applied_pending('pc2'), [])

    def test_pending_restrict_not_listed_as_applied(self):
        applied.applied_record('pc23', 'allowpage', ok=False)
        self.assertEqual(applied.applied_list('pc23'), [])
        self.assertEqual(applied.applied_active('pc23'), ['allowpage'])   # vẫn gửi khi máy có mặt


if __name__ == '__main__':
    unittest.main()
