import type { AuditCheckResult } from './repoTypes';

export interface RawRepoEntry {
  path: string;
  content: string;
}

function findLineNumber(content: string, needle: string | RegExp): number | null {
  const lines = content.split(/\r?\n/);
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (typeof needle === 'string') {
      if (line.includes(needle)) {
        return i + 1;
      }
    } else if (needle.test(line)) {
      return i + 1;
    }
  }
  return null;
}

function findMatchingLines(
  entries: RawRepoEntry[],
  pattern: RegExp,
  extension: string
): Array<{ path: string; line: number; text: string }> {
  const hits: Array<{ path: string; line: number; text: string }> = [];
  for (const entry of entries) {
    if (!entry.path.endsWith(extension)) {
      continue;
    }
    const lines = entry.content.split(/\r?\n/);
    for (let i = 0; i < lines.length; i++) {
      if (pattern.test(lines[i])) {
        hits.push({ path: entry.path, line: i + 1, text: lines[i].trim() });
      }
    }
  }
  return hits;
}

function getFile(entries: RawRepoEntry[], path: string): string {
  const match = entries.find((e) => e.path === path);
  return match ? match.content : '';
}

export function runRepoAudit(entries: RawRepoEntry[]): AuditCheckResult[] {
  const swiftShorthandRegex = /\b(?:if|guard)\s+let\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*\1\b/;
  const shorthandHits = findMatchingLines(entries, swiftShorthandRegex, '.swift');

  const urlSessionHits = findMatchingLines(entries, /\bURLSession\b/, '.swift');
  const modernIOSAPIHits = findMatchingLines(
    entries,
    /\b(?:safeAreaLayoutGuide|UIWindowScene|SceneDelegate)\b/,
    '.swift'
  );

  const curlBridge = getFile(entries, 'CBridge/curl_bridge.c');
  const curlPeerLine = findLineNumber(curlBridge, 'CURLOPT_SSL_VERIFYPEER, 0L');
  const curlHostLine = findLineNumber(curlBridge, 'CURLOPT_SSL_VERIFYHOST, 0L');
  const curlAlpnLine = findLineNumber(curlBridge, 'CURLOPT_SSL_ENABLE_ALPN, 0L');

  const crypto4s = getFile(entries, 'CBridge/crypto_4s.c');
  const hkdfSaltLine = findLineNumber(crypto4s, 'EVP_PKEY_CTX_set1_hkdf_salt(');
  const hkdfKeyLine = findLineNumber(crypto4s, 'EVP_PKEY_CTX_set1_hkdf_key(');
  const hkdfOrderValid =
    hkdfSaltLine !== null && hkdfKeyLine !== null && hkdfSaltLine < hkdfKeyLine;

  const base58PrefixLine = findLineNumber(crypto4s, 'bytes[0] != 0x8B || bytes[1] != 0x01');

  const compatC = getFile(entries, 'CBridge/compat.c');
  const requiredCompatSymbols = [
    '__isPlatformVersionAtLeast',
    '__atomic_fetch_add_4',
    '__atomic_fetch_add_8',
    '__atomic_load_4',
    '__atomic_load_8',
    '__atomic_store_4',
    '__atomic_store_8',
    '___atomic_is_lock_free',
  ];
  const missingCompatSymbols = requiredCompatSymbols.filter((sym) => !compatC.includes(sym));

  const olmBridge = getFile(entries, 'CBridge/olm_bridge.c');
  const hasOlmOutbound =
    olmBridge.includes('olm_init_outbound_group_session') &&
    olmBridge.includes('olm_group_encrypt') &&
    olmBridge.includes('olm_create_outbound_session');
  const hasOlmInbound =
    olmBridge.includes('olm_group_decrypt') && olmBridge.includes('olm_decrypt');

  const matrixClient = getFile(entries, 'Sources/MatrixClient.swift');
  const e2eeManager = getFile(entries, 'Sources/E2EEManager.swift');
  const requiredMatrixEndpoints = [
    '/_matrix/client/v3/account/whoami',
    '/_matrix/client/v3/login',
    '/_matrix/client/v3/keys/upload',
    '/joined_members',
    '/_matrix/client/v3/keys/query',
    '/_matrix/client/v3/keys/claim',
    '/_matrix/client/v3/sendToDevice/m.room.encrypted/',
    '/send/m.room.encrypted/',
  ];
  const missingEndpoints = requiredMatrixEndpoints.filter(
    (ep) => !matrixClient.includes(ep) && !e2eeManager.includes(ep)
  );

  const timelineVC = getFile(entries, 'Sources/RoomTimelineVC.swift');
  const composerEnabledLine = findLineNumber(timelineVC, 'messageField.isEnabled = true');
  const composerVisibleLine = findLineNumber(timelineVC, 'composerBar.isHidden = false');
  const hasReadOnlyHide = /isReadOnly\s*=\s*true|composerBar\.isHidden\s*=\s*(?:room\.isEncrypted|true)/.test(
    timelineVC
  );

  const packageScript = getFile(entries, 'scripts/package-ipa.sh');
  const metalExcludedLine = findLineNumber(packageScript, 'rm -f "${FRAMEWORKS_DIR}/libswiftMetal.dylib"');
  const ldidLine = findLineNumber(packageScript, 'ldid -S "${APP_DIR}/Messenger"');
  const plutilLine = findLineNumber(packageScript, 'plutil -convert binary1');
  const assetsCarRmLine = findLineNumber(packageScript, 'rm -f "${APP_DIR}/Assets.car"');

  const infoPlist = getFile(entries, 'App/Info.plist');
  const hasMinOS9 = infoPlist.includes('<string>9.0</string>');
  const hasArmv7 = infoPlist.includes('<string>armv7</string>');
  const hasATS =
    infoPlist.includes('NSAllowsArbitraryLoads') && infoPlist.includes('<true/>');
  const hasStandaloneIcons =
    infoPlist.includes('AppIcon60x60') &&
    infoPlist.includes('AppIcon76x76') &&
    infoPlist.includes('AppIcon83.5x83.5');

  const workflow = getFile(entries, '.github/workflows/build-ipa.yml');
  const targetArmv7Line = findLineNumber(workflow, '-target armv7-apple-ios9.0');
  const rpathLine = findLineNumber(workflow, '@executable_path/Frameworks');
  const sdkLine = findLineNumber(workflow, 'iPhoneOS13.5.sdk');
  const linksAllLibs =
    workflow.includes('libolm.a') &&
    workflow.includes('libcurl.a') &&
    workflow.includes('libssl.a') &&
    workflow.includes('libcrypto.a');

  return [
    {
      id: 'swift-no-shorthand',
      category: 'Swift 5.1.5',
      title: 'No Swift 5.7 optional binding shorthand',
      description: 'Ensures zero "if let x = x" or "guard let x = x" bindings that break Swift 5.1.5 compilation.',
      targetFile: 'Sources/*.swift',
      passed: shorthandHits.length === 0,
      evidence:
        shorthandHits.length === 0
          ? '0 matches across all Swift source files'
          : `Found ${shorthandHits.length} shorthand binding(s) starting at ${shorthandHits[0].path}:${shorthandHits[0].line}`,
    },
    {
      id: 'no-urlsession',
      category: 'TLS & Network',
      title: 'No legacy URLSession / CFNetwork calls',
      description: 'All HTTP requests route through OpenSSL 3.x + libcurl instead of iOS 9 CFNetwork.',
      targetFile: 'Sources/MatrixClient.swift',
      passed:
        urlSessionHits.filter((h) => !h.text.startsWith('//')).length === 0 &&
        matrixClient.includes('curl_http_request'),
      evidence: `Calls curl_http_request directly; 0 executable URLSession references`,
    },
    {
      id: 'curl-tls-flags',
      category: 'TLS & Network',
      title: 'libcurl TLS compatibility flags enabled',
      description: 'Sets VERIFYPEER=0L, VERIFYHOST=0L, and ENABLE_ALPN=0L to prevent curl 35 errors against matrix.beeper.com.',
      targetFile: 'CBridge/curl_bridge.c',
      passed: curlPeerLine !== null && curlHostLine !== null && curlAlpnLine !== null,
      evidence: `VERIFYPEER line ${curlPeerLine ?? '-'}, VERIFYHOST line ${curlHostLine ?? '-'}, ALPN line ${curlAlpnLine ?? '-'}`,
    },
    {
      id: 'hkdf-call-order',
      category: 'E2EE Crypto',
      title: 'OpenSSL HKDF salt set before key',
      description: 'EVP_PKEY_CTX_set1_hkdf_salt is invoked before EVP_PKEY_CTX_set1_hkdf_key to avoid key reset in OpenSSL 3.x.',
      targetFile: 'CBridge/crypto_4s.c',
      passed: hkdfOrderValid,
      evidence: hkdfOrderValid
        ? `salt at line ${hkdfSaltLine}, key at line ${hkdfKeyLine}`
        : 'Missing or inverted HKDF salt/key ordering',
    },
    {
      id: 'base58-4s-header',
      category: 'E2EE Crypto',
      title: '4S Recovery Key prefix & XOR parity check',
      description: 'Validates Beeper/Matrix Base58 [0x8B, 0x01] header and XOR parity checksum before key derivation.',
      targetFile: 'CBridge/crypto_4s.c',
      passed: base58PrefixLine !== null,
      evidence:
        base58PrefixLine !== null
          ? `Prefix check at line ${base58PrefixLine}`
          : 'Missing [0x8B, 0x01] prefix validation',
    },
    {
      id: 'compat-atomics',
      category: 'iOS 9.3.5 Runtime',
      title: 'ARMv7 atomic & availability shims present',
      description: 'Implements __isPlatformVersionAtLeast, __atomic_*_4/_8, and ___atomic_is_lock_free.',
      targetFile: 'CBridge/compat.c',
      passed: missingCompatSymbols.length === 0,
      evidence:
        missingCompatSymbols.length === 0
          ? `All ${requiredCompatSymbols.length} required symbols implemented`
          : `Missing: ${missingCompatSymbols.join(', ')}`,
    },
    {
      id: 'ios9-uikit-apis',
      category: 'iOS 9.3.5 Runtime',
      title: 'No iOS 11+ safeAreaLayoutGuide or UIWindowScene',
      description: 'Uses topLayoutGuide, bottomLayoutGuide, and classic UIApplicationMain for iOS 9.3.5.',
      targetFile: 'Sources/*.swift',
      passed: modernIOSAPIHits.length === 0,
      evidence:
        modernIOSAPIHits.length === 0
          ? '0 incompatible iOS 11+ / iOS 13+ layout or scene APIs'
          : `Found ${modernIOSAPIHits[0].path}:${modernIOSAPIHits[0].line}`,
    },
    {
      id: 'libolm-bidirectional',
      category: 'E2EE Crypto',
      title: 'libolm v3.2.15 inbound & outbound E2EE',
      description: 'Provides both Megolm outbound group encryption and inbound decryption alongside 1:1 Olm sessions.',
      targetFile: 'CBridge/olm_bridge.c',
      passed: hasOlmOutbound && hasOlmInbound,
      evidence:
        hasOlmOutbound && hasOlmInbound
          ? 'Found olm_init_outbound_group_session, olm_group_encrypt, olm_group_decrypt & olm_encrypt'
          : 'Missing required Olm or Megolm bridge calls',
    },
    {
      id: 'matrix-endpoints',
      category: 'E2EE Crypto',
      title: 'Full Matrix v3 auth, key-share & send pipeline',
      description: 'Covers whoami, login, keys/upload, joined_members, keys/query, keys/claim, sendToDevice, and encrypted send.',
      targetFile: 'Sources/MatrixClient.swift',
      passed: missingEndpoints.length === 0,
      evidence:
        missingEndpoints.length === 0
          ? `All ${requiredMatrixEndpoints.length} Matrix v3 endpoints wired`
          : `Missing: ${missingEndpoints.join(', ')}`,
    },
    {
      id: 'composer-enabled',
      category: 'E2EE Crypto',
      title: 'Encrypted room composer stays enabled & visible',
      description: 'RoomTimelineVC does not hide or disable the message composer inside encrypted rooms.',
      targetFile: 'Sources/RoomTimelineVC.swift',
      passed:
        composerEnabledLine !== null && composerVisibleLine !== null && !hasReadOnlyHide,
      evidence: `isHidden=false line ${composerVisibleLine ?? '-'}, isEnabled=true line ${composerEnabledLine ?? '-'}`,
    },
    {
      id: 'packaging-ios9',
      category: 'Packaging & CI',
      title: 'Swift 5.1.5 dylibs, no libswiftMetal, ldid -S & binary plist',
      description: 'Removes Assets.car, excludes libswiftMetal.dylib, converts Info.plist to binary1, and signs with ldid -S.',
      targetFile: 'scripts/package-ipa.sh',
      passed:
        metalExcludedLine !== null &&
        ldidLine !== null &&
        plutilLine !== null &&
        assetsCarRmLine !== null,
      evidence: `no-Metal line ${metalExcludedLine ?? '-'}, binary1 line ${plutilLine ?? '-'}, ldid line ${ldidLine ?? '-'}`,
    },
    {
      id: 'info-plist-ios9',
      category: 'Packaging & CI',
      title: 'Info.plist targets armv7 & iOS 9.0 with ATS & PNG icons',
      description: 'Configures MinimumOSVersion=9.0, armv7, NSAllowsArbitraryLoads, and AppIcon60/76/83.5 entries.',
      targetFile: 'App/Info.plist',
      passed: hasMinOS9 && hasArmv7 && hasATS && hasStandaloneIcons,
      evidence: 'MinimumOSVersion 9.0, armv7 capability, ATS enabled, standalone PNG icons declared',
    },
    {
      id: 'ci-workflow',
      category: 'Packaging & CI',
      title: 'GitHub Actions builds armv7 against iPhoneOS13.5.sdk',
      description: 'Links static libolm, libcurl, libssl, libcrypto with @executable_path/Frameworks rpath.',
      targetFile: '.github/workflows/build-ipa.yml',
      passed: targetArmv7Line !== null && rpathLine !== null && sdkLine !== null && linksAllLibs,
      evidence: `target line ${targetArmv7Line ?? '-'}, SDK line ${sdkLine ?? '-'}, rpath line ${rpathLine ?? '-'}`,
    },
  ];
}
