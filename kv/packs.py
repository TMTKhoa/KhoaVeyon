# -*- coding: utf-8 -*-
"""Gói danh sách trên GitHub: lấy về và đưa lên bộ danh sách Excel (chặn app, trang cho phép, AI...) dùng chung giữa nhiều trường.

Chỉ GỘP, không ghi đè: dòng nào chưa có thì được thêm, dòng đã có giữ nguyên (và ghi chú của máy này được ưu tiên).
Đọc không cần đăng nhập (kho công khai). Đưa lên cần token GitHub có quyền ghi, lưu ở thư mục người dùng (không nằm trong thư mục chương trình)."""

import base64
import json
import os
import re
import shutil
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

from .excel_lists import LISTS, read_list, VARIANT_SEP, write_list
from .paths import abs_path, CONFIG_PATH, VERSION
from .runtime import ApiError, CFG, CFG_LOCK, log

PK_FILE = os.path.join(os.path.dirname(CONFIG_PATH), 'packs.json')
TOKEN_FILE = os.path.join(os.path.expanduser('~'), '.khoaveyon', 'pack_token')
PK_LOCK = threading.RLock()
NAME_RE = re.compile(r'^[\w .\-]{1,80}\.xlsx$', re.UNICODE)
REPO_RE = re.compile(r'^[A-Za-z0-9_.-]{1,60}/[A-Za-z0-9_.-]{1,100}$')
DIR_RE = re.compile(r'^[A-Za-z0-9_./ -]{0,100}$')
MAX_FILE = 2 * 1024 * 1024


def _cfg():
    d = {}
    try:
        with open(PK_FILE, 'r', encoding='utf-8') as f:
            d = json.load(f)
    except (OSError, ValueError):
        pass
    with CFG_LOCK:
        repo = str(CFG.get('update_repo') or '')
    repo = str(d.get('repo') or repo)
    pdir = str(d.get('dir') if d.get('dir') is not None else 'packs/default').strip('/ ')
    branch = str(d.get('branch') or 'main')
    return {'repo': repo if REPO_RE.match(repo) else '', 'dir': pdir if DIR_RE.match(pdir) and '..' not in pdir else 'packs/default',
            'branch': branch if re.match(r'^[\w./-]{1,60}$', branch) else 'main'}


def _token():
    try:
        with open(TOKEN_FILE, 'r', encoding='utf-8') as f:
            return f.read().strip()
    except OSError:
        return ''


def _http(url, method='GET', body=None, token='', raw=False):
    host = (urllib.parse.urlparse(url).hostname or '').lower()
    if urllib.parse.urlparse(url).scheme != 'https' or host not in ('api.github.com', 'raw.githubusercontent.com'):
        raise ApiError('Địa chỉ không hợp lệ (chỉ chấp nhận GitHub)')
    h = {'User-Agent': 'KhoaVeyon/' + VERSION, 'Accept': 'application/vnd.github+json'}
    if token:
        h['Authorization'] = 'Bearer ' + token
    data = None
    if body is not None:
        data = json.dumps(body).encode('utf-8')
        h['Content-Type'] = 'application/json'
    req = urllib.request.Request(url, data=data, method=method, headers=h)
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            out = r.read(MAX_FILE + 1)
    except urllib.error.HTTPError as e:
        if e.code == 404:
            raise ApiError('Không thấy thư mục hoặc kho trên GitHub (kiểm tra tên kho, thư mục, nhánh)')
        if e.code in (401, 403):
            raise ApiError('GitHub từ chối (token sai/hết hạn/thiếu quyền ghi, hoặc hết lượt gọi): HTTP %d' % e.code)
        raise ApiError('GitHub báo lỗi HTTP %d' % e.code)
    except (urllib.error.URLError, OSError) as e:
        raise ApiError('Không nối được GitHub: %s' % getattr(e, 'reason', e))
    if len(out) > MAX_FILE:
        raise ApiError('Tệp quá lớn')
    return out if raw else json.loads(out.decode('utf-8') or 'null')


