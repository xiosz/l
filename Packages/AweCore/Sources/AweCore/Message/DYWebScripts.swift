// SPDX-License-Identifier: GPL-3.0-only
// 官方网页里用到的脚本，原样取自 DouDuo。界面不认识这些，只有 DYChatPage 和 DYSharePage 用。
import Foundation

enum DYWebScripts {
    /// 找出网页自己已经加载的私信模块；形状对不上就返回空，不猜
    static let officialRuntime = #"""
    (() => {
      if (window.__ddOfficialIM) return;
      let runtime;
      window.__ddOfficialIM = () => {
        try {
          if (!runtime) {
            const chunks = window.webpackChunkdouyin_web;
            if (!Array.isArray(chunks)) return null;
            chunks.push([['dd-forward-' + Date.now()], {}, loader => { runtime = loader; }]);
          }
          if (!runtime?.m) return null;
          const modules = Object.entries(runtime.m);
          const adapterModules = modules.filter(([, factory]) => {
            const source = String(factory);
            return source.includes('"getConversationByIdWithOnlineAsync"') && source.includes('"sendMessage"') && source.includes('"openConversation"');
          });
          if (adapterModules.length !== 1) return null;
          const adapter = Object.values(runtime(adapterModules[0][0])).find(value =>
            typeof value?.sendMessage === 'function' && typeof value?.openConversation === 'function' &&
            typeof value?.getConversationByIdWithOnlineAsync === 'function');
          if (!adapter) return null;
          const builderModules = modules.filter(([, factory]) => {
            const source = String(factory);
            return source.includes('mention_users') && source.includes('textExtra') && source.includes('AWEME_TEXT') && source.includes('referenceHint');
          });
          const builders = builderModules.flatMap(([id]) => Object.values(runtime(id))).filter(value =>
            typeof value === 'function' && String(value).includes('mention_users') && String(value).includes('textExtra') && String(value).includes('AWEME_TEXT'));
          return {adapter, buildText: builders.length === 1 ? builders[0] : null};
        } catch (_) { return null; }
      };
    })();
    """#

    /// 官方输入框的读写。只改编辑器自己的内容模型，不拼消息包
    static let editorHelpers = #"""
    const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
    const props = e => e && e[Object.keys(e).find(k => k.startsWith('__reactProps'))];
    const invoke = (e, event = 'onClick') => {
      if (!e) return false;
      const handler = props(e)?.[event];
      if (typeof handler === 'function') {
        handler({target:e,currentTarget:e,button:event === 'onContextMenu' ? 2 : 0,
          clientX:24,clientY:100,pageX:24,pageY:100,
          stopPropagation(){},preventDefault(){},nativeEvent:{stopImmediatePropagation(){},preventDefault(){}}});
        return true;
      }
      if (event === 'onClick') { e.dispatchEvent(new MouseEvent('click',{bubbles:true,cancelable:true})); return true; }
      e.dispatchEvent(new MouseEvent('contextmenu',{bubbles:true,cancelable:true,button:2,clientX:24,clientY:100}));
      return true;
    };
    const failure=code=>typeof isDraftWrite==='undefined'?null:code;
    if (window.__ddNativeChatID !== id) return failure('conversationChanged');
    const row = document.querySelector('[class*="messageMsgInputinputRow"]');
    const element = row?.querySelector('[contenteditable]');
    let fiber = element?.[Object.keys(element).find(k=>k.startsWith('__reactFiber'))], editor;
    for (let i=0;fiber && i<8;i++,fiber=fiber.return) {
      if (fiber.memoizedProps?.editor) {editor=fiber.memoizedProps.editor;break;}
    }
    if (!editor || typeof editor.getContentState !== 'function' || typeof editor.getText !== 'function') return failure('editorUnavailable');
    const state=editor.getContentState(), zone=state.getZoneState('0');
    if (!zone || typeof state.replaceText !== 'function' || typeof zone.offsetToPoint !== 'function') return failure('editorUnavailable');
    const rawText=()=>editor.getText().replace(/\n$/, '');
    const actions=()=>row.querySelector('[class*="messageMsgInputinputAction"]');
    const sendButton=()=>actions()?.querySelector('.e2e-send-msg-btn');
    const snapshot=()=>{
      if(window.__ddNativeChatID!==id || !element.isConnected) return null;
      const latestZone=editor.getContentState().getZoneState('0');
      if(!latestZone) return null;
      const map=textMap(latestZone),point=modelPoint(latestZone,map,0);
      if(map.display.replace(/\n$/,'')!==rawText() || !Number.isInteger(point.line) || !Number.isInteger(point.offset)
        || typeof editor.modulesContainer.get('Range')!=='function') return null;
      document.documentElement.dataset.ddNativeComposer='true';
      if(typeof height !== 'undefined') document.documentElement.style.setProperty('--dd-native-composer-height',height+'px');
      if(typeof bottom !== 'undefined') document.documentElement.style.setProperty('--dd-native-composer-bottom',bottom+'px');
      element.setAttribute('inputmode','none');
      row.setAttribute('aria-hidden','true');
      if(!element.__ddNativeFocusGuard) {
        element.addEventListener('focus',()=>{if(document.documentElement.dataset.ddNativeComposer)element.blur();});
        element.__ddNativeFocusGuard=true;
      }
      const send=sendButton();
      return JSON.stringify({id,text:rawText(),canSend:!!send && !send.disabled && send.getAttribute('aria-disabled')!=='true'
        && Number(getComputedStyle(send).opacity)>0.5});
    };
    // Map the displayed text to model offsets. An emoji/mention may occupy one
    // model token but several displayed characters; retain untouched attributes.
    const textMap=(zone)=>{
      let display='',offset=0;const segments=[];
      for(let line=0;line<zone.length();line++) {
        const item=zone.getLine(line),ops=item.getOps();
        for(let i=0;i<ops.length;i++) {
          const op=ops[i];
          const size=typeof op.insert==='string'?op.insert.length:1;
          if(i===0 && item.hasLineMarker()) {offset+=size;continue;}
          const token={text:op.insert,attributes:{...op.attributes}};
          editor.pluginManager?.call('editorCollectText',token);
          const shown=typeof token.text==='string'?token.text:'';
          segments.push({start:display.length,end:display.length+shown.length,offset,size,atomic:shown!==op.insert});
          display+=shown;offset+=size;
        }
      }
      const point=(index,end=false)=>{
        for(const part of segments) if(index>=part.start && (index<part.end || end && index===part.end)) {
          return part.offset+(part.atomic?(end?part.size:0):Math.min(part.size,index-part.start));
        }
        return Math.max(0,offset-1);
      };
      return {display,segments,point};
    };
    const modelPoint=(zone,map,index,end=false)=>({...zone.offsetToPoint(map.point(index,end)),zoneId:'0'});
    const select=(start,length)=>{
      const map=textMap(zone),Range=editor.modulesContainer.get('Range');
      const range=new Range({editor,start:modelPoint(zone,map,start),end:modelPoint(zone,map,start+length,length>0)});
      editor.selection.setSelection(range,false);
    };
    """#

    /// 把文字写进输入框
    static let edit = #"""
    const current=rawText();
    if(current!==text && current!==previous) return 'draftChanged';
    if(current!==text) {
      let prefix=0,suffix=0;
      while(prefix<current.length && prefix<text.length && current[prefix]===text[prefix]) prefix++;
      while(suffix<current.length-prefix && suffix<text.length-prefix
        && current[current.length-1-suffix]===text[text.length-1-suffix]) suffix++;
      const map=textMap(zone);
      if(map.display.replace(/\n$/,'')!==current) return 'mappingUnavailable';
      let end=current.length-suffix;
      for(const part of map.segments) {
        if(part.atomic && prefix>part.start && prefix<part.end) prefix=part.start;
        if(part.atomic && end>part.start && end<part.end) {suffix=current.length-part.end;end=part.end;}
      }
      const Range=editor.modulesContainer.get('Range');
      const range=new Range({editor,start:modelPoint(zone,map,prefix),end:modelPoint(zone,map,end,end>prefix)});
      try {
        editor.setPreventUpdateDomSelection?.(true);
        try {state.replaceText(range,text.slice(prefix,text.length-suffix));}
        finally {editor.setPreventUpdateDomSelection?.(false);}
      } catch {return 'writeRejected';}
    }
    // The webpage may commit a new editor state on its next update.
    for(let attempt=0;attempt<=8;attempt++) {
      if(window.__ddNativeChatID!==id || !element.isConnected) return 'conversationChanged';
      if(rawText()===text) {
        const updated=snapshot();
        if(updated) return updated;
      }
      if(attempt<8) await sleep(25);
    }
    return 'writeNotConfirmed';
    """#

    /// 点官方的发送按钮，等输入框清空
    static let send = #"""
    if(rawText()!==expected) return action==='send'?'sendUnavailable':null;
    let target;
    if(action==='attachment') target=actions()?.querySelector('.semi-upload-add');
    if(action==='emoji') target=actions()?.querySelector('[class*="messageMsgInputiconAction"]');
    if(action==='send') {
      for(let attempt=0;attempt<=8;attempt++) {
        if(window.__ddNativeChatID!==id || !element.isConnected || rawText()!==expected) return 'sendUnavailable';
        target=sendButton();
        if(target && !target.disabled && target.getAttribute('aria-disabled')!=='true' && Number(getComputedStyle(target).opacity)>0.5) {
          invoke(target);
          for(let confirmation=0;confirmation<=20;confirmation++) {
            if(window.__ddNativeChatID!==id || !element.isConnected) return 'sendUnconfirmed';
            if(rawText()==='') {
              const updated=snapshot();
              if(updated) return updated;
            }
            if(confirmation<20) await sleep(25);
          }
          return 'sendUnconfirmed';
        }
        if(attempt<8) await sleep(25);
      }
      return 'sendUnavailable';
    }
    if(!target) return null;
    if(action==='emoji') {
      const caret=Math.max(0,Math.min(start,expected.length));
      select(caret,Math.max(0,Math.min(length,expected.length-caret)));
    }
    invoke(target);
    return snapshot();
    """#

    /// 选图、确认发送
    static let sendImage = #"""
    const sleep=ms=>new Promise(r=>setTimeout(r,ms));
    if(window.__ddNativeChatID!==id) return 'conversationChanged';
    const row=document.querySelector('[class*="messageMsgInputinputRow"]');
    const input=row?.querySelector('[class*="messageMsgInputinputAction"] input.semi-upload-hidden-input');
    if(!input) return 'uploadUnavailable';
    const modalBox=()=>document.querySelector('.semi-modal [class*="MsgInputSendFileModalbox"]');
    document.querySelectorAll('.semi-modal [class*="MsgInputSendFileModalbtnCancle"]').forEach(b=>b.click());
    for(let i=0;i<20 && modalBox();i++) await sleep(50);
    const bin=atob(b64), bytes=new Uint8Array(bin.length);
    for(let i=0;i<bin.length;i++) bytes[i]=bin.charCodeAt(i);
    const transfer=new DataTransfer();
    transfer.items.add(new File([bytes],name,{type:mime}));
    input.files=transfer.files;
    input.dispatchEvent(new Event('change',{bubbles:true}));
    let sure=null;
    for(let i=0;i<80 && !sure;i++) {
      sure=document.querySelector('.semi-modal [class*="MsgInputSendFileModalbtnSure"]');
      if(!sure) await sleep(50);
    }
    if(!sure) return 'modalUnavailable';
    if(window.__ddNativeChatID!==id) {
      document.querySelector('.semi-modal [class*="MsgInputSendFileModalbtnCancle"]')?.click();
      return 'conversationChanged';
    }
    sure.click();
    for(let i=0;i<100;i++) {
      if(!sure.isConnected || !modalBox()) return 'sent';
      await sleep(50);
    }
    return 'sendUnconfirmed';
    """#

    /// 分享框：读联系人、按官方的 confirmSharee 发送并等业务回执
    static let shareBridge = officialRuntime + #"""
    (() => {
      const identifier = value => {
        if (typeof value === 'number' && !Number.isSafeInteger(value)) return null;
        if (typeof value === 'string' || typeof value === 'number' || typeof value === 'bigint') return String(value);
        return null;
      };
      const kind = user => user.type === 2 || user.type === 'group' ? 2 : 1;
      const key = user => { const id = identifier(user.uid); return id ? kind(user) + '|' + id : null; };
      function inspect(expected) {
        if (location.hostname !== 'www.douyin.com' || !['/video/' + expected, '/note/' + expected].includes(location.pathname.replace(/\/$/, ''))) return {state: 'wrong-work'};
        const panel = document.querySelector('[data-e2e="video-share-container"]');
        if (!panel) return {state: 'not-ready'};
        if (/登录后分享|扫码登录|登录其他账号/.test(panel.textContent || '')) return {state: 'login'};
        const fiberKey = Object.keys(panel).find(k => k.startsWith('__reactFiber') || k.startsWith('__reactInternalInstance'));
        let root = fiberKey && panel[fiberKey];
        if (root) {
          let top = root, depth = 0;
          while (top.return && depth++ < 100) top = top.return;
          if (top.stateNode?.current && top.stateNode.current !== top && root.alternate) root = root.alternate;
        }
        const stack = root ? [root] : [], seen = new Set();
        let store = null, list = null, confirm = null;
        while (stack.length && seen.size < 5000) {
          const node = stack.pop(); if (!node || seen.has(node)) continue; seen.add(node);
          const p = node.memoizedProps || {};
          if (p.shareStore && p.shareStore.awemeInfo) store = p.shareStore;
          if (Array.isArray(p.value?.mixedList)) list = p.value.mixedList;
          // ShareeList给行组件的同名包装会吞掉第四参；只选拥有业务回执的列表层。
          if (typeof p.confirmSharee === 'function' && typeof p.closeBoard === 'function' &&
              typeof p.handleShareSuccess === 'function' && typeof p.handleShareError === 'function') confirm = p.confirmSharee;
          if (node.child) stack.push(node.child);
          if (node !== root && node.sibling) stack.push(node.sibling);
        }
        if (!store || !list || !confirm) return {state: 'not-ready'};
        if (identifier(store.awemeInfo.awemeId) !== expected) return {state: 'wrong-work'};
        return {state: list.length ? 'ready' : 'empty', store, list, confirm};
      }
      let peopleBaseline = new Map(), peopleHasBaseline = false, peopleSequence = 0, peoplePending = null;
      const peopleNonce = Date.now() + '-' + Math.random();
      window.__ddNativeForward = {
        read(expected, incremental = false) {
          const snapshot = inspect(expected), items = [], seen = new Set();
          for (const user of snapshot.list || []) {
            const id = key(user), name = user.remark_name || user.nickname;
            if (!id || seen.has(id) || typeof name !== 'string' || !name.trim()) continue;
            seen.add(id);
            const avatar = user.avatar_thumb?.url_list?.[0];
            items.push({id, name, avatar: typeof avatar === 'string' ? avatar : null, kind: kind(user), secUid: typeof user.sec_uid === 'string' ? user.sec_uid : null});
          }
          if (!incremental || !['ready','empty'].includes(snapshot.state)) return {state: snapshot.state, items};
          const current = new Map(items.map(row => [row.id, JSON.stringify(row)]));
          const changed = peopleHasBaseline ? items.filter(row => peopleBaseline.get(row.id) !== current.get(row.id)) : items;
          const removed = peopleHasBaseline ? [...peopleBaseline.keys()].filter(id => !current.has(id)) : [];
          const revision = peopleNonce + ':' + (++peopleSequence);
          peoplePending = {revision, rows: current};
          return {state: snapshot.state, items: changed, removed, isDelta: peopleHasBaseline, revision};
        },
        ack(revision) {
          if (!peoplePending || peoplePending.revision !== revision) return false;
          peopleBaseline = peoplePending.rows; peopleHasBaseline = true; peoplePending = null;
          return true;
        },
        async send(expected, recipient, note = '') {
          let snapshot = inspect(expected), user = null;
          for (let attempt = 0; attempt < 40; attempt++) {
            if (snapshot.state === 'ready') user = snapshot.list.find(row => key(row) === recipient) || null;
            if (user || !['ready', 'not-ready', 'empty'].includes(snapshot.state)) break;
            await new Promise(resolve => setTimeout(resolve, 200));
            snapshot = inspect(expected);
          }
          if (snapshot.state !== 'ready') return {state: snapshot.state};
          if (!user) return {state: 'missing-recipient'};
          if (typeof note !== 'string') return {state: 'note-unavailable'};
          const hasNote = !!note.trim(), official = hasNote ? window.__ddOfficialIM?.() : null;
          let textMessage;
          if (hasNote) {
            if (!official?.buildText) return {state: 'note-unavailable'};
            try { textMessage = official.buildText({text: note}); } catch (_) { return {state: 'note-unavailable'}; }
            try {
              if (!textMessage || JSON.parse(textMessage.content).text !== note) return {state: 'note-unavailable'};
            } catch (_) { return {state: 'note-unavailable'}; }
          }
          const videoResult = await new Promise(resolve => {
            let complete = false;
            const started = Date.now();
            const finish = (state, source) => {
              if (complete) return;
              complete = true; clearTimeout(timer);
              resolve({state, source, elapsed_ms: String(Date.now() - started)});
            };
            const timer = setTimeout(() => finish('unconfirmed', 'timeout'), 20000);
            try {
              const pending = snapshot.confirm(user, kind(user) === 2 ? 'group' : 'user', snapshot.list,
                response => finish(response?.success === true ? 'sent' : response?.success === false ? 'rejected' : 'unconfirmed', 'callback'));
              // 精确列表层的第四参由官方afterSend/onSendFinished调用，兼容新旧SDK。
              // Promise完成只代表函数返回，不是发送成功。
              Promise.resolve(pending).catch(() => finish('unconfirmed', 'exception'));
            } catch (e) { finish('unconfirmed', 'exception'); }
          });
          if (videoResult.state !== 'sent' || !hasNote) return videoResult;
          // Optional note follows the confirmed video via the same official IM
          // adapter. Never repeat the video if the note fails or times out.
          return await new Promise(resolve => {
            let complete = false;
            const finish = (state, source) => {
              if (complete) return;
              complete = true; clearTimeout(timer); resolve({state, source});
            };
            const timer = setTimeout(() => finish('note-unconfirmed', 'timeout'), 20000);
            try {
              const target = kind(user) === 2 ? {conversationId: identifier(user.uid)} : {uid: identifier(user.uid)};
              const pending = official.adapter.sendMessage({...target, conversationType: kind(user), messageInfo: textMessage,
                options: {enter_method: 'share_board', beforeSend: () => {}, afterSend: result => {
                  const success = result?.[0]?.[0]?.res?.success;
                  finish(success === true ? 'sent' : success === false ? 'note-rejected' : 'note-unconfirmed', 'callback');
                }}});
              Promise.resolve(pending).catch(() => finish('note-unconfirmed', 'exception'));
            } catch (_) { finish('note-unconfirmed', 'exception'); }
          });
        }
      };
    })()
    """#

    /// 只触发分享入口的悬停，不点任何人
    static let openSharePanel = #"""
    (() => {
      const result = state => JSON.stringify({state});
      if (location.hostname !== 'www.douyin.com' || !/^\/(video|note)\/\d+\/?$/.test(location.pathname)) return result('wrong-page');
      const entry = document.querySelector('[data-e2e="video-share-icon-container"]') || document.querySelector('[data-e2e="video-player-share"]');
      if (!entry) return result('loading');
      let panel = document.querySelector('[data-e2e="video-share-container"]');
      if (!panel || !panel.textContent.trim()) {
        for (let node = entry, depth = 0; node && depth < 5; node = node.parentElement, depth++) {
          const key = Object.keys(node).find(k => k.startsWith('__reactProps'));
          const hover = key && node[key] && node[key].onMouseEnter;
          if (typeof hover !== 'function') continue;
          hover({currentTarget: node, target: entry, preventDefault(){}, stopPropagation(){}});
          return result('loading');
        }
        return result('loading');
      }
      const text = panel.textContent || '';
      return result(/登录后分享|扫码登录|登录其他账号/.test(text) ? 'login' : 'ready');
    })()
    """#
}
