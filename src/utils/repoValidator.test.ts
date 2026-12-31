import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { runRepoAudit } from './repoValidator';
import { tokenizeLine } from './syntaxHighlight';

function loadRepoEntries(rootDir: string, baseDir = rootDir): Array<{ path: string; content: string }> {
  const results: Array<{ path: string; content: string }> = [];
  const entries = fs.readdirSync(rootDir, { withFileTypes: true });
  for (const entry of entries) {
    const fullPath = path.join(rootDir, entry.name);
    if (entry.isDirectory()) {
      results.push(...loadRepoEntries(fullPath, baseDir));
    } else if (entry.isFile()) {
      const rel = path.relative(baseDir, fullPath).split(path.sep).join('/');
      results.push({ path: rel, content: fs.readFileSync(fullPath, 'utf8') });
    }
  }
  return results;
}

const repoRoot = path.resolve(process.cwd(), 'Messenger-iOS935');

test('repository contains all 25 expected native iOS 9.3.5 files', () => {
  const files = loadRepoEntries(repoRoot);
  assert.equal(files.length, 25, `Expected 25 files, found ${files.length}: ${files.map((f) => f.path).join(', ')}`);
});

test('all 13 static iOS 9.3.5, Swift 5.1.5, TLS, E2EE, and CI checks pass', () => {
  const files = loadRepoEntries(repoRoot);
  const checks = runRepoAudit(files);
  assert.equal(checks.length, 13);
  for (const check of checks) {
    assert.equal(check.passed, true, `Check failed: ${check.id} (${check.evidence})`);
  }
});

test('validator catches Swift 5.7 optional binding shorthand regression', () => {
  const sample = [
    { path: 'Sources/Bad.swift', content: 'func test(_ x: String?) { if let x = x { print(x) } }' },
  ];
  const result = runRepoAudit(sample).find((c) => c.id === 'swift-no-shorthand');
  assert.equal(result?.passed, false);
});

test('validator catches inverted OpenSSL HKDF key-before-salt ordering', () => {
  const sample = [
    {
      path: 'CBridge/crypto_4s.c',
      content: 'EVP_PKEY_CTX_set1_hkdf_key(pctx, ikm, 32);\nEVP_PKEY_CTX_set1_hkdf_salt(pctx, salt, 32);',
    },
  ];
  const result = runRepoAudit(sample).find((c) => c.id === 'hkdf-call-order');
  assert.equal(result?.passed, false);
});

test('syntax tokenizer handles Swift, C, YAML, and XML lines cleanly', () => {
  const swiftTokens = tokenizeLine('final class MatrixClient {', 'swift');
  assert.ok(swiftTokens.some((t) => t.kind === 'keyword' && t.text === 'final'));
  assert.ok(swiftTokens.some((t) => t.kind === 'type' && t.text === 'MatrixClient'));

  const cTokens = tokenizeLine('#include <curl/curl.h>', 'c');
  assert.equal(cTokens[0].kind, 'directive');

  const yamlTokens = tokenizeLine('  runs-on: macos-13', 'yaml');
  assert.ok(yamlTokens.some((t) => t.kind === 'property'));

  const xmlTokens = tokenizeLine('<key>MinimumOSVersion</key>', 'xml');
  assert.ok(xmlTokens.some((t) => t.kind === 'keyword' && t.text === '<key>'));
});
