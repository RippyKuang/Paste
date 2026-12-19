// Copyright (C) 2026 Paste contributors
// SPDX-License-Identifier: GPL-3.0-only

import {capture, readPage, webUrl} from './capture.js';

const api = globalThis.browser ?? chrome;
const base = 'http://127.0.0.1:24196/v1/';
const inFlight = new Map();
const firefox = !!api.runtime.getBrowserInfo;

async function post(route, value, token) {
  const headers = {'X-Paste-Connector': '1'};
  if (token) headers.Authorization = 'Bearer ' + token;
  const binary = value instanceof Blob;
  headers['Content-Type'] = binary ? 'application/octet-stream' : 'application/json';
  let response;
  try {
    response = await fetch(base + route, {
      method: 'POST', headers, body: binary ? value : JSON.stringify(value),
      redirect: 'error', credentials: 'omit', signal: AbortSignal.timeout(25000),
    });
  } catch {
    throw new Error('无法连接 Paste。请打开桌面端，并在「新建 / 导入条目」中开启「浏览器扩展」。');
  }
  const data = await response.json();
  if (!response.ok) {
    if (response.status === 401 && token) await api.storage.local.remove('token');
    throw new Error(data.error || '保存失败，请重试。');
  }
  return data;
}

// This also runs in Firefox's isolated content script world, where the
// current page's own origin can read the attachment without extra grants.
async function attachment(url, inTab = false) {
  if (inTab && new URL(url).origin !== location.origin) return null;
  const maxPdf = 64 * 1024 * 1024;
  const response = await fetch(url, {
    credentials: 'include', redirect: 'error', referrerPolicy: 'no-referrer',
    cache: 'force-cache',
    signal: AbortSignal.timeout(18000),
  });
  if (!response.ok || !response.body) throw new Error();
  const reader = response.body.getReader();
  const chunks = [];
  let size = 0;
  try {
    if (Number(response.headers.get('Content-Length')) > maxPdf) return 'size';
    while (true) {
      const {done, value} = await reader.read();
      if (done) break;
      size += value.length;
      if (size > maxPdf) return 'size';
      chunks.push(value);
    }
  } finally {
    await reader.cancel().catch(() => {});
  }
  const blob = new Blob(chunks);
  if (await blob.slice(0, 5).text() !== '%PDF-') throw new Error();
  return inTab ? blob.arrayBuffer() : blob;
}

async function save(tab, token, classify, metadataOnly, requestId) {
  const current = webUrl(tab.url);
  let page;
  try {
    const [result] = await api.scripting.executeScript({target: {tabId: tab.id}, func: readPage});
    page = result?.result;
  } catch {
    // Browser PDF viewers can deny script injection. Their tab URL is sufficient.
  }
  const {article, pdfUrl, externalPdf} = capture(tab, page || {directPdf: /\.pdf$/i.test(tab.title || '')});
  if (!page && !pdfUrl) {
    throw new Error('无法读取此网页，请检查页面权限或在论文详情页重试。');
  }
  article.classify = classify;
  const submit = (record, file = '') =>
    post('save', new Blob([JSON.stringify(record), '\n', file]), token);
  // The arXiv ID is stable across the abstract, PDF and later PDF upload.
  // A slow file transfer should not delay showing the record in the library.
  const origin = current.protocol + '//' + current.hostname + '/*';
  const preview = article.arxivId && (metadataOnly || !firefox || page ||
    await api.permissions.contains({origins: [origin]}))
    ? submit({...article, lookup: true}).then(early => {
        if (pdfUrl && !metadataOnly && !early.hasPdf) {
          api.runtime.sendMessage({action: 'paperSaved', requestId, title: early.title}).catch(() => {});
        }
        return early;
      }).catch(() => null)
    : null;
  let pdf = '';
  let warning = externalPdf ? '附件在另一网站，请直接打开 PDF 后再导入。' : '';
  if (pdfUrl && !metadataOnly) {
    try {
      const data = firefox && page
        ? (await api.scripting.executeScript({
            target: {tabId: tab.id}, func: attachment, args: [pdfUrl, true],
          }))[0]?.result
        : await attachment(pdfUrl);
      if (data === 'size') warning = 'PDF 超过 64 MB，仅保存题录。';
      else if (data) pdf = data;
      else throw new Error();
    } catch {
      if (firefox && !page) {
        if (!await api.permissions.contains({origins: [origin]})) {
          return {permission: origin, source: current.hostname};
        }
      }
      warning = '未能下载 PDF，已保存题录和来源。';
    }
  }
  // A cached PDF may arrive faster than the lookup. Save its local fields
  // immediately and let the pending request fill in any missing metadata.
  const early = pdf && preview ? await Promise.race([
    preview, new Promise(resolve => setTimeout(() => resolve(null), 250)),
  ]) : await preview;
  let saved = early;
  if (!early || (pdf && !early.hasPdf)) {
    const lookup = !!pdf && article.directPdf && !article.arxivId;
    const result = await submit({...article, lookup}, pdf);
    saved = early && early.itemId === result.itemId
      ? {...early, attached: result.attached, hasPdf: result.hasPdf}
      : result;
  }
  if (pdf && !saved.hasPdf) warning = '附件无法解析，已保存题录和来源。';
  return {...saved, warning: saved.hasPdf ? '' : warning, source: new URL(article.url).hostname};
}

async function handle(message) {
  if (message.action === 'pair') {
    const result = await post('pair', {code: message.code});
    if (!result.token) throw new Error('配对失败，请检查配对码。');
    await api.storage.local.set({token: result.token});
    return {};
  }
  const {token, classify = true} = await api.storage.local.get(['token', 'classify']);
  if (!token) throw new Error('请先配对 Paste。');
  if (message.action === 'unpair') {
    try {
      return await post('unpair', {}, token);
    } finally {
      await api.storage.local.remove('token');
    }
  }
  if (message.action === 'collection') {
    return post('collection', {receipt: message.receipt, collectionId: message.collectionId}, token);
  }
  if (message.action !== 'save') throw new Error('未知操作');
  const [tab] = await api.tabs.query({active: true, currentWindow: true});
  if (!tab?.url) throw new Error('请在可访问的网页或在线 PDF 上重试。');
  const key = tab.id + ':' + tab.url;
  if (!inFlight.has(key)) {
    inFlight.set(key, save(tab, token, classify, message.metadataOnly, message.requestId).finally(() => inFlight.delete(key)));
  }
  return inFlight.get(key);
}

// The popup may close while a download is in progress. Own the entire import
// in the background context. Never accept URLs or arbitrary routes from a page.
api.runtime.onMessage.addListener((message, sender, reply) => {
  if (sender.id !== api.runtime.id || sender.url !== api.runtime.getURL('popup.html')) return false;
  handle(message).then(result => reply({result}), error => reply({error: error.message}));
  return true;
});
