// Lessons: a course's narrated slideshow (or uploaded video) in sections, with quiz stops between sections.
// The Training Team builds it in the lesson editor; people play it from the course's learning page.
import { sb, errText } from '../../packages/shared/supabase';
import { h, toast } from '../../packages/shared/ui';
import { lang } from '../../packages/shared/i18n';
import { card, field } from '../../packages/shared/shell';

export type Slide = { id: string; sort?: number; layout: 'title' | 'points' | 'picture' | 'quote' | 'full'; heading: string; heading_th: string | null; body: string | null; body_th: string | null;
  script: string | null; script_th: string | null; image_path: string | null; audio_en: string | null; audio_th: string | null; audio_en_for: string | null; audio_th_for: string | null };
export type Section = { id: string; sort?: number; title: string; title_th: string | null; stop_en: number | null; stop_th: number | null; questions_n: number; passed: boolean; slides: Slide[] };
export type Lesson = { course_id: string; mode: 'slides' | 'video'; video_en: string | null; video_th: string | null; voice_en: boolean; voice_th: boolean; final_n: number; sections: Section[] };
export type LessonInfo = { course_id: string; mode: string; sections_n: number; slides_n: number; stop_questions_n: number; updated_at: string };
type StopQ = { id: string; text: string; text_th: string | null; multi: boolean; options: { key: string; en: string; th: string | null }[] };
type L = 'en' | 'th';