def _contents_url(c, name=''):
    p = '/'.join(x for x in (c['dir'], urllib.parse.quote(name)) if x)
    return 'https://api.github.com/repos/%s/contents/%s' % (c['repo'], p)


def _kind_of(name):
    stem = name[:-5].split(VARIANT_SEP)[0]
    for k, m in LISTS.items():
        if os.path.splitext(m['file'])[0] == stem:
            return k
    return None


def _local_dir():
    with CFG_LOCK:
        return abs_path(CFG['list_dir'])


def _local_names():
    try:
        return sorted(n for n in os.listdir(_local_dir()) if NAME_RE.match(n) and _kind_of(n) and not n.startswith('~$'))
    except OSError:
        return []


def _rows_from_bytes(data):
    fd, tmp = tempfile.mkstemp(suffix='.xlsx')
    os.close(fd)
    try:
        with open(tmp, 'wb') as f:
            f.write(data)
        return read_list(tmp)
    except Exception as e:  # noqa
        raise ApiError('Không đọc được tệp Excel từ GitHub: %s' % e)
    finally:
        try:
            os.remove(tmp)
        except OSError:
            pass


def merge_rows(mine, other):
    """Gộp: giữ nguyên các dòng của `mine`, thêm dòng của `other` chưa có (không phân biệt hoa thường). Trả về (dòng mới, số dòng đã thêm)."""
    seen = {a.lower() for a, _ in mine}
    out = list(mine)
    added = 0
    for a, b in other:
        if a.lower() not in seen:
            seen.add(a.lower())
            out.append((a, b))
            added += 1
    return out, added


def _remote_list(c):
    try:
        items = _http(_contents_url(c) + '?ref=' + urllib.parse.quote(c['branch']))
    except ApiError as e:
        if 'Không thấy' in str(e):
            return {}
        raise
    return {i['name']: i for i in (items if isinstance(items, list) else []) if i.get('type') == 'file' and NAME_RE.match(i.get('name', '')) and _kind_of(i['name'])}


def _download(c, name):
    return _http('https://raw.githubusercontent.com/%s/%s/%s' % (c['repo'], urllib.parse.quote(c['branch']), '/'.join(urllib.parse.quote(x) for x in (c['dir'] + '/' + name).strip('/').split('/'))), raw=True)


def api_pack(_q=None):
    c = _cfg()
    return {'cfg': c, 'token': bool(_token()), 'local': _local_names()}


def api_pack_save(b):
    c = {'repo': str(b.get('repo') or '').strip(), 'dir': str(b.get('dir') or '').strip('/ '), 'branch': str(b.get('branch') or 'main').strip()}
    if not REPO_RE.match(c['repo']):
        raise ApiError('Tên kho phải dạng chủ-sở-hữu/tên-kho, ví dụ TMTKhoa/KhoaVeyon')
    if not DIR_RE.match(c['dir']) or '..' in c['dir']:
        raise ApiError('Tên thư mục chỉ gồm chữ, số, dấu gạch và dấu /')
    if not re.match(r'^[\w./-]{1,60}$', c['branch']):
        raise ApiError('Tên nhánh không hợp lệ')
    with PK_LOCK:
        with open(PK_FILE, 'w', encoding='utf-8') as f:
            json.dump(c, f, ensure_ascii=False)
        if 'token' in b:
            t = str(b.get('token') or '').strip()
            if t and not re.match(r'^[A-Za-z0-9_\-]{20,255}$', t):
                raise ApiError('Token không hợp lệ')
            os.makedirs(os.path.dirname(TOKEN_FILE), exist_ok=True)
            if t:
                with open(TOKEN_FILE, 'w', encoding='utf-8') as f:
                    f.write(t)
            else:
                try:
                    os.remove(TOKEN_FILE)
                except OSError:
                    pass
    return api_pack()


