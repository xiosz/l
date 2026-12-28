// SPDX-License-Identifier: GPL-3.0-only
// 直播间网页里跑的脚本，照抖多原样

enum DYLiveScripts {
    /// 截网页收到的弹幕原始数据（WebSocket 帧、im/fetch 回包）
    static let hook = #"""
    (() => {
      if (window.__ddImHook) return; window.__ddImHook = 1;
      const H = () => window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.ddLiveIM;
      const b64 = u => { let s = ''; for (let i = 0; i < u.length; i += 0x8000) s += String.fromCharCode.apply(null, u.subarray(i, i + 0x8000)); return btoa(s); };
      const post = (k, buf) => { try { const h = H(); if (h && buf && buf.byteLength) h.postMessage({ k, b: b64(new Uint8Array(buf)) }); } catch (e) {} };
      const isIM = u => /webcast\/im\/(push|fetch)/.test(String(u || ''));
      const native = (fn, orig) => { try { Object.defineProperty(fn, 'toString', { value: () => Function.prototype.toString.call(orig) }); } catch (e) {} return fn; };
      try {
        const WS = window.WebSocket;
        const Hooked = native(function (url, protocols) {
          const ws = protocols === undefined ? new WS(url) : new WS(url, protocols);
          if (isIM(url)) {
            try { const h = H(); if (h) h.postMessage({ k: 'open' }); } catch (e) {}
            ws.addEventListener('message', ev => {
              const d = ev.data;
              if (d instanceof ArrayBuffer) post('ws', d);
              else if (d && typeof d.arrayBuffer === 'function') d.arrayBuffer().then(b => post('ws', b)).catch(() => {});
            });
          }
          return ws;
        }, WS);
        Hooked.prototype = WS.prototype;
        for (const k of ['CONNECTING', 'OPEN', 'CLOSING', 'CLOSED']) Hooked[k] = WS[k];
        window.WebSocket = Hooked;
      } catch (e) {}
      try {
        const f = window.fetch;
        window.fetch = native(function (input) {
          const p = f.apply(this, arguments);
          try {
            const u = input && input.url ? input.url : input;
            if (/webcast\/im\/fetch/.test(String(u))) p.then(r => r.clone().arrayBuffer()).then(b => post('fetch', b)).catch(() => {});
          } catch (e) {}
          return p;
        }, f);
      } catch (e) {}
      try {
        const P = XMLHttpRequest.prototype, open = P.open, send = P.send;
        P.open = native(function (m, u) { this.__ddIm = /webcast\/im\/fetch/.test(String(u)); return open.apply(this, arguments); }, open);
        P.send = native(function () {
          if (this.__ddIm) this.addEventListener('load', () => { try { if (this.response instanceof ArrayBuffer) post('fetch', this.response); } catch (e) {} });
          return send.apply(this, arguments);
        }, send);
      } catch (e) {}
    })();
    """#

    /// 在官方编辑器里提交发言，等平台确认，不重试
    static let send = #"""
    return await (async () => {
      const box = document.querySelector('[data-e2e="live-chatting"] [contenteditable="true"], textarea, [contenteditable="true"]');
      // 失败时把页面上的限制提示一起带回去：登录墙 / 禁言 / 需要验证，光看状态码分不清
      const hint = () => {
        const t = (document.body && document.body.innerText) || '';
        const m = t.match(/(?:需先登录|请先登录|登录后(?:才能|即可)发言|已被?禁言|评论(?:已)?关闭|完成验证|安全验证|验证码)[^\n]{0,10}/);
        return m ? m[0] : null;
      };
      const fail = (state, message) => JSON.stringify({ state, message, hint: hint() });
      if (!box) return fail('loading', '评论区连接中，请等待输入框加载完成');
      if (box.disabled || box.readOnly || box.getAttribute('aria-disabled') === 'true') return fail('disabled', '直播间暂不能发言，请查看官网限制提示');
      if (window.__ddLiveSending) return fail('busy', '上一条直播发言仍在确认中，请勿重复提交');
      window.__ddLiveSending = true;
      let resolveAck, finished = false;
      const ack = new Promise(resolve => { resolveAck = resolve; });
      const finish = result => { if (!finished) { finished = true; resolveAck(result); } };
      const isChat = url => { try { return new URL(url, location.href).pathname.replace(/\/$/, '') === '/webcast/room/chat'; } catch { return false; } };
      const capture = (url, http, body) => {
        if (!isChat(url)) return;
        let d; try { d = JSON.parse(body); } catch { return; }
        const data = d.data || {}, messageID = data.msg_id_str || data.msg_id || data.id;
        if (http === 200 && d.status_code === 0 && messageID) {
          finish({ state: 'sent', code: 0, messageID: String(messageID) });
        } else if (typeof d.status_code === 'number' && d.status_code !== 0) {
          finish({ state: 'rejected', code: d.status_code, message: data.prompts || data.message || d.status_msg || '直播平台拒绝了发言' });
        }
      };
      const oldSend = XMLHttpRequest.prototype.send, oldFetch = window.fetch;
      function observeSend(...args) {
        this.addEventListener('load', () => { try { capture(this.responseURL, this.status, this.responseText); } catch {} }, { once: true });
        return oldSend.apply(this, args);
      }
      async function observeFetch(...args) {
        const r = await oldFetch.apply(this, args);
        if (isChat(r.url)) { try { capture(r.url, r.status, await r.clone().text()); } catch {} }
        return r;
      }
      XMLHttpRequest.prototype.send = observeSend;
      window.fetch = observeFetch;
      const timer = setTimeout(() => finish({ state: 'unconfirmed', message: '未收到直播平台确认，请先查看聊天记录，勿连续重发' }), 10000);
      try {
        box.focus();
        if (box.tagName === 'TEXTAREA') {
          Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value').set.call(box, text);
          box.dispatchEvent(new InputEvent('input', { bubbles: true, data: text, inputType: 'insertText' }));
          box.dispatchEvent(new Event('change', { bubbles: true }));
        } else {
          // Slate/EditorKit 必须走原生编辑事务；修改 innerText 不会同步官网编辑器模型。
          const range = document.createRange(); range.selectNodeContents(box);
          const selection = getSelection(); selection.removeAllRanges(); selection.addRange(range);
          if (!document.execCommand('insertText', false, text)) return fail('compose-error', '官网编辑器未接受输入，内容已保留');
        }
        await new Promise(resolve => setTimeout(resolve, 300));
        const actual = (box.tagName === 'TEXTAREA' ? box.value : box.innerText) || '';
        // [表情] 代码官网编辑器可能换成图片节点（innerText 里就没有了）：比的时候两边都去掉表情代码
        const plain = s => s.replace(/\u200b/g, '').replace(/\[[^\[\]]{1,12}\]/g, '').replace(/\s+/g, '');
        if (plain(actual) !== plain(text)) return fail('compose-error', '官网输入内容未同步，已取消提交');
        const button = [...document.querySelectorAll('[class*="send"], button')].find(b => /发送/.test(b.innerText || '') || /send-btn|sendBtn|send_btn/i.test(String(b.className)));
        if (button && box.getAttribute('data-slate-editor') !== 'true') {
          if (button.disabled || button.getAttribute('aria-disabled') === 'true') return fail('disabled', '直播间暂不能发言，请查看官网限制提示');
          button.click();
        } else {
          // 已在真实官网验证：该编辑器无发送按钮，Enter 会走官网签名与业务请求。
          for (const type of ['keydown', 'keypress', 'keyup']) box.dispatchEvent(new KeyboardEvent(type, { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, charCode: 13, bubbles: true, cancelable: true, composed: true }));
        }
        return JSON.stringify(await ack);
      } finally {
        clearTimeout(timer);
        if (XMLHttpRequest.prototype.send === observeSend) XMLHttpRequest.prototype.send = oldSend;
        if (window.fetch === observeFetch) window.fetch = oldFetch;
        window.__ddLiveSending = false;
      }
    })();
    """#

    /// 点官方的点赞层，等平台回包
    static let like = #"""
    const layer = document.querySelector('#LikeLayout > div');
    if (!layer) return JSON.stringify({ state: 'no-layer' });
    const text = (document.body && document.body.innerText) || '';
    if (/登录后即可点赞|需先登录/.test(text)) return JSON.stringify({ state: 'login' });
    if (!window.__ddLikeHook) {
      window.__ddLikeHook = true; window.__ddLikeLog = [];
      const rec = (status, body) => { let code = -1; try { code = JSON.parse(body).status_code } catch (e) {} window.__ddLikeLog.push({ status, code }); };
      const open = XMLHttpRequest.prototype.open, send = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function (m, u) { this.__ddLike = /\/webcast\/room\/like\//.test(String(u)); return open.apply(this, arguments); };
      XMLHttpRequest.prototype.send = function () {
        if (this.__ddLike) this.addEventListener('loadend', () => { let b = ''; try { b = this.responseType === '' || this.responseType === 'text' ? this.responseText : '' } catch (e) {} rec(this.status, b); });
        return send.apply(this, arguments);
      };
      const f = window.fetch;
      window.fetch = function (u, i) {
        const p = f.apply(this, arguments);
        if (/\/webcast\/room\/like\//.test(String(u && u.url || u))) p.then(r => r.clone().text().then(b => rec(r.status, b))).catch(() => rec(-1, ''));
        return p;
      };
    }
    const start = window.__ddLikeLog.length;
    const r = layer.getBoundingClientRect();
    const click = () => layer.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, button: 0,
      clientX: r.x + r.width * (0.35 + Math.random() * 0.3), clientY: r.y + r.height * (0.35 + Math.random() * 0.3) }));
    const sleep = ms => new Promise(z => setTimeout(z, ms));
    click();
    for (let i = 0; i < count; i++) { await sleep(110 + Math.floor(Math.random() * 60)); click(); }
    for (let i = 0; i < 30 && window.__ddLikeLog.length === start; i++) await sleep(100);
    await sleep(300);
    const got = window.__ddLikeLog.slice(start);
    if (/登录后即可点赞/.test((document.body && document.body.innerText) || '')) return JSON.stringify({ state: 'login', req: got.length });
    if (!got.length) return JSON.stringify({ state: 'unconfirmed', req: 0 });
    const ok = got.every(x => x.status === 200 && (x.code === 0 || x.code === -1));
    return JSON.stringify({ state: ok ? 'liked' : 'rejected', req: got.length, codes: got.map(x => x.status + ':' + x.code).join(',') });
    """#

    /// 输入框状态：可用 / 要登录 / 被限制
    static let composer = #"""
    (() => {
      const box = document.querySelector('[data-e2e="live-chatting"] [contenteditable="true"], textarea, [contenteditable="true"]');
      if (box && !box.disabled && !box.readOnly && box.getAttribute('aria-disabled') !== 'true') return { ready: true };
      const text = (document.body && document.body.innerText) || '';
      if (/需先登录|请先登录|登录后(?:才能|即可)/.test(text)) return { ready: false, wall: 'login' };
      const limit = text.match(/(?:已被?禁言|评论(?:已)?关闭|无法发言|发言已关闭)[^\n]{0,12}/);
      if (limit) return { ready: false, wall: 'limited', note: limit[0] };
      return { ready: false };
    })()
    """#

    /// 截不到原始数据时，退回读页面上的聊天文字
    static let lines = #"""
    (() => {
      const items = [...document.querySelectorAll('[class*="chatroom___item"]')].filter(e => !e.parentElement.closest('[class*="chatroom___item"]'));
      const out = [];
      for (const it of items) {
        if (it.dataset.dd) continue;
        it.dataset.dd = '1';
        const t = (it.innerText || '').replace(/\s+/g, ' ').trim();
        if (!t || t.length > 120) continue;
        // 进场 / 点赞 / 关注这类系统消息：「xxx 来了」整句保留
        const i = t.search(/[：:]/);
        if (i > 0 && i < 24) out.push([t.slice(0, i).replace(/^.*?(\S+)$/, '$1').trim(), t.slice(i + 1).trim()]);
        else out.push(['', t]);
      }
      return out.slice(-30);
    })()
    """#
}
