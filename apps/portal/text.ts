// Workplace (portal) words added with comments #cm20261230-01. Kept here so the shared i18n file stays the same in every platform.
import { lang } from '../../packages/shared/i18n';

const T = {
  en: {
    adminApps: 'Administration apps', adminAppsSub: 'Running the workplace',
    setupTitle: 'Finish setting up your workplace', setupSub: 'Three steps get your company ready for your team.',
    setupOrg: 'Fill in your organization details', setupOrgSub: 'Company name, legal name, address and contacts',
    setupApps: 'Pick your apps in Marketplace', setupAppsSub: 'Start a free 30-day trial or ask to buy',
    setupTeam: 'Invite your team', setupTeamSub: 'Add people in HR, then send each one an invite in Users Management',
    selfEmpty: 'Self apps show here once your company turns on apps.', selfEmptyAdmin: 'Finish setting up your workplace first. Self apps show here once you pick apps in Marketplace.', selfGoHome: 'Go to Home',
    setupDone: 'Done', setupGo: 'Open',
    homeEmpty: 'Nothing waiting. New alerts show under the bell at the top.',
    tAccount: 'Account', tDisplay: 'Display', tInfo: 'App info',
    twoStep: 'Two-step sign-in', twoStepOn: 'On', twoStepOff: 'Not set up', passkeys: 'Passkeys', passkeysSub: 'Sign in with Face ID or a fingerprint',
    devices: 'Devices', devicesSub: 'Where you are signed in', language: 'Language', theme: 'Theme',
    help: 'Help and support', helpSub: 'Send a ticket to uinmgm and read replies', version: 'Version', notReleased: 'Not released yet',
    newReply: 'New reply',
  },
  th: {
    adminApps: 'แอปผู้ดูแลระบบ', adminAppsSub: 'การดูแลระบบงาน',
    setupTitle: 'ตั้งค่าระบบงานให้เสร็จ', setupSub: 'อีก 3 ขั้นตอน บริษัทของคุณก็พร้อมให้ทีมใช้งาน',
    setupOrg: 'กรอกข้อมูลองค์กร', setupOrgSub: 'ชื่อบริษัท ชื่อตามกฎหมาย ที่อยู่ และช่องทางติดต่อ',
    setupApps: 'เลือกแอปใน Marketplace', setupAppsSub: 'ทดลองใช้ฟรี 30 วัน หรือขอซื้อ',
    setupTeam: 'เชิญทีมของคุณ', setupTeamSub: 'เพิ่มบุคคลที่ฝ่ายบุคคล แล้วส่งคำเชิญให้แต่ละคนที่การจัดการผู้ใช้',
    selfEmpty: 'แอปบริการตนเองจะแสดงที่นี่เมื่อบริษัทเปิดใช้แอป', selfEmptyAdmin: 'ตั้งค่าระบบงานให้เสร็จก่อน แอปบริการตนเองจะแสดงที่นี่เมื่อคุณเลือกแอปใน Marketplace', selfGoHome: 'ไปที่หน้าหลัก',
    setupDone: 'เสร็จแล้ว', setupGo: 'เปิด',
    homeEmpty: 'ไม่มีรายการรอ การแจ้งเตือนใหม่จะแสดงที่ไอคอนกระดิ่งด้านบน',
    tAccount: 'บัญชี', tDisplay: 'การแสดงผล', tInfo: 'ข้อมูลแอป',
    twoStep: 'การยืนยันตัวตน 2 ขั้นตอน', twoStepOn: 'เปิดอยู่', twoStepOff: 'ยังไม่ได้ตั้งค่า', passkeys: 'พาสคีย์', passkeysSub: 'เข้าสู่ระบบด้วย Face ID หรือลายนิ้วมือ',
    devices: 'อุปกรณ์', devicesSub: 'อุปกรณ์ที่คุณเข้าสู่ระบบอยู่', language: 'ภาษา', theme: 'ธีม',
    help: 'ความช่วยเหลือ', helpSub: 'ส่งทิกเก็ตถึง uinmgm และอ่านคำตอบ', version: 'เวอร์ชัน', notReleased: 'ยังไม่เผยแพร่',
    newReply: 'มีคำตอบใหม่',
  },
};
export type CK = keyof typeof T.en;
export const CX = (k: CK) => (lang === 'th' ? T.th : T.en)[k];
