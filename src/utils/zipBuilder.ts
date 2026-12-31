import JSZip from 'jszip';
import type { RepoFile } from './repoTypes';

export async function buildRepositoryZip(files: RepoFile[]): Promise<Blob> {
  const zip = new JSZip();
  const root = zip.folder('Messenger-iOS935');
  if (!root) {
    throw new Error('Failed to create archive root directory.');
  }

  for (const file of files) {
    root.file(file.path, file.content, {
      unixPermissions: file.executable ? 0o755 : 0o644,
    });
  }

  return await zip.generateAsync({
    type: 'blob',
    platform: 'UNIX',
    compression: 'DEFLATE',
    compressionOptions: { level: 6 },
  });
}

export function triggerBlobDownload(blob: Blob, filename: string): void {
  const url = URL.createObjectURL(blob);
  const anchor = document.createElement('a');
  anchor.href = url;
  anchor.download = filename;
  document.body.appendChild(anchor);
  anchor.click();
  document.body.removeChild(anchor);
  window.setTimeout(() => {
    URL.revokeObjectURL(url);
  }, 1500);
}

export function downloadSingleFile(file: RepoFile): void {
  const blob = new Blob([file.content], { type: 'text/plain;charset=utf-8' });
  triggerBlobDownload(blob, file.name);
}

export function formatBytes(bytes: number): string {
  if (bytes < 1024) {
    return `${bytes} B`;
  }
  return `${(bytes / 1024).toFixed(1)} KB`;
}
