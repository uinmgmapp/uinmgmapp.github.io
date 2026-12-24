// Code 128 (set B) barcode drawn as SVG, for employee numbers on the ID card.
// Built with SVG elements (no inline styles), so the strict CSP holds.

// Bar and space widths for each symbol value 0..106 (106 = stop, which has an extra bar).
const P = [
  '212222', '222122', '222221', '121223', '121322', '131222', '122213', '122312', '132212', '221213', '221312', '231212', '112232', '122132',
  '122231', '113222', '123122', '123221', '223211', '221132', '221231', '213212', '223112', '312131', '311222', '321122', '321221', '312212',
  '322112', '322211', '212123', '212321', '232121', '111323', '131123', '131321', '112313', '132113', '132311', '211313', '231113', '231311',
  '112133', '112331', '132131', '113123', '113321', '133121', '313121', '211331', '231131', '213113', '213311', '213131', '311123', '311321',
  '331121', '312113', '312311', '332111', '314111', '221411', '431111', '111224', '111422', '121124', '121421', '141122', '141221', '112214',
  '112412', '122114', '122411', '142112', '142211', '241211', '221114', '413111', '241112', '134111', '111242', '121142', '121241', '114212',
  '124112', '124211', '411212', '421112', '421211', '212141', '214121', '412121', '111143', '111341', '131141', '114113', '114311', '411113',
  '411311', '113141', '114131', '311141', '411131', '211412', '211214', '211232', '2331112',
];

/** An SVG barcode of text (printable ASCII), or null if it has other characters. */
export function code128(text: string, height = 46): SVGSVGElement | null {
  if (!text || /[^\x20-\x7e]/.test(text)) return null;
  const vals = [104, ...[...text].map((c) => c.charCodeAt(0) - 32)];
  const check = vals.reduce((s, v, i) => s + v * (i === 0 ? 1 : i), 0) % 103;
  const widths = [...vals, check, 106].map((v) => P[v]).join('');
  const quiet = 10;
  const total = [...widths].reduce((s, w) => s + Number(w), 0) + quiet * 2;
  const NS = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(NS, 'svg');
  svg.setAttribute('viewBox', `0 0 ${total} ${height}`);
  svg.setAttribute('preserveAspectRatio', 'none');
  svg.setAttribute('class', 'barcode');
  svg.setAttribute('role', 'img');
  svg.setAttribute('aria-label', text);
  let x = quiet;
  [...widths].forEach((w, i) => {
    const n = Number(w);
    if (i % 2 === 0) {
      const r = document.createElementNS(NS, 'rect');
      r.setAttribute('x', String(x)); r.setAttribute('y', '0'); r.setAttribute('width', String(n)); r.setAttribute('height', String(height));
      svg.appendChild(r);
    }
    x += n;
  });
  return svg;
}
