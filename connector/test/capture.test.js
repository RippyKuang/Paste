import test from 'node:test';
import assert from 'node:assert/strict';
import {capture, readPage} from '../src/capture.js';

const url = 'https://journal.example/article/42?utm_campaign=ad#abstract';
const tab = {url, title:'Journal'};
function pageWith(meta, records = []) {
  globalThis.location = {href:url};
  globalThis.document = {
    baseURI:url, contentType:'text/html', title:'Document Title',
    querySelector() { return null; },
    querySelectorAll(selector) {
      if (selector.startsWith('meta')) return meta.map(([name, content]) => ({name, content}));
      if (selector.startsWith('script')) return records.map(textContent => ({textContent}));
      throw new Error(selector);
    },
  };
  try {
    return readPage();
  } finally {
    delete globalThis.location;
    delete globalThis.document;
  }
}

test('Highwire metadata, authors, relative PDF and tracking parameters', () => {
  const page = pageWith([
    ['citation_title', '  Humanoid  Robots '],
    ['citation_author', 'Chen, Jun'], ['citation_author','吴明'],
    ['citation_date','2026/11/22'], ['citation_journal_title','Journal of Robotics'],
    ['citation_doi','https://doi.org/10.1000/ABC.1'],
    ['citation_keywords','Planning, Control；双足机器人'],
    ['citation_pdf_url','../download/42'],
    ['og:title','marketing title'],
  ]);
  const {article, pdfUrl} = capture(tab,page);
  assert.equal(article.url, 'https://journal.example/article/42');
  assert.equal(article.title,'Humanoid Robots');
  assert.deepEqual(article.authors,['Chen, Jun','吴明']);
  assert.equal(article.year,2026);
  assert.equal(article.venue,'Journal of Robotics');
  assert.equal(article.doi,'10.1000/ABC.1');
  assert.deepEqual(article.keywords,['Planning','Control','双足机器人']);
  assert.equal(pdfUrl,'https://journal.example/download/42');
});

test('finds scholarly JSON-LD in a graph, ignores malformed structured data', () => {
  const page = pageWith([],['broken',JSON.stringify({'@graph': [
    {'@type':'Article',headline:'Other'},
    {'@type':'ScholarlyArticle',headline:'Deep learning',
      author:[{givenName:'R.',familyName:'Smith'},'Jane Doe'],
      identifier:{value:'doi:10.2000/abcd'}, datePublished:'2020-03-08',
      encoding:{encodingFormat:'application/pdf',contentUrl:'/paper.pdf'},
      abstract:'Abstract:   example', isPartOf:{name:'Test journal'}},
  ]})]);
  const {article,pdfUrl} = capture(tab,page);
  assert.equal(article.title,'Deep learning');
  assert.equal(article.venue,'Test journal');
  assert.deepEqual(article.authors,['R. Smith','Jane Doe']);
  assert.equal(article.doi,'10.2000/abcd');
  assert.equal(article.year,2020);
  assert.equal(article.abstractText,'example');
  assert.equal(pdfUrl,'https://journal.example/paper.pdf');
});

test('arXiv keeps a specific file version while normalizing the identifier', () => {
  const {article, pdfUrl} = capture({url:'https://arxiv.org/abs/2509.12345v3',title:'Experiment'});
  assert.equal(article.arxivId, '2509.12345');
  assert.equal(pdfUrl, 'https://arxiv.org/pdf/2509.12345v3');
  const old = capture({url:'https://arxiv.org/pdf/hep-th/9701001v2.pdf'});
  assert.equal(old.article.arxivId, 'hep-th/9701001');
  assert.equal(old.article.directPdf,true);
  const forum = capture({url:'https://openreview.net/forum?id=ABC&noteId=xyz'});
  assert.equal(forum.pdfUrl,'https://openreview.net/pdf?id=ABC');
});

test('ordinary pages, alternate domains, browser PDFs and malformed PDF links', () => {
  const web = capture(tab, pageWith([['og:title','Post'],['description','导言']]));
  assert.equal(web.article.title,'Post');
  assert.equal(web.article.academic,false);
  assert.equal(web.article.abstractText,'导言');
  assert.equal(web.pdfUrl,null);
  const ext = capture(tab,{canonical:'https://ads.example/',pdf:'https://files.example/paper.pdf'});
  assert.equal(ext.article.url,'https://journal.example/article/42');
  assert.equal(ext.externalPdf,true);
  assert.equal(ext.pdfUrl,null);
  const bad = capture(tab,pageWith([['citation_pdf_url','http://[bad']]));
  assert.equal(bad.pdfUrl,null);
  const pdf = capture({url:'https://journal.example/p.PDF?token=secret&id=42#page=1'});
  assert.equal(pdf.article.url,'https://journal.example/p.PDF?id=42');
  assert.equal(pdf.article.directPdf,true);
  assert.ok(pdf.pdfUrl.includes('token=secret'));
});

test('rejects privileged tabs, embedded credentials and mid-capture redirects', () => {
  for (const url of ['file:///test.pdf','about:config','chrome://settings','https://u:p@site.example/']) {
    assert.throws(() => capture({url}));
  }
  assert.throws(() => capture(tab,{url:'https://journal.example/other'}));
  assert.equal(capture(tab,{pdf:'file:///tmp/example.pdf'}).pdfUrl,null);
});