const T = {
  en: {
    play: 'Play', pause: 'Pause', prev: 'Previous slide', next: 'Next slide', text: 'Text', lessonDone: 'You finished the lesson', finalNext: 'Now take the final test. You need to pass it to finish the course.',
    noFinal: 'You have watched every section.', takeFinal: 'Take the final test', watchAgain: 'Watch from the start', stopTitle: 'Quiz stop', stopHelp: 'Answer these to go on with the lesson. Every answer must be right.',
    check: 'Check my answers', wrongN: '{n} of {t} not right yet. Look at the marked questions and try again.', stopPassed: 'Well done. On to the next part.', againSection: 'Watch this section again',
    locked: 'Finish the quiz stop before this section', noThaiVoice: 'This device has no voice for this language, so read the text below.', slideOf: 'Slide {a} of {b}', startLesson: 'Start the lesson',
    sectionWord: 'Section', allPassed: 'Every quiz stop passed', stopsLeft: '{n} quiz stops to go', noSlides: 'This lesson has no slides yet.', noVideo: 'No video uploaded yet.',
    pickAll: 'tick every right answer', resume: 'Pick up where you left off', lessonWord: 'Lesson', missingAnswer: 'Answer every question first.',
    // editor
    edLesson: 'Lesson', edHelp: 'Build the lesson in sections. Each section has slides with a Thai and English script that is read out, and can end with a quiz stop: questions people must answer right before the lesson goes on. Questions outside the sections are the final test.',
    noLesson: 'No lesson yet. A lesson is a narrated slideshow or video in sections, with quiz stops between them.', buildLesson: 'Build a lesson', editLesson: 'Edit lesson', preview: 'Preview',
    sectionsN: 'sections', slidesN: 'slides', stopQsN: 'quiz stop questions', modeF: 'Lesson type', mode_slides: 'Slides with narration', mode_video: 'Uploaded video',
    voiceEn: 'Read the English script with the device\'s voice when a slide has no audio file', voiceTh: 'Read the Thai script with the device\'s voice when a slide has no audio file',
    videoEn: 'English video (MP4)', videoTh: 'Thai video (MP4)', videoHelp: 'Up to 50 MB. People see the video in their language, or the other one if theirs is missing.',
    stopAtEn: 'Quiz stop at, English video (m:ss)', stopAtTh: 'Quiz stop at, Thai video (m:ss)', stopAtHelp: 'Where this section ends in the video. Leave empty for no stop.',
    addSection: 'Section', addSlide: 'Slide', secTitle: 'Section title', secTitleTh: 'Section title (Thai)', layout: 'Layout', lay_title: 'Title', lay_points: 'Points', lay_picture: 'Picture and points', lay_quote: 'Big statement', lay_full: 'Uploaded slide (whole page)',
    heading: 'Heading', headingTh: 'Heading (Thai)', points: 'Points (one per line)', pointsTh: 'Points in Thai (one per line)', script: 'Script read out (English)', scriptTh: 'Script read out (Thai)',
    picture: 'Picture', pictureHelp: 'PNG, JPG or WebP, up to 5 MB.', removePic: 'Remove picture', audioEn: 'English audio file', audioTh: 'Thai audio file', audioHelp: 'MP3, M4A or WAV. Plays instead of the device\'s voice.',
    removeAudio: 'Remove audio', listen: 'Listen', stale: 'The script changed since this audio was added.', stopQs: 'Quiz stop', noStopQs: 'No quiz stop. Add questions to make people answer them before the next section.',
    addQ: 'Question', saveFirst: 'Save the lesson first, then add quiz stop questions to this section.', saveLesson: 'Save lesson', unsaved: 'Not saved yet', savedOk: 'Lesson saved',
    leave: 'Leave without saving your changes?', removeSec: 'Remove this section and its quiz stop questions?', removeSlide: 'Remove this slide?', back: 'Back to course',
    up: 'Move up', down: 'Move down', remove: 'Remove', copy: 'Copy', uploaded: 'Uploaded', fileBad: 'That file type or size is not allowed here.', uploading: 'Uploading…', chars: 'characters',
    finalCard: 'Final test', deleteLesson: 'Remove the lesson', deleteAsk: 'Remove the whole lesson, its slides and quiz stop questions? Files stay in storage.', untitled: '(no heading)',
    edHelpLearner: 'Watch the lesson and answer the quiz stops along the way. When you finish, take the final test. A pass finishes this course for you.',
    secFor: 'Section {n}', slideN: 'Slide {n}', hasAudio: 'audio', hasPic: 'picture', script0: 'no script',
    upSlides: 'Upload slides', upSlidesHelp: 'Add your own slides to this section: a PDF, or slide pictures (PNG or JPG). From PowerPoint, Keynote, Google Slides or Canva, save or download as PDF first. Each page becomes a slide; then add its English and Thai script.',
    upReading: 'Reading page {a} of {b}…', upSending: 'Uploading slide {a} of {b}…', upDone: '{n} slides added. Add a script to each, then save the lesson.', upTooMany: 'This PDF has {n} pages. Up to 100 pages at a time.',
    upFail: 'Could not read that file. Save it again as PDF and try once more.', upPdfText: 'Text on this page:',
  },
  th: {
    play: 'เล่น', pause: 'หยุดชั่วคราว', prev: 'สไลด์ก่อนหน้า', next: 'สไลด์ถัดไป', text: 'ข้อความ', lessonDone: 'คุณเรียนบทเรียนจบแล้ว', finalNext: 'ต่อไปทำแบบทดสอบท้ายบท ต้องผ่านจึงจะจบหลักสูตร',
    noFinal: 'คุณดูครบทุกส่วนแล้ว', takeFinal: 'ทำแบบทดสอบท้ายบท', watchAgain: 'ดูใหม่ตั้งแต่ต้น', stopTitle: 'คำถามระหว่างบท', stopHelp: 'ตอบคำถามเหล่านี้เพื่อเรียนต่อ ต้องตอบถูกทุกข้อ',
    check: 'ตรวจคำตอบ', wrongN: 'ยังไม่ถูก {n} จาก {t} ข้อ ดูข้อที่ทำเครื่องหมายไว้แล้วลองอีกครั้ง', stopPassed: 'เยี่ยมมาก ไปต่อส่วนถัดไป', againSection: 'ดูส่วนนี้อีกครั้ง',
    locked: 'ตอบคำถามระหว่างบทก่อนถึงส่วนนี้', noThaiVoice: 'อุปกรณ์นี้ไม่มีเสียงอ่านภาษานี้ โปรดอ่านข้อความด้านล่าง', slideOf: 'สไลด์ {a} จาก {b}', startLesson: 'เริ่มบทเรียน',
    sectionWord: 'ส่วนที่', allPassed: 'ผ่านคำถามระหว่างบทครบแล้ว', stopsLeft: 'เหลือคำถามระหว่างบท {n} จุด', noSlides: 'บทเรียนนี้ยังไม่มีสไลด์', noVideo: 'ยังไม่ได้อัปโหลดวิดีโอ',
    pickAll: 'เลือกทุกคำตอบที่ถูก', resume: 'เรียนต่อจากที่ค้างไว้', lessonWord: 'บทเรียน', missingAnswer: 'ตอบให้ครบทุกข้อก่อน',
    edLesson: 'บทเรียน', edHelp: 'สร้างบทเรียนเป็นส่วน ๆ แต่ละส่วนมีสไลด์พร้อมบทบรรยายภาษาไทยและอังกฤษที่อ่านออกเสียง และจบด้วยคำถามระหว่างบทที่ต้องตอบถูกก่อนเรียนต่อได้ คำถามที่ไม่อยู่ในส่วนใดคือแบบทดสอบท้ายบท',
    noLesson: 'ยังไม่มีบทเรียน บทเรียนคือสไลด์พร้อมเสียงบรรยายหรือวิดีโอ แบ่งเป็นส่วน ๆ และมีคำถามคั่นระหว่างส่วน', buildLesson: 'สร้างบทเรียน', editLesson: 'แก้ไขบทเรียน', preview: 'ดูตัวอย่าง',
    sectionsN: 'ส่วน', slidesN: 'สไลด์', stopQsN: 'คำถามระหว่างบท', modeF: 'รูปแบบบทเรียน', mode_slides: 'สไลด์พร้อมเสียงบรรยาย', mode_video: 'วิดีโอที่อัปโหลด',
    voiceEn: 'ใช้เสียงของอุปกรณ์อ่านบทภาษาอังกฤษเมื่อสไลด์ไม่มีไฟล์เสียง', voiceTh: 'ใช้เสียงของอุปกรณ์อ่านบทภาษาไทยเมื่อสไลด์ไม่มีไฟล์เสียง',
    videoEn: 'วิดีโอภาษาอังกฤษ (MP4)', videoTh: 'วิดีโอภาษาไทย (MP4)', videoHelp: 'ไม่เกิน 50 MB ผู้เรียนจะเห็นวิดีโอภาษาของตน หรืออีกภาษาหนึ่งถ้าไม่มี',
    stopAtEn: 'จุดหยุดถามในวิดีโอภาษาอังกฤษ (น:วว)', stopAtTh: 'จุดหยุดถามในวิดีโอภาษาไทย (น:วว)', stopAtHelp: 'เวลาที่ส่วนนี้จบในวิดีโอ เว้นว่างถ้าไม่ต้องหยุด',
    addSection: 'ส่วน', addSlide: 'สไลด์', secTitle: 'ชื่อส่วน', secTitleTh: 'ชื่อส่วน (ไทย)', layout: 'รูปแบบ', lay_title: 'หัวเรื่อง', lay_points: 'หัวข้อย่อย', lay_picture: 'ภาพและหัวข้อย่อย', lay_quote: 'ข้อความเด่น', lay_full: 'สไลด์ที่อัปโหลด (ทั้งหน้า)',
    heading: 'หัวเรื่อง (อังกฤษ)', headingTh: 'หัวเรื่อง (ไทย)', points: 'หัวข้อย่อย (อังกฤษ บรรทัดละข้อ)', pointsTh: 'หัวข้อย่อย (ไทย บรรทัดละข้อ)', script: 'บทบรรยาย (อังกฤษ)', scriptTh: 'บทบรรยาย (ไทย)',
    picture: 'ภาพ', pictureHelp: 'PNG, JPG หรือ WebP ไม่เกิน 5 MB', removePic: 'เอาภาพออก', audioEn: 'ไฟล์เสียงภาษาอังกฤษ', audioTh: 'ไฟล์เสียงภาษาไทย', audioHelp: 'MP3, M4A หรือ WAV เล่นแทนเสียงของอุปกรณ์',
    removeAudio: 'เอาเสียงออก', listen: 'ฟัง', stale: 'บทบรรยายเปลี่ยนไปหลังจากใส่ไฟล์เสียงนี้', stopQs: 'คำถามระหว่างบท', noStopQs: 'ยังไม่มีคำถาม เพิ่มคำถามเพื่อให้ผู้เรียนตอบก่อนไปส่วนถัดไป',
    addQ: 'คำถาม', saveFirst: 'บันทึกบทเรียนก่อน แล้วจึงเพิ่มคำถามระหว่างบทในส่วนนี้', saveLesson: 'บันทึกบทเรียน', unsaved: 'ยังไม่ได้บันทึก', savedOk: 'บันทึกบทเรียนแล้ว',
    leave: 'ออกโดยไม่บันทึกการแก้ไข?', removeSec: 'ลบส่วนนี้และคำถามระหว่างบทของส่วนนี้?', removeSlide: 'ลบสไลด์นี้?', back: 'กลับไปที่หลักสูตร',
    up: 'เลื่อนขึ้น', down: 'เลื่อนลง', remove: 'ลบ', copy: 'คัดลอก', uploaded: 'อัปโหลดแล้ว', fileBad: 'ไม่รับไฟล์ชนิดหรือขนาดนี้', uploading: 'กำลังอัปโหลด…', chars: 'ตัวอักษร',
    finalCard: 'แบบทดสอบท้ายบท', deleteLesson: 'ลบบทเรียน', deleteAsk: 'ลบบทเรียนทั้งหมด สไลด์ และคำถามระหว่างบท? ไฟล์ยังอยู่ในที่เก็บ', untitled: '(ไม่มีหัวเรื่อง)',
    edHelpLearner: 'ดูบทเรียนและตอบคำถามระหว่างบทไปตามลำดับ เมื่อจบแล้วทำแบบทดสอบท้ายบท ถ้าผ่านถือว่าจบหลักสูตรนี้',
    secFor: 'ส่วนที่ {n}', slideN: 'สไลด์ {n}', hasAudio: 'เสียง', hasPic: 'ภาพ', script0: 'ไม่มีบท',
    upSlides: 'อัปโหลดสไลด์', upSlidesHelp: 'เพิ่มสไลด์ของคุณเองในส่วนนี้: ไฟล์ PDF หรือภาพสไลด์ (PNG หรือ JPG) จาก PowerPoint, Keynote, Google Slides หรือ Canva ให้บันทึกหรือดาวน์โหลดเป็น PDF ก่อน แต่ละหน้าจะเป็นหนึ่งสไลด์ แล้วเพิ่มบทอ่านภาษาอังกฤษและภาษาไทย',
    upReading: 'กำลังอ่านหน้า {a} จาก {b}…', upSending: 'กำลังอัปโหลดสไลด์ {a} จาก {b}…', upDone: 'เพิ่มแล้ว {n} สไลด์ เพิ่มบทอ่านในแต่ละสไลด์ แล้วบันทึกบทเรียน', upTooMany: 'PDF นี้มี {n} หน้า อัปโหลดได้ครั้งละไม่เกิน 100 หน้า',
    upFail: 'อ่านไฟล์นี้ไม่ได้ ลองบันทึกเป็น PDF ใหม่แล้วลองอีกครั้ง', upPdfText: 'ข้อความในหน้านี้:',
  },
};
type LK = keyof typeof T.en;
export const lx = (k: LK) => T[lang][k];
const lxIn = (l: L, k: LK) => T[l][k];
const pick = (en: string | null | undefined, th: string | null | undefined, l: L) => (l === 'th' ? (th || en) : (en || th)) ?? '';
const BUCKET = 'trn-lessons';

