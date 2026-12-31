export type FileCategory = 'swift' | 'cbridge' | 'ci' | 'config';

export type CodeLanguage =
  | 'swift'
  | 'c'
  | 'yaml'
  | 'xml'
  | 'shell'
  | 'python'
  | 'markdown'
  | 'text';

export interface RepoFile {
  path: string;
  name: string;
  folder: string;
  category: FileCategory;
  language: CodeLanguage;
  executable?: boolean;
  summary: string;
  content: string;
  lines: number;
  bytes: number;
}

export interface AuditCheckResult {
  id: string;
  category: 'Swift 5.1.5' | 'iOS 9.3.5 Runtime' | 'TLS & Network' | 'E2EE Crypto' | 'Packaging & CI';
  title: string;
  description: string;
  targetFile: string;
  passed: boolean;
  evidence: string;
}

export type ActiveTab = 'repository' | 'architecture' | 'checks' | 'preview';
