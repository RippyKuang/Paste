const api = globalThis.browser ?? chrome;
const el = id => document.getElementById(id);
let saved;
const requestId = crypto.randomUUID();
api.runtime.onMessage.addListener((message, sender) => {
  if (sender.id === api.runtime.id && message.action === 'paperSaved' &&
      message.requestId === requestId && !el('progress').hidden) {
    el('progress').textContent = '已保存题录，正在下载 PDF… ' + message.title;
  }
});

function show(state) {
  for (const id of ['progress', 'saved', 'pair', 'permission']) el(id).hidden = id !== state;
  el('disconnect').hidden = state === 'pair' || state === 'progress';
  el('classify').disabled = state === 'progress';
  el('autoLabel').textContent = state === 'saved' ? '下次导入时自动分类' : '自动分类';
  el('error').hidden = true;
  el('retry').hidden = state !== 'failed';
}

async function send(action, data = {}) {
  const response = await api.runtime.sendMessage({action, ...data});
  if (response?.error) throw new Error(response.error);
  if (!response?.result) throw new Error('扩展未响应，请重试。');
  return response.result;
}

function error(e) {
  el('error').textContent = e.message;
  el('error').hidden = false;
}

function renderFolder() {
  el('folderName').textContent = saved.collections
    .filter(c => saved.collectionIds.includes(c.id))
    .map(c => c.name).join('、') || '未分类';
  el('reason').textContent = ({
    topic: '主题匹配', similar: '相似论文', existing: '保留原分类',
    manual: '已调整', unfiled: '可手动选择',
  })[saved.reason] || '';
}

function toggleFolders(open) {
  el('chooser').hidden = !open;
  el('folder').setAttribute('aria-expanded', String(open));
  if (open) {
    el('query').value = '';
    filterFolders();
    el('query').focus();
  }
}

async function changeFolder(collectionId) {
  toggleFolders(false);
  el('error').hidden = true;
  el('folder').disabled = true;
  try {
    const change = await send('collection', {receipt: saved.receipt, collectionId});
    Object.assign(saved, change, {reason: 'manual'});
    renderFolder();
  } catch (e) {
    error(e);
  } finally {
    el('folder').disabled = false;
  }
}

function filterFolders() {
  const list = el('choices');
  const query = el('query').value.toLowerCase().trim().split(/\s+/);
  list.replaceChildren();
  const candidates = saved.collections.filter(c => query.every(term => c.name.toLowerCase().includes(term)));
  if (saved.assigned && !el('query').value) candidates.unshift({id: null, name: '取消本次归类'});
  for (const folder of candidates) {
    const button = document.createElement('button');
    button.textContent = folder.name;
    if (saved.collectionIds.includes(folder.id)) button.className = 'chosen';
    button.addEventListener('click', () => changeFolder(folder.id));
    list.appendChild(button);
  }
  if (!candidates.length) list.textContent = saved.collections.length ? '没有匹配的分类' : '请先在 Paste 中创建分类';
}

async function save(metadataOnly = false) {
  show('progress');
  try {
    saved = await send('save', {metadataOnly, requestId});
    el('source').textContent = saved.source;
    if (saved.permission) return show('permission');
    el('outcome').textContent = (saved.duplicate ? '文库中已存在' : '已保存至文库') +
      (saved.attached ? '  ·  已附加 PDF' : saved.hasPdf ? '  ·  已有 PDF' : '  ·  题录与链接');
    el('warning').textContent = saved.warning;
    el('warning').hidden = !saved.warning;
    el('title').textContent = saved.title;
    renderFolder();
    show('saved');
  } catch (e) {
    show((await api.storage.local.get('token')).token ? 'failed' : 'pair');
    error(e);
  }
}

el('pair').addEventListener('submit', async event => {
  event.preventDefault();
  el('pairButton').disabled = true;
  try {
    await send('pair', {code: el('code').value.trim()});
    el('code').value = '';
    await save();
  } catch (e) {
    error(e);
  } finally {
    el('pairButton').disabled = false;
  }
});
el('folder').addEventListener('click', () => toggleFolders(el('chooser').hidden));
el('query').addEventListener('input', filterFolders);
el('query').addEventListener('keydown', event => {
  if (event.key === 'Enter') el('choices').querySelector('button')?.click();
  if (event.key === 'Escape') {
    event.preventDefault();
    toggleFolders(false);
    el('folder').focus();
  }
});
el('retry').addEventListener('click', () => save());
el('metadata').addEventListener('click', () => save(true));
el('grant').addEventListener('click', async () => {
  try {
    if (await api.permissions.request({origins: [saved.permission]})) await save();
  } catch (e) {
    error(e);
  }
});
el('classify').addEventListener('change', () => api.storage.local.set({classify: el('classify').checked}));
el('disconnect').addEventListener('click', async () => {
  el('disconnect').disabled = true;
  try {
    await send('unpair');
    show('pair');
  } catch (e) {
    show('pair');
    error(e);
  } finally {
    el('source').textContent = '浏览器扩展';
    el('disconnect').disabled = false;
  }
});
const {token, classify = true} = await api.storage.local.get(['token', 'classify']);
el('classify').checked = classify;
if (token) await save();
else {
  show('pair');
  el('code').focus();
}
