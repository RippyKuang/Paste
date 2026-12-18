import test from 'node:test';
import assert from 'node:assert/strict';

test('direct arXiv PDF saves a searchable record while the download is still in progress', async t => {
  const url = 'https://arxiv.org/pdf/2007.03465';
  const sender = {id: 'connector', url: 'chrome-extension://connector/popup.html'};
  let receive;
  const runtime = {
    id: sender.id,
    getURL: name => 'chrome-extension://connector/' + name,
    onMessage: {addListener: callback => { receive = callback; }},
    sendMessage: async message => report(message),
  };
  let report, finishDownload;
  const progress = new Promise(resolve => { report = resolve; });
  const transfer = new Promise(resolve => { finishDownload = resolve; });
  globalThis.chrome = {
    runtime,
    storage: {local: {get: async () => ({token:'local'})}},
    tabs: {query: async () => [{id:3, url, title:'2007.03465'}]},
    scripting: {executeScript: async () => { throw new Error('PDF viewer'); }},
  };
  const original = globalThis.fetch;
  t.after(() => { globalThis.fetch = original; delete globalThis.chrome; });
  const requests = [];
  let downloading = false;
  globalThis.fetch = async (endpoint, options) => {
    if (endpoint === url) {
      downloading = true;
      assert.equal(options.cache,'force-cache');
      return transfer;
    }
    assert.equal(endpoint,'http://127.0.0.1:24196/v1/save');
    const [line, pdf] = (await options.body.text()).split('\n');
    const article = JSON.parse(line);
    requests.push({article, pdf});
    return Response.json({
      title:'RAPTOR', itemId:'same-id', hasPdf: !!pdf, attached: !!pdf,
      duplicate:!!pdf, receipt:pdf ? 'second' : 'first', reason:pdf ? 'existing' : 'topic',
    });
  };
  await import('../src/background.js');
  const save = () => new Promise(resolve => receive({action:'save',requestId:'r1'},sender,resolve));
  const result = save();
  const status = await progress;
  assert.equal(downloading,true);
  assert.equal(requests.length,1);
  assert.equal(requests[0].article.arxivId,'2007.03465');
  assert.equal(requests[0].article.lookup,true);
  assert.equal(status.title,'RAPTOR');
  finishDownload(new Response('%PDF-test'));
  const {result:saved} = await result;
  assert.equal(requests.length,2);
  assert.equal(requests[1].pdf,'%PDF-test');
  assert.equal(saved.receipt,'first');
  assert.equal(saved.reason,'topic');
  assert.equal(saved.duplicate,false);
  assert.equal(saved.attached,true);
});
