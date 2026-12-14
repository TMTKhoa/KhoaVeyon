// KhoaVeyon - Khóa khi máy học sinh mất mạng (rút dây mạng); giáo viên mở bằng mật khẩu
S.nl = S.nl || null;

async function loadNl() { try { S.nl = await api('/api/netlock', undefined, {quiet: true}); } catch (e) { S.nl = S.nl || {enabled: false, password: '0000', grace: 120, apps: [], until: 'shutdown', log: []}; } if (S.page === 'interact') render(); }

function viewNetlock() {
  if (!S.nl) { loadNl(); return ''; }
  const n = S.nl;
  const opt = (arr, cur) => arr.map(([v, t]) => `<option value="${v}" ${String(cur) === String(v) ? 'selected' : ''}>${t}</option>`).join('');
  const rows = (n.log || []).slice(0, 30).map(r => `<tr><td class="muted">${esc(r.when)}</td><td><b>${esc(r.name || r.host)}</b>${r.no ? ` <span class="muted">máy ${r.no}</span>` : ''}</td><td>${esc(r.reason)}${r.detail ? ` <span class="muted">${esc(r.detail)}</span>` : ''}</td></tr>`).join('');
  return `<section class="card"><h3>🔌 Khóa khi mất mạng</h3>
    <p class="sub">Máy học sinh tự kiểm tra kết nối tới máy giáo viên mỗi 60 giây. Mất mạng quá thời hạn (ví dụ rút dây mạng) thì máy hiện màn hình khóa và ô nhập mật khẩu giáo viên. Nhập đúng mật khẩu thì dùng tiếp ở chế độ ngoại tuyến hạn chế: chỉ chạy ứng dụng trong danh sách; nối sang mạng khác hoặc mở ứng dụng khác thì khóa lại. Mạng trở lại thì tự về bình thường. Chỉ bật sau khi máy đã kết nối được ít nhất một lần kể từ lúc mở máy. Đây là khóa mềm (có thể tắt bằng Task Manager), nên dùng kèm “Khóa toàn bộ” khi cần chắc chắn.</p>
    <div style="display:grid;gap:8px">
      <label class="switch"><input type="checkbox" id="nlOn" ${n.enabled ? 'checked' : ''}><span class="tr"></span><span>Bật khóa khi mất mạng (cả lớp; tắt khi mạng trường có sự cố để khỏi khóa hàng loạt)</span></label>
      <div class="row" style="flex-wrap:wrap;gap:12px">
        <label class="muted">Mật khẩu giáo viên <input type="text" id="nlPw" value="${esc(n.password)}" maxlength="20" style="width:120px"></label>
        <label class="muted">Khóa sau <select id="nlGrace" class="xsel">${opt([[60, '1 phút'], [120, '2 phút'], [180, '3 phút'], [300, '5 phút']], n.grace)}</select> mất mạng</label>
        <label class="muted">Sau khi mở khóa, giữ chế độ hạn chế <select id="nlUntil" class="xsel">${opt([['shutdown', 'đến khi tắt máy'], ['lesson', 'hết tiết này'], ['day', 'hết ngày']], n.until)}</select></label></div>
      <label class="muted">Ứng dụng được dùng khi ngoại tuyến (tên tiến trình, cách nhau dấu phẩy)<input type="text" id="nlApps" value="${esc((n.apps || []).join(', '))}" style="width:100%;box-sizing:border-box"></label>
      <div class="row"><button class="btn primary" data-nl="save">💾 Lưu và gửi xuống máy học sinh</button><span class="muted">Máy tắt lúc gửi sẽ chưa nhận; gửi lại khi máy mở.</span></div></div>
    ${rows ? `<h4 style="margin:14px 0 4px">Nhật ký gần đây</h4><table class="tbl"><tbody>${rows}</tbody></table>` : ''}</section>`;
}

document.addEventListener('click', async e => {
  const el = e.target.closest('[data-nl]'); if (!el) return;
  e.preventDefault();
  try {
    const body = {enabled: $('#nlOn').checked, password: $('#nlPw').value.trim(), grace: +$('#nlGrace').value, until: $('#nlUntil').value,
      apps: $('#nlApps').value.split(',').map(x => x.trim()).filter(Boolean), hosts: S.hosts.slice()};
    const r = await api('/api/netlock_save', body);
    S.nl = Object.assign(S.nl || {}, r); if (S.hosts.length) openLog(); toast('Đã lưu, gửi tới ' + r.sent + ' máy', 'ok'); render();
  } catch (err) { toast(err.message, 'err'); }
});
setInterval(() => { if (S.page === 'interact' && S.nl) loadNl(); }, 30000);
