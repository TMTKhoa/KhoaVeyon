# -*- coding: utf-8 -*-
import os
import unittest
from unittest import mock

from kv import uninstall
from kv.runtime import ApiError

BAT = os.path.join(os.path.dirname(__file__), '..', 'payload', 'KhoaVeyonServices.bat')


class UninstallTests(unittest.TestCase):
    def test_cmd_detached_and_purge(self):
        self.assertIn('-uninstall -bg', uninstall.uninstall_cmd(r'C:\cmd\K.bat'))
        self.assertNotIn('-purge', uninstall.uninstall_cmd(r'C:\cmd\K.bat'))
        self.assertTrue(uninstall.uninstall_cmd(r'C:\cmd\K.bat', True).endswith('-purge <nul'))

    def test_no_hosts_rejected(self):
        with self.assertRaises(ApiError):
            uninstall.api_uninstall({'hosts': []})

    def test_failed_send_is_reported(self):
        with mock.patch.object(uninstall, 'remote_run_wait', return_value=(False, 'lỗi')):
            self.assertEqual(uninstall.uninstall_one('h', r'C:\cmd\K.bat'), (False, 'lỗi'))

    def test_bat_removes_everything_it_installs(self):
        t = open(BAT, encoding='utf-8').read()
        a = t.index(':UNINSTALL')
        body = t[a:t.index('\n:LOGEVENT', a)]
        for need in ('KhoaVeyonLogon', 'KhoaVeyonWatch', 'KhoaVeyonBlock', 'KhoaVeyonAutoLog', 'LocalAccountTokenFilterPolicy',
                     'KhoaVeyonStudent.ps1', 'vcfg', 'INCOMPLETE', '-purge', '-bg'):
            self.assertIn(need, body)
        self.assertEqual(body.count('sc delete KhoaVeyonAutoLog'), 1)

    def test_rescue_code_per_machine_mode_and_day(self):
        from kv.rescue import rescue_code
        t = 'ab' * 32
        a = rescue_code(t, 'PC-01', 'soft', '20261218')
        self.assertEqual(a, rescue_code(t, 'pc-01', 'soft', '20261218'))     # không phân biệt hoa thường tên máy
        self.assertRegex(a, r'^\d{4}-\d{4}$')
        for other in (rescue_code(t, 'PC-02', 'soft', '20261218'), rescue_code(t, 'PC-01', 'hard', '20261218'),
                      rescue_code(t, 'PC-01', 'soft', '20261219'), rescue_code('cd' * 32, 'PC-01', 'soft', '20261218')):
            self.assertNotEqual(a, other)

    def test_emergency_bat_checks_code_and_has_modes(self):
        t = open(os.path.join(os.path.dirname(BAT), 'Emergency-Uninstall.bat'), encoding='utf-8').read()
        for need in ('HMACSHA256', 'soft', 'hard', 'resume', ':CODEOK', 'GEQ 5'):
            self.assertIn(need, t)

    def test_uninstalled_hosts_are_skipped(self):
        with mock.patch.object(uninstall, 'save_config'):
            uninstall.mark_uninstalled('10.0.0.9')
            self.assertEqual(uninstall.skip_uninstalled(['10.0.0.9', '10.0.0.8']), ['10.0.0.8'])
            uninstall.mark_uninstalled('10.0.0.9', False)
            self.assertEqual(uninstall.skip_uninstalled(['10.0.0.9']), ['10.0.0.9'])

    def test_offline_machine_is_not_reported_uninstalled(self):
        with mock.patch.object(uninstall, 'use_agent', return_value=True), mock.patch.object(uninstall, 'agent_online', return_value=False):
            ok, msg = uninstall.uninstall_one('10.0.0.5', r'C:\cmd\K.bat')
        self.assertFalse(ok)


if __name__ == '__main__':
    unittest.main()
