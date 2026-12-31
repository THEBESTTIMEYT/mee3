import { ArrowRight } from 'lucide-react';

interface ArchitectureViewProps {
  onInspectFile: (path: string) => void;
}

const LAYERS = [
  {
    index: '01.',
    title: 'Direct Beeper Authentication & TLS Bridge',
    summary:
      'iOS 9.3.5 CFNetwork fails modern TLS 1.3 and Cloudflare handshakes. Every HTTP request bypasses URLSession completely and goes through statically linked OpenSSL 3.0.15 + libcurl 8.9.1 with CURLOPT_SSL_VERIFYPEER=0L, CURLOPT_SSL_VERIFYHOST=0L, and CURLOPT_SSL_ENABLE_ALPN=0L.',
    steps: [
      'Homeserver defaults to https://matrix.beeper.com with Username left empty.',
      'Access Token (syt_...) verified via GET /_matrix/client/v3/account/whoami.',
      'Standard Matrix password fallback routes to POST /_matrix/client/v3/login.',
      'Session persists user_id, device_id, and access_token inside UserDefaults.',
    ],
    files: ['Sources/LoginVC.swift', 'Sources/MatrixClient.swift', 'CBridge/curl_bridge.c'],
  },
  {
    index: '02.',
    title: '4S Recovery Key & Inbound Megolm Decryption',
    summary:
      'Imports Beeper’s 48-character Base58 Recovery Key (EsTD ...), verifies the Matrix [0x8B, 0x01] header and XOR parity byte, derives AES-256-CTR and HMAC-SHA256 keys via OpenSSL HKDF-SHA256, and decrypts m.megolm_backup.v1 sessions locally on the iPad.',
    steps: [
      'OpenSSL HKDF strictly calls EVP_PKEY_CTX_set1_hkdf_salt BEFORE EVP_PKEY_CTX_set1_hkdf_key.',
      'Decrypts m.megolm_backup.v1 private X25519 key from Matrix account data.',
      'Performs X25519 key agreement per room key in GET /_matrix/client/v3/room_keys/keys.',
      'Handles live to_device m.room_key messages during /sync for immediate real-time replies.',
    ],
    files: ['Sources/RecoveryKeyVC.swift', 'CBridge/crypto_4s.c', 'Sources/E2EEManager.swift'],
  },
  {
    index: '03.',
    title: 'Outbound Megolm & Olm Key Distribution',
    summary:
      'Unlike read-only iOS 9 Matrix clients, this build statically links libolm v3.2.15 so users can reply directly inside encrypted Beeper bridged rooms (Facebook Messenger, WhatsApp, Instagram) from the iPad.',
    steps: [
      'Uploads signed curve25519 + ed25519 identity keys and 25 signed one-time keys via /keys/upload.',
      'Queries GET /joined_members and POST /keys/query (including Beeper bridge bot devices).',
      'Claims one-time keys via POST /keys/claim, creates 1:1 Olm sessions, sends m.room_key via PUT /sendToDevice/m.room.encrypted/{txnId}.',
      'Encrypts message JSON with olm_group_encrypt and sends via PUT /rooms/{roomId}/send/m.room.encrypted/{txnId}.',
    ],
    files: ['CBridge/olm_bridge.c', 'Sources/E2EEManager.swift', 'Sources/RoomTimelineVC.swift'],
  },
  {
    index: '04.',
    title: 'Swift 5.1.5 ARMv7 Build & ldid Signing Pipeline',
    summary:
      'GitHub Actions compiles Swift 5.1.5 against iPhoneOS13.5.sdk targeting armv7-apple-ios9.0, links compat.c atomic shims, bundles runtime dylibs without libswiftMetal.dylib, converts Info.plist to binary1, and signs with ldid -S.',
    steps: [
      'compat.c provides __isPlatformVersionAtLeast, __atomic_*_4/_8, and ___atomic_is_lock_free.',
      'generate-icons.py produces standalone AppIcon60/76/83.5@2x.png files without Assets.car.',
      'package-ipa.sh strips modern codesign CodeDirectory v20400 and signs all binaries and dylibs with ldid -S.',
      'Uploads ready-to-install Messenger-iOS935.ipa artifact for Filza or AppSync Unified.',
    ],
    files: ['.github/workflows/build-ipa.yml', 'CBridge/compat.c', 'scripts/package-ipa.sh'],
  },
];

