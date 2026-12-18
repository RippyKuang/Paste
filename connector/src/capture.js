// This function is serialized by scripting.executeScript. Keep it self-contained
// and return only bibliographic fields, never page HTML, form data or cookies.
export function readPage() {
  const meta = new Map();
  for (const node of document.querySelectorAll('meta[name],meta[property]')) {
    const key = (node.name || node.getAttribute('property') || '').toLowerCase();
    const value = node.content.trim();
    if (!value) continue;
    if (!meta.has(key)) meta.set(key, []);
    meta.get(key).push(value);
  }
  const all = (...keys) => keys.map(k => meta.get(k)).find(Boolean) || [];
  const first = (...keys) => all(...keys)[0];
  const records = [];
  for (const node of document.querySelectorAll('script[type="application/ld+json"]')) {
    if (node.textContent.length > 2_000_000) continue;
    try {
      const data = JSON.parse(node.textContent);
      for (const row of [data].flat()) {
        if (Array.isArray(row?.['@graph'])) records.push(...row['@graph']);
        else if (row) records.push(row);
      }
    } catch { /* Some sites embed unrelated or malformed structured data. */ }
  }
  const article = records.find(r => /ScholarlyArticle|MedicalScholarlyArticle/i.test(r?.['@type'])) ||
    records.find(r => /Article|Book|BlogPosting|Report|Thesis/i.test(r?.['@type'])) || {};
  const authorName = a => typeof a === 'string' ? a : a?.name || [a?.givenName, a?.familyName].filter(Boolean).join(' ');
  let authors = all('citation_author', 'citation_authors', 'dc.creator', 'dcterms.creator', 'dc.contributor');
  if (!authors.length) authors = [article.author || []].flat().map(authorName);
  if (!authors.length) authors = all('author', 'article:author');
  const ids = [article.identifier || []].flat().map(i => i?.value ?? i).filter(i => typeof i === 'string');
  const doi = first('citation_doi', 'dc.identifier.doi', 'prism.doi', 'doi') ||
    [...all('dc.identifier', 'dcterms.identifier'), ...ids].find(x => /10\.\d{4,9}\//i.test(x));
  const paperTitle = first('citation_title', 'dc.title', 'dcterms.title');
  const academic = !!(paperTitle || doi || first('citation_arxiv_id') || /ScholarlyArticle/i.test(article['@type']));
  const link = selector => document.querySelector(selector)?.href;
  const encoding = [article.encoding || []].flat().find(e => e?.encodingFormat === 'application/pdf');
  const pdf = first('citation_pdf_url', 'eprints.document_url', 'wkhealth_pdf_url') ||
    link('link[type="application/pdf"]') || encoding?.contentUrl ||
    link('a[title="Download PDF" i],a[aria-label="Download PDF" i],a.download-pdf') ||
    (academic && link('a[type="application/pdf"],#content > dl > dd a[href$=".pdf" i],a.btn[href$=".pdf" i]'));
  const text = selector => document.querySelector(selector)?.textContent?.trim();
  let pdfUrl;
  if (typeof pdf === 'string' && pdf.trim()) {
    try { pdfUrl = new URL(pdf, document.baseURI).href; } catch { /* Malformed site metadata. */ }
  }
  return {
    url: location.href,
    canonical: link('link[rel="canonical"]'),
    title: paperTitle || article.headline || article.name || first('og:title', 'twitter:title') ||
      text('article h1,main h1') || document.title,
    authors,
    date: first('citation_publication_date', 'citation_date', 'citation_online_date', 'dc.date', 'dcterms.issued', 'article:published_time') || article.datePublished,
    venue: first('citation_journal_title', 'citation_conference_title', 'citation_book_title', 'prism.publicationname') ||
      article.isPartOf?.name || first('citation_publisher', 'og:site_name'),
    abstract: first('citation_abstract', 'dc.description', 'dcterms.abstract') || article.abstract ||
      text('blockquote.abstract, section#abstract p, div#abstract p, .abstract-content') ||
      article.description || first('description', 'og:description'),
    keywords: [...all('citation_keywords', 'dc.subject', 'keywords', 'article:tag'), ...[article.keywords || []].flat()],
    doi,
    arxiv: first('citation_arxiv_id', 'arxiv_id'),
    pdf: pdfUrl,
    directPdf: document.contentType === 'application/pdf' || !!document.querySelector('embed[type="application/pdf"]:only-child'),
    academic,
  };
}

function clean(value, limit = 300) {
  return typeof value === 'string' ? value.replace(/[\s\u0000]+/gu, ' ').trim().slice(0, limit) : '';
}

export function webUrl(raw) {
  let u;
  try { u = new URL(raw); } catch { /* Unsupported browser tab. */ }
  if (!u || !/^https?:$/.test(u.protocol) || u.username || u.password) {
    throw new Error('请在论文网页或在线 PDF 上使用 Paste。');
  }
  return u;
}

export function capture(tab, page = {}) {
  const current = webUrl(tab.url);
  if (page.url && webUrl(page.url).href !== current.href) {
    throw new Error('页面已跳转，请重新打开扩展。');
  }
  let source = new URL(page.url || tab.url);
  try {
    const canonical = webUrl(page.canonical);
    if (canonical.origin === current.origin) source = canonical;
  } catch { /* Canonical links are optional. */ }
  source.hash = '';
  for (const key of [...source.searchParams.keys()]) {
    if (/^(utm_.*|fbclid|gclid|msclkid|access_token|auth|token|signature|x-amz-.*|x-goog-.*)$/i.test(key)) source.searchParams.delete(key);
  }
  const arxivSite = /(^|\.)arxiv\.org$/i.test(current.hostname);
  const version = clean((arxivSite && current.pathname.match(/^\/(?:abs|pdf|html)\/(.+)/)?.[1]) || page.arxiv)
    .replace(/^arxiv:\s*/i, '').replace(/\.pdf$/i, '');
  const arxivId = /^(?:\d{4}\.\d{4,5}|[a-z.-]+\/\d{7})(?:v\d+)?$/i.test(version)
    ? version.replace(/v\d+$/i, '') : '';
  const openReview = /^(www\.)?openreview\.net$/i.test(current.hostname) && current.searchParams.has('id');
  const directPdf = !!page.directPdf || /\.pdf$/i.test(current.pathname) ||
    (openReview && current.pathname === '/pdf') ||
    (arxivSite && current.pathname.startsWith('/pdf/'));
  let pdfUrl = null;
  if (directPdf) pdfUrl = current.href;
  else if (arxivSite && arxivId) pdfUrl = new URL('/pdf/' + version, current).href;
  else if (openReview && current.pathname === '/forum') {
    const link = new URL('/pdf', current);
    link.searchParams.set('id', current.searchParams.get('id'));
    pdfUrl = link.href;
  }
  else if (page.pdf) {
    try {
      const link = webUrl(page.pdf);
      if (link.origin === current.origin) pdfUrl = link.href;
    } catch { /* An invalid attachment does not invalidate the paper. */ }
  }
  const title = clean(page.title || tab.title, 1500).replace(/^\[arXiv:[^\]]+\]\s*/i, '') || source.hostname;
  const doi = clean(page.doi || source.pathname, 512).match(/10\.\d{4,9}\/[^\s?#]+/i)?.[0] || '';
  const year = clean(String(page.date ?? '')).match(/\b(?:1[5-9]|20|21)\d{2}\b/)?.[0];
  const authors = [...new Set((page.authors || []).flatMap(a => clean(a, 700).split(/\s*;\s*/))
    .map(a => clean(a, 130)).filter(a => a && !/^https?:/i.test(a)))].slice(0, 100);
  const keywords = (page.keywords || []).flatMap(k => clean(k, 700).split(/[,;，；]/))
    .map(k => clean(k, 80)).filter(Boolean).slice(0, 40);
  return {
    article: {
      url: source.href, title, authors,
      year: year ? Number(year) : null,
      venue: clean(page.venue) || (arxivSite ? 'arXiv' : ''),
      doi, arxivId, directPdf, academic: !!(page.academic || arxivId || doi || directPdf),
      abstractText: clean(page.abstract, 10000).replace(/^abstract\s*[:：]\s*/i, ''), keywords,
    },
    pdfUrl,
    externalPdf: !!page.pdf && !pdfUrl,
  };
}
