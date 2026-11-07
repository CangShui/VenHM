/* Offline QuickJS workload: the HTML queries used while resolving online pages. */
(() => {
  const pages = 80;
  const cells = Array.from({ length: pages }, (_, i) =>
    '<div class="gdtm"><div style="width:100px;height:140px;background:transparent url(https://fixture.invalid/t.jpg) -0px">' +
    '<a href="/s/' + i + '"><img src="https://fixture.invalid/' + i + '.jpg"></a></div></div>').join('');
  const scripts = Array.from({ length: 20 }, (_, i) =>
    '<script>var fixture' + i + '="' + 'x'.repeat(250) + '";</script>').join('');
  const html = '<html><head>' + scripts + '</head><body><div id="gdt">' + cells +
    '</div><table class="ptb"><tr><td><a href="?p=0">1</a></td>' +
    '<td><a href="?p=1">2</a></td><td><a href="?p=2">3</a></td></tr></table></body></html>';
  const times = [];
  for (let round = 0; round < 12; round++) {
    const started = Date.now();
    const document = new HtmlDocument(html);
    try {
      const thumbs = document.querySelectorAll('div.gdtm > div');
      if (thumbs.length !== pages || document.querySelectorAll('div#gdt a').length !== pages ||
        document.querySelectorAll('table.ptb > tbody > tr > td > a').length !== 3) {
        throw new Error('HTML reader fixture result mismatch');
      }
      for (const selector of ['div.gdtl > a > img', 'div.gt100 > a > div', 'div.gt200 > a > div']) {
        if (document.querySelectorAll(selector).length !== 0) { throw new Error('Unexpected thumbnail match'); }
      }
      for (const thumb of thumbs) {
        if (!thumb.attributes.style.includes('width:100px')) { throw new Error('Attribute mismatch'); }
      }
      if (!document.querySelector('script').text.includes('fixture0')) { throw new Error('First match mismatch'); }
    } finally { document.dispose(); }
    times.push(Date.now() - started);
  }
  const sorted = times.slice().sort((a, b) => a - b);
  return JSON.stringify({ rounds: times.length, thumbnails: pages, htmlBytes: html.length,
    medianMs: (sorted[5] + sorted[6]) / 2, maxMs: sorted[sorted.length - 1], samplesMs: times });
})();
