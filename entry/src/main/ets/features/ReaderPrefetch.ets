import { ImageLoadQueue, ImageLoadTicket, logicalImageIdentity } from '../network/ImageLoadQueue';
import { ImageLoader } from '../network/ImageLoader';
import { SourceManager } from '../source/SourceManager';
import { ImageRequests } from '../source/ImageRequests';

/**
 * Idle-only directional page warm-up for the reader.
 *
 * Runs strictly one page at a time at low priority while foreground slots are
 * idle, populates the decoded lease cache + disk cache + known aspect ratios,
 * and cancels immediately on chapter change or reader exit.
 */
export class ReaderPrefetch {
  private generation: number = 0;
  private running: boolean = false;
  private activeTicket?: ImageLoadTicket;
  private activeTrace: string = '';

  cancel(): void {
    this.generation++;
    if (this.activeTicket !== undefined) {
      ImageLoadQueue.cancel(this.activeTicket);
      this.activeTicket = undefined;
    }
    if (this.activeTrace.length > 0) {
      ImageLoader.cancelOwned(this.activeTrace);
      this.activeTrace = '';
    }
    this.running = false;
  }

  schedule(urls: string[], sourceKey: string, comicId: string, epId: string,
    maxWidth: number, maxHeight: number, onRatio?: (url: string, ratio: number) => void): void {
    if (urls.length === 0 || this.running || ImageLoadQueue.isBusy()) {
      return;
    }
    const token = ++this.generation;
    this.running = true;
    this.drain(token, urls, sourceKey, comicId, epId, maxWidth, maxHeight, onRatio)
      .catch((): void => {})
      .finally((): void => {
        if (token === this.generation) {
          this.running = false;
        }
      });
  }

  private async drain(token: number, urls: string[], sourceKey: string, comicId: string,
    epId: string, maxWidth: number, maxHeight: number,
    onRatio?: (url: string, ratio: number) => void): Promise<void> {
    for (let i = 0; i < urls.length; i++) {
      if (token !== this.generation || ImageLoadQueue.isBusy()) {
        return;
      }
      const url = urls[i];
      if (url.length === 0) {
        continue;
      }
      const identity = logicalImageIdentity(url, sourceKey, comicId, epId, false);
      const mem = ImageLoader.acquireMemoryLogical(identity, 'prefetch-check', maxWidth, maxHeight);
      if (mem !== undefined) {
        if (mem.width > 0 && mem.height > 0) {
          onRatio?.(url, mem.width / mem.height);
        }
        mem.release();
        continue;
      }
      const trace = `prefetch-${Date.now()}-${i}`;
      const alive = (): boolean => token === this.generation;
      if (ImageLoader.hasDiskLogical(identity)) {
        this.activeTrace = trace;
        try {
          const diskLease = await ImageLoader.acquireDiskLogical(identity, trace, alive, maxWidth, maxHeight);
          if (diskLease !== undefined) {
            if (diskLease.width > 0 && diskLease.height > 0 && alive()) {
              onRatio?.(url, diskLease.width / diskLease.height);
            }
            diskLease.release();
            continue;
          }
        } catch (error) {
          continue;
        } finally {
          if (this.activeTrace === trace) { this.activeTrace = ''; }
        }
      }
      if (!alive() || ImageLoadQueue.isBusy()) {
        return;
      }
      const ticket = ImageLoadQueue.enqueue(trace, false);
      this.activeTicket = ticket;
      try {
        await ticket.ready;
        if (!alive() || ticket.cancelled) { return; }
        const source = sourceKey.length > 0 ? SourceManager.find(sourceKey) : undefined;
        const config = sourceKey.length > 0 ?
          await ImageRequests.resolve(source, url, false, comicId, epId, trace) :
          undefined;
        if (!alive()) { return; }
        this.activeTrace = trace;
        const resolved = config ?? ImageRequests.rawConfig(url);
        const lease = await ImageLoader.acquireRequest(resolved, trace, alive,
          false, false, maxWidth, maxHeight, identity);
        if (lease.width > 0 && lease.height > 0 && alive()) {
          onRatio?.(url, lease.width / lease.height);
        }
        lease.release();
      } catch (error) {
        // Best-effort warm-up: foreground views retry on demand if needed.
      } finally {
        if (this.activeTrace === trace) { this.activeTrace = ''; }
        ImageLoadQueue.finish(ticket);
        if (this.activeTicket === ticket) { this.activeTicket = undefined; }
      }
    }
  }
}
