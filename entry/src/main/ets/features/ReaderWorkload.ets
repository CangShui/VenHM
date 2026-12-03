export class ReaderPrefetchSpec {
  urls: string[] = [];
  sourceKey: string = '';
  comicId: string = '';
  epId: string = '';
  maxWidth: number = 0;
  maxHeight: number = 0;
  onRatio?: (url: string, ratio: number) => void;
}

/** Lightweight lifecycle signal only: no UI state, logging, timers or disk access. */
export class ReaderWorkload {
  private static readonly visibleOwners: Set<string> = new Set<string>();
  private static readonly listeners: Set<(visible: boolean) => void> = new Set<(visible: boolean) => void>();
  private static prefetchHandler?: (spec: ReaderPrefetchSpec) => void;
  private static cancelPrefetchHandler?: () => void;

  /** Idempotent per owner. A reader instance must use the same stable owner on enter and leave. */
  static setReaderVisible(visible: boolean, owner: string = 'reader'): void {
    const wasVisible = ReaderWorkload.visibleOwners.size > 0;
    if (visible) { ReaderWorkload.visibleOwners.add(owner); }
    else { ReaderWorkload.visibleOwners.delete(owner); }
    const nowVisible = ReaderWorkload.visibleOwners.size > 0;
    if (wasVisible !== nowVisible) {
      if (!nowVisible) {
        ReaderWorkload.cancelPrefetchHandler?.();
      }
      for (const listener of ReaderWorkload.listeners) {
        listener(nowVisible);
      }
    }
  }

  static isReaderVisible(): boolean {
    return ReaderWorkload.visibleOwners.size > 0;
  }

  static subscribe(listener: (visible: boolean) => void): () => void {
    ReaderWorkload.listeners.add(listener);
    return (): void => { ReaderWorkload.listeners.delete(listener); };
  }

  static bindPrefetch(
    schedule: (spec: ReaderPrefetchSpec) => void,
    cancel: () => void
  ): void {
    ReaderWorkload.prefetchHandler = schedule;
    ReaderWorkload.cancelPrefetchHandler = cancel;
  }

  static requestPrefetch(spec: ReaderPrefetchSpec): void {
    if (!ReaderWorkload.isReaderVisible()) { return; }
    ReaderWorkload.prefetchHandler?.(spec);
  }

  static cancelPrefetch(): void {
    ReaderWorkload.cancelPrefetchHandler?.();
  }
}