def api_pack_check(_b=None):
    """So gói trên GitHub với máy này: mỗi tệp cho biết sẽ thêm bao nhiêu dòng mới khi gộp về, và bao nhiêu dòng của máy này chưa có trên GitHub."""
    c = _cfg()
    if not c['repo']:
        raise ApiError('Chưa nhập tên kho GitHub')
    remote = _remote_list(c)
    out = []
    for name in sorted(set(remote) | set(_local_names())):
        k = _kind_of(name)
        local_path = os.path.join(_local_dir(), name)
        mine = read_list(local_path) if os.path.exists(local_path) else []
        theirs = _rows_from_bytes(_download(c, name)) if name in remote else []
        _, add_here = merge_rows(mine, theirs)
        _, add_there = merge_rows(theirs, mine)
        out.append({'name': name, 'title': LISTS[k]['title'], 'local': os.path.exists(local_path), 'remote': name in remote,
                    'here': len(mine), 'there': len(theirs), 'pull_new': add_here, 'push_new': add_there})
    return {'items': out, 'cfg': c}


def _names(b, allowed):
    names = [str(n) for n in (b.get('names') or []) if str(n) in allowed]
    if not names:
        raise ApiError('Chưa chọn tệp nào')
    return names


def api_pack_pull(b):
    c = _cfg()
    if not c['repo']:
        raise ApiError('Chưa nhập tên kho GitHub')
    remote = _remote_list(c)
    kind = str(b.get('kind') or '')
    if kind:
        if kind not in LISTS:
            raise ApiError('Loại danh sách không hợp lệ')
        b = dict(b, names=[n for n in remote if _kind_of(n) == kind])
        if not b['names']:
            raise ApiError('Trên GitHub chưa có danh sách này (thư mục %s)' % c['dir'])
    names = _names(b, set(remote))
    ld = _local_dir()
    os.makedirs(ld, exist_ok=True)
    bak = os.path.join(os.path.dirname(ld.rstrip('\\/')) or ld, 'lists-cu', time.strftime('%Y%m%d-%H%M%S'))
    res = []
    for name in names:
        k = _kind_of(name)
        path = os.path.join(ld, name)
        theirs = _rows_from_bytes(_download(c, name))
        mine = read_list(path) if os.path.exists(path) else []
        merged, added = merge_rows(mine, theirs)
        if added or not os.path.exists(path):
            if os.path.exists(path):
                os.makedirs(bak, exist_ok=True)
                shutil.copy2(path, os.path.join(bak, name))
            write_list(path, k, merged)
        res.append({'name': name, 'added': added})
    log('Gói GitHub: gộp về %d tệp (%s)' % (len(res), ', '.join('%s +%d' % (r['name'], r['added']) for r in res)), 'ok')
    return {'ok': True, 'results': res, 'backup': bak if os.path.isdir(bak) else ''}


def api_pack_push(b):
    c = _cfg()
    tok = _token()
    if not c['repo']:
        raise ApiError('Chưa nhập tên kho GitHub')
    if not tok:
        raise ApiError('Chưa có token GitHub. Nhập token có quyền ghi vào kho (Contents: Read and write) rồi lưu')
    names = _names(b, set(_local_names()))
    remote = _remote_list(c)
    msg = re.sub(r'[\x00-\x1f]', ' ', str(b.get('message') or 'Cập nhật danh sách từ KhoaVeyon'))[:100]
    res = []
    for name in names:
        k = _kind_of(name)
        mine = read_list(os.path.join(_local_dir(), name))
        theirs = _rows_from_bytes(_download(c, name)) if name in remote else []
        merged, added = merge_rows(theirs, mine)   # gộp vào bản trên GitHub, giữ nguyên dòng của trường khác
        if name in remote and not added:
            res.append({'name': name, 'added': 0})
            continue
        fd, tmp = tempfile.mkstemp(suffix='.xlsx')
        os.close(fd)
        try:
            write_list(tmp, k, merged)
            with open(tmp, 'rb') as f:
                content = f.read()
        finally:
            try:
                os.remove(tmp)
            except OSError:
                pass
        body = {'message': msg, 'content': base64.b64encode(content).decode('ascii'), 'branch': c['branch']}
        if name in remote:
            body['sha'] = remote[name]['sha']
        _http(_contents_url(c, name), 'PUT', body, tok)
        res.append({'name': name, 'added': added})
    log('Gói GitHub: đưa lên %d tệp' % len(res), 'ok')
    return {'ok': True, 'results': res}
