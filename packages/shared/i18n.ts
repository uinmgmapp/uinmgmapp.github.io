const en = {
  appName: 'uinmgm workplace',
  signIn: 'Sign in', email: 'Work email', password: 'Password', forgot: 'Forgot password?',
  resetSent: 'If this email has an account, a reset link is on its way.',
  setPassword: 'Choose a password', newPassword: 'New password (at least 10 characters)', save: 'Save',
  signOut: 'Sign out', language: 'ภาษาไทย',
  mfaTitle: 'Two-step sign-in', mfaCode: '6-digit code from your authenticator app', verify: 'Verify',
  mfaSetup: 'Set up two-step sign-in', mfaScan: 'Scan this with Microsoft Authenticator, Google Authenticator or a similar app, then enter the code.',
  mfaOn: 'Two-step sign-in is on.', mfaNeeded: 'This step needs two-step sign-in.',
  notLinked: 'Your sign-in works, but no employee record matches this email yet. Ask your admin to add you.',
  left: 'This account is no longer active.',
  hello: 'Hello', yourApps: 'Your apps',
  tileField: 'Field app', tileFieldSub: 'Check in, leave, daily work',
  tileAdmin: 'Admin', tileAdminSub: 'People, roles and sites',
  tileEgrc: 'eGRC', tileEgrcSub: 'Governance, risk and compliance (GRC team)',
  tileSoon: 'Coming later', tileIt: 'IT', tileProc: 'Procurement', tileBizdev: 'Business development',
  profile: 'Your profile',
  offline: 'Offline', online: 'Online', waiting: 'waiting to send', sendNow: 'Send now', allSent: 'Everything is sent',
  checkIn: 'Check in', checkOut: 'Check out', lastPunch: 'Last entry', noPunch: 'No entries yet today',
  locating: 'Finding your location...', noLocation: 'Location is off or unavailable. Enter the site code from the gate sign instead.',
  siteCode: 'Site code (optional)', inside: 'At site', outside: 'Outside site area', byCode: 'Site code',
  savedOffline: 'Saved on this phone. It will be sent when you are online.', sent: 'Sent',
  failed: 'Not accepted', discard: 'Discard',
  home: 'Today', leave: 'Leave', team: 'Team', more: 'More',
  leaveType: 'Type', from: 'From', to: 'To', part: 'Day', full: 'Full day', am: 'Morning', pm: 'Afternoon',
  reason: 'Reason (optional)', sensitiveNote: 'Only your supervisor and HR admins see the reason.',
  request: 'Send request', myRequests: 'Your requests', cancel: 'Cancel request',
  pending: 'Pending', approved: 'Approved', rejected: 'Rejected', cancelled: 'Cancelled',
  approve: 'Approve', reject: 'Reject', note: 'Note (optional)', toDecide: 'Waiting for you', nothing: 'Nothing here',
  teamToday: 'Team entries today', voidEntry: 'Void', voidReason: 'Why is this entry wrong?', voided: 'Voided',
  days: 'days', install: 'To install: open the browser menu and choose Add to Home Screen.',
  admin: 'Admin', employees: 'Employees', units: 'Units', sites: 'Sites', add: 'Add', edit: 'Edit',
  name: 'Name', nameTh: 'Name in Thai', code: 'Code', empNo: 'Employee no.', phone: 'Phone', position: 'Position',
  unit: 'Unit', supervisor: 'Supervisor', status: 'Status', joined: 'Joined', none: '(none)',
  invited: 'Invited', active: 'Active', leftStatus: 'Left', access: 'Access', invite: 'Send invitation',
  inviteSent: 'Invitation sent.', lat: 'Latitude', lng: 'Longitude', radius: 'Radius (m)', gateCode: 'Gate code',
  newCode: 'New code', members: 'People at this site', saved: 'Saved', close: 'Close',
  useMyLocation: 'Use my location', loading: 'Loading...', retry: 'Try again',
  menu: 'Menu', home2: 'Home', apps: 'Apps', platform: 'Workplace', platformSub: 'Application Portal',
  tileEmp: 'Employee portal', tileEmpSub: 'Profile, payslips, leave balance, documents',
  phoneOnly: 'The field app works on mobile phones only', phoneOnlySub: 'Open this address on your phone, sign in, then add it to your home screen:',
  onPhone: 'Open on your phone',
  signInSub: 'Use the email your admin knows you by.', byInvite: 'Access is by invitation.', backToSignIn: 'Back to sign in',
  mfaKey: 'Or enter this key by hand:', people: 'People', reportsTo: 'Direct reports', pendingLeave: 'Leave to decide',
  waitingCount: 'Waiting to send', search: 'Search',
};
type Dict = typeof en;
const th: Dict = {
  appName: 'uinmgm workplace',
  signIn: 'เข้าสู่ระบบ', email: 'อีเมลที่ทำงาน', password: 'รหัสผ่าน', forgot: 'ลืมรหัสผ่าน?',
  resetSent: 'หากอีเมลนี้มีบัญชี ระบบได้ส่งลิงก์ตั้งรหัสผ่านใหม่ให้แล้ว',
  setPassword: 'ตั้งรหัสผ่าน', newPassword: 'รหัสผ่านใหม่ (อย่างน้อย 10 ตัวอักษร)', save: 'บันทึก',
  signOut: 'ออกจากระบบ', language: 'English',
  mfaTitle: 'ยืนยันตัวตนสองขั้นตอน', mfaCode: 'รหัส 6 หลักจากแอปยืนยันตัวตน', verify: 'ยืนยัน',
  mfaSetup: 'ตั้งค่าการยืนยันตัวตนสองขั้นตอน', mfaScan: 'สแกนด้วย Microsoft Authenticator, Google Authenticator หรือแอปที่คล้ายกัน แล้วกรอกรหัส',
  mfaOn: 'เปิดการยืนยันตัวตนสองขั้นตอนแล้ว', mfaNeeded: 'ขั้นตอนนี้ต้องยืนยันตัวตนสองขั้นตอน',
  notLinked: 'เข้าสู่ระบบได้ แต่ยังไม่มีข้อมูลพนักงานที่ตรงกับอีเมลนี้ โปรดติดต่อผู้ดูแลระบบ',
  left: 'บัญชีนี้ไม่ได้ใช้งานแล้ว',
  hello: 'สวัสดี', yourApps: 'แอปของคุณ',
  tileField: 'แอปภาคสนาม', tileFieldSub: 'ลงเวลา ลางาน งานประจำวัน',
  tileAdmin: 'ผู้ดูแลระบบ', tileAdminSub: 'พนักงาน สิทธิ์ และสถานที่',
  tileEgrc: 'eGRC', tileEgrcSub: 'ธรรมาภิบาล ความเสี่ยง และการปฏิบัติตามกฎ (ทีม GRC)',
  tileSoon: 'เร็ว ๆ นี้', tileIt: 'ไอที', tileProc: 'จัดซื้อ', tileBizdev: 'พัฒนาธุรกิจ',
  profile: 'ข้อมูลของคุณ',
  offline: 'ออฟไลน์', online: 'ออนไลน์', waiting: 'รอส่ง', sendNow: 'ส่งตอนนี้', allSent: 'ส่งครบแล้ว',
  checkIn: 'ลงเวลาเข้า', checkOut: 'ลงเวลาออก', lastPunch: 'รายการล่าสุด', noPunch: 'วันนี้ยังไม่มีรายการ',
  locating: 'กำลังหาตำแหน่ง...', noLocation: 'ปิดตำแหน่งอยู่หรือหาไม่ได้ กรุณากรอกรหัสสถานที่จากป้ายหน้าประตูแทน',
  siteCode: 'รหัสสถานที่ (ไม่บังคับ)', inside: 'อยู่ในพื้นที่', outside: 'อยู่นอกพื้นที่', byCode: 'รหัสสถานที่',
  savedOffline: 'บันทึกไว้ในโทรศัพท์แล้ว จะส่งเมื่อออนไลน์', sent: 'ส่งแล้ว',
  failed: 'ไม่ผ่าน', discard: 'ลบทิ้ง',
  home: 'วันนี้', leave: 'ลางาน', team: 'ทีม', more: 'เพิ่มเติม',
  leaveType: 'ประเภท', from: 'ตั้งแต่', to: 'ถึง', part: 'ช่วงเวลา', full: 'ทั้งวัน', am: 'ช่วงเช้า', pm: 'ช่วงบ่าย',
  reason: 'เหตุผล (ไม่บังคับ)', sensitiveNote: 'เฉพาะหัวหน้าและผู้ดูแลฝ่ายบุคคลเท่านั้นที่เห็นเหตุผล',
  request: 'ส่งคำขอ', myRequests: 'คำขอของคุณ', cancel: 'ยกเลิกคำขอ',
  pending: 'รออนุมัติ', approved: 'อนุมัติแล้ว', rejected: 'ไม่อนุมัติ', cancelled: 'ยกเลิกแล้ว',
  approve: 'อนุมัติ', reject: 'ไม่อนุมัติ', note: 'หมายเหตุ (ไม่บังคับ)', toDecide: 'รอคุณพิจารณา', nothing: 'ไม่มีรายการ',
  teamToday: 'การลงเวลาของทีมวันนี้', voidEntry: 'ยกเลิกรายการ', voidReason: 'รายการนี้ผิดเพราะอะไร', voided: 'ยกเลิกแล้ว',
  days: 'วัน', install: 'วิธีติดตั้ง: เปิดเมนูเบราว์เซอร์แล้วเลือก เพิ่มไปยังหน้าจอโฮม',
  admin: 'ผู้ดูแลระบบ', employees: 'พนักงาน', units: 'หน่วยงาน', sites: 'สถานที่', add: 'เพิ่ม', edit: 'แก้ไข',
  name: 'ชื่อ', nameTh: 'ชื่อภาษาไทย', code: 'รหัส', empNo: 'รหัสพนักงาน', phone: 'โทรศัพท์', position: 'ตำแหน่ง',
  unit: 'หน่วยงาน', supervisor: 'หัวหน้า', status: 'สถานะ', joined: 'วันเริ่มงาน', none: '(ไม่มี)',
  invited: 'เชิญแล้ว', active: 'ใช้งาน', leftStatus: 'ลาออก', access: 'สิทธิ์', invite: 'ส่งคำเชิญ',
  inviteSent: 'ส่งคำเชิญแล้ว', lat: 'ละติจูด', lng: 'ลองจิจูด', radius: 'รัศมี (ม.)', gateCode: 'รหัสประตู',
  newCode: 'สร้างรหัสใหม่', members: 'พนักงานที่สถานที่นี้', saved: 'บันทึกแล้ว', close: 'ปิด',
  useMyLocation: 'ใช้ตำแหน่งของฉัน', loading: 'กำลังโหลด...', retry: 'ลองอีกครั้ง',
  menu: 'เมนู', home2: 'หน้าหลัก', apps: 'แอป', platform: 'Workplace', platformSub: 'พอร์ทัลแอปพลิเคชัน',
  tileEmp: 'พอร์ทัลพนักงาน', tileEmpSub: 'ข้อมูลส่วนตัว สลิปเงินเดือน วันลาคงเหลือ เอกสาร',
  phoneOnly: 'แอปภาคสนามใช้ได้บนโทรศัพท์มือถือเท่านั้น', phoneOnlySub: 'เปิดที่อยู่นี้บนโทรศัพท์ เข้าสู่ระบบ แล้วเพิ่มไปยังหน้าจอโฮม:',
  onPhone: 'เปิดบนโทรศัพท์',
  signInSub: 'ใช้อีเมลที่ผู้ดูแลระบบลงทะเบียนให้คุณ', byInvite: 'เข้าใช้ได้เฉพาะผู้ที่ได้รับเชิญ', backToSignIn: 'กลับไปหน้าเข้าสู่ระบบ',
  mfaKey: 'หรือกรอกคีย์นี้เอง:', people: 'บุคลากร', reportsTo: 'ลูกทีม', pendingLeave: 'คำขอลารอพิจารณา',
  waitingCount: 'รอส่ง', search: 'ค้นหา',
};

export type Key = keyof Dict;
// Shared with eGRC, so switching language in one app switches it in the other.
const KEY = 'egrc-lang';
export let lang: 'en' | 'th' = (localStorage.getItem(KEY) as 'en' | 'th') || (navigator.language.startsWith('th') ? 'th' : 'en');
export function t(k: Key): string { return (lang === 'th' ? th : en)[k]; }
export function toggleLang() {
  lang = lang === 'th' ? 'en' : 'th';
  localStorage.setItem(KEY, lang);
  document.documentElement.lang = lang;
}
document.documentElement.lang = lang;

// Light or dark theme: the same setting eGRC uses ('egrc-theme'), or the device setting.
try {
  const th = localStorage.getItem('egrc-theme');
  if (th === 'light' || th === 'dark') document.documentElement.dataset.theme = th;
} catch { /* storage blocked */ }
