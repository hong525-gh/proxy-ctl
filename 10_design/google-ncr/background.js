// Keep the "no country redirect" preference alive by doing what visiting
// https://www.google.com/ncr does: let Google set the NID cookie.
//
// The cookie is what actually stops the redirect — the server decides from it,
// so it covers full navigations, SPA pagination fetches and everything else.
// URL rewriting in rules.json only bridges the window before the cookie lands.

const NCR_URL = 'https://www.google.com/ncr';

async function ensureNcr() {
  try {
    await fetch(NCR_URL, { credentials: 'include', cache: 'no-store', redirect: 'follow' });
  } catch (e) {
    // Offline or blocked: the next alarm or browser start retries.
  }
}

chrome.runtime.onInstalled.addListener(ensureNcr);
chrome.runtime.onStartup.addListener(ensureNcr);

// NID lives ~6 months; refresh twice a day so it never expires unnoticed.
chrome.alarms.create('ncr-refresh', { periodInMinutes: 720 });
chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === 'ncr-refresh') ensureNcr();
});

ensureNcr();
