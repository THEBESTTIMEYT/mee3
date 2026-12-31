import { useState } from 'react';
import { Lock, Send, ChevronLeft, KeyRound, Search, LogOut } from 'lucide-react';

type PreviewScreen = 'login' | 'rooms' | 'timeline' | 'recovery';

interface DemoMessage {
  id: string;
  sender: string;
  body: string;
  time: string;
  outgoing: boolean;
  encrypted: boolean;
}

interface DemoRoom {
  id: string;
  name: string;
  initials: string;
  color: string;
  bridge: string;
  unread: number;
  time: string;
  messages: DemoMessage[];
}

const INITIAL_ROOMS: DemoRoom[] = [
  {
    id: 'wa-1',
    name: 'Tariq Al-Mansoor',
    initials: 'TA',
    color: '#0084FF',
    bridge: 'WhatsApp',
    unread: 1,
    time: '10:42',
    messages: [
      {
        id: 'm1',
        sender: 'Tariq Al-Mansoor',
        body: 'مرحباً! هل يعمل تطبيق Messenger على iPad mini 1 الآن؟',
        time: '10:40',
        outgoing: false,
        encrypted: true,
      },
      {
        id: 'm2',
        sender: 'You',
        body: 'Yes — reading and sending Megolm E2EE directly to matrix.beeper.com.',
        time: '10:42',
        outgoing: true,
        encrypted: true,
      },
    ],
  },
  {
    id: 'fb-2',
    name: 'Nadia Hassan',
    initials: 'NH',
    color: '#0EA5E9',
    bridge: 'Messenger',
    unread: 0,
    time: '09:15',
    messages: [
      {
        id: 'm3',
        sender: 'Nadia Hassan',
        body: 'Got your encrypted reply from the old iPad. No proxy needed!',
        time: '09:15',
        outgoing: false,
        encrypted: true,
      },
    ],
  },
  {
    id: 'ig-3',
    name: 'Design Team',
    initials: 'DT',
    color: '#10B981',
    bridge: 'Instagram',
    unread: 0,
    time: 'Yesterday',
    messages: [
      {
        id: 'm4',
        sender: 'Omar',
        body: 'Updated the standalone AppIcon83.5x83.5@2x.png asset.',
        time: 'Yesterday',
        outgoing: false,
        encrypted: true,
      },
    ],
  },
];

