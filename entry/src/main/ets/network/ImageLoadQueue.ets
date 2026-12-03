import { Log } from '../foundation/Log';

/** Canonical collision-free request identity shared by image widgets and reader prefetch. */
export function logicalImageIdentity(url: string, sourceKey: string, comicId: string,
  epId: string, thumbnail: boolean): string {
  const parts: string[] = [url, sourceKey, comicId, epId, thumbnail ? '1' : '0'];
  return parts.map((part: string): string => `${part.length}:${part}`).join('');
}

/** Admission covers source hooks, transfer and decode, including dynamic images. */
export class ImageLoadTicket {
  readonly trace: string;
  priority: boolean;
  cancelled: boolean = false;
  running: boolean = false;
  finished: boolean = false;
  resolve: () => void = (): void => {};
  reject: (error: Error) => void = (_error: Error): void => {};
  readonly ready: Promise<void>;

  constructor(trace: string, priority: boolean) {
    this.trace = trace;
    this.priority = priority;
    this.ready = new Promise<void>((resolve: () => void, reject: (error: Error) => void) => {
      this.resolve = resolve;
      this.reject = reject;
    });
  }
}

export class ImageLoadQueue {
  private static active: number = 0;
  private static readonly waiting: ImageLoadTicket[] = [];
  private static scheduled: boolean = false;

  /** True when foreground pages are already using or waiting for queue slots. */
  static isBusy(): boolean {
    return ImageLoadQueue.active >= 2 || ImageLoadQueue.waiting.length > 0;
  }

  static enqueue(trace: string, priority: boolean): ImageLoadTicket {
    const ticket = new ImageLoadTicket(trace, priority);
    ImageLoadQueue.waiting.push(ticket);
    Log.audit(trace, '图片调度到达', `焦点=${priority}；排队=${ImageLoadQueue.waiting.length}；并发上限=4`);
    ImageLoadQueue.schedule();
    return ticket;
  }

  static reprioritize(ticket: ImageLoadTicket, priority: boolean): void {
    ticket.priority = priority;
    // Most recent focus wins over older focus requests during a rapid fling.
    const index = ImageLoadQueue.waiting.indexOf(ticket);
    if (priority && index >= 0) {
      ImageLoadQueue.waiting.splice(index, 1);
      ImageLoadQueue.waiting.unshift(ticket);
    }
  }

  static cancel(ticket: ImageLoadTicket): void {
    if (ticket.finished || ticket.cancelled) { return; }
    ticket.cancelled = true;
    if (!ticket.running) {
      const index = ImageLoadQueue.waiting.indexOf(ticket);
      if (index >= 0) { ImageLoadQueue.waiting.splice(index, 1); }
      ticket.finished = true;
      ticket.reject(new Error('IMAGE_REQUEST_CANCELLED'));
    }
    // An admitted operation holds its slot until finally, even when cancelled.
    Log.audit(ticket.trace, '图片调度取消', `已执行=${ticket.running}；离屏排队任务不调用源钩子`);
  }

  static finish(ticket: ImageLoadTicket): void {
    if (ticket.finished) { return; }
    ticket.finished = true;
    if (ticket.running) { ImageLoadQueue.active--; }
    Log.audit(ticket.trace, '图片调度结束', `取消=${ticket.cancelled}；剩余执行=${ImageLoadQueue.active}`);
    ImageLoadQueue.schedule();
  }

  private static schedule(): void {
    if (ImageLoadQueue.scheduled) { return; }
    ImageLoadQueue.scheduled = true;
    Promise.resolve().then((): void => {
      ImageLoadQueue.scheduled = false;
      while (ImageLoadQueue.active < 4 && ImageLoadQueue.waiting.length > 0) {
        const priority = ImageLoadQueue.waiting.findIndex((t: ImageLoadTicket) => t.priority);
        const ticket = ImageLoadQueue.waiting.splice(priority < 0 ? 0 : priority, 1)[0];
        ticket.running = true;
        ImageLoadQueue.active++;
        Log.audit(ticket.trace, '图片调度执行', `焦点=${ticket.priority}；执行中=${ImageLoadQueue.active}`);
        ticket.resolve();
      }
    });
  }
}