async function rpc<T = unknown>(fn: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await sb.rpc(fn, args);
  if (error) { toast(errText(error), 'err'); throw error; }
  return data as T;
}

export async function loadLesson(courseId: string): Promise<Lesson | null> {
  return await rpc<Lesson | null>('trn_lesson', { p_course: courseId });
}

const urlCache = new Map<string, { url: string; at: number }>();
async function signed(paths: (string | null | undefined)[]) {
  const need = [...new Set(paths.filter((p): p is string => Boolean(p)))].filter((p) => !urlCache.has(p) || Date.now() - urlCache.get(p)!.at > 50 * 60e3);
  if (need.length) {
    const { data } = await sb.storage.from(BUCKET).createSignedUrls(need, 3600);
    for (const r of data ?? []) if (r.path && r.signedUrl) urlCache.set(r.path, { url: r.signedUrl, at: Date.now() });
  }
}
const url = (p: string | null | undefined) => (p ? urlCache.get(p)?.url ?? '' : '');

export async function hashText(s: string | null | undefined) {
  const b = await crypto.subtle.digest('SHA-256', new TextEncoder().encode((s ?? '').trim()));
  return [...new Uint8Array(b)].slice(0, 16).map((x) => x.toString(16).padStart(2, '0')).join('');
}

// ---------- the device's voice ----------
function voiceFor(l: L): SpeechSynthesisVoice | null {
  if (!('speechSynthesis' in window)) return null;
  const vs = speechSynthesis.getVoices().filter((v) => v.lang.toLowerCase().replace('_', '-').startsWith(l));
  return vs.find((v) => /google|premium|enhanced|natural|neural/i.test(v.name)) ?? vs.find((v) => v.localService) ?? vs[0] ?? null;
}
if ('speechSynthesis' in window) { speechSynthesis.getVoices(); speechSynthesis.addEventListener?.('voiceschanged', () => speechSynthesis.getVoices()); }
/** Speak in short pieces (some browsers cut long speech off). Resolves when done; false when there is no voice. */
export function speak(text: string, l: L, isLive: () => boolean): Promise<boolean> {
  const v = voiceFor(l);
  if (!v || !text.trim()) return Promise.resolve(false);
  const parts = text.replace(/\s+/g, ' ').split(/(?<=[.!?…])\s+|(?<=[ๆฯ])\s+/).flatMap((p) => {
    const out: string[] = []; let s = p.trim();
    while (s.length > 220) { const cut = s.lastIndexOf(' ', 220); out.push(s.slice(0, cut > 60 ? cut : 220)); s = s.slice(cut > 60 ? cut : 220).trim(); }
    if (s) out.push(s); return out;
  });
  return new Promise((res) => {
    let i = 0;
    const nextPart = () => {
      if (!isLive()) { res(true); return; }
      if (i >= parts.length) { res(true); return; }
      const u = new SpeechSynthesisUtterance(parts[i++]); u.voice = v; u.lang = v.lang; u.rate = l === 'th' ? 1 : 0.98;
      u.onend = nextPart; u.onerror = nextPart;
      speechSynthesis.speak(u);
    };
    speechSynthesis.cancel(); nextPart();
  });
}

// ---------- slide drawing ----------
export function drawSlide(x: Slide, l: L, secTitle: string) {
  const head = pick(x.heading, x.heading_th, l);
  const pts = pick(x.body, x.body_th, l).split('\n').map((s) => s.trim()).filter(Boolean);
  const kids: (Node | null)[] = [];
  if (x.layout === 'full') return h('div', { class: 'ls ls-full' }, x.image_path && url(x.image_path) ? h('img', { src: url(x.image_path), alt: head }) : h('div', { class: 'ls-kick' }, head));
  if (x.layout === 'title') kids.push(h('div', { class: 'ls-title' }, h('div', { class: 'ls-kick' }, secTitle), h('h2', null, head), pts.length ? h('p', null, pts.join(' ')) : null));
  else if (x.layout === 'quote') kids.push(h('div', { class: 'ls-quote' }, h('div', { class: 'ls-big' }, pts.join(' ') || head), pts.length && head ? h('div', { class: 'ls-by' }, head) : null));
  else {
    const list = pts.length ? h('ul', null, pts.map((p) => h('li', null, p))) : null;
    const pic = x.layout === 'picture' && x.image_path && url(x.image_path) ? h('img', { src: url(x.image_path), alt: '' }) : null;
    kids.push(h('div', { class: 'ls-kick' }, secTitle), h('h2', null, head), pic ? h('div', { class: 'ls-two' }, h('div', { class: 'ls-pic' }, pic), list) : list);
  }
  if (x.layout !== 'picture' && x.image_path && url(x.image_path)) kids.push(h('img', { class: 'ls-corner', src: url(x.image_path), alt: '' }));
  return h('div', { class: `ls ls-${x.layout}` }, kids);
}

const barEl = (pc: number) => { const i = h('i'); i.style.width = pc + '%'; return h('div', { class: 'bar lp-bar' }, i); };

// ---------- the player ----------
const players = new Map<string, { el: HTMLElement; stop: () => void }>();
export function stopPlayers() { players.forEach((p) => p.stop()); }
export function forgetPlayer(courseId: string) { players.get(courseId)?.stop(); players.delete(courseId); }

