# -*- coding: utf-8 -*-
"""Chế độ thi: máy tắt lúc kết thúc thi được ghi lại và tự gỡ khi bật lại (không cần thao tác tay)."""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_smoke import Base, _py  # noqa: E402

SETUP = '''
import time, tempfile, os, kv.exam as X
X.EXAM_FILE = os.path.join(tempfile.mkdtemp(), "e.json"); X.EXAM_VERIFY_DELAY = 0
c = []
X.job_shot = lambda h, t="": c.append("shot"); X.job_action = lambda k, h: c.append(k + "@" + ",".join(h))
X.job_watch = lambda s, h: c.append("watch-" + s); X.job_announce = lambda *a: c.append("ann-clear" if a[4] else "ann")
X.job_verify = lambda h, f: c.append("verify"); X.job_exam_lock = lambda how, what, h: c.append("lock-%s@%s" % (how, ",".join(h)))
X.SCHOOL["classes"] = {"10A1": {}}
UP = set()
X.tcp_open = lambda h, p, t=1: h in UP
X.job_exam_collect = lambda h, p, s: "/tmp/x"
STEPS = {"usb": True, "shot": False, "blockai": False, "announce": False, "watch": False, "verify": False}
'''


class ExamPending(Base):
    def run_code(self, code):
        r = _py(self.app, SETUP + code)
        self.assertEqual(r.returncode, 0, r.stderr[-1500:])
        return r.stdout.strip()

    def test_offline_host_is_kept_pending_and_undone_when_it_comes_back(self):
        out = self.run_code('''
UP.update(["A", "B"])
X.api_exam_start({"hosts": ["A", "B"], "steps": STEPS}); time.sleep(0.4)
UP.discard("B")                      # B tắt lúc bấm kết thúc
X.api_exam_end(); time.sleep(0.4)
print(X.exam_view()["pending_hosts"]); c.clear()
print(X.exam_retry_pending(), c, X.exam_view()["pending_hosts"])   # B vẫn tắt: chưa gỡ gì
UP.add("B"); c.clear()
print(X.exam_retry_pending(), c, X.exam_view()["pending_hosts"])   # B bật lại: gỡ, hết chờ
''')
        lines = out.splitlines()
        self.assertEqual(lines[0], "['B']")
        self.assertEqual(lines[1], "0 [] ['B']")
        self.assertEqual(lines[2], "1 ['allowall@B', 'lock-off@B'] []")  # allowpage mặc định bật nên cũng gỡ

    def test_start_is_refused_while_a_host_is_still_stuck(self):
        out = self.run_code('''
UP.add("A")
X.api_exam_start({"hosts": ["A"], "steps": STEPS}); time.sleep(0.4)
UP.discard("A"); X.api_exam_end(); time.sleep(0.4)
try:
    X.api_exam_start({"hosts": ["A"], "steps": {"shot": False}}); print("STARTED")
except Exception as e:
    print("REFUSED", "chưa gỡ" in str(e))
''')
        self.assertEqual(out, "REFUSED True")

    def test_retry_with_nothing_pending_is_refused(self):
        out = self.run_code('''
try:
    X.api_exam_retry({}); print("OK")
except Exception as e:
    print("REFUSED", type(e).__name__)
''')
        self.assertEqual(out, "REFUSED ApiError")

    def test_pending_survives_restart(self):
        out = self.run_code('''
UP.add("A")
X.api_exam_start({"hosts": ["A"], "steps": STEPS}); time.sleep(0.4)
UP.discard("A"); X.api_exam_end(); time.sleep(0.4)
X.EXAM["pending"] = []; X.exam_load()
print(X.exam_pending_hosts())
''')
        self.assertEqual(out, "['A']")


if __name__ == '__main__':
    unittest.main()
