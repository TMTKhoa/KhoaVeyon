// KhoaVeyon - Gói danh sách trên GitHub: gộp về hoặc đưa lên (chỉ gộp, không ghi đè)
S.pk = S.pk || null;

async function loadPk() {
  try { S.pk = Object.assign(await api('/api/pack', undefined, {quiet: true}), {items: (S.pk && S.pk.items) || null, sel: (S.pk && S.pk.sel) || {}}); }
  catch (e) { S.pk = S.pk || {cfg: {repo: '', dir: 'packs/default', branch: 'main'}, token: false, local: [], items: null, sel: {}}; }
  if (S.page === 'settings') render();
}

function packsCard() {
  if (!S.pk) { loadPk(); return ''; }
  const p = S.pk, c = p.cfg;
  const rows = (p.items || []).map(i => `<tr><td style="width:28px"><input type="checkbox" data-pkn="${esc(i.name)}" ${p.sel[i.name] !== false ? 'checked' : ''}></td>
    <td><b>${esc(i.name)}</b> <span class="muted">${esc(i.title)}</span></td>
    <td class="muted">Máy này ${i.here} dòng · GitHub ${i.remote ? i.there + ' dòng' : 'chưa có'}</td>
    <td>${i.remote ? (i.pull_new ? `<span class="badge ok">+${i.pull_new} sẽ thêm vào máy này</span>` : '<span class="muted">đã đủ</span>') : ''}
      ${i.local && i.push_new ? `<span class="badge warn">+${i.push_new} chưa lên GitHub</span>` : ''}</td></tr>`).join('');
  return `<section class="card"><h3>☁️ Gói danh sách trên GitHub <span class="badge">chỉ gộp</span></h3>
    <p class="sub">Dùng chung bộ danh sách (trang cho phép, chặn ứng dụng, chặn AI...) giữa nhiều trường. Lấy về chỉ <b>thêm</b> các dòng máy này chưa có, không xóa hay ghi đè dòng nào; bản cũ được sao lưu vào thư mục lists-cu. Đưa lên cũng chỉ gộp vào bản trên GitHub nên không mất dòng của trường khác. Kho công khai: ai cũng thấy nội dung. Sau khi lấy về, bấm gửi danh sách xuống máy học sinh như thường lệ.</p>
    <div class="formgrid">
      <div><label class="field">Kho GitHub</label><input type="text" id="pkRepo" value="${esc(c.repo)}" placeholder="chủ-sở-hữu/tên-kho"></div>
      <div><label class="field">Thư mục trong kho</label><input type="text" id="pkDir" value="${esc(c.dir)}" placeholder="packs/truongA"></div>
      <div><label class="field">Nhánh</label><input type="text" id="pkBranch" value="${esc(c.branch)}"></div>
      <div><label class="field">Token GitHub (chỉ cần khi đưa lên) ${p.token ? '<span class="badge ok">đã lưu</span>' : ''}</label><input type="password" id="pkTok" placeholder="${p.token ? 'để trống nếu giữ token cũ' : 'github_pat_...'}" autocomplete="off"></div></div>
    <div class="row" style="margin-top:10px;flex-wrap:wrap"><button class="btn" data-pk="save">💾 Lưu cấu hình</button><button class="btn primary" data-pk="check">🔍 Kiểm tra gói</button>
      ${p.token ? '<button class="btn ghost" data-pk="rmtok">Xóa token</button>' : ''}</div>
    ${p.items ? `<table class="tbl" style="margin-top:12px"><tbody>${rows || '<tr><td class="muted">Chưa có tệp nào</td></tr>'}</tbody></table>
      <div class="row" style="margin-top:10px"><button class="btn primary" data-pk="pull">⬇ Gộp về máy này</button><button class="btn ghost" data-pk="push" ${p.token ? '' : 'disabled title="Cần token"'}>⬆ Gộp lên GitHub</button></div>` : ''}</section>`;
}

function pkSel() { return [...document.querySelectorAll('[data-pkn]')].filter(x => x.checked).map(x => x.dataset.pkn); }

document.addEventListener('change', e => { const n = e.target.dataset && e.target.dataset.pkn; if (n && S.pk) S.pk.sel[n] = e.target.checked; });
document.addEventListener('click', async e => {
  const el = e.target.closest('[data-pk]'); if (!el) return;
  e.preventDefault();
  const v = el.dataset.pk;
  const cfg = () => ({repo: $('#pkRepo').value.trim(), dir: $('#pkDir').value.trim(), branch: $('#pkBranch').value.trim() || 'main'});
  try {
    if (v === 'save' || v === 'check') {
      const body = cfg(), t = $('#pkTok').value.trim(); if (t) body.token = t;
      const r = await api('/api/pack_save', body); S.pk = Object.assign(S.pk, r, {items: v === 'check' ? null : S.pk.items});
      if (v === 'save') { toast('Đã lưu cấu hình', 'ok'); render(); return; }
      const k = await api('/api/pack_check', {}); S.pk.items = k.items; S.pk.sel = {}; render();
    } else if (v === 'rmtok') { S.pk = Object.assign(S.pk, await api('/api/pack_save', Object.assign(cfg(), {token: ''}))); render(); toast('Đã xóa token', 'ok'); }
    else if (v === 'pull') {
      const names = pkSel(); if (!names.length) { toast('Chưa chọn tệp nào', 'warn'); return; }
      const r = await api('/api/pack_pull', {names});
      toast('Đã gộp về: ' + r.results.map(x => x.name.replace(/\.xlsx$/, '') + ' +' + x.added).join(', '), 'ok');
      const k = await api('/api/pack_check', {}); S.pk.items = k.items; render();
    } else if (v === 'push') {
      const names = pkSel(); if (!names.length) { toast('Chưa chọn tệp nào', 'warn'); return; }
      if (!await modal({title: 'Đưa lên GitHub?', ok: 'Đưa lên', html: 'Gộp ' + names.length + ' tệp vào kho công khai. Ai cũng xem được nội dung. Chỉ thêm dòng mới, không xóa dòng trên GitHub.'})) return;
      const r = await api('/api/pack_push', {names});
      toast('Đã đưa lên: ' + r.results.map(x => x.name.replace(/\.xlsx$/, '') + ' +' + x.added).join(', '), 'ok');
      const k = await api('/api/pack_check', {}); S.pk.items = k.items; render();
    }
  } catch (err) { toast(err.message, 'err'); }
});
