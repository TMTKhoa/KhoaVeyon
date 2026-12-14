# -*- coding: utf-8 -*-
import hashlib
import unittest

from kv import netlock
from kv.runtime import ApiError


class NetlockTests(unittest.TestCase):
    def test_defaults_and_clean(self):
        c = netlock.clean_cfg({'enabled': True, 'password': '0000', 'grace': 5, 'apps': ['WINWORD.exe', 'bad/name', 'excel', 'excel'], 'until': 'x'})
        self.assertTrue(c['enabled'])
        self.assertEqual(c['grace'], 60)
        self.assertEqual(c['apps'], ['winword', 'excel'])
        self.assertEqual(c['until'], 'shutdown')

    def test_password_length(self):
        with self.assertRaises(ApiError):
            netlock.clean_cfg({'password': '12'})

    def test_agent_msg_has_hash_not_password(self):
        m = netlock.agent_msg(netlock.clean_cfg({'password': 'abcd1'}))
        self.assertNotIn('abcd1', str(m))
        self.assertEqual(m['hash'], hashlib.sha256((m['salt'] + 'abcd1').encode()).hexdigest())

    def test_unknown_reason_is_ignored(self):
        netlock.record_event('h', '', '', 0, {'why': 'nonsense'})   # không lỗi, không ghi


if __name__ == '__main__':
    unittest.main()
