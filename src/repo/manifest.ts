import workflowYml from '../../Messenger-iOS935/.github/workflows/build-ipa.yml?raw';
import gitignoreRaw from '../../Messenger-iOS935/.gitignore?raw';
import readmeRaw from '../../Messenger-iOS935/README.md?raw';
import infoPlistRaw from '../../Messenger-iOS935/App/Info.plist?raw';

import buildDepsRaw from '../../Messenger-iOS935/scripts/build-deps.sh?raw';
import generateIconsRaw from '../../Messenger-iOS935/scripts/generate-icons.py?raw';
import packageIpaRaw from '../../Messenger-iOS935/scripts/package-ipa.sh?raw';

import bridgingHeaderRaw from '../../Messenger-iOS935/CBridge/Bridging-Header.h?raw';
import compatCRaw from '../../Messenger-iOS935/CBridge/compat.c?raw';
import curlBridgeHRaw from '../../Messenger-iOS935/CBridge/curl_bridge.h?raw';
import curlBridgeCRaw from '../../Messenger-iOS935/CBridge/curl_bridge.c?raw';
import crypto4sHRaw from '../../Messenger-iOS935/CBridge/crypto_4s.h?raw';
import crypto4sCRaw from '../../Messenger-iOS935/CBridge/crypto_4s.c?raw';
import olmBridgeHRaw from '../../Messenger-iOS935/CBridge/olm_bridge.h?raw';
import olmBridgeCRaw from '../../Messenger-iOS935/CBridge/olm_bridge.c?raw';

import appDelegateRaw from '../../Messenger-iOS935/Sources/AppDelegate.swift?raw';
import modelsRaw from '../../Messenger-iOS935/Sources/Models.swift?raw';
import safeFoundationRaw from '../../Messenger-iOS935/Sources/SafeFoundation.swift?raw';
import themeRaw from '../../Messenger-iOS935/Sources/Theme.swift?raw';
import matrixClientRaw from '../../Messenger-iOS935/Sources/MatrixClient.swift?raw';
import e2eeManagerRaw from '../../Messenger-iOS935/Sources/E2EEManager.swift?raw';
import loginVCRaw from '../../Messenger-iOS935/Sources/LoginVC.swift?raw';
import roomListVCRaw from '../../Messenger-iOS935/Sources/RoomListVC.swift?raw';
import roomTimelineVCRaw from '../../Messenger-iOS935/Sources/RoomTimelineVC.swift?raw';
import recoveryKeyVCRaw from '../../Messenger-iOS935/Sources/RecoveryKeyVC.swift?raw';

import type { CodeLanguage, FileCategory, RepoFile } from '../utils/repoTypes';

function makeFile(
  path: string,
  category: FileCategory,
  language: CodeLanguage,
  summary: string,
  content: string,
  executable = false
): RepoFile {
  const parts = path.split('/');
  const name = parts[parts.length - 1];
  const folder = parts.length > 1 ? parts.slice(0, -1).join('/') : '/';
  const encoder = new TextEncoder();
  return {
    path,
    name,
    folder,
    category,
    language,
    executable,
    summary,
    content,
    lines: content.split(/\r?\n/).length,
    bytes: encoder.encode(content).length,
  };
}

