import http from 'node:http';
import net from 'node:net';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import { spawn, execFile } from 'node:child_process';

const parsedPort = parseInt(process.env.PORT || '10000', 10);
const PORT = Number.isFinite(parsedPort) && parsedPort > 0 ? parsedPort : 10000;
const BRIDGE_TOKEN = (process.env.BRIDGE_TOKEN || '').trim();
const SCREEN_W = 800;
const SCREEN_H = 600;
const FIFO_PATH = '/tmp/virtmic.fifo';
const CDP_PORT = 9222;
const PROFILE_DIR = process.env.CHROME_PROFILE_DIR
  || (fs.existsSync('/data') ? '/data/chrome-profile' : '/home/appuser/chrome-profile');
const TOTAL_MEM_MB = Math.round(os.totalmem() / (1024 * 1024));
const CHROME_MAX_MEM_MB = parseInt(process.env.CHROME_MAX_MEM_MB || '', 10)
  || (TOTAL_MEM_MB >= 1400 ? 768 : TOTAL_MEM_MB >= 900 ? 480 : 224);

let chromeProc = null;
let parecProc = null;
let micFd = null;
let silenceTimer = null;
let cookieBackupTimer = null;
let lastMicWriteAt = 0;
let lastJpeg = null;
let lastJpegAt = 0;
let captureInFlight = false;
let lastCaptureStartAt = 0;
let autoDialGen = 0;
let autoDialState = 'idle'; // idle | dialing | clicked | needs_login | timeout
let bridgeReady = false;
let bridgeError = '';
let bridgeStartPromise = null;
let browserRestartCount = 0;
let callAudioActive = false;
let lastStatusObj = null;
let lastStatusAt = 0;
let savedCookiesRaw = String(process.env.FB_COOKIES || '').trim();
const audioClients = new Set();

process.on('uncaughtException', (err) => {
  console.error('uncaughtException:', err && err.stack ? err.stack : err);
});
process.on('unhandledRejection', (reason) => {
  console.error('unhandledRejection:', reason);
});

function runCmd(bin, args, envExtra = {}) {
  return new Promise((resolve) => {
    execFile(bin, args, { env: { ...process.env, DISPLAY: ':99', ...envExtra }, timeout: 10000 }, (err, stdout, stderr) => {
      resolve({ ok: !err, stdout: String(stdout || ''), stderr: String(stderr || '') });
    });
  });
}

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

function ensureBridgeStarted(initialUrl = 'https://www.messenger.com') {
  if (!bridgeStartPromise) {
    bridgeStartPromise = setupVirtualDisplayAndAudio(initialUrl).catch((err) => {
      bridgeError = String(err && err.message ? err.message : err);
      console.error('setupVirtualDisplayAndAudio error:', err);
      bridgeStartPromise = null;
    });
  }
  return bridgeStartPromise;
}