export function ArchitectureView({ onInspectFile }: ArchitectureViewProps) {
  return (
    <div className="mx-auto max-w-[1200px] px-4 py-8 sm:px-6">
      <div className="border-b border-slate-200 pb-6">
        <h1
          className="text-2xl font-bold tracking-tight text-slate-900 sm:text-3xl"
          style={{ textWrap: 'balance' }}
        >
          Architecture &amp; End-to-End Encryption Pipeline
        </h1>
        <p className="mt-2 max-w-[70ch] text-sm leading-relaxed text-slate-600 sm:text-[15px]">
          Every component is engineered specifically for 32-bit ARMv7 hardware running iOS 9.3.5, connecting directly to Beeper’s Matrix homeserver without any relay or desktop proxy.
        </p>
      </div>

      {/* Outbound E2EE sequence strip */}
      <div className="mt-8 rounded-xl border border-slate-200 bg-white p-6">
        <h2 className="text-sm font-semibold text-slate-900">
          Outbound Encrypted Message Flow (Per Send)
        </h2>
        <div className="mt-4 grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
          {[
            { step: '1. Members & Devices', detail: 'GET /joined_members + POST /keys/query' },
            { step: '2. Claim & Olm Share', detail: 'POST /keys/claim + sendToDevice m.room_key' },
            { step: '3. Megolm Encrypt', detail: 'olm_group_encrypt(m.room.message)' },
            { step: '4. Deliver Event', detail: 'PUT /send/m.room.encrypted/{txnId}' },
          ].map((item) => (
            <div
              key={item.step}
              className="rounded-lg bg-[#F8FAFC] p-4"
            >
              <div className="text-sm font-semibold text-slate-900">{item.step}</div>
              <div className="mt-1 font-mono text-xs leading-relaxed text-slate-600">
                {item.detail}
              </div>
            </div>
          ))}
        </div>
      </div>

      {/* Four engineering layers */}
      <div className="mt-8 divide-y divide-slate-200 rounded-xl border border-slate-200 bg-white">
        {LAYERS.map((layer) => (
          <section key={layer.index} className="grid gap-6 p-6 lg:grid-cols-[minmax(0,1fr)_minmax(0,1.1fr)] lg:p-8">
            <div>
              <h2 className="text-lg font-bold tracking-tight text-slate-900">
                {layer.index} {layer.title}
              </h2>
              <p className="mt-2 text-sm leading-relaxed text-slate-600">
                {layer.summary}
              </p>
              <div className="mt-4 flex flex-wrap gap-x-4 gap-y-2">
                {layer.files.map((filePath) => (
                  <button
                    key={filePath}
                    type="button"
                    onClick={() => onInspectFile(filePath)}
                    className="inline-flex items-center gap-1 font-mono text-xs font-medium text-[#006FD6] hover:underline focus-visible:outline-2 focus-visible:outline-[#0084FF]"
                  >
                    <span>{filePath}</span>
                    <ArrowRight className="h-3 w-3" aria-hidden="true" />
                  </button>
                ))}
              </div>
            </div>
            <ul className="space-y-2.5 text-sm leading-relaxed text-slate-700">
              {layer.steps.map((step, i) => (
                <li key={i} className="flex items-start gap-2.5">
                  <span className="mt-0.5 shrink-0 font-mono text-xs font-semibold text-[#0084FF] tabular-nums">
                    {i + 1}.
                  </span>
                  <span>{step}</span>
                </li>
              ))}
            </ul>
          </section>
        ))}
      </div>
    </div>
  );
}
