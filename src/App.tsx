import { useState } from 'react';
import { TopBar } from './components/TopBar';
import { FileTreeExplorer } from './components/FileTreeExplorer';
import { ArchitectureView } from './components/ArchitectureView';
import { SafetyChecksView } from './components/SafetyChecksView';
import { IOS9Preview } from './components/IOS9Preview';
import { REPO_FILES } from './repo/manifest';
import { buildRepositoryZip, triggerBlobDownload } from './utils/zipBuilder';
import type { ActiveTab } from './utils/repoTypes';

export default function App() {
  const [activeTab, setActiveTab] = useState<ActiveTab>('repository');
  const [selectedPath, setSelectedPath] = useState<string>('.github/workflows/build-ipa.yml');
  const [isZipping, setIsZipping] = useState(false);
  const [zipSuccess, setZipSuccess] = useState(false);
  const [zipError, setZipError] = useState<string | null>(null);

  const handleInspectFile = (path: string) => {
    setSelectedPath(path);
    setActiveTab('repository');
  };

  const handleDownloadZip = async () => {
    setIsZipping(true);
    setZipError(null);
    try {
      const blob = await buildRepositoryZip(REPO_FILES);
      triggerBlobDownload(blob, 'Messenger-iOS935.zip');
      setZipSuccess(true);
      window.setTimeout(() => setZipSuccess(false), 2400);
    } catch {
      setZipError('Could not generate the repository ZIP archive. Please try again.');
    } finally {
      setIsZipping(false);
    }
  };

  return (
    <div className="flex min-h-screen flex-col bg-[#F8FAFC] text-slate-900">
      <TopBar
        activeTab={activeTab}
        onSelectTab={setActiveTab}
        onDownloadZip={handleDownloadZip}
        isZipping={isZipping}
        zipSuccess={zipSuccess}
      />

      {zipError && (
        <div
          role="alert"
          className="border-b border-red-200 bg-red-50 px-4 py-2 text-center text-xs font-medium text-red-700"
        >
          {zipError}
        </div>
      )}

      <main className="flex-1">
        {activeTab === 'repository' && (
          <FileTreeExplorer
            files={REPO_FILES}
            selectedPath={selectedPath}
            onSelectPath={setSelectedPath}
          />
        )}
        {activeTab === 'architecture' && (
          <ArchitectureView onInspectFile={handleInspectFile} />
        )}
        {activeTab === 'checks' && (
          <SafetyChecksView files={REPO_FILES} onInspectFile={handleInspectFile} />
        )}
        {activeTab === 'preview' && <IOS9Preview />}
      </main>

      <footer className="mt-8 border-t border-slate-200 bg-white">
        <div className="mx-auto flex max-w-[1440px] flex-col gap-2 px-4 py-4 text-xs text-slate-500 sm:flex-row sm:items-center sm:justify-between sm:px-6">
          <span>Messenger-iOS935 · Standalone native ARMv7 Matrix &amp; Beeper repository</span>
          <span>Swift 5.1.5 · OpenSSL 3.0.15 · libcurl 8.9.1 · libolm 3.2.15</span>
        </div>
      </footer>
    </div>
  );
}
