# -*- coding: utf-8 -*-
"""Gỡ KhoaVeyon khỏi máy học sinh từ máy giáo viên: gỡ hạn chế, dịch vụ, tác vụ, quy tắc tường lửa, tệp trợ lý, khóa Agent.
Veyon không bị gỡ. Sau khi gỡ, máy giáo viên không điều khiển máy đó nữa và các việc tự động (cập nhật, lịch) bỏ qua máy đó
cho đến khi bấm cài lại dịch vụ."""

import time

from .agent import agent_online
from .config import save_config
from .remote import remote_run_wait, use_agent
from .runtime import ApiError, CFG, CFG_LOCK, clean_hosts, log, pool_run, split_host_port, start_job

# Lệnh áp theo từng tài khoản (ghi vào registry của người đang đăng nhập): phải chạy trong phiên của học sinh,
# nếu chạy bằng SYSTEM thì chỉ sửa registry của SYSTEM và hạn chế vẫn còn.
USER_UNDO = ('unlock', 'unmute', 'lockrun-stop', 'lockall-stop', 'lockapp-stop')


def uninstalled_hosts():
    with CFG_LOCK:
        return set(CFG.get('uninstalled') or [])


def mark_uninstalled(host, on=True):
    with CFG_LOCK:
        cur = [h for h in (CFG.get('uninstalled') or []) if h != host]
        if on:
            cur.append(host)
        CFG['uninstalled'] = cur
        try:
            save_config(CFG)
        except Exception:  # noqa
            pass


def skip_uninstalled(hosts):
    """Bỏ các máy đã gỡ khỏi việc tự động; chỉ nút cài lại dịch vụ do người dùng bấm mới đưa chúng trở lại."""
    gone = uninstalled_hosts()
    return [h for h in hosts if h not in gone]


def uninstall_cmd(script_path, purge=False):
    return 'cmd.exe /c "%s" -uninstall -bg%s <nul' % (script_path, ' -purge' if purge else '')


def user_undo_cmd(script_path, mode):
    return 'cmd.exe /c "%s" -%s <nul' % (script_path, mode)


def uninstall_one(host, script_path, purge=False):
    """Trả về (ok, mô tả). Máy không trả lời Agent từ đầu thì không gửi gì (tránh báo gỡ thành công giả)."""
    hh = split_host_port(host)[0]
    agent = use_agent(host)
    if agent and not agent_online(hh):
        return False, 'máy đang tắt hoặc Agent không trả lời: bật máy rồi gỡ lại'
    failed = []
    for m in USER_UNDO:   # trong phiên học sinh; không có ai đăng nhập thì bỏ qua
        ok, _ = remote_run_wait(host, user_undo_cmd(script_path, m), 40, interactive=True)
        if not ok:
            failed.append(m)
    ok, msg = remote_run_wait(host, uninstall_cmd(script_path, purge), 60)
    if not ok:
        return False, msg
    note = ' (chưa gỡ được trong phiên học sinh: %s; có thể chưa ai đăng nhập)' % ', '.join(failed) if failed else ''
    if not agent:
        mark_uninstalled(host)
        return True, 'đã gửi lệnh gỡ, kiểm tra C:\\cmd\\KhoaVeyonUninstall.log trên máy đó' + note
    end = time.time() + 90
    while time.time() < end:
        time.sleep(3)
        if not agent_online(hh):
            mark_uninstalled(host)
            return True, 'đã gỡ (dịch vụ Agent không còn trả lời)' + note
    return False, 'đã gửi lệnh nhưng dịch vụ Agent vẫn còn trả lời: xem C:\\cmd\\KhoaVeyonUninstall.log trên máy đó'


def job_uninstall(hosts, purge):
    with CFG_LOCK:
        script = CFG.get('script_path') or r'C:\cmd\KhoaVeyonServices.bat'
    log('=== Gỡ KhoaVeyon khỏi %d máy%s ===' % (len(hosts), ' (xóa cả nhật ký và ảnh bằng chứng)' if purge else ''), 'head')
    pool_run(lambda h: uninstall_one(h, script, purge), hosts, 'Gỡ KhoaVeyon')


def api_uninstall(b):
    hosts = clean_hosts(b.get('hosts'))
    if not hosts:
        raise ApiError('Chưa có máy nào')
    start_job(job_uninstall, hosts, bool(b.get('purge')))
    return {'ok': True}