/** The lesson player for one course. The same element is kept while the page re-draws, so playing carries on. */
export function lessonPlayer(ls: Lesson, opts: { onFinal: () => void; title: string }): HTMLElement {
  const had = players.get(ls.course_id);
  if (had) return had.el;
  let l: L = lang;
  const secs = ls.mode === 'slides' ? ls.sections.filter((s) => s.slides.length || (s.questions_n && !s.passed)) : ls.sections;
  // start at the first section whose quiz stop is not passed
  let si = Math.max(0, secs.findIndex((s) => s.questions_n > 0 && !s.passed)); if (secs.every((s) => !s.questions_n || s.passed)) si = 0;
  let xi = 0, playing = false, token = 0, showText = true, mode: 'slide' | 'stop' | 'done' | 'intro' = 'intro';
  const audio = new Audio(); audio.preload = 'auto';
  const stage = h('div', { class: 'lp-stage' });
  const cap = h('div', { class: 'lp-cap' });
  const chips = h('div', { class: 'stages lp-chips' });
  const ctl = h('div', { class: 'lp-ctl' });
  const below = h('div', { class: 'lp-below' });
  const langBtn = h('div', { class: 'lp-lang' }, (['en', 'th'] as L[]).map((k) => h('button', { type: 'button', 'data-l': k, onclick: () => { l = k; stopNow(); draw(); } }, k === 'en' ? 'EN' : 'ไทย')));
  const el = h('div', { class: 'lp' }, h('div', { class: 'lp-top' }, chips, langBtn), stage, ctl, cap, below);
  const unlocked = (i: number) => secs.slice(0, i).every((s) => !s.questions_n || s.passed);
  const stopNow = () => { token++; playing = false; audio.pause(); if ('speechSynthesis' in window) speechSynthesis.cancel(); vid?.pause(); };
  players.set(ls.course_id, { el, stop: stopNow });
  let vid: HTMLVideoElement | null = null;

  const drawChips = () => {
    chips.replaceChildren(...secs.map((s, i) => h('button', { type: 'button', class: `st${i === si && mode !== 'done' ? ' on' : ''}${s.questions_n && s.passed ? ' done' : ''}`, disabled: !unlocked(i) || undefined,
      title: unlocked(i) ? '' : lxIn(l, 'locked'), onclick: () => { stopNow(); si = i; xi = 0; mode = 'slide'; if (vid) seekTo(sectionStart(i)); draw(); } },
      `${i + 1}. ${pick(s.title, s.title_th, l)}${s.questions_n ? (s.passed ? ' ✓' : unlocked(i) ? '' : ' 🔒') : ''}`)));
    langBtn.querySelectorAll('button').forEach((b) => b.classList.toggle('on', b.getAttribute('data-l') === l));
  };
  const cur = () => secs[si]?.slides[xi];
  const drawCtl = () => {
    if (mode !== 'slide' || ls.mode === 'video') { ctl.replaceChildren(); return; }
    const n = secs[si].slides.length;
    ctl.replaceChildren(
      h('button', { type: 'button', class: 'btn', title: lxIn(l, 'prev'), disabled: (si === 0 && xi === 0) || undefined, onclick: () => go(-1) }, '◀'),
      h('button', { type: 'button', class: 'btn p lp-play', onclick: () => (playing ? (stopNow(), drawCtl()) : run()) }, playing ? '❚❚ ' + lxIn(l, 'pause') : '▶ ' + lxIn(l, 'play')),
      h('button', { type: 'button', class: 'btn', title: lxIn(l, 'next'), onclick: () => go(1) }, '▶'),
      h('span', { class: 'xs mut grow' }, lxIn(l, 'slideOf').replace('{a}', String(xi + 1)).replace('{b}', String(n))),
      h('button', { type: 'button', class: `btn sm${showText ? ' on' : ''}`, onclick: () => { showText = !showText; drawCap(); drawCtl(); } }, lxIn(l, 'text')),
      barEl(Math.round(((xi + 1) / n) * 100)));
  };
  const drawCap = (note?: string) => {
    const x = cur();
    cap.hidden = mode !== 'slide' || ls.mode === 'video' || (!showText && !note);
    cap.replaceChildren(...[note ? h("div", { class: "xs amb" }, note) : null, showText && x ? h("div", null, pick(x.script, x.script_th, l)) : null].filter((n): n is HTMLDivElement => Boolean(n)));
  };

  const draw = () => {
    drawChips(); below.replaceChildren();
    if (!secs.length) { stage.replaceChildren(h('div', { class: 'lp-msg' }, lxIn(l, ls.mode === 'video' ? 'noVideo' : 'noSlides'))); ctl.replaceChildren(); cap.hidden = true; return; }
    if (ls.mode === 'video') { drawVideo(); return; }
    if (mode === 'intro') {
      const started = secs.some((s) => s.passed);
      stage.replaceChildren(h('div', { class: 'lp-msg' }, h('div', { class: 'lp-kick' }, lxIn(l, 'lessonWord')), h('h2', null, opts.title),
        h('button', { type: 'button', class: 'btn p lp-big', onclick: () => { mode = 'slide'; run(); } }, '▶ ' + lxIn(l, started ? 'resume' : 'startLesson'))));
      ctl.replaceChildren(); cap.hidden = true; return;
    }
    if (mode === 'done') { drawDone(); return; }
    if (mode === 'stop') return;
    const s = secs[si];
    if (!s.slides.length) { void openStop(s); return; }
    stage.replaceChildren(drawSlide(s.slides[xi], l, pick(s.title, s.title_th, l)));
    drawCtl(); drawCap();
  };

  const go = (d: number) => {
    const was = playing; stopNow();
    const s = secs[si];
    if (d < 0) { if (xi > 0) xi--; else if (si > 0 && secs[si - 1].slides.length) { si--; xi = secs[si].slides.length - 1; } draw(); if (was) void run(); return; }
    if (xi < s.slides.length - 1) { xi++; draw(); if (was) void run(); return; }
    endOfSection(was);
  };
  const endOfSection = (autoplay = false) => {
    const s = secs[si];
    if (s.questions_n && !s.passed) { void openStop(s); return; }
    if (si < secs.length - 1) { si++; xi = 0; mode = 'slide'; draw(); if (autoplay) void run(); return; }
    mode = 'done'; draw();
  };

  const run = async () => {
    stopNow(); mode = 'slide'; playing = true; draw();
    const my = ++token; const live = () => my === token;
    const x = cur(); if (!x) return;
    const a = l === 'th' ? x.audio_th : x.audio_en;
    let narrated = false;
    if (a) {
      await signed([a]);
      if (url(a) && live()) {
        audio.src = url(a);
        narrated = await new Promise<boolean>((res) => { audio.onended = () => res(true); audio.onerror = () => res(false); audio.play().catch(() => res(false)); });
      }
    }
    if (!narrated && live() && (l === 'th' ? ls.voice_th : ls.voice_en)) {
      const txt = pick(x.script, x.script_th, l) || [pick(x.heading, x.heading_th, l), pick(x.body, x.body_th, l)].join('. ');
      narrated = await speak(txt, l, live);
      if (!narrated && live()) drawCap(lxIn(l, 'noThaiVoice'));
    }
    if (!live()) return;
    if (!narrated) { playing = false; drawCtl(); return; } // nothing read out: people read and press next
    await new Promise((r) => setTimeout(r, 700));
    if (!live()) return;
    const s = secs[si];
    if (xi < s.slides.length - 1) { xi++; void run(); return; }
    playing = false; endOfSection(true);
  };

  // ---- quiz stop ----
  const openStop = async (s: Section) => {
    stopNow(); mode = 'stop'; drawChips(); ctl.replaceChildren(); cap.hidden = true;
    let qs: StopQ[];
    try { qs = await rpc<StopQ[]>('trn_stop_questions', { p_section: s.id }); } catch { return; }
    const picks = new Map<string, Set<string>>();
    const boxes = new Map<string, HTMLElement>();
    const msg = h('div', { class: 'lp-res' });
    const qEls = qs.map((q, i) => {
      const box = h('div', { class: 'qz' }, h('div', { class: 'qzq' }, `${i + 1}. ${pick(q.text, q.text_th, l)}`, q.multi ? h('span', { class: 'xs mut' }, ` (${lxIn(l, 'pickAll')})`) : null),
        q.options.map((o) => {
          const inp = h('input', { type: q.multi ? 'checkbox' : 'radio', name: 'sq' + q.id, value: o.key }) as HTMLInputElement;
          inp.addEventListener('change', () => { const set = q.multi ? (picks.get(q.id) ?? new Set<string>()) : new Set<string>(); if (inp.checked) set.add(o.key); else set.delete(o.key); picks.set(q.id, set); box.classList.remove('bad'); });
          return h('label', { class: 'chk qzo' }, inp, ' ', pick(o.en, o.th, l));
        }));
      boxes.set(q.id, box); return box;
    });
    const checkBtn = h('button', { type: 'button', class: 'btn p', onclick: async () => {
      if (qs.some((q) => !picks.get(q.id)?.size)) { toast(lxIn(l, 'missingAnswer'), 'err'); return; }
      checkBtn.disabled = true;
      try {
        const r = await rpc<{ passed: boolean; wrong: string[]; total: number; stops_left: number }>('trn_stop_check', { p_section: s.id, p_answers: Object.fromEntries([...picks].map(([k, v]) => [k, [...v]])) });
        boxes.forEach((b, id) => b.classList.toggle('bad', r.wrong.includes(id)));
        if (r.passed) {
          s.passed = true; toast(lxIn(l, 'stopPassed'));
          if (si < secs.length - 1) { si++; xi = 0; mode = 'slide'; if (vid) { mode = 'slide'; draw(); void vid.play().catch(() => {}); } else { draw(); void run(); } }
          else { mode = 'done'; draw(); }
          return;
        }
        msg.textContent = lxIn(l, 'wrongN').replace('{n}', String(r.wrong.length)).replace('{t}', String(r.total)); msg.className = 'lp-res bad';
      } catch { /* shown */ } finally { checkBtn.disabled = false; }
    } }, lxIn(l, 'check'));
    stage.replaceChildren(h('div', { class: 'lp-stop' }, h('div', { class: 'lp-kick' }, `${lxIn(l, 'stopTitle')} · ${pick(s.title, s.title_th, l)}`), h('div', { class: 'xs mut' }, lxIn(l, 'stopHelp')), ...qEls, msg,
      h('div', { class: 'row pad0' }, checkBtn, h('button', { type: 'button', class: 'btn', onclick: () => { xi = 0; mode = 'slide'; if (vid) seekTo(sectionStart(si)); draw(); } }, lxIn(l, 'againSection')))));
  };

  const drawDone = () => {
    stopNow(); ctl.replaceChildren(); cap.hidden = true;
    stage.replaceChildren(h('div', { class: 'lp-msg' }, h('div', { class: 'lp-kick' }, '✓'), h('h2', null, lxIn(l, 'lessonDone')), h('p', null, lxIn(l, ls.final_n ? 'finalNext' : 'noFinal')),
      h('div', { class: 'row pad0 lp-center' }, ls.final_n ? h('button', { type: 'button', class: 'btn p lp-big', onclick: () => opts.onFinal() }, lxIn(l, 'takeFinal')) : null,
        h('button', { type: 'button', class: 'btn', onclick: () => { si = 0; xi = 0; mode = 'slide'; if (vid) seekTo(0); draw(); } }, lxIn(l, 'watchAgain')))));
  };

  // ---- video lessons ----
  const vpath = () => (l === 'th' ? ls.video_th || ls.video_en : ls.video_en || ls.video_th);
  const stopAt = (s: Section) => (l === 'th' && ls.video_th ? s.stop_th : ls.video_en ? s.stop_en : s.stop_th) ?? (l === 'th' ? s.stop_th : s.stop_en);
  const sectionStart = (i: number) => (i === 0 ? 0 : Number(stopAt(secs[i - 1]) ?? 0));
  const seekTo = (t: number) => { if (vid) vid.currentTime = t; };
  const nextStop = () => secs.map((s, i) => ({ s, i, at: stopAt(s) })).find((x) => x.s.questions_n && !x.s.passed && x.at != null);
  let vidFor = '';
  const drawVideo = () => {
    cap.hidden = true; ctl.replaceChildren();
    if (mode === 'done') { drawDone(); return; }
    if (mode === 'stop') return;
    const p = vpath();
    if (!p) { stage.replaceChildren(h('div', { class: 'lp-msg' }, lxIn(l, 'noVideo'))); return; }
    if (vid && vidFor === p) { if (!stage.contains(vid)) stage.replaceChildren(vid); return; }
    vidFor = p;
    vid = h('video', { controls: true, playsinline: true, preload: 'metadata', class: 'lp-video' }) as HTMLVideoElement;
    const v = vid;
    void signed([p]).then(() => { v.src = url(p); });
    v.addEventListener('timeupdate', () => {
      const n = nextStop(); if (!n) return;
      const sIdx = secs.findIndex((s) => v.currentTime < Number(stopAt(s) ?? Infinity)); if (sIdx >= 0 && sIdx !== si) { si = sIdx; drawChips(); }
      if (v.currentTime >= Number(n.at) - 0.15) { v.pause(); v.currentTime = Number(n.at); si = n.i; void openStop(n.s); }
    });
    v.addEventListener('seeking', () => { const n = nextStop(); if (n && v.currentTime > Number(n.at) + 0.3) v.currentTime = Number(n.at); });
    v.addEventListener('ended', () => { if (!nextStop()) { mode = 'done'; draw(); } });
    stage.replaceChildren(v);
  };

  const prep = async () => {
    await signed(ls.sections.flatMap((s) => s.slides.flatMap((x) => [x.image_path])));
    draw();
  };
  void prep();
  draw();
  return el;
}

