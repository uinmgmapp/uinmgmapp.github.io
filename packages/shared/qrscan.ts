import jsQR from 'jsqr';
import { h } from './ui';

type Detector = { detect: (src: CanvasImageSource) => Promise<{ rawValue: string }[]> };

/**
 * Opens the back camera and returns the first QR code it reads, or null if closed.
 * Uses the browser's own reader where there is one (Chrome on Android) and a
 * bundled reader everywhere else (iPhone Safari has no built-in one, which is why
 * scanning used to stop before the camera opened). Throws if the camera can't open.
 */
export async function scanQr(closeLabel: string): Promise<string | null> {
  if (!navigator.mediaDevices?.getUserMedia) throw new Error('no-camera');
  const stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: { ideal: 'environment' } }, audio: false });
  const video = h('video', { playsinline: true, muted: true, autoplay: true, class: 'scanv' });
  video.srcObject = stream; video.muted = true;
  const BD = (window as unknown as { BarcodeDetector?: new (o: { formats: string[] }) => Detector }).BarcodeDetector;
  let det: Detector | null = null;
  try { if (BD) det = new BD({ formats: ['qr_code'] }); } catch { det = null; }
  const canvas = document.createElement('canvas');
  const cx = canvas.getContext('2d', { willReadFrequently: true });
  return new Promise((resolve) => {
    let done = false;
    const finish = (v: string | null) => {
      if (done) return;
      done = true; stream.getTracks().forEach((tr) => tr.stop());
      if (dlg.open) dlg.close();
      dlg.remove(); resolve(v);
    };
    const dlg = h('dialog', { class: 'sheet', oncancel: () => finish(null) }, h('div', { class: 'bd' }, video),
      h('div', { class: 'ft' }, h('button', { type: 'button', class: 'btn', onclick: () => finish(null) }, closeLabel)));
    document.body.appendChild(dlg); dlg.showModal();
    const tick = async () => {
      if (done) return;
      if (video.readyState >= 2 && video.videoWidth) {
        try {
          if (det) {
            const f = await det.detect(video);
            if (f.length) { finish(f[0].rawValue); return; }
          } else if (cx) {
            const w = Math.min(video.videoWidth, 720), hgt = Math.round(video.videoHeight * (w / video.videoWidth));
            canvas.width = w; canvas.height = hgt;
            cx.drawImage(video, 0, 0, w, hgt);
            const img = cx.getImageData(0, 0, w, hgt);
            const r = jsQR(img.data, w, hgt, { inversionAttempts: 'dontInvert' });
            if (r?.data) { finish(r.data); return; }
          }
        } catch { /* frame not ready */ }
      }
      setTimeout(tick, 200);
    };
    video.play().catch(() => { /* autoplay with playsinline still starts on tap */ }).finally(tick);
  });
}
