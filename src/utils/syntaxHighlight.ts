import type { CodeLanguage } from './repoTypes';

export type TokenKind =
  | 'plain'
  | 'comment'
  | 'string'
  | 'keyword'
  | 'type'
  | 'number'
  | 'directive'
  | 'property';

export interface HighlightToken {
  kind: TokenKind;
  text: string;
}

const SWIFT_KEYWORDS = new Set([
  'import', 'class', 'struct', 'enum', 'final', 'private', 'static', 'func', 'var', 'let',
  'if', 'else', 'guard', 'return', 'switch', 'case', 'default', 'for', 'in', 'while',
  'break', 'continue', 'try', 'weak', 'self', 'super', 'init', 'deinit', 'override',
  'required', 'inout', 'escaping', 'true', 'false', 'nil', 'as', 'is', 'where',
]);

const C_KEYWORDS = new Set([
  'if', 'else', 'for', 'while', 'do', 'switch', 'case', 'default', 'return', 'goto',
  'typedef', 'struct', 'const', 'static', 'extern', 'void', 'char', 'int', 'long',
  'size_t', 'uint8_t', 'uint32_t', 'uint64_t', 'int32_t', 'bool', 'true', 'false',
  'NULL', 'unsigned', 'volatile', 'sizeof',
]);

const SH_KEYWORDS = new Set([
  'if', 'then', 'else', 'fi', 'for', 'in', 'do', 'done', 'export', 'set', 'echo', 'cd',
  'mkdir', 'cp', 'mv', 'rm', 'chmod', 'curl', 'tar', 'git', 'make', 'cmake', 'lipo',
  'ldid', 'codesign', 'plutil', 'zip', 'python3', 'true', 'continue',
]);

const PY_KEYWORDS = new Set([
  'def', 'import', 'from', 'return', 'for', 'in', 'if', 'else', 'elif', 'with', 'as',
  'range', 'len', 'int', 'str', 'bytes', 'bytearray', 'print', 'None', 'True', 'False',
]);

const YAML_KEYWORDS = new Set(['true', 'false', 'on', 'push', 'pull_request', 'workflow_dispatch']);

function isIdentStart(ch: string): boolean {
  return (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch === '_' || ch === '@';
}

function isIdentChar(ch: string): boolean {
  return (
    isIdentStart(ch) || (ch >= '0' && ch <= '9')
  );
}

export function tokenizeLine(line: string, language: CodeLanguage): HighlightToken[] {
  if (language === 'text' || language === 'markdown') {
    if (line.startsWith('#')) {
      return [{ kind: 'keyword', text: line }];
    }
    if (line.startsWith('```')) {
      return [{ kind: 'comment', text: line }];
    }
    return [{ kind: 'plain', text: line }];
  }

  if (language === 'xml') {
    const tokens: HighlightToken[] = [];
    let i = 0;
    while (i < line.length) {
      if (line[i] === '<') {
        const end = line.indexOf('>', i);
        if (end !== -1) {
          tokens.push({ kind: 'keyword', text: line.slice(i, end + 1) });
          i = end + 1;
          continue;
        }
      }
      const nextTag = line.indexOf('<', i);
      if (nextTag === -1) {
        tokens.push({ kind: 'string', text: line.slice(i) });
        break;
      }
      tokens.push({ kind: 'string', text: line.slice(i, nextTag) });
      i = nextTag;
    }
    return tokens;
  }

  const tokens: HighlightToken[] = [];
  const trimmed = line.trimStart();

  if (language === 'c' && trimmed.startsWith('#')) {
    return [{ kind: 'directive', text: line }];
  }
  if ((language === 'shell' || language === 'python' || language === 'yaml') && trimmed.startsWith('#')) {
    return [{ kind: 'comment', text: line }];
  }
  if ((language === 'swift' || language === 'c') && (trimmed.startsWith('//') || trimmed.startsWith('/*') || trimmed.startsWith('*'))) {
    return [{ kind: 'comment', text: line }];
  }

  const keywords =
    language === 'swift'
      ? SWIFT_KEYWORDS
      : language === 'c'
      ? C_KEYWORDS
      : language === 'shell'
      ? SH_KEYWORDS
      : language === 'python'
      ? PY_KEYWORDS
      : YAML_KEYWORDS;

  let i = 0;
  let plainBuf = '';

  const flushPlain = () => {
    if (plainBuf) {
      tokens.push({ kind: 'plain', text: plainBuf });
      plainBuf = '';
    }
  };

  while (i < line.length) {
    const ch = line[i];

    // Line comments mid-line
    if (
      (language === 'swift' || language === 'c') &&
      ch === '/' &&
      line[i + 1] === '/'
    ) {
      flushPlain();
      tokens.push({ kind: 'comment', text: line.slice(i) });
      return tokens;
    }

    // YAML key
    if (language === 'yaml' && i === line.search(/\S/)) {
      const colonIdx = line.indexOf(':', i);
      if (colonIdx > i && !line.slice(i, colonIdx).includes(' ')) {
        flushPlain();
        tokens.push({ kind: 'property', text: line.slice(i, colonIdx + 1) });
        i = colonIdx + 1;
        continue;
      }
    }

    // String literals
    if (ch === '"' || (ch === "'" && (language === 'shell' || language === 'python' || language === 'yaml'))) {
      flushPlain();
      const quote = ch;
      let j = i + 1;
      while (j < line.length) {
        if (line[j] === '\\') {
          j += 2;
          continue;
        }
        if (line[j] === quote) {
          j += 1;
          break;
        }
        j += 1;
      }
      tokens.push({ kind: 'string', text: line.slice(i, j) });
      i = j;
      continue;
    }

    // Numbers
    if (ch >= '0' && ch <= '9' && (i === 0 || !isIdentChar(line[i - 1]))) {
      flushPlain();
      let j = i + 1;
      while (j < line.length && /[0-9a-fA-FxXL._]/.test(line[j])) {
        j += 1;
      }
      tokens.push({ kind: 'number', text: line.slice(i, j) });
      i = j;
      continue;
    }

    // Identifiers & keywords
    if (isIdentStart(ch)) {
      flushPlain();
      let j = i + 1;
      while (j < line.length && isIdentChar(line[j])) {
        j += 1;
      }
      const word = line.slice(i, j);
      if (word.startsWith('@')) {
        tokens.push({ kind: 'directive', text: word });
      } else if (keywords.has(word)) {
        tokens.push({ kind: 'keyword', text: word });
      } else if (
        (language === 'swift' || language === 'c') &&
        word[0] >= 'A' &&
        word[0] <= 'Z' &&
        word.length > 1
      ) {
        tokens.push({ kind: 'type', text: word });
      } else {
        tokens.push({ kind: 'plain', text: word });
      }
      i = j;
      continue;
    }

    plainBuf += ch;
    i += 1;
  }

  flushPlain();
  return tokens;
}

export function getTokenClassName(kind: TokenKind): string {
  switch (kind) {
    case 'comment':
      return 'text-slate-400 italic';
    case 'string':
      return 'text-emerald-300';
    case 'keyword':
      return 'text-sky-300 font-medium';
    case 'type':
      return 'text-amber-200';
    case 'number':
      return 'text-violet-300';
    case 'directive':
      return 'text-rose-300';
    case 'property':
      return 'text-cyan-300';
    default:
      return 'text-slate-100';
  }
}
