import { Download, Check } from 'lucide-react';
import type { ActiveTab } from '../utils/repoTypes';

interface TopBarProps {
  activeTab: ActiveTab;
  onSelectTab: (tab: ActiveTab) => void;
  onDownloadZip: () => void;
  isZipping: boolean;
  zipSuccess: boolean;
}

const NAV_ITEMS: Array<{ id: ActiveTab; label: string }> = [
  { id: 'repository', label: 'Repository' },
  { id: 'architecture', label: 'Architecture' },
  { id: 'checks', label: 'Safety Checks' },
  { id: 'preview', label: 'iOS 9 Preview' },
];

export function TopBar({
  activeTab,
  onSelectTab,
  onDownloadZip,
  isZipping,
  zipSuccess,
}: TopBarProps) {
  return (
    <header className="sticky top-0 z-30 border-b border-slate-200 bg-white">
      <div className="mx-auto flex max-w-[1440px] items-center justify-between gap-4 px-4 py-3 sm:gap-8 sm:px-6">
        {/* Zone 1: Single-line wordmark */}
        <a
          href="#repository"
          onClick={(e) => {
            e.preventDefault();
            onSelectTab('repository');
          }}
          className="shrink-0 whitespace-nowrap text-lg font-bold tracking-tight text-slate-900 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-[#0084FF]"
        >
          Messenger iOS 9
        </a>

        {/* Zone 2: Clean single-line text navigation links */}
        <nav
          aria-label="Primary navigation"
          className="hidden items-center gap-6 md:flex"
        >
          {NAV_ITEMS.map((item) => {
            const isActive = activeTab === item.id;
            return (
              <button
                key={item.id}
                type="button"
                onClick={() => onSelectTab(item.id)}
                aria-current={isActive ? 'page' : undefined}
                className={`shrink-0 whitespace-nowrap border-b-2 pb-0.5 text-sm font-medium transition-colors focus-visible:outline-2 focus-visible:outline-offset-4 focus-visible:outline-[#0084FF] ${
                  isActive
                    ? 'border-[#0084FF] text-slate-900'
                    : 'border-transparent text-slate-600 hover:border-slate-300 hover:text-slate-900'
                }`}
              >
                {item.label}
              </button>
            );
          })}
        </nav>

        {/* Zone 3: Single primary action */}
        <div className="flex shrink-0 items-center">
          <button
            type="button"
            onClick={onDownloadZip}
            disabled={isZipping}
            className="inline-flex min-h-[40px] shrink-0 items-center gap-2 whitespace-nowrap rounded-lg bg-[#0084FF] px-4 py-2 text-sm font-semibold text-white transition-colors hover:bg-[#006FD6] focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-[#0084FF] disabled:opacity-65"
          >
            {zipSuccess ? (
              <Check className="h-4 w-4 shrink-0" aria-hidden="true" />
            ) : (
              <Download className="h-4 w-4 shrink-0" aria-hidden="true" />
            )}
            <span>{isZipping ? 'Building ZIP...' : zipSuccess ? 'Downloaded' : 'Download ZIP'}</span>
          </button>
        </div>
      </div>

      {/* Compact mobile navigation row */}
      <nav
        aria-label="Mobile navigation"
        className="grid grid-cols-4 gap-1 border-t border-slate-100 px-2 py-1.5 md:hidden"
      >
        {NAV_ITEMS.map((item) => {
          const isActive = activeTab === item.id;
          return (
            <button
              key={item.id}
              type="button"
              onClick={() => onSelectTab(item.id)}
              aria-current={isActive ? 'page' : undefined}
              className={`min-h-[36px] min-w-0 truncate rounded-md px-1.5 py-1.5 text-center text-[11px] font-medium transition-colors ${
                isActive
                  ? 'bg-[#0084FF]/10 text-[#006FD6]'
                  : 'text-slate-600 hover:bg-slate-100 hover:text-slate-900'
              }`}
            >
              {item.id === 'checks' ? 'Checks' : item.id === 'preview' ? 'Preview' : item.label}
            </button>
          );
        })}
      </nav>
    </header>
  );
}