// ---------- the editor ----------
type Draft = Lesson & { dirty: boolean; saved: Set<string>; openSlide: string | null };
let draft: Draft | null = null;
const blankSlide = (): Slide => ({ id: crypto.randomUUID(), layout: 'points', heading: '', heading_th: null, body: null, body_th: null, script: null, script_th: null,
  image_path: null, audio_en: null, audio_th: null, audio_en_for: null, audio_th_for: null });
const blankSection = (n: number): Section => ({ id: crypto.randomUUID(), title: `Section ${n}`, title_th: `ส่วนที่ ${n}`, stop_en: null, stop_th: null, questions_n: 0, passed: false, slides: [blankSlide()] });
const mmss = (s: number | null) => (s == null ? '' : `${Math.floor(s / 60)}:${String(Math.round(s % 60)).padStart(2, '0')}`);
const fromMmss = (v: string) => { const t = v.trim(); if (!t) return null; const m = t.match(/^(\d+):(\d{1,2}(?:\.\d+)?)$/); return m ? Number(m[1]) * 60 + Number(m[2]) : Number.isFinite(Number(t)) ? Number(t) : null; };

export function editorDirty() { return Boolean(draft?.dirty); }
export function closeEditor() { draft = null; if ('speechSynthesis' in window) speechSynthesis.cancel(); }

