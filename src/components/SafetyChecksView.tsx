import { useMemo, useState } from 'react';
import { CheckCircle2, XCircle, ArrowRight } from 'lucide-react';
import type { AuditCheckResult, RepoFile } from '../utils/repoTypes';
import { runRepoAudit } from '../utils/repoValidator';

interface SafetyChecksViewProps {
  files: RepoFile[];
  onInspectFile: (path: string) => void;
}

const CATEGORIES: Array<'All' | AuditCheckResult['category']> = [
  'All',
  'Swift 5.1.5',
  'iOS 9.3.5 Runtime',
  'TLS & Network',
  'E2EE Crypto',
  'Packaging & CI',
];

export function SafetyChecksView({ files, onInspectFile }: SafetyChecksViewProps) {
  const [selectedCategory, setSelectedCategory] = useState<'All' | AuditCheckResult['category']>('All');

  const results = useMemo(() => {
    return runRepoAudit(files.map((f) => ({ path: f.path, content: f.content })));
  }, [files]);

  const filtered = useMemo(() => {
    if (selectedCategory === 'All') {
      return results;
    }
    return results.filter((r) => r.category === selectedCategory);
  }, [results, selectedCategory]);

  const passedCount = results.filter((r) => r.passed).length;

  return (
    <div className="mx-auto max-w-[1200px] px-4 py-8 sm:px-6">
      <div className="flex flex-col gap-4 border-b border-slate-200 pb-6 sm:flex-row sm:items-end sm:justify-between">
        <div>
          <h1
            className="text-2xl font-bold tracking-tight text-slate-900 sm:text-3xl"
            style={{ textWrap: 'balance' }}
          >
            Automated Compatibility &amp; Security Checks
          </h1>
          <p className="mt-2 max-w-[68ch] text-sm leading-relaxed text-slate-600">
            Deterministic static assertions executed directly against the 25 repository files to catch Swift 5.1.5 syntax traps, iOS 9.3.5 runtime crashes, OpenSSL HKDF ordering bugs, and packaging issues before CI runs.
          </p>
        </div>
        <div className="shrink-0 text-left sm:text-right">
          <div className="text-3xl font-bold tracking-tight text-slate-900 tabular-nums">
            {passedCount} / {results.length}
          </div>
          <div className="text-xs font-medium text-[#16A34A]">
            {passedCount === results.length ? 'All assertions passing' : 'Attention required'}
          </div>
        </div>
      </div>

      {/* Category filter */}
      <div
        role="tablist"
        aria-label="Filter safety checks by category"
        className="mt-6 flex flex-wrap gap-1 rounded-lg bg-slate-100 p-1"
      >
        {CATEGORIES.map((cat) => {
          const active = selectedCategory === cat;
          return (
            <button
              key={cat}
              type="button"
              role="tab"
              aria-selected={active}
              onClick={() => setSelectedCategory(cat)}
              className={`min-h-[36px] shrink-0 whitespace-nowrap rounded-md px-3 py-1.5 text-xs font-medium transition-colors ${
                active
                  ? 'bg-white text-slate-900 shadow-xs'
                  : 'text-slate-600 hover:text-slate-900'
              }`}
            >
              {cat}
            </button>
          );
        })}
      </div>

      {/* Checks table */}
      <div className="mt-5 overflow-hidden rounded-xl border border-slate-200 bg-white">
        <div className="overflow-x-auto">
          <table className="w-full min-w-[720px] border-collapse text-left">
            <thead>
              <tr className="border-b border-slate-200 bg-slate-50 text-xs font-semibold text-slate-600">
                <th className="px-5 py-3">Status</th>
                <th className="px-5 py-3">Assertion</th>
                <th className="px-5 py-3">Category</th>
                <th className="px-5 py-3">Target</th>
                <th className="px-5 py-3">Evidence</th>
              </tr>
            </thead>
            <tbody className="divide-y divide-slate-100 text-sm">
              {filtered.map((check) => {
                const canJump = files.some((f) => f.path === check.targetFile);
                return (
                  <tr key={check.id} className="hover:bg-slate-50/70">
                    <td className="px-5 py-4 align-top whitespace-nowrap">
                      {check.passed ? (
                        <span className="inline-flex items-center gap-1.5 text-xs font-semibold text-[#16A34A]">
                          <CheckCircle2 className="h-4 w-4 shrink-0" aria-hidden="true" />
                          <span>Pass</span>
                        </span>
                      ) : (
                        <span className="inline-flex items-center gap-1.5 text-xs font-semibold text-[#DC2626]">
                          <XCircle className="h-4 w-4 shrink-0" aria-hidden="true" />
                          <span>Fail</span>
                        </span>
                      )}
                    </td>
                    <td className="px-5 py-4 align-top">
                      <div className="font-semibold text-slate-900">{check.title}</div>
                      <div className="mt-0.5 text-xs leading-relaxed text-slate-600">
                        {check.description}
                      </div>
                    </td>
                    <td className="px-5 py-4 align-top text-xs text-slate-600 whitespace-nowrap">
                      {check.category}
                    </td>
                    <td className="px-5 py-4 align-top whitespace-nowrap">
                      {canJump ? (
                        <button
                          type="button"
                          onClick={() => onInspectFile(check.targetFile)}
                          className="inline-flex items-center gap-1 font-mono text-xs font-medium text-[#006FD6] hover:underline focus-visible:outline-2 focus-visible:outline-[#0084FF]"
                        >
                          <span>{check.targetFile}</span>
                          <ArrowRight className="h-3 w-3" aria-hidden="true" />
                        </button>
                      ) : (
                        <span className="font-mono text-xs text-slate-500">{check.targetFile}</span>
                      )}
                    </td>
                    <td className="px-5 py-4 align-top font-mono text-xs text-slate-600 tabular-nums">
                      {check.evidence}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      </div>
    </div>
  );
}
