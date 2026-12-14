# -*- coding: utf-8 -*-
"""Khóa khi máy học sinh mất mạng (rút dây mạng, mất kết nối tới máy giáo viên).

Máy học sinh tự kiểm tra (Agent, mỗi 60 giây); mất mạng quá thời hạn thì hiện màn hình khóa có ô mật khẩu giáo viên.
Nhập đúng mật khẩu thì vào "chế độ ngoại tuyến hạn chế": chỉ chạy các ứng dụng trong danh sách (Word, Excel...), nối sang mạng khác
(Wi-Fi, điện thoại phát mạng) hoặc mở ứng dụng ngoài danh sách thì khóa lại. Mật khẩu chỉ lưu dạng băm SHA-256 + muối trên máy học sinh."""

import hashlib
import json
import os
import re
import secrets
import threading
import time

from .paths import CONFIG_PATH
from .runtime import ApiError, clean_hosts, log, start_job

NL_FILE = os.path.join(os.path.dirname(CONFIG_PATH), 'netlock.json')
NL_LOG = os.path.join(os.path.dirname(CONFIG_PATH), 'netlock-log.jsonl')
NL_LOCK = threading.RLock()
DEFAULT_APPS = ['winword', 'excel', 'powerpnt', 'notepad', 'calc', 'mspaint', 'explorer']
DEFAULT = {'enabled': False, 'password': '0000', 'grace': 120, 'apps': DEFAULT_APPS, 'until': 'shutdown'}
UNTIL = ('shutdown', 'lesson', 'day')
APP_RE = re.compile(r'^[a-z0-9._ -]{1,40}$')
REASONS = {'offline': 'Mất kết nối mạng', 'other_net': 'Nối sang mạng khác', 'bad_app': 'Mở ứng dụng ngoài danh sách',
           'unlock': 'Giáo viên nhập mật khẩu mở khóa', 'back': 'Mạng trở lại bình thường', 'wrongpw': 'Nhập sai mật khẩu nhiều lần'}


def clean_cfg(d):
    d = d if isinstance(d, dict) else {}
    pw = str(d.get('password') if d.get('password') is not None else '0000').strip()
    if not (4 <= len(pw) <= 20) or re.search(r'[\x00-\x1f]', pw):
        raise ApiError('Mật khẩu từ 4 đến 20 ký tự')
    try:
        grace = max(60, min(900, int(d.get('grace', 120))))
    except (TypeError, ValueError):
        grace = 120
    apps = []
    for a in d.get('apps') or []:
        a = re.sub(r'\.exe$', '', str(a).strip().lower())
        if APP_RE.match(a) and a not in apps:
            apps.append(a)
    until = d.get('until') if d.get('until') in UNTIL else 'shutdown'
    return {'enabled': bool(d.get('enabled')), 'password': pw, 'grace': grace, 'apps': apps[:40], 'until': until}


def nl_load():
    try:
        with open(NL_FILE, 'r', encoding='utf-8') as f:
            return clean_cfg(json.load(f))
    except (OSError, ValueError):
        return dict(DEFAULT, apps=list(DEFAULT_APPS))


def agent_msg(c):
    """Tin cấu hình gửi xuống máy học sinh: chỉ có muối và băm, không có mật khẩu rõ."""
    salt = secrets.token_hex(8)
    return {'type': 'netlock', 'on': c['enabled'], 'salt': salt, 'hash': hashlib.sha256((salt + c['password']).encode('utf-8')).hexdigest(),
            'grace': c['grace'], 'apps': c['apps'], 'until': c['until']}


def recent_log(n=100):
    try:
        with open(NL_LOG, 'r', encoding='utf-8') as f:
            lines = f.readlines()[-n:]
    except OSError:
        return []
    out = []
    for ln in reversed(lines):
        try:
            out.append(json.loads(ln))
        except ValueError:
            pass
    return out


def api_netlock(_q=None):
    with NL_LOCK:
        c = nl_load()
    c['log'] = recent_log()
    return c


def api_netlock_save(b):
    c = clean_cfg(b)
    with NL_LOCK:
        try:
            with open(NL_FILE, 'w', encoding='utf-8') as f:
                json.dump(c, f, ensure_ascii=False)
        except OSError as e:
            raise ApiError('Không lưu được cấu hình: %s' % e)
    hosts = clean_hosts(b.get('hosts')) if b.get('hosts') else []
    if hosts:
        from .student import send_message
        start_job(send_message, hosts, agent_msg(c))
    return dict(c, sent=len(hosts))


def record_event(host, name, cls, no, ev):
    """Máy học sinh báo một sự kiện (khóa, mở khóa, vi phạm...). Ghi vào nhật ký bên giáo viên, có cả lý do."""
    why = str(ev.get('why') or '')
    if why not in REASONS:
        return
    rec = {'ts': time.time(), 'when': time.strftime('%Y-%m-%d %H:%M:%S', time.localtime(ev.get('at') if isinstance(ev.get('at'), (int, float)) and ev.get('at') > 1e9 else time.time())),
           'host': host, 'name': name, 'cls': cls, 'no': no, 'why': why, 'reason': REASONS[why], 'detail': re.sub(r'[\x00-\x1f]', ' ', str(ev.get('detail') or ''))[:120]}
    with NL_LOCK:
        try:
            with open(NL_LOG, 'a', encoding='utf-8') as f:
                f.write(json.dumps(rec, ensure_ascii=False) + '\n')
        except OSError:
            pass
    if why in ('offline', 'other_net', 'bad_app', 'wrongpw'):
        log('🔌 %s (máy %s): %s %s' % (name or host, no or host, rec['reason'], rec['detail']), 'warn')