async function setupVirtualDisplayAndAudio(initialUrl = 'https://www.messenger.com') {
  fs.mkdirSync('/tmp/pulse', { recursive: true });
  try { fs.mkdirSync(`${os.homedir()}/.config/pulse`, { recursive: true }); } catch {}
  fs.mkdirSync(PROFILE_DIR, { recursive: true });

  const xvfb = spawn('Xvfb', [':99', '-screen', '0', `${SCREEN_W}x${SCREEN_H}x16`, '-ac', '-nolisten', 'tcp'], {
    stdio: 'ignore',
    detached: false,
  });
  xvfb.on('error', (e) => console.error('Xvfb error:', e));
  await sleep(800);

  // Let PulseAudio's module-pipe-source create the FIFO itself; pre-creating causes "File exists" + unlink!
  try { fs.unlinkSync(FIFO_PATH); } catch {}

  const pa = spawn('pulseaudio', [
    '--daemonize=no',
    '--exit-idle-time=-1',
    '--disallow-exit',
    '--use-pid-file=false',
    '--disable-shm=yes',
    '-n',
    '--load=module-native-protocol-unix auth-anonymous=1',
    '--load=module-null-sink sink_name=messenger_spk sink_properties=device.description=MessengerSpeaker',
    `--load=module-pipe-source source_name=messenger_mic file=${FIFO_PATH} format=s16le rate=8000 channels=1`,
  ], {
    env: {
      ...process.env,
      PULSE_RUNTIME_PATH: '/tmp/pulse',
      XDG_RUNTIME_DIR: '/tmp/pulse',
      PULSE_COOKIE: '/tmp/pulse/cookie',
    },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  pa.on('error', (e) => console.error('pulseaudio error:', e));
  pa.stderr.on('data', (d) => {
    const s = d.toString().trim();
    if (s) console.log('[pulse]', s);
  });

  // Wait up to 6s for PulseAudio to create the pipe-source FIFO
  for (let i = 0; i < 30; i++) {
    if (fs.existsSync(FIFO_PATH)) break;
    await sleep(200);
  }
  await runCmd('pactl', ['set-default-sink', 'messenger_spk']);
  await runCmd('pactl', ['set-default-source', 'messenger_mic']);

  try {
    if (!fs.existsSync(FIFO_PATH)) {
      await runCmd('mkfifo', [FIFO_PATH]);
    }
    micFd = fs.openSync(FIFO_PATH, fs.constants.O_RDWR | fs.constants.O_NONBLOCK);
    const zeroFrame = Buffer.alloc(640, 0);
    silenceTimer = setInterval(() => {
      if (!micFd || !callAudioActive || audioClients.size === 0) return;
      if (Date.now() - lastMicWriteAt > 80) {
        try { fs.writeSync(micFd, zeroFrame); } catch {}
      }
    }, 40);
  } catch (err) {
    console.error('FIFO open warning:', err);
    micFd = null;
  }

  startChromium(initialUrl);
  bridgeReady = true;
}

function setCallAudioActive(enabled) {
  const next = !!enabled;
  if (next === callAudioActive) return;
  callAudioActive = next;
  console.log('[audio] active =', callAudioActive);
  if (callAudioActive) {
    startParecLoop();
  } else if (parecProc) {
    try { parecProc.kill(); } catch {}
    parecProc = null;
  }
}

function startParecLoop() {
  if (!callAudioActive) return;
  if (parecProc) {
    try { parecProc.kill(); } catch {}
  }
  parecProc = spawn('parec', [
    '--raw',
    '--format=s16le',
    '--rate=8000',
    '--channels=1',
    '-d',
    'messenger_spk.monitor',
    '--latency-msec=40',
  ], {
    env: { ...process.env, PULSE_RUNTIME_PATH: '/tmp/pulse', XDG_RUNTIME_DIR: '/tmp/pulse' },
    stdio: ['ignore', 'pipe', 'pipe'],
  });

  let rxBuf = Buffer.alloc(0);
  parecProc.stdout.on('data', (chunk) => {
    if (!callAudioActive || audioClients.size === 0) {
      rxBuf = Buffer.alloc(0);
      return;
    }
    rxBuf = Buffer.concat([rxBuf, chunk]);
    while (rxBuf.length >= 320) {
      const frame = rxBuf.subarray(0, 320);
      rxBuf = rxBuf.subarray(320);
      broadcastAudioFrame(frame);
    }
  });
  parecProc.on('error', (e) => console.error('parec error:', e));
  parecProc.on('exit', () => {
    parecProc = null;
    if (callAudioActive) {
      setTimeout(startParecLoop, 2500);
    }
  });
}

function startChromium(initialUrl) {
  const profileDir = PROFILE_DIR;
  try {
    fs.mkdirSync(profileDir, { recursive: true });
    fs.unlinkSync(`${profileDir}/SingletonLock`);
    fs.unlinkSync(`${profileDir}/SingletonSocket`);
    fs.unlinkSync(`${profileDir}/SingletonCookie`);
  } catch {}

  const cookieBackupPath = `${profileDir}/saved_cookies.json`;
  if (!savedCookiesRaw && fs.existsSync(cookieBackupPath)) {
    try {
      savedCookiesRaw = fs.readFileSync(cookieBackupPath, 'utf8');
      console.log('[cookies] loaded saved cookies from', cookieBackupPath);
    } catch {}
  }
  console.log(`[chromium] profile=${profileDir} hostMem=${TOTAL_MEM_MB}MB v8Cap=${CHROME_MAX_MEM_MB}MB`);

  const args = [
    '--no-sandbox',
    '--disable-setuid-sandbox',
    '--disable-dev-shm-usage',
    '--disable-gpu',
    '--disable-software-rasterizer',
    '--disable-gpu-compositing',
    '--disable-accelerated-2d-canvas',
    '--disable-site-isolation-trials',
    '--disable-extensions',
    '--disable-background-networking',
    '--disable-sync',
    '--disable-translate',
    '--disable-component-update',
    '--disable-default-apps',
    '--disable-features=TranslateUI,MediaRouter,OptimizationHints,ProcessPerSiteUpToMainFrameThreshold',
    '--disable-blink-features=AutomationControlled',
    '--password-store=basic',
    `--js-flags=--max-old-space-size=${CHROME_MAX_MEM_MB}`,
    '--disk-cache-size=8388608',
    '--media-cache-size=4194304',
    '--no-first-run',
    '--no-default-browser-check',
    '--disable-infobars',
    '--use-fake-ui-for-media-stream',
    '--autoplay-policy=no-user-gesture-required',
    `--remote-debugging-port=${CDP_PORT}`,
    '--kiosk',
    '--force-device-scale-factor=1',
    `--window-size=${SCREEN_W},${SCREEN_H}`,
    '--window-position=0,0',
    `--user-data-dir=${profileDir}`,
    '--user-agent=Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36',
    savedCookiesRaw ? 'about:blank' : initialUrl,
  ];
  chromeProc = spawn('chromium', args, {
    env: {
      ...process.env,
      DISPLAY: ':99',
      PULSE_RUNTIME_PATH: '/tmp/pulse',
      XDG_RUNTIME_DIR: '/tmp/pulse',
      PULSE_SINK: 'messenger_spk',
      PULSE_SOURCE: 'messenger_mic',
    },
    stdio: 'ignore',
  });
  chromeProc.on('error', (e) => console.error('chromium error:', e));
  if (savedCookiesRaw) {
    applyCookiesToChromium(savedCookiesRaw, initialUrl).catch((e) => {
      console.error('[cookies] auto-apply error:', e && e.message ? e.message : e);
    });
  }
  if (!cookieBackupTimer) {
    cookieBackupTimer = setInterval(async () => {
      try {
        const tabs = await listCdpTabs();
        const tab = pickBestTab(tabs, false);
        if (tab) await backupCookiesIfLoggedIn(tab);
      } catch {}
    }, 30000);
  }
  chromeProc.on('exit', (code, signal) => {
    console.log(`chromium exited (code=${code}, signal=${signal})`);
    browserRestartCount++;
    const delay = Math.min(15000, 3000 + browserRestartCount * 2000);
    setTimeout(() => startChromium('https://www.messenger.com'), delay);
  });
}

/* ---- Lightweight Chrome DevTools Protocol (CDP) Client over Local TCP ---- */
function makeWsClientTextFrame(text) {
  const payload = Buffer.from(text, 'utf8');
  const mask = crypto.randomBytes(4);
  const len = payload.length;
  let header;
  if (len < 126) {
    header = Buffer.allocUnsafe(2 + 4);
    header[0] = 0x81;
    header[1] = 0x80 | len;
    mask.copy(header, 2);
  } else if (len < 65536) {
    header = Buffer.allocUnsafe(4 + 4);
    header[0] = 0x81;
    header[1] = 0x80 | 126;
    header.writeUInt16BE(len, 2);
    mask.copy(header, 4);
  } else {
    header = Buffer.allocUnsafe(10 + 4);
    header[0] = 0x81;
    header[1] = 0x80 | 127;
    header.writeBigUInt64BE(BigInt(len), 2);
    mask.copy(header, 10);
  }
  const masked = Buffer.allocUnsafe(len);
  for (let i = 0; i < len; i++) {
    masked[i] = payload[i] ^ mask[i & 3];
  }
  return Buffer.concat([header, masked]);
}

async function listCdpTabs() {
  try {
    const res = await fetch(`http://127.0.0.1:${CDP_PORT}/json/list`);
    const tabs = await res.json();
    return Array.isArray(tabs) ? tabs.filter((t) => t.type === 'page' && t.webSocketDebuggerUrl) : [];
  } catch {
    return [];
  }
}

function pickBestTab(tabs, preferCallTab = true) {
  if (!tabs.length) return null;
  if (preferCallTab) {
    const callTab = tabs.find((t) => (t.url || '').includes('groupcall') || (t.url || '').includes('call'));
    if (callTab) return callTab;
  }
  const msgrTab = tabs.find((t) => (t.url || '').includes('messenger.com') || (t.url || '').includes('facebook.com'));
  return msgrTab || tabs[0];
}

function cdpSendToTab(tab, method, params = {}) {
  return new Promise((resolve) => {
    if (!tab || !tab.id) {
      resolve(null);
      return;
    }
    const sock = net.connect(CDP_PORT, '127.0.0.1');
    let settled = false;
    let upgraded = false;
    let rawBuf = Buffer.alloc(0);
    let fragChunks = [];

    const finish = (val) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      try { sock.destroy(); } catch {}
      resolve(val);
    };

    const timer = setTimeout(() => finish(null), 5000);

    sock.on('error', () => finish(null));
    sock.on('connect', () => {
      const wsKey = crypto.randomBytes(16).toString('base64');
      sock.write(
        `GET /devtools/page/${tab.id} HTTP/1.1\r\n` +
        `Host: 127.0.0.1:${CDP_PORT}\r\n` +
        `Upgrade: websocket\r\n` +
        `Connection: Upgrade\r\n` +
        `Sec-WebSocket-Key: ${wsKey}\r\n` +
        `Sec-WebSocket-Version: 13\r\n\r\n`
      );
    });

    sock.on('data', (chunk) => {
      rawBuf = Buffer.concat([rawBuf, chunk]);
      if (!upgraded) {
        const hdrEnd = rawBuf.indexOf('\r\n\r\n');
        if (hdrEnd < 0) return;
        const hdrStr = rawBuf.subarray(0, hdrEnd).toString('utf8');
        if (!hdrStr.includes('101')) {
          finish(null);
          return;
        }
        upgraded = true;
        rawBuf = rawBuf.subarray(hdrEnd + 4);
        sock.write(makeWsClientTextFrame(JSON.stringify({ id: 1, method, params })));
      }

      while (rawBuf.length >= 2) {
        const b0 = rawBuf[0];
        const b1 = rawBuf[1];
        const fin = (b0 & 0x80) !== 0;
        const opcode = b0 & 0x0f;
        const masked = (b1 & 0x80) !== 0;
        let plen = b1 & 0x7f;
        let offset = 2;

        if (plen === 126) {
          if (rawBuf.length < 4) return;
          plen = rawBuf.readUInt16BE(2);
          offset = 4;
        } else if (plen === 127) {
          if (rawBuf.length < 10) return;
          plen = Number(rawBuf.readBigUInt64BE(2));
          offset = 10;
        }

        const maskLen = masked ? 4 : 0;
        if (rawBuf.length < offset + maskLen + plen) return;
        const payload = rawBuf.subarray(offset + maskLen, offset + maskLen + plen);
        rawBuf = rawBuf.subarray(offset + maskLen + plen);

        if (opcode === 0x08) {
          finish(null);
          return;
        }
        if (opcode === 0x01 || opcode === 0x00) {
          fragChunks.push(payload);
          if (fin) {
            const fullText = Buffer.concat(fragChunks).toString('utf8');
            fragChunks = [];
            try {
              const msg = JSON.parse(fullText);
              if (msg.id === 1) {
                finish(msg.result || null);
                return;
              }
            } catch {}
          }
        }
      }
    });
  });
}

async function cdpEvalOnTab(tab, expression) {
  const res = await cdpSendToTab(tab, 'Runtime.evaluate', {
    expression,
    returnByValue: true,
    awaitPromise: true,
  });
  if (res && res.result && Object.prototype.hasOwnProperty.call(res.result, 'value')) {
    return res.result.value;
  }
  return null;
}

async function cdpEval(expression, preferCallTab = true) {
  const tabs = await listCdpTabs();
  const tab = pickBestTab(tabs, preferCallTab);
  if (!tab) return null;
  return await cdpEvalOnTab(tab, expression);
}

async function navigateChromium(targetUrl) {
  const tabs = await listCdpTabs();
  const mainTab = pickBestTab(tabs, false);
  if (mainTab) {
    await fetch(`http://127.0.0.1:${CDP_PORT}/json/activate/${mainTab.id}`).catch(() => {});
    const navRes = await cdpSendToTab(mainTab, 'Page.navigate', { url: targetUrl });
    if (navRes) return true;
  }
  await runCmd('xdotool', ['key', 'ctrl+l']);
  await sleep(80);
  await runCmd('xdotool', ['type', '--delay', '5', targetUrl]);
  await sleep(50);
  await runCmd('xdotool', ['key', 'Return']);
  return true;
}

async function inspectPageState() {
  const tabs = await listCdpTabs();
  const ordered = [];
  const callTab = pickBestTab(tabs, true);
  if (callTab) ordered.push(callTab);
  for (const t of tabs) {
    if (!callTab || t.id !== callTab.id) ordered.push(t);
  }
  if (!ordered.length) {
    return { ok: true, status: 'starting', callerName: '', hasCallButtons: false, url: '', audioClients: audioClients.size };
  }

  const expr = `(() => {
    const url = location.href || '';
    const bodyText = (document.body && document.body.innerText) ? document.body.innerText.slice(0, 2500) : '';
    const hasPass = !!document.querySelector('input[type="password"], input[name="pass"]');
    const hasEmail = !!document.querySelector('input[name="email"], input[id="email"]');
    if (url.includes('two_step_verification') || url.includes('checkpoint')) {
      return { status: 'needs_2fa', callerName: '', hasCallButtons: false, url };
    }
    if (hasPass && (hasEmail || url.includes('login'))) {
      return { status: 'needs_login', callerName: '', hasCallButtons: false, url };
    }
    const isMatch = (el, terms) => {
      if (!el) return false;
      const r = el.getBoundingClientRect();
      if (r.width <= 0 || r.height <= 0) return false;
      const aria = (el.getAttribute('aria-label') || '').toLowerCase();
      const txt = (el.innerText || '').toLowerCase();
      const title = (el.getAttribute('title') || '').toLowerCase();
      const hay = aria + ' ' + txt + ' ' + title;
      return terms.some((t) => hay.includes(t));
    };
    const buttons = Array.from(document.querySelectorAll('[role="button"], button, a[role="button"]'));
    const answerBtn = buttons.find((b) => isMatch(b, ['answer', 'accept call', 'accept', 'رد', 'قبول', 'الرد']));
    const declineBtn = buttons.find((b) => isMatch(b, ['decline', 'ignore call', 'رفض', 'تجاهل']));
    const endBtn = buttons.find((b) => isMatch(b, ['leave call', 'end call', 'hang up', 'إنهاء المكالمة', 'مغادرة المكالمة', 'إنهاء']));
    const lower = bodyText.toLowerCase();
    if (answerBtn && (declineBtn || lower.includes('incoming') || lower.includes('calling you') || bodyText.includes('يتصل بك') || bodyText.includes('مكالمة واردة'))) {
      const h = document.querySelector('[role="dialog"] h1, [role="dialog"] h2, [role="dialog"] span[dir="auto"], h1, h2');
      const callerName = h ? (h.innerText || '').trim().slice(0, 60) : '';
      return { status: 'incoming_call', callerName, hasCallButtons: false, url };
    }
    if (endBtn || url.includes('groupcall')) {
      const isRinging = lower.includes('calling...') || lower.includes('ringing') || bodyText.includes('جاري الاتصال') || bodyText.includes('يرن');
      return { status: isRinging ? 'ringing' : 'in_call', callerName: '', hasCallButtons: false, url };
    }
    const audioCallBtn = buttons.find((b) => isMatch(b, ['start a voice call', 'start an audio call', 'voice call', 'audio call', 'بدء مكالمة صوتية', 'مكالمة صوتية']));
    const videoCallBtn = buttons.find((b) => isMatch(b, ['start a video call', 'video call', 'بدء مكالمة فيديو', 'مكالمة فيديو']));
    return { status: 'ready', callerName: '', hasCallButtons: !!(audioCallBtn || videoCallBtn), url };
  })()`;

  for (const tab of ordered) {
    const res = await cdpEvalOnTab(tab, expr);
    if (res && (res.status === 'incoming_call' || res.status === 'in_call' || res.status === 'ringing')) {
      await fetch(`http://127.0.0.1:${CDP_PORT}/json/activate/${tab.id}`).catch(() => {});
      return { ok: true, ...res, autoDialState, audioClients: audioClients.size };
    }
  }

  const primary = await cdpEvalOnTab(ordered[0], expr);
  if (primary) {
    if (primary.status === 'ready' || primary.status === 'in_call' || primary.status === 'ringing') {
      backupCookiesIfLoggedIn(ordered[0]).catch(() => {});
    }
    return { ok: true, ...primary, autoDialState, audioClients: audioClients.size };
  }
  return { ok: true, status: 'loading', callerName: '', hasCallButtons: false, url: ordered[0].url || '', autoDialState, audioClients: audioClients.size };
}

async function backupCookiesIfLoggedIn(tab) {
  try {
    const res = await cdpSendToTab(tab, 'Network.getAllCookies');
    if (res && Array.isArray(res.cookies) && res.cookies.length > 0) {
      const hasAuth = res.cookies.some((c) => c.name === 'c_user' || c.name === 'xs');
      if (hasAuth) {
        const json = JSON.stringify(res.cookies);
        if (json !== savedCookiesRaw) {
          savedCookiesRaw = json;
          try {
            fs.mkdirSync(PROFILE_DIR, { recursive: true });
            fs.writeFileSync(`${PROFILE_DIR}/saved_cookies.json`, json, 'utf8');
            console.log('[cookies] auto-saved', res.cookies.length, 'session cookies to', PROFILE_DIR);
          } catch {}
        }
      }
    }
  } catch {}
}

async function dismissCookieBannerIfPresent(tab) {
  await cdpEvalOnTab(tab, `(() => {
    const btns = Array.from(document.querySelectorAll('[role="button"], button'));
    const b = btns.find((el) => {
      const t = ((el.getAttribute('aria-label') || '') + ' ' + (el.innerText || '')).toLowerCase();
      return t.includes('allow all cookies') || t.includes('decline optional cookies') || t.includes('السماح بملفات تعريف الارتباط');
    });
    if (b) { b.click(); return true; }
    return false;
  })()`);
}

async function clickElementViaXdotoolAndDom(tab, matchTerms) {
  const termsJson = JSON.stringify(matchTerms);
  const pos = await cdpEvalOnTab(tab, `(() => {
    const terms = ${termsJson};
    const btns = Array.from(document.querySelectorAll('[role="button"], button, a[role="button"]'));
    for (const el of btns) {
      const r = el.getBoundingClientRect();
      if (r.width <= 0 || r.height <= 0) continue;
      const hay = ((el.getAttribute('aria-label') || '') + ' ' + (el.innerText || '') + ' ' + (el.getAttribute('title') || '')).toLowerCase();
      if (terms.some((t) => hay.includes(t))) {
        el.scrollIntoView({ block: 'center', inline: 'center' });
        const r2 = el.getBoundingClientRect();
        return { x: Math.round(r2.left + r2.width / 2), y: Math.round(r2.top + r2.height / 2) };
      }
    }
    return null;
  })()`);
  if (!pos) return false;
  await fetch(`http://127.0.0.1:${CDP_PORT}/json/activate/${tab.id}`).catch(() => {});
  await sleep(100);
  // Dispatch direct CDP mouse events (accurate inside headless/kiosk viewport), with xdotool fallback
  const mv = await cdpSendToTab(tab, 'Input.dispatchMouseEvent', { type: 'mouseMoved', x: pos.x, y: pos.y, button: 'none' });
  await sleep(40);
  const dn = await cdpSendToTab(tab, 'Input.dispatchMouseEvent', { type: 'mousePressed', x: pos.x, y: pos.y, button: 'left', clickCount: 1 });
  await sleep(55);
  const up = await cdpSendToTab(tab, 'Input.dispatchMouseEvent', { type: 'mouseReleased', x: pos.x, y: pos.y, button: 'left', clickCount: 1 });
  if (!mv || !dn || !up) {
    await runCmd('xdotool', ['mousemove', '--sync', String(pos.x), String(pos.y), 'click', '1']);
  }
  return true;
}

async function autoDialThread(uid, mode, gen) {
  autoDialState = 'dialing';
  const targetTerms = mode === 'video'
    ? ['start a video call', 'video call', 'بدء مكالمة فيديو', 'إجراء مكالمة فيديو', 'مكالمة فيديو', 'اتصال فيديو']
    : ['start a voice call', 'start an audio call', 'voice call', 'audio call', 'بدء مكالمة صوتية', 'إجراء مكالمة صوتية', 'مكالمة صوتية', 'اتصال صوتي'];

  for (let i = 0; i < 24; i++) {
    if (gen !== autoDialGen) return;
    await sleep(650);
    if (gen !== autoDialGen) return;

    const tabs = await listCdpTabs();
    const tab = pickBestTab(tabs, false);
    if (!tab) continue;

    await dismissCookieBannerIfPresent(tab);

    const state = await cdpEvalOnTab(tab, `(() => {
      const url = location.href || '';
      const hasPass = !!document.querySelector('input[type="password"], input[name="pass"]');
      if (hasPass) return 'needs_login';
      if (url.includes('two_step_verification') || url.includes('checkpoint')) return 'needs_2fa';
      return url;
    })()`);

    if (state === 'needs_login' || state === 'needs_2fa') {
      autoDialState = 'needs_login';
      return;
    }

    if (uid && typeof state === 'string' && !state.includes(uid) && i < 6) {
      continue;
    }

    const clicked = await clickElementViaXdotoolAndDom(tab, targetTerms);
    if (clicked) {
      autoDialState = 'clicked';
      return;
    }
  }
  if (gen === autoDialGen) {
    autoDialState = 'timeout';
  }
}

async function performAutoLogin(email, password) {
  const tabs = await listCdpTabs();
  const tab = pickBestTab(tabs, false);
  if (!tab) return false;
  await fetch(`http://127.0.0.1:${CDP_PORT}/json/activate/${tab.id}`).catch(() => {});
  await dismissCookieBannerIfPresent(tab);

  const ok = await cdpEvalOnTab(tab, `((email, password) => {
    const emailEl = document.querySelector('input[name="email"], input#email, input[type="email"]');
    const passEl = document.querySelector('input[name="pass"], input#pass, input[type="password"]');
    if (!passEl) return false;
    const setter = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value').set;
    if (emailEl && email) {
      emailEl.focus();
      setter.call(emailEl, email);
      emailEl.dispatchEvent(new Event('input', { bubbles: true }));
      emailEl.dispatchEvent(new Event('change', { bubbles: true }));
    }
    passEl.focus();
    setter.call(passEl, password);
    passEl.dispatchEvent(new Event('input', { bubbles: true }));
    passEl.dispatchEvent(new Event('change', { bubbles: true }));
    const btn = document.querySelector('button[name="login"], button#loginbutton, button[type="submit"], [role="button"][tabindex="0"]');
    if (btn) {
      btn.click();
    } else if (passEl.form) {
      passEl.form.submit();
    }
    return true;
  })(${JSON.stringify(email)}, ${JSON.stringify(password)})`);

  if (ok) {
    await sleep(300);
    await runCmd('xdotool', ['key', 'Return']);
  }
  return !!ok;
}

async function clickAcrossAllTabs(matchTerms, closePopupAfter = false) {
  const tabs = await listCdpTabs();
  const ordered = [];
  const callTab = pickBestTab(tabs, true);
  if (callTab) ordered.push(callTab);
  for (const t of tabs) {
    if (!callTab || t.id !== callTab.id) ordered.push(t);
  }
  let anyClicked = false;
  for (const tab of ordered) {
    const clicked = await clickElementViaXdotoolAndDom(tab, matchTerms);
    if (clicked) {
      anyClicked = true;
      if (closePopupAfter && (tab.url || '').includes('groupcall')) {
        await sleep(500);
        await fetch(`http://127.0.0.1:${CDP_PORT}/json/close/${tab.id}`).catch(() => {});
      }
      break;
    }
  }
  return anyClicked;
}

async function captureScreenJpeg() {
  const now = Date.now();
  if (lastJpeg && now - lastJpegAt < 250) {
    return lastJpeg;
  }
  if (captureInFlight) {
    if (now - lastCaptureStartAt > 4000) {
      captureInFlight = false;
    } else {
      return lastJpeg;
    }
  }
  captureInFlight = true;
  lastCaptureStartAt = Date.now();
  try {
    const tabs = await listCdpTabs();
    const tab = pickBestTab(tabs, true) || (tabs.length > 0 ? tabs[0] : null);
    if (!tab) return lastJpeg;
    const res = await cdpSendToTab(tab, 'Page.captureScreenshot', {
      format: 'jpeg',
      quality: 45,
    });
    if (res && res.data) {
      lastJpeg = Buffer.from(res.data, 'base64');
      lastJpegAt = Date.now();
    }
  } catch {
    // Return previous cached frame if CDP is busy
  } finally {
    captureInFlight = false;
  }
  return lastJpeg;
}

function checkToken(reqUrl, headers) {
  if (!BRIDGE_TOKEN) return true;
  const auth = headers.authorization || '';
  if (auth === `Bearer ${BRIDGE_TOKEN}`) return true;
  const qToken = reqUrl.searchParams.get('token') || '';
  return qToken === BRIDGE_TOKEN;
}

function readJsonBody(req) {
  return new Promise((resolve) => {
    const bodyChunks = [];
    req.on('data', (c) => bodyChunks.push(c));
    req.on('end', () => {
      try {
        resolve(JSON.parse(Buffer.concat(bodyChunks).toString('utf8') || '{}'));
      } catch {
        resolve({});
      }
    });
  });
}

/* ---- Minimal RFC 6455 WebSocket Binary Frame Encoder/Decoder ---- */
function makeWsBinaryFrame(payload) {
  const len = payload.length;
  if (len < 126) {
    const out = Buffer.allocUnsafe(2 + len);
    out[0] = 0x82;
    out[1] = len;
    payload.copy(out, 2);
    return out;
  }
  const out = Buffer.allocUnsafe(4 + len);
  out[0] = 0x82;
  out[1] = 126;
  out.writeUInt16BE(len, 2);
  payload.copy(out, 4);
  return out;
}

function broadcastAudioFrame(pcm320) {
  const frame = makeWsBinaryFrame(pcm320);
  for (const sock of audioClients) {
    if (!sock.destroyed && sock.writable) {
      sock.write(frame);
    } else {
      audioClients.delete(sock);
    }
  }
}

function attachWsAudioSocket(socket) {
  audioClients.add(socket);
  let buf = Buffer.alloc(0);

  socket.on('data', (chunk) => {
    buf = Buffer.concat([buf, chunk]);
    while (buf.length >= 2) {
      const b0 = buf[0];
      const b1 = buf[1];
      const opcode = b0 & 0x0f;
      const masked = (b1 & 0x80) !== 0;
      let plen = b1 & 0x7f;
      let offset = 2;

      if (plen === 126) {
        if (buf.length < 4) return;
        plen = buf.readUInt16BE(2);
        offset = 4;
      } else if (plen === 127) {
        if (buf.length < 10) return;
        plen = Number(buf.readBigUInt64BE(2));
        offset = 10;
      }

      const maskLen = masked ? 4 : 0;
      if (buf.length < offset + maskLen + plen) return;

      let payload = buf.subarray(offset + maskLen, offset + maskLen + plen);
      if (masked) {
        const mask = buf.subarray(offset, offset + 4);
        const unmasked = Buffer.allocUnsafe(plen);
        for (let i = 0; i < plen; i++) {
          unmasked[i] = payload[i] ^ mask[i & 3];
        }
        payload = unmasked;
      }
      buf = buf.subarray(offset + maskLen + plen);

      if (opcode === 0x08) {
        socket.end();
        audioClients.delete(socket);
        return;
      }
      if (opcode === 0x09) {
        const pong = Buffer.allocUnsafe(2 + payload.length);
        pong[0] = 0x8a;
        pong[1] = Math.min(125, payload.length);
        payload.copy(pong, 2, 0, Math.min(125, payload.length));
        socket.write(pong);
        continue;
      }
      if (opcode === 0x02 && payload.length > 0 && micFd && callAudioActive) {
        lastMicWriteAt = Date.now();
        try { fs.writeSync(micFd, payload); } catch {}
      }
    }
  });

  socket.on('close', () => audioClients.delete(socket));
  socket.on('error', () => audioClients.delete(socket));
}

const server = http.createServer(async (req, res) => {
  const reqUrl = new URL(req.url || '/', `http://${req.headers.host || 'localhost'}`);

  if (reqUrl.pathname === '/health') {
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({
      ok: true,
      ready: bridgeReady,
      starting: !!bridgeStartPromise && !bridgeReady,
      error: bridgeError || undefined,
      audioClients: audioClients.size,
      width: SCREEN_W,
      height: SCREEN_H,
    }));
    return;
  }

  if (!checkToken(reqUrl, req.headers)) {
    if (reqUrl.pathname === '/' && req.method === 'GET') {
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
      res.end(`<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"><title>Cloud Messenger</title></head>
<body style="margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;background:#0f172a;color:#fff;font-family:sans-serif">
<form onsubmit="go(event)" style="background:#1e293b;padding:24px;border-radius:14px;width:90%;max-width:360px;text-align:center">
  <h3 style="margin:0 0 12px">Cloud Messenger</h3>
  <input id="t" type="password" placeholder="Paste BRIDGE_TOKEN" style="width:100%;box-sizing:border-box;padding:10px;border-radius:8px;border:1px solid #475569;background:#0f172a;color:#fff;margin-bottom:12px"/>
  <button type="submit" style="width:100%;padding:10px;border-radius:8px;border:0;background:#2563eb;color:#fff;font-weight:bold;cursor:pointer">Open</button>
</form>
<script>
var saved=localStorage.getItem('bridge_token')||'';
if(saved&&!location.search.includes('token=')){location.replace('/?token='+encodeURIComponent(saved));}
function go(e){e.preventDefault();var v=document.getElementById('t').value.trim();if(!v)return;localStorage.setItem('bridge_token',v);location.href='/?token='+encodeURIComponent(v);}
</script></body></html>`);
      return;
    }
    res.writeHead(401, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ error: 'Unauthorized' }));
    return;
  }

  if (reqUrl.pathname === '/start') {
    ensureBridgeStarted('https://www.messenger.com');
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ ok: true, ready: bridgeReady, starting: !bridgeReady }));
    return;
  }

  if (reqUrl.pathname === '/status') {
    if (!bridgeStartPromise) {
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ok: true, status: 'starting', callerName: '', hasCallButtons: false, url: '', audioClients: audioClients.size }));
      return;
    }
    const now = Date.now();
    if (lastStatusObj && now - lastStatusAt < 1500) {
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ...lastStatusObj, audioClients: audioClients.size }));
      return;
    }
    const st = await inspectPageState();
    lastStatusObj = st;
    lastStatusAt = Date.now();
    const shouldStreamAudio = st.status === 'in_call' || st.status === 'ringing' || st.status === 'incoming_call';
    setCallAudioActive(shouldStreamAudio);
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify(st));
    return;
  }

  if (reqUrl.pathname === '/screen.jpg') {
    ensureBridgeStarted('https://www.messenger.com');
    const img = await captureScreenJpeg();
    if (!img) {
      res.writeHead(503, { 'Content-Type': 'text/plain' });
      res.end('Capturing screen...');
      return;
    }
    res.writeHead(200, {
      'Content-Type': 'image/jpeg',
      'Cache-Control': 'no-store',
      'Content-Length': img.length,
    });
    res.end(img);
    return;
  }

  if (reqUrl.pathname === '/call') {
    const uid = (reqUrl.searchParams.get('uid') || '').replace(/[^0-9]/g, '');
    const mode = reqUrl.searchParams.get('mode') === 'video' ? 'video' : 'audio';
    const autoDial = reqUrl.searchParams.get('auto') !== '0';
    const targetUrl = uid ? `https://www.messenger.com/t/${uid}` : 'https://www.messenger.com/';
    autoDialGen++;
    const gen = autoDialGen;
    if (!bridgeStartPromise) {
      ensureBridgeStarted(targetUrl);
    } else {
      await navigateChromium(targetUrl);
    }
    if (uid && autoDial) {
      setCallAudioActive(true);
      autoDialThread(uid, mode, gen).catch(() => {});
    } else {
      autoDialState = 'idle';
    }
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ ok: true, url: targetUrl, mode, autoDial: !!(uid && autoDial) }));
    return;
  }

  if (reqUrl.pathname === '/login' && req.method === 'POST') {
    const body = await readJsonBody(req);
    const ok = await performAutoLogin(String(body.email || ''), String(body.password || ''));
    await sleep(1200);
    const st = await inspectPageState();
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ ok, ...st }));
    return;
  }

  if (reqUrl.pathname === '/answer' && req.method === 'POST') {
    setCallAudioActive(true);
    const ok = await clickAcrossAllTabs(['answer', 'accept call', 'accept', 'رد', 'قبول', 'الرد'], false);
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ ok }));
    return;
  }

  if (reqUrl.pathname === '/hangup' && req.method === 'POST') {
    autoDialGen++;
    autoDialState = 'idle';
    setCallAudioActive(false);
    const ok = await clickAcrossAllTabs(['leave call', 'end call', 'hang up', 'decline', 'ignore call', 'إنهاء المكالمة', 'مغادرة المكالمة', 'إنهاء', 'رفض'], true);
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ ok }));
    return;
  }

  if (reqUrl.pathname === '/input' && req.method === 'POST') {
    try {
      ensureBridgeStarted('https://www.messenger.com');
      const body = await readJsonBody(req);
      if (body.action === 'click') {
        const x = Math.max(0, Math.min(SCREEN_W - 1, Math.round(Number(body.x) || 0)));
        const y = Math.max(0, Math.min(SCREEN_H - 1, Math.round(Number(body.y) || 0)));
        console.log('[input] click', x, y);
        const tabs = await listCdpTabs();
        const tab = pickBestTab(tabs, true);
        if (tab) {
          await cdpSendToTab(tab, 'Input.dispatchMouseEvent', { type: 'mouseMoved', x: Math.max(0, x - 24), y: Math.max(0, y - 16), button: 'none' });
          await sleep(45);
          await cdpSendToTab(tab, 'Input.dispatchMouseEvent', { type: 'mouseMoved', x: Math.max(0, x - 5), y: Math.max(0, y - 3), button: 'none' });
          await sleep(35);
          await cdpSendToTab(tab, 'Input.dispatchMouseEvent', { type: 'mouseMoved', x, y, button: 'none' });
          await sleep(40);
          await cdpSendToTab(tab, 'Input.dispatchMouseEvent', { type: 'mousePressed', x, y, button: 'left', clickCount: 1 });
          await sleep(55);
          await cdpSendToTab(tab, 'Input.dispatchMouseEvent', { type: 'mouseReleased', x, y, button: 'left', clickCount: 1 });
        } else {
          await runCmd('xdotool', ['mousemove', '--sync', String(x), String(y), 'click', '1']);
        }
        lastJpegAt = 0;
      } else if (body.action === 'type') {
        const text = String(body.text || '');
        console.log('[input] type len=' + text.length + ' submit=' + !!body.submit);
        if (text) {
          await runCmd('xdotool', ['type', '--delay', '12', text]);
        }
        if (body.submit) {
          await runCmd('xdotool', ['key', 'Return']);
        }
        lastJpegAt = 0;
      } else if (body.action === 'key') {
        const key = String(body.key || 'Return').replace(/[^a-zA-Z0-9_+]/g, '');
        console.log('[input] key', key);
        if (key) await runCmd('xdotool', ['key', key]);
        lastJpegAt = 0;
      } else if (body.action === 'scroll') {
        const dy = Number(body.dy) || 0;
        const deltaPx = dy < 0 ? -360 : 360;
        const btn = dy < 0 ? '4' : '5';
        const keyName = dy < 0 ? 'Page_Up' : 'Page_Down';
        const domKey = dy < 0 ? 'PageUp' : 'PageDown';
        const vk = dy < 0 ? 33 : 34;
        const cx = Math.round(SCREEN_W / 2);
        const cy = Math.round(SCREEN_H / 2);
        console.log('[input] scroll', deltaPx);
        const tabs = await listCdpTabs();
        const tab = pickBestTab(tabs, true);
        if (tab) {
          await cdpSendToTab(tab, 'Input.dispatchMouseEvent', {
            type: 'mouseWheel',
            x: cx,
            y: cy,
            deltaX: 0,
            deltaY: deltaPx,
          });
          await cdpSendToTab(tab, 'Input.dispatchKeyEvent', {
            type: 'keyDown',
            key: domKey,
            code: domKey,
            windowsVirtualKeyCode: vk,
          });
          await cdpSendToTab(tab, 'Input.dispatchKeyEvent', {
            type: 'keyUp',
            key: domKey,
            code: domKey,
            windowsVirtualKeyCode: vk,
          });
          await cdpEvalOnTab(tab, `(() => {
            const d = ${deltaPx};
            window.scrollBy(0, d);
            const se = document.scrollingElement || document.documentElement || document.body;
            if (se) se.scrollTop += d;
            const els = Array.from(document.querySelectorAll('div, main, section, [role="dialog"]'));
            for (const el of els) {
              const st = getComputedStyle(el);
              if ((st.overflowY === 'auto' || st.overflowY === 'scroll') && el.scrollHeight > el.clientHeight + 20) {
                el.scrollTop += d;
              }
            }
            if (d > 0) {
              const btns = Array.from(document.querySelectorAll('[role="button"], button, a')).filter((b) => {
                const t = ((b.innerText || '') + ' ' + (b.getAttribute('aria-label') || '')).toLowerCase();
                return t.includes('skip') || t.includes('continue') || t.includes('not now') || t.includes('تخطي') || t.includes('متابعة') || t.includes('ليس الآن');
              });
              if (btns.length > 0) btns[btns.length - 1].scrollIntoView({ block: 'center' });
            }
            return true;
          })()`);
        }
        await runCmd('xdotool', ['mousemove', '--sync', String(cx), String(cy), 'click', '--repeat', '6', btn]);
        await runCmd('xdotool', ['key', keyName]);
        lastJpegAt = 0;
      } else if (body.action === 'open' && body.url) {
        await navigateChromium(String(body.url));
        lastJpegAt = 0;
      }
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ok: true }));
    } catch (e) {
      res.writeHead(400, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ error: String(e) }));
    }
    return;
  }

  if (reqUrl.pathname === '/cookies' && req.method === 'POST') {
    try {
      ensureBridgeStarted('https://www.messenger.com');
      const body = await readJsonBody(req);
      const raw = typeof body.cookies === 'string' ? body.cookies : JSON.stringify(body.cookies || []);
      const result = await applyCookiesToChromium(raw, String(body.url || 'https://www.messenger.com/'));
      if (result.ok) {
        savedCookiesRaw = raw;
      }
      lastJpegAt = 0;
      res.writeHead(result.ok ? 200 : 400, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify(result));
    } catch (e) {
      res.writeHead(400, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ok: false, error: String(e && e.message ? e.message : e) }));
    }
    return;
  }

  res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
  res.end(`<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"><title>Cloud Messenger</title></head>
<body style="margin:0;background:#111;color:#fff;font-family:sans-serif;text-align:center;">
<div style="padding:8px;background:#1f2937;display:flex;gap:8px;justify-content:center;align-items:center;flex-wrap:wrap">
  <span>Cloud Messenger (${SCREEN_W}x${SCREEN_H})</span>
  <button onclick="send({action:'scroll',dy:-3})">Scroll Up</button>
  <button onclick="send({action:'scroll',dy:3})">Scroll Down</button>
  <button onclick="send({action:'key',key:'Return'})">Enter</button>
  <button onclick="send({action:'open',url:'https://www.messenger.com/'})">Open Messenger</button>
</div>
<div style="padding:8px;background:#111827;border-bottom:1px solid #374151;display:flex;gap:6px;justify-content:center;align-items:center;flex-wrap:wrap">
  <input id="ck" type="password" placeholder="Paste FB/Messenger cookies (JSON or c_user=...; xs=...;)" style="width:360px;max-width:70vw;padding:6px;border-radius:6px;border:1px solid #4b5563;background:#0f172a;color:#fff"/>
  <button onclick="importCookies()" style="padding:6px 12px;border-radius:6px;background:#2563eb;color:#fff;border:0;cursor:pointer">Import Cookies</button>
  <span id="ckmsg" style="font-size:12px;color:#93c5fd"></span>
</div>
<img id="scr" style="max-width:100%;height:auto;cursor:pointer;display:block;margin:8px auto"/>
<script>
var tok=new URLSearchParams(location.search).get('token')||'';
var q=tok?'?token='+encodeURIComponent(tok)+'&':'?';
var img=document.getElementById('scr');
function refresh(){img.src='/screen.jpg'+q+'t='+Date.now();}
function send(body){
  var xh=new XMLHttpRequest();
  xh.open('POST','/input'+(tok?'?token='+encodeURIComponent(tok):''),true);
  xh.setRequestHeader('Content-Type','application/json');
  xh.onload=function(){setTimeout(refresh,150);};
  xh.send(JSON.stringify(body));
}
function importCookies(){
  var val=document.getElementById('ck').value.trim();
  var msg=document.getElementById('ckmsg');
  if(!val){msg.textContent='Paste cookies first';return;}
  msg.textContent='Applying...';
  var xh=new XMLHttpRequest();
  xh.open('POST','/cookies'+(tok?'?token='+encodeURIComponent(tok):''),true);
  xh.setRequestHeader('Content-Type','application/json');
  xh.onload=function(){
    try{
      var r=JSON.parse(xh.responseText||'{}');
      msg.textContent=r.ok?('OK ('+r.count+' cookies) - opening Messenger...'):('Error: '+(r.error||xh.status));
      if(r.ok)document.getElementById('ck').value='';
    }catch(e){msg.textContent='Error '+xh.status;}
    setTimeout(refresh,600);
  };
  xh.send(JSON.stringify({cookies:val}));
}
refresh();
setInterval(refresh,600);
img.onclick=function(e){
  var r=img.getBoundingClientRect();
  var x=(e.clientX-r.left)*(img.naturalWidth/r.width);
  var y=(e.clientY-r.top)*(img.naturalHeight/r.height);
  send({action:'click',x:x,y:y});
};
</script></body></html>`);
});