export function IOS9Preview() {
  const [screen, setScreen] = useState<PreviewScreen>('login');
  const [isRTL, setIsRTL] = useState(false);
  const [homeserver, setHomeserver] = useState('https://matrix.beeper.com');
  const [username, setUsername] = useState('');
  const [secret, setSecret] = useState('syt_demo_beeper_access_token_example');
  const [rooms, setRooms] = useState<DemoRoom[]>(INITIAL_ROOMS);
  const [activeRoomId, setActiveRoomId] = useState<string>(INITIAL_ROOMS[0].id);
  const [roomSearch, setRoomSearch] = useState('');
  const [composerText, setComposerText] = useState('');
  const [recoveryKey, setRecoveryKey] = useState('');
  const [recoveryStatus, setRecoveryStatus] = useState('');
  const [sendNotice, setSendNotice] = useState('');

  const activeRoom = rooms.find((r) => r.id === activeRoomId) ?? rooms[0];
  const filteredRooms = rooms.filter((r) =>
    r.name.toLowerCase().includes(roomSearch.trim().toLowerCase())
  );

  const handleSignIn = (e: React.FormEvent) => {
    e.preventDefault();
    if (!secret.trim()) {
      return;
    }
    setScreen('rooms');
  };

  const handleSendMessage = (e: React.FormEvent) => {
    e.preventDefault();
    const text = composerText.trim();
    if (!text) {
      return;
    }
    const newMsg: DemoMessage = {
      id: `local-${Date.now()}`,
      sender: 'You',
      body: text,
      time: 'Now',
      outgoing: true,
      encrypted: true,
    };
    setRooms((prev) =>
      prev.map((r) =>
        r.id === activeRoom.id
          ? { ...r, time: 'Now', unread: 0, messages: [...r.messages, newMsg] }
          : r
      )
    );
    setComposerText('');
    setSendNotice('Encrypted with Megolm v1 & dispatched via Olm sendToDevice.');
    window.setTimeout(() => setSendNotice(''), 2600);
  };

  const handleImportKey = (e: React.FormEvent) => {
    e.preventDefault();
    const cleaned = recoveryKey.trim();
    if (!cleaned.startsWith('EsT')) {
      setRecoveryStatus('Sample preview expects a Beeper key starting with EsTD.');
      return;
    }
    setRecoveryStatus('Derived 4S HKDF-SHA256 key and unlocked sample backup sessions.');
    window.setTimeout(() => {
      setRecoveryStatus('');
      setScreen('rooms');
    }, 1000);
  };

  return (
    <div className="mx-auto max-w-[1100px] px-4 py-8 sm:px-6">
      <div className="flex flex-col gap-4 border-b border-slate-200 pb-6 sm:flex-row sm:items-end sm:justify-between">
        <div>
          <h1
            className="text-2xl font-bold tracking-tight text-slate-900 sm:text-3xl"
            style={{ textWrap: 'balance' }}
          >
            Interactive iOS 9.3.5 App Preview
          </h1>
          <p className="mt-2 max-w-[66ch] text-sm leading-relaxed text-slate-600">
            Test the UIKit flow modeled directly from <span className="font-mono text-xs text-slate-800">LoginVC</span>, <span className="font-mono text-xs text-slate-800">RoomListVC</span>, <span className="font-mono text-xs text-slate-800">RoomTimelineVC</span>, and <span className="font-mono text-xs text-slate-800">RecoveryKeyVC</span> using local sample data.
          </p>
        </div>

        <div className="flex shrink-0 items-center gap-1 rounded-lg bg-slate-100 p-1">
          <button
            type="button"
            onClick={() => setIsRTL(false)}
            className={`min-h-[36px] shrink-0 whitespace-nowrap rounded-md px-3 py-1.5 text-xs font-medium transition-colors ${
              !isRTL ? 'bg-white text-slate-900 shadow-xs' : 'text-slate-600 hover:text-slate-900'
            }`}
          >
            English (LTR)
          </button>
          <button
            type="button"
            onClick={() => setIsRTL(true)}
            className={`min-h-[36px] shrink-0 whitespace-nowrap rounded-md px-3 py-1.5 text-xs font-medium transition-colors ${
              isRTL ? 'bg-white text-slate-900 shadow-xs' : 'text-slate-600 hover:text-slate-900'
            }`}
          >
            العربية (RTL)
          </button>
        </div>
      </div>

      {/* Screen switcher helper */}
      <div className="mt-5 flex flex-wrap items-center gap-2 text-xs">
        <span className="text-slate-500">Jump to screen:</span>
        {(
          [
            ['login', 'LoginVC'],
            ['rooms', 'RoomListVC'],
            ['timeline', 'RoomTimelineVC'],
            ['recovery', 'RecoveryKeyVC'],
          ] as Array<[PreviewScreen, string]>
        ).map(([id, label]) => (
          <button
            key={id}
            type="button"
            onClick={() => setScreen(id)}
            className={`min-h-[32px] whitespace-nowrap rounded-md px-2.5 py-1 font-mono text-xs transition-colors ${
              screen === id
                ? 'bg-[#0084FF] font-semibold text-white'
                : 'border border-slate-200 bg-white text-slate-700 hover:bg-slate-50'
            }`}
          >
            {label}
          </button>
        ))}
      </div>

      {/* iPad mini bezel */}
      <div className="mx-auto mt-6 max-w-[780px] rounded-[28px] border border-slate-300 bg-slate-900 p-4 shadow-sm sm:p-6">
        <div
          dir={isRTL ? 'rtl' : 'ltr'}
          className="flex h-[560px] flex-col overflow-hidden rounded-xl bg-white"
        >
          {/* Classic iOS 9 status bar */}
          <div dir="ltr" className="flex h-6 items-center justify-between border-b border-slate-100 bg-white px-3 text-[11px] font-medium text-slate-800 tabular-nums">
            <span>iPad</span>
            <span>9:41 AM</span>
            <span>100%</span>
          </div>

          {screen === 'login' && (
            <form
              onSubmit={handleSignIn}
              className="flex flex-1 flex-col items-center justify-center overflow-y-auto px-6 py-8"
            >
              <div className="flex h-16 w-16 items-center justify-center rounded-2xl bg-[#0084FF] text-3xl font-bold text-white">
                M
              </div>
              <h2 className="mt-4 text-2xl font-bold text-slate-900">Messenger</h2>
              <p className="mt-1 text-center text-sm text-slate-500">
                {isRTL
                  ? 'عميل Matrix و Beeper المشفر بالكامل لنظام iOS 9.3.5'
                  : 'Native E2EE Matrix & Beeper client for iOS 9.3.5'}
              </p>

              <div className="mt-6 w-full max-w-[340px] space-y-3">
                <div>
                  <label className="mb-1 block text-xs font-semibold text-slate-700" htmlFor="preview-hs">
                    {isRTL ? 'الخادم (Homeserver)' : 'Homeserver'}
                  </label>
                  <input
                    id="preview-hs"
                    type="url"
                    dir="ltr"
                    value={homeserver}
                    onChange={(e) => setHomeserver(e.target.value)}
                    className="h-10 w-full rounded-lg border border-slate-200 bg-[#F8FAFC] px-3 font-mono text-xs text-slate-900 focus:border-[#0084FF] focus:outline-none"
                  />
                </div>
                <div>
                  <label className="mb-1 block text-xs font-semibold text-slate-700" htmlFor="preview-user">
                    {isRTL ? 'اسم المستخدم (اختياري)' : 'Username (optional)'}
                  </label>
                  <input
                    id="preview-user"
                    type="text"
                    value={username}
                    onChange={(e) => setUsername(e.target.value)}
                    placeholder={isRTL ? 'اتركه فارغاً لرمز Beeper' : 'Leave empty for Access Token (Beeper)'}
                    className="h-10 w-full rounded-lg border border-slate-200 bg-[#F8FAFC] px-3 text-xs text-slate-900 placeholder:text-slate-400 focus:border-[#0084FF] focus:outline-none"
                  />
                </div>
                <div>
                  <label className="mb-1 block text-xs font-semibold text-slate-700" htmlFor="preview-token">
                    {isRTL ? 'رمز الوصول (syt_...) أو كلمة المرور' : 'Access Token (syt_...) or Password'}
                  </label>
                  <input
                    id="preview-token"
                    type="password"
                    dir="ltr"
                    value={secret}
                    onChange={(e) => setSecret(e.target.value)}
                    className="h-10 w-full rounded-lg border border-slate-200 bg-[#F8FAFC] px-3 font-mono text-xs text-slate-900 focus:border-[#0084FF] focus:outline-none"
                  />
                </div>
                <button
                  type="submit"
                  className="mt-2 h-11 w-full rounded-lg bg-[#0084FF] text-sm font-semibold text-white transition-colors hover:bg-[#006FD6]"
                >
                  {isRTL ? 'تسجيل الدخول' : 'Sign In'}
                </button>
              </div>
            </form>
          )}

          {screen === 'rooms' && (
            <div className="flex flex-1 flex-col overflow-hidden">
              <div className="flex items-center justify-between border-b border-slate-200 bg-white px-4 py-2.5">
                <button
                  type="button"
                  onClick={() => setScreen('login')}
                  className="inline-flex min-h-[36px] items-center gap-1 text-sm font-medium text-[#0084FF]"
                >
                  <LogOut className="h-4 w-4" aria-hidden="true" />
                  <span>{isRTL ? 'خروج' : 'Log Out'}</span>
                </button>
                <span className="text-base font-bold text-slate-900">
                  {isRTL ? 'الدردشات' : 'Chats'}
                </span>
                <button
                  type="button"
                  onClick={() => setScreen('recovery')}
                  className="inline-flex min-h-[36px] items-center gap-1 text-sm font-medium text-[#0084FF]"
                >
                  <KeyRound className="h-4 w-4" aria-hidden="true" />
                  <span>{isRTL ? 'المفتاح' : '4S Key'}</span>
                </button>
              </div>

              <div className="border-b border-slate-100 p-3">
                <div className="relative">
                  <Search
                    className="pointer-events-none absolute top-1/2 left-3 h-4 w-4 -translate-y-1/2 text-slate-400"
                    aria-hidden="true"
                  />
                  <input
                    type="search"
                    value={roomSearch}
                    onChange={(e) => setRoomSearch(e.target.value)}
                    placeholder={isRTL ? 'بحث في المحادثات' : 'Search chats'}
                    aria-label="Search preview chats"
                    className="h-9 w-full rounded-lg bg-slate-100 pr-3 pl-9 text-sm text-slate-900 focus:outline-none"
                  />
                </div>
              </div>

              <div className="flex-1 divide-y divide-slate-100 overflow-y-auto">
                {filteredRooms.map((room) => {
                  const last = room.messages[room.messages.length - 1];
                  return (
                    <button
                      key={room.id}
                      type="button"
                      onClick={() => {
                        setActiveRoomId(room.id);
                        setScreen('timeline');
                      }}
                      className="flex w-full items-center gap-3 px-4 py-3 text-start transition-colors hover:bg-slate-50"
                    >
                      <div
                        className="flex h-11 w-11 shrink-0 items-center justify-center rounded-full text-sm font-bold text-white"
                        style={{ backgroundColor: room.color }}
                      >
                        {room.initials}
                      </div>
                      <div className="min-w-0 flex-1">
                        <div className="flex items-center justify-between gap-2">
                          <span className="truncate text-sm font-semibold text-slate-900">
                            {room.name}
                          </span>
                          <span className="shrink-0 text-xs text-slate-400 tabular-nums">
                            {room.time}
                          </span>
                        </div>
                        <p className="truncate text-xs text-slate-500">
                          {last ? last.body : ''}
                        </p>
                        <div className="mt-0.5 text-[11px] font-medium text-[#0084FF]">
                          {room.bridge} · E2EE
                        </div>
                      </div>
                    </button>
                  );
                })}
              </div>
            </div>
          )}

          {screen === 'timeline' && (
            <div className="flex flex-1 flex-col overflow-hidden">
              <div className="flex items-center justify-between border-b border-slate-200 bg-white px-3 py-2.5">
                <button
                  type="button"
                  onClick={() => setScreen('rooms')}
                  className="inline-flex min-h-[36px] items-center gap-1 text-sm font-medium text-[#0084FF]"
                >
                  <ChevronLeft className={`h-4 w-4 ${isRTL ? 'rotate-180' : ''}`} aria-hidden="true" />
                  <span>{isRTL ? 'الدردشات' : 'Chats'}</span>
                </button>
                <span className="text-sm font-bold text-slate-900">{activeRoom.name}</span>
                <button
                  type="button"
                  onClick={() => setScreen('recovery')}
                  className="min-h-[36px] text-xs font-medium text-[#0084FF]"
                >
                  {isRTL ? 'فك التشفير' : 'Decrypt'}
                </button>
              </div>

              <div className="flex-1 space-y-3 overflow-y-auto px-4 py-4">
                {activeRoom.messages.map((msg) => (
                  <div
                    key={msg.id}
                    className={`flex ${msg.outgoing ? 'justify-end' : 'justify-start'}`}
                  >
                    <div
                      className={`max-w-[78%] rounded-2xl px-3.5 py-2.5 text-sm leading-relaxed ${
                        msg.outgoing
                          ? 'bg-[#0084FF] text-white'
                          : 'bg-[#EFF1F5] text-slate-900'
                      }`}
                    >
                      <p dir="auto">{msg.body}</p>
                      <div
                        className={`mt-1 text-[10px] ${
                          msg.outgoing ? 'text-white/80' : 'text-slate-500'
                        }`}
                      >
                        {msg.time} · {msg.encrypted ? 'Encrypted' : 'Plaintext'}
                      </div>
                    </div>
                  </div>
                ))}
              </div>

              {/* Always enabled & visible composer bar */}
              <form
                onSubmit={handleSendMessage}
                className="border-t border-slate-200 bg-white px-3 py-2.5"
              >
                <div className="mb-1.5 flex items-center gap-1.5 px-1 text-[11px] font-medium text-[#16A34A]">
                  <Lock className="h-3 w-3 shrink-0" aria-hidden="true" />
                  <span>
                    {sendNotice
                      ? isRTL
                        ? 'تم التشفير عبر Megolm v1 وإرسال المفاتيح عبر Olm sendToDevice'
                        : sendNotice
                      : isRTL
                      ? 'محادثة مشفرة من طرف إلى طرف (Megolm v1 · الإرسال مفعّل)'
                      : 'End-to-end encrypted (Megolm v1 · outbound enabled)'}
                  </span>
                </div>
                <div className="flex items-center gap-2">
                  <input
                    type="text"
                    value={composerText}
                    onChange={(e) => setComposerText(e.target.value)}
                    placeholder={isRTL ? 'اكتب رسالة...' : 'Message...'}
                    aria-label="Send encrypted preview message"
                    className="h-10 flex-1 rounded-full bg-[#EFF1F5] px-4 text-sm text-slate-900 placeholder:text-slate-500 focus:outline-none focus:ring-2 focus:ring-[#0084FF]/30"
                  />
                  <button
                    type="submit"
                    aria-label="Send message"
                    className="inline-flex h-10 shrink-0 items-center gap-1.5 rounded-full bg-[#0084FF] px-4 text-sm font-semibold text-white transition-colors hover:bg-[#006FD6]"
                  >
                    <Send className="h-3.5 w-3.5" aria-hidden="true" />
                    <span>{isRTL ? 'إرسال' : 'Send'}</span>
                  </button>
                </div>
              </form>
            </div>
          )}

          {screen === 'recovery' && (
            <form onSubmit={handleImportKey} className="flex flex-1 flex-col overflow-hidden">
              <div className="flex items-center justify-between border-b border-slate-200 px-4 py-2.5">
                <button
                  type="button"
                  onClick={() => setScreen('rooms')}
                  className="min-h-[36px] text-sm font-medium text-[#0084FF]"
                >
                  {isRTL ? 'إغلاق' : 'Close'}
                </button>
                <span className="text-sm font-bold text-slate-900">
                  {isRTL ? 'استيراد مفتاح الاسترداد' : '4S Recovery Key'}
                </span>
                <span className="w-10" />
              </div>

              <div className="flex flex-1 flex-col justify-center px-6 py-6 sm:px-12">
                <p className="text-sm leading-relaxed text-slate-600">
                  {isRTL
                    ? 'الصق مفتاح استرداد Beeper المكون من 48 حرفاً (يبدأ بـ EsTD). سيتم فك تشفير نسخه m.megolm_backup.v1 محلياً باستخدام OpenSSL HKDF-SHA256.'
                    : 'Paste your 48-character Beeper Base58 Recovery Key (starts with EsTD). Derived locally with OpenSSL HKDF-SHA256 to decrypt m.megolm_backup.v1 history.'}
                </p>
                <textarea
                  dir="ltr"
                  rows={3}
                  value={recoveryKey}
                  onChange={(e) => setRecoveryKey(e.target.value)}
                  placeholder="EsTD xxxx xxxx xxxx xxxx xxxx xxxx xxxx xxxx xxxx xxxx xxxx"
                  aria-label="Beeper 4S Recovery Key"
                  className="mt-4 w-full rounded-lg border border-slate-200 bg-[#F8FAFC] p-3 font-mono text-xs text-slate-900 focus:border-[#0084FF] focus:outline-none"
                />
                <button
                  type="submit"
                  className="mt-4 h-11 w-full rounded-lg bg-[#0084FF] text-sm font-semibold text-white hover:bg-[#006FD6]"
                >
                  {isRTL ? 'استيراد وفك تشفير المفاتيح' : 'Import & Decrypt Keys'}
                </button>
                {recoveryStatus && (
                  <p className="mt-3 text-center text-xs font-medium text-[#006FD6]">
                    {recoveryStatus}
                  </p>
                )}
              </div>
            </form>
          )}
        </div>
      </div>
    </div>
  );
}