export const REPO_FILES: RepoFile[] = [
  makeFile(
    '.github/workflows/build-ipa.yml',
    'ci',
    'yaml',
    'Automated macOS CI/CD compiling Swift 5.1.5 against iPhoneOS13.5.sdk, building static deps, signing with ldid -S, and uploading Messenger-iOS935.ipa.',
    workflowYml
  ),
  makeFile(
    'README.md',
    'config',
    'markdown',
    'Repository overview, Beeper syt_ token login guide, 4S Recovery Key import steps, and Filza / AppSync install notes.',
    readmeRaw
  ),
  makeFile(
    '.gitignore',
    'config',
    'text',
    'Ignores build artifacts, cross-compiled dependency caches, staging Payload directory, and generated IPA files.',
    gitignoreRaw
  ),
  makeFile(
    'App/Info.plist',
    'config',
    'xml',
    'Configures MinimumOSVersion=9.0, armv7 requirement, NSAllowsArbitraryLoads=YES, Arabic/English localizations, and standalone PNG icon arrays.',
    infoPlistRaw
  ),
  makeFile(
    'scripts/build-deps.sh',
    'ci',
    'shell',
    'Cross-compiles OpenSSL 3.0.15, libcurl 8.9.1, and libolm 3.2.15 statically for armv7-apple-ios9.0.',
    buildDepsRaw,
    true
  ),
  makeFile(
    'scripts/generate-icons.py',
    'ci',
    'python',
    'Zero-dependency Python script rendering standalone AppIcon60x60@2x, AppIcon76x76@2x, and AppIcon83.5x83.5@2x PNGs without Assets.car.',
    generateIconsRaw,
    true
  ),
  makeFile(
    'scripts/package-ipa.sh',
    'ci',
    'shell',
    'Copies Swift 5.1.5 dylibs (excluding libswiftMetal.dylib), strips codesign, signs binary & dylibs with ldid -S, converts Info.plist to binary1, and zips IPA.',
    packageIpaRaw,
    true
  ),
  makeFile(
    'CBridge/Bridging-Header.h',
    'cbridge',
    'c',
    'Exposes curl_bridge, crypto_4s, and olm_bridge C functions directly to Swift 5.1.5.',
    bridgingHeaderRaw
  ),
  makeFile(
    'CBridge/compat.c',
    'cbridge',
    'c',
    'ARMv7 runtime shims for __isPlatformVersionAtLeast, 32/64-bit __atomic_*_4/_8 helpers, and ___atomic_is_lock_free.',
    compatCRaw
  ),
  makeFile(
    'CBridge/curl_bridge.h',
    'cbridge',
    'c',
    'Public C interface for the thread-safe libcurl + OpenSSL 3.x HTTP bridge.',
    curlBridgeHRaw
  ),
  makeFile(
    'CBridge/curl_bridge.c',
    'cbridge',
    'c',
    'HTTP client backed by statically linked OpenSSL 3.x + libcurl with VERIFYPEER=0L, VERIFYHOST=0L, and ENABLE_ALPN=0L.',
    curlBridgeCRaw
  ),
  makeFile(
    'CBridge/crypto_4s.h',
    'cbridge',
    'c',
    'Public C interface for 4S Base58 recovery key decoding, HKDF-SHA256, and Megolm backup decryption.',
    crypto4sHRaw
  ),
  makeFile(
    'CBridge/crypto_4s.c',
    'cbridge',
    'c',
    'OpenSSL 3.x HKDF (setting salt BEFORE key), Base58 EsTD checksum check, AES-256-CTR + HMAC-SHA256, and X25519 backup key decrypt.',
    crypto4sCRaw
  ),
  makeFile(
    'CBridge/olm_bridge.h',
    'cbridge',
    'c',
    'Public C wrapper declarations over libolm v3.2.15 for accounts, 1:1 Olm, and Megolm group sessions.',
    olmBridgeHRaw
  ),
  makeFile(
    'CBridge/olm_bridge.c',
    'cbridge',
    'c',
    'Full libolm v3.2.15 implementation: pickle persistence, Ed25519 signing, OTK generation, Olm m.room_key exchange, and Megolm encrypt/decrypt.',
    olmBridgeCRaw
  ),
  makeFile(
    'Sources/AppDelegate.swift',
    'swift',
    'swift',
    'UIApplicationMain entry point initializing curl_bridge, restoring saved sessions, and configuring global #0084FF UIKit appearance.',
    appDelegateRaw
  ),
  makeFile(
    'Sources/Models.swift',
    'swift',
    'swift',
    'Swift 5.1.5 data models for MatrixSession, MatrixRoom, MatrixMessage, DeviceKeyInfo, and typed errors.',
    modelsRaw
  ),
  makeFile(
    'Sources/SafeFoundation.swift',
    'swift',
    'swift',
    'iOS 9-safe pure Swift RFC 4648 Base64, RFC 3986 URL encoding, Canonical JSON serializer, UserDefaults session store, and Arabic script detector.',
    safeFoundationRaw
  ),
  makeFile(
    'Sources/Theme.swift',
    'swift',
    'swift',
    'Messenger #0084FF color system, avatar color hashing, date formatting, and global RTL/LTR appearance switch.',
    themeRaw
  ),
  makeFile(
    'Sources/MatrixClient.swift',
    'swift',
    'swift',
    'Matrix v3 client using curl_bridge exclusively: whoami token auth, password fallback, sync loop, keys/query, keys/claim, sendToDevice, and E2EE message send.',
    matrixClientRaw
  ),
  makeFile(
    'Sources/E2EEManager.swift',
    'swift',
    'swift',
    'Coordinates Olm account upload, incoming to_device m.room_key import, 4S Base58 recovery key decryption, and outbound Megolm group encryption.',
    e2eeManagerRaw
  ),
  makeFile(
    'Sources/LoginVC.swift',
    'swift',
    'swift',
    'Login screen defaulting to https://matrix.beeper.com with Access Token (syt_...) and standard password modes plus EN/AR RTL toggle.',
    loginVCRaw
  ),
  makeFile(
    'Sources/RoomListVC.swift',
    'swift',
    'swift',
    'Messenger chat list with live sync polling, search, bridge labels (Messenger/WhatsApp/Instagram), unread badges, and 4S Key modal trigger.',
    roomListVCRaw
  ),
  makeFile(
    'Sources/RoomTimelineVC.swift',
    'swift',
    'swift',
    'Encrypted chat timeline with Messenger blue/gray bubbles, Arabic RTL auto-alignment, decrypt retry, and ALWAYS visible/enabled composer bar.',
    roomTimelineVCRaw
  ),
  makeFile(
    'Sources/RecoveryKeyVC.swift',
    'swift',
    'swift',
    'Modal sheet to paste Beeper 48-character Base58 Recovery Key (EsTD ...) and decrypt m.megolm_backup.v1 room keys locally.',
    recoveryKeyVCRaw
  ),
];
