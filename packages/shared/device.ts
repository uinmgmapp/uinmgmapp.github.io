/** True on a mobile phone (not a tablet or computer). The field app runs only on phones. */
export function isPhone(): boolean {
  const ua = navigator.userAgent;
  const hint = (navigator as Navigator & { userAgentData?: { mobile?: boolean } }).userAgentData?.mobile;
  if (hint === true) return true;
  return /iPhone|iPod|Android.+Mobile|Mobile.+Firefox|Windows Phone|IEMobile|Opera Mini/i.test(ua);
}
