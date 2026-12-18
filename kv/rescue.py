# -*- coding: utf-8 -*-
"""Mã cứu hộ cho công tắc khẩn cấp trên máy học sinh (Emergency-Uninstall.bat), dùng được khi máy giáo viên và Agent không hoạt động.

Mã = HMAC-SHA256(khóa Agent, "tên máy|ngày yyyyMMdd|chế độ") lấy 8 chữ số. Mỗi máy một mã, mỗi chế độ một mã, có hiệu lực trong ngày
(máy học sinh chấp nhận cả mã của hôm qua để khỏi lệch ngày quanh nửa đêm). Học sinh không có khóa Agent (chỉ SYSTEM/Admin đọc được
agent.cfg) nên không tự tính được. Chế độ: soft = tắt mọi hạn chế và dừng Agent (giữ lại để bật lại), hard = gỡ hẳn."""

import datetime
import hashlib
import hmac

from .agent import agent_info, agent_token
from .runtime import ApiError, clean_hosts, split_host_port

MODES = ('soft', 'hard')


def rescue_code(token, machine, mode, day=None):
    day = day or datetime.date.today().strftime('%Y%m%d')
    mac = hmac.new(token.encode('ascii'), ('%s|%s|%s' % (str(machine).lower(), day, mode)).encode('utf-8'), hashlib.sha256).digest()
    n = int.from_bytes(mac[:4], 'big') % 100000000
    return '%04d-%04d' % (n // 10000, n % 10000)


def api_rescue_code(b):
    hosts = clean_hosts(b.get('hosts'))
    if not hosts:
        raise ApiError('Chưa có máy nào')
    tok = agent_token()
    rows = []
    for h in hosts:
        info = agent_info(split_host_port(h)[0]) or {}
        name = str(info.get('name') or '').strip()
        if not name:
            rows.append({'host': h, 'name': '', 'error': 'chưa biết tên máy (máy chưa từng gọi về qua Agent)'})
            continue
        rows.append({'host': h, 'name': name, 'soft': rescue_code(tok, name, 'soft'), 'hard': rescue_code(tok, name, 'hard')})
    return {'rows': rows, 'day': datetime.date.today().strftime('%d/%m/%Y')}
