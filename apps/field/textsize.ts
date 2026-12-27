// Field app: text size picked by each person on their phone, and no pinch or double-tap zoom.
// The styles use pixel sizes, so the whole page is scaled; the layout is fluid and reflows at the larger sizes.
import './textsize.css';

const KEY = 'uinmgm-field-text';
export type TextSize = '' | 'l' | 'xl';
export const textSize = (): TextSize => (localStorage.getItem(KEY) as TextSize | null) ?? '';
export function setTextSize(v: TextSize) {
  if (v) localStorage.setItem(KEY, v); else localStorage.removeItem(KEY);
  apply();
}
function apply() {
  const v = textSize();
  if (v) document.documentElement.dataset.text = v; else delete document.documentElement.dataset.text;
}

// iPhone ignores the viewport's no-zoom setting, so stop its pinch gesture here
for (const ev of ['gesturestart', 'gesturechange', 'gestureend']) document.addEventListener(ev, (e) => e.preventDefault(), { passive: false });
// two fingers on the screen: no pinch zoom (Android and iPhone)
document.addEventListener('touchmove', (e) => { if (e.touches.length > 1) e.preventDefault(); }, { passive: false });
apply();