type Q = { id: string; section_id: string | null; text: string; text_th: string | null; options: { key: string; en: string; th?: string | null }[]; answer: string[]; active: boolean; sort: number };
export function lessonEditor(courseId: string, server: Lesson | null, ctx: {
  ensureMfa: () => Promise<boolean>; questions: () => Q[]; editQuestion: (sectionId: string, q?: Q) => void; onBack: () => void; onPreview: () => void; onSaved: () => Promise<void>; rerender: () => void;
  /** Training only: turn a PDF into page pictures. Left out where the lesson is only played. */
  readPdf?: (f: File, onPage: (n: number, total: number) => void) => Promise<{ blob: Blob; text: string }[]>;
}): HTMLElement[] {
  if (!draft || draft.course_id !== courseId) {
    const base: Lesson = server ? structuredClone(server) : { course_id: courseId, mode: 'slides', video_en: null, video_th: null, voice_en: true, voice_th: true, final_n: 0, sections: [blankSection(1)] };
    draft = { ...base, dirty: !server, saved: new Set((server?.sections ?? []).map((s) => s.id)), openSlide: null };
  }
  const D = draft;
  const touch = () => { D.dirty = true; status.textContent = lx('unsaved'); status.hidden = false; };
  const status = h('span', { class: 'pill amb', hidden: !D.dirty || undefined }, lx('unsaved'));
  void signed(D.sections.flatMap((s) => s.slides.map((x) => x.image_path))).then(() => document.querySelectorAll<HTMLImageElement>('img[data-p]').forEach((i) => { i.src = url(i.dataset.p); }));

  const save = async () => {
    if (!(await ctx.ensureMfa())) return;
    try {
      const r = await rpc<Lesson>('trn_lesson_save', { p: { course_id: courseId, mode: D.mode, video_en: D.video_en, video_th: D.video_th, voice_en: D.voice_en, voice_th: D.voice_th,
        sections: D.sections.map((s) => ({ ...s, slides: s.slides })) } });
      draft = { ...structuredClone(r), dirty: false, saved: new Set(r.sections.map((s) => s.id)), openSlide: D.openSlide };
      forgetPlayer(courseId); toast(lx('savedOk')); await ctx.onSaved();
    } catch { /* shown */ }
  };

  const upload = async (f: File, kind: 'image' | 'audio' | 'video'): Promise<string | null> => {
    const ok = kind === 'image' ? /^image\/(png|jpeg|webp)$/.test(f.type) && f.size <= 5e6
      : kind === 'audio' ? /^audio\/(mpeg|mp3|mp4|x-m4a|wav|x-wav|webm|ogg)$/.test(f.type) && f.size <= 50e6 : /^video\/(mp4|webm)$/.test(f.type) && f.size <= 50e6;
    if (!ok) { toast(lx('fileBad'), 'err'); return null; }
    if (!(await ctx.ensureMfa())) return null;
    const ext = kind === 'image' ? (f.type === 'image/png' ? 'png' : f.type === 'image/webp' ? 'webp' : 'jpg')
      : kind === 'video' ? (f.type === 'video/webm' ? 'webm' : 'mp4') : (/mpeg|mp3/.test(f.type) ? 'mp3' : /wav/.test(f.type) ? 'wav' : /webm/.test(f.type) ? 'webm' : /ogg/.test(f.type) ? 'ogg' : 'm4a');
    const path = `${courseId}/${crypto.randomUUID()}.${ext}`;
    toast(lx('uploading'));
    const ct = f.type === 'audio/x-wav' ? 'audio/wav' : f.type === 'audio/mp3' ? 'audio/mpeg' : f.type;
    const up = await sb.storage.from(BUCKET).upload(path, f, { contentType: ct, upsert: false });
    if (up.error) { toast(errText(up.error), 'err'); return null; }
    await signed([path]); toast(lx('uploaded')); return path;
  };
  const fileBtn = (label: string, accept: string, on: (f: File) => void) => {
    const inp = h('input', { type: 'file', accept, hidden: true }) as HTMLInputElement;
    inp.addEventListener('change', () => { const f = inp.files?.[0]; inp.value = ''; if (f) on(f); });
    return h('span', null, inp, h('button', { type: 'button', class: 'btn sm', onclick: () => inp.click() }, label));
  };
  const move = <T,>(arr: T[], i: number, d: number) => { const j = i + d; if (j < 0 || j >= arr.length) return; [arr[i], arr[j]] = [arr[j], arr[i]]; touch(); ctx.rerender(); };

  // top settings
  const modeSel = h('select', { onchange: (e: Event) => { D.mode = (e.target as HTMLSelectElement).value as Lesson['mode']; touch(); ctx.rerender(); } },
    (['slides', 'video'] as const).map((m) => h('option', { value: m, selected: D.mode === m || undefined }, lx(('mode_' + m) as LK))));
  const vEn = h('input', { type: 'checkbox', checked: D.voice_en, onchange: (e: Event) => { D.voice_en = (e.target as HTMLInputElement).checked; touch(); } });
  const vTh = h('input', { type: 'checkbox', checked: D.voice_th, onchange: (e: Event) => { D.voice_th = (e.target as HTMLInputElement).checked; touch(); } });
  const videoRow = (k: 'video_en' | 'video_th') => h('div', { class: 'fl' }, h('label', null, lx(k === 'video_en' ? 'videoEn' : 'videoTh')),
    h('div', { class: 'row pad0' }, D[k] ? h('span', { class: 'pill grn' }, '✓ ' + lx('uploaded')) : h('span', { class: 'xs mut' }, '—'),
      fileBtn(D[k] ? '↻' : '+', 'video/mp4,video/webm', async (f) => { const p = await upload(f, 'video'); if (p) { D[k] = p; touch(); ctx.rerender(); } }),
      D[k] ? h('button', { type: 'button', class: 'btn sm ghost', onclick: () => { D[k] = null; touch(); ctx.rerender(); } }, lx('remove')) : null),
    h('div', { class: 'help' }, lx('videoHelp')));
  const top = card(lx('edLesson'), [h('div', { class: 'mut sm' }, lx('edHelp')),
    h('div', { class: 'fg' }, field(lx('modeF'), modeSel), D.mode === 'video' ? videoRow('video_en') : null, D.mode === 'video' ? videoRow('video_th') : null),
    D.mode === 'slides' ? [h('label', { class: 'chk' }, vEn, ' ', lx('voiceEn')), h('label', { class: 'chk' }, vTh, ' ', lx('voiceTh'))] : null] as Node[],
  { acts: [status, h('button', { type: 'button', class: 'btn sm', onclick: () => { if (D.dirty && !confirm(lx('leave'))) return; ctx.onPreview(); } }, lx('preview')),
    h('button', { type: 'button', class: 'btn sm p', onclick: save }, lx('saveLesson'))] });

  const qs = ctx.questions();
  const secCards = D.sections.map((s, i) => {
    const sq = qs.filter((q) => q.section_id === s.id && q.active).sort((a, b) => a.sort - b.sort);
    const tIn = h('input', { value: s.title, oninput: (e: Event) => { s.title = (e.target as HTMLInputElement).value; touch(); } });
    const tTh = h('input', { value: s.title_th ?? '', oninput: (e: Event) => { s.title_th = (e.target as HTMLInputElement).value; touch(); } });
    const stops = D.mode === 'video' ? [
      field(lx('stopAtEn'), h('input', { value: mmss(s.stop_en), placeholder: '3:45', oninput: (e: Event) => { s.stop_en = fromMmss((e.target as HTMLInputElement).value); touch(); } }), { help: lx('stopAtHelp') }),
      field(lx('stopAtTh'), h('input', { value: mmss(s.stop_th), placeholder: '4:05', oninput: (e: Event) => { s.stop_th = fromMmss((e.target as HTMLInputElement).value); touch(); } }))] : [];
    const slides = D.mode === 'slides' ? h('ul', { class: 'list le-slides' }, s.slides.map((x, j) => slideRow(s, x, j))) : null;
    const stopBox = h('div', { class: 'le-stop' }, h('div', { class: 'dsec' }, `${lx('stopQs')} (${sq.length})`),
      sq.length ? h('ul', { class: 'list' }, sq.map((q, k) => h('li', { class: 'r', onclick: () => ctx.editQuestion(s.id, q) }, h('div', { class: 'grow' }, h('div', null, `${k + 1}. ${lang === 'th' && q.text_th ? q.text_th : q.text}`),
        h('div', { class: 'xs mut' }, q.options.map((o) => (q.answer.includes(o.key) ? '✓ ' : '') + (lang === 'th' && o.th ? o.th : o.en)).join(' · ')))))) : h('div', { class: 'xs mut' }, lx('noStopQs')),
      h('button', { type: 'button', class: 'btn sm', onclick: () => { if (!D.saved.has(s.id) || D.dirty) { toast(lx('saveFirst'), 'err'); return; } ctx.editQuestion(s.id); } }, '+ ' + lx('addQ')));
    return card(lx('secFor').replace('{n}', String(i + 1)), [h('div', { class: 'fg' }, field(lx('secTitle'), tIn), field(lx('secTitleTh'), tTh), ...stops), slides,
      D.mode === 'slides' ? h('div', { class: 'row pad0' },
        h('button', { type: 'button', class: 'btn sm', onclick: () => { const x = blankSlide(); s.slides.push(x); D.openSlide = x.id; touch(); ctx.rerender(); } }, '+ ' + lx('addSlide')),
        ctx.readPdf ? upBtn(s) : null) : null,
      D.mode === 'slides' && ctx.readPdf ? h('div', { class: 'help' }, lx('upSlidesHelp')) : null,
      stopBox] as Node[], { acts: [
      h('button', { type: 'button', class: 'btn sm ghost', title: lx('up'), onclick: () => move(D.sections, i, -1) }, '↑'),
      h('button', { type: 'button', class: 'btn sm ghost', title: lx('down'), onclick: () => move(D.sections, i, 1) }, '↓'),
      h('button', { type: 'button', class: 'btn sm ghost', title: lx('remove'), onclick: () => { if (!confirm(lx('removeSec'))) return; D.sections.splice(i, 1); touch(); ctx.rerender(); } }, '✕')] });
  });

  // Own slides: a PDF (one slide per page) or slide pictures, added to the end of a section as whole-page slides.
  function upBtn(s: Section) {
    const inp = h('input', { type: 'file', accept: 'application/pdf,.pdf,image/png,image/jpeg', multiple: true, hidden: true }) as HTMLInputElement;
    inp.addEventListener('change', () => { const fs = [...(inp.files ?? [])]; inp.value = ''; if (fs.length) void addUploaded(s, fs); });
    return h('span', null, inp, h('button', { type: 'button', class: 'btn sm', onclick: () => inp.click() }, '⬆ ' + lx('upSlides')));
  }
  async function addUploaded(s: Section, files: File[]) {
    const pdfs = files.filter((f) => f.type === 'application/pdf' || /\.pdf$/i.test(f.name));
    const pics = files.filter((f) => /^image\/(png|jpeg)$/.test(f.type)).sort((a, b) => a.name.localeCompare(b.name, undefined, { numeric: true }));
    if ((!pdfs.length && !pics.length) || pdfs.length > 1 || (pdfs.length && pics.length) || files.some((f) => f.size > 50e6)) { toast(lx('fileBad'), 'err'); return; }
    if (!(await ctx.ensureMfa())) return;
    const note = (t: string) => { busy.textContent = t; };
    const busy = h('div', { class: 'banner info le-busy' });
    document.body.appendChild(busy);
    try {
      let pages: { blob: Blob; text: string; name: string }[];
      if (pdfs.length) {
        try { pages = (await ctx.readPdf!(pdfs[0], (a, b) => note(lx('upReading').replace('{a}', String(a)).replace('{b}', String(b))))).map((p, i) => ({ ...p, name: `${i + 1}` })); }
        catch (e) { const m = /too-many:(\d+)/.exec(String((e as Error)?.message)); toast(m ? lx('upTooMany').replace('{n}', m[1]) : lx('upFail'), 'err'); return; }
      } else pages = pics.map((f) => ({ blob: f, text: '', name: f.name.replace(/\.[^.]+$/, '') }));
      const added: Slide[] = [];
      for (let i = 0; i < pages.length; i++) {
        note(lx('upSending').replace('{a}', String(i + 1)).replace('{b}', String(pages.length)));
        const pg = pages[i];
        if (pg.blob.size > 5e6) { toast(lx('fileBad'), 'err'); break; }
        const ext = pg.blob.type === 'image/png' ? 'png' : 'jpg';
        const path = `${courseId}/${crypto.randomUUID()}.${ext}`;
        const up = await sb.storage.from(BUCKET).upload(path, pg.blob, { contentType: pg.blob.type || 'image/jpeg', upsert: false });
        if (up.error) { toast(errText(up.error), 'err'); break; }
        const first = pg.text.split('\n').map((z) => z.trim()).find(Boolean) ?? '';
        added.push({ ...blankSlide(), layout: 'full', image_path: path, heading: (first || `${lx('slideN').replace('{n}', String(s.slides.length + added.length + 1))}`).slice(0, 120),
          body: pg.text ? pg.text.slice(0, 4000) : null });
      }
      if (!added.length) return;
      const blank = (x: Slide) => !x.heading.trim() && !x.heading_th && !x.body && !x.body_th && !x.script && !x.script_th && !x.image_path && !x.audio_en && !x.audio_th;
      if (s.slides.length === 1 && blank(s.slides[0])) s.slides = [];
      s.slides.push(...added);
      await signed(added.map((x) => x.image_path));
      D.openSlide = null; touch(); ctx.rerender();
      toast(lx('upDone').replace('{n}', String(added.length)));
    } finally { busy.remove(); }
  }

  function slideRow(s: Section, x: Slide, j: number) {
    const open = D.openSlide === x.id;
    const summary = h('div', { class: 'r le-sum', onclick: () => { D.openSlide = open ? null : x.id; ctx.rerender(); } },
      h('div', { class: 'grow' }, h('div', null, h('span', { class: 'ref' }, String(j + 1)), ' ', pick(x.heading, x.heading_th, lang) || lx('untitled')),
        h('div', { class: 'xs mut' }, [lx(('lay_' + x.layout) as LK), x.script || x.script_th ? `${(pick(x.script, x.script_th, lang)).length} ${lx('chars')}` : lx('script0'),
          x.audio_en || x.audio_th ? `${lx('hasAudio')} ${[x.audio_en ? 'EN' : '', x.audio_th ? 'TH' : ''].filter(Boolean).join('+')}` : null, x.image_path ? lx('hasPic') : null].filter(Boolean).join(' · '))),
      h('span', { class: 'xs mut' }, open ? '▾' : '▸'));
    if (!open) return h('li', null, summary);
    const inp = (k: 'heading' | 'heading_th') => h('input', { value: x[k] ?? '', oninput: (e: Event) => { (x[k] as string | null) = (e.target as HTMLInputElement).value; touch(); refreshPrev(); } });
    const area = (k: 'body' | 'body_th' | 'script' | 'script_th', rows: number) => {
      const cnt = h('span', { class: 'xs mut' }, `${(x[k] ?? '').length} ${lx('chars')}`);
      const ta = h('textarea', { rows, oninput: (e: Event) => { x[k] = (e.target as HTMLTextAreaElement).value; cnt.textContent = `${(x[k] ?? '').length} ${lx('chars')}`; touch(); refreshPrev(); void staleCheck(); } }, x[k] ?? '');
      return h('div', null, ta, cnt);
    };
    const prevEn = h('div', { class: 'le-prev' }), prevTh = h('div', { class: 'le-prev' });
    const refreshPrev = () => { const st = pick(s.title, s.title_th, 'en'); prevEn.replaceChildren(drawSlide(x, 'en', st)); prevTh.replaceChildren(drawSlide(x, 'th', pick(s.title, s.title_th, 'th'))); };
    const staleEn = h('div', { class: 'xs amb', hidden: true }, lx('stale')), staleTh = h('div', { class: 'xs amb', hidden: true }, lx('stale'));
    const staleCheck = async () => {
      staleEn.hidden = !(x.audio_en && x.audio_en_for && x.audio_en_for !== await hashText(x.script));
      staleTh.hidden = !(x.audio_th && x.audio_th_for && x.audio_th_for !== await hashText(x.script_th));
    };
    void staleCheck();
    const listen = (l: L) => async () => {
      const a = l === 'th' ? x.audio_th : x.audio_en;
      if (a) { await signed([a]); const au = new Audio(url(a)); void au.play(); return; }
      const ok = await speak(pick(x.script, x.script_th, l) || pick(x.heading, x.heading_th, l), l, () => true);
      if (!ok) toast(lxIn(l, 'noThaiVoice'), 'err');
    };
    const audioRow = (k: 'audio_en' | 'audio_th', l: L) => h('div', { class: 'fl' }, h('label', null, lx(k === 'audio_en' ? 'audioEn' : 'audioTh')),
      h('div', { class: 'row pad0' }, x[k] ? h('span', { class: 'pill grn' }, '✓') : h('span', { class: 'xs mut' }, '—'),
        fileBtn(x[k] ? '↻' : '+', 'audio/*', async (f) => { const p = await upload(f, 'audio'); if (p) { x[k] = p; x[(k + '_for') as 'audio_en_for'] = await hashText(l === 'th' ? x.script_th : x.script); touch(); ctx.rerender(); } }),
        x[k] ? h('button', { type: 'button', class: 'btn sm ghost', onclick: () => { x[k] = null; x[(k + '_for') as 'audio_en_for'] = null; touch(); ctx.rerender(); } }, lx('removeAudio')) : null,
        h('button', { type: 'button', class: 'btn sm', onclick: listen(l) }, '🔊 ' + lx('listen'))),
      l === 'en' ? staleEn : staleTh, h('div', { class: 'help' }, lx('audioHelp')));
    const lay = h('select', { onchange: (e: Event) => { x.layout = (e.target as HTMLSelectElement).value as Slide['layout']; touch(); refreshPrev(); } },
      (['title', 'points', 'picture', 'quote', 'full'] as const).map((k) => h('option', { value: k, selected: x.layout === k || undefined }, lx(('lay_' + k) as LK))));
    const picRow = h('div', { class: 'fl' }, h('label', null, lx('picture')),
      h('div', { class: 'row pad0' }, x.image_path ? h('img', { class: 'le-thumb', 'data-p': x.image_path, src: url(x.image_path), alt: '' }) : h('span', { class: 'xs mut' }, '—'),
        fileBtn(x.image_path ? '↻' : '+', 'image/png,image/jpeg,image/webp', async (f) => { const p = await upload(f, 'image'); if (p) { x.image_path = p; touch(); ctx.rerender(); } }),
        x.image_path ? h('button', { type: 'button', class: 'btn sm ghost', onclick: () => { x.image_path = null; touch(); ctx.rerender(); } }, lx('removePic')) : null),
      h('div', { class: 'help' }, lx('pictureHelp')));
    refreshPrev();
    return h('li', { class: 'le-open' }, summary,
      h('div', { class: 'le-ed' },
        h('div', { class: 'le-prevs' }, prevEn, prevTh),
        h('div', { class: 'fg' }, field(lx('layout'), lay), picRow, field(lx('heading'), inp('heading')), field(lx('headingTh'), inp('heading_th')),
          field(x.layout === 'full' ? lx('upPdfText') : lx('points'), area('body', 4)), field(lx('pointsTh'), area('body_th', 4)), field(lx('script'), area('script', 6)), field(lx('scriptTh'), area('script_th', 6)),
          audioRow('audio_en', 'en'), audioRow('audio_th', 'th')),
        h('div', { class: 'row pad0' },
          h('button', { type: 'button', class: 'btn sm ghost', onclick: () => move(s.slides, j, -1) }, '↑ ' + lx('up')),
          h('button', { type: 'button', class: 'btn sm ghost', onclick: () => move(s.slides, j, 1) }, '↓ ' + lx('down')),
          h('button', { type: 'button', class: 'btn sm ghost', onclick: () => { const c = { ...structuredClone(x), id: crypto.randomUUID() }; s.slides.splice(j + 1, 0, c); D.openSlide = c.id; touch(); ctx.rerender(); } }, lx('copy')),
          h('button', { type: 'button', class: 'btn sm ghost d', onclick: () => { if (!confirm(lx('removeSlide'))) return; s.slides.splice(j, 1); touch(); ctx.rerender(); } }, lx('remove')))));
  }

  const del = server ? h('button', { type: 'button', class: 'btn sm d', onclick: async () => {
    if (!confirm(lx('deleteAsk'))) return; if (!(await ctx.ensureMfa())) return;
    try { await rpc('trn_lesson_delete', { p_course: courseId }); closeEditor(); forgetPlayer(courseId); await ctx.onSaved(); ctx.onBack(); } catch { /* shown */ }
  } }, lx('deleteLesson')) : null;

  return [
    h('div', { class: 'filters' }, h('button', { class: 'btn', onclick: () => { if (D.dirty && !confirm(lx('leave'))) return; closeEditor(); ctx.onBack(); } }, '← ' + lx('back'))),
    top, ...secCards,
    h('div', { class: 'row pad0' }, h('button', { type: 'button', class: 'btn', onclick: () => { D.sections.push(blankSection(D.sections.length + 1)); touch(); ctx.rerender(); } }, '+ ' + lx('addSection')),
      h('span', { class: 'grow' }), del, h('button', { type: 'button', class: 'btn p', onclick: save }, lx('saveLesson'))),
  ];
}

/** The small lesson card on the course page for the Training Team. */
export function lessonCard(info: LessonInfo | undefined, onEdit: () => void, onPreview: () => void) {
  return card(lx('edLesson'), info ? h('div', { class: 'xs mut' }, [`${info.sections_n} ${lx('sectionsN')}`, info.mode === 'slides' ? `${info.slides_n} ${lx('slidesN')}` : lx('mode_video'),
    `${info.stop_questions_n} ${lx('stopQsN')}`].join(' · ')) : h('div', { class: 'empty' }, lx('noLesson')),
  { acts: [info ? h('button', { class: 'btn sm', onclick: onPreview }, lx('preview')) : null, h('button', { class: 'btn sm p', onclick: onEdit }, info ? lx('editLesson') : lx('buildLesson'))].filter((b): b is HTMLButtonElement => Boolean(b)) });
}
