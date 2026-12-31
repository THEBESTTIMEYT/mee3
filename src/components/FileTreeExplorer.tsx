import { useMemo, useState } from 'react';
import {
  Search,
  Copy,
  Check,
  Download,
  FolderOpen,
  FileCode2,
  FileText,
  Terminal,
  ChevronRight,
  Menu,
  X,
} from 'lucide-react';
import type { FileCategory, RepoFile } from '../utils/repoTypes';
import { getTokenClassName, tokenizeLine } from '../utils/syntaxHighlight';
import { downloadSingleFile, formatBytes } from '../utils/zipBuilder';

interface FileTreeExplorerProps {
  files: RepoFile[];
  selectedPath: string;
  onSelectPath: (path: string) => void;
}

const FILTER_TABS: Array<{ id: 'all' | FileCategory; label: string }> = [
  { id: 'all', label: 'All' },
  { id: 'swift', label: 'Swift' },
  { id: 'cbridge', label: 'C Bridge' },
  { id: 'ci', label: 'CI' },
  { id: 'config', label: 'Config' },
];

const FOLDER_ORDER = [
  '.github/workflows',
  'App',
  'CBridge',
  'Sources',
  'scripts',
  '/',
];

export function FileTreeExplorer({
  files,
  selectedPath,
  onSelectPath,
}: FileTreeExplorerProps) {
  const [searchQuery, setSearchQuery] = useState('');
  const [categoryFilter, setCategoryFilter] = useState<'all' | FileCategory>('all');
  const [copied, setCopied] = useState(false);
  const [mobileTreeOpen, setMobileTreeOpen] = useState(false);

  const filteredFiles = useMemo(() => {
    const q = searchQuery.trim().toLowerCase();
    return files.filter((f) => {
      if (categoryFilter !== 'all' && f.category !== categoryFilter) {
        return false;
      }
      if (!q) {
        return true;
      }
      return (
        f.path.toLowerCase().includes(q) ||
        f.summary.toLowerCase().includes(q) ||
        f.content.toLowerCase().includes(q)
      );
    });
  }, [files, searchQuery, categoryFilter]);

  const groupedFolders = useMemo(() => {
    const map = new Map<string, RepoFile[]>();
    for (const file of filteredFiles) {
      const existing = map.get(file.folder) ?? [];
      existing.push(file);
      map.set(file.folder, existing);
    }
    return Array.from(map.entries()).sort((a, b) => {
      const ai = FOLDER_ORDER.indexOf(a[0]);
      const bi = FOLDER_ORDER.indexOf(b[0]);
      return (ai === -1 ? 99 : ai) - (bi === -1 ? 99 : bi);
    });
  }, [filteredFiles]);

  const activeFile =
    files.find((f) => f.path === selectedPath) ?? filteredFiles[0] ?? files[0];

  const codeLines = useMemo(() => {
    return activeFile.content.split(/\r?\n/);
  }, [activeFile]);

  const handleCopy = async () => {
    try {
      await navigator.clipboard.writeText(activeFile.content);
      setCopied(true);
      window.setTimeout(() => setCopied(false), 1800);
    } catch {
      const area = document.createElement('textarea');
      area.value = activeFile.content;
      document.body.appendChild(area);
      area.select();
      document.execCommand('copy');
      document.body.removeChild(area);
      setCopied(true);
      window.setTimeout(() => setCopied(false), 1800);
    }
  };

  const renderFileIcon = (file: RepoFile) => {
    if (file.language === 'shell' || file.language === 'python') {
      return <Terminal className="h-4 w-4 shrink-0 text-slate-400" aria-hidden="true" />;
    }
    if (file.language === 'markdown' || file.language === 'text') {
      return <FileText className="h-4 w-4 shrink-0 text-slate-400" aria-hidden="true" />;
    }
    return <FileCode2 className="h-4 w-4 shrink-0 text-slate-400" aria-hidden="true" />;
  };

  const totalBytes = useMemo(() => files.reduce((sum, f) => sum + f.bytes, 0), [files]);
  const totalLines = useMemo(() => files.reduce((sum, f) => sum + f.lines, 0), [files]);

  const treeSidebar = (
    <div className="flex h-full flex-col bg-white">
      <div className="border-b border-slate-200 p-4">
        <div className="relative">
          <Search
            className="pointer-events-none absolute top-1/2 left-3 h-4 w-4 -translate-y-1/2 text-slate-400"
            aria-hidden="true"
          />
          <input
            type="search"
            value={searchQuery}
            onChange={(e) => setSearchQuery(e.target.value)}
            placeholder="Search files or symbols..."
            aria-label="Search repository files or symbols"
            className="min-h-[40px] w-full rounded-lg border border-slate-200 bg-[#F8FAFC] py-2 pr-3 pl-9 text-sm text-slate-900 placeholder:text-slate-400 focus:border-[#0084FF] focus:bg-white focus:outline-none focus-visible:ring-2 focus-visible:ring-[#0084FF]/20"
          />
        </div>

        <div
          role="tablist"
          aria-label="Filter files by category"
          className="mt-3 flex items-center justify-between gap-0.5 rounded-lg bg-slate-100 p-1"
        >
          {FILTER_TABS.map((tab) => {
            const active = categoryFilter === tab.id;
            return (
              <button
                key={tab.id}
                type="button"
                role="tab"
                aria-selected={active}
                onClick={() => setCategoryFilter(tab.id)}
                className={`shrink-0 whitespace-nowrap rounded-md px-2 py-1.5 text-[11px] font-medium transition-colors ${
                  active
                    ? 'bg-white text-slate-900 shadow-xs'
                    : 'text-slate-600 hover:text-slate-900'
                }`}
              >
                {tab.label}
              </button>
            );
          })}
        </div>
      </div>

      <div className="repo-scroll flex-1 overflow-y-auto p-3">
        {groupedFolders.length === 0 ? (
          <div className="px-3 py-8 text-center">
            <p className="text-sm font-medium text-slate-700">No files match your filter</p>
            <p className="mt-1 text-xs text-slate-500">
              Try clearing your search or choosing All.
            </p>
            <button
              type="button"
              onClick={() => {
                setSearchQuery('');
                setCategoryFilter('all');
              }}
              className="mt-3 min-h-[36px] rounded-md border border-slate-200 px-3 py-1.5 text-xs font-medium text-slate-700 hover:bg-slate-50"
            >
              Reset filter
            </button>
          </div>
        ) : (
          <div className="space-y-4">
            {groupedFolders.map(([folder, folderFiles]) => (
              <div key={folder}>
                <div className="mb-1 flex items-center gap-1.5 px-2 text-xs font-semibold text-slate-500">
                  <FolderOpen className="h-3.5 w-3.5 shrink-0 text-slate-400" aria-hidden="true" />
                  <span className="truncate font-mono">{folder === '/' ? 'root' : folder}</span>
                </div>
                <ul className="space-y-0.5">
                  {folderFiles.map((file) => {
                    const isSelected = file.path === activeFile.path;
                    return (
                      <li key={file.path}>
                        <button
                          type="button"
                          onClick={() => {
                            onSelectPath(file.path);
                            setMobileTreeOpen(false);
                          }}
                          aria-current={isSelected ? 'true' : undefined}
                          className={`flex min-h-[36px] w-full items-center justify-between gap-2 rounded-md px-2.5 py-1.5 text-left text-xs transition-colors ${
                            isSelected
                              ? 'bg-[#0084FF]/10 font-semibold text-[#006FD6]'
                              : 'text-slate-700 hover:bg-slate-100 hover:text-slate-900'
                          }`}
                        >
                          <span className="flex min-w-0 items-center gap-2">
                            {renderFileIcon(file)}
                            <span className="truncate font-mono">{file.name}</span>
                          </span>
                          <span className="shrink-0 font-mono text-[11px] text-slate-400 tabular-nums">
                            {file.lines}
                          </span>
                        </button>
                      </li>
                    );
                  })}
                </ul>
              </div>
            ))}
          </div>
        )}
      </div>

      <div className="border-t border-slate-200 px-4 py-3 text-xs text-slate-500 tabular-nums">
        <span>{files.length} files</span>
        <span className="mx-1.5" aria-hidden="true">·</span>
        <span>{totalLines.toLocaleString()} lines</span>
        <span className="mx-1.5" aria-hidden="true">·</span>
        <span>{formatBytes(totalBytes)}</span>
      </div>
    </div>
  );

  return (
    <div className="mx-auto max-w-[1440px] px-4 py-6 sm:px-6">
      {/* Editorial overview strip */}
      <div className="mb-6 flex flex-col gap-3 border-b border-slate-200 pb-6 lg:flex-row lg:items-end lg:justify-between">
        <div>
          <h1
            className="text-2xl font-bold tracking-tight text-slate-900 sm:text-3xl"
            style={{ textWrap: 'balance' }}
          >
            Native iOS 9.3.5 Matrix &amp; Beeper Messenger Repository
          </h1>
          <p className="mt-2 max-w-[72ch] text-sm leading-relaxed text-slate-600 sm:text-[15px]">
            Standalone 32-bit ARMv7 client with direct <span className="font-mono text-xs text-slate-800">syt_</span> token authentication, OpenSSL 3.x + libcurl TLS, libolm v3.2.15 inbound and outbound E2EE, and automated GitHub Actions IPA signing via <span className="font-mono text-xs text-slate-800">ldid -S</span>.
          </p>
        </div>
        <div className="flex shrink-0 flex-wrap items-center gap-x-3 gap-y-1 text-xs font-medium text-slate-500 tabular-nums">
          <span>armv7-apple-ios9.0</span>
          <span aria-hidden="true">·</span>
          <span>Swift 5.1.5</span>
          <span aria-hidden="true">·</span>
          <span>iPhoneOS13.5.sdk</span>
          <span aria-hidden="true">·</span>
          <span>libolm 3.2.15</span>
        </div>
      </div>

      {/* Hidden dot-folder reminder for .github/workflows/build-ipa.yml */}
      {(() => {
        const ymlFile = files.find((f) => f.path === '.github/workflows/build-ipa.yml');
        if (!ymlFile) return null;
        return (
          <div className="mb-4 flex flex-col gap-3 rounded-lg border border-slate-200 bg-white px-4 py-3 sm:flex-row sm:items-center sm:justify-between">
            <div className="text-xs leading-relaxed text-slate-600">
              <span className="font-semibold text-slate-900">Hidden folder note:</span>{' '}
              The workflow file is inside the dot-folder{' '}
              <span className="font-mono text-slate-800">.github/workflows/build-ipa.yml</span>{' '}
              (hidden by default in Finder/Explorer — press{' '}
              <span className="font-mono text-slate-800">Cmd + Shift + .</span> on Mac to show it, or download it directly here).
            </div>
            <button
              type="button"
              onClick={() => downloadSingleFile(ymlFile)}
              className="inline-flex min-h-[36px] shrink-0 items-center justify-center gap-1.5 whitespace-nowrap rounded-lg border border-slate-200 bg-slate-50 px-3 py-1.5 text-xs font-semibold text-slate-800 transition-colors hover:bg-slate-100 focus-visible:outline-2 focus-visible:outline-[#0084FF]"
            >
              <Download className="h-3.5 w-3.5" aria-hidden="true" />
              <span>Download build-ipa.yml</span>
            </button>
          </div>
        );
      })()}

      {/* Main split workspace */}
      <div className="relative overflow-hidden rounded-xl border border-slate-200 bg-white lg:grid lg:min-h-[680px] lg:grid-cols-[312px_minmax(0,1fr)]">
        {/* Mobile tree toggle */}
        <div className="flex items-center justify-between border-b border-slate-200 bg-slate-50 px-4 py-2.5 lg:hidden">
          <button
            type="button"
            onClick={() => setMobileTreeOpen(!mobileTreeOpen)}
            aria-expanded={mobileTreeOpen}
            className="inline-flex min-h-[40px] items-center gap-2 rounded-md border border-slate-200 bg-white px-3 py-1.5 text-xs font-semibold text-slate-800"
          >
            {mobileTreeOpen ? (
              <X className="h-4 w-4" aria-hidden="true" />
            ) : (
              <Menu className="h-4 w-4" aria-hidden="true" />
            )}
            <span>{mobileTreeOpen ? 'Close file tree' : 'Browse files'}</span>
          </button>
          <span className="truncate pl-3 font-mono text-xs text-slate-600">
            {activeFile.name}
          </span>
        </div>

        {/* Desktop sidebar */}
        <aside className="hidden border-r border-slate-200 lg:block lg:h-[740px]">
          {treeSidebar}
        </aside>

        {/* Mobile slide-down tree */}
        {mobileTreeOpen && (
          <aside className="max-h-[380px] border-b border-slate-200 lg:hidden">
            {treeSidebar}
          </aside>
        )}

        {/* Code viewer pane */}
        <section className="flex min-w-0 flex-col lg:h-[740px]">
          <div className="flex flex-col gap-3 border-b border-slate-200 bg-white px-4 py-3 sm:flex-row sm:items-center sm:justify-between sm:px-5">
            <div className="min-w-0">
              <div className="flex items-center gap-1.5 text-xs text-slate-500">
                <span className="hidden shrink-0 whitespace-nowrap font-mono sm:inline">Messenger-iOS935</span>
                <ChevronRight className="hidden h-3.5 w-3.5 shrink-0 sm:inline" aria-hidden="true" />
                <span className="truncate font-mono font-semibold text-slate-900">
                  {activeFile.path}
                </span>
              </div>
              <p className="mt-1 text-xs leading-relaxed text-slate-600">
                {activeFile.summary}
              </p>
            </div>

            <div className="flex shrink-0 items-center gap-2">
              <button
                type="button"
                onClick={handleCopy}
                className="inline-flex min-h-[36px] shrink-0 items-center gap-1.5 whitespace-nowrap rounded-lg border border-slate-200 bg-white px-3 py-1.5 text-xs font-semibold text-slate-700 transition-colors hover:bg-slate-50 hover:text-slate-900 focus-visible:outline-2 focus-visible:outline-[#0084FF]"
              >
                {copied ? (
                  <Check className="h-3.5 w-3.5 text-[#16A34A]" aria-hidden="true" />
                ) : (
                  <Copy className="h-3.5 w-3.5" aria-hidden="true" />
                )}
                <span>{copied ? 'Copied' : 'Copy'}</span>
              </button>
              <button
                type="button"
                onClick={() => downloadSingleFile(activeFile)}
                aria-label={`Download ${activeFile.name}`}
                className="inline-flex min-h-[36px] shrink-0 items-center gap-1.5 whitespace-nowrap rounded-lg border border-slate-200 bg-white px-3 py-1.5 text-xs font-semibold text-slate-700 transition-colors hover:bg-slate-50 hover:text-slate-900 focus-visible:outline-2 focus-visible:outline-[#0084FF]"
              >
                <Download className="h-3.5 w-3.5" aria-hidden="true" />
                <span>Download</span>
              </button>
            </div>
          </div>

          <div className="flex items-center justify-between border-b border-slate-800 bg-[#0B1120] px-4 py-2 text-[11px] text-slate-400 tabular-nums sm:px-5">
            <div className="flex items-center gap-2">
              <span className="font-mono">{activeFile.language}</span>
              <span aria-hidden="true">·</span>
              <span>{activeFile.lines} lines</span>
              <span aria-hidden="true">·</span>
              <span>{formatBytes(activeFile.bytes)}</span>
              {activeFile.executable && (
                <>
                  <span aria-hidden="true">·</span>
                  <span className="font-mono text-emerald-300">chmod +x</span>
                </>
              )}
            </div>
            <span className="font-mono text-slate-500">UTF-8</span>
          </div>

          <div className="code-scroll flex-1 overflow-auto bg-[#0F172A] py-3 text-[13px] leading-[1.6] text-slate-100">
            <table className="w-full border-collapse font-mono">
              <tbody>
                {codeLines.map((lineText, idx) => {
                  const tokens = tokenizeLine(lineText, activeFile.language);
                  return (
                    <tr key={idx} className="hover:bg-slate-800/60">
                      <td className="w-12 select-none pr-4 pl-4 text-right align-top text-xs text-slate-500 tabular-nums">
                        {idx + 1}
                      </td>
                      <td className="pr-6 whitespace-pre align-top">
                        {tokens.length === 0 || (tokens.length === 1 && tokens[0].text === '')
                          ? ' '
                          : tokens.map((tok, tIdx) => (
                              <span key={tIdx} className={getTokenClassName(tok.kind)}>
                                {tok.text}
                              </span>
                            ))}
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        </section>
      </div>
    </div>
  );
}