server.on('upgrade', (req, socket) => {
  const reqUrl = new URL(req.url || '/', `http://${req.headers.host || 'localhost'}`);
  if (reqUrl.pathname !== '/audio' || !checkToken(reqUrl, req.headers)) {
    socket.write('HTTP/1.1 401 Unauthorized\r\n\r\n');
    socket.destroy();
    return;
  }
  const key = req.headers['sec-websocket-key'];
  if (!key) {
    socket.destroy();
    return;
  }
  const accept = crypto
    .createHash('sha1')
    .update(String(key).trim() + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11')
    .digest('base64');

  socket.write(
    'HTTP/1.1 101 Switching Protocols\r\n' +
    'Upgrade: websocket\r\n' +
    'Connection: Upgrade\r\n' +
    `Sec-WebSocket-Accept: ${accept}\r\n\r\n`
  );
  socket.setNoDelay(true);
  ensureBridgeStarted('https://www.messenger.com');
  setCallAudioActive(true);
  attachWsAudioSocket(socket);
});

server.on('error', (err) => {
  console.error('HTTP server error:', err);
});

server.listen(PORT, '0.0.0.0', () => {
  console.log(`CloudBrowser Call Bridge listening on 0.0.0.0:${PORT} (lazy Chromium mode)`);
});

function parseCookiesInput(raw) {
  const text = String(raw || '').trim();
  if (!text) return [];
  const defaultExp = Math.floor(Date.now() / 1000) + 60 * 60 * 24 * 365;
  const out = [];

  if (text.startsWith('[')) {
    const arr = JSON.parse(text);
    if (Array.isArray(arr)) {
      const coreAuth = new Set(['c_user', 'xs', 'datr', 'sb', 'fr', 'dpr', 'wd']);
      for (const c of arr) {
        if (!c || !c.name || c.value === undefined || c.value === null) continue;
        const name = String(c.name).trim();
        const value = String(c.value);
        const domain = String(c.domain || '.facebook.com').trim();
        const expires = Number(c.expirationDate || c.expires || defaultExp);
        const base = {
          name,
          value,
          path: String(c.path || '/'),
          secure: c.secure !== false,
          httpOnly: !!c.httpOnly,
          sameSite: c.sameSite === 'no_restriction' || c.sameSite === 'None' ? 'None' : (c.sameSite === 'strict' ? 'Strict' : 'Lax'),
          expires: Number.isFinite(expires) && expires > 0 ? expires : defaultExp,
        };
        if (coreAuth.has(name)) {
          out.push({ ...base, domain: '.facebook.com', secure: true, sameSite: 'None' });
          out.push({ ...base, domain: '.messenger.com', secure: true, sameSite: 'None' });
        } else {
          if (base.sameSite === 'None') base.secure = true;
          out.push({ ...base, domain });
        }
      }
      return out;
    }
  }

  // Fallback: "c_user=...; xs=...; datr=...;" cookie header string
  const parts = text.split(';');
  for (const part of parts) {
    const eq = part.indexOf('=');
    if (eq <= 0) continue;
    const name = part.slice(0, eq).trim();
    const value = part.slice(eq + 1).trim();
    if (!name || !value) continue;
    for (const domain of ['.facebook.com', '.messenger.com']) {
      out.push({
        name,
        value,
        domain,
        path: '/',
        secure: true,
        httpOnly: name === 'xs' || name === 'datr' || name === 'sb' || name === 'fr',
        sameSite: 'None',
        expires: defaultExp,
      });
    }
  }
  return out;
}

async function applyCookiesToChromium(raw, targetUrl = 'https://www.messenger.com/') {
  const cookies = parseCookiesInput(raw);
  if (!cookies.length) {
    return { ok: false, count: 0, error: 'No valid cookies found' };
  }
  let tab = null;
  for (let i = 0; i < 20; i++) {
    const tabs = await listCdpTabs();
    tab = pickBestTab(tabs, false);
    if (tab) break;
    await sleep(400);
  }
  if (!tab) {
    return { ok: false, count: 0, error: 'Chromium not ready yet' };
  }
  let applied = 0;
  for (const c of cookies) {
    const res = await cdpSendToTab(tab, 'Network.setCookie', c);
    if (res && res.success) applied++;
  }
  console.log('[cookies] applied', applied, 'of', cookies.length);
  if (applied > 0) {
    try {
      fs.writeFileSync(`${PROFILE_DIR}/saved_cookies.json`, typeof raw === 'string' ? raw : JSON.stringify(raw), 'utf8');
      console.log('[cookies] saved', applied, 'cookies to disk cache');
    } catch {}
  }
  await cdpSendToTab(tab, 'Page.navigate', { url: targetUrl });
  lastJpegAt = 0;
  return { ok: applied > 0, count: applied };
}
